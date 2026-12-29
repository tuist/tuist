defmodule Tuist.BuildReleases do
  @moduledoc "Project-scoped reports of distribution, independent of build report retention."
  use Ecto.Schema

  import Ecto.Query

  alias Tuist.Bazel
  alias Tuist.Builds
  alias Tuist.Cargo
  alias Tuist.Gradle
  alias Tuist.OnceEvents
  alias Tuist.Repo

  schema "build_releases" do
    field :project_id, :integer
    field :build_system, :string
    field :build_id, :string
    field :channel, :string
    field :version, :string
    field :released_at, :utc_datetime_usec
    timestamps(type: :utc_datetime, updated_at: false)
  end

  @page_size 50
  @limits [build_id: 255, channel: 64, version: 128]

  def record(project, attrs) do
    channel = attrs[:channel] || "production"

    with true <- valid_fields?(%{version: attrs[:version], channel: channel, build_id: attrs[:build_id]}),
         {:ok, time} <- timestamp(attrs[:released_at]) do
      id = normalize(project.build_system, attrs.build_id)
      key = [project_id: project.id, build_system: to_string(project.build_system), build_id: id, channel: channel]

      # A retry must still succeed after the original build report expires.
      case Repo.get_by(__MODULE__, key) do
        nil -> insert(project, key, attrs.version, time)
        release -> replay(release, attrs.version, time)
      end
    else
      _ -> {:error, :invalid}
    end
  end

  defp insert(project, key, version, time) do
    if exists?(project.build_system, project.id, key[:build_id]) do
      now = DateTime.utc_now(:second)
      released_at = time || Ecto.Type.cast!(:utc_datetime_usec, now)
      row = Map.new(key ++ [version: version, released_at: released_at, inserted_at: now])

      case Repo.insert_all(__MODULE__, [row], on_conflict: :nothing, returning: true) do
        {1, [release]} -> {:ok, render(release)}
        {0, []} -> replay(Repo.get_by!(__MODULE__, key), version, time)
      end
    else
      {:error, :not_found}
    end
  end

  defp replay(%{version: version, released_at: at} = release, version, time) when is_nil(time) or at == time,
    do: {:ok, render(release)}

  defp replay(_, _, _), do: {:error, :conflict}

  def list(project, params) do
    page = Map.get(params, :page, 1)
    filters = Map.take(params, Keyword.keys(@limits))

    if page in 1..2_147_483_647 and valid_fields?(filters) do
      {id, filters} = Map.pop(filters, :build_id)

      rows =
        Repo.all(
          from r in __MODULE__,
            where: r.project_id == ^project.id,
            where: ^build_id_filter(id),
            where: ^Map.to_list(filters),
            order_by: [desc: r.released_at, desc: r.id],
            offset: ^((page - 1) * @page_size),
            limit: ^(@page_size + 1)
        )

      {:ok, %{releases: rows |> Enum.take(@page_size) |> Enum.map(&render/1), has_more: length(rows) > @page_size}}
    else
      {:error, :invalid}
    end
  end

  defp build_id_filter(nil), do: true

  defp build_id_filter(id) do
    dynamic([r], r.build_id == ^id or (r.build_system not in ["bazel", "once"] and r.build_id == ^String.downcase(id)))
  end

  defp render(row) do
    row
    |> Map.take([:build_id, :build_system, :version, :channel, :released_at])
    |> Map.update!(:released_at, fn
      %{microsecond: {0, _}} = at -> at |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      at -> DateTime.to_iso8601(at)
    end)
  end

  defp valid_fields?(fields) do
    Enum.all?(fields, fn {key, value} ->
      is_binary(value) and byte_size(value) in 1..@limits[key] and String.trim(value) == value and
        not String.contains?(value, <<0>>)
    end)
  end

  defp timestamp(nil), do: {:ok, nil}

  defp timestamp(s) when is_binary(s) do
    case DateTime.from_iso8601(s) do
      {:ok, dt, _} when dt.year in 1..9999 -> Ecto.Type.cast(:utc_datetime_usec, dt)
      _ -> :error
    end
  end

  defp timestamp(_), do: :error

  defp normalize(system, id) when system in [:bazel, :once], do: id
  defp normalize(_, id), do: String.downcase(id)

  # Ecto.UUID.cast also accepts 16 bytes as a raw UUID, which would give one build two identities.
  defp exists?(system, _, id) when system not in [:bazel, :once] and byte_size(id) != 36, do: false
  defp exists?(:xcode, p, id), do: match?({:ok, _}, Builds.get_build(id, project_id: p))
  defp exists?(:gradle, p, id), do: match?({:ok, _}, Gradle.get_build(id, project_id: p))
  defp exists?(:cargo, p, id), do: match?({:ok, _}, Cargo.get_build(id, p))
  defp exists?(:mix, p, id), do: match?({:ok, _}, Tuist.Mix.get_build(id, p))

  defp exists?(:bazel, p, id),
    do: match?({:ok, %{command: "build"}}, Bazel.get_invocation(p, id, include_cache_summary: false))

  defp exists?(:once, p, id), do: match?(%{kind: "build"}, OnceEvents.get_run(p, id))
end
