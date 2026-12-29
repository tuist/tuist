defmodule Tuist.Ingestion.BufferableTest do
  # Creates and alters a table, which DataCase's ClickHouse transaction can't hold.
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.Ingestion.Batch
  alias Tuist.Ingestion.Buffer
  alias Tuist.IngestRepo

  defmodule Fact do
    @moduledoc false
    use Ecto.Schema
    use Tuist.Ingestion.Bufferable

    @primary_key {:id, Ch, type: "Int64", autogenerate: false}
    schema "bufferable_test_facts" do
      field :evidence, Ch, type: "Enum8('none' = 0, 'own' = 1)"
      field :name, :string
    end
  end

  setup do
    owner = Sandbox.start_owner!(IngestRepo, shared: true, sandbox: false)
    IngestRepo.query!("DROP TABLE IF EXISTS bufferable_test_facts")

    IngestRepo.query!("""
    CREATE TABLE bufferable_test_facts (id Int64, evidence Enum8('none' = 0, 'own' = 1), name String)
    ENGINE = MergeTree PARTITION BY id ORDER BY id
    """)

    on_exit(fn ->
      IngestRepo.query!("DROP TABLE IF EXISTS bufferable_test_facts")
      Sandbox.stop_owner(owner)
    end)

    start_supervised!({Fact.Buffer, sync_writes: false, flush_interval_ms: 60_000})
    :ok
  end

  describe "a migration changes a column's type while this release still writes" do
    test "a buffer writes the rows it holds" do
      buffer([[1, "none", "before"]])
      change_evidence("Enum8('none' = 0, 'own' = 1, 'external' = 2)")
      buffer([[2, "own", "after"]])

      assert Buffer.flush(Fact.Buffer) == :ok
      assert rows() == [[1, "none", "before"], [2, "own", "after"]]
    end

    test "a batch writes its rows" do
      change_evidence("Enum8('none' = 0, 'own' = 1, 'external' = 2)")

      batch(%{id: 1, evidence: "own", name: "case"})

      assert rows() == [[1, "own", "case"]]
    end

    test "a value the column no longer has is rejected instead of stored unreadable" do
      change_evidence("Enum8('none' = 0)")

      assert_raise MatchError, ~r/Unknown element 'own' for enum/, fn ->
        batch(%{id: 1, evidence: "own", name: "case"})
      end

      assert rows() == []
    end
  end

  test "a buffer writes rows that fall in more partitions than one insert may touch" do
    buffer(for id <- 1..101, do: [id, "none", "case"])

    assert Buffer.flush(Fact.Buffer) == :ok
    assert length(rows()) == 101
  end

  defp change_evidence(type) do
    IngestRepo.query!("ALTER TABLE bufferable_test_facts MODIFY COLUMN evidence #{type}")
  end

  defp buffer(rows) do
    %{encoding_types: types} = Fact.buffer_opts()
    Buffer.insert!(Fact.Buffer, rows |> Ch.RowBinary._encode_rows(types) |> IO.iodata_to_binary())
  end

  defp batch(row) do
    Batch.run(:report, ~N[2026-10-01 12:00:00.123456], fn -> Batch.insert(Fact, row) end)
  end

  defp rows do
    IngestRepo.query!("SELECT id, evidence, name FROM bufferable_test_facts ORDER BY id").rows
  end
end
