defmodule TuistWeb.Internal.SandboxNodeKeysController do
  @moduledoc """
  `POST /_internal/sandboxes/node-key`: hands a Linux sandbox node's init
  container the key of the node's encrypted `/data/sandboxes`
  (`Tuist.Sandboxes.NodeKeys`).

  ## Request

      Authorization: Bearer <ServiceAccount token>
      {"public_key": "<base64 X25519 public key>", "server_public_key": "<base64 X25519 public key>"}

  The token is one the sandboxd ServiceAccount minted for its own pod with the
  single audience `sandbox-node-keys.tuist.dev/v1/<lowercase hex SHA-256 of
  public_key>`. The node is the one the token is bound to; the request cannot
  name another.

  ## Response

      200 {"key_version": 1, "ephemeral_public_key": "<base64>", "nonce": "<base64>", "ciphertext": "<base64>"}

  Sealed exactly as `TuistWeb.Internal.KuraVolumeKeysController` documents,
  with `"sandbox-node/" <> node_name` in place of the volume id in the AAD:
  `aad = "sandbox-node/<node>" || 0x00 || decimal key_version`. An optional
  `"mlkem_public_key"` selects the hybrid v3 transport the same way: the
  audience then names the SHA-256 of `public_key || mlkem_public_key`, and the
  response adds `"mlkem_ciphertext"`. With `TUIST_KEY_TRANSPORT_REQUIRE_V3` on,
  an authenticated request without it gets 400 `v2_transport_refused`.

  ## Errors

  `{"error": "<code>"}`: 400 `invalid_public_key`, `invalid_server_public_key`,
  `unknown_server_public_key`, `invalid_mlkem_public_key`, `v2_transport_refused`; 401 `unauthenticated`; 429 `rate_limited`;
  503 `unavailable`.
  """
  use TuistWeb, :controller

  alias Tuist.Sandboxes.NodeKeys
  alias TuistWeb.Internal.KuraVolumeKeysController
  alias TuistWeb.RateLimit

  require Logger

  @rate_limit 600

  def create(conn, params) do
    with {:allow, _count} <- rate_limit(conn),
         {:ok, public_key} <- public_key(params, "public_key", :invalid_public_key),
         {:ok, server_public_key} <- public_key(params, "server_public_key", :invalid_server_public_key),
         {:ok, mlkem_public_key} <- KuraVolumeKeysController.mlkem_public_key(params),
         {:ok, sealed} <- NodeKeys.issue(bearer_token(conn), public_key, server_public_key, mlkem_public_key) do
      json(conn, KuraVolumeKeysController.sealed_response(sealed))
    else
      {:deny, _retry_after} -> error(conn, :too_many_requests, "rate_limited")
      {:error, reason} -> error_response(conn, reason)
    end
  end

  defp error_response(conn, reason)
       when reason in [
              :invalid_public_key,
              :invalid_server_public_key,
              :unknown_server_public_key,
              :invalid_mlkem_public_key,
              :v2_transport_refused
            ], do: error(conn, :bad_request, Atom.to_string(reason))

  defp error_response(conn, :unauthenticated), do: error(conn, :unauthorized, "unauthenticated")

  defp error_response(conn, reason) do
    Logger.error("[Sandboxes.NodeKeys] failed to issue a node key: #{inspect(reason)}")
    error(conn, :service_unavailable, "unavailable")
  end

  defp error(conn, status, code) do
    conn
    |> put_status(status)
    |> json(%{error: code})
  end

  defp rate_limit(conn) do
    # Keyed on the peer, not forwarding headers, as for Kura volume keys.
    peer = conn.remote_ip |> :inet.ntoa() |> to_string()
    RateLimit.hit("sandbox_node_keys:ip:#{peer}", limit: @rate_limit, window: to_timeout(minute: 1))
  end

  defp public_key(params, field, error) do
    with encoded when is_binary(encoded) <- params[field],
         {:ok, <<_::binary-size(32)>> = public_key} <- Base.decode64(encoded) do
      {:ok, public_key}
    else
      _ -> {:error, error}
    end
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      _ -> nil
    end
  end
end
