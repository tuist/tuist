defmodule Tuist.MCP.ToolTest do
  use ExUnit.Case, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Environment
  alias Tuist.MCP.Components.Resources.PreviewApp
  alias Tuist.MCP.Components.Tools.GetLatestPreview
  alias Tuist.MCP.Components.Tools.GetPreview
  alias Tuist.MCP.Components.Tools.ListBundles
  alias Tuist.MCP.Server
  alias Tuist.MCP.Tool

  defmodule TupleTool do
    @moduledoc false
    use Tool,
      name: "tuple_tool",
      title: "Tuple tool",
      read_only_hint: true,
      schema: %{
        "type" => "object",
        "properties" => %{
          "pair" => %{
            "type" => "array",
            "prefixItems" => [%{"type" => "string"}, %{"type" => "integer"}],
            "items" => false,
            "minItems" => 2
          }
        },
        "required" => ["pair"],
        "additionalProperties" => false
      },
      output_schema: %{
        "type" => "object",
        "properties" => %{
          "pair" => %{
            "type" => "array",
            "prefixItems" => [%{"type" => "string"}, %{"type" => "integer"}],
            "items" => false,
            "minItems" => 2
          }
        },
        "required" => ["pair"],
        "additionalProperties" => false
      }

    @impl EMCP.Tool
    def description, do: "Exercise JSON Schema 2020-12 tuple validation."

    def execute(_conn, args), do: {:ok, args}
  end

  defp valid_payload do
    %{
      bundles: [
        %{
          id: "bundle-id",
          name: "App",
          app_bundle_id: "dev.tuist.app",
          version: "1.0.0",
          type: "app",
          supported_platforms: ["ios"],
          install_size: 1000,
          download_size: 900,
          git_branch: "main",
          git_commit_sha: "abc123",
          inserted_at: "2026-07-10T00:00:00Z"
        }
      ],
      pagination_metadata:
        Tool.pagination_metadata(%{
          has_next_page?: false,
          has_previous_page?: false,
          total_count: 1,
          total_pages: 1,
          current_page: 1,
          page_size: 20
        })
    }
  end

  describe "json_response/2" do
    test "returns both the encoded text content and the structured content" do
      response = Tool.json_response(valid_payload(), ListBundles)

      assert [%{"type" => "text", "text" => text}] = response["content"]
      assert JSON.decode!(text) == response["structuredContent"]
      assert response["structuredContent"]["bundles"] |> hd() |> Map.get("id") == "bundle-id"
    end

    test "raises in dev and test so schema drift fails loudly for developers" do
      payload = put_in(valid_payload(), [:bundles, Access.at(0), :install_size], nil)

      assert_raise RuntimeError, ~r/list_bundles returned invalid structured content/, fn ->
        Tool.json_response(payload, ListBundles)
      end
    end

    test "logs an error and still serves the payload outside dev and test" do
      stub(Environment, :dev?, fn -> false end)
      stub(Environment, :test?, fn -> false end)

      payload = put_in(valid_payload(), [:bundles, Access.at(0), :install_size], nil)

      log =
        capture_log(fn ->
          response = Tool.json_response(payload, ListBundles)

          assert response["structuredContent"]["bundles"] |> hd() |> Map.get("install_size") == nil
        end)

      assert log =~ "list_bundles returned invalid structured content"
      assert log =~ "[error]"
    end

    test "raises a descriptive error when a tool returns a payload that is not a map" do
      assert_raise ArgumentError, ~r/list_bundles must return a map as structured content/, fn ->
        Tool.json_response([1, 2, 3], ListBundles)
      end
    end
  end

  describe "validate_input/2" do
    test "uses 2020-12 by default for both arguments and structured results" do
      assert %{"structuredContent" => %{"pair" => ["key", 7]}} =
               TupleTool.call(Plug.Test.conn(:post, "/mcp"), %{"pair" => ["key", 7]})

      for pair <- [[7, "key"], ["key", 7, 9], ["key"]] do
        assert %{"isError" => true} = TupleTool.call(Plug.Test.conn(:post, "/mcp"), %{"pair" => pair})

        assert_raise RuntimeError, ~r/tuple_tool returned invalid structured content/, fn ->
          Tool.json_response(%{"pair" => pair}, TupleTool)
        end
      end
    end

    test "accepts valid tool arguments" do
      assert :ok = Tool.validate_input(ListBundles, %{"account_handle" => "acme", "project_handle" => "app"})
    end

    test "rejects an argument that does not match the declared schema" do
      assert {:error, "Arguments do not match the tool schema."} =
               Tool.validate_input(ListBundles, %{"account_handle" => "acme", "project_handle" => 1})
    end
  end

  describe "descriptor/1" do
    test "attaches the output schema without validating it at request time" do
      descriptor = Tool.descriptor(ListBundles)

      assert descriptor["outputSchema"] == ListBundles.output_schema()
      assert descriptor["name"] == "list_bundles"
      refute Map.has_key?(descriptor, "_meta")
    end

    test "links the tools that have an MCP Apps view to its resource" do
      uri = PreviewApp.uri()

      for tool <- [GetPreview, GetLatestPreview] do
        assert Tool.descriptor(tool)["_meta"] == %{"ui" => %{"resourceUri" => uri}}
      end

      assert %{resources: %{^uri => _}} = Server.server()
    end

    test "lets the preview card load icons from the server's origin" do
      stub(Environment, :app_url, fn _opts -> "https://tuist.example:8443/" end)

      assert PreviewApp.meta() == %{"ui" => %{"csp" => %{"resourceDomains" => ["https://tuist.example:8443"]}}}
    end
  end

  describe "validate_output_schema!/2" do
    test "rejects a schema that does not describe an object" do
      assert_raise ArgumentError, ~r/must provide an object output schema/, fn ->
        Tool.validate_output_schema!("bad_tool", %{"type" => "array"})
      end
    end

    test "returns the schema untouched when it describes an object" do
      schema = %{"type" => "object", "properties" => %{}}

      assert Tool.validate_output_schema!("good_tool", schema) == schema
    end
  end

  describe "pagination_metadata_schema/0" do
    test "accepts exactly what pagination_metadata/1 emits" do
      payload =
        %{
          has_next_page?: true,
          has_previous_page?: false,
          total_count: 42,
          total_pages: 3,
          current_page: 1,
          page_size: 20
        }
        |> Tool.pagination_metadata()
        |> JSON.encode!()
        |> JSON.decode!()

      assert :ok = ExJsonSchema.Validator.validate(Tool.pagination_metadata_schema(), payload)
    end
  end

  describe "resource_id/1" do
    @uuid "38338b32-3437-42e4-bc01-f048d6d3368f"

    test "extracts the identifier from a dashboard URL" do
      assert Tool.resource_id("https://tuist.dev/acme/app/builds/build-runs/#{@uuid}") == @uuid
    end

    test "ignores a trailing slash" do
      assert Tool.resource_id("https://tuist.dev/acme/app/builds/build-runs/#{@uuid}/") == @uuid
    end

    test "ignores a query string and a fragment" do
      assert Tool.resource_id("https://tuist.dev/acme/app/tests/test-runs/#{@uuid}?tab=modules") == @uuid
      assert Tool.resource_id("https://tuist.dev/acme/app/bundles/#{@uuid}#artifacts") == @uuid
    end

    test "is path-shape agnostic, so it covers every resource the dashboard links to" do
      for path <- [
            "acme/app/builds/build-runs",
            "acme/app/tests/test-runs",
            "acme/app/tests/test-cases",
            "acme/app/bundles",
            "acme/app/runs",
            "acme/app/gradle/builds"
          ] do
        assert Tool.resource_id("https://tuist.dev/#{path}/#{@uuid}") == @uuid
      end
    end

    test "accepts a URL from any host, including self-hosted instances" do
      assert Tool.resource_id("https://tuist.acme.io/acme/app/builds/build-runs/#{@uuid}") == @uuid
      assert Tool.resource_id("http://localhost:8080/acme/app/builds/build-runs/#{@uuid}") == @uuid
    end

    test "passes a bare identifier through unchanged" do
      assert Tool.resource_id(@uuid) == @uuid
    end

    test "passes anything that is not a URL through unchanged, so the lookup still rejects it" do
      assert Tool.resource_id("not-a-uuid") == "not-a-uuid"
      assert Tool.resource_id("") == ""
      assert Tool.resource_id("https://tuist.dev") == "https://tuist.dev"
      assert Tool.resource_id("https://tuist.dev/") == "https://tuist.dev/"
    end

    test "passes non-binary values through unchanged" do
      assert Tool.resource_id(nil) == nil
      assert Tool.resource_id(42) == 42
    end
  end

  describe "resolved_output_schema/0" do
    test "every tool pre-resolves its output schema at compile time" do
      for {name, module} <- Server.server().tools do
        assert is_struct(module.resolved_output_schema(), JSV.Root),
               "tool #{name} does not pre-resolve its output schema"
      end
    end
  end
end
