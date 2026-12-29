defmodule Tuist.MCP.Components.Tools.PreviewToolsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Accounts.Account
  alias Tuist.AppBuilds
  alias Tuist.AppBuilds.Preview
  alias Tuist.MCP.Components.Tools.GetLatestPreview
  alias Tuist.MCP.Components.Tools.GetPreview
  alias Tuist.MCP.Components.Tools.ListPreviews
  alias Tuist.MCP.Components.Tools.PreviewSerializer
  alias Tuist.Projects.Project
  alias Tuist.Storage
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "rejects an unsupported platform instead of removing the filter" do
    assert {:error, "supported_platforms contains an unsupported platform."} =
             PreviewSerializer.cast_supported_platforms(["not-a-platform"])
  end

  # MCP clients load the icon without the user's credentials, so its URL must
  # carry a token that the icon endpoint accepts for this preview.
  test "signs the icon URL with a stable icon token for the preview" do
    preview = %Preview{
      id: "0193b8c4-0000-7000-8000-000000000001",
      supported_platforms: [:ios],
      inserted_at: ~U[2026-11-16 10:00:00Z],
      app_builds: [],
      created_by_account: nil
    }

    project = %Project{name: "app", account: %Account{name: "acme"}}

    %{icon_url: icon_url} = PreviewSerializer.serialize(preview, project)
    %URI{path: path, query: query} = URI.parse(icon_url)

    assert path == "/acme/app/previews/#{preview.id}/icon.png"
    assert :ok = AppBuilds.verify_preview_icon_token(preview, URI.decode_query(query)["token"])

    # Image caches key on the URL, so it must not change between responses.
    assert PreviewSerializer.serialize(preview, project).icon_url == icon_url

    refute AppBuilds.verify_preview_icon_token(
             %{preview | id: "0193b8c4-0000-7000-8000-000000000002"},
             URI.decode_query(query)["token"]
           ) == :ok
  end

  test "serves the previews of a public project's remote builds to its members only" do
    stub(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://storage.tuist.dev/app.zip" end)
    member = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: member.account.id, visibility: :public, preload: [:account])
    %{id: id} = preview = AppBuildsFixtures.remote_build_preview_fixture(project: project)
    AppBuildsFixtures.app_build_fixture(preview: preview, binary_id: "REMOTE", build_version: "1")

    handles = %{"account_handle" => project.account.name, "project_handle" => project.name}
    latest = Map.merge(handles, %{"binary_id" => "REMOTE", "build_version" => "1"})

    member = %Plug.Conn{assigns: %{current_user: member}}
    outsider = %Plug.Conn{assigns: %{current_user: AccountsFixtures.user_fixture()}}

    assert %{"structuredContent" => %{"previews" => [%{"id" => ^id}]}} = ListPreviews.call(member, handles)
    assert %{"structuredContent" => %{"preview" => %{"id" => ^id}}} = GetLatestPreview.call(member, latest)
    assert %{"structuredContent" => %{"id" => ^id}} = GetPreview.call(member, %{"preview_id" => id})

    assert %{"structuredContent" => %{"previews" => []}} = ListPreviews.call(outsider, handles)
    assert %{"structuredContent" => %{"preview" => nil}} = GetLatestPreview.call(outsider, latest)

    assert %{"isError" => true, "content" => [%{"text" => "Preview not found: " <> ^id}]} =
             GetPreview.call(outsider, %{"preview_id" => id})
  end
end
