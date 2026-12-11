defmodule TuistWeb.Plugs.DeflateBodyReaderTest do
  use ExUnit.Case, async: true
  use Mimic

  import Plug.Test

  alias Plug.Parsers.RequestTooLargeError
  alias TuistWeb.Plugs.DeflateBodyReader

  defp parse(body, headers, length \\ 1_000_000, path \\ "/", reader_opts \\ []) do
    opts =
      Plug.Parsers.init(
        parsers: [:json],
        json_decoder: Phoenix.json_library(),
        body_reader: {DeflateBodyReader, :read_body, [reader_opts]},
        length: length
      )

    conn =
      Enum.reduce(headers, conn(:post, path, body), fn {key, value}, conn ->
        Plug.Conn.put_req_header(conn, key, value)
      end)

    Plug.Parsers.call(conn, opts)
  end

  defp deflate(data) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)
    compressed = IO.iodata_to_binary([:zlib.deflate(z, data), :zlib.deflate(z, [], :finish)])
    :zlib.close(z)
    compressed
  end

  @json [{"content-type", "application/json"}]

  test "parses a raw DEFLATE body" do
    body = JSON.encode!(%{"files" => Enum.to_list(1..1_000)})

    conn = parse(deflate(body), [{"content-encoding", "deflate"} | @json])

    assert conn.body_params["files"] == Enum.to_list(1..1_000)
  end

  test "reads an uncompressed body as before" do
    conn = parse(JSON.encode!(%{"status" => "success"}), @json)

    assert conn.body_params == %{"status" => "success"}
  end

  test "rejects a body that decompresses past the length limit" do
    # Highly repetitive, so the compressed body is far below the limit.
    body = JSON.encode!(%{"padding" => String.duplicate("a", 2_000)})

    assert_raise RequestTooLargeError, fn ->
      parse(deflate(body), [{"content-encoding", "deflate"} | @json], 1_000)
    end
  end

  test "Gradle publishing has an 8MB plain and decompressed cap before ingestion" do
    body = JSON.encode!(%{"padding" => String.duplicate("a", 8_000_001)})
    path = "/api/projects/organization/project/gradle/builds"

    for {payload, headers} <- [{body, @json}, {deflate(body), [{"content-encoding", "deflate"} | @json]}] do
      assert_raise RequestTooLargeError, fn ->
        parse(payload, headers, 50_000_000, path)
      end
    end
  end

  test "a self-hosted credential-free body limit raises the cap but never past the parser's" do
    stub(Tuist.Environment, :network_trusted_insights_max_body_bytes, fn -> 20_000_000 end)
    path = "/api/projects/organization/project/gradle/builds"
    body = JSON.encode!(%{"padding" => String.duplicate("a", 8_000_001)})

    for {payload, headers} <- [{body, @json}, {deflate(body), [{"content-encoding", "deflate"} | @json]}] do
      parsed = parse(payload, headers, 50_000_000, path)
      assert byte_size(parsed.body_params["padding"]) == 8_000_001
    end

    larger = JSON.encode!(%{"padding" => String.duplicate("a", 12_000_000)})

    for {payload, headers} <- [{larger, @json}, {deflate(larger), [{"content-encoding", "deflate"} | @json]}] do
      assert_raise RequestTooLargeError, fn -> parse(payload, headers, 10_000_000, path) end
    end
  end

  test "credential-bearing Gradle requests retain the existing larger body limit" do
    body = JSON.encode!(%{"padding" => String.duplicate("a", 8_000_001)})

    for {payload, headers} <- [{body, @json}, {deflate(body), [{"content-encoding", "deflate"} | @json]}] do
      parsed =
        parse(
          payload,
          [{"authorization", "Bearer supplied-token"} | headers],
          50_000_000,
          "/api/projects/account/project/gradle/builds"
        )

      assert byte_size(parsed.body_params["padding"]) == 8_000_001
    end
  end

  test "a credential-free report inflates past the anonymous limit only where self-hosted publishing is on" do
    path = "/api/projects/organization/project/gradle/builds"
    body = deflate(JSON.encode!(%{"padding" => String.duplicate("a", 2_000_000)}))
    headers = [{"content-encoding", "deflate"} | @json]
    parse = fn -> parse(body, headers, 50_000_000, path, anonymous_inflated_length: 1_000_000) end

    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> false end)
    assert_raise RequestTooLargeError, parse

    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    assert byte_size(parse.().body_params["padding"]) == 2_000_000
  end

  test "rejects a body that is not valid DEFLATE" do
    assert_raise Plug.BadRequestError, fn ->
      parse("not deflate", [{"content-encoding", "deflate"} | @json])
    end
  end

  test "parses every member of a multi-member gzip body" do
    body = JSON.encode!(%{"files" => Enum.to_list(1..1_000)})
    {first, second} = String.split_at(body, div(byte_size(body), 2))

    conn = parse(:zlib.gzip(first) <> :zlib.gzip(second), [{"content-encoding", "gzip"} | @json])

    assert conn.body_params["files"] == Enum.to_list(1..1_000)

    assert_raise Plug.BadRequestError, fn ->
      parse(:zlib.gzip(body) <> "trailing", [{"content-encoding", "gzip"} | @json])
    end
  end

  test "rejects a truncated body instead of parsing what it inflated so far" do
    body = JSON.encode!(%{"files" => Enum.to_list(1..1_000)})
    deflated = deflate(body)
    gzipped = :zlib.gzip(body)

    for {payload, encoding} <- [
          {binary_part(deflated, 0, byte_size(deflated) - 2), "deflate"},
          # Only the gzip trailer (CRC and length) is missing.
          {binary_part(gzipped, 0, byte_size(gzipped) - 4), "gzip"}
        ] do
      assert_raise Plug.BadRequestError, fn ->
        parse(payload, [{"content-encoding", encoding} | @json])
      end
    end
  end
end
