defmodule Tuist.ReleaseIndex.BazelTest do
  use ExUnit.Case, async: true

  alias Tuist.ReleaseIndex.Bazel

  @moduletag :tmp_dir
  @first 1_700_000_000
  @second 1_700_000_100

  setup %{tmp_dir: tmp} do
    registry = Path.join(tmp, "registry")
    File.mkdir_p!(registry)
    git(registry, ["init", "-q", "-b", "main"])

    for name <- ["foo", "bar", "keep"] do
      write(registry, "#{name}/1.0/MODULE.bazel", "module()")
      write(registry, "#{name}/metadata.json", ~s({"versions":["1.0"]}))
    end

    %{registry: registry, mirror: Path.join(tmp, "mirror"), first: commit(registry, @first)}
  end

  test "uses the merge date and latest metadata, excluding yanked and unlisted versions", %{
    registry: registry,
    mirror: mirror
  } do
    git(registry, ["checkout", "-qb", "release"])
    write(registry, "foo/2.0/source.json", "{}")
    write(registry, "foo/3.0/MODULE.bazel", "module()")
    write(registry, "foo/metadata.json", ~s({"versions":["1.0","2.0"],"yanked_versions":{"1.0":"broken"}}))
    commit(registry, @first + 10)
    git(registry, ["checkout", "-q", "main"])
    git(registry, ["merge", "--no-ff", "--no-commit", "release"])
    head = commit(registry, @second)

    assert {:ok, rows, ^head} = Bazel.changes(registry, mirror, nil)
    assert Map.new(rows) == %{"foo" => %{"2.0" => @second}, "bar" => %{"1.0" => @first}, "keep" => %{"1.0" => @first}}
    assert :unchanged = Bazel.changes(registry, mirror, head)
  end

  test "diffs against the published cursor on warm fetch, retry and cold replica", %{
    registry: registry,
    mirror: mirror,
    first: first
  } do
    assert {:ok, _, ^first} = Bazel.changes(registry, mirror, nil)
    write(registry, "foo/2.0/MODULE.bazel", "module()")
    write(registry, "foo/metadata.json", ~s({"versions":["1.0","2.0"]}))
    File.rm!(Path.join(registry, "modules/bar/metadata.json"))
    head = commit(registry, @second)

    for dir <- [mirror, mirror, mirror <> "-cold"] do
      assert {:ok, rows, ^head} = Bazel.changes(registry, dir, first)
      assert Map.new(rows) == %{"foo" => %{"1.0" => @first, "2.0" => @second}, "bar" => %{}}
    end

    write(registry, "foo/1.0/MODULE.bazel", "# correction")
    next = commit(registry, @second + 1)
    assert {:ok, [], ^next} = Bazel.changes(registry, mirror, head)
  end

  test "fails rather than advancing past invalid metadata", %{registry: registry, mirror: mirror, first: first} do
    write(registry, "foo/metadata.json", "{")
    commit(registry, @second)
    assert {:error, {:invalid_metadata, "foo"}} = Bazel.changes(registry, mirror, first)
  end

  defp write(registry, path, contents) do
    file = Path.join([registry, "modules", path])
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, contents)
  end

  defp commit(registry, timestamp) do
    git(registry, ["add", "-A"])
    git(registry, ["commit", "-qm", "release"], [{"GIT_COMMITTER_DATE", "#{timestamp} +0000"}])
    git(registry, ["rev-parse", "HEAD"])
  end

  defp git(registry, args, env \\ []) do
    config = ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgSign=false"]
    {output, 0} = System.cmd("git", config ++ args, cd: registry, env: env, stderr_to_stdout: true)
    String.trim(output)
  end
end
