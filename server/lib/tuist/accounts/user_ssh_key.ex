defmodule Tuist.Accounts.UserSSHKey do
  @moduledoc """
  SSH public keys a user adds to their profile so that plain `ssh tuist.run`
  reaches their accounts' sandboxes. A key's SHA-256 fingerprint is unique
  across users, so the first key an SSH client offers identifies who is
  connecting; the sandbox access rules then decide what they reach.

  Adding or removing a key needs a fresh session, like a passkey, because a
  key is a credential that runs commands in sandboxes, and both send a
  security email.
  """
  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserToken
  alias Tuist.Accounts.Workers.SecurityNotificationWorker
  alias Tuist.Repo

  @max_keys 50
  @min_rsa_bits 2048
  @max_key_bytes 16_384

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "user_ssh_keys" do
    belongs_to :user, User
    field :name, :string
    field :public_key, :string
    field :fingerprint, :string
    field :last_used_at, :utc_datetime
    field :auth_provider, :string
    field :auth_provider_organization_id, :string
    field :auth_organization_id, :integer
    field :mfa_verified_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def max_keys, do: @max_keys

  def list(user) do
    Repo.all(from key in __MODULE__, where: key.user_id == ^user.id, order_by: [asc: key.inserted_at])
  end

  @doc """
  Adds `public_key` (one OpenSSH `authorized_keys` line) to the user. The
  name defaults to the key's comment. Returns `{:error, changeset}` for an
  invalid or already registered key.
  """
  def add(user, session, public_key, name \\ nil) do
    transaction(fn ->
      UserMFA.lock_user(user.id)

      cond do
        not UserMFA.fresh_session?(session, user) ->
          {:error, :reauthentication_required}

        # A key acts for the user in every account they reach, like a CLI
        # device code, so it needs the sign-in their organizations require.
        Accounts.sso_requirement(user, session) != :ok or Accounts.mfa_requirement(user, session) != :ok ->
          {:error, :sign_in_requirement}

        true ->
          insert(user, session, public_key, name)
      end
    end)
  end

  @doc """
  Adds `public_key` for `ssh-key add` in the `ssh tuist.run` lobby, where the
  member signed in with `key`, one of theirs. The new key takes `key`'s
  sign-in, so every connection checks it against the organizations' SSO and
  two-factor rules exactly as it checks `key`: it reaches no more than `key`
  does. Errors as `add/4`, without the fresh-session ones.
  """
  def add_from_key(%__MODULE__{user: %User{} = user} = key, public_key, name \\ nil) do
    transaction(fn ->
      UserMFA.lock_user(user.id)
      insert(user, sign_in(key), public_key, name)
    end)
  end

  defp insert(user, sign_in, public_key, name) do
    if Repo.aggregate(from(key in __MODULE__, where: key.user_id == ^user.id), :count) >= @max_keys do
      {:error, :too_many_keys}
    else
      key = %__MODULE__{
        user_id: user.id,
        auth_provider: sign_in.auth_provider,
        auth_provider_organization_id: sign_in.auth_provider_organization_id,
        auth_organization_id: sign_in.auth_organization_id,
        mfa_verified_at: sign_in.mfa_verified_at
      }

      case key |> changeset(%{public_key: public_key, name: name}) |> Repo.insert() do
        {:ok, key} ->
          SecurityNotificationWorker.enqueue(user, :ssh_key_added)
          {:ok, key}

        {:error, changeset} ->
          {:error, changeset}
      end
    end
  end

  def delete(user, session, id) do
    transaction(fn ->
      UserMFA.lock_user(user.id)

      with true <- UserMFA.fresh_session?(session, user) || {:error, :reauthentication_required},
           {:ok, id} <- Ecto.UUID.cast(id),
           %__MODULE__{} = key <- Repo.get_by(__MODULE__, id: id, user_id: user.id) || {:error, :not_found} do
        Repo.delete!(key)
        SecurityNotificationWorker.enqueue(user, :ssh_key_removed)
        {:ok, key}
      else
        :error -> {:error, :not_found}
        error -> error
      end
    end)
  end

  @doc """
  Removes the user's key whose fingerprint (with or without `SHA256:`) or
  name is `selector`, for `ssh-key rm` in the `ssh tuist.run` lobby. Unlike
  `delete/3` it needs no fresh browser session: the caller already signed in
  with one of the user's keys, and removing one only takes access away.
  """
  def remove(user, selector) when is_binary(selector) do
    selector = String.trim(selector)
    fingerprint = if String.starts_with?(selector, "SHA256:"), do: selector, else: "SHA256:" <> selector

    case Enum.filter(list(user), &(&1.fingerprint == fingerprint or &1.name == selector)) do
      [key] ->
        Repo.delete!(key)
        SecurityNotificationWorker.enqueue(user, :ssh_key_removed)
        {:ok, key}

      [] ->
        {:error, :not_found}

      _ ->
        {:error, :ambiguous}
    end
  end

  @doc """
  Finds the key, with its user, whose fingerprint matches the decoded public
  key an SSH client offered (an `:ssh` public key term).
  """
  def get_by_public_key(public_key) do
    fingerprint = fingerprint(public_key)
    Repo.one(from key in __MODULE__, where: key.fingerprint == ^fingerprint, preload: [:user])
  end

  @doc """
  The sign-in that added `key`, as a session `UserToken` for
  `UserToken.satisfies_sso?/2` and `UserToken.satisfies_mfa?/2`.
  """
  def sign_in(%__MODULE__{} = key) do
    %UserToken{
      user_id: key.user_id,
      auth_provider: key.auth_provider,
      auth_provider_organization_id: key.auth_provider_organization_id,
      auth_organization_id: key.auth_organization_id,
      mfa_verified_at: key.mfa_verified_at
    }
  end

  def touch(%__MODULE__{id: id}) do
    now = DateTime.truncate(Tuist.Time.utc_now(), :second)
    Repo.update_all(from(key in __MODULE__, where: key.id == ^id), set: [last_used_at: now])
    :ok
  end

  def changeset(key, attrs) do
    key
    |> cast(attrs, [:public_key, :name])
    |> validate_required([:public_key])
    |> validate_length(:public_key, max: @max_key_bytes)
    |> parse_public_key()
    |> validate_length(:name, max: 100)
    |> unique_constraint(:fingerprint, error_key: :public_key, message: "is already registered")
  end

  defp parse_public_key(%{valid?: false} = changeset), do: changeset

  defp parse_public_key(changeset) do
    case parse(get_field(changeset, :public_key)) do
      {:ok, key, line, comment} ->
        changeset
        |> put_change(:public_key, line)
        |> put_change(:fingerprint, fingerprint(key))
        |> then(fn cs ->
          if blank?(get_field(cs, :name)), do: put_change(cs, :name, comment || key_type(key)), else: cs
        end)

      {:error, message} ->
        add_error(changeset, :public_key, message)
    end
  end

  @doc """
  Parses one `authorized_keys` line. Returns the decoded key, the line
  without options, and its comment. Only Ed25519, ECDSA and RSA keys of at
  least #{@min_rsa_bits} bits are accepted.
  """
  def parse(line) when is_binary(line) do
    line = String.trim(line)

    if String.contains?(line, ["\n", "\r"]) do
      {:error, "must be a single key"}
    else
      line |> decode() |> parsed()
    end
  end

  def parse(_), do: {:error, "is not a supported OpenSSH public key"}

  defp decode(line) do
    :ssh_file.decode(line, :auth_keys)
  rescue
    _ -> []
  catch
    _, _ -> []
  end

  defp parsed([{key, attrs}]) do
    with :ok <- check_key(key) do
      comment = attrs |> Keyword.get(:comment, ~c"") |> to_string() |> String.trim()
      encoded = [{key, []}] |> :ssh_file.encode(:auth_keys) |> String.trim()
      {:ok, key, encoded, if(comment == "", do: nil, else: comment)}
    end
  end

  defp parsed(_), do: {:error, "is not a supported OpenSSH public key"}

  def fingerprint(key), do: :sha256 |> :ssh.hostkey_fingerprint(key) |> to_string()

  defp check_key({{:ECPoint, _}, {:namedCurve, _}}), do: :ok

  defp check_key({:RSAPublicKey, modulus, _}) do
    if bit_size(:binary.encode_unsigned(modulus)) >= @min_rsa_bits,
      do: :ok,
      else: {:error, "RSA keys must have at least #{@min_rsa_bits} bits"}
  end

  defp check_key(_), do: {:error, "is not a supported key type (use Ed25519, ECDSA or RSA)"}

  defp key_type({{:ECPoint, _}, {:namedCurve, {1, 3, 101, 112}}}), do: "ssh-ed25519"
  defp key_type({{:ECPoint, _}, _}), do: "ecdsa"
  defp key_type({:RSAPublicKey, _, _}), do: "ssh-rsa"

  defp blank?(nil), do: true
  defp blank?(value), do: String.trim(value) == ""

  defp transaction(fun) do
    fn ->
      case fun.() do
        {:error, reason} -> Repo.rollback(reason)
        result -> result
      end
    end
    |> Repo.transaction()
    |> case do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end
end
