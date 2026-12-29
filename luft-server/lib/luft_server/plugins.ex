defmodule LuftServer.Plugins do
  @moduledoc """
  The catalog of an organization's plugins: the name and icon native clients
  list in their sidebar. Each one is `plugins/<id>/plugin.json` on main of the
  organization's ops repository, so Git holds its history and who changed it.
  Callers pass a scope loaded for the acting person.

  What a plugin does lives apart, on the branch `plugins/<id>`: its contract,
  Lua, screens and records. Using one plugin then never moves main or another
  plugin's branch. `LuftServer.Plugins.Release` publishes there and
  `LuftServer.Plugins.Live` runs it.
  """

  alias LuftServer.Git
  alias LuftServer.Plugins.Release

  # Shipped plugins and clients name these, so add icons but never remove or
  # rename one. The core's `plugins` module lists the same names.
  @icons ~w(puzzle chart calendar chat check document folder globe heart lightbulb money people star support tag wrench)
  @id ~r/\A[a-z][a-z0-9-]{0,63}\z/
  @max_plugins 50

  def icons, do: @icons

  def list(%{organization_id: nil}), do: {:ok, []}

  def list(scope) do
    if Git.available?() do
      with {:ok, files} <- Git.files(scope.organization_id, "plugins/") do
        plugins =
          for {path, bytes} <- files,
              ["plugins", id, "plugin.json"] <- [String.split(path, "/")],
              {:ok, manifest} <- [decode(bytes)],
              do: present(id, manifest)

        {:ok, Enum.sort_by(plugins, &{String.downcase(&1.name), &1.id})}
      end
    else
      {:ok, []}
    end
  end

  @doc "Creates the plugin, or changes the given attributes of an existing one."
  def save(scope, id, attrs) do
    with :ok <- authorize(scope),
         :ok <- valid_id(id),
         {:ok, files} <- Git.files(scope.organization_id, "plugins/") do
      saved = files[path(id)]

      # Keep keys this version does not know, such as ones a newer server wrote.
      previous =
        case saved && decode(saved) do
          {:ok, manifest} -> manifest
          _ -> %{"format" => 1}
        end

      manifest = Map.merge(previous, Map.take(attrs, ~w(name icon)))
      created = is_nil(saved)

      with {:ok, manifest} <- validate(manifest),
           :ok <- if(created, do: fresh(scope, id, files), else: :ok),
           :ok <- write(scope, id, previous, manifest, created) do
        {:ok, Map.put(present(id, manifest), :created, created)}
      end
    end
  end

  @doc "Whether the plugin is in the catalog."
  def exists(scope, id) do
    with :ok <- authorize(scope),
         :ok <- valid_id(id),
         {:ok, files} <- Git.files(scope.organization_id, path(id)) do
      if Map.has_key?(files, path(id)), do: :ok, else: {:error, :not_found}
    end
  end

  @doc """
  Deletes the plugin. Its branch moves aside first, so a failure in between
  leaves a plugin that can be deleted again, never old records that a new plugin
  with the same id would find.
  """
  def delete(scope, id) do
    with :ok <- authorize(scope),
         :ok <- valid_id(id),
         {:ok, files} <- Git.files(scope.organization_id, "plugins/") do
      if Map.has_key?(files, path(id)) do
        # The second pass takes a version published during the first two steps.
        # Later ones find the plugin gone and move their own branch aside.
        with :ok <- archive(scope, id),
             :ok <- Git.commit(scope, "Delete plugin #{id}", path(id), :delete),
             do: archive(scope, id)
      else
        {:error, :not_found}
      end
    end
  end

  defp write(_scope, _id, manifest, manifest, false), do: :ok

  defp write(scope, id, _previous, manifest, created) do
    verb = if created, do: "Create", else: "Update"
    bytes = Jason.encode!(manifest, pretty: true) <> "\n"
    Git.commit(scope, "#{verb} plugin #{id}", path(id), bytes)
  end

  defp authorize(%{organization_id: nil}), do: {:error, :organization_required}
  defp authorize(%{can_create_threads: false}), do: {:error, :forbidden}
  defp authorize(_scope), do: :ok

  defp valid_id(id),
    do: if(is_binary(id) and Regex.match?(@id, id), do: :ok, else: {:error, :invalid_id})

  defp validate(%{"name" => name, "icon" => icon} = manifest) when is_binary(name) do
    name = String.trim(name)

    cond do
      not String.valid?(name) or String.length(name) not in 1..40 or
          name =~ ~r/[\p{C}\p{Zl}\p{Zp}]/u ->
        {:error, :invalid_name}

      icon not in @icons ->
        {:error, :invalid_icon}

      true ->
        {:ok, %{manifest | "name" => name}}
    end
  end

  defp validate(%{"icon" => _}), do: {:error, :invalid_name}
  defp validate(_), do: {:error, :invalid_icon}

  # A publish that raced a delete can leave a branch behind. Its records must not
  # show up in a new plugin with the same id.
  defp fresh(scope, id, files) do
    with :ok <- room(files), do: archive(scope, id)
  end

  defp archive(scope, id),
    do: Git.session(scope.organization_id, &Release.archive(&1, id))

  defp room(files) do
    count = Enum.count(files, fn {path, _} -> String.ends_with?(path, "/plugin.json") end)
    if count < @max_plugins, do: :ok, else: {:error, :too_many_plugins}
  end

  defp decode(bytes) do
    case Jason.decode(bytes) do
      {:ok, %{"name" => name, "icon" => icon} = manifest}
      when is_binary(name) and is_binary(icon) ->
        {:ok, manifest}

      _ ->
        :error
    end
  end

  defp present(id, manifest), do: %{id: id, name: manifest["name"], icon: manifest["icon"]}
  defp path(id), do: "plugins/#{id}/plugin.json"
end
