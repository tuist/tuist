defmodule TuistWeb.ZeroToBazel do
  @moduledoc """
  Zero to Bazel's public site: an indexable landing page at `/zero-to-bazel`
  and the signed-in flow under `/zero-to-bazel/start` and
  `/zero-to-bazel/runs/:id`.
  """
  alias Tuist.Environment

  @path "/zero-to-bazel"

  def path, do: @path

  @doc "The landing page's canonical URL."
  def landing_url, do: Environment.app_url(path: @path)
end
