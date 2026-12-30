defmodule Tuist.Checks.LogsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query

  alias Once.Events.V1.LogChunk
  alias Once.Events.V1.LogScope
  alias Once.Events.V1.RunEvent
  alias Once.Events.V1.TargetQueued
  alias Tuist.Checks.Job
  alias Tuist.Checks.Logs
  alias Tuist.Checks.Run
  alias Tuist.Checks.Target
  alias Tuist.Checks.Targets
  alias Tuist.Repo
  alias Tuist.Secrets
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    sha = String.duplicate("b", 40)

    run =
      Repo.insert!(%Run{
        account_id: account.id,
        repository: "acme/app",
        idempotency_key: "key",
        event: "manual",
        ref: "refs/heads/main",
        revision: sha,
        definition_revision: sha,
        status: "running"
      })

    [reporter, other] =
      for position <- 0..1 do
        job =
          Repo.insert!(%Job{
            run_id: run.id,
            trigger: "ci",
            position: position,
            verb: "build",
            target: "app",
            status: "running",
            configuration: %{},
            token_id: UUIDv7.generate()
          })

        reporter = %{job_id: job.id, run_id: run.id, account_id: account.id, token_id: job.token_id}

        Targets.ingest(
          reporter,
          for(id <- ["app", "core"], do: %RunEvent{payload: {:target_queued, %TargetQueued{target_execution_id: id}}})
        )

        reporter
      end

    %{reporter: reporter, other: other}
  end

  defp chunk(seq, bytes, opts \\ []) do
    %RunEvent{
      seq: seq,
      epoch_ms: Keyword.get(opts, :at, 1_789_405_000_000 + seq),
      payload:
        {:log_chunk,
         %LogChunk{
           scope: %LogScope{scope: {:target_execution_id, Keyword.get(opts, :target, "core")}},
           stream: Keyword.get(opts, :stream, :STREAM_STDOUT),
           bytes: bytes
         }}
    }
  end

  defp target(reporter, id \\ "core"), do: Enum.find(Targets.list(reporter.job_id), &(&1.target_id == id))
  defp read(reporter, search \\ ""), do: reporter |> target() |> Logs.read(search)
  defp texts(reporter), do: Enum.map(read(reporter).lines, & &1.text)

  test "a target's log is its own, in order", %{reporter: reporter, other: other} do
    Logs.ingest(reporter, "run", [
      chunk(1, "one\ntw"),
      chunk(2, "elsewhere\n", target: "app"),
      chunk(3, "o\nthree")
    ])

    Logs.ingest(other, "run", [chunk(1, "another job\n")])

    assert read(reporter) == %{
             lines: [%{number: 1, text: "one"}, %{number: 2, text: "two"}, %{number: 3, text: "three"}],
             matches: 3,
             total: 3,
             truncated?: false,
             stored?: true
           }
  end

  test "stdout and stderr don't break each other's lines", %{reporter: reporter} do
    Logs.ingest(reporter, "run", [
      chunk(1, "out st"),
      chunk(2, "error\n", stream: :STREAM_STDERR),
      chunk(3, "arts\n")
    ])

    assert texts(reporter) == ["error", "out starts"]
  end

  test "events sent again show once, and a second Struo run comes after the first", %{reporter: reporter} do
    first = [chunk(1, "first\n"), chunk(2, "end\n")]
    Logs.ingest(reporter, "b", first)
    Logs.ingest(reporter, "b", Enum.drop(first, 1))
    # Its sequence and offsets start again.
    Logs.ingest(reporter, "a", [chunk(1, "second\n", at: 1_789_405_060_000)])

    assert texts(reporter) == ["first", "end", "second"]
  end

  test "keeps nothing of a target the job doesn't have, or without a job", %{reporter: reporter} do
    assert Logs.ingest(nil, "run", [chunk(1, "x\n")]) == :ok

    Logs.ingest(reporter, "run", [
      chunk(1, "x\n", target: "unknown"),
      chunk(2, "x\n", target: <<0>>),
      chunk(3, "x\n", target: <<255>>),
      chunk(4, "kept\n")
    ])

    assert texts(reporter) == ["kept"]
    assert Logs.read(%{target(reporter) | target_id: "unknown"}).lines == []
  end

  test "stops storing what a target prints past the limit", %{reporter: reporter} do
    max = Logs.max_target_bytes()
    Repo.update_all(Target, set: [log_bytes: max - 1])
    Logs.ingest(reporter, "run", [chunk(1, "last\n")])
    Logs.ingest(reporter, "run", [chunk(2, "over\n")])

    assert texts(reporter) == ["last"]
    assert target(reporter).log_bytes == max + 9
  end

  test "stops storing what all of a job's targets print past the job's limit", %{reporter: reporter} do
    Repo.update_all(from(t in Target, where: t.target_id == "app"), set: [log_bytes: 256 * 1024 * 1024 - 5])
    Logs.ingest(reporter, "run", [chunk(1, "last\n")])
    Logs.ingest(reporter, "run", [chunk(2, "over\n")])
    assert texts(reporter) == ["last"]
  end

  test "stores nothing once a secret the job received was changed", %{reporter: reporter} do
    Logs.ingest(reporter, "run", [chunk(1, "before\n")])
    stub(Secrets, :changed_since_delivery?, fn _job -> true end)
    Logs.ingest(reporter, "run", [chunk(2, "the old value\n")])
    assert texts(reporter) == ["before"]
  end

  test "shows the end of a long log with the line numbers of the whole", %{reporter: reporter} do
    # 20 lines of 100 bytes a chunk, 2,000 bytes, so 1 MiB is 524 chunks.
    line = fn n -> String.pad_leading("#{n}", 99, ".") <> "\n" end
    chunks = for c <- 0..599, do: chunk(c + 1, Enum.map_join(1..20, &line.(c * 20 + &1)))
    Logs.ingest(reporter, "run", chunks)

    log = read(reporter)
    assert log.truncated?
    assert log.total == 12_000
    assert length(log.lines) == 1_000
    assert Enum.all?(log.lines, &(String.trim_leading(&1.text, ".") == "#{&1.number}"))
    assert List.last(log.lines).number == 12_000
  end

  test "shows Struo's heading of an action only to tell several apart", %{reporter: reporter} do
    Logs.ingest(reporter, "run", [chunk(1, "\n$ core (fetch)\n")])
    assert %{lines: [], total: 0, stored?: true} = read(reporter)

    Logs.ingest(reporter, "run", [chunk(2, "\n$ core (compile)\n"), chunk(3, "\n$ core (a price)\nbuilt\n")])
    assert texts(reporter) == ["built"]

    Logs.ingest(reporter, "run", [chunk(4, "\n$ core (link)\n"), chunk(5, "linked\n")])
    assert texts(reporter) == ["$ core (a price)", "built", "$ core (link)", "linked"]
  end

  test "searches without regard to case or color, and keeps the numbers", %{reporter: reporter} do
    Logs.ingest(reporter, "run", [chunk(1, "ok\n\e[31mErr\e[0mor: 50%\nok 50\n")])

    assert %{lines: [%{number: 2}], matches: 1, total: 3} = read(reporter, "error: 50%")
    assert %{lines: [], matches: 0, total: 3} = read(reporter, "31m")
  end

  test "shows what a terminal would", %{reporter: reporter} do
    Logs.ingest(reporter, "run", [chunk(1, "10%\r100%\r\n\e[2K\e[32mdone\e[0m\n" <> <<255>> <> "\n")])
    assert texts(reporter) == ["100%", "\e[32mdone\e[0m", "�"]
  end

  test "a job that is claimed again shows only the last claim's output", %{reporter: reporter} do
    Logs.ingest(reporter, "run", [chunk(1, "lost\n")])
    assert texts(reporter) == ["lost"]

    again = %{reporter | token_id: UUIDv7.generate()}
    Repo.update_all(from(j in Job, where: j.id == ^reporter.job_id), set: [token_id: again.token_id])
    Logs.ingest(again, "other", [chunk(1, "again\n")])
    assert texts(reporter) == ["again"]
  end

  test "masks the job's Tuist token wherever two chunks split it", %{reporter: reporter} do
    secret = "c2VjcmV0"
    token = "tuist_#{UUIDv7.generate()}_#{secret}"

    lines =
      for at <- 1..(byte_size(token) - 1) do
        {head, tail} = String.split_at(token, at)
        [chunk(at * 2, "a=" <> head), chunk(at * 2 + 1, tail <> " b\n")]
      end

    Logs.ingest(reporter, "run", List.flatten(lines))
    assert Enum.uniq(texts(reporter)) == ["a=*** b"]
  end

  test "masks the secrets the job received wherever two chunks split them", %{reporter: reporter} do
    stub(Secrets, :delivered_values, fn _account, _job -> {:ok, ["s3cret-value", "first line\nsecond line\n", "ab"]} end)

    split =
      for at <- 1..11 do
        {head, tail} = String.split_at("s3cret-value", at)
        [chunk(at * 2, "a=" <> head), chunk(at * 2 + 1, tail <> " b\n")]
      end

    Logs.ingest(reporter, "run", List.flatten(split))
    assert Enum.uniq(texts(reporter)) == ["a=*** b"]

    # What one chunk holds is never stored. A short value would mask ordinary text.
    Logs.ingest(reporter, "run", [chunk(30, "x second line s3cret-value ab\n")])
    stub(Secrets, :delivered_values, fn _account, _job -> {:ok, []} end)
    assert List.last(texts(reporter)) == "x *** *** ab"
  end

  test "stores and shows nothing while the job's secrets can't be read", %{reporter: reporter} do
    Logs.ingest(reporter, "run", [chunk(1, "before\n")])
    stub(Secrets, :delivered_values, fn _account, _job -> {:error, :secrets_unavailable} end)
    Logs.ingest(reporter, "run", [chunk(2, "s3cret-value\n")])
    assert texts(reporter) == []

    stub(Secrets, :delivered_values, fn _account, _job -> {:ok, []} end)
    assert texts(reporter) == ["before"]
  end

  test "a truncated log doesn't start halfway a token", %{reporter: reporter} do
    secret = String.duplicate("s", 20)
    token = "tuist_#{UUIDv7.generate()}_#{secret}"
    {head, tail} = String.split_at(token, 45)
    line = String.duplicate(".", 99) <> "\n"
    full = String.duplicate(line, 10_485)

    Logs.ingest(reporter, "run", [
      chunk(1, "one\ntwo\nerr " <> head, stream: :STREAM_STDERR),
      chunk(2, "three\nout " <> head),
      # What follows is all that fits.
      chunk(3, tail <> "\n"),
      chunk(4, tail <> "\n", stream: :STREAM_STDERR),
      chunk(5, full)
    ])

    log = read(reporter)
    assert log.truncated?
    refute Enum.any?(log.lines, &(&1.text =~ "sss"))
    assert log.total == 10_490
    assert List.last(log.lines).number == 10_490
    assert read(reporter, "sss").matches == 0
  end
end
