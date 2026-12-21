defmodule Tuist.Ops.ClickHouse do
  @moduledoc """
  Bounded, read-only ClickHouse inspection for the internal Atlas workload.

  Callers can run analytical queries and discover tables in the application
  database. Every query is forced into read-only mode and receives stricter
  execution, scan, memory, thread, and result limits than regular application
  reads.
  """

  alias Tuist.OpsClickHouseRepo

  require Logger

  # Atlas time-series widgets aggregate by day (up to ~365 rows for a 12-month
  # window) and per-table listings enumerate all app tables (currently ~90). A
  # 200-row cap forced `result_overflow_mode: throw`, so the widget rendered
  # "Unavailable" whenever a series spanned enough days. The memory/time/bytes
  # safeties below still bound the query cost.
  @max_rows 10_000
  @max_execution_time_seconds 10
  @request_timeout_milliseconds 15_000
  @max_memory_usage_bytes 1024 * 1024 * 1024
  @max_rows_to_read 100_000_000
  @max_bytes_to_read 5_000_000_000
  @max_result_bytes 5 * 1024 * 1024
  @max_threads 2
  # Every table function ClickHouse 26.1 lists in system.table_functions except
  # the generators (numbers, zeros, generateRandom, generate_series, values) and
  # format/input. `loop` and the mergeTree* functions take a database name as a
  # bare argument, so they would reach system tables past the check below.
  @prohibited_table_functions ~w(
    arrowflight
    azureblobstorage
    azureblobstoragecluster
    azurequeue
    cluster
    clusterallreplicas
    cosn
    deltalake
    deltalakeazure
    deltalakeazurecluster
    deltalakecluster
    deltalakelocal
    deltalakes3
    deltalakes3cluster
    dictionary
    executable
    executablepool
    file
    filecluster
    gcs
    gcscluster
    hdfs
    hdfscluster
    hive
    hudi
    hudicluster
    iceberg
    icebergazure
    icebergazurecluster
    icebergcluster
    iceberghdfs
    iceberghdfscluster
    iceberglocal
    iceberglocalcluster
    icebergs3
    icebergs3cluster
    jdbc
    kafka
    loop
    merge
    mergetreeanalyzeindexes
    mergetreeanalyzeindexesuuid
    mergetreeindex
    mergetreeprojection
    mongodb
    mysql
    null
    odbc
    oss
    paimon
    paimonazure
    paimonazurecluster
    paimoncluster
    paimonhdfs
    paimonhdfscluster
    paimonlocal
    paimons3
    paimons3cluster
    postgresql
    prometheusquery
    prometheusqueryrange
    redis
    remote
    remotesecure
    s3
    s3cluster
    sqlite
    timeseriesdata
    timeseriesmetrics
    timeseriesselector
    timeseriestags
    url
    urlcluster
    view
    viewexplain
    viewifpermitted
    ytsaurus
  )
  @prohibited_table_function_patterns Enum.map(
                                        @prohibited_table_functions,
                                        &Regex.compile!("\\b#{&1}\\s*\\(")
                                      )
  @restricted_database_pattern ~r/\b(?:information_schema|system)\s*\./
  # `{db:Identifier}` substitutes a caller-supplied name the checks never see,
  # and the filter settings take SQL inside a string literal.
  @unchecked_sql_pattern ~r/\{\s*\w+\s*:\s*identifier\s*\}|\badditional_(?:table_filters|result_filter)\b/
  # ClickHouse's default max_query_size; it refuses longer statements anyway,
  # and the lexer below would spend quadratic time on some of them.
  @max_statement_bytes 256 * 1024
  @unsupported_output_clause_pattern ~r/\b(?:format\s+[a-z0-9_]+|into\s+outfile\b[^;]*)\s*$/i

  @doc """
  Runs a bounded read-only query.

  Named ClickHouse parameters use placeholders such as
  `{project_ids:Array(Int64)}` and are passed through `opts[:params]`.
  """
  def execute(statement, opts \\ []) do
    limit = opts |> Keyword.get(:limit, @max_rows) |> clamp_limit()
    params = Keyword.get(opts, :params, %{})
    allow_system_tables? = Keyword.get(opts, :allow_system_tables, false)

    with :ok <- validate_params(params),
         {:ok, normalized_statement} <- validate_statement(statement, allow_system_tables?),
         result_limit = limit + 1,
         {:ok, payload} <-
           run_query(bound_statement(normalized_statement, result_limit), params, result_limit) do
      {:ok, build_result(payload, limit)}
    end
  end

  @doc "Lists tables in the configured application database."
  def list_table_overviews do
    statement = """
    SELECT
      database,
      name,
      engine,
      coalesce(total_rows, 0) AS estimated_rows,
      coalesce(total_bytes, 0) AS size_bytes,
      formatReadableSize(coalesce(total_bytes, 0)) AS size
    FROM system.tables
    WHERE database = currentDatabase()
      AND is_temporary = 0
    ORDER BY size_bytes DESC, name
    """

    with {:ok, result} <- execute(statement, allow_system_tables: true) do
      {:ok, result.rows}
    end
  end

  @doc "Lists column metadata for a table in the configured application database."
  def list_table_columns(database, name) do
    statement = """
    SELECT
      name,
      type,
      default_kind,
      default_expression,
      comment,
      is_in_primary_key,
      is_in_sorting_key
    FROM system.columns
    WHERE database = {database:String}
      AND database = currentDatabase()
      AND table = {table:String}
    ORDER BY position
    """

    with {:ok, result} <-
           execute(statement,
             params: %{
               "database" => database,
               "table" => name
             },
             allow_system_tables: true
           ) do
      {:ok, result.rows}
    end
  end

  @doc "Whether a table belongs to the configured application database."
  def app_table_exists?(database, name) do
    statement = """
    SELECT count() AS matching_tables
    FROM system.tables
    WHERE database = {database:String}
      AND database = currentDatabase()
      AND name = {table:String}
      AND is_temporary = 0
    """

    with {:ok, %{rows: [%{"matching_tables" => matching_tables}]}} <-
           execute(statement,
             params: %{
               "database" => database,
               "table" => name
             },
             allow_system_tables: true,
             limit: 1
           ) do
      {:ok, matching_tables > 0}
    end
  end

  defp validate_params(params) when is_map(params), do: :ok
  defp validate_params(_params), do: {:error, "Query parameters must be an object"}

  defp validate_statement(statement, allow_system_tables?) when is_binary(statement) do
    normalized_statement = statement |> String.trim() |> String.trim_trailing(";") |> String.trim()

    case byte_size(normalized_statement) <= @max_statement_bytes and
           statement_for_validation(normalized_statement) do
      false ->
        {:error, "Query is longer than 256 KiB"}

      :error ->
        {:error, "Unterminated literal or comment, or syntax the query endpoint does not support"}

      validation_statement ->
        check_statement(normalized_statement, validation_statement, allow_system_tables?)
    end
  end

  defp validate_statement(_statement, _allow_system_tables?), do: {:error, "Query must be a string"}

  defp check_statement(normalized_statement, validation_statement, allow_system_tables?) do
    cond do
      normalized_statement == "" ->
        {:error, "Empty query"}

      prohibited_table_function?(validation_statement) ->
        {:error, "External and cluster table functions are not allowed"}

      Regex.match?(@unchecked_sql_pattern, validation_statement) ->
        {:error, "Identifier parameters and filter settings are not supported"}

      not allow_system_tables? and Regex.match?(@restricted_database_pattern, validation_statement) ->
        {:error, "System metadata tables are not available through the query endpoint"}

      Regex.match?(@unsupported_output_clause_pattern, validation_statement) ->
        {:error, "FORMAT and INTO OUTFILE clauses are not supported"}

      Regex.match?(~r/^(?:select|with)\b/i, normalized_statement) ->
        {:ok, normalized_statement}

      true ->
        {:error, "Only SELECT and WITH statements are allowed"}
    end
  end

  # An outer limit bounds the response without trying to parse or rewrite the
  # caller's own LIMIT, UNION, SETTINGS, or nested query clauses.
  defp bound_statement(statement, result_limit) do
    """
    SELECT *
    FROM (
      #{statement}
    )
    LIMIT #{result_limit}
    """
  end

  defp run_query(statement, params, result_limit) do
    settings = [
      max_execution_time: @max_execution_time_seconds,
      max_memory_usage: @max_memory_usage_bytes,
      max_rows_to_read: @max_rows_to_read,
      max_bytes_to_read: @max_bytes_to_read,
      max_threads: @max_threads,
      max_result_rows: result_limit,
      max_result_bytes: @max_result_bytes,
      max_block_size: result_limit,
      result_overflow_mode: "throw",
      output_format_json_quote_64bit_integers: 0
    ]

    if Process.whereis(OpsClickHouseRepo) do
      do_run_query(statement, params, settings)
    else
      {:error, :unavailable}
    end
  end

  defp do_run_query(statement, params, settings) do
    case OpsClickHouseRepo.query(statement, params,
           settings: settings,
           timeout: @request_timeout_milliseconds,
           format: "JSONCompact",
           decode: false
         ) do
      {:ok, %{data: data}} ->
        decode_result(data)

      {:error, %DBConnection.ConnectionError{}} ->
        {:error, :unavailable}

      {:error, %Mint.TransportError{}} ->
        {:error, :unavailable}

      {:error, error} ->
        log_query_failure(error)
        {:error, :query_failed}
    end
  rescue
    _error in [DBConnection.ConnectionError, Mint.TransportError] ->
      {:error, :unavailable}

    error ->
      log_query_failure(error)
      {:error, :query_failed}
  catch
    :exit, reason ->
      Logger.warning("Internal ClickHouse query process exited: #{inspect(reason)}")
      {:error, :unavailable}
  end

  defp decode_result(data) do
    if IO.iodata_length(data) > @max_result_bytes do
      {:error, :result_too_large}
    else
      decode_bounded_result(data)
    end
  end

  defp decode_bounded_result(data) do
    case data |> IO.iodata_to_binary() |> JSON.decode() do
      {:ok, %{"meta" => metadata, "data" => rows}} when is_list(metadata) and is_list(rows) ->
        columns = Enum.map(metadata, &Map.fetch!(&1, "name"))
        {:ok, %{columns: columns, rows: rows}}

      {:ok, _payload} ->
        Logger.warning("Internal ClickHouse query returned an unexpected response")
        {:error, :query_failed}

      {:error, reason} ->
        Logger.warning("Internal ClickHouse response decoding failed: #{inspect(reason)}")
        {:error, :query_failed}
    end
  end

  defp log_query_failure(error) do
    Logger.warning("Internal ClickHouse query failed: #{inspect(error)}")
  end

  # The deny-list must see every byte ClickHouse treats as SQL. Regexes that
  # strip literals and comments one after the other disagree with ClickHouse
  # whenever one hides the start of the other (a quote inside a comment, a
  # comment marker inside a heredoc), so this walks the statement token by
  # token the way ClickHouse's lexer does (src/Parsers/Lexer.cpp, 26.1):
  # comments become whitespace, string literals and heredocs become `''`, and
  # quoted identifiers become their name between spaces. Statements it cannot tokenize, which
  # ClickHouse would also refuse, are rejected.
  defp statement_for_validation(statement) do
    # ClickHouse lexes the statement inside `bound_statement/2`: an opening
    # bracket precedes it and a newline follows it.
    case lex(statement <> "\n", 0, :other, []) do
      {:ok, iodata} -> iodata |> IO.iodata_to_binary() |> String.downcase()
      :error -> :error
    end
  end

  defp lex(s, i, _prev, acc) when i >= byte_size(s), do: {:ok, acc}

  defp lex(s, i, prev, acc) do
    case token(s, i, :binary.at(s, i), prev) do
      {:ok, next, type, text} when type in [:whitespace, :comment] -> lex(s, next, prev, [acc, text])
      {:ok, next, type, text} -> lex(s, next, type, [acc, text])
      :error -> :error
    end
  end

  defp token(_s, i, c, _prev) when c in ~c" \t\n\r\f\v", do: {:ok, i + 1, :whitespace, " "}
  defp token(s, i, c, prev) when c in ?0..?9, do: number(s, i, prev)
  defp token(s, i, ?', _prev), do: quoted(s, i, ?', :string)
  defp token(s, i, ?", _prev), do: quoted(s, i, ?", :quoted_identifier)
  defp token(s, i, ?`, _prev), do: quoted(s, i, ?`, :quoted_identifier)
  defp token(_s, i, ?), _prev), do: {:ok, i + 1, :closing_round, ")"}
  defp token(_s, i, ?], _prev), do: {:ok, i + 1, :closing_square, "]"}

  defp token(s, i, ?., prev) do
    if not digit?(byte(s, i + 1)) or
         prev in [:closing_round, :closing_square, :bareword, :quoted_identifier, :number] do
      {:ok, i + 1, :dot, "."}
    else
      j = (i + 1) |> digits(s, true, false) |> exponent(s, false)
      {:ok, j, :number, binary_part(s, i, j - i)}
    end
  end

  defp token(s, i, ?-, _prev) do
    case byte(s, i + 1) do
      ?> -> {:ok, i + 2, :other, "->"}
      ?- -> line_comment(s, i + 2)
      _ -> {:ok, i + 1, :other, "-"}
    end
  end

  defp token(s, i, ?/, _prev) do
    case byte(s, i + 1) do
      ?/ -> line_comment(s, i + 2)
      ?* -> block_comment(s, i + 2, 1)
      _ -> {:ok, i + 1, :other, "/"}
    end
  end

  # `# ` and `#!` start a comment; any other `#` is a lexer error.
  defp token(s, i, ?#, _prev) do
    if byte(s, i + 1) in [?\s, ?!], do: line_comment(s, i + 1), else: :error
  end

  # `\G` is one token; a lone backslash is a lexer error.
  defp token(s, i, ?\\, _prev) do
    if byte(s, i + 1) == ?G, do: {:ok, i + 2, :other, "\\G"}, else: :error
  end

  defp token(s, i, 0xE2, _prev) do
    cond do
      # U+2212 MINUS SIGN
      byte(s, i + 1) == 0x88 and byte(s, i + 2) == 0x92 ->
        {:ok, i + 3, :other, "-"}

      # ‘string’ and “identifier”
      i + 5 < byte_size(s) and byte(s, i + 1) == 0x80 and byte(s, i + 2) in [0x98, 0x9C] ->
        unicode_quoted(s, i, i + 3, byte(s, i + 2) + 1)

      true ->
        :error
    end
  end

  defp token(s, i, ?$, _prev) do
    cond do
      heredoc_end = heredoc_end(s, i) -> {:ok, heredoc_end, :string, "''"}
      word_char?(byte(s, i + 1)) -> bareword(s, i)
      true -> {:ok, i + 1, :other, "$"}
    end
  end

  defp token(s, i, c, _prev) do
    cond do
      c in ~c"xXbB" and byte(s, i + 1) == ?' and i + 2 < byte_size(s) ->
        hex_or_binary_string(s, i, c in ~c"xX")

      word_char?(c) ->
        bareword(s, i)

      # Other non-ASCII bytes are Unicode whitespace or errors to ClickHouse;
      # telling them apart would need its UTF-8 tables.
      c >= 0x80 ->
        :error

      true ->
        {:ok, i + 1, :other, <<c>>}
    end
  end

  defp bareword(s, i) do
    j = skip_while(s, i + 1, &(word_char?(&1) or &1 == ?$))
    {:ok, j, :bareword, binary_part(s, i, j - i)}
  end

  # After a dot only a plain integer follows, so `t.1.1` reads as two accesses.
  defp number(s, i, :dot) do
    (i + 1) |> digits(s, false, false) |> number_or_bareword(s, i)
  end

  defp number(s, i, _prev) do
    {j, hex?, start_of_block?} =
      cond do
        byte(s, i) == ?0 and byte(s, i + 1) in ~c"xX" and hex_digit?(byte(s, i + 2)) -> {i + 2, true, true}
        byte(s, i) == ?0 and byte(s, i + 1) in ~c"bB" and byte(s, i + 2) in ~c"01" -> {i + 2, false, true}
        true -> {i + 1, false, false}
      end

    j = digits(j, s, start_of_block?, hex?)
    j = if byte(s, j) == ?., do: digits(j + 1, s, true, hex?), else: j

    j |> exponent(s, hex?) |> number_or_bareword(s, i)
  end

  defp digits(j, s, start_of_block?, hex?) do
    c = byte(s, j)
    digit? = if hex?, do: hex_digit?(c), else: digit?(c)

    if digit? or number_separator?(s, j, start_of_block?, hex?),
      do: digits(j + 1, s, false, hex?),
      else: j
  end

  defp exponent(j, s, hex?) do
    markers = if hex?, do: ~c"pP", else: ~c"eE"

    if j + 1 < byte_size(s) and byte(s, j) in markers do
      j = if j + 2 < byte_size(s) and byte(s, j + 1) in ~c"+-", do: j + 2, else: j + 1
      digits(j, s, true, false)
    else
      j
    end
  end

  # `1abc` is a bare word; word characters after a number that took any other
  # character (`1.5x`, `1e-x`) are a lexer error.
  defp number_or_bareword(j, s, i) do
    if word_char?(byte(s, j)) do
      k = skip_while(s, j + 1, &word_char?/1)
      text = binary_part(s, i, k - i)

      if text |> :binary.bin_to_list() |> Enum.all?(&(word_char?(&1) or &1 == ?$)),
        do: {:ok, k, :bareword, text},
        else: :error
    else
      {:ok, j, :number, binary_part(s, i, j - i)}
    end
  end

  defp number_separator?(s, j, start_of_block?, hex?) do
    next = byte(s, j + 1)

    byte(s, j) == ?_ and not start_of_block? and next != nil and
      if(hex?, do: hex_digit?(next), else: digit?(next))
  end

  defp quoted(s, i, quote, type) do
    case quoted_end(s, i + 1, quote) do
      {:ok, j} when type == :string ->
        {:ok, j, :string, "''"}

      {:ok, j} ->
        name = binary_part(s, i + 1, j - i - 2)

        # ClickHouse decodes escape sequences in quoted identifiers, so
        # `sy\x73tem` names `system`. Table and function names never need them.
        if String.contains?(name, "\\"), do: :error, else: {:ok, j, type, " #{name} "}

      :error ->
        :error
    end
  end

  defp quoted_end(s, j, quote) do
    case byte(s, j) do
      nil -> :error
      ^quote -> if byte(s, j + 1) == quote, do: quoted_end(s, j + 2, quote), else: {:ok, j + 1}
      ?\\ -> if byte(s, j + 1) == nil, do: :error, else: quoted_end(s, j + 2, quote)
      _ -> quoted_end(s, j + 1, quote)
    end
  end

  defp unicode_quoted(s, i, j, closing) do
    case :binary.match(s, <<0xE2>>, scope: {j, byte_size(s) - j}) do
      {p, 1} when p + 2 < byte_size(s) ->
        cond do
          byte(s, p + 1) != 0x80 or byte(s, p + 2) != closing -> unicode_quoted(s, i, p + 1, closing)
          closing == 0x99 -> {:ok, p + 3, :string, "''"}
          true -> {:ok, p + 3, :quoted_identifier, " #{binary_part(s, i + 3, p - i - 3)} "}
        end

      _ ->
        :error
    end
  end

  # `$tag$ ... $tag$`, where the tag is word characters and may be empty.
  defp heredoc_end(s, i) do
    with {tag_end, 1} <- :binary.match(s, "$", scope: {i + 1, byte_size(s) - i - 1}),
         tag = binary_part(s, i, tag_end + 1 - i),
         true <- tag |> binary_part(1, byte_size(tag) - 2) |> :binary.bin_to_list() |> Enum.all?(&word_char?/1),
         {close, _} <- :binary.match(s, tag, scope: {tag_end + 1, byte_size(s) - tag_end - 1}) do
      close + byte_size(tag)
    else
      _ -> nil
    end
  end

  defp hex_or_binary_string(s, i, hex?) do
    j = skip_while(s, i + 2, if(hex?, do: &hex_digit?/1, else: &(&1 in ~c"01")))
    if byte(s, j) == ?', do: {:ok, j + 1, :string, "''"}, else: :error
  end

  defp line_comment(s, j) do
    case :binary.match(s, "\n", scope: {j, byte_size(s) - j}) do
      {newline, 1} -> {:ok, newline, :comment, " "}
      :nomatch -> {:ok, byte_size(s), :comment, " "}
    end
  end

  # Block comments nest.
  defp block_comment(s, j, depth) do
    case {byte(s, j), byte(s, j + 1)} do
      {_, nil} -> :error
      {?/, ?*} -> block_comment(s, j + 2, depth + 1)
      {?*, ?/} when depth == 1 -> {:ok, j + 2, :comment, " "}
      {?*, ?/} -> block_comment(s, j + 2, depth - 1)
      _ -> block_comment(s, j + 1, depth)
    end
  end

  defp skip_while(s, j, fun) do
    c = byte(s, j)
    if c != nil and fun.(c), do: skip_while(s, j + 1, fun), else: j
  end

  defp byte(s, j) when j < byte_size(s), do: :binary.at(s, j)
  defp byte(_s, _j), do: nil

  defp digit?(c), do: c in ?0..?9
  defp hex_digit?(c), do: c in ?0..?9 or c in ?a..?f or c in ?A..?F
  defp word_char?(c), do: c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c == ?_

  defp prohibited_table_function?(statement) do
    Enum.any?(@prohibited_table_function_patterns, &Regex.match?(&1, statement))
  end

  defp build_result(%{columns: columns, rows: rows}, limit) do
    {kept_rows, truncated?} =
      if length(rows) > limit do
        {Enum.take(rows, limit), true}
      else
        {rows, false}
      end

    %{
      columns: columns,
      rows: Enum.map(kept_rows, &Map.new(Enum.zip(columns, &1))),
      num_rows: length(kept_rows),
      truncated?: truncated?
    }
  end

  defp clamp_limit(limit) when is_integer(limit) and limit > 0, do: min(limit, @max_rows)
  defp clamp_limit(_limit), do: @max_rows
end
