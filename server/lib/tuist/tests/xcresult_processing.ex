defmodule Tuist.Tests.XcresultProcessing do
  @moduledoc """
  Enqueues Xcode result processing and builds the shared test-run attributes
  used for successful and failed processing results.
  """

  alias Tuist.Tests
  alias Tuist.Tests.Workers.ProcessXcresultWorker

  require Logger

  # The job's `args` hold only what identifies the run and its unique keys; the
  # rest of the run's attributes travel in `meta` (`ProcessXcresultWorker`).
  # `oban_jobs` has a GIN index on `args` that records every key and value of
  # every row, and a processed run carries some 55 of them.
  @args_keys [
    :test_run_id,
    :source_test_run_id,
    :project_id,
    :account_id,
    :storage_key,
    :shard_index,
    :shard_attempt,
    :shard_report_revision
  ]

  def enqueue(args) do
    {job_args, attrs} = Map.split(args, @args_keys)

    job_args
    |> ProcessXcresultWorker.new(meta: %{"attrs" => attrs})
    |> Oban.insert()
  end

  def mark_test_run_failed(args) do
    attrs =
      args
      |> base_test_attrs()
      |> Map.merge(%{
        status: "failed_processing",
        duration: 0,
        test_modules: []
      })

    case Tests.create_test(attrs) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  def serialize_ran_at(%NaiveDateTime{} = ran_at), do: NaiveDateTime.to_iso8601(ran_at)
  def serialize_ran_at(%DateTime{} = ran_at), do: DateTime.to_iso8601(ran_at)
  def serialize_ran_at(_ran_at), do: NaiveDateTime.to_iso8601(NaiveDateTime.utc_now())

  def base_test_attrs(args) do
    Map.merge(
      %{
        id: args["test_run_id"],
        source_test_run_id: Map.get(args, "source_test_run_id", args["test_run_id"]),
        project_id: args["project_id"],
        account_id: args["account_id"],
        is_ci: Map.get(args, "is_ci", false),
        git_branch: Map.get(args, "git_branch"),
        git_commit_sha: Map.get(args, "git_commit_sha"),
        git_ref: Map.get(args, "git_ref"),
        macos_version: Map.get(args, "macos_version"),
        xcode_version: Map.get(args, "xcode_version"),
        model_identifier: Map.get(args, "model_identifier"),
        scheme: Map.get(args, "scheme"),
        ci_run_id: Map.get(args, "ci_run_id"),
        ci_project_handle: Map.get(args, "ci_project_handle"),
        ci_host: Map.get(args, "ci_host"),
        ci_provider: Map.get(args, "ci_provider"),
        build_run_id: Map.get(args, "build_run_id"),
        shard_plan_id: Map.get(args, "shard_plan_id"),
        shard_index: Map.get(args, "shard_index"),
        shard_attempt: Map.get(args, "shard_attempt"),
        shard_report_revision: Map.get(args, "shard_report_revision"),
        ran_at: args |> Map.get("ran_at") |> deserialize_ran_at()
      },
      carried_attrs(args)
    )
  end

  @carried_keys ~w(stress_mode stress_outcome stress_skip_reason stress_new_count stress_stressed_count stress_excluded_count stress_known_count
                   base_branch merge_base_sha is_pull_request pull_request_number git_object_format history_source
                   history_fallback_reason git_repository_id git_dirty execution_mode coverage_enabled actor_account_id actor_user_id claimed_actor_id submission_auth
                   test_impact_run_id)

  # Only what the job carried: a job enqueued without them leaves the columns to
  # their defaults, as for jobs enqueued before these fields rode along.
  defp carried_attrs(args) do
    args
    |> Map.take(@carried_keys)
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new(fn {key, value} -> {String.to_existing_atom(key), value} end)
  end

  defp deserialize_ran_at(nil), do: NaiveDateTime.utc_now()
  defp deserialize_ran_at(%NaiveDateTime{} = ran_at), do: ran_at

  defp deserialize_ran_at(%DateTime{} = ran_at) do
    ran_at |> DateTime.shift_zone!("Etc/UTC") |> DateTime.to_naive()
  end

  defp deserialize_ran_at(ran_at) when is_binary(ran_at) do
    case DateTime.from_iso8601(ran_at) do
      {:ok, datetime, _offset} ->
        DateTime.to_naive(datetime)

      {:error, :missing_offset} ->
        deserialize_naive_ran_at(ran_at)

      {:error, reason} ->
        fallback_ran_at(ran_at, reason)
    end
  end

  defp deserialize_naive_ran_at(ran_at) do
    case NaiveDateTime.from_iso8601(ran_at) do
      {:ok, naive_datetime} -> naive_datetime
      {:error, reason} -> fallback_ran_at(ran_at, reason)
    end
  end

  defp fallback_ran_at(ran_at, reason) do
    Logger.warning(
      "Invalid Xcode result processing ran_at #{inspect(ran_at)}; using the current time: #{inspect(reason)}"
    )

    NaiveDateTime.utc_now()
  end
end
