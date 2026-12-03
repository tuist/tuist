defmodule Tuist.GitHistory.UploadTest do
  use ExUnit.Case, async: true

  alias Tuist.GitHistory.Upload

  @tag :tmp_dir
  test "reads what Git writes for a tree and a diff, submodules left out", %{tmp_dir: dir} do
    git = fn args ->
      {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
      out
    end

    git.(["init", "-q"])
    git.(["config", "user.email", "t@t"])
    git.(["config", "user.name", "t"])
    git.(["config", "commit.gpgsign", "false"])
    File.write!(Path.join(dir, "A.swift"), "a")
    File.write!(Path.join(dir, "B.swift"), "b")
    File.write!(Path.join(dir, "tab\tname.sh"), "t")
    git.(["add", "."])
    git.(["commit", "-q", "-m", "1"])
    base = String.trim(git.(["rev-parse", "HEAD"]))

    File.write!(Path.join(dir, "A.swift"), "a2")
    File.rm!(Path.join(dir, "B.swift"))
    File.chmod!(Path.join(dir, "tab\tname.sh"), 0o755)
    File.write!(Path.join(dir, "C.swift"), "c")
    git.(["add", "-A"])
    # A submodule's entry is a commit, not a blob.
    git.(["update-index", "--add", "--cacheinfo", "160000,#{base},vendor/lib"])
    git.(["commit", "-q", "-m", "2"])
    head = String.trim(git.(["rev-parse", "HEAD"]))

    tree = git.(["ls-tree", "-r", "-z", "--full-tree", head])
    diff = git.(["diff", "--raw", "-z", "--no-renames", "--no-abbrev", base, head])

    assert [tree] |> records() |> Upload.entries(:tree) |> Enum.map(&{&1.path, &1.mode}) |> Enum.sort() ==
             [{"A.swift", 0o100644}, {"C.swift", 0o100644}, {"tab\tname.sh", 0o100755}]

    assert diff
           |> chunks()
           |> records()
           |> Upload.entries(:diff)
           |> Enum.map(&{&1.path, &1.status, &1.mode})
           |> Enum.sort() ==
             [
               {"A.swift", "M", 0o100644},
               {"B.swift", "D", 0},
               {"C.swift", "A", 0o100644},
               {"tab\tname.sh", "M", 0o100755}
             ]
  end

  test "refuses a record it can't read" do
    assert_raise ArgumentError, fn -> ["not a tree entry"] |> Upload.entries(:tree) |> Enum.to_list() end
    assert_raise ArgumentError, fn -> [":100644 100644 a b M"] |> Upload.entries(:diff) |> Enum.to_list() end
  end

  test "keys are the project's own run artifacts" do
    project = %{name: "app", account: %{name: "tuist"}}
    key = Upload.storage_key(project)
    assert Upload.storage_key?(project, key)
    refute Upload.storage_key?(%{name: "other", account: %{name: "tuist"}}, key)
    refute Upload.storage_key?(project, "tuist/app/runs/../x/commit-files.deflate")
  end

  # Git's NUL-separated output, split as the upload's inflated chunks would be.
  defp chunks(output),
    do:
      for(<<chunk::binary-size(7) <- output>>, do: chunk) ++
        [binary_part(output, div(byte_size(output), 7) * 7, rem(byte_size(output), 7))]

  defp records(chunks), do: chunks |> Enum.join() |> String.split(<<0>>, trim: true)
end
