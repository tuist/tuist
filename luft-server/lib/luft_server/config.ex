defmodule LuftServer.Config do
  @moduledoc "Runtime configuration, read from the `:luft_server` application environment."

  def tuist_issuer,
    do: :luft_server |> Application.fetch_env!(:tuist_issuer) |> String.trim_trailing("/")

  def oauth_client_id, do: Application.fetch_env!(:luft_server, :oauth_client_id)
  def oauth_client_secret, do: Application.fetch_env!(:luft_server, :oauth_client_secret)

  def public_url,
    do: :luft_server |> Application.fetch_env!(:public_url) |> String.trim_trailing("/")

  def redirect_uri, do: public_url() <> "/auth/callback"

  def req_options, do: Application.get_env(:luft_server, :req_options, [])

  @doc "The OAuth client for ChatGPT subscription sign-in; ChatGPT can't connect without it."
  def chatgpt_client_id, do: Application.get_env(:luft_server, :chatgpt_client_id)

  @doc "Extra Req options for requests to OpenAI (tests route them to `Req.Test`)."
  def openai_req_options, do: Application.get_env(:luft_server, :openai_req_options, [])

  @doc """
  Req options that replace the pinned, SSRF-guarded client for requests to MCP
  servers and their authorization servers. Only tests set them.
  """
  def mcp_req_options, do: Application.get_env(:luft_server, :mcp_req_options, [])

  @doc """
  How long a node reuses Tuist's answer about a sign-in's identity and
  membership (`LuftServer.Tuist.Scope`), which bounds how long a revocation
  takes to apply. Zero asks Tuist every time.
  """
  def scope_cache_ttl_ms, do: Application.get_env(:luft_server, :scope_cache_ttl_ms, 30_000)

  @doc """
  How long one plugin query or action may hold its slot
  (`LuftServer.Plugins.Live`), storage and retries included.
  """
  def plugin_call_ms, do: Application.get_env(:luft_server, :plugin_call_ms, 10_000)

  def cache_provider_metadata?,
    do: Application.get_env(:luft_server, :cache_provider_metadata, true)
end
