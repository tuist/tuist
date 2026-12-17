defmodule Tuist.OrganizationContext do
  @moduledoc "Seven-day observations for an authorized organization, grouped by build system."
  import Ecto.Query

  alias Tuist.Environment
  alias Tuist.Projects.Project
  alias Tuist.Repo

  def enabled?, do: Environment.tuist_hosted?() or Environment.organization_context_opt_in?()

  def fetch(account, domains) do
    # Keep ownership in the join: a transfer invalidates the old observation immediately.
    query =
      from s in "organization_context_signals",
        join: p in Project,
        on: p.id == s.project_id and p.account_id == s.account_id,
        where: s.account_id == ^account.id and s.refreshed_at > ago(48, "hour"),
        group_by: p.build_system,
        order_by: p.build_system,
        select: %{
          system: p.build_system,
          refreshed_at: type(max(s.refreshed_at), :utc_datetime_usec),
          reporting: filter(count(p.id), s.ci_runs > 0),
          ci_runs: type(sum(s.ci_runs), :integer),
          flaky: type(sum(s.flaky), :integer),
          slow: type(sum(s.slow), :integer),
          sharded: type(sum(s.sharded), :integer),
          clean_builds: type(sum(s.clean_builds), :integer),
          uncached: type(sum(s.uncached), :integer),
          cached: type(sum(s.cached), :integer)
        }

    groups =
      for row <- Repo.all(query),
          domain <- domains,
          observations = observations(domain, row),
          observations != nil do
        %{
          domain: domain,
          build_system: row.system,
          refreshed_at: row.refreshed_at,
          observations: observations
        }
      end

    %{account_handle: account.name, window_days: 7, groups: groups}
  end

  defp observations("testing", %{ci_runs: n} = row) when n > 0 do
    %{
      projects_with_completed_ci_runs: row.reporting,
      completed_ci_runs: n,
      ci_runs_with_flaky_tests: row.flaky,
      sharded_ci_runs: row.sharded,
      successful_unsharded_ci_runs_at_least_10_minutes: row.slow
    }
  end

  defp observations("builds", %{system: :xcode, clean_builds: n} = row) when n > 0 do
    %{
      clean_builds: n,
      builds_with_cache_hits: row.cached,
      xcode_26_plus_clean_builds_at_least_2_minutes_without_cacheable_tasks: row.uncached
    }
  end

  defp observations(_, _), do: nil
end
