defmodule TuistWeb.Plugs.DeflateBodyReader do
  @moduledoc """
  The `Plug.Parsers` body reader, adding support for request bodies a client
  compressed with `Content-Encoding: deflate`: raw DEFLATE, which is what Apple's
  `NSData.compressed(using: .zlib)` produces. The CLI compresses large test run
  uploads that carry code coverage, which shrink by an order of magnitude.
  `Content-Encoding: gzip` is inflated the same way, for OTLP exporters and
  Sentry SDKs; controllers that read a body the parsers pass through call
  `read_body/2` themselves to get both.

  Both the compressed body and its decompressed size are held to the parser's
  `:length`, so a small compressed body cannot expand past the limit an
  uncompressed one has.

  In the endpoint's parsers (`read_body/3` with `anonymous_inflated_length:`),
  a body also inflates past that smaller limit only for a request whose bearer
  credential authenticates, or a credential-free report a self-hosted instance
  accepts. A few kilobytes of gzip inflate to the 50MB the parsers accept,
  which decode to about a gigabyte, so without the check anyone could exhaust
  a node's memory with a handful of tiny requests before authentication.
  With `large_body_limiter:`, a body past 1MB is written to disk while it
  arrives, and is loaded only once it has a share of the node's large-body
  budget (`TuistWeb.LargeBodyLimiter`). With `body_disk_limiter:`, what it
  writes counts against the node's cap (`TuistWeb.BodyDiskLimiter`).
  """

  alias Tuist.Authentication.UnavailableError
  alias Tuist.Environment
  alias TuistWeb.BodyDiskLimiter
  alias TuistWeb.Errors.ServiceUnavailableError
  alias TuistWeb.LargeBodyLimiter
  alias TuistWeb.RemoteIp

  require Logger

  # A body past the first read goes to disk, in steps of the second, so that an
  # upload still arriving keeps little in memory.
  @first_read 1_000_000
  @spool_read 64_000

  def read_body(conn, opts, reader_opts \\ []) do
    opts =
      cond do
        network_report?(conn) -> Keyword.update(opts, :length, network_limit(), &min(&1, network_limit()))
        # Luft's batches encode to at most 1 MiB; never parse more JSON than that needs.
        match?(["api", "telemetry" | _], conn.path_info) -> Keyword.put(opts, :length, 4_000_000)
        true -> opts
      end

    conn
    |> Plug.Conn.get_req_header("content-encoding")
    |> case do
      ["deflate"] -> read_deflated_body(conn, opts, reader_opts, -15)
      # OTLP/HTTP receivers must take gzip, and Sentry SDKs send it.
      ["gzip"] -> read_deflated_body(conn, opts, reader_opts, 31)
      _ -> read_plain_body(conn, opts, reader_opts)
    end
  end

  defp read_plain_body(conn, opts, reader_opts) do
    with_arrived_body(conn, opts, reader_opts, fn body, conn ->
      admit!(conn, arrived_size(body), reader_opts)
      {:ok, load(body, conn), conn}
    end)
  end

  # With `large_body_limiter:`, a large body takes a share of the node's budget
  # before it is parsed (`TuistWeb.LargeBodyLimiter`).
  defp admit!(conn, bytes, reader_opts) do
    with {:ok, limiter} <- Keyword.fetch(reader_opts, :large_body_limiter),
         {:error, :overloaded} <- LargeBodyLimiter.admit(limiter, bytes, RemoteIp.get(conn)) do
      raise LargeBodyLimiter.OverloadedError, conn: conn
    else
      _ -> :ok
    end
  end

  defp network_limit, do: Environment.network_trusted_insights_max_body_bytes()

  defp network_report?(conn) do
    conn.method == "POST" and Plug.Conn.get_req_header(conn, "authorization") == [] and
      case conn.path_info do
        ["api", "projects", _, _, "builds"] -> true
        ["api", "projects", _, _, "tests"] -> true
        ["api", "projects", _, _, system, "builds"] when system in ["gradle", "xcode", "mix"] -> true
        ["api", "projects", _, _, "bazel", "publishing"] -> true
        _ -> false
      end
  end

  defp read_deflated_body(conn, opts, reader_opts, window_bits) do
    anonymous_limit = Keyword.get(reader_opts, :anonymous_inflated_length)
    limit = Keyword.get(opts, :length, 8_000_000)

    with_arrived_body(conn, opts, reader_opts, fn compressed, conn ->
      case inflate_within(conn, compressed, limit, anonymous_limit, window_bits, reader_opts) do
        {:ok, body} -> {:ok, body, conn}
        :too_large -> {:more, "", conn}
        :invalid -> {:error, :invalid_deflate_body}
      end
    end)
  end

  # Measuring to the smaller limit first keeps small bodies, such as most Git
  # history uploads, from costing a credential lookup. A body is measured
  # without keeping its bytes and takes its share of the node's budget before it
  # is inflated for real, so requests waiting for room hold at most a small
  # compressed body. Reserving the measured size, not the whole `:length`,
  # leaves room for other uploads. Empty gzip members add compressed bytes and
  # no output, so the share covers whichever of the two is larger.
  defp inflate_within(conn, compressed, limit, anonymous_limit, window_bits, reader_opts)
       when is_integer(anonymous_limit) and anonymous_limit < limit do
    with {:ok, size} <- measure_within(conn, compressed, limit, anonymous_limit, window_bits) do
      admit!(conn, max(size, arrived_size(compressed)), reader_opts)
      inflate(load(compressed, conn), limit, window_bits)
    end
  end

  defp inflate_within(conn, compressed, limit, _anonymous_limit, window_bits, _reader_opts),
    do: inflate(load(compressed, conn), limit, window_bits)

  defp measure_within(conn, compressed, limit, anonymous_limit, window_bits) do
    with :too_large <- inflate_size(conn, compressed, anonymous_limit, window_bits),
         true <- may_inflate_past_anonymous_limit?(conn) do
      inflate_size(conn, compressed, limit, window_bits)
    else
      false -> :too_large
      result -> result
    end
  end

  defp may_inflate_past_anonymous_limit?(conn) do
    if network_report?(conn) do
      Environment.network_trusted_report_publishing_enabled?()
    else
      authenticated?(conn)
    end
  end

  defp authenticated?(conn) do
    with token when is_binary(token) <- TuistWeb.Authentication.get_authorization_token_from_conn(conn),
         %{subject: subject} <- Tuist.Authentication.authenticated_subject_snapshot(token),
         true <- Tuist.Authentication.resource_allowed?(subject, conn.request_path) do
      # An unclaimed anonymous agent registration is not a signed-in user
      # (auth.md): anyone can mint one without logging in, so it must not earn
      # the large-inflation privilege a real credential does.
      not Tuist.Accounts.preclaim_anonymous_agent_credential?(subject)
    else
      _ -> false
    end
  rescue
    UnavailableError ->
      reraise ServiceUnavailableError, [message: "Authentication temporarily unavailable."], __STACKTRACE__
  end

  # Reads the whole body and calls `fun` with it: `{:memory, binary}`, or
  # `{:file, path, size}` for a large body when there is a budget to wait for.
  # The file is removed afterwards, or by `Plug.Upload` when the process dies.
  defp with_arrived_body(conn, opts, reader_opts, fun) do
    limit = Keyword.get(opts, :length, 8_000_000)

    if Keyword.has_key?(reader_opts, :large_body_limiter) and limit > @first_read do
      case Plug.Conn.read_body(conn, Keyword.put(opts, :length, @first_read)) do
        {:ok, body, conn} -> fun.({:memory, body}, conn)
        {:more, start, conn} -> spool(conn, opts, start, limit, reader_opts, fun)
        {:error, reason} -> {:error, reason}
      end
    else
      with {:ok, body, conn} <- Plug.Conn.read_body(conn, opts), do: fun.({:memory, body}, conn)
    end
  end

  defp spool(conn, opts, start, limit, reader_opts, fun) do
    opts = Keyword.merge(opts, length: @spool_read, read_length: @spool_read)
    limiter = Keyword.get(reader_opts, :body_disk_limiter)
    write = &reserve_and_write(limiter, RemoteIp.get(conn), &1, &2)
    remaining = limit - byte_size(start)
    path = disk!(new_file(), conn, opts, remaining)

    result =
      try do
        file = disk!(File.open(path, [:write, :raw]), conn, opts, remaining)

        written =
          try do
            keep(:more, conn, opts, file, write, start, 0, limit)
          after
            File.close(file)
          end

        with {:ok, size, conn} <- written, do: fun.({:file, path, size}, conn)
      after
        Plug.Upload.delete(path)
        if limiter, do: BodyDiskLimiter.release(limiter)
      end

    # Reading the rest of a refused body can take minutes, so its file goes first.
    with {:unwritten, failure, conn, remaining} <- result, do: disk!(failure, conn, opts, remaining)
  end

  defp reserve_and_write(nil, _owner, file, chunk), do: :file.write(file, chunk)

  defp reserve_and_write(limiter, owner, file, chunk) do
    with :ok <- BodyDiskLimiter.reserve(limiter, byte_size(chunk), owner), do: :file.write(file, chunk)
  end

  defp spool_rest(conn, opts, file, write, size, limit) do
    case Plug.Conn.read_body(conn, opts) do
      {_status, chunk, conn} when size + byte_size(chunk) > limit ->
        {:more, "", conn}

      # Over HTTP/2, a read that times out returns what arrived with `:more`;
      # one that did not always returns the length asked for.
      {:more, chunk, _conn} when byte_size(chunk) < @spool_read ->
        {:error, :timeout}

      {:error, reason} ->
        {:error, reason}

      {status, chunk, conn} ->
        keep(status, conn, opts, file, write, chunk, size, limit)
    end
  end

  defp keep(status, conn, opts, file, write, chunk, size, limit) do
    size = size + byte_size(chunk)

    case write.(file, chunk) do
      :ok when status == :ok -> {:ok, size, conn}
      :ok -> spool_rest(conn, opts, file, write, size, limit)
      failure -> {:unwritten, failure, conn, limit - size}
    end
  end

  # `Plug.Upload` has no clause for errors such as a full disk, so it raises.
  defp new_file do
    Plug.Upload.random_file("body")
  rescue
    error in CaseClauseError -> {:error, error.term}
  end

  # A full disk is a passing condition, so it gets the 503 that clients retry.
  # The rest of the body is read first: a client, or a proxy, that is still
  # sending when the connection closes may never see the response.
  defp disk!(:ok, _conn, _opts, _remaining), do: :ok
  defp disk!({:ok, value}, _conn, _opts, _remaining), do: value

  # The limiter already logged this one.
  defp disk!({:error, :overloaded}, conn, opts, remaining),
    do: raise(LargeBodyLimiter.OverloadedError, conn: discard(conn, opts, remaining))

  defp disk!(failure, conn, opts, remaining) do
    Logger.error("Could not keep a request body on disk: #{inspect(failure)}")
    raise LargeBodyLimiter.OverloadedError, conn: discard(conn, opts, remaining)
  end

  defp discard(conn, opts, remaining) when remaining > 0 do
    case Plug.Conn.read_body(conn, opts) do
      {:more, chunk, conn} when byte_size(chunk) >= @spool_read -> discard(conn, opts, remaining - byte_size(chunk))
      {:error, _reason} -> conn
      {_status, _chunk, conn} -> conn
    end
  end

  defp discard(conn, _opts, _remaining), do: conn

  defp arrived_size({:memory, body}), do: byte_size(body)
  defp arrived_size({:file, _path, size}), do: size

  defp load({:memory, body}, _conn), do: body
  defp load({:file, path, _size}, conn), do: disk!(File.read(path), conn, [], 0)

  defp inflate(compressed, limit, window_bits) do
    with {:ok, output, _size} <- run_inflate([compressed], limit, window_bits, &[&1, &2]) do
      {:ok, IO.iodata_to_binary(output)}
    end
  end

  # Runs the same decode as `inflate/3` but keeps nothing, so it measures the
  # inflated size in constant memory.
  defp inflate_size(conn, compressed, limit, window_bits) do
    chunks =
      case compressed do
        {:memory, body} -> [body]
        {:file, path, _size} -> File.stream!(path, @spool_read)
      end

    with {:ok, _output, size} <- run_inflate(chunks, limit, window_bits, fn _output, _chunk -> [] end), do: {:ok, size}
  rescue
    error in [File.Error, IO.StreamError] -> disk!({:error, error.reason}, conn, [], 0)
  end

  defp run_inflate(chunks, limit, window_bits, collect) do
    z = :zlib.open()

    try do
      :ok = init_inflate(z, window_bits)

      result =
        Enum.reduce_while(chunks, {:ok, [], 0}, fn chunk, {:ok, output, size} ->
          case inflate_chunk(z, :zlib.safeInflate(z, chunk), output, size, limit, collect) do
            :too_large -> {:halt, :too_large}
            progress -> {:cont, progress}
          end
        end)

      # `safeInflate` also reports `:finished` when the input ends mid-stream;
      # `inflateEnd` raises unless the stream (and a gzip trailer) is complete.
      if result != :too_large, do: :ok = :zlib.inflateEnd(z)
      result
    rescue
      ErlangError -> :invalid
    after
      :zlib.close(z)
    end
  end

  defp inflate_chunk(z, {status, inflated}, output, size, limit, collect) do
    size = size + IO.iodata_length(inflated)

    cond do
      size > limit -> :too_large
      status == :finished -> {:ok, collect.(output, inflated), size}
      true -> inflate_chunk(z, :zlib.safeInflate(z, []), collect.(output, inflated), size, limit, collect)
    end
  end

  # A gzip body may hold several members, which decode to their concatenation
  # (RFC 1952); `:reset` starts the next member instead of ignoring it, as
  # `:zlib.gunzip/1` does, so bytes after a member must be another member.
  defp init_inflate(z, 31), do: :zlib.inflateInit(z, 31, :reset)
  defp init_inflate(z, window_bits), do: :zlib.inflateInit(z, window_bits)
end
