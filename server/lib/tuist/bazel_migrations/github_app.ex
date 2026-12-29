defmodule Tuist.BazelMigrations.GitHubApp do
  @moduledoc """
  Zero to Bazel's own GitHub App. The main Tuist app has no `contents`
  permission, so it can't clone a private repository or push a branch.
  Rather than widening it for every account, users install this
  single-purpose app (contents, pull requests and workflows write, metadata
  read) on the one repository they migrate, and can uninstall it once the
  pull request is open.

  The main app still lists the account's repositories, checks the user's own
  GitHub permission and links the project, which GitHub OIDC needs.

  The installation is looked up from GitHub for the repository every time,
  never taken from the setup redirect, whose parameters anyone can forge.
  Tokens are minted per use, scoped to the one repository, and never cached.
  """
  alias Tuist.Environment
  alias Tuist.GitHub.App

  @api_url "https://api.github.com"

  def configured?, do: not is_nil(credentials())

  @doc "Where the user installs the app; GitHub sends them back to the app's setup URL."
  def install_url, do: "https://github.com/apps/#{Environment.zero_to_bazel_github_app_slug()}/installations/new"

  def installed?(repository), do: match?({:ok, _}, installation_id(repository))

  @doc "A token for `repository` alone, with `permissions`."
  def token(repository, permissions) do
    [_owner, name] = String.split(repository, "/")

    with {:ok, installation_id} <- installation_id(repository),
         {:ok, %{token: token}} <-
           App.create_scoped_installation_token(
             %{installation_id: to_string(installation_id), client_url: "https://github.com"},
             [name],
             permissions,
             credentials: credentials(),
             api_url: @api_url
           ) do
      {:ok, token}
    else
      {:error, :not_installed} -> {:error, :not_installed}
      {:error, :not_configured} -> {:error, :not_configured}
      _ -> {:error, :github_unavailable}
    end
  end

  @doc """
  Git environment that clones `repository` read-only. The token travels in
  an HTTP header for that one command, never in a URL or a config file.
  """
  def git_env(repository) do
    with {:ok, token} <- token(repository, %{"contents" => "read"}) do
      header = "AUTHORIZATION: basic " <> Base.encode64("x-access-token:#{token}")

      {:ok,
       %{
         "GIT_CONFIG_COUNT" => "3",
         "GIT_CONFIG_KEY_0" => "http.https://github.com/.extraheader",
         "GIT_CONFIG_VALUE_0" => header,
         "GIT_CONFIG_KEY_1" => "credential.helper",
         "GIT_CONFIG_VALUE_1" => "",
         "GIT_CONFIG_KEY_2" => "http.followRedirects",
         "GIT_CONFIG_VALUE_2" => "false",
         "GIT_TERMINAL_PROMPT" => "0"
       }}
    end
  end

  def api_url, do: @api_url

  defp installation_id(repository) do
    with creds when is_map(creds) <- credentials() || {:error, :not_configured},
         {:ok, jwt} <- App.get_jwt(credentials: creds) do
      case Req.get(
             url: "#{@api_url}/repos/#{repository}/installation",
             headers: [
               {"accept", "application/vnd.github+json"},
               {"authorization", "Bearer #{jwt}"},
               {"x-github-api-version", "2022-11-28"}
             ],
             finch: Tuist.Finch,
             retry: false,
             receive_timeout: 10_000
           ) do
        {:ok, %{status: 200, body: %{"id" => id}}} when is_integer(id) -> {:ok, id}
        {:ok, %{status: 404}} -> {:error, :not_installed}
        _ -> {:error, :github_unavailable}
      end
    end
  end

  defp credentials do
    with id when is_binary(id) <- Environment.zero_to_bazel_github_app_id(),
         key when is_binary(key) <- Environment.zero_to_bazel_github_app_private_key(),
         slug when is_binary(slug) <- Environment.zero_to_bazel_github_app_slug() do
      %{app_id: id, client_id: id, private_key: key, app_name: slug}
    else
      _ -> nil
    end
  end
end
