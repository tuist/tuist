defmodule TuistWeb.Plugs.WebhookPlug do
  @moduledoc """
  Generic webhook handler with HMAC signature verification.

  Supports different signature formats and headers through configuration.
  """

  @behaviour Plug

  import Plug.Conn

  # Counted by Tuist.Kura.PromExPlugin.
  @signature_verified_event [:tuist, :webhooks, :signature_verified]

  defmodule CacheBodyReader do
    @moduledoc false

    def read_body(conn, opts) do
      case Plug.Conn.read_body(conn, opts) do
        {:ok, body, conn} ->
          {:ok, body, cache_raw_body(conn, body)}

        {:more, body, conn} ->
          {:more, body, cache_raw_body(conn, body)}

        {:error, reason} ->
          {:error, reason}
      end
    end

    defp cache_raw_body(conn, body) do
      update_in(conn.assigns[:raw_body], fn
        nil -> body
        existing -> [existing, body]
      end)
    end
  end

  @impl true
  def init(options) do
    read_timeout = Keyword.get(options, :read_timeout, 15_000)
    # Plug 1.21 lowered the JSON parser's default length from 8MB to 1MB.
    # Webhooks without `:body_length`, such as Kura's analytics batches, keep 8MB.
    body_length = Keyword.get(options, :body_length, 8_000_000)

    parser_opts =
      Plug.Parsers.init(
        parsers: [:json],
        body_reader: {CacheBodyReader, :read_body, []},
        json_decoder: Phoenix.json_library(),
        read_timeout: read_timeout,
        length: body_length
      )

    Keyword.put(options, :parser_opts, parser_opts)
  end

  @doc """
  Verifies HMAC signature and calls a handler with the webhook payload
  """
  @impl true
  def call(conn, options) do
    path = get_config(options, :at)

    case conn.request_path do
      ^path ->
        handle_webhook(conn, options)

      _ ->
        conn
    end
  end

  defp handle_webhook(conn, options) do
    signature_header = get_config(options, :signature_header) || "x-hub-signature-256"
    signature = conn |> get_req_header(signature_header) |> List.first()

    if is_nil(signature) do
      conn
      |> send_resp(401, "Missing #{signature_header} header")
      |> halt()
    else
      verify_and_dispatch(conn, options, signature)
    end
  end

  # Secret resolution may depend on the parsed body (e.g. webhooks
  # whose signing secret is per-installation, not global), so it has
  # to happen after `parse_request_body/2`.
  #
  # The resolver may also need to stash request-derived state on the
  # conn (the matched installation row, for one) so post-HMAC handlers
  # don't have to redo a potentially-ambiguous lookup. Resolvers can
  # opt into that by returning `{:ok, secret, conn}` alongside the
  # bare-string and `{:ok, secret}` shapes.
  defp verify_and_dispatch(conn, options, signature) do
    conn = parse_request_body(conn, get_config(options, :parser_opts))

    if conn.halted do
      conn
    else
      do_verify_and_dispatch(conn, options, signature)
    end
  end

  defp do_verify_and_dispatch(conn, options, signature) do
    signature_prefix = get_config(options, :signature_prefix)
    module = get_config(options, :handler)

    case resolve_secret(get_config(options, :secret), conn) do
      {:ok, secret, conn} ->
        dispatch_after_signature_check(conn, secret, signature, signature_prefix, module)

      {:error, reason} ->
        conn
        |> send_resp(403, "Invalid signature: #{reason}")
        |> halt()
    end
  end

  defp dispatch_after_signature_check(conn, secret, signature, signature_prefix, module) do
    case matching_secret(conn, secret, signature, signature_prefix) do
      nil ->
        conn
        |> send_resp(403, "Invalid signature")
        |> halt()

      {label, _secret} ->
        :telemetry.execute(@signature_verified_event, %{count: 1}, %{webhook: conn.request_path, key: label})
        handle_verified_webhook(conn, module)

      {label, _secret, key_id} ->
        :telemetry.execute(@signature_verified_event, %{count: 1}, %{webhook: conn.request_path, key: label})
        # Which key signed the request, on its request line, so a leaked key's
        # use can be told apart from its owner's.
        Logger.metadata(webhook_key_id: key_id)
        conn |> assign(:webhook_key_id, key_id) |> handle_verified_webhook(module)

      _secret ->
        handle_verified_webhook(conn, module)
    end
  end

  defp resolve_secret(config, conn) do
    case parse_secret!(config, conn) do
      nil -> {:error, "no secret"}
      {:ok, secret, %Plug.Conn{} = conn} -> checked_secret(secret, conn)
      {:ok, secret} -> checked_secret(secret, conn)
      {:error, reason} -> {:error, reason}
      secret -> checked_secret(secret, conn)
    end
  end

  # A list accepts a signature made with any of its secrets, so a sender's key
  # can be rotated, or several senders keep keys of their own. An entry may be
  # `{label, secret}`, whose label is counted when it verifies, or
  # `{label, secret, key_id}`, whose key ID is also assigned as
  # `:webhook_key_id` and logged. The label is a metric tag, so keep it to a
  # few values; the key ID names one key.
  defp checked_secret(secret, conn) when is_binary(secret), do: {:ok, secret, conn}
  defp checked_secret([], _conn), do: {:error, "no secret"}

  defp checked_secret(secrets, conn) when is_list(secrets) do
    if Enum.all?(secrets, &secret_entry?/1), do: {:ok, secrets, conn}, else: {:error, "unexpected secret"}
  end

  defp checked_secret(other, _conn), do: {:error, "unexpected secret: #{inspect(other)}"}

  defp secret_entry?(secret) when is_binary(secret), do: true
  defp secret_entry?({label, secret}) when is_binary(label) and is_binary(secret), do: true

  defp secret_entry?({label, secret, key_id}) when is_binary(label) and is_binary(secret) and is_binary(key_id), do: true
  defp secret_entry?(_entry), do: false

  defp handle_verified_webhook(conn, module) do
    result_conn = module.handle(conn, conn.body_params)

    if result_conn.status do
      result_conn
    else
      result_conn |> send_resp(200, "OK") |> halt()
    end
  end

  defp verify_signature(payload, secret, signature_in_header, signature_prefix) do
    expected_signature =
      :hmac
      |> :crypto.mac(:sha256, secret, payload)
      |> Base.encode16(case: :lower)

    expected_signature_with_prefix =
      if signature_prefix do
        signature_prefix <> expected_signature
      else
        expected_signature
      end

    Plug.Crypto.secure_compare(signature_in_header, expected_signature_with_prefix)
  end

  defp matching_secret(conn, secrets, signature, signature_prefix) do
    payload = conn.assigns.raw_body |> List.wrap() |> IO.iodata_to_binary()

    secrets
    |> List.wrap()
    |> Enum.find(fn
      {_label, secret} -> verify_signature(payload, secret, signature, signature_prefix)
      {_label, secret, _key_id} -> verify_signature(payload, secret, signature, signature_prefix)
      secret -> verify_signature(payload, secret, signature, signature_prefix)
    end)
  end

  defp parse_request_body(conn, parser_opts) do
    Plug.Parsers.call(conn, parser_opts)
  rescue
    error in Bandit.HTTPError ->
      if error.plug_status == :request_timeout do
        conn
        |> send_resp(408, "Request Timeout")
        |> halt()
      else
        reraise error, __STACKTRACE__
      end

    Plug.Parsers.RequestTooLargeError ->
      conn
      |> send_resp(413, "Payload Too Large")
      |> halt()
  end

  defp parse_secret!({m, f, a}, _conn), do: apply(m, f, a)
  defp parse_secret!(fun, conn) when is_function(fun, 1), do: fun.(conn)
  defp parse_secret!(fun, _conn) when is_function(fun, 0), do: fun.()
  defp parse_secret!(secret, _conn) when is_binary(secret) or is_list(secret), do: secret

  defp parse_secret!(secret, _conn) do
    raise """
    The webhook secret is invalid. Expected a string, a list of strings, a tuple, or a function.
    Got: #{inspect(secret)}

    If you're setting the secret at runtime, pass a tuple or function.
    Functions can be `arity 0` (no args) or `arity 1` (receives the
    parsed conn so the secret can depend on the body, e.g. for
    per-tenant webhooks). For example:

    plug TuistWeb.Plugs.WebhookPlug,
      at: "/webhook/example",
      handler: MyHandler,
      secret: {Application, :get_env, [:myapp, :webhook_secret]},
      signature_header: "x-signature",
      signature_prefix: "sha256="
    """
  end

  defp get_config(options, key) do
    options[key]
  end
end
