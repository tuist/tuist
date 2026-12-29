defmodule TuistTestSupport.ObjectStorage do
  @moduledoc """
  An in-memory object store for tests: `stub/0` makes `Tuist.Storage`'s
  object reads, writes and deletes use a table the calling test owns, so
  code that stages objects (`Tuist.GitHistory.FileChanges`) runs as it would
  against a bucket. The stubs follow Mimic's rules: the test process and the
  processes it starts.
  """
  import Mimic

  def stub do
    table = :ets.new(:object_storage, [:set, :public])

    stub(Tuist.Storage, :put_object, fn key, content, _actor ->
      :ets.insert(table, {key, IO.iodata_to_binary(content)})
      :ok
    end)

    stub(Tuist.Storage, :object_exists?, fn key, _actor -> :ets.member(table, key) end)

    stub(Tuist.Storage, :get_object_size, fn key, _actor ->
      case :ets.lookup(table, key) do
        [{^key, content}] -> {:ok, byte_size(content)}
        [] -> {:error, :not_found}
      end
    end)

    stub(Tuist.Storage, :delete_object, fn key, _actor ->
      :ets.delete(table, key)
      :ok
    end)

    stub(Tuist.Storage, :delete_objects, fn keys, _actor, _opts ->
      Enum.each(keys, &:ets.delete(table, &1))
      :ok
    end)

    stub(Tuist.Storage, :delete_objects, fn keys, _actor ->
      Enum.each(keys, &:ets.delete(table, &1))
      :ok
    end)

    stub(Tuist.Storage, :stream_object, fn key, _actor ->
      case :ets.lookup(table, key) do
        [{^key, content}] -> [content]
        [] -> raise "no object at #{key}"
      end
    end)

    table
  end

  @doc "Stores `content` at `key`, as a client's PUT to an upload URL would."
  def put(table, key, content), do: :ets.insert(table, {key, IO.iodata_to_binary(content)})

  @doc "The keys stored."
  def keys(table), do: table |> :ets.tab2list() |> Enum.map(&elem(&1, 0)) |> Enum.sort()
end
