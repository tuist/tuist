defmodule Tuist.Runners.Workers.DispatchWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Mimic

  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.Workers.DispatchWorker

  setup :verify_on_exit!

  defp job(args) do
    %Oban.Job{args: args}
  end

  defp args(overrides \\ %{}) do
    Map.merge(
      %{
        "payload" => %{"action" => "queued", "workflow_job" => %{"id" => 1}},
        "installation_id" => 42,
        "delivery_guid" => "guid-1"
      },
      overrides
    )
  end

  describe "new/2" do
    test "inserts every delivery without a uniqueness check" do
      assert {:ok, %Oban.Job{id: first, conflict?: false}} = args() |> DispatchWorker.new() |> Oban.insert()
      assert {:ok, %Oban.Job{id: second, conflict?: false}} = args() |> DispatchWorker.new() |> Oban.insert()

      assert first != second
    end
  end

  describe "perform/1" do
    test "reads the payload from the job's meta" do
      payload = %{"action" => "queued", "workflow_job" => %{"id" => 2}}
      args = Map.delete(args(), "payload")

      expect(Dispatch, :handle_webhook, fn ^payload, 42, nil -> {:ok, :queued} end)

      assert :ok = DispatchWorker.perform(%Oban.Job{args: args, meta: %{"payload" => payload}})
    end

    test "falls back to a payload in args for jobs enqueued before it moved to meta" do
      args = args()
      payload = args["payload"]

      expect(Dispatch, :handle_webhook, fn ^payload, 42, nil -> {:ok, :queued} end)

      assert :ok = DispatchWorker.perform(job(args))
    end

    test "treats {:ignored, reason} as terminal success so Oban doesn't retry" do
      # Webhooks GitHub will never re-send (no_matching_pool, runners_disabled,
      # etc.) must NOT come back through Oban — that'd burn cycles on a job
      # we already decided to drop.
      expect(Dispatch, :handle_webhook, fn _payload, _id, _account_id -> {:ignored, :no_matching_pool} end)

      assert :ok = DispatchWorker.perform(job(args()))
    end

    test "treats the bare :ignored atom as terminal success" do
      expect(Dispatch, :handle_webhook, fn _payload, _id, _account_id -> :ignored end)

      assert :ok = DispatchWorker.perform(job(args()))
    end

    test "propagates {:error, reason} so Oban retries with backoff" do
      expect(Dispatch, :handle_webhook, fn _payload, _id, _account_id -> {:error, :transient} end)

      assert {:error, :transient} = DispatchWorker.perform(job(args()))
    end
  end
end
