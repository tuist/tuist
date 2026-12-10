defmodule Tuist.Sandboxes.Repositories do
  @moduledoc """
  The Git hosts a repository's committed sandbox setup
  (`Tuist.Sandboxes.RepositorySetups`) is read from and its prebuilds clone.

  A repository is named one of two ways, and stored that way:

  - `owner/name`: a github.com repository, read and cloned through the
    account's GitHub App installation. One of the account's projects must be
    connected to it.
  - `<host>/<path>`: a GitLab project, read and cloned with the API token of
    the account's GitLab connection for that instance
    (`Tuist.Runners.GitLab.Connection`, its URL without the scheme as the
    prefix, so `gitlab.com/group/sub/app` or `gitlab.example.com/ios/app`).
    The token needs `read_api` and `read_repository`. GitLab projects connect
    to no Tuist project, so the token's scope is what the account allows.

  `normalize/1` also takes clone URLs (`https://host/path.git`,
  `git@host:path.git`, `ssh://git@host/path.git`), which a CI job has at hand
  (`$CI_PROJECT_URL`, `$BUILDKITE_REPO`).

  A GitLab token is long-lived and not scoped to one repository, so it only
  reaches the builder Macs of prebuilds, which only account administrators
  reach inside (`clone/2`). A member's Mac with no ready prebuild for a
  GitLab project boots without a clone (`member_clone?/1`); `tuist sandbox
  sync` sends the checkout.
  """
  alias Tuist.GitHub.Client
  alias Tuist.KeyValueStore
  alias Tuist.Projects
  alias Tuist.Runners.GitLab
  alias Tuist.Runners.GitLab.Client, as: GitLabClient
  alias Tuist.Sandboxes.Router
  alias Tuist.VCS

  @github ~r"\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}\z"
  # A host (with an optional port) and at least a namespace and a project.
  @gitlab ~r"\A[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9_.][A-Za-z0-9_.+-]*){2,20}\z"
  @lookup_ttl to_timeout(minute: 1)

  @doc """
  The stored form of `input`: `owner/name` for github.com, `<host>/<path>`
  for any other host, from either form or a clone URL. Nil when it is
  neither.
  """
  def normalize(input) when is_binary(input) do
    repository =
      input
      |> String.trim()
      |> strip_url()
      |> String.trim_trailing("/")
      |> String.replace_suffix(".git", "")

    repository =
      case repository do
        "github.com/" <> path -> path
        "www.github.com/" <> path -> path
        other -> other
      end

    if (Regex.match?(@github, repository) or Regex.match?(@gitlab, repository)) and
         ".." not in String.split(repository, "/"),
       do: repository
  end

  def normalize(_input), do: nil

  defp strip_url(input) do
    cond do
      String.contains?(input, "://") ->
        case URI.parse(input) do
          %URI{host: host, port: port, path: path, scheme: scheme} when is_binary(host) and is_binary(path) ->
            host <> port_suffix(scheme, port) <> path

          _other ->
            input
        end

      # scp-like `git@host:path`
      match = Regex.run(~r"\A[A-Za-z0-9._-]+@([A-Za-z0-9.-]+):(.+)\z", input) ->
        [_, host, path] = match
        host <> "/" <> String.trim_leading(path, "/")

      true ->
        input
    end
  end

  # An HTTPS URL's explicit port names the instance; an SSH port does not.
  defp port_suffix("https", port) when is_integer(port) and port != 443, do: ":#{port}"
  defp port_suffix(_scheme, _port), do: ""

  @doc "Whether `input` names a repository in a form `normalize/1` takes."
  def valid?(input), do: not is_nil(normalize(input))

  @doc """
  The repository `input` names, under its canonical name, when the account
  may prepare its sandboxes: a github.com repository one of its projects is
  connected to, or a GitLab project its GitLab connection's API token reads.
  Nil otherwise. The GitLab lookup is cached for a minute.
  """
  def connected(account, input) do
    case normalize(input) do
      nil ->
        nil

      repository ->
        if Regex.match?(@github, repository),
          do: connected_github(account, repository),
          else: connected_gitlab(account.id, repository)
    end
  end

  defp connected_github(account, repository) do
    repository
    |> Projects.projects_by_vcs_repository_full_handle(preload: [:vcs_connection], client_url: "https://github.com")
    |> Enum.find_value(fn project ->
      if project.account_id == account.id, do: project.vcs_connection.repository_full_handle
    end)
  end

  defp connected_gitlab(account_id, repository) do
    case gitlab_project(account_id, repository) do
      {:ok, connection, %{"path_with_namespace" => path}} when is_binary(path) -> prefix(connection) <> "/" <> path
      _none -> nil
    end
  end

  @doc "Whether `repository` (stored form) is on github.com."
  def github?(repository) when is_binary(repository), do: Regex.match?(@github, repository)

  @doc """
  `path` at `reference` (a commit, or `"HEAD"` for the default branch) of
  the repository: `{:ok, content}`, `{:ok, nil}` when it is missing or a
  directory, or `{:error, :unavailable}` when the host could not be read.
  """
  def read_file(account_id, repository, path, reference) do
    if github?(repository),
      do: read_github_file(account_id, repository, path, reference),
      else: read_gitlab_file(account_id, repository, path, reference)
  end

  defp read_github_file(account_id, repository, path, reference) do
    with {:ok, installation} <- VCS.get_github_app_installation_for_account(account_id),
         {:ok, %{token: token}} <- Tuist.GitHub.App.get_installation_token(installation) do
      case Client.get_repository_content(%{repository_full_handle: repository, token: token},
             path: path,
             reference: reference
           ) do
        {:ok, %{content: content}} when is_binary(content) -> {:ok, content}
        {:ok, _directory} -> {:ok, nil}
        {:error, :not_found} -> {:ok, nil}
        {:error, _reason} -> {:error, :unavailable}
      end
    else
      _ -> {:error, :unavailable}
    end
  end

  defp read_gitlab_file(account_id, repository, path, reference) do
    with {:ok, connection, %{"id" => id} = project} <- gitlab_project(account_id, repository),
         {:ok, ref} <- gitlab_ref(project, reference) do
      case GitLabClient.get_file(connection.url, connection.api_token, id, path, ref) do
        {:ok, %{"content" => content, "encoding" => "base64"}} when is_binary(content) ->
          case Base.decode64(content, ignore: :whitespace) do
            {:ok, decoded} -> {:ok, decoded}
            :error -> {:error, :unavailable}
          end

        {:error, :not_found} ->
          {:ok, nil}

        _other ->
          {:error, :unavailable}
      end
    else
      _ -> {:error, :unavailable}
    end
  end

  defp gitlab_ref(%{"default_branch" => branch}, "HEAD") when is_binary(branch), do: {:ok, branch}
  defp gitlab_ref(_project, "HEAD"), do: {:error, :unavailable}
  defp gitlab_ref(_project, reference), do: {:ok, reference}

  @doc """
  The commit at the head of the repository's default branch:
  `{:ok, sha}` or `{:error, :unavailable}`.
  """
  def default_branch_head(account_id, repository) do
    if github?(repository),
      do: github_head(account_id, repository),
      else: gitlab_head(account_id, repository)
  end

  defp github_head(account_id, repository) do
    with {:ok, installation} <- VCS.get_github_app_installation_for_account(account_id),
         {:ok, %{"default_branch" => default}} when is_binary(default) <-
           Client.get_repository(installation, repository),
         {:ok, %{"commit" => %{"sha" => head}}} when is_binary(head) <-
           Client.get_branch(installation, repository, default) do
      {:ok, head}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp gitlab_head(account_id, repository) do
    with {:ok, connection, %{"id" => id, "default_branch" => default}} when is_binary(default) <-
           gitlab_project(account_id, repository),
         {:ok, %{"commit" => %{"id" => head}}} when is_binary(head) <-
           GitLabClient.get_branch(connection.url, connection.api_token, id, default) do
      {:ok, head}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc """
  The URL a prebuild's builder clones the repository from, and the git
  environment that authenticates the clone. github.com gets a token minted
  for that repository's contents alone (`Router.credentials/3`); GitLab the
  connection's API token as the password of HTTP basic auth, which GitLab
  accepts for git over HTTPS. Only for builders: see `member_clone?/1`.
  """
  def clone(account, repository) do
    if github?(repository) do
      url = "https://github.com/" <> repository
      {git_env, _secret} = Router.credentials(account, url, :account)
      {url, git_env}
    else
      case gitlab_connection(account.id, repository) do
        {:ok, connection, path} ->
          header = "AUTHORIZATION: basic " <> Base.encode64("oauth2:" <> connection.api_token)

          {connection.url <> "/" <> path <> ".git",
           %{
             "GIT_CONFIG_COUNT" => "1",
             "GIT_CONFIG_KEY_0" => "http." <> connection.url <> "/.extraheader",
             "GIT_CONFIG_VALUE_0" => header
           }}

        :error ->
          {"https://" <> repository <> ".git", %{}}
      end
    end
  end

  @doc """
  Whether a member's Mac with no ready prebuild clones the repository
  itself (`Tuist.Sandboxes.RepositoryBoot`). Only github.com repositories,
  whose clone token is scoped to the repository and expires within the hour.
  """
  def member_clone?(repository), do: github?(repository)

  # The project at `repository`'s path on the account's GitLab connection
  # whose URL prefixes it, as its API token reads it. Only the project is
  # cached, never the connection and its token.
  defp gitlab_project(account_id, repository) do
    with {:ok, connection, path} <- gitlab_connection(account_id, repository),
         {:ok, project} <-
           KeyValueStore.get_or_update(
             [__MODULE__, :gitlab_project, connection.id, String.downcase(path)],
             [ttl: @lookup_ttl, cache_errors: false],
             fn ->
               case GitLabClient.get_project(connection.url, connection.api_token, path) do
                 {:ok, %{} = project} -> {:ok, Map.take(project, ["id", "path_with_namespace", "default_branch"])}
                 _ -> {:error, :unavailable}
               end
             end
           ) do
      {:ok, connection, project}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp gitlab_connection(account_id, repository) do
    downcased = String.downcase(repository)

    account_id
    |> GitLab.list_connections()
    |> Enum.filter(&(&1.enabled and is_binary(&1.api_token) and &1.api_token != ""))
    |> Enum.find_value(:error, fn connection ->
      prefix = String.downcase(prefix(connection)) <> "/"

      if String.starts_with?(downcased, prefix),
        do: {:ok, connection, binary_part(repository, byte_size(prefix), byte_size(repository) - byte_size(prefix))}
    end)
  end

  defp prefix(connection) do
    %URI{host: host, port: port, path: path} = URI.parse(connection.url)
    host <> port_suffix("https", port) <> String.trim_trailing(path || "", "/")
  end
end
