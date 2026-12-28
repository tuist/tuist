defmodule Tuist.AccountKeys do
  @moduledoc """
  Every account's own encryption key, which the keys that protect its data are
  derived from: Kura volumes (`Tuist.Kura.VolumeKeys`), sandbox archives
  (`Tuist.Sandboxes.Archives`) and account secrets (`Tuist.Secrets`).

  An account key is versioned (`Tuist.AccountKeys.Key`). A version is a list of
  shares, each 32 random bytes wrapped by a `Tuist.AccountKeys.ShareProvider`.
  `derive_key/4` is HKDF-SHA256 over the concatenation of every unwrapped
  share, in order, so producing any key requires every share of the version.
  Its salt names what the key is for.

  Each version currently has one Tuist-managed share, wrapped by the
  `tuist_root` provider. Rewrapping (`Tuist.AccountKeys.Rotation`) changes only
  its envelope, preserving plaintext and every derived key.
  Future organization-managed KMS shares require a new key version. Adding a
  provider is a new `ShareProvider` and an entry in the provider table here;
  the stored shares carry their provider, so the schema does not change.

  Each share is bound to its account, version, and position through the AAD
  `"kura-tenant-key/v1|" <> tenant_id <> "|" <> version <> "|" <> index`, where
  `tenant_id` (`Tuist.Kura.Identity.tenant_id/1`) never changes, not even when
  the account is renamed. That prefix, the `kura_tenant_keys` table and
  `TUIST_KURA_VOLUME_ROOT_KEYS` keep the names they had when only Kura used
  them: the first is part of every stored ciphertext.
  """
  import Ecto.Query

  alias Tuist.AccountKeys.AEAD
  alias Tuist.AccountKeys.HKDF
  alias Tuist.AccountKeys.Key
  alias Tuist.AccountKeys.TuistRootShareProvider
  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Kura.Identity
  alias Tuist.Repo

  @providers %{"tuist_root" => TuistRootShareProvider}
  @share_bytes 32
  @key_bytes 32
  @aad_prefix "kura-tenant-key/v1|"

  @doc """
  Whether root keys are configured, which every account key needs.
  """
  def available?, do: Environment.kura_volume_root_keys() != []

  @doc "Returns the configured provider and pinned wrapping key identifier, never key material."
  def wrapping_target do
    case Environment.kura_volume_root_keys() do
      [{key_id, _} | _] -> {:ok, "tuist_root", key_id}
      [] -> {:error, :root_keys_unavailable}
    end
  end

  @doc """
  Rewraps one persisted key's Tuist-managed shares without changing plaintext,
  version, order or derived keys. `target` pins the operator's intended
  destination as `{provider, key_id}`. Remote work runs outside a DB transaction;
  the final compare-and-swap refuses concurrent changes. Safe to retry after a
  crash. Active AND retired versions must be processed before retiring a root.
  """
  def rewrap_key(id, {provider, key_id} = target) do
    with {:ok, ^provider, ^key_id} <- wrapping_target(),
         %Key{} = key <- Repo.get(Key, id),
         %Account{} = account <- Repo.get(Account, key.account_id),
         {:ok, shares} <- rewrap_shares(Identity.tenant_id(account), key, target) do
      {count, _} =
        Repo.update_all(from(k in Key, where: k.id == ^key.id and k.shares == ^key.shares),
          set: [shares: shares, updated_at: DateTime.utc_now(:second)]
        )

      if count == 1, do: :ok, else: {:error, :concurrent_key_change}
    else
      nil -> {:error, :key_not_found}
      {:error, _} = error -> error
      _ -> {:error, :wrapping_target_changed}
    end
  end

  defp rewrap_shares(tenant_id, %Key{version: version, shares: shares}, {name, key_id}) do
    target = Map.fetch!(@providers, name)

    shares
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {share, index}, {:ok, result} ->
      aad = share_aad(tenant_id, version, index)

      with {:ok, source} <- share_provider(share),
           {:ok, <<_::256>> = plaintext} <- source.unwrap(share, aad),
           {:ok, %{"provider" => ^name, "key_id" => ^key_id} = wrapped} <- target.wrap(plaintext, aad),
           {:ok, ^plaintext} <- target.unwrap(wrapped, aad) do
        {:cont, {:ok, result ++ [wrapped]}}
      else
        {:error, _} = error -> {:halt, error}
        _ -> {:halt, {:error, :rewrap_verification_failed}}
      end
    end)
  end

  @doc """
  Returns the account's active key, creating version 1 when the account
  has none. Concurrent first calls converge on whichever insert won.
  """
  def ensure_active_key(%Account{} = account) do
    case active_key(account) do
      %Key{} = key -> {:ok, key}
      nil -> create_active_key(account)
    end
  end

  def active_key(%Account{id: account_id}) do
    Repo.one(from(k in Key, where: k.account_id == ^account_id and k.state == :active))
  end

  def key_version(%Account{id: account_id}, version) when is_integer(version) do
    Repo.one(from(k in Key, where: k.account_id == ^account_id and k.version == ^version))
  end

  @doc """
  A 32-byte key for `id` under the account's `key`. `salt` names what it is
  for, so keys for one purpose never equal keys for another. The HKDF info is
  `tenant_id <> <<0>> <> id`.
  """
  def derive_key(%Account{id: account_id} = account, %Key{account_id: account_id} = key, salt, id)
      when is_binary(salt) and is_binary(id) do
    tenant_id = Identity.tenant_id(account)

    with {:ok, shares} <- unwrap_shares(tenant_id, key) do
      {:ok, HKDF.derive(IO.iodata_to_binary(shares), salt, tenant_id <> <<0>> <> id, @key_bytes)}
    end
  end

  @doc """
  Encrypts `plaintext` under the key of `id` (`derive_key/4`), so it opens only
  for the same account, key version, salt and ID.
  """
  def seal(%Account{} = account, %Key{} = key, plaintext, salt, id) do
    with {:ok, derived} <- derive_key(account, key, salt, id), do: {:ok, AEAD.seal(derived, plaintext, "")}
  end

  @doc "Decrypts what `seal/5` returned."
  def open(%Account{} = account, %Key{} = key, sealed, salt, id) do
    with {:ok, derived} <- derive_key(account, key, salt, id), do: AEAD.open(derived, sealed, "")
  end

  defp create_active_key(account) do
    tenant_id = Identity.tenant_id(account)
    version = next_version(account)

    with {:ok, shares} <- wrap_shares(tenant_id, version) do
      %{account_id: account.id, version: version, shares: shares, state: :active}
      |> Key.create_changeset()
      |> Repo.insert()
      |> case do
        {:ok, key} ->
          {:ok, key}

        {:error, %Ecto.Changeset{} = changeset} ->
          case active_key(account) do
            %Key{} = key -> {:ok, key}
            nil -> {:error, changeset}
          end
      end
    end
  end

  defp next_version(%Account{id: account_id}) do
    (Repo.one(from(k in Key, where: k.account_id == ^account_id, select: max(k.version))) || 0) + 1
  end

  defp wrap_shares(tenant_id, version) do
    with {:ok, provider, _key_id} <- wrapping_target() do
      wrap_shares(tenant_id, version, [Map.fetch!(@providers, provider)])
    end
  end

  defp wrap_shares(tenant_id, version, providers) do
    providers
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {provider, index}, {:ok, shares} ->
      plaintext = :crypto.strong_rand_bytes(@share_bytes)

      case provider.wrap(plaintext, share_aad(tenant_id, version, index)) do
        {:ok, share} -> {:cont, {:ok, shares ++ [share]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp unwrap_shares(tenant_id, %Key{version: version, shares: shares}) do
    shares
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {share, index}, {:ok, plaintexts} ->
      with {:ok, provider} <- share_provider(share),
           {:ok, plaintext} <- provider.unwrap(share, share_aad(tenant_id, version, index)) do
        {:cont, {:ok, plaintexts ++ [plaintext]}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp share_provider(%{"provider" => name}) do
    case Map.fetch(@providers, name) do
      {:ok, provider} -> {:ok, provider}
      :error -> {:error, :unknown_share_provider}
    end
  end

  defp share_provider(_share), do: {:error, :unknown_share_provider}

  defp share_aad(tenant_id, version, index) do
    @aad_prefix <> tenant_id <> "|" <> Integer.to_string(version) <> "|" <> Integer.to_string(index)
  end
end
