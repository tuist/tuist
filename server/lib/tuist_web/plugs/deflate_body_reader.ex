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
  With `large_body_limiter:`, every large body, compressed or not, also waits
  for room in the node's large-body budget (`TuistWeb.LargeBodyLimiter`).
  """

  alias Tuist.Authentication.UnavailableError
  alias Tuist.Environment
  alias TuistWeb.Errors.ServiceUnavailableError
  alias TuistWeb.LargeBodyLimiter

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
    with {:ok, body, conn} <- Plug.Conn.read_body(conn, opts) do
      admit!(conn, byte_size(body), reader_opts)
      {:ok, body, conn}
    end
  end

  # With `large_body_limiter:`, a large body takes a share of the node's budget
  # before it is parsed (`TuistWeb.LargeBodyLimiter`).
  defp admit!(conn, bytes, reader_opts) do
    with {:ok, limiter} <- Keyword.fetch(reader_opts, :large_body_limiter),
         {:error, :overloaded} <- LargeBodyLimiter.admit(limiter, bytes) do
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

    with {:ok, compressed, conn} <- read_compressed_body(conn, opts, limit, [], 0) do
      case inflate_within(conn, compressed, limit, anonymous_limit, window_bits, reader_opts) do
        {:ok, body} -> {:ok, body, conn}
        :too_large -> {:more, "", conn}
        :invalid -> {:error, :invalid_deflate_body}
      end
    end
  end

  # Inflating to the smaller limit first keeps small bodies, such as most Git
  # history uploads, from costing a credential lookup. A body past that limit is
  # measured without keeping its bytes and takes its share of the node's budget
  # before it is inflated for real, so requests waiting for room hold only their
  # compressed bodies. Reserving the measured size, not the whole `:length`,
  # leaves room for other uploads. Empty gzip members add compressed bytes and
  # no output, so the share covers whichever of the two is larger.
  defp inflate_within(conn, compressed, limit, anonymous_limit, window_bits, reader_opts)
       when is_integer(anonymous_limit) and anonymous_limit < limit do
    with :too_large <- inflate(compressed, anonymous_limit, window_bits),
         true <- may_inflate_past_anonymous_limit?(conn),
         {:ok, size} <- inflate_size(compressed, limit, window_bits) do
      admit!(conn, max(size, byte_size(compressed)), reader_opts)
      inflate(compressed, limit, window_bits)
    else
      false -> :too_large
      result -> result
    end
  end

  defp inflate_within(_conn, compressed, limit, _anonymous_limit, window_bits, _reader_opts),
    do: inflate(compressed, limit, window_bits)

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

  defp read_compressed_body(conn, opts, limit, acc, size) do
    case Plug.Conn.read_body(conn, opts) do
      {:ok, chunk, conn} when size + byte_size(chunk) <= limit ->
        {:ok, IO.iodata_to_binary([acc, chunk]), conn}

      {:ok, chunk, conn} ->
        {:more, chunk, conn}

      {:more, chunk, conn} when size + byte_size(chunk) <= limit ->
        read_compressed_body(conn, opts, limit, [acc, chunk], size + byte_size(chunk))

      {:more, chunk, conn} ->
        {:more, chunk, conn}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Decodes the body. `inflate_size/3` runs the same decode but keeps nothing,
  # so it measures the inflated size in constant memory; the body reader uses
  # it to reserve the node's budget before `inflate/3` allocates the bytes.
  defp inflate(compressed, limit, window_bits), do: run_inflate(compressed, limit, window_bits, :build)
  defp inflate_size(compressed, limit, window_bits), do: run_inflate(compressed, limit, window_bits, :measure)

  defp run_inflate(compressed, limit, window_bits, mode) do
    z = :zlib.open()

    try do
      :ok = init_inflate(z, window_bits)
      inflate_chunks(z, :zlib.safeInflate(z, compressed), [], 0, limit, mode)
    rescue
      ErlangError -> :invalid
    after
      :zlib.close(z)
    end
  end

  # A gzip body may hold several members, which decode to their concatenation
  # (RFC 1952); `:reset` starts the next member instead of ignoring it, as
  # `:zlib.gunzip/1` does, so bytes after a member must be another member.
  defp init_inflate(z, 31), do: :zlib.inflateInit(z, 31, :reset)
  defp init_inflate(z, window_bits), do: :zlib.inflateInit(z, window_bits)

  defp inflate_chunks(z, {status, output}, acc, size, limit, mode) do
    size = size + IO.iodata_length(output)

    cond do
      size > limit ->
        :too_large

      # `safeInflate` also reports `:finished` when the input ends mid-stream;
      # `inflateEnd` raises unless the stream (and a gzip trailer) is complete.
      status == :finished ->
        :ok = :zlib.inflateEnd(z)

        case mode do
          :build -> {:ok, IO.iodata_to_binary([acc, output])}
          :measure -> {:ok, size}
        end

      true ->
        acc = if mode == :build, do: [acc, output], else: []
        inflate_chunks(z, :zlib.safeInflate(z, []), acc, size, limit, mode)
    end
  end
end
