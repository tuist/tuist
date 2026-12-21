defmodule Tuist.MCP.Components.Tools.ListDependenciesTest do
  use TuistTestSupport.Cases.ConnCase, async: true

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Dependencies
  alias Tuist.MCP.Components.Tools.ListDependencies
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id, build_system: :bazel)

    args = %{
      "account_handle" => user.account.name,
      "project_handle" => project.name,
      "build_system" => "bazel",
      "build_id" => "ci/release:001"
    }

    %{conn: %Plug.Conn{assigns: %{current_user: user}}, user: user, project: project, args: args}
  end

  test "paginates one project's reported dependencies", %{conn: conn, project: project, args: args} do
    packages = for i <- 1..51, do: %{namespace: "bzlmod", name: "lib#{i}", version: "1.0", revision: ""}
    report = %{version: 1, scope: "root", dependencies: packages}
    assert :ok = Dependencies.put(project, "bazel", args["build_id"], report)

    assert %{"structuredContent" => %{"status" => "partial", "has_more" => true, "dependencies" => first}} =
             ListDependencies.call(conn, args)

    assert length(first) == 50

    assert %{"structuredContent" => %{"has_more" => false, "dependencies" => [last]}} =
             ListDependencies.call(conn, Map.put(args, "page", 2))

    assert %{"scope" => "root", "namespace" => "bzlmod", "version" => "1.0", "revision" => ""} = last
    assert Enum.sort(Enum.map([last | first], & &1["name"])) == Enum.sort(Enum.map(packages, & &1.name))
  end

  test "preserves opaque invocation IDs when no inventory was reported", %{conn: conn, args: args} do
    assert %{"structuredContent" => result} = ListDependencies.call(conn, args)

    assert result == %{
             "build_system" => "bazel",
             "build_id" => "ci/release:001",
             "status" => "not_reported",
             "has_more" => false,
             "dependencies" => []
           }
  end

  test "requires project build-read access and respects the WebMCP account", %{user: user, args: args} do
    other = AccountsFixtures.user_fixture(preload: [:account])
    token = %AuthenticatedAccount{account: user.account, scopes: ["project:tests:read"], all_projects: true}

    for assigns <- [
          %{},
          %{current_user: other},
          %{current_subject: token},
          %{current_user: user, mcp_account_scope: other.account}
        ] do
      assert %{"isError" => true} = ListDependencies.call(%Plug.Conn{assigns: assigns}, args)
    end
  end

  test "accepts all six systems and bounds pages and native IDs", %{conn: conn, args: args} do
    for system <- ~w(xcode cargo mix gradle bazel once), page <- [1, 100_000] do
      input = Map.merge(args, %{"build_system" => system, "page" => page})
      assert :ok = Tuist.MCP.Tool.validate_input(ListDependencies, input)
    end

    for input <- [
          Map.delete(args, "build_id"),
          %{args | "build_system" => "struo"},
          %{args | "build_id" => ""},
          %{args | "build_id" => 123},
          Map.put(args, "page", 0),
          Map.put(args, "page", 100_001)
        ] do
      assert %{"isError" => true} = ListDependencies.call(conn, input)
    end
  end
end
