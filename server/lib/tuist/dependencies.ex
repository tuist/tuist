defmodule Tuist.Dependencies do
  @moduledoc "Build-scoped package observations from native reporters and Struo."
  import Ecto.Query

  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.Dependency
  alias Tuist.OnceEvents.DependencyInventory
  alias Tuist.OnceEvents.DependencyScope
  alias Tuist.Repo

  @page_size 50
  @table "build_dependency_inventories"

  # Native reports may still be buffered in ClickHouse when the inventory arrives.
  def put(project, system, id, %{version: 1, scope: scope, dependencies: rows} = body)
      when system in ~w(xcode gradle mix cargo bazel) do
    if system == to_string(project.build_system) and valid?(id) and valid?(scope) and
         Enum.all?(rows, &valid_package?/1) and byte_size(JSON.encode!(body)) <= 1_048_576 do
      packages = rows |> Enum.map(&package/1) |> Enum.uniq() |> Enum.sort()
      key = %{project_id: project.id, build_system: system, build_id: normalize(system, id)}
      inventory = %{"scope" => scope, "dependencies" => packages}
      row = Map.merge(key, %{inventory: inventory, inserted_at: DateTime.utc_now(:second)})

      case Repo.insert_all(@table, [row], on_conflict: :nothing) do
        {1, _} -> :ok
        {0, _} -> if fetch(key) == inventory, do: :ok, else: {:error, :conflict}
      end
    else
      {:error, :invalid}
    end
  end

  def put(_, _, _, _), do: {:error, :invalid}

  defp package(row) do
    %{
      "namespace" => row.namespace,
      "name" => row.name,
      "version" => row.version,
      "revision" => Map.get(row, :revision) || ""
    }
  end

  defp valid_package?(row) do
    valid?(row.namespace) and valid?(row.name) and (row.version == "" or valid?(row.version)) and
      (Map.get(row, :revision) in [nil, ""] or valid?(row.revision))
  end

  defp valid?(text), do: is_binary(text) and byte_size(text) in 1..512 and not Regex.match?(~r/\p{Cc}/u, text)

  defp normalize(system, id) when system in ~w(gradle xcode mix cargo), do: String.downcase(id)
  defp normalize(_, id), do: id

  defp fetch(key) do
    Repo.one(from i in @table, where: ^Map.to_list(key), select: i.inventory)
  end

  def snapshot(project_id, system, id) do
    fetch(%{project_id: project_id, build_system: system, build_id: normalize(system, id)})
  end

  def list(project_id, system, id, page) do
    {status, rows} = read(project_id, system, normalize(system, id), (page - 1) * @page_size)

    %{
      build_system: system,
      build_id: id,
      status: status,
      has_more: length(rows) > @page_size,
      dependencies: Enum.take(rows, @page_size)
    }
  end

  defp read(project_id, "once", id, offset) do
    case OnceEvents.get_run(project_id, id) do
      nil ->
        {"not_reported", []}

      run ->
        rows =
          Repo.all(
            from d in Dependency,
              join: s in DependencyScope,
              on: s.id == d.scope_record_id,
              where: s.once_run_id == ^run.id,
              order_by: [s.scope_id, d.id],
              offset: ^offset,
              limit: ^(@page_size + 1),
              select: %{scope: s.scope_id, namespace: d.namespace, name: d.name, version: d.version, revision: d.revision}
          )

        {DependencyInventory.status(run), rows}
    end
  end

  defp read(project_id, system, id, offset) do
    case snapshot(project_id, system, id) do
      nil ->
        {"not_reported", []}

      %{"scope" => scope, "dependencies" => rows} ->
        {"partial", rows |> Enum.slice(offset, @page_size + 1) |> Enum.map(&Map.put(&1, "scope", scope))}
    end
  end
end
