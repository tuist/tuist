defmodule TuistWeb.GitHubConnectHTML do
  @moduledoc false

  use TuistWeb, :html
  use Noora

  import TuistWeb.SSOLinkHTML, only: [link_frame: 1]

  embed_templates "github_connect_html/*"
end
