defmodule Tuist.Tests.Coverage.ExcludedPathsTest do
  use TuistTestSupport.Cases.DataCase, async: false

  alias Tuist.Projects.Project
  alias Tuist.Tests.Coverage.ExcludedPaths

  # The regular expression and the linear matcher must agree on every path.
  defp excluded?(globs, path) do
    excluded = globs |> ExcludedPaths.pattern() |> ExcludedPaths.compile() |> ExcludedPaths.excluded?(path)
    assert ExcludedPaths.match?(ExcludedPaths.matcher(globs), path) == excluded, "#{inspect(globs)} on #{path}"
    excluded
  end

  describe "pattern/1" do
    test "matches whole repository-relative paths with Git's glob rules" do
      assert excluded?(["**/Derived/**"], "Derived/Sources/Bundle.swift")
      assert excluded?(["**/Derived/**"], "app/Derived/Sources/Bundle.swift")
      refute excluded?(["**/Derived/**"], "Sources/Derived.swift")

      assert excluded?(["**/*.generated.swift"], "Strings.generated.swift")
      assert excluded?(["**/*.generated.swift"], "Sources/App/Strings.generated.swift")

      assert excluded?(["Sources/API/*.swift"], "Sources/API/Client.swift")
      refute excluded?(["Sources/API/*.swift"], "Sources/API/Nested/Client.swift")
      refute excluded?(["Sources/API/*.swift"], "Other/Sources/API/Client.swift")

      assert excluded?(["Sources/?.swift"], "Sources/A.swift")
      refute excluded?(["Sources/?.swift"], "Sources/AB.swift")
      assert excluded?(["Sources/[!B]*.swift"], "Sources/A.swift")
      refute excluded?(["Sources/[!B]*.swift"], "Sources/B.swift")
    end

    test "takes every other character literally, including an unclosed class" do
      assert excluded?(["Sources/a+b (1).swift"], "Sources/a+b (1).swift")
      refute excluded?(["Sources/a+b (1).swift"], "Sources/aab (1).swift")
      assert excluded?(["Sources/weird[.swift"], "Sources/weird[.swift")
      refute excluded?(["Sources/*.swift"], "Sources.swift")
    end

    test "excludes nothing without globs" do
      assert ExcludedPaths.pattern([]) == nil
      refute excluded?([], "Derived/Sources/Bundle.swift")
    end
  end

  describe "matcher/1" do
    test "matches a client's globs without backtracking, where the regular expression reaches its match limit" do
      # Each `**/` backtracks over every directory the ones before it took:
      # 16 of them exhaust PCRE's match limit on an ordinary path.
      globs = [String.duplicate("**/", 16) <> "D", String.duplicate("**/a/", 4) <> "b"]
      path = "Modules/Dir1/Dir2/Dir3/Dir4/Dir5/Dir6/Dir7/File.swift"

      assert_raise SystemLimitError, fn -> globs |> ExcludedPaths.pattern() |> Regex.compile!() |> Regex.match?(path) end

      matcher = ExcludedPaths.matcher(globs)
      refute ExcludedPaths.match?(matcher, path)
      assert ExcludedPaths.match?(matcher, "Modules/Dir1/Dir2/D")
      assert ExcludedPaths.match?(matcher, "D")
      assert ExcludedPaths.match?(matcher, "a/x/a/y/a/a/b")
      refute ExcludedPaths.match?(matcher, "a/x/a/y/a/b")
    end

    test "matches nothing without globs" do
      assert ExcludedPaths.matcher([]) == nil
      refute ExcludedPaths.match?(nil, "Sources/App.swift")
    end
  end

  describe "globs/0" do
    test "leave out generated code at any depth, and nothing else" do
      pattern = ExcludedPaths.pattern_for_project(%Project{})

      for path <- [
            "Derived/Sources/TuistBundle+App.swift",
            "App/Derived/Sources/TuistAssets+App.swift",
            "Strings.generated.swift",
            "Sources/L10n/Strings.generated.swift",
            "Sources/API/Model.pb.swift",
            "Sources/API/Service.grpc.swift"
          ] do
        assert ExcludedPaths.excluded?(pattern, path), path
      end

      for path <- ["Sources/App.swift", "Sources/Derived.swift", "Sources/generated.swift"] do
        refute ExcludedPaths.excluded?(pattern, path), path
      end
    end
  end
end
