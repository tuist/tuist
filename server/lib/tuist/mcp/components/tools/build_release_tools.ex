defmodule Tuist.MCP.Components.Tools.BuildReleaseTools do
  @moduledoc false

  @properties %{
    "account_handle" => %{"type" => "string", "description" => "The account handle (organization or user)."},
    "project_handle" => %{"type" => "string", "description" => "The project handle."},
    "build_id" => %{"type" => "string", "description" => "The build ID within this project."},
    "version" => %{"type" => "string", "description" => "The released version, for example 1.2.3."},
    "channel" => %{"type" => "string", "description" => "The release channel, for example production or beta."}
  }

  def input(:record) do
    %{
      "type" => "object",
      "properties" =>
        Map.put(@properties, "released_at", %{"type" => "string", "description" => "ISO 8601 release timestamp."}),
      "required" => ~w(account_handle project_handle build_id version),
      "additionalProperties" => false
    }
  end

  def input(:list) do
    %{
      "type" => "object",
      "properties" =>
        Map.put(@properties, "page", %{
          "type" => "integer",
          "minimum" => 1,
          "description" => "Page number (default: 1, 50 releases per page)."
        }),
      "required" => ~w(account_handle project_handle),
      "additionalProperties" => false
    }
  end

  def output(:record) do
    fields = ~w(build_id build_system version channel released_at)

    %{
      "type" => "object",
      "properties" => Map.new(fields, &{&1, %{"type" => "string"}}),
      "required" => fields,
      "additionalProperties" => false
    }
  end

  def output(:list) do
    %{
      "type" => "object",
      "properties" => %{
        "releases" => %{"type" => "array", "items" => output(:record), "maxItems" => 50},
        "has_more" => %{"type" => "boolean"}
      },
      "required" => ~w(releases has_more),
      "additionalProperties" => false
    }
  end

  def params(args, keys) do
    for key <- keys, name = Atom.to_string(key), Map.has_key?(args, name), into: %{}, do: {key, args[name]}
  end
end

defmodule Tuist.MCP.Components.Tools.RecordBuildRelease do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "record_build_release",
    title: "Record Build Release",
    read_only_hint: false,
    untrusted_output: true,
    authorize: [action: :create, category: :build],
    schema: Tuist.MCP.Components.Tools.BuildReleaseTools.input(:record),
    output_schema: Tuist.MCP.Components.Tools.BuildReleaseTools.output(:record)

  alias Tuist.BuildReleases
  alias Tuist.MCP.Components.Tools.BuildReleaseTools

  @impl EMCP.Tool
  def description,
    do: "Record that an existing build was released, without publishing it. The channel defaults to production."

  def execute(_conn, args, project) do
    params = BuildReleaseTools.params(args, [:build_id, :version, :channel, :released_at])

    case BuildReleases.record(project, params) do
      {:ok, release} ->
        {:ok, release}

      {:error, :not_found} ->
        {:error, "Build not found in this project."}

      {:error, :invalid} ->
        {:error, "Invalid build release. Check the build ID, version, channel and ISO 8601 release timestamp."}

      {:error, :conflict} ->
        {:error, "The release conflicts with an existing release."}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListBuildReleases do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_build_releases",
    title: "List Build Releases",
    read_only_hint: true,
    authorize: [action: :read, category: :build],
    schema: Tuist.MCP.Components.Tools.BuildReleaseTools.input(:list),
    output_schema: Tuist.MCP.Components.Tools.BuildReleaseTools.output(:list)

  alias Tuist.BuildReleases
  alias Tuist.MCP.Components.Tools.BuildReleaseTools

  @impl EMCP.Tool
  def description, do: "List a project's recorded releases, optionally filtered by channel, build ID and version."

  def execute(_conn, args, project) do
    params = BuildReleaseTools.params(args, [:build_id, :version, :channel, :page])

    case BuildReleases.list(project, params) do
      {:ok, result} -> {:ok, result}
      {:error, :invalid} -> {:error, "Invalid build release filters or page number."}
    end
  end
end
