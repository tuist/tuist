defmodule Atlas.Product.Workers.AnnounceReleaseOnIssues do
  @moduledoc """
  When a GitHub release is published in a repository connected to Atlas, walks
  the pull requests referenced by the release body, then the issues those pull
  requests closed when they were merged, and posts a comment on each of those
  issues linking back to the release.

  The comment is intentionally short and idempotent: if an existing comment on
  the issue already contains the release URL, the worker skips it. Combined with
  Oban's `unique` on `(owner, repo, tag)`, a duplicate release delivery is a
  no-op.
  """

  use Oban.Worker, queue: :default, max_attempts: 5

  alias Atlas.Audit
  alias Atlas.Integrations
  alias Atlas.Integrations.GitHubAPI

  require Logger

  @issue_ref_re ~r/(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s*:?\s*#(\d+)/i
  # ` (#N)` at the end of a line, or the link git-cliff turns it into,
  # ` ([#N](https://github.com/owner/repo/pull/N))`, whose two numbers must match.
  @pr_ref_re ~r{\((?:#(\d+)|\[#(\d+)\]\(https://github\.com/[^/\s()]+/[^/\s()]+/pull/\2\))\)\h*\r?$}m
  @max_issue_refs_per_pr 50

  @closed_events_query """
  query($owner: String!, $repo: String!, $number: Int!) {
    repository(owner: $owner, name: $repo) {
      issue(number: $number) {
        timelineItems(itemTypes: [CLOSED_EVENT], last: 10) {
          nodes {
            ... on ClosedEvent {
              closer {
                __typename
                ... on PullRequest { number repository { nameWithOwner } }
              }
            }
          }
        }
      }
    }
  }
  """

  @impl true
  def perform(%Oban.Job{args: args}) do
    %{
      "owner" => owner,
      "repo" => repo,
      "tag" => tag,
      "release_url" => release_url,
      "release_body" => release_body
    } = args

    github_app_id = Map.get(args, "github_app_id")

    with {:ok, repository} <- fetch_repository(github_app_id, owner, repo),
         {:ok, client} <- GitHubAPI.req(repository.github_app) do
      pr_numbers = pr_numbers(release_body)

      issue_numbers =
        pr_numbers
        |> Enum.flat_map(&issue_numbers_for_pr(client, owner, repo, &1))
        |> Enum.uniq()
        |> Enum.reject(&(&1 in pr_numbers))

      Enum.each(issue_numbers, fn number ->
        announce_on_issue(client, owner, repo, number, tag, release_url)
      end)

      :ok
    end
  end

  defp fetch_repository(github_app_id, owner, repo) when is_binary(github_app_id) do
    Integrations.get_github_repository(github_app_id, owner, repo)
  end

  defp fetch_repository(_github_app_id, owner, repo) do
    Integrations.get_github_repository(owner, repo)
  end

  @doc """
  Extracts the pull requests merged into a release. The notes list each
  squash-merge commit's subject, which GitHub ends with the merged pull
  request's ` (#NNN)`, which git-cliff links to the pull request. Only that
  trailing number counts: the rest of the line is the pull request's title,
  which its author controls, and a revert names the pull request it undoes.
  """
  def pr_numbers(body) when is_binary(body) do
    @pr_ref_re
    |> Regex.scan(body, capture: :all_but_first)
    |> Enum.map(fn groups -> groups |> Enum.find(&(&1 != "")) |> String.to_integer() end)
    |> Enum.uniq()
  end

  def pr_numbers(_body), do: []

  defp issue_numbers_for_pr(client, owner, repo, pr_number) do
    case Req.get(client, url: "/repos/#{owner}/#{repo}/pulls/#{pr_number}") do
      {:ok, %{status: 200, body: pr}} ->
        body = pr["body"] || ""

        candidates =
          @issue_ref_re
          |> Regex.scan(body, capture: :all_but_first)
          |> Enum.map(fn [n] -> String.to_integer(n) end)
          |> Enum.uniq()
          |> Enum.take(@max_issue_refs_per_pr)

        Enum.filter(candidates, &closed_by_pr?(client, owner, repo, &1, pr_number))

      _ ->
        []
    end
  end

  # The pull request author can edit its body at any time, including after the
  # merge, so the body only nominates issues. GitHub records the pull request as
  # the closer only when merging it closed the issue, which nobody can forge.
  defp closed_by_pr?(client, owner, repo, number, pr_number) do
    # The query has no side effects, so transient failures can be retried even
    # though it is a POST.
    case Req.post(client,
           url: "/graphql",
           retry: :transient,
           json: %{
             "query" => @closed_events_query,
             "variables" => %{"owner" => owner, "repo" => repo, "number" => number}
           }
         ) do
      {:ok,
       %{status: 200, body: %{"data" => %{"repository" => %{"issue" => %{"timelineItems" => %{"nodes" => nodes}}}}}}}
      when is_list(nodes) ->
        repository = String.downcase("#{owner}/#{repo}")

        Enum.any?(nodes, fn
          %{
            "closer" => %{
              "__typename" => "PullRequest",
              "number" => ^pr_number,
              "repository" => %{"nameWithOwner" => name}
            }
          }
          when is_binary(name) ->
            String.downcase(name) == repository

          _ ->
            false
        end)

      # The number belongs to a pull request, not an issue.
      {:ok, %{status: 200, body: %{"data" => %{"repository" => %{"issue" => nil}}}}} ->
        false

      {:ok, %{status: status}} ->
        Logger.warning("Could not check who closed #{owner}/#{repo}##{number}: GitHub returned #{status}")
        false

      {:error, _reason} ->
        Logger.warning("Could not check who closed #{owner}/#{repo}##{number}: request failed")
        false
    end
  end

  defp announce_on_issue(client, owner, repo, number, tag, release_url) do
    if already_announced?(client, owner, repo, number, release_url) do
      :ok
    else
      case Req.post(client,
             url: "/repos/#{owner}/#{repo}/issues/#{number}/comments",
             json: %{"body" => comment_body(tag, release_url)}
           ) do
        {:ok, %{status: status}} when status in 200..299 ->
          Audit.record("github.release.issue_announced", %{
            interface: "worker",
            target_type: "github_issue",
            target_id: "#{owner}/#{repo}##{number}",
            target_label: "#{owner}/#{repo}##{number}",
            metadata: %{"tag" => tag, "release_url" => release_url}
          })

          :ok

        {:ok, %{status: status, body: body}} ->
          Logger.warning(
            "Failed to post release announcement on #{owner}/#{repo}##{number}: #{status} #{inspect(body)}"
          )

          :ok

        {:error, reason} ->
          Logger.warning("Failed to post release announcement on #{owner}/#{repo}##{number}: #{inspect(reason)}")

          :ok
      end
    end
  end

  defp already_announced?(client, owner, repo, number, release_url) do
    case Req.get(client, url: "/repos/#{owner}/#{repo}/issues/#{number}/comments", params: [per_page: 100]) do
      {:ok, %{status: 200, body: comments}} when is_list(comments) ->
        Enum.any?(comments, fn comment ->
          body = comment["body"] || ""
          String.contains?(body, release_url)
        end)

      _ ->
        false
    end
  end

  defp comment_body(tag, release_url) do
    "Shipped in [#{tag}](#{release_url})."
  end
end
