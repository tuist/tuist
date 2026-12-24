defmodule Atlas.LLMs.LocalTransport do
  @moduledoc """
  Req-compatible Plug that routes atlas's own inference calls through
  `AtlasWeb.InferenceController` in-process, bypassing the public HTTP
  endpoint at `https://atlas.tuist.dev/inference/v1/*`.

  ReqLLM's OpenAI provider merges caller-supplied `req_http_options` into
  `Req.new/1`, and `Atlas.LLMs.PlugAdapter` dispatches the request to a Plug
  instead of the network, without Req's body parsing. `Atlas.LLMs.Runner` uses that
  seam in local mode so agent workflows go straight from the running
  BEAM to `Atlas.Inference.relay_request/3` without a TLS handshake,
  DNS lookup, or ingress hop.

  The plug looks up the profile marked with the requested atlas role
  (`atlas_inference` for chat completions, `atlas_embedding` for
  embeddings), fetches its bound token, and delegates to the same
  controller actions the public API uses. Response shape, streaming
  behavior, and usage accounting stay identical.

  Callers that need a specific role pass it explicitly as
  `{LocalTransport, role: :orbit}`. An explicit role only serves chat
  completions and never falls back to another role's profile.
  """

  @behaviour Plug

  import Ecto.Query
  import Plug.Conn

  alias Atlas.Inference
  alias Atlas.Inference.ModelBinding
  alias Atlas.Inference.Token
  alias Atlas.Repo
  alias AtlasWeb.InferenceController

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, opts) do
    case {fetch_params(conn), Keyword.get(opts, :role)} do
      {:too_large, _role} -> too_large(conn)
      {{:ok, params}, nil} -> call_for_role(conn, role_for_path(conn.path_info), params)
      {{:ok, params}, role} -> call_for_explicit_role(conn, role, params)
    end
  end

  defp call_for_explicit_role(conn, role, params) do
    if chat_completions?(conn.path_info) do
      case Inference.fetch_atlas_role(role) do
        {:ok, binding, token} ->
          params = Map.put(params, "model", binding.name)

          conn
          |> assign(:inference_token, token)
          |> assign(:inference_model_binding, binding)
          |> dispatch(:inference, params)

        {:error, :not_configured} ->
          unavailable(conn, role)
      end
    else
      unavailable(conn, role)
    end
  end

  defp call_for_role(conn, role, params) do
    with %ModelBinding{} = binding <- Inference.get_atlas_profile(role),
         %Token{} = token <- fetch_role_token(binding, role) do
      # The profile marked with the atlas role IS the "default profile"
      # for that role. Callers pass an opaque model identifier through
      # ReqLLM (see `Runner.client_opts/1`); we rewrite it to the
      # binding's real name so the downstream `Inference.model_allowed?/3`
      # check succeeds without the caller having to know which profile
      # is currently default.
      params = Map.put(params, "model", binding.name)

      conn
      |> assign(:inference_token, token)
      |> assign(:inference_model_binding, binding)
      |> dispatch(role, params)
    else
      _ -> unavailable(conn, role)
    end
  end

  defp role_for_path(path) do
    cond do
      chat_completions?(path) -> :inference
      embeddings?(path) -> :embedding
      true -> :inference
    end
  end

  defp chat_completions?(path) do
    path == ["chat", "completions"] or path == ["v1", "chat", "completions"]
  end

  defp embeddings?(path) do
    path == ["embeddings"] or path == ["v1", "embeddings"]
  end

  defp fetch_role_token(%ModelBinding{id: profile_id}, role) do
    role_str = to_string(role)

    Repo.one(
      from t in Token,
        where:
          t.model_binding_id == ^profile_id and
            t.atlas_role == ^role_str and
            t.enabled == true
    )
  end

  defp fetch_params(conn) do
    case conn.body_params do
      # `PlugAdapter` leaves the body unread, and `Plug.Conn.Unfetched` is a map too.
      params when is_map(params) and not is_struct(params) and map_size(params) > 0 ->
        {:ok, params}

      _ ->
        # `read_body/1` stops at 8 MB, the endpoint's limit for the public API.
        case read_body(conn) do
          {:ok, "", _conn} -> {:ok, %{}}
          {:ok, body, _conn} -> {:ok, JSON.decode!(body)}
          {:more, _partial, _conn} -> :too_large
        end
    end
  end

  defp dispatch(conn, :inference, params) do
    InferenceController.chat_completions(conn, params)
  end

  defp dispatch(conn, :embedding, params) do
    InferenceController.embeddings(conn, params)
  end

  defp too_large(conn) do
    send_error(conn, 413, "The request body is over 8 MB.", "invalid_request_error")
  end

  defp unavailable(conn, role) do
    message = "No enabled profile assigned to atlas_#{role}, or no bound token available."
    send_error(conn, 503, message, "server_error")
  end

  defp send_error(conn, status, message, type) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, JSON.encode!(%{error: %{message: message, type: type, code: nil}}))
  end
end
