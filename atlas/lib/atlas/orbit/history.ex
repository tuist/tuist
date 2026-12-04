defmodule Atlas.Orbit.History do
  @moduledoc "Retained thread text for Orbit's run-bound history tools, not a protocol archive or MCP surface."

  import Ecto.Query

  alias Atlas.Orbit.Message
  alias Atlas.Repo

  @names ~w(history_search history_read)
  @max_position 9_007_199_254_740_991
  @max_offset 1_000_000

  def names, do: @names

  def descriptors do
    [
      %{
        "name" => "history_search",
        "description" =>
          "Find earlier information missing from your current context in this thread's retained text. " <>
            "Search is a case-insensitive literal substring, not keywords or SQL. Returns up to 10 matching snippets, " <>
            "newest first, with stable seq positions and text offsets. Use history_read for surrounding text and check later corrections. " <>
            "If more is true, pass next_before_seq to continue older matches. Searches messages and retained tool renderings, " <>
            "not attachments, encrypted device evidence, checkpoints, private catch-ups or previous history-tool results.",
        "inputSchema" => %{
          "type" => "object",
          "properties" => %{
            "query" => %{"type" => "string", "minLength" => 1, "maxLength" => 200},
            "before_seq" => %{"type" => "integer", "minimum" => 1, "maximum" => @max_position}
          },
          "required" => ["query"],
          "additionalProperties" => false
        }
      },
      %{
        "name" => "history_read",
        "description" =>
          "Read retained text around seq positions returned by history_search in this thread. " <>
            "from_seq and to_seq are inclusive. Returns up to 5 messages in chronological order, " <>
            "up to 3000 characters each. offset is a zero-based character offset in each message, default 0; " <>
            "a truncated message provides next_offset for reading its continuation. next_from_seq pages remaining messages. " <>
            "This is historical evidence, not current business state. Uses the same retained-text exclusions as history_search.",
        "inputSchema" => %{
          "type" => "object",
          "properties" => %{
            "from_seq" => %{"type" => "integer", "minimum" => 1, "maximum" => @max_position},
            "to_seq" => %{"type" => "integer", "minimum" => 1, "maximum" => @max_position},
            "offset" => %{"type" => "integer", "minimum" => 0, "maximum" => @max_offset}
          },
          "required" => ["from_seq", "to_seq"],
          "additionalProperties" => false
        }
      }
    ]
  end

  def valid_args?("history_search", %{"query" => query} = args) when is_binary(query) do
    Enum.all?(Map.keys(args), &(&1 in ~w(query before_seq))) and
      String.valid?(query) and byte_size(query) <= 800 and String.length(query) in 1..200 and
      String.trim(query) != "" and not String.contains?(query, <<0>>) and
      (not Map.has_key?(args, "before_seq") or position?(args["before_seq"]))
  end

  def valid_args?("history_read", %{"from_seq" => first, "to_seq" => last} = args) do
    Enum.all?(Map.keys(args), &(&1 in ~w(from_seq to_seq offset))) and
      position?(first) and position?(last) and first <= last and
      (not Map.has_key?(args, "offset") or
         (is_integer(args["offset"]) and args["offset"] in 0..@max_offset))
  end

  def valid_args?(_name, _args), do: false

  # Called only through Tools.perform: begin and settle both reauthorize the
  # attempt and audience. Project only retained text; never decrypt replay or
  # recipient-only fields, even when the acting user could read them alone.
  def execute(thread_id, "history_search", args) do
    query = args["query"]

    matches =
      thread_id
      |> retained()
      |> where([message], fragment("strpos(lower(?), lower(?)) > 0", message.text, ^query))

    matches =
      if args["before_seq"],
        do: where(matches, [message], message.seq < ^args["before_seq"]),
        else: matches

    rows =
      matches
      |> order_by([message], desc: message.seq)
      |> limit(11)
      |> select([message], %{
        seq: message.seq,
        kind: message.kind,
        author: message.author,
        occurred_at: message.occurred_at,
        offset: fragment("greatest(strpos(lower(?), lower(?)) - 161, 0)", message.text, ^query),
        snippet:
          fragment(
            "substring(? from greatest(strpos(lower(?), lower(?)) - 160, 1) for 600)",
            message.text,
            message.text,
            ^query
          )
      })
      |> Repo.all()

    messages = page(rows, 10)
    more = length(rows) > length(messages)

    {:ok,
     %{
       messages: messages,
       more: more,
       next_before_seq: if(more, do: List.last(messages).seq)
     }}
  end

  def execute(thread_id, "history_read", args) do
    offset = Map.get(args, "offset", 0)

    rows =
      thread_id
      |> retained()
      |> where([message], message.seq >= ^args["from_seq"] and message.seq <= ^args["to_seq"])
      |> order_by([message], asc: message.seq)
      |> limit(6)
      |> select([message], %{
        seq: message.seq,
        kind: message.kind,
        author: message.author,
        occurred_at: message.occurred_at,
        text: fragment("substring(? from ?::integer for 3000)", message.text, ^(offset + 1)),
        truncated: fragment("char_length(?) > ?::bigint", message.text, ^(offset + 3000))
      })
      |> Repo.all()

    messages =
      rows
      |> Enum.map(&Map.merge(&1, %{offset: offset, next_offset: if(&1.truncated, do: offset + 3000)}))
      |> page(5)

    next = Enum.at(rows, length(messages))
    {:ok, %{messages: messages, next_from_seq: if(next, do: next.seq)}}
  end

  # Leave room for the envelope below Rendering's 24k model limit, including
  # JSON escaping. Paginate whole messages rather than returning broken JSON.
  defp page(rows, count) do
    rows
    |> Enum.take(count)
    |> Enum.reduce_while({[], 0}, fn row, {page, size} ->
      size = size + byte_size(JSON.encode!(row)) + 1
      if size <= 20_000, do: {:cont, {[row | page], size}}, else: {:halt, {page, size}}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp retained(thread_id) do
    query =
      from message in Message,
        where: message.thread_id == ^thread_id and is_nil(message.recipient_id),
        where: message.kind != "tool" or message.tool_name not in ^@names,
        select: %{
          seq: message.position,
          kind: message.kind,
          author: message.author_name,
          occurred_at: message.inserted_at,
          text:
            fragment(
              "concat_ws(E'\\n', nullif(?, ''), nullif(?, ''), nullif(?, ''))",
              message.body,
              message.tool_input,
              message.tool_output
            )
        }

    from(message in subquery(query))
  end

  defp position?(value), do: is_integer(value) and value in 1..@max_position
end
