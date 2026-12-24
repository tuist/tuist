defmodule LuftServer.Plugins.Records do
  @moduledoc """
  One call's view of a plugin's records: what its branch held when the call
  started, plus the call's own writes. Nothing reaches Git until the caller
  commits `changes/1`, so a failed call leaves no trace.

  Each record is `data/<collection>/<id>.json`. `read` fetches a stored object.
  """

  alias LuftServer.Plugins.App

  @enforce_keys [:app, :files, :read, :request_id, :now]
  defstruct [
    :app,
    :files,
    :read,
    :request_id,
    :now,
    loaded: %{},
    written: %{},
    created: 0,
    calls: 0,
    read_bytes: 0,
    written_bytes: 0
  ]

  # Records are held in the server's memory while a call runs. A full collection
  # of the largest records fits in what one call may read.
  @limits %{
    "calls" => 2_000,
    "page" => 200,
    "read_bytes" => 33_554_432,
    "written_bytes" => 16_777_216
  }
  @max_calls @limits["calls"]
  @max_page @limits["page"]

  def limits, do: @limits

  def path(collection, id), do: "data/#{collection}/#{id}.json"

  @doc "Answers one `luft.*` call from a plugin's logic as `{:ok | :error, value, records}`."
  def call(%{calls: calls} = records, _name, _args) when calls >= @max_calls,
    do: {:error, "This made more than #{@max_calls} record calls.", records}

  def call(records, name, args) do
    records = %{records | calls: records.calls + 1}

    case dispatch(records, name, args) do
      {:ok, value, records} -> {:ok, value, records}
      {:error, message} when is_binary(message) -> {:error, message, records}
      # Storage failed, which no plugin can handle: end the call.
      {:error, reason} -> throw({:storage, reason})
    end
  end

  def changes(records) do
    Map.new(records.written, fn
      {path, nil} -> {path, :delete}
      {path, record} -> {path, encode(record)}
    end)
  end

  def encode(record), do: Jason.encode!(record, pretty: true) <> "\n"

  defp dispatch(records, "get", [collection, id]) do
    with {:ok, _} <- collection(records, collection), do: fetch(records, collection, id)
  end

  defp dispatch(records, "list", [collection]), do: dispatch(records, "list", [collection, %{}])

  defp dispatch(records, "list", [collection, options]) do
    with {:ok, schema} <- collection(records, collection),
         {:ok, options} <- options(schema, options),
         {:ok, all, records} <- all(records, collection) do
      {:ok, all |> page(options) |> Map.fetch!(:items), records}
    end
  end

  defp dispatch(records, "create", [collection, values]) do
    with {:ok, schema} <- collection(records, collection),
         :ok <- room(records, collection),
         {:ok, values} <- App.values(schema["fields"], object(values)),
         {:ok, records} <- linked(records, schema, values),
         # The same request creates the same records when it is retried.
         id = Uniq.UUID.uuid5(records.request_id, "record:#{records.created}"),
         :ok <- unused(records, collection, id),
         record =
           Map.merge(values, %{
             "id" => id,
             "revision" => 1,
             "created_at" => records.now,
             "updated_at" => records.now
           }),
         {:ok, records} <- put(records, collection, id, record) do
      {:ok, record, %{records | created: records.created + 1}}
    end
  end

  defp dispatch(records, "update", [collection, id, values]),
    do: dispatch(records, "update", [collection, id, values, []])

  defp dispatch(records, "update", [collection, id, values, cleared]) do
    with {:ok, schema} <- collection(records, collection),
         {:ok, record, records} when is_map(record) <- fetch(records, collection, id),
         :ok <- fields(schema, cleared),
         {:ok, changed} <- named(values),
         kept = record |> Map.take(Map.keys(schema["fields"])) |> Map.drop(cleared),
         {:ok, values} <- App.values(schema["fields"], Map.merge(kept, changed), defaults: false),
         {:ok, records} <- linked(records, schema, values),
         record =
           record
           |> Map.take(~w(id created_at))
           |> Map.merge(values)
           |> Map.merge(%{"revision" => record["revision"] + 1, "updated_at" => records.now}),
         {:ok, records} <- put(records, collection, id, record) do
      {:ok, record, records}
    else
      {:ok, nil, _} -> {:error, "That record isn't there any more."}
      error -> error
    end
  end

  defp dispatch(records, "delete", [collection, id]) do
    with {:ok, _} <- collection(records, collection),
         {:ok, record, records} when is_map(record) <- fetch(records, collection, id),
         {:ok, nil, records} <- unlinked(records, collection, id) do
      {:ok, true, put_in(records.written[path(collection, id)], nil)}
    else
      {:ok, nil, records} -> {:ok, false, records}
      {:ok, holder, _} -> {:error, "#{holder} still refer to this record."}
      error -> error
    end
  end

  defp dispatch(_records, name, _args),
    do: {:error, "luft.#{name} was called with the wrong values."}

  @doc """
  A page of a collection for a screen: `where` matches fields exactly, `search`
  looks in text, `sort` names a field (`-field` for descending, newest first by
  default), and `offset` and `limit` page.
  """
  def query(records, collection, options) do
    with {:ok, schema} <- collection(records, collection),
         {:ok, options} <- options(schema, options),
         {:ok, all, _} <- all(records, collection) do
      %{items: items, total: total} = page(all, options)
      {:ok, %{"items" => items, "total" => total, "offset" => options.offset}}
    end
  end

  @doc "Every record of a collection, unordered."
  def all(records, collection) do
    prefix = "data/#{collection}/"
    stored = for {path, _} <- records.files, String.starts_with?(path, prefix), do: path

    paths =
      Enum.uniq(
        stored ++ for({path, _} <- records.written, String.starts_with?(path, prefix), do: path)
      )

    with {:ok, records} <- load(records, paths) do
      {:ok, paths |> Enum.map(&current(records, &1)) |> Enum.reject(&is_nil/1), records}
    end
  end

  defp options(schema, options) do
    with {:ok, options} <- named(options),
         {:ok, where} <- named(options["where"]),
         do: options(schema, options, where)
  end

  defp options(schema, options, where) do
    sort = options["sort"] || "-created_at"
    search = options["search"] || ""
    offset = options["offset"] || 0
    limit = options["limit"] || 50
    known = Map.keys(schema["fields"]) ++ ~w(id created_at updated_at)

    cond do
      (unknown = Map.keys(options) -- ~w(where sort search offset limit)) != [] ->
        {:error, "There is no list option called #{hd(unknown)}."}

      (unknown = Map.keys(where) -- known) != [] ->
        {:error, "There is no field called #{hd(unknown)}."}

      not is_binary(sort) or String.trim_leading(sort, "-") not in known ->
        {:error, "Sort by one of #{Enum.join(known, ", ")}."}

      not is_binary(search) or byte_size(search) > 200 ->
        {:error, "Search for up to 200 characters."}

      not is_integer(offset) or offset < 0 or not is_integer(limit) or limit not in 1..@max_page ->
        {:error, "Give an offset from 0 and a limit from 1 to #{@max_page}."}

      true ->
        text =
          for {name, %{"type" => type}} <- schema["fields"],
              type in ~w(string text enum),
              do: name

        {:ok,
         %{
           where: where,
           sort: sort,
           search: String.downcase(search),
           text: text,
           offset: offset,
           limit: limit
         }}
    end
  end

  defp page(all, options) do
    found =
      Enum.filter(all, fn record ->
        Enum.all?(options.where, fn {field, value} -> record[field] == value end) and
          (options.search == "" or
             Enum.any?(
               options.text,
               &String.contains?(String.downcase(record[&1] || ""), options.search)
             ))
      end)

    {field, direction} =
      case options.sort do
        "-" <> field -> {field, :desc}
        field -> {field, :asc}
      end

    # Records without the field come last either way.
    {having, missing} = Enum.split_with(found, &(not is_nil(&1[field])))

    sorted =
      Enum.sort_by(having, &{&1[field], &1["id"]}, direction) ++ Enum.sort_by(missing, & &1["id"])

    %{
      items: sorted |> Enum.drop(options.offset) |> Enum.take(options.limit),
      total: length(found)
    }
  end

  defp collection(records, name) do
    case records.app["collections"][name] do
      nil -> {:error, "There is no collection called #{inspect(name)}."}
      schema -> {:ok, schema}
    end
  end

  defp fetch(records, collection, id) when is_binary(id) do
    path = path(collection, id)
    with {:ok, records} <- load(records, [path]), do: {:ok, current(records, path), records}
  end

  defp fetch(_records, _collection, _id), do: {:error, "Give the record's id."}

  defp current(records, path),
    do: Map.get_lazy(records.written, path, fn -> records.loaded[path] end)

  defp load(records, paths) do
    paths
    |> Enum.reject(&(is_map_key(records.loaded, &1) or not is_map_key(records.files, &1)))
    |> Enum.reduce_while({:ok, records}, fn path, {:ok, records} ->
      with {:ok, bytes} <- records.read.(records.files[path]),
           read = records.read_bytes + byte_size(bytes),
           true <- read <= @limits["read_bytes"],
           {:ok, record} <- Jason.decode(bytes) do
        {:cont, {:ok, put_in(%{records | read_bytes: read}.loaded[path], record)}}
      else
        false ->
          {:halt, {:error, "This reads more than #{megabytes("read_bytes")} MB of records."}}

        {:error, %Jason.DecodeError{}} ->
          {:halt, {:error, :damaged_record}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp put(records, collection, id, record) do
    size = byte_size(encode(record))
    written = records.written_bytes + size
    largest = App.limits()["record_bytes"]

    cond do
      size > largest ->
        {:error, "A record holds up to #{div(largest, 1024)} KB. Shorten its text."}

      written > @limits["written_bytes"] ->
        {:error, "This writes more than #{megabytes("written_bytes")} MB of records."}

      true ->
        {:ok, put_in(%{records | written_bytes: written}.written[path(collection, id)], record)}
    end
  end

  defp megabytes(limit), do: div(@limits[limit], 1_048_576)

  # The request log forgets old requests, and people edit what they created: a
  # request repeated much later must not write its record again.
  defp unused(records, collection, id) do
    path = path(collection, id)

    if is_map_key(records.files, path) or is_map_key(records.written, path),
      do: {:error, "This was already done."},
      else: :ok
  end

  defp room(records, collection) do
    limit = App.limits()["records_per_collection"]
    prefix = "data/#{collection}/"

    stored =
      for {path, _} <- records.files,
          String.starts_with?(path, prefix),
          into: MapSet.new(),
          do: path

    held =
      Enum.reduce(records.written, stored, fn {path, record}, held ->
        cond do
          not String.starts_with?(path, prefix) -> held
          is_nil(record) -> MapSet.delete(held, path)
          true -> MapSet.put(held, path)
        end
      end)

    if MapSet.size(held) < limit,
      do: :ok,
      else: {:error, "#{collection} is full: it holds up to #{limit} records."}
  end

  defp linked(records, schema, values) do
    schema["fields"]
    |> Enum.filter(fn {name, field} -> field["type"] == "reference" and values[name] end)
    |> Enum.reduce_while({:ok, records}, fn {name, field}, {:ok, records} ->
      case fetch(records, field["collection"], values[name]) do
        {:ok, nil, _} ->
          {:halt, {:error, "#{field["title"]} refers to a record that isn't there."}}

        {:ok, _, records} ->
          {:cont, {:ok, records}}

        error ->
          {:halt, error}
      end
    end)
  end

  # The title of a collection that still refers to the record, or nil.
  defp unlinked(records, collection, id) do
    links =
      for {name, schema} <- records.app["collections"],
          {field, %{"type" => "reference", "collection" => ^collection}} <- schema["fields"],
          do: {name, schema["title"], field}

    Enum.reduce_while(links, {:ok, nil, records}, fn {name, title, field}, {:ok, nil, records} ->
      case all(records, name) do
        {:ok, all, records} ->
          if Enum.any?(all, &(&1[field] == id and {name, &1["id"]} != {collection, id})),
            do: {:halt, {:ok, title, records}},
            else: {:cont, {:ok, nil, records}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp fields(schema, names) when is_list(names) do
    case Enum.reject(names, &is_map_key(schema["fields"], &1)) do
      [] -> :ok
      [name | _] -> {:error, "There is no field called #{inspect(name)}."}
    end
  end

  defp fields(_schema, _names), do: {:error, "Give the fields to clear as a list."}

  defp named(value) do
    case object(value) do
      value when is_map(value) -> {:ok, value}
      _ -> {:error, "Give named values, such as { title = \"New\" }."}
    end
  end

  # An empty Lua table reads as an empty list.
  defp object(value) when value in [nil, []], do: %{}
  defp object(value), do: value
end
