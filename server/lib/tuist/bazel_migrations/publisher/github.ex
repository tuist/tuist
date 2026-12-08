defmodule Tuist.BazelMigrations.Publisher.GitHub do
  @moduledoc """
  Publishes through GitHub's Git Data API with a token of Zero to Bazel's own
  GitHub App (`Tuist.BazelMigrations.GitHubApp`), covering the one repository
  with `contents`, `pull_requests` and `workflows` write (the pull request
  adds a workflow file, which GitHub refuses without `workflows`). Publishing again moves the branch to the new commit and
  reuses an open pull request from it, so a retried job opens no second one.
  """
  @behaviour Tuist.BazelMigrations.Publisher

  alias Tuist.BazelMigrations.GitHubApp
  alias Tuist.BazelMigrations.Publisher

  @impl true
  def publish(migration, files, pr) do
    [owner, _name] = String.split(migration.repository, "/")
    branch = Publisher.branch(migration)

    with {:ok, token} <-
           GitHubApp.token(migration.repository, %{
             "contents" => "write",
             "pull_requests" => "write",
             "workflows" => "write"
           }),
         api = {GitHubApp.api_url(), migration.repository, token},
         {:ok, 200, %{"tree" => %{"sha" => base_tree}}} <- request(api, :get, "/git/commits/#{migration.base_sha}"),
         {:ok, 201, %{"sha" => tree}} <- request(api, :post, "/git/trees", %{base_tree: base_tree, tree: entries(files)}),
         {:ok, 201, %{"sha" => commit}} <-
           request(api, :post, "/git/commits", %{message: pr.title, tree: tree, parents: [migration.base_sha]}),
         :ok <- put_branch(api, branch, commit),
         {:ok, url} <- pull_request(api, owner, branch, migration.base_branch, pr) do
      {:ok, %{branch: branch, url: url}}
    else
      {:ok, status, body} -> {:error, {:github, status, body["message"]}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp put_branch(api, branch, commit) do
    case request(api, :post, "/git/refs", %{ref: "refs/heads/#{branch}", sha: commit}) do
      {:ok, 201, _} ->
        :ok

      {:ok, 422, _} ->
        case request(api, :patch, "/git/refs/heads/#{branch}", %{sha: commit, force: true}) do
          {:ok, 200, _} -> :ok
          other -> other
        end

      other ->
        other
    end
  end

  defp pull_request(api, owner, branch, base, pr) do
    case request(api, :get, "/pulls?state=open&head=#{URI.encode_www_form("#{owner}:#{branch}")}") do
      {:ok, 200, [%{"html_url" => url} | _]} ->
        {:ok, url}

      {:ok, 200, []} ->
        case request(api, :post, "/pulls", %{title: pr.title, body: pr.body, head: branch, base: base}) do
          {:ok, 201, %{"html_url" => url}} -> {:ok, url}
          other -> other
        end

      other ->
        other
    end
  end

  defp entries(files) do
    Enum.map(files, fn {path, content} -> %{path: path, mode: "100644", type: "blob", content: content} end)
  end

  defp request({api_url, repository, token}, method, path, body \\ nil) do
    opts = [
      method: method,
      url: "#{api_url}/repos/#{repository}#{path}",
      headers: [{"authorization", "Bearer #{token}"}, {"accept", "application/vnd.github+json"}],
      retry: false,
      receive_timeout: 30_000
    ]

    case Req.request(if(body, do: Keyword.put(opts, :json, body), else: opts)) do
      {:ok, %{status: status, body: body}} -> {:ok, status, body}
      {:error, _} -> {:error, :github_unavailable}
    end
  end
end
