defmodule Tuist.Tests.Coverage.ScopeTest do
  use ExUnit.Case, async: true

  alias Tuist.Tests.Coverage.Scope

  test "no patterns is the whole repository" do
    assert Scope.new([]) == nil
    assert Scope.new(nil) == nil
    assert Scope.new(["", " ", "!"]) == nil
    assert Scope.in_scope?(Scope.new([]), "anything/at/all.ex")
  end

  test "includes match whole repository-relative paths and excludes win" do
    scope = Scope.new(["server/**", "tuist_common/**", "mise.toml", "!server/priv/static/**"])

    assert Scope.in_scope?(scope, "server/lib/tuist.ex")
    assert Scope.in_scope?(scope, "tuist_common/lib/a.ex")
    assert Scope.in_scope?(scope, "mise.toml")
    refute Scope.in_scope?(scope, "cli/mise.toml")
    refute Scope.in_scope?(scope, "atlas/mix.lock")
    refute Scope.in_scope?(scope, "server/priv/static/app.js")
    # A directory name that only starts like an included one.
    refute Scope.in_scope?(scope, "server2/lib/a.ex")
  end

  test "with only excludes, everything else is in scope" do
    scope = Scope.new(["!docs/**", "!**/*.md"])

    assert Scope.in_scope?(scope, "lib/a.ex")
    refute Scope.in_scope?(scope, "docs/guide.txt")
    refute Scope.in_scope?(scope, "lib/README.md")
  end

  test "matches a client's nested `**` in linear time, where a backtracking regex raises" do
    scope = Scope.new([String.duplicate("**/", 16) <> "D", "!" <> String.duplicate("**/", 16) <> "x/D"])

    refute Scope.in_scope?(scope, "Modules/Dir1/Dir2/Dir3/Dir4/Dir5/Dir6/Dir7/File.swift")
    assert Scope.in_scope?(scope, "Modules/Dir1/D")
    refute Scope.in_scope?(scope, "Modules/x/D")
  end

  test "filters entries keyed by atom or string path" do
    scope = Scope.new(["lib/**"])
    files = [%{path: "lib/a.ex"}, %{"path" => "lib/b.ex"}, %{path: "test/a_test.exs"}]

    assert Scope.filter(scope, files) == [%{path: "lib/a.ex"}, %{"path" => "lib/b.ex"}]
    assert Scope.filter(nil, files) == files
  end
end
