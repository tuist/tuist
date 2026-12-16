defmodule LuftServer.HomeTest do
  use ExUnit.Case, async: true
  use Oban.Testing, repo: LuftServer.Repo

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias LuftServer.FakeOpenAI
  alias LuftServer.Home
  alias LuftServer.Home.Snapshot
  alias LuftServer.Home.State
  alias LuftServer.Home.Worker
  alias LuftServer.Repo
  alias LuftServer.Sessions
  alias LuftServer.Threads
  alias LuftServer.Threads.Participant
  alias LuftServer.Tuist.Scope

  @owner 8_000_001
  @reader 8_000_002

  defmodule Admission do
    @moduledoc false
    def admit(_, _, _, _), do: :ok
  end

  setup do
    owner = Sandbox.start_owner!(Repo, shared: false)
    on_exit(fn -> Sandbox.stop_owner(owner) end)

    Req.Test.stub(LuftServer.Tuist, fn conn ->
      ["Bearer upstream-" <> id] = Plug.Conn.get_req_header(conn, "authorization")

      Req.Test.json(conn, %{
        user_id: String.to_integer(id),
        account_id: 100,
        organization_id: 10,
        can_create_threads: true,
        people: [
          %{id: @owner, handle: "one", active: true},
          %{id: @reader, handle: "two", active: true}
        ]
      })
    end)

    %{session: session(@owner), scope: scope(@owner)}
  end

  test "visits coalesce durable work and publish a bounded private snapshot", ctx do
    thread = thread(ctx, "Could you approve the rollout?")
    FakeOpenAI.connect(@owner)

    FakeOpenAI.stub(
      models: ["gpt-6-sol"],
      respond: fn request ->
        assert request["tools"] in [nil, []]
        assert Jason.encode!(request) =~ "Could you approve the rollout?"

        Jason.encode!(%{
          "opener" => "The rollout needs your go-ahead.",
          "items" => [
            Map.put(hd(Jason.decode!(output(thread.id))["items"]), "lead_kind", "decision")
          ]
        })
      end
    )

    assert {:ok, %{status: "refreshing", snapshot: nil}} =
             Home.fetch(ctx.scope, ctx.session, "team")

    assert {:ok, %{status: "refreshing"}} = Home.fetch(ctx.scope, ctx.session, "team", true)
    assert [job] = all_enqueued(worker: Worker)
    assert :ok = Home.generate(job.args)

    assert {:ok, %{status: "ready", snapshot: snapshot}} =
             Home.fetch(ctx.scope, ctx.session, "team")

    assert [
             %{
               "thread_id" => id,
               "lead_kind" => "decision",
               "reason" => "participation",
               "summary" => "Review the rollout evidence."
             }
           ] = snapshot.items

    assert id == thread.id
    assert snapshot.opener == "The rollout needs your go-ahead."
    assert DateTime.diff(snapshot.expires_at, snapshot.generated_at) == 1800
    refute Map.has_key?(snapshot, :sources)

    assert {:ok, %{snapshot: nil}} = Home.fetch(scope(@reader), session(@reader), "team")
    assert {:error, :unauthorized} = Home.fetch(scope(@reader), ctx.session, "team")
    assert :ok = Home.generate(job.args)
    assert Repo.aggregate(Snapshot, :count) == 1
  end

  test "removed readership suppresses a previously published home without waiting for a worker",
       ctx do
    shared = thread(ctx, "Please review this @two")
    reader = session(@reader)
    FakeOpenAI.connect(@reader)
    FakeOpenAI.stub(models: ["gpt-6-sol"], respond: fn _ -> output(shared.id) end)

    {:ok, _} = Home.fetch(scope(@reader), reader, "team")
    [job] = all_enqueued(worker: Worker)
    assert :ok = Home.generate(job.args)

    assert {:ok, %{snapshot: %{items: [%{"reason" => "mention"}]}}} =
             Home.fetch(scope(@reader), reader, "team")

    Repo.delete_all(
      from p in Participant, where: p.thread_id == ^shared.id and p.user_id == @reader
    )

    assert {:ok, %{status: "refreshing", snapshot: nil}} =
             Home.fetch(scope(@reader), reader, "team")
  end

  test "an expired snapshot stays visible until a newer one replaces it", ctx do
    thread = thread(ctx, "Prepare the release")
    FakeOpenAI.connect(@owner)
    expiry = DateTime.add(DateTime.utc_now(:second), 100)

    FakeOpenAI.stub(
      models: ["gpt-6-sol"],
      respond: fn _ -> output(thread.id, DateTime.to_iso8601(expiry)) end
    )

    {:ok, _} = Home.fetch(ctx.scope, ctx.session, "team")
    [job] = all_enqueued(worker: Worker)
    :ok = Home.generate(job.args)

    assert {:ok, %{snapshot: %{expires_at: ^expiry}}} = Home.fetch(ctx.scope, ctx.session, "team")
    Repo.update_all(Snapshot, set: [generated_at: DateTime.add(DateTime.utc_now(:second), -301)])

    assert {:ok, %{status: "refreshing", snapshot: %{items: [_]}}} =
             Home.fetch(ctx.scope, ctx.session, "team")

    past = DateTime.add(DateTime.utc_now(:second), -1)
    Repo.update_all(Snapshot, set: [expires_at: past])

    assert {:ok, %{snapshot: %{expires_at: ^past, items: [_]}}} =
             Home.fetch(ctx.scope, ctx.session, "team")
  end

  test "failures report why and keep the last snapshot", ctx do
    thread = thread(ctx, "Review this")
    {:ok, _} = Home.fetch(ctx.scope, ctx.session, "team")
    [job] = all_enqueued(worker: Worker)
    assert :ok = Home.generate(job.args)

    assert {:ok, %{status: "unavailable", reason: "chatgpt_not_connected", snapshot: nil}} =
             Home.fetch(ctx.scope, ctx.session, "team")

    # An automatic retry after the backoff keeps showing the reason.
    Repo.update_all(State, set: [failed_at: DateTime.add(DateTime.utc_now(:second), -61)])

    assert {:ok, %{status: "refreshing", reason: "chatgpt_not_connected"}} =
             Home.fetch(ctx.scope, ctx.session, "team")

    FakeOpenAI.connect(@owner)
    FakeOpenAI.stub(models: ["gpt-6-sol"], respond: fn _ -> output(thread.id) end)
    [job | _] = all_enqueued(worker: Worker) |> Enum.sort_by(& &1.args["generation"], :desc)
    assert :ok = Home.generate(job.args)

    assert {:ok, %{status: "ready", reason: nil, snapshot: %{items: [_]}}} =
             Home.fetch(ctx.scope, ctx.session, "team")

    FakeOpenAI.stub(models: ["gpt-6-sol"], respond: fn _ -> "not json" end)
    Repo.update_all(Snapshot, set: [generated_at: DateTime.add(DateTime.utc_now(:second), -301)])
    {:ok, _} = Home.fetch(ctx.scope, ctx.session, "team")
    [job | _] = all_enqueued(worker: Worker) |> Enum.sort_by(& &1.args["generation"], :desc)
    assert :ok = Home.generate(job.args)

    assert {:ok, %{status: "ready", reason: "generation_failed", snapshot: %{items: [_]}}} =
             Home.fetch(ctx.scope, ctx.session, "team")
  end

  test "a superseded in-flight generation cannot publish or clear newer work", ctx do
    thread = thread(ctx, "Review this")
    FakeOpenAI.connect(@owner)
    {:ok, _} = Home.fetch(ctx.scope, ctx.session, "team")
    [job] = all_enqueued(worker: Worker)

    FakeOpenAI.stub(
      models: ["gpt-6-sol"],
      respond: fn _ ->
        Repo.update_all(State, inc: [requested_generation: 1])
        output(thread.id)
      end
    )

    assert :ok = Home.generate(job.args)
    assert Repo.aggregate(Snapshot, :count) == 0

    assert {:ok, %{status: "refreshing", snapshot: nil}} =
             Home.fetch(ctx.scope, ctx.session, "team")

    FakeOpenAI.stub(models: ["gpt-6-sol"], respond: fn _ -> output(thread.id) end)
    assert :ok = Home.generate(%{job.args | "generation" => 2})
    assert :ok = Home.generate(job.args)

    assert {:ok, %{status: "ready", snapshot: %{items: [_]}}} =
             Home.fetch(ctx.scope, ctx.session, "team")
  end

  test "model-invented source links fail closed and failures are rate limited", ctx do
    thread(ctx, "Review this")
    FakeOpenAI.connect(@owner)
    FakeOpenAI.stub(models: ["gpt-6-sol"], respond: fn _ -> output(Ecto.UUID.generate()) end)
    {:ok, _} = Home.fetch(ctx.scope, ctx.session, "team")
    [job] = all_enqueued(worker: Worker)
    assert :ok = Home.generate(job.args)

    assert {:ok, %{status: "unavailable", snapshot: nil}} =
             Home.fetch(ctx.scope, ctx.session, "team", true)

    assert length(all_enqueued(worker: Worker)) == 1
  end

  test "context preserves an older mention, excludes inaccessible accounts, and never reuses old prose",
       ctx do
    shared = thread(ctx, "@two please decide")
    private = thread(ctx, "private evidence")
    other_account = thread(%{ctx | scope: %{ctx.scope | account_id: 101}}, "other account")
    reader = session(@reader)
    reader_ctx = %{scope: scope(@reader), session: reader}
    Enum.each(1..12, fn i -> thread(reader_ctx, "Recent #{i}") end)
    FakeOpenAI.connect(@reader)

    FakeOpenAI.stub(
      models: ["gpt-6-sol"],
      respond: fn request ->
        text = Jason.encode!(request)
        assert text =~ shared.id
        assert text =~ "@two please decide"
        refute text =~ private.id
        refute text =~ other_account.id
        refute text =~ "Review the rollout evidence."
        output(shared.id)
      end
    )

    {:ok, _} = Home.fetch(scope(@reader), reader, "team")
    [job] = all_enqueued(worker: Worker)
    assert :ok = Home.generate(job.args)

    assert {:ok, %{snapshot: %{items: [%{"thread_id" => id}]}}} =
             Home.fetch(scope(@reader), reader, "team")

    assert id == shared.id
    Repo.update_all(Snapshot, set: [generated_at: DateTime.add(DateTime.utc_now(:second), -301)])
    {:ok, _} = Home.fetch(scope(@reader), reader, "team")
    [next | _] = all_enqueued(worker: Worker)
    assert :ok = Home.generate(next.args)
  end

  test "an empty shortlist does not require a subscription", ctx do
    {:ok, _} = Home.fetch(ctx.scope, ctx.session, "team")
    [job] = all_enqueued(worker: Worker)
    assert :ok = Home.generate(job.args)

    assert {:ok, %{status: "ready", snapshot: %{items: []}}} =
             Home.fetch(ctx.scope, ctx.session, "team")
  end

  defp output(id, expiry \\ nil),
    do:
      Jason.encode!(%{
        items: [
          %{
            thread_id: id,
            title: "Review rollout",
            summary: "Review the rollout evidence.",
            priority: "needs_you",
            valid_until: expiry
          }
        ]
      })

  defp thread(ctx, content) do
    {:ok, thread} =
      Threads.create(
        ctx.scope,
        ctx.session,
        "team",
        %{
          "request_id" => Ecto.UUID.generate(),
          "content" => content,
          "provider" => "chatgpt",
          "model" => "gpt-6-sol"
        },
        execution: Admission
      )

    thread
  end

  defp scope(id),
    do: %Scope{
      user_id: id,
      account_id: 100,
      organization_id: 10,
      can_create_threads: true,
      people: [
        %{id: @owner, handle: "one", active: true},
        %{id: @reader, handle: "two", active: true}
      ]
    }

  defp session(id) do
    {:ok, _, session} =
      Sessions.create(%{
        claims: %{"sub" => to_string(id)},
        tokens: %{
          "access_token" => "upstream-#{id}",
          "refresh_token" => "refresh",
          "expires_in" => 3600
        }
      })

    session
  end
end
