defmodule LuftServer.Secrets do
  @moduledoc """
  The server's base secret (`SECRET_KEY_BASE`), from which sessions, agent
  journals, stored credentials, runner credentials and native access tokens
  derive their keys.

  Domain modules read it here instead of from the endpoint's configuration, so
  schemas and contexts do not depend on `LuftServerWeb`. Configuration sets it
  beside the endpoint's `secret_key_base`, to the same value.
  """

  @spec key_base() :: String.t()
  def key_base, do: Application.fetch_env!(:luft_server, :secret_key_base)
end
