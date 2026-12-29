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
  by Kura's root keys (`Tuist.AccountKeys.TuistRootShareProvider`) with the AAD
  `"sandbox-node-key/v1|" <> node_name <> "|" <> version`.

  A node's key is 32 random bytes created on its first request. It is per node,
  not per account: one filesystem holds every account's sandboxes on that node.
  Per-account keys apply to archives, which leave the node.

  Issuance reuses Kura's end-to-end transport (`Tuist.Kura.VolumeKeys.seal/6`):
  the caller's token must be a sandbox ServiceAccount's, bound to a node and
  minted for the audience naming the request's public key (a macOS token must
  also be the host's live control Pod's on a darwin Node), and the key is
  sealed with the context `"sandbox-node/" <> node_name`. Kura volume ids
  cannot contain `/`, so a sandbox key never opens as a Kura passphrase or the
  reverse. The node comes from the token alone. The request must carry an
  ML-KEM-768 key for the hybrid v3 seal, and its audience names both keys; one
  without it is refused after authentication.

  Root rotation: `Tuist.AccountKeys.Rotation` rewraps Kura tenant keys
  only. Rewrap these rows too before retiring a root, or every sandbox node
  loses its data on its next restart.
  """
  import Ecto.Query

  alias Tuist.AccountKeys
  alias Tuist.AccountKeys.TuistRootShareProvider
  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Kura.VolumeKeys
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
  @node_uid_extra "authentication.kubernetes.io/node-uid"
  @pod_uid_extra "authentication.kubernetes.io/pod-uid"
  @pod_name_extra "authentication.kubernetes.io/pod-name"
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
         {:ok, node_name, service_account} <- authenticate(token, audience(client_public_key, mlkem_public_key)),
         :ok <- VolumeKeys.ensure_transport_allowed(mlkem_public_key, "sandbox node #{node_name}"),
         {:ok, node_key} <- ensure_key(node_name),
         {:ok, key} <- unwrap(node_key),
         {:ok, sealed} <-
           VolumeKeys.seal(key, context(node_name), node_key.version, client_public_key, transport_key, mlkem_public_key) do
      Logger.info(
        "[Sandboxes.NodeKeys] issued key version #{node_key.version} for node #{node_name} to #{service_account}"
      )

      {:ok, Map.put(sealed, :key_version, node_key.version)}
    end
  end

  @doc """
  The token audience that authorizes a request for `client_public_key` and
  `mlkem_public_key` (see `VolumeKeys.audience/2`).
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
      not AccountKeys.available?() ->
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
    linux = Environment.sandboxd_service_account_username()
    macos = "system:serviceaccount:#{Environment.sandboxes_namespace()}:#{@macos_service_account}"

    case Client.create_bound_token_review(token, audience, timeout: @kubernetes_timeout_ms) do
      {:ok, %{username: ^linux, extra: %{@node_name_extra => [node_name]}}}
      when is_binary(node_name) and node_name != "" ->
        {:ok, node_name, linux}

      {:ok, %{username: ^macos, extra: %{@node_name_extra => [node_name]} = extra}}
      when is_binary(node_name) and node_name != "" ->
        with :ok <- verify_macos_control_pod(extra, node_name), do: {:ok, node_name, macos}

      {:ok, _user} ->
        {:error, :unauthenticated}

      {:error, :unauthenticated} ->
        {:error, :unauthenticated}

      {:error, reason} ->
        {:error, {:kubernetes, reason}}
    end
  end

  defp authenticate(_token, _audience), do: {:error, :unauthenticated}

  # Linux and macOS nodes share one key namespace, so the macOS ServiceAccount
  # gets a key only as its host's live sandbox control Pod on a darwin Node:
  # the checks `TuistWeb.SandboxNodesController` makes before a macOS host's
  # control connection. Without them a Pod running as that ServiceAccount on
  # a Linux node would get the Linux node's key.
  defp verify_macos_control_pod(extra, node_name) do
    with [node_uid] when is_binary(node_uid) <- extra[@node_uid_extra],
         [pod_uid] when is_binary(pod_uid) <- extra[@pod_uid_extra],
         [pod_name] when is_binary(pod_name) <- extra[@pod_name_extra],
         {:ok, node} <- Client.get_node(node_name, timeout: @kubernetes_timeout_ms),
         {:ok, pod} <- Client.get_pod(Environment.sandboxes_namespace(), pod_name),
         true <- get_in(node, ["metadata", "uid"]) == node_uid,
         true <- get_in(node, ["metadata", "labels", "kubernetes.io/os"]) == "darwin",
         true <- get_in(pod, ["metadata", "uid"]) == pod_uid,
         true <- get_in(pod, ["metadata", "labels", "tuist.dev/macos-sandbox-role"]) == "control",
         true <- is_nil(get_in(pod, ["metadata", "deletionTimestamp"])) do
      :ok
    else
      _ ->
        Logger.warning("[Sandboxes.NodeKeys] refused a macOS sandbox token for node #{node_name}: not its control Pod")
        {:error, :unauthenticated}
    end
  end
end
