defmodule TuistCommon.Ingestion.Bufferable do
  @moduledoc """
  Makes an Ecto schema bufferable for ClickHouse ingestion.

  When used, defines `buffer_opts/0` on the schema and generates a
  `Buffer` submodule with `child_spec/1`, `insert/1`, `insert_all/1`,
  and `flush/0` that fan into `TuistCommon.Ingestion.Buffer`.

  ## Usage

      defmodule MySchema do
        use Ecto.Schema
        use TuistCommon.Ingestion.Bufferable,
          otp_app: :my_app,
          repo: MyApp.IngestRepo

        schema "my_table" do
          field :name, :string
          # ...
        end
      end

      # The generated Buffer submodule:
      MySchema.Buffer.insert(row)
      MySchema.Buffer.insert_all(rows)

  `otp_app` and `repo` are required. Defaults for `flush_interval_ms`,
  `max_buffer_size`, and `sync_writes` are read from
  `Application.get_env(otp_app, repo, [])`; a runtime
  `Application.get_env(otp_app, TuistCommon.Ingestion.Bufferable, [])`
  flag `write_through_repo: true` routes writes straight through the
  repo, which the test suite uses to keep assertions inline.
  """

  require Logger

  defmacro __using__(opts) do
    otp_app = Keyword.fetch!(opts, :otp_app)
    repo = Keyword.fetch!(opts, :repo)

    quote do
      @before_compile TuistCommon.Ingestion.Bufferable
      @tuist_common_ingestion_otp_app unquote(otp_app)
      @tuist_common_ingestion_repo unquote(repo)
    end
  end

  defmacro __before_compile__(env) do
    parent = env.module
    otp_app = Module.get_attribute(env.module, :tuist_common_ingestion_otp_app)
    repo = Module.get_attribute(env.module, :tuist_common_ingestion_repo)

    quote do
      def buffer_opts do
        TuistCommon.Ingestion.Bufferable.compile_time_prepare(__MODULE__)
      end

      defmodule Buffer do
        @moduledoc false
        use TuistCommon.Ingestion.Bufferable.BufferImpl,
          parent: unquote(parent),
          otp_app: unquote(otp_app),
          repo: unquote(repo)
      end
    end
  end

  @doc false
  def compile_time_prepare(schema) do
    all_fields = schema.__schema__(:fields)

    struct_defaults = Map.from_struct(schema.__struct__())

    fields =
      Enum.reject(all_fields, fn field ->
        Map.get(struct_defaults, field) == :database
      end)

    types =
      Enum.map(fields, fn field ->
        type = schema.__schema__(:type, field) || raise "missing type for #{field}"
        Ecto.Adapters.ClickHouse.Schema.remap_type(type, schema, field)
      end)

    source = schema.__schema__(:source)

    source
    |> insert_statement(fields, types)
    |> Map.put(:insert_opts,
      command: :insert,
      encode: false,
      source: source,
      cast_params: []
    )
  end

  @doc false
  def insert_statement(source, fields, types) do
    into = "INSERT INTO #{source} (#{Enum.join(fields, ", ")})"

    %{
      fields: fields,
      types: types,
      encoding_types: Ch.RowBinary.encoding_types(types),
      header:
        fields
        |> Enum.map(&to_string/1)
        |> Ch.RowBinary.encode_names_and_types(types)
        |> IO.iodata_to_binary(),
      insert_sql: "#{into} FORMAT RowBinaryWithNamesAndTypes",
      converting_insert_sql:
        "#{into} #{converting_select(fields, types)} FORMAT RowBinaryWithNamesAndTypes"
    }
  end

  @doc """
  Inserts RowBinary `rows` with a statement `insert_statement/3` prepared.

  ClickHouse rejects the batch when a column's type in the header is not exactly
  the table's, and a migration that changes a type, such as one that adds a value
  to an `Enum8`, runs while the previous release still writes. Such a batch is
  inserted again with `converting_insert_sql`, which has ClickHouse convert the
  types this release was compiled with to the table's. It is not the default
  because ClickHouse never inserts an `INSERT ... SELECT` asynchronously.

  ClickHouse also rejects a batch whose rows fall in more than 100 partitions, of
  the table or of a view it feeds. The same rows are rejected every time, so a
  buffer that kept them would never write again. Such a batch is inserted again
  without that limit. When a view caused the rejection, the table itself may already
  hold the rows, and gets them twice unless it deduplicates them. The other error
  with code 252, a table with too many unmerged parts, clears by itself and is
  returned for the caller to retry.
  """
  def insert(repo, statement, rows) do
    case insert_rows(repo, statement, rows) do
      {:error,
       %Ch.Error{code: 252, message: "Code: 252. DB::Exception: Too many partitions" <> _}} ->
        Logger.warning(
          "Rows for #{statement.insert_opts[:source]} span more partitions than ClickHouse allows in one insert; inserting them without that limit"
        )

        insert_rows(repo, allow_any_partition_count(statement), rows)

      result ->
        result
    end
  end

  defp insert_rows(repo, %{header: header, insert_opts: insert_opts} = statement, rows) do
    case repo.query(statement.insert_sql, [header | rows], insert_opts) do
      {:error, %Ch.Error{code: 117, message: "Code: 117. DB::Exception: Type of " <> _}} ->
        repo.query(statement.converting_insert_sql, [header | rows], insert_opts)

      result ->
        result
    end
  end

  defp allow_any_partition_count(statement) do
    update_in(statement.insert_opts, fn insert_opts ->
      Keyword.update(
        insert_opts,
        :settings,
        [throw_on_max_partitions_per_insert_block: 0],
        &Keyword.put(&1, :throw_on_max_partitions_per_insert_block, 0)
      )
    end)
  end

  # Enums go through their names: ClickHouse converts one enum to another by
  # number without checking it, so a value the table doesn't have would be stored
  # and make the column unreadable. Converting from the name rejects it.
  defp converting_select(fields, types) do
    columns =
      fields
      |> Enum.zip(types)
      |> Enum.map(fn {field, type} -> {field, encode_type(type)} end)

    structure =
      columns
      |> Enum.map_join(", ", fn {field, type} -> "`#{field}` #{type}" end)
      |> String.replace("\\", "\\\\")
      |> String.replace("'", "\\'")

    select =
      Enum.map_join(columns, ", ", fn {field, type} ->
        if type =~ "Enum", do: "toString(#{field})", else: to_string(field)
      end)

    "SELECT #{select} FROM input('#{structure}')"
  end

  defp encode_type(type) when is_binary(type), do: type
  defp encode_type(type), do: type |> Ch.Types.encode() |> IO.iodata_to_binary()
end
