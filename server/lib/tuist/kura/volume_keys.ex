defmodule Tuist.Kura.VolumeKeys do
  @moduledoc """
  Keys for Kura data volumes encrypted at rest.

  Every Kura replica's data volume is a LUKS2 container built by the
  `kura-volumes.tuist.dev` CSI driver, which asks this module for the
  volume's passphrase whenever the volume is staged on a node.

  A volume passphrase is derived from the account's key (`Tuist.AccountKeys`)
  with salt `"kura-volume-key/v1"` and the volume id, so each volume has its own
  passphrase. Revoking a share prevents future unwraps; it does not close an
  already-open LUKS mapping.
  """
  import Ecto.Query

  alias Tuist.AccountKeys
  alias Tuist.AccountKeys.HKDF
  alias Tuist.AccountKeys.Key
  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Kura.Server
  alias Tuist.Kura.VolumeKeys.MLKEM768
  alias Tuist.Repo

  require Logger

  @volume_key_salt "kura-volume-key/v1"
  @hybrid_transport_info "kura-volume-key-transport/v3"
  @transport_nonce_bytes 12
  @transport_tag_bytes 16
  @x25519_public_key_bytes 32

  @driver "kura-volumes.tuist.dev"
  @audience_prefix "kura-volume-keys.tuist.dev/v2/"
  @node_topology_key "topology.kura-volumes.tuist.dev/node"
  @node_name_extra "authentication.kubernetes.io/node-name"
  @kura_namespace "kura"
  @instance_label "app.kubernetes.io/instance"
  @kubernetes_timeout_ms 5_000
  @child_volume_id_format ~r/\A(pvc-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})-unit-([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\z/
  @volume_id_format ~r/\A[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?\z/

  @doc """
  Issues the passphrase of `volume_id`, sealed to `client_public_key` with the
  transport key behind the pinned `server_public_key` and the ML-KEM-768
  encapsulation key `mlkem_public_key:` (the hybrid v3 transport, `seal/6`),
  to the CSI node plugin presenting `token`, whose audience must name both
  request keys. A request without `mlkem_public_key:` is refused with
  `:v2_transport_refused` after authentication.

  The caller must be the configured node plugin ServiceAccount, its token must
  be bound to a node and minted for the audience naming `client_public_key`,
  and the PersistentVolume must be a `kura-volumes` volume pinned to that node
  whose claim is a live Kura replica's. The
  account is the one whose Kura instance owns the claim.
  """
  def issue(token, volume_id, client_public_key, server_public_key, opts \\ []) do
    mlkem_public_key = Keyword.get(opts, :mlkem_public_key)

    with :ok <- validate_volume_id(volume_id),
         :ok <- validate_public_key(client_public_key),
         :ok <- validate_mlkem_public_key(mlkem_public_key),
         {:ok, {_public, static_private} = transport_key} <- transport_key(server_public_key),
         # Rejects low-order keys before any TokenReview.
         {:ok, _static_shared} <- shared_secret(client_public_key, static_private),
         :ok <- ensure_available(),
         {:ok, node_name} <- authenticate(token, audience(client_public_key, mlkem_public_key)),
         :ok <- ensure_transport_allowed(mlkem_public_key, "volume #{volume_id} on node #{node_name}"),
         {:ok, claim_ref, parent_id} <- authorize_volume(volume_id, node_name),
         {:ok, account} <- claim_account(claim_ref, parent_id),
         {:ok, tenant_key} <- tenant_key(account, Keyword.get(opts, :key_version)),
         {:ok, passphrase} <- volume_passphrase(account, tenant_key, volume_id),
         {:ok, sealed} <-
           seal(passphrase, volume_id, tenant_key.version, client_public_key, transport_key, mlkem_public_key) do
      Logger.info(
        "[Kura.VolumeKeys] issued key version #{tenant_key.version} of account #{account.id} for volume #{volume_id} on node #{node_name}"
      )

      {:ok, Map.put(sealed, :key_version, tenant_key.version)}
    end
  end

  @doc """
  The 32-byte passphrase of `volume_id` under `tenant_key`.
  """
  def volume_passphrase(%Account{} = account, %Key{} = tenant_key, volume_id) when is_binary(volume_id),
    do: AccountKeys.derive_key(account, tenant_key, @volume_key_salt, volume_id)

  @doc """
  The token audience that authorizes a request for `client_public_key` and
  `mlkem_public_key`: the hash covers both, so a TLS terminator can neither
  swap the ML-KEM key nor drop it without failing authentication.
  """
  def audience(client_public_key, mlkem_public_key \\ nil),
    do:
      @audience_prefix <>
        Base.encode16(:crypto.hash(:sha256, client_public_key <> (mlkem_public_key || "")), case: :lower)

  @doc """
  Seals `passphrase` of `key_version` to the holder of the X25519 private key
  behind `client_public_key`, authenticated by the static `{public, private}`
  transport key and an ML-KEM-768 shared secret encapsulated to
  `mlkem_public_key` (`hybrid_sealing_key/1`); the result carries
  `mlkem_ciphertext`. See `TuistWeb.Internal.KuraVolumeKeysController` for
  the format.
  """
  def seal(
        passphrase,
        volume_id,
        key_version,
        client_public_key,
        {static_public_key, static_private_key},
        mlkem_public_key
      ) do
    {ephemeral_public_key, ephemeral_private_key} = :crypto.generate_key(:ecdh, :x25519)

    with {:ok, ephemeral_shared} <- shared_secret(client_public_key, ephemeral_private_key),
         {:ok, static_shared} <- shared_secret(client_public_key, static_private_key),
         {:ok, sealing_key, extra} <-
           sealing_key(
             ephemeral_shared,
             static_shared,
             ephemeral_public_key,
             client_public_key,
             static_public_key,
             mlkem_public_key
           ) do
      nonce = :crypto.strong_rand_bytes(@transport_nonce_bytes)
      aad = volume_id <> <<0>> <> Integer.to_string(key_version)

      {ciphertext, tag} =
        :crypto.crypto_one_time_aead(:aes_256_gcm, sealing_key, nonce, passphrase, aad, @transport_tag_bytes, true)

      {:ok, Map.merge(%{ephemeral_public_key: ephemeral_public_key, nonce: nonce, ciphertext: ciphertext <> tag}, extra)}
    end
  end

  @doc """
  The AES-256-GCM key of the hybrid v3 transport:

      HKDF-SHA256(ikm = mlkem_shared || ephemeral_shared || static_shared,
                  salt = ephemeral_public || client_public || server_public
                         || mlkem_public_key || mlkem_ciphertext,
                  info = "kura-volume-key-transport/v3", length = 32)

  It stays secret while either ML-KEM-768 or X25519 holds, and the salt binds
  every public value of the exchange. The Go clients derive the same bytes;
  both test suites pin it to one vector.
  """
  def hybrid_sealing_key(%{
        mlkem_shared: mlkem_shared,
        ephemeral_shared: ephemeral_shared,
        static_shared: static_shared,
        ephemeral_public: ephemeral_public,
        client_public: client_public,
        server_public: server_public,
        mlkem_public_key: mlkem_public_key,
        mlkem_ciphertext: mlkem_ciphertext
      }) do
    HKDF.derive(
      mlkem_shared <> ephemeral_shared <> static_shared,
      ephemeral_public <> client_public <> server_public <> mlkem_public_key <> mlkem_ciphertext,
      @hybrid_transport_info,
      32
    )
  end

  defp sealing_key(ephemeral_shared, static_shared, ephemeral_public, client_public, server_public, mlkem_public_key) do
    with {:ok, mlkem_shared, mlkem_ciphertext} <- MLKEM768.encapsulate(mlkem_public_key) do
      key =
        hybrid_sealing_key(%{
          mlkem_shared: mlkem_shared,
          ephemeral_shared: ephemeral_shared,
          static_shared: static_shared,
          ephemeral_public: ephemeral_public,
          client_public: client_public,
          server_public: server_public,
          mlkem_public_key: mlkem_public_key,
          mlkem_ciphertext: mlkem_ciphertext
        })

      {:ok, key, %{mlkem_ciphertext: mlkem_ciphertext}}
    end
  end

  @doc """
  Refuses a request without `mlkem_public_key`, logging `subject`. Called
  after authentication, so `subject` names a verified node and the refusal is
  a 400, never a 401.
  """
  def ensure_transport_allowed(nil, subject) do
    Logger.warning("[Kura.VolumeKeys] refused a key request without an ML-KEM key for #{subject}: v3 is required")
    {:error, :v2_transport_refused}
  end

  def ensure_transport_allowed(_mlkem_public_key, _subject), do: :ok

  @doc "Validates an optional ML-KEM-768 encapsulation key before any TokenReview."
  def validate_mlkem_public_key(nil), do: :ok
  def validate_mlkem_public_key(mlkem_public_key), do: MLKEM768.validate(mlkem_public_key)

  # OpenSSL refuses to derive from a low-order point, whose shared secret would
  # be all zeros; both outcomes are rejected.
  defp shared_secret(client_public_key, private_key) do
    case :crypto.compute_key(:ecdh, client_public_key, private_key, :x25519) do
      <<0::256>> -> {:error, :invalid_public_key}
      shared -> {:ok, shared}
    end
  rescue
    ErlangError -> {:error, :invalid_public_key}
  end

  defp transport_key(<<_::binary-size(@x25519_public_key_bytes)>> = server_public_key) do
    case Environment.kura_volume_transport_keys() do
      [] ->
        Logger.error("[Kura.VolumeKeys] transport keys are not configured; refusing to issue volume keys")
        {:error, :transport_keys_unavailable}

      keys ->
        case List.keyfind(keys, server_public_key, 0) do
          {_public, _private} = key -> {:ok, key}
          nil -> {:error, :unknown_server_public_key}
        end
    end
  end

  defp transport_key(_server_public_key), do: {:error, :invalid_server_public_key}

  defp validate_volume_id(volume_id) when is_binary(volume_id) do
    if Regex.match?(@volume_id_format, volume_id), do: :ok, else: {:error, :invalid_volume_id}
  end

  defp validate_volume_id(_volume_id), do: {:error, :invalid_volume_id}

  defp validate_public_key(<<_::binary-size(@x25519_public_key_bytes)>>), do: :ok
  defp validate_public_key(_public_key), do: {:error, :invalid_public_key}

  defp ensure_available do
    if AccountKeys.available?() do
      :ok
    else
      Logger.error("[Kura.VolumeKeys] root keys are not configured; refusing to issue volume keys")
      {:error, :root_keys_unavailable}
    end
  end

  defp authenticate(token, audience) when is_binary(token) and token != "" do
    expected_username = Environment.kura_volumes_csi_node_username()

    case Client.create_bound_token_review(token, audience, timeout: @kubernetes_timeout_ms) do
      {:ok, %{username: ^expected_username, extra: %{@node_name_extra => [node_name]}}}
      when is_binary(node_name) and node_name != "" ->
        {:ok, node_name}

      {:ok, _user} ->
        {:error, :unauthenticated}

      {:error, :unauthenticated} ->
        {:error, :unauthenticated}

      {:error, reason} ->
        {:error, {:kubernetes, reason}}
    end
  end

  defp authenticate(_token, _audience), do: {:error, :unauthenticated}

  # A child identity embeds its parent permanently. Authorization follows the
  # live parent PV/PVC on every reopen; derivation and sealing still use the FULL
  # child identity. Trusted CSI may create children only for explicitly opted-in
  # parents. No new Kubernetes identity or caller-selected tenant is accepted.
  defp authorize_volume(volume_id, node_name) do
    with {:ok, parent_id, child?} <- parent_identity(volume_id) do
      case Client.get_persistent_volume(parent_id, timeout: @kubernetes_timeout_ms) do
        {:ok, volume} ->
          with :ok <- authorize_child(volume, child?),
               {:ok, claim_ref} <- volume_claim(volume, parent_id, node_name) do
            {:ok, claim_ref, parent_id}
          end

        {:error, :not_found} ->
          {:error, :volume_not_found}

        {:error, reason} ->
          {:error, {:kubernetes, reason}}
      end
    end
  end

  defp parent_identity(volume_id) do
    case Regex.run(@child_volume_id_format, volume_id) do
      [_, parent_id, _unit_id] ->
        {:ok, parent_id, true}

      nil ->
        if String.contains?(volume_id, "-unit-"),
          do: {:error, :invalid_volume_id},
          else: {:ok, volume_id, false}
    end
  end

  defp authorize_child(_volume, false), do: :ok

  defp authorize_child(volume, true) do
    if get_in(volume, ["spec", "csi", "volumeAttributes", "borrowed_units"]) == "v1",
      do: :ok,
      else: {:error, :forbidden}
  end

  defp volume_claim(%{"spec" => %{"csi" => csi, "claimRef" => claim_ref} = spec}, volume_id, node_name) do
    terms = get_in(spec, ["nodeAffinity", "required", "nodeSelectorTerms"])

    if csi["driver"] == @driver and csi["volumeHandle"] == volume_id and pinned_to_node?(terms, node_name) and
         claim_ref["namespace"] == @kura_namespace and present?(claim_ref["name"]) and present?(claim_ref["uid"]) do
      {:ok, claim_ref}
    else
      {:error, :forbidden}
    end
  end

  defp volume_claim(_volume, _volume_id, _node_name), do: {:error, :forbidden}

  # Node selector terms are ORed, so every term has to pin the node.
  defp pinned_to_node?([_ | _] = terms, node_name) do
    Enum.all?(terms, fn term ->
      term
      |> Map.get("matchExpressions", [])
      |> Enum.any?(&match?(%{"key" => @node_topology_key, "operator" => "In", "values" => [^node_name]}, &1))
    end)
  end

  defp pinned_to_node?(_terms, _node_name), do: false

  defp claim_account(%{"name" => claim_name, "uid" => claim_uid}, volume_id) do
    case Client.get_persistent_volume_claim(@kura_namespace, claim_name, timeout: @kubernetes_timeout_ms) do
      {:ok, claim} ->
        with %{"metadata" => %{"uid" => ^claim_uid, "labels" => %{@instance_label => instance}}, "spec" => spec}
             when is_binary(instance) <- claim,
             ^volume_id <- spec["volumeName"],
             %Account{} = account <- instance_account(instance) do
          {:ok, account}
        else
          _ -> {:error, :forbidden}
        end

      {:error, :not_found} ->
        {:error, :forbidden}

      {:error, reason} ->
        {:error, {:kubernetes, reason}}
    end
  end

  defp instance_account(instance) do
    account_ids =
      Repo.all(
        from(s in Server,
          where: s.provisioner_node_ref == ^instance and s.status != :destroyed,
          distinct: true,
          select: s.account_id
        )
      )

    case account_ids do
      [account_id] -> Repo.get(Account, account_id)
      _ -> nil
    end
  end

  defp tenant_key(account, nil), do: AccountKeys.ensure_active_key(account)

  defp tenant_key(account, version) when is_integer(version) do
    case AccountKeys.key_version(account, version) do
      %Key{} = key -> {:ok, key}
      nil -> {:error, :key_version_not_found}
    end
  end

  defp present?(value), do: is_binary(value) and value != ""
end
