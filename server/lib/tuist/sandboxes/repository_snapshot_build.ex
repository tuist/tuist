defmodule Tuist.Sandboxes.RepositorySnapshotBuild do
  @moduledoc "Durable repository setup build history, independent of builder and snapshot retention."
  use Ecto.Schema

  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Commands

  @primary_key {:id, :binary_id, autogenerate: false}
  @log_limit 1_048_576
  schema "sandbox_repository_snapshot_builds" do
    field :account_id, :integer
    field :agent_environment_id, :integer
    field :environment_name, :string
    field :repository, :string
    field :setup_sha256, :string
    field :platform, :string
    field :template, :string
    field :template_tag, :string
    field :vcpus, :integer
    field :state, :string, default: "building"
    field :snapshot_id, Ecto.UUID
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime
    field :error_message, :string
    field :stdout, :string, default: ""
    field :stderr, :string, default: ""
    field :logs_truncated, :boolean, default: false
    field :logs_available, :boolean, default: false
    field :logs_complete, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def start(build, environment) do
    Repo.insert!(%__MODULE__{
      id: build.id,
      account_id: environment.account_id,
      agent_environment_id: environment.id,
      environment_name: environment.name,
      repository: build.repository,
      setup_sha256: build.setup_sha256,
      # A Linux environment's Mac builds, and a repository setup's, run on
      # the build's own platform, template and the default macOS shape.
      platform: Atom.to_string(build.platform),
      template: build.template,
      vcpus:
        if(build.platform == :darwin,
          do: Sandboxes.platform_defaults(%{platform: :darwin}).vcpus,
          else: environment.vcpus
        )
    })
  end

  def capture(_build, nil), do: :ok

  def capture(build, sandbox) do
    case Repo.get(__MODULE__, build.id) do
      %__MODULE__{state: "building", logs_complete: false} = record ->
        Repo.update_all(from(b in __MODULE__, where: b.id == ^record.id and b.state == "building"),
          set: [started_at: record.started_at || sandbox.inserted_at, template_tag: sandbox.template_tag]
        )

        # Probe the lengths first so even very noisy failures retain their final error.
        with {:ok, %{status: status} = sizes} when status != "lost" <-
               Commands.read(sandbox, record.id, max_bytes: 0),
             {:ok, stdout, stderr, complete?} <-
               read_output(
                 sandbox,
                 record.id,
                 max(sizes.stdout_size - @log_limit, 0),
                 max(sizes.stderr_size - @log_limit, 0),
                 "",
                 "",
                 4
               ) do
          Repo.update_all(
            from(b in __MODULE__,
              where: [
                id: ^record.id,
                state: "building",
                logs_complete: false,
                stdout: ^record.stdout,
                stderr: ^record.stderr
              ]
            ),
            set: [
              stdout: bounded(stdout),
              stderr: bounded(stderr),
              logs_available: true,
              logs_complete: complete?,
              logs_truncated: sizes.stdout_size > @log_limit or sizes.stderr_size > @log_limit,
              updated_at: now()
            ]
          )
        end

      _ ->
        :ok
    end
  end

  defp read_output(_sandbox, _id, _so, _se, stdout, stderr, 0), do: {:ok, stdout, stderr, false}

  defp read_output(sandbox, id, so, se, stdout, stderr, remaining) do
    with {:ok, %{status: status} = output} when status != "lost" <-
           Commands.read(sandbox, id, stdout_offset: so, stderr_offset: se) do
      stdout = stdout <> output.stdout
      stderr = stderr <> output.stderr

      if (output.stdout_offset < output.stdout_size and byte_size(stdout) < @log_limit) or
           (output.stderr_offset < output.stderr_size and byte_size(stderr) < @log_limit) do
        read_output(sandbox, id, output.stdout_offset, output.stderr_offset, stdout, stderr, remaining - 1)
      else
        {:ok, stdout, stderr, output.complete}
      end
    end
  end

  def finish(id, state, attrs \\ []) do
    Repo.update_all(from(b in __MODULE__, where: b.id == ^id and b.state == "building"),
      set: [state: state, finished_at: now(), updated_at: now()] ++ attrs
    )

    :ok
  end

  @doc """
  A page of the account's prebuilds and their total. `opts`: `:search`
  (part of the repository), `:state` and `:repository` (each `{:==, value}`
  or `{:!=, value}`), `:sort_by` (`:started`, the default, or `:duration`,
  unfinished ones last) and `:sort_order` (`:desc`, the default, or `:asc`).
  """
  def list(account, page, size, opts \\ []) do
    query =
      Enum.reduce(opts, from(b in __MODULE__, where: b.account_id == ^account.id), fn
        {:search, search}, query when is_binary(search) and search != "" ->
          from(b in query, where: ilike(b.repository, ^"%#{String.replace(search, ~r/[\\%_]/, "\\\\\\0")}%"))

        {field, {:==, value}}, query when field in [:state, :repository] ->
          from(b in query, where: field(b, ^field) == ^value)

        {field, {:!=, value}}, query when field in [:state, :repository] ->
          from(b in query, where: field(b, ^field) != ^value)

        _opt, query ->
          query
      end)

    order = if Keyword.get(opts, :sort_order) == :asc, do: :asc, else: :desc

    order_by =
      case Keyword.get(opts, :sort_by) do
        :duration ->
          [
            {:"#{order}_nulls_last", dynamic([b], fragment("? - ?", b.finished_at, b.started_at))},
            {order, dynamic([b], b.inserted_at)}
          ]

        _started ->
          [{order, dynamic([b], b.inserted_at)}]
      end

    builds =
      Repo.all(
        from(b in query,
          order_by: ^(order_by ++ [{order, dynamic([b], b.id)}]),
          limit: ^size,
          offset: ^((page - 1) * size),
          select: struct(b, ^metadata_fields())
        )
      )

    {Enum.map(builds, &serialize(&1, false)), Repo.aggregate(query, :count)}
  end

  @doc "The repositories the account has prebuilds of."
  def repositories(account) do
    Repo.all(
      from(b in __MODULE__,
        where: b.account_id == ^account.id,
        distinct: true,
        order_by: b.repository,
        select: b.repository
      )
    )
  end

  def get(account, id, opts \\ []) do
    logs? = Keyword.get(opts, :logs, true)

    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        case Repo.one(from(b in __MODULE__, where: b.account_id == ^account.id and b.id == ^id)) do
          nil -> {:error, :not_found}
          build -> {:ok, serialize(build, logs?)}
        end

      :error ->
        {:error, :not_found}
    end
  end

  def delete_expired do
    cutoff = DateTime.add(now(), -30, :day)
    Repo.delete_all(from(b in __MODULE__, where: b.inserted_at < ^cutoff and b.state != "building"))
  end

  defp metadata_fields, do: __schema__(:fields) -- [:stdout, :stderr]
  defp serialize(build, logs?), do: Map.take(build, if(logs?, do: __schema__(:fields), else: metadata_fields()))
  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
  # PostgreSQL text cannot store NUL, and a tail can begin inside a UTF-8 character.
  defp bounded(text) do
    text
    |> binary_part(0, min(byte_size(text), @log_limit))
    |> String.replace_invalid("?")
    |> String.replace(<<0>>, "?")
  end
end
