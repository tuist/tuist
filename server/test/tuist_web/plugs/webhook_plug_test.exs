defmodule TuistWeb.Plugs.WebhookPlugTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias TuistWeb.Plugs.WebhookPlug

  defmodule TestHandler do
    @moduledoc false
    def handle(conn, payload) do
      send(self(), {:handled, conn, payload})
      conn
    end
  end

  defmodule TimeoutBodyReader do
    @moduledoc false

    def read_body(_conn, _opts) do
      raise Bandit.HTTPError, message: "Body read timeout", plug_status: :request_timeout
    end
  end

  defp generate_signature(payload, secret, prefix \\ nil) do
    signature = :hmac |> :crypto.mac(:sha256, secret, payload) |> Base.encode16(case: :lower)

    if prefix do
      "#{prefix}#{signature}"
    else
      signature
    end
  end

  defp webhook_request(method, path, payload, secret, header_name, prefix \\ nil) do
    signature = generate_signature(payload, secret, prefix)

    method
    |> conn(path, payload)
    |> put_req_header("content-type", "application/json")
    |> put_req_header(header_name, signature)
    |> Map.update!(:body_params, fn _ -> JSON.decode!(payload) end)
    |> assign(:raw_body, [payload])
  end

  describe "call/2 with GitHub-style signature (with sha256= prefix)" do
    test "processes webhook at configured path with valid signature" do
      # Given
      secret = "my-secret"
      payload = ~s({"action": "opened"})

      options = [
        at: "/webhook/github",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-hub-signature-256",
        signature_prefix: "sha256="
      ]

      conn = webhook_request(:post, "/webhook/github", payload, secret, "x-hub-signature-256", "sha256=")

      # When
      result = WebhookPlug.call(conn, WebhookPlug.init(options))

      # Then
      assert result.status == 200
      assert result.resp_body == "OK"
      assert result.halted == true

      assert_receive {:handled, _conn, %{"action" => "opened"}}
    end

    test "returns 403 for invalid signature" do
      # Given
      secret = "my-secret"
      invalid_secret = "wrong-secret"
      payload = ~s({"action": "opened"})

      options = [
        at: "/webhook/github",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-hub-signature-256",
        signature_prefix: "sha256="
      ]

      conn = webhook_request(:post, "/webhook/github", payload, invalid_secret, "x-hub-signature-256", "sha256=")

      # When
      result = WebhookPlug.call(conn, WebhookPlug.init(options))

      # Then
      assert result.status == 403
      assert result.resp_body == "Invalid signature"
      assert result.halted == true

      refute_receive {:handled, _, _}
    end

    test "rejects tampered payload" do
      # Given
      secret = "test-secret"
      original_payload = ~s({"action": "opened"})
      tampered_payload = ~s({"action": "closed"})

      options = [
        at: "/webhook",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-hub-signature-256",
        signature_prefix: "sha256="
      ]

      signature = generate_signature(original_payload, secret, "sha256=")

      conn =
        :post
        |> conn("/webhook", tampered_payload)
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-hub-signature-256", signature)
        |> Map.update!(:body_params, fn _ -> JSON.decode!(tampered_payload) end)
        |> assign(:raw_body, [tampered_payload])

      # When
      result = WebhookPlug.call(conn, WebhookPlug.init(options))

      # Then
      assert result.status == 403
    end

    test "processes payload split across multiple body reads" do
      # Given
      secret = "my-secret"
      payload = ~s({"action": "opened", "body": "chunked-payload"})

      parser_opts =
        Plug.Parsers.init(
          parsers: [:json],
          body_reader: {WebhookPlug.CacheBodyReader, :read_body, []},
          json_decoder: Phoenix.json_library(),
          read_length: 8
        )

      options = [
        at: "/webhook/github",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-hub-signature-256",
        signature_prefix: "sha256=",
        parser_opts: parser_opts
      ]

      signature = generate_signature(payload, secret, "sha256=")

      conn =
        :post
        |> conn("/webhook/github", payload)
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-hub-signature-256", signature)

      # When
      result = WebhookPlug.call(conn, options)

      # Then
      assert result.status == 200
      assert result.resp_body == "OK"
      assert result.halted == true

      assert_receive {:handled, _conn, %{"action" => "opened", "body" => "chunked-payload"}}
    end

    test "returns 408 when the body read times out" do
      # Given
      secret = "my-secret"
      payload = ~s({"action": "opened"})

      parser_opts =
        Plug.Parsers.init(
          parsers: [:json],
          body_reader: {TimeoutBodyReader, :read_body, []},
          json_decoder: Phoenix.json_library()
        )

      options = [
        at: "/webhook/github",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-hub-signature-256",
        signature_prefix: "sha256=",
        parser_opts: parser_opts
      ]

      signature = generate_signature(payload, secret, "sha256=")

      conn =
        :post
        |> conn("/webhook/github", payload)
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-hub-signature-256", signature)

      # When
      result = WebhookPlug.call(conn, options)

      # Then
      assert result.status == 408
      assert result.resp_body == "Request Timeout"
      assert result.halted == true

      refute_receive {:handled, _conn, _payload}
    end

    test "returns 401 before reading the body when signature header is missing" do
      # Given
      secret = "my-secret"
      payload = ~s({"action": "opened"})

      parser_opts =
        Plug.Parsers.init(
          parsers: [:json],
          body_reader: {TimeoutBodyReader, :read_body, []},
          json_decoder: Phoenix.json_library()
        )

      options = [
        at: "/webhook/github",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-hub-signature-256",
        signature_prefix: "sha256=",
        parser_opts: parser_opts
      ]

      conn =
        :post
        |> conn("/webhook/github", payload)
        |> put_req_header("content-type", "application/json")

      # When
      result = WebhookPlug.call(conn, options)

      # Then
      assert result.status == 401
      assert result.resp_body == "Missing x-hub-signature-256 header"
      assert result.halted == true

      refute_receive {:handled, _conn, _payload}
    end

    test "returns 413 when the payload exceeds the configured body limit" do
      # Given
      secret = "my-secret"
      payload = ~s({"action":"opened"})

      parser_opts =
        Plug.Parsers.init(
          parsers: [:json],
          body_reader: {WebhookPlug.CacheBodyReader, :read_body, []},
          json_decoder: Phoenix.json_library(),
          length: 10
        )

      options = [
        at: "/webhook/github",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-hub-signature-256",
        signature_prefix: "sha256=",
        parser_opts: parser_opts
      ]

      signature = generate_signature(payload, secret, "sha256=")

      conn =
        :post
        |> conn("/webhook/github", payload)
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-hub-signature-256", signature)

      # When
      result = WebhookPlug.call(conn, options)

      # Then
      assert result.status == 413
      assert result.resp_body == "Payload Too Large"
      assert result.halted == true

      refute_receive {:handled, _conn, _payload}
    end
  end

  describe "call/2 with cache-style signature (no prefix)" do
    test "processes webhook at configured path with valid signature" do
      # Given
      secret = "my-secret"
      payload = ~s({"events": [{"action": "upload", "size": 1024, "cas_id": "abc123"}]})

      options = [
        at: "/webhooks/cache",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-cache-signature"
      ]

      conn = webhook_request(:post, "/webhooks/cache", payload, secret, "x-cache-signature")

      # When
      result = WebhookPlug.call(conn, WebhookPlug.init(options))

      # Then
      assert result.status == 200
      assert result.resp_body == "OK"
      assert result.halted == true

      assert_receive {:handled, _conn, %{"events" => [%{"action" => "upload", "size" => 1024, "cas_id" => "abc123"}]}}
    end

    test "returns 403 for invalid signature" do
      # Given
      secret = "my-secret"
      invalid_secret = "wrong-secret"
      payload = ~s({"events": []})

      options = [
        at: "/webhooks/cache",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-cache-signature"
      ]

      conn = webhook_request(:post, "/webhooks/cache", payload, invalid_secret, "x-cache-signature")

      # When
      result = WebhookPlug.call(conn, WebhookPlug.init(options))

      # Then
      assert result.status == 403
      assert result.resp_body == "Invalid signature"
      assert result.halted == true

      refute_receive {:handled, _, _}
    end

    test "returns 401 when signature header is missing" do
      # Given
      secret = "my-secret"
      payload = ~s({"events": []})

      options = [
        at: "/webhooks/cache",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-cache-signature"
      ]

      conn =
        :post
        |> conn("/webhooks/cache", payload)
        |> put_req_header("content-type", "application/json")
        |> Map.update!(:body_params, fn _ -> JSON.decode!(payload) end)
        |> assign(:raw_body, [payload])

      # When
      result = WebhookPlug.call(conn, WebhookPlug.init(options))

      # Then
      assert result.status == 401
      assert result.resp_body == "Missing x-cache-signature header"
      assert result.halted == true

      refute_receive {:handled, _, _}
    end

    test "rejects tampered payload" do
      # Given
      secret = "test-secret"
      original_payload = ~s({"events": [{"action": "upload"}]})
      tampered_payload = ~s({"events": [{"action": "download"}]})

      options = [
        at: "/webhooks/cache",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-cache-signature"
      ]

      signature = generate_signature(original_payload, secret)

      conn =
        :post
        |> conn("/webhooks/cache", tampered_payload)
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-cache-signature", signature)
        |> Map.update!(:body_params, fn _ -> JSON.decode!(tampered_payload) end)
        |> assign(:raw_body, [tampered_payload])

      # When
      result = WebhookPlug.call(conn, WebhookPlug.init(options))

      # Then
      assert result.status == 403
      assert result.resp_body == "Invalid signature"
      assert result.halted == true

      refute_receive {:handled, _, _}
    end
  end

  describe "call/2 for non-matching paths" do
    test "passes through for non-matching paths" do
      # Given
      secret = "my-secret"
      payload = ~s({"action": "opened"})

      options = [
        at: "/webhook/github",
        secret: secret,
        handler: TestHandler,
        signature_header: "x-hub-signature-256"
      ]

      conn = webhook_request(:post, "/other/path", payload, secret, "x-hub-signature-256")

      # When
      result = WebhookPlug.call(conn, WebhookPlug.init(options))

      # Then
      refute result.halted
      refute result.status
      refute_receive {:handled, _, _}
    end
  end

  describe "call/2 with several secrets" do
    test "accepts a signature made with any of them, and only them" do
      payload = ~s({"event": "cache"})

      options =
        WebhookPlug.init(
          at: "/webhooks/cache",
          secret: fn -> ["kamal-cache-key", "kura-key"] end,
          handler: TestHandler,
          signature_header: "x-cache-signature"
        )

      for secret <- ["kamal-cache-key", "kura-key"] do
        conn = webhook_request(:post, "/webhooks/cache", payload, secret, "x-cache-signature")
        assert WebhookPlug.call(conn, options).status == 200
      end

      conn = webhook_request(:post, "/webhooks/cache", payload, "retired-key", "x-cache-signature")
      assert WebhookPlug.call(conn, options).status == 403

      empty = WebhookPlug.init(Keyword.put(options, :secret, fn -> [] end))
      conn = webhook_request(:post, "/webhooks/cache", payload, "kura-key", "x-cache-signature")
      assert WebhookPlug.call(conn, empty).status == 403
    end
  end

  describe "call/2 with key IDs" do
    test "assigns and logs the ID of the key that verified the request, and only on success" do
      payload = ~s({"event": "cache"})

      options =
        WebhookPlug.init(
          at: "/webhooks/cache",
          secret: fn -> [{"fleet", "old-key", "fleet/old"}, {"fleet", "new-key", "fleet/new"}] end,
          handler: TestHandler,
          signature_header: "x-cache-signature"
        )

      conn = webhook_request(:post, "/webhooks/cache", payload, "new-key", "x-cache-signature")
      result = WebhookPlug.call(conn, options)

      assert result.status == 200
      assert result.assigns.webhook_key_id == "fleet/new"
      assert Logger.metadata()[:webhook_key_id] == "fleet/new"

      Logger.reset_metadata()
      conn = webhook_request(:post, "/webhooks/cache", payload, "other-key", "x-cache-signature")
      result = WebhookPlug.call(conn, options)

      assert result.status == 403
      refute Map.has_key?(result.assigns, :webhook_key_id)
      assert Logger.metadata()[:webhook_key_id] == nil

      malformed = WebhookPlug.init(Keyword.put(options, :secret, fn -> [{"fleet", "new-key", nil}] end))
      conn = webhook_request(:post, "/webhooks/cache", payload, "new-key", "x-cache-signature")
      assert WebhookPlug.call(conn, malformed).status == 403
    end
  end
end
