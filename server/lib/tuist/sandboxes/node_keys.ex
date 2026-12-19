defmodule Tuist.Sandboxes.NodeKeys do
  @moduledoc """
  Keys for sandbox nodes' encrypted sandbox stores.

  A Linux node keeps its sandboxes (guest disks, memory images, command output)
  in one LUKS2 container that the sandboxd DaemonSet's init container opens
  with `provision-sandbox-filesystem` before the daemon starts. A macOS host
  keeps them on an encrypted APFS volume that tart-kubelet unlocks with a token
  bound to the host's sandbox control Pod (the `tuist-macos-sandboxd`
  ServiceAccount; see "Encrypted store" in
  `infra/tart-kubelet/macos-sandboxes.md`). Both ask this module for the
  node's key every time they open the store; the key lives only here, wrapped
  by Kura's root keys (`Tuist.Kura.VolumeKeys.TuistRootShareProvider`) with the AAD
  `"sandbox-node-key/v1|" <> node_name <> "|" <> version`.

  A node's key is 32 random bytes created on its first request. It is per node,
  not per account: one filesystem holds every account's sandboxes on that node.
  Per-account keys apply to archives, which leave the node.

  Issuance reuses Kura's end-to-end transport (`Tuist.Kura.VolumeKeys.seal/5`):
  the caller's token must be a sandbox ServiceAccount's, bound to a node and
  minted for the audience naming the request's public key, and the key is
  sealed with the context `"sandbox-node/" <> node_name`. Kura volume ids
  cannot contain `/`, so a sandbox key never opens as a Kura passphrase or the
  reverse. The node comes from the token alone. A request that carries an
  ML-KEM-768 key gets the hybrid v3 seal, and its audience names both keys;
  one without it is refused once `TUIST_KEY_TRANSPORT_REQUIRE_V3` is on.

  Root rotation: `Tuist.Kura.VolumeKeys.Rotation` rewraps Kura tenant keys
  only. Rewrap these rows too before retiring a root, or every sandbox node
  loses its data on its next restart.
  """
  import Ecto.Query

  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Kura.VolumeKeys
  alias Tuist.Kura.VolumeKeys.TuistRootShareProvider
  alias Tuist.Repo
  alias Tuist.Sandboxes.NodeKey

  require Logger

  @key_bytes 32
  @aad_prefix "sandbox-node-key/v1|"
  @audience_prefix "sandbox-node-keys.tuist.dev/v1/"
  @node_name_extra "authentication.kubernetes.io/node-name"
  # A host can only bind its tokens to Pods on its own Node (the tart-kubelet
  # admission policy), so the node name in a macOS token is the host's.
  @macos_service_account "tuist-macos-sandboxd"
  @kubernetes_timeout_ms 5_000

  @doc """
  Returns the node's key sealed to `client_public_key`, as
  `%{key_version, ephemeral_public_key, nonce, ciphertext}`.
  See `TuistWeb.Internal.SandboxNodeKeysController` for the wire format.
  """
  def issue(token, client_public_key, server_public_key, mlkem_public_key \\ nil) do
    with {:ok, transport_key} <- transport_key(server_public_key),
         :ok <- validate_public_key(client_public_key),
         :ok <- VolumeKeys.validate_mlkem_public_key(mlkem_public_key),
         :ok <- ensure_available(),
         {:ok, node_name} <- authenticate(token, audience(client_public_key, mlkem_public_key)),
         :ok <- VolumeKeys.ensure_transport_allowed(mlkem_public_key, "sandbox node #{node_name}"),
         {:ok, node_key} <- ensure_key(node_name),
         {:ok, key} <- unwrap(node_key),
         {:ok, sealed} <-
           VolumeKeys.seal(key, context(node_name), node_key.version, client_public_key, transport_key, mlkem_public_key) do
      Logger.info(
        "[Sandboxes.NodeKeys] issued key version #{node_key.version} for node #{node_name} over #{VolumeKeys.transport_name(mlkem_public_key)}"
      )

      {:ok, Map.put(sealed, :key_version, node_key.version)}
    end
  end

  @doc """
  The token audience that authorizes a request for `client_public_key` and,
  in the hybrid transport, `mlkem_public_key` (see `VolumeKeys.audience/2`).
  """
  def audience(client_public_key, mlkem_public_key \\ nil),
    do:
      @audience_prefix <>
        Base.encode16(:crypto.hash(:sha256, client_public_key <> (mlkem_public_key || "")), case: :lower)

  @doc "The sealing context (AAD prefix) of `node_name`'s key."
  def context(node_name), do: "sandbox-node/" <> node_name

  @doc """
  The node's newest key version, creating version 1 on the first call.
  Concurrent first calls converge on whichever insert won.
  """
  def ensure_key(node_name) when is_binary(node_name) do
    case latest_key(node_name) do
      %NodeKey{} = key -> {:ok, key}
      nil -> create_key(node_name)
    end
  end

  @doc "The 32-byte key of `node_key`."
  def unwrap(%NodeKey{node_name: node_name, version: version, share: share}) do
    case TuistRootShareProvider.unwrap(share, aad(node_name, version)) do
      {:ok, <<_::binary-size(@key_bytes)>> = key} -> {:ok, key}
      {:ok, _other} -> {:error, :malformed_share}
      {:error, _} = error -> error
    end
  end

  defp latest_key(node_name) do
    Repo.one(from(k in NodeKey, where: k.node_name == ^node_name, order_by: [desc: k.version], limit: 1))
  end

  defp create_key(node_name) do
    with {:ok, share} <- TuistRootShareProvider.wrap(:crypto.strong_rand_bytes(@key_bytes), aad(node_name, 1)) do
      %{node_name: node_name, version: 1, share: share}
      |> NodeKey.create_changeset()
      |> Repo.insert()
      |> case do
        {:ok, key} ->
          {:ok, key}

        {:error, %Ecto.Changeset{} = changeset} ->
          case latest_key(node_name) do
            %NodeKey{} = key -> {:ok, key}
            nil -> {:error, changeset}
          end
      end
    end
  end

  defp aad(node_name, version), do: @aad_prefix <> node_name <> "|" <> Integer.to_string(version)

  defp transport_key(<<_::binary-size(32)>> = server_public_key) do
    case Environment.kura_volume_transport_keys() do
      [] ->
        Logger.error("[Sandboxes.NodeKeys] transport keys are not configured; refusing to issue node keys")
        {:error, :transport_keys_unavailable}

      keys ->
        case List.keyfind(keys, server_public_key, 0) do
          {_public, _private} = key -> {:ok, key}
          nil -> {:error, :unknown_server_public_key}
        end
    end
  end

  defp transport_key(_server_public_key), do: {:error, :invalid_server_public_key}

  # Rejects malformed and low-order keys before any TokenReview.
  defp validate_public_key(<<_::binary-size(32)>> = public_key) do
    {_public, private} = :crypto.generate_key(:ecdh, :x25519)

    case :crypto.compute_key(:ecdh, public_key, private, :x25519) do
      <<0::256>> -> {:error, :invalid_public_key}
      _shared -> :ok
    end
  rescue
    ErlangError -> {:error, :invalid_public_key}
  end

  defp validate_public_key(_public_key), do: {:error, :invalid_public_key}

  defp ensure_available do
    cond do
      not VolumeKeys.available?() ->
        Logger.error("[Sandboxes.NodeKeys] root keys are not configured; refusing to issue node keys")
        {:error, :root_keys_unavailable}

      is_nil(Environment.sandboxd_service_account_username()) ->
        Logger.error("[Sandboxes.NodeKeys] the sandboxd ServiceAccount is not configured; refusing to issue node keys")
        {:error, :service_account_unavailable}

      true ->
        :ok
    end
  end

  defp authenticate(token, audience) when is_binary(token) and token != "" do
    usernames = [
      Environment.sandboxd_service_account_username(),
      "system:serviceaccount:#{Environment.sandboxes_namespace()}:#{@macos_service_account}"
    ]

    case Client.create_bound_token_review(token, audience, timeout: @kubernetes_timeout_ms) do
      {:ok, %{username: username, extra: %{@node_name_extra => [node_name]}}}
      when is_binary(node_name) and node_name != "" ->
        if username in usernames, do: {:ok, node_name}, else: {:error, :unauthenticated}

      {:ok, _user} ->
        {:error, :unauthenticated}

      {:error, :unauthenticated} ->
        {:error, :unauthenticated}

      {:error, reason} ->
        {:error, {:kubernetes, reason}}
    end
  end

  defp authenticate(_token, _audience), do: {:error, :unauthenticated}
end
