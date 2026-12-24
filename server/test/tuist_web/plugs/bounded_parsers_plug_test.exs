defmodule TuistWeb.Plugs.BoundedParsersPlugTest do
  use ExUnit.Case, async: true
  use Mimic

  import Plug.Conn

  alias Plug.Parsers.ParseError
  alias Plug.Upload.Dir
  alias TuistWeb.BodyDiskLimiter
  alias TuistWeb.LargeBodyLimiter
  alias TuistWeb.Plugs.BoundedParsersPlug
  alias TuistWeb.Plugs.DeflateBodyReader

  setup do
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    start_supervised!({LargeBodyLimiter, name: name, budget_bytes: 5_000_000, wait: 100})

    opts =
      BoundedParsersPlug.init(
        parsers: [:json],
        json_decoder: Phoenix.json_library(),
        body_reader: {DeflateBodyReader, :read_body, [[large_body_limiter: name]]},
        length: 50_000_000
      )

    %{name: name, opts: opts, gated_opts: gated_opts(name)}
  end

  # Options whose body reader also gates inflation past 1 MB, as the endpoint's do.
  defp gated_opts(name) do
    BoundedParsersPlug.init(
      parsers: [:json],
      json_decoder: Phoenix.json_library(),
      body_reader: {DeflateBodyReader, :read_body, [[anonymous_inflated_length: 1_000_000, large_body_limiter: name]]},
      length: 50_000_000
    )
  end

  defp wait_until(condition, attempts \\ 500) do
    cond do
      condition.() -> :ok
      attempts == 0 -> flunk("condition was not met in time")
      true -> Process.sleep(10) && wait_until(condition, attempts - 1)
    end
  end

  defp deflate(data) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)
    compressed = IO.iodata_to_binary([:zlib.deflate(z, data), :zlib.deflate(z, [], :finish)])
    :zlib.close(z)
    compressed
  end

  # A credential-free report on a self-hosted instance that allows them is the
  # one path that inflates past 1 MB without a database lookup, so it drives the
  # reserve-before-inflate path in a unit test.
  defp post_network_report(body, opts, encoding \\ "deflate") do
    :post
    |> Plug.Test.conn("/api/projects/acme/app/gradle/builds", body)
    |> put_req_header("content-type", "application/json")
    |> put_req_header("content-encoding", encoding)
    |> BoundedParsersPlug.call(opts)
  end

  defp post(body, opts) do
    :post
    |> Plug.Test.conn("/", body)
    |> put_req_header("content-type", "application/json")
    |> BoundedParsersPlug.call(opts)
  end

  defp large_body(bytes), do: JSON.encode!(%{"padding" => String.duplicate("a", bytes)})

  test "holds a large body's share until its response is sent", %{name: name, opts: opts} do
    conn = post(large_body(4_000_000), opts)
    assert byte_size(conn.body_params["padding"]) == 4_000_000
    assert :sys.get_state(name).used > 4_000_000

    send_resp(conn, 200, "")
    assert :sys.get_state(name).used == 0
  end

  test "passes on a request an earlier plug already answered", %{name: name, opts: opts} do
    # `WebhookPlug` answers a verified webhook without halting.
    sent =
      :post
      |> Plug.Test.conn("/webhooks/github", large_body(2_000_000))
      |> put_req_header("content-type", "application/json")
      |> send_resp(200, "OK")

    conn = BoundedParsersPlug.call(sent, opts)
    assert conn.state == :sent
    assert conn.status == 200
    # No hook can run after the send, so the share goes back at once.
    assert :sys.get_state(name).used == 0
  end

  test "gives the share back when the body fails to parse", %{name: name, opts: opts} do
    assert_raise ParseError, fn -> post("{" <> String.duplicate("a", 2_000_000), opts) end
    assert :sys.get_state(name).used == 0
  end

  test "reserves the inflated body's exact size, held until the response is sent", %{name: name, gated_opts: opts} do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    # A small compressed body that inflates to ~2 MB takes exactly ~2 MB of the
    # budget, not the whole 50 MB length, so concurrent uploads are not refused.
    body = deflate(large_body(2_000_000))

    conn = post_network_report(body, opts)
    assert byte_size(conn.body_params["padding"]) == 2_000_000
    used = :sys.get_state(name).used
    assert used > 2_000_000 and used < 2_100_000

    send_resp(conn, 200, "")
    assert :sys.get_state(name).used == 0
  end

  test "a compressed body waiting for the budget holds only its compressed bytes" do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    start_supervised!({LargeBodyLimiter, name: name, budget_bytes: 5_000_000, wait: to_timeout(minute: 1)}, id: name)
    assert LargeBodyLimiter.admit(name, 5_000_000) == :ok
    body = deflate(large_body(4_000_000))

    request =
      spawn(fn ->
        receive do: (:start -> post_network_report(body, gated_opts(name)))
      end)

    allow(Tuist.Environment, self(), request)
    send(request, :start)
    wait_until(fn -> :sys.get_state(name).waiting_bytes > 4_000_000 end)

    :erlang.garbage_collect(request)
    {:binary, binaries} = Process.info(request, :binary)
    assert binaries |> Enum.map(&elem(&1, 1)) |> Enum.sum() < 1_000_000

    # A client that gives up while waiting leaves nothing reserved.
    Process.exit(request, :kill)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 0 end)
    assert LargeBodyLimiter.release_held() == :ok
    assert :sys.get_state(name).used == 0
  end

  test "a body padded with empty gzip members reserves its compressed size", %{name: name, gated_opts: opts} do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    body = :zlib.gzip(large_body(1_500_000)) <> String.duplicate(:zlib.gzip(""), 150_000)
    assert byte_size(body) > 2_500_000

    conn = post_network_report(body, opts, "gzip")
    assert byte_size(conn.body_params["padding"]) == 1_500_000
    assert :sys.get_state(name).used == byte_size(body)
    send_resp(conn, 200, "")
  end

  test "answers a compressed body 503 with Retry-After while the budget stays full", %{name: name, gated_opts: opts} do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    test = self()

    holder =
      spawn(fn ->
        send(test, {:admitted, LargeBodyLimiter.admit(name, 5_000_000)})
        Process.sleep(:infinity)
      end)

    assert_receive {:admitted, :ok}

    conn = post_network_report(deflate(large_body(2_000_000)), opts)
    assert conn.status == 503
    assert get_resp_header(conn, "retry-after") == ["5"]
    Process.exit(holder, :kill)
  end

  test "gives the reserved budget back when the inflated body fails to parse", %{name: name, gated_opts: opts} do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    invalid = deflate("{" <> String.duplicate(" ", 2_000_000))

    assert_raise ParseError, fn -> post_network_report(invalid, opts) end
    assert :sys.get_state(name).used == 0
  end

  # The files `Plug.Upload` keeps for bodies of exactly `size` bytes; other
  # tests may be spooling bodies of their own.
  defp spooled(size) do
    root = "probe" |> Plug.Upload.random_file!() |> Path.dirname() |> Path.dirname() |> Path.dirname()
    root |> Path.join("plug-*/*/body-*") |> Path.wildcard() |> Enum.filter(&match?({:ok, %{size: ^size}}, File.stat(&1)))
  end

  test "a refused or oversized body leaves no file", %{name: name, opts: opts} do
    body = large_body(3_000_000 + System.unique_integer([:positive]))
    assert LargeBodyLimiter.admit(name, 5_000_000) == :ok
    task = Task.async(fn -> {post(body, opts).status, spooled(byte_size(body))} end)
    assert Task.await(task) == {503, []}

    small_opts =
      BoundedParsersPlug.init(
        parsers: [:json],
        json_decoder: Phoenix.json_library(),
        body_reader: {DeflateBodyReader, :read_body, [[large_body_limiter: name]]},
        length: 2_000_000
      )

    assert_raise Plug.Parsers.RequestTooLargeError, fn -> post(body, small_opts) end
  end

  test "answers 503 with Retry-After when the disk takes no file", %{name: name, opts: opts} do
    # `Plug.Upload` looks up the directory it gave this process here.
    :ets.insert(Dir, {self(), "/no-such-directory"})
    conn = post(large_body(2_000_000), opts)
    assert conn.status == 503
    assert get_resp_header(conn, "retry-after") == ["5"]
    assert :sys.get_state(name).used == 0
  end

  @tag :tmp_dir
  test "answers 503 when a write fails partway through a body", %{name: name, opts: opts, tmp_dir: tmp_dir} do
    # The reader of this pipe leaves after 1.5MB, which fails the writes after
    # it. It first puts a file at the path, so that code ignoring the failure
    # reads that instead of waiting on the pipe.
    pipe = Path.join(tmp_dir, "pipe")
    {_, 0} = System.cmd("mkfifo", [pipe])
    stub(Plug.Upload, :random_file, fn "body" -> {:ok, pipe} end)

    reader =
      Task.async(fn -> System.shell("{ rm '#{pipe}'; echo '{}' > '#{pipe}'; head -c 1500000 | wc -c; } < '#{pipe}'") end)

    conn = post(large_body(3_000_000), opts)
    assert conn.status == 503
    assert get_resp_header(conn, "retry-after") == ["5"]
    assert :sys.get_state(name).used == 0
    assert {read, 0} = Task.await(reader)
    assert String.trim(read) == "1500000"
  end

  @tag :tmp_dir
  test "answers 503 when a compressed body's file cannot be opened", %{gated_opts: opts, tmp_dir: tmp_dir} do
    :ets.insert(Dir, {self(), tmp_dir})

    # Called between the two measurements of the file.
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn ->
      [file] = tmp_dir |> Path.join("body-*") |> Path.wildcard()
      File.rm!(file)
      true
    end)

    body = 1_500_000 |> :crypto.strong_rand_bytes() |> Base.encode64() |> then(&JSON.encode!(%{"padding" => &1}))
    conn = post_network_report(:zlib.gzip(body), opts, "gzip")
    assert conn.status == 503
    assert get_resp_header(conn, "retry-after") == ["5"]
  end

  test "bodies in line count against the client address that sent them" do
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    limiter_opts = [name: name, budget_bytes: 3_000_000, waiting_budget_bytes: 8_000_000, wait: to_timeout(minute: 1)]
    start_supervised!({LargeBodyLimiter, limiter_opts}, id: name)
    assert LargeBodyLimiter.admit(name, 3_000_000) == :ok
    opts = gated_opts(name)
    body = large_body(1_900_000)

    post_from = fn address ->
      conn = :post |> Plug.Test.conn("/", body) |> put_req_header("content-type", "application/json")
      Task.async(fn -> BoundedParsersPlug.call(%{conn | remote_ip: address}, opts).status end)
    end

    waiting = fn count -> fn -> :queue.len(:sys.get_state(name).waiting) == count end end

    for _ <- 1..2, do: post_from.({203, 0, 113, 7})
    wait_until(waiting.(2))
    assert Task.await(post_from.({203, 0, 113, 7})) == 503

    other = post_from.({198, 51, 100, 9})
    wait_until(waiting.(3))
    LargeBodyLimiter.release_held()
    assert Task.await(other) == nil
  end

  defmodule ParsersPlug do
    @moduledoc false
    def init(opts), do: opts

    def call(conn, {opts, test}) do
      conn = BoundedParsersPlug.call(conn, opts)
      send(test, {:parsed, self(), conn.body_params})
      if conn.halted, do: conn, else: send_resp(conn, 200, "")
    end
  end

  defp send_head(socket, framing) do
    head = "POST / HTTP/1.1\r\nhost: localhost\r\ncontent-type: application/json\r\n#{framing}\r\n\r\n"
    :ok = :gen_tcp.send(socket, head)
  end

  describe "with a cap on disk" do
    setup %{name: name} do
      disk = :"body_disk_limiter_#{System.unique_integer([:positive])}"
      start_supervised!({BodyDiskLimiter, name: disk, limit_bytes: 6_000_000})
      reader_opts = [anonymous_inflated_length: 1_000_000, large_body_limiter: name, body_disk_limiter: disk]

      opts =
        BoundedParsersPlug.init(
          parsers: [:json],
          json_decoder: Phoenix.json_library(),
          body_reader: {DeflateBodyReader, :read_body, [reader_opts]},
          length: 50_000_000
        )

      %{disk: disk, opts: opts}
    end

    test "a body past the cap gets a 503 and gives everything back", %{name: name, disk: disk, opts: opts} do
      # One address may hold 3MB.
      body = large_body(3_500_000 + System.unique_integer([:positive]))
      conn = post(body, opts)
      assert conn.status == 503
      assert get_resp_header(conn, "retry-after") == ["5"]
      assert {:ok, "", _conn} = read_body(conn)
      assert :sys.get_state(disk) == %{limit: 6_000_000, used: 0, holders: %{}, owners: %{}}
      assert :sys.get_state(name).used == 0

      conn = post(large_body(2_500_000), opts)
      assert byte_size(conn.body_params["padding"]) == 2_500_000
      # The file went away once the body was loaded.
      assert :sys.get_state(disk).used == 0
      send_resp(conn, 200, "")
    end

    test "small bodies pass while the disk cap is reached", %{disk: disk, opts: opts} do
      test = self()

      for owner <- ["a", "b"] do
        start_supervised!(
          {Task,
           fn ->
             send(test, {:reserved, BodyDiskLimiter.reserve(disk, 3_000_000, owner)})
             Process.sleep(:infinity)
           end},
          id: owner
        )

        assert_receive {:reserved, :ok}
      end

      assert post(large_body(1_500_000), opts).status == 503
      assert post(large_body(900_000), opts).status == nil
    end

    test "a refused body frees its disk before the rest of it is read", %{disk: disk, opts: opts} do
      plug = {ParsersPlug, {opts, self()}}
      server = start_supervised!({Bandit, plug: plug, port: 0, ip: :loopback, startup_log: false}, id: :refusing)
      {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
      {:ok, socket} = :gen_tcp.connect(:localhost, port, [:binary, active: false])

      send_head(socket, "content-length: 4000000")
      :ok = :gen_tcp.send(socket, String.duplicate("a", 2_500_000))
      wait_until(fn -> :sys.get_state(disk).used > 2_000_000 end)
      :ok = :gen_tcp.send(socket, String.duplicate("a", 1_000_000))
      wait_until(fn -> :sys.get_state(disk).used == 0 end)
      assert {:error, :timeout} = :gen_tcp.recv(socket, 0, 50)

      :ok = :gen_tcp.send(socket, String.duplicate("a", 500_000))
      assert {:ok, "HTTP/1.1 503" <> _} = :gen_tcp.recv(socket, 0, 5_000)
    end

    test "only the bytes that arrived count, until the client leaves", %{disk: disk, opts: opts} do
      plug = {ParsersPlug, {opts, self()}}
      server = start_supervised!({Bandit, plug: plug, port: 0, ip: :loopback, startup_log: false}, id: :capped)
      {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

      sockets =
        for _ <- 1..3 do
          {:ok, socket} = :gen_tcp.connect(:localhost, port, [:binary, active: false])
          send_head(socket, "content-length: 50000000")
          socket
        end

      :ok = :gen_tcp.send(hd(sockets), String.duplicate("a", 2_000_000))
      # Reads past the first 1MB arrive in steps of 64kB.
      wait_until(fn -> :sys.get_state(disk).used in 1_936_000..2_000_000 end)

      Enum.each(sockets, &:gen_tcp.close/1)
      wait_until(fn -> :sys.get_state(disk).used == 0 end)
    end
  end

  describe "over a socket" do
    setup %{opts: opts} do
      server =
        start_supervised!({Bandit, plug: {ParsersPlug, {opts, self()}}, port: 0, ip: :loopback, startup_log: false})

      {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

      connect = fn ->
        {:ok, socket} = :gen_tcp.connect(:localhost, port, [:binary, active: false])
        socket
      end

      %{connect: connect}
    end

    test "a body still arriving holds no share, so it cannot keep others out", %{name: name, connect: connect} do
      body = large_body(4_000_000)
      <<start::binary-size(3_000_000), rest::binary>> = body

      slow = connect.()
      send_head(slow, "content-length: #{byte_size(body)}")
      :ok = :gen_tcp.send(slow, start)

      fast = connect.()
      send_head(fast, "content-length: #{byte_size(body)}")
      :ok = :gen_tcp.send(fast, body)
      assert {:ok, "HTTP/1.1 200" <> _} = :gen_tcp.recv(fast, 0, 5_000)
      assert_receive {:parsed, _pid, %{"padding" => _}}
      assert :sys.get_state(name).used == 0

      :ok = :gen_tcp.send(slow, rest)
      assert {:ok, "HTTP/1.1 200" <> _} = :gen_tcp.recv(slow, 0, 5_000)
      assert_receive {:parsed, _pid, %{"padding" => padding}}
      assert byte_size(padding) == 4_000_000
    end

    test "a large body waits for the budget on disk, and its file goes away" do
      name = :"large_body_limiter_#{System.unique_integer([:positive])}"
      start_supervised!({LargeBodyLimiter, name: name, budget_bytes: 5_000_000, wait: to_timeout(minute: 1)}, id: name)
      plug = {ParsersPlug, {gated_opts(name), self()}}
      server = start_supervised!({Bandit, plug: plug, port: 0, ip: :loopback, startup_log: false}, id: :waiting)
      {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
      body = large_body(4_000_000 + System.unique_integer([:positive]))
      size = byte_size(body)
      assert LargeBodyLimiter.admit(name, 5_000_000) == :ok

      send_and_wait = fn ->
        {:ok, socket} = :gen_tcp.connect(:localhost, port, [:binary, active: false])
        send_head(socket, "content-length: #{size}")
        :ok = :gen_tcp.send(socket, body)
        wait_until(fn -> :sys.get_state(name).waiting_bytes == size end)
        assert [_file] = spooled(size)

        [{_ref, {pid, _tag}, _bytes, _owner}] = :queue.to_list(:sys.get_state(name).waiting)
        :erlang.garbage_collect(pid)
        {:binary, binaries} = Process.info(pid, :binary)
        assert binaries |> Enum.map(&elem(&1, 1)) |> Enum.sum() < 2_000_000
        {socket, pid}
      end

      {_socket, pid} = send_and_wait.()
      Process.exit(pid, :kill)
      wait_until(fn -> spooled(size) == [] end)

      {socket, _pid} = send_and_wait.()
      LargeBodyLimiter.release_held()
      assert {:ok, "HTTP/1.1 200" <> _} = :gen_tcp.recv(socket, 0, 5_000)
      assert spooled(size) == []
    end

    test "reads a large chunked body", %{connect: connect} do
      body = large_body(3_000_000)
      socket = connect.()
      send_head(socket, "transfer-encoding: chunked")
      for <<chunk::binary-size(100_003) <- body>>, do: :gen_tcp.send(socket, ["186a3\r\n", chunk, "\r\n"])
      rest = binary_part(body, byte_size(body), -rem(byte_size(body), 100_003))
      :ok = :gen_tcp.send(socket, [Integer.to_string(byte_size(rest), 16), "\r\n", rest, "\r\n0\r\n\r\n"])

      assert {:ok, "HTTP/1.1 200" <> _} = :gen_tcp.recv(socket, 0, 5_000)
      assert_receive {:parsed, _pid, params}
      assert params == JSON.decode!(body)
    end

    test "closes the connection after a large body only", %{connect: connect} do
      socket = connect.()

      for _ <- 1..2 do
        send_head(socket, "content-length: 2")
        :ok = :gen_tcp.send(socket, "{}")
        assert {:ok, "HTTP/1.1 200" <> _} = :gen_tcp.recv(socket, 0, 5_000)
      end

      body = large_body(2_000_000)
      send_head(socket, "content-length: #{byte_size(body)}")
      :ok = :gen_tcp.send(socket, body)
      assert {:ok, "HTTP/1.1 200" <> response} = :gen_tcp.recv(socket, 0, 5_000)
      assert response =~ "connection: close"
      assert {:error, :closed} = :gen_tcp.recv(socket, 0, 5_000)
    end
  end

  test "a large compressed body made of several gzip members inflates whole", %{name: name, gated_opts: opts} do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    # Random text keeps the compressed body itself past 1MB, so it waits on disk.
    padding = Base.encode64(:crypto.strong_rand_bytes(1_800_000))
    <<first::binary-size(1_000_001), second::binary>> = JSON.encode!(%{"padding" => padding})
    body = :zlib.gzip(first) <> :zlib.gzip(second)
    assert byte_size(body) > 1_500_000

    conn = post_network_report(body, opts, "gzip")
    assert conn.body_params["padding"] == padding
    send_resp(conn, 200, "")
    assert :sys.get_state(name).used == 0

    # A body cut short is refused, not parsed in part.
    assert_raise Plug.BadRequestError, fn ->
      post_network_report(binary_part(body, 0, byte_size(body) - 4), opts, "gzip")
    end
  end

  test "answers 503 with Retry-After while the node's budget stays full", %{name: name, opts: opts} do
    test = self()

    holder =
      spawn(fn ->
        send(test, {:admitted, LargeBodyLimiter.admit(name, 5_000_000)})
        Process.sleep(:infinity)
      end)

    assert_receive {:admitted, :ok}

    conn = post(large_body(2_000_000), opts)
    assert conn.status == 503
    assert conn.halted
    assert get_resp_header(conn, "retry-after") == ["5"]
    assert :sys.get_state(name).used == 5_000_000

    # Small bodies don't wait for the budget.
    assert post(JSON.encode!(%{"a" => 1}), opts).body_params == %{"a" => 1}

    Process.exit(holder, :kill)
    conn = post(large_body(2_000_000), opts)
    assert byte_size(conn.body_params["padding"]) == 2_000_000
    send_resp(conn, 200, "")
  end
end
