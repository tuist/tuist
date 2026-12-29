defmodule Tuist.Sandboxes.FilesTest do
  # Runs the guest scripts with the local bash and curl, against storage
  # objects that are `file://` URLs, so the scripts' own behavior is tested.
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Sandboxes.Files
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Storage

  setup do
    root = Path.join(System.tmp_dir!(), "files-test-#{System.unique_integer([:positive])}")
    guest = Path.join(root, "guest")
    objects = Path.join(root, "objects")
    File.mkdir_p!(guest)
    File.mkdir_p!(objects)
    on_exit(fn -> File.rm_rf!(root) end)

    account = account_fixture()
    sandbox = sandbox_fixture(account: account, state: :running, node_name: "node-a")
    object = fn key -> Path.join(objects, String.replace(key, "/", "_")) end
    test = self()

    url = fn key, _account, opts ->
      send(test, {:expires_in, opts[:expires_in]})
      "file://" <> object.(key)
    end

    stub(Storage, :generate_upload_url, url)
    stub(Storage, :generate_download_url, url)
    stub(Storage, :upload_file, fn source, key, _account -> {:ok, File.cp!(source, object.(key))} end)
    stub(Storage, :stream_object, fn key, _account -> File.stream!(object.(key), 1024) end)
    stub(Storage, :delete_object, fn key, _account -> File.rm(object.(key)) end)

    stub(Nodes, :call, fn "node-a", "exec", %{cmd: [bash, "-c", script], env: env}, opts ->
      {out, exit_code} = System.cmd(bash, ["-c", script], env: Map.to_list(env), cd: guest)
      opts[:on_stream].({:stdout, out})
      {:ok, %{"exit_code" => exit_code}}
    end)

    %{account: account, sandbox: sandbox, guest: guest, objects: objects, root: root}
  end

  defp source(root, content) do
    path = Path.join(root, "source-#{System.unique_integer([:positive])}")
    File.write!(path, content)
    path
  end

  defp read(account, sandbox, path),
    do:
      Files.read(account, sandbox, path, fn size, chunks -> {size, chunks |> Enum.to_list() |> IO.iodata_to_binary()} end)

  test "a file written to a new path with glob characters reads back the same bytes", ctx do
    %{account: account, sandbox: sandbox, guest: guest, root: root} = ctx
    content = <<0, 255>> <> :crypto.strong_rand_bytes(200_000)
    path = "app/[slug]/a{1,2}.tsx"
    source = source(root, content)

    assert Files.write(account, sandbox, path, source) == {:ok, %{path: path, size: byte_size(content)}}
    assert File.read!(Path.join(guest, path)) == content
    # The server's copy goes once it is in storage, and the guest's temporary file once it is moved.
    refute File.exists?(source)
    assert File.ls!(Path.join(guest, "app/[slug]")) == ["a{1,2}.tsx"]

    assert read(account, sandbox, path) == {:ok, {byte_size(content), content}}
    assert File.ls!(ctx.objects) == []
    # The URLs outlive the exec only by a margin.
    assert_received {:expires_in, 660}
  end

  test "an overwrite renames the new content into place and keeps the mode", ctx do
    %{account: account, sandbox: sandbox, guest: guest, root: root} = ctx
    target = Path.join(guest, "secret")
    File.write!(target, "a much longer old content")
    File.chmod!(target, 0o600)
    %{inode: old_inode} = File.stat!(target)

    assert {:ok, %{size: 3}} = Files.write(account, sandbox, "secret", source(root, "new"))
    assert File.read!(target) == "new"
    assert %{inode: inode, mode: mode} = File.stat!(target)
    assert inode != old_inode
    assert Bitwise.band(mode, 0o7777) == 0o600

    # A new file gets the mode the guest's umask gives, not the temporary file's 0600.
    {umask, 0} = System.cmd("/bin/sh", ["-c", "umask"])
    assert {:ok, _} = Files.write(account, sandbox, "fresh", source(root, "x"))
    expected = Bitwise.band(0o666, Bitwise.bnot(String.to_integer(String.trim(umask), 8)))
    assert Bitwise.band(File.stat!(Path.join(guest, "fresh")).mode, 0o7777) == expected
  end

  test "hard and symbolic links are written through", ctx do
    %{account: account, sandbox: sandbox, guest: guest, root: root} = ctx
    File.write!(Path.join(guest, "target"), "old")
    File.ln!(Path.join(guest, "target"), Path.join(guest, "hard"))
    File.ln_s!("target", Path.join(guest, "soft"))

    assert {:ok, %{size: 4}} = Files.write(account, sandbox, "hard", source(root, "hard"))
    assert File.read!(Path.join(guest, "target")) == "hard"

    assert {:ok, %{size: 4}} = Files.write(account, sandbox, "soft", source(root, "soft"))
    assert File.read!(Path.join(guest, "target")) == "soft"
    assert {:ok, "target"} = File.read_link(Path.join(guest, "soft"))
  end

  test "paths starting with a dash are files, not options", ctx do
    %{account: account, sandbox: sandbox, guest: guest, root: root} = ctx

    for path <- ["-", "-p/-x"] do
      assert {:ok, %{size: 5}} = Files.write(account, sandbox, path, source(root, "hello"))
      assert File.read!(Path.join(guest, path)) == "hello"
      assert read(account, sandbox, path) == {:ok, {5, "hello"}}
    end
  end

  test "missing files and directories answer their own errors", ctx do
    %{account: account, sandbox: sandbox, guest: guest, root: root} = ctx
    File.mkdir_p!(Path.join(guest, "dir"))

    assert read(account, sandbox, "missing") == {:error, {:file_not_found, "missing"}}
    assert read(account, sandbox, "dir") == {:error, {:not_a_file, "dir"}}
    assert Files.write(account, sandbox, "dir", source(root, "x")) == {:error, {:not_a_file, "dir"}}
    assert File.ls!(Path.join(guest, "dir")) == []
  end
end
