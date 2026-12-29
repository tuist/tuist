defmodule Atlas.Slack.URLContentTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Atlas.Moodboard.Resolver
  alias Atlas.Moodboard.SafeHTTP
  alias Atlas.Slack.URLContent

  setup :verify_on_exit!

  test "fetches and normalizes public HTML content" do
    expect(SafeHTTP, :fetch, fn "https://example.com/docs", [timeout: 10_000, max_bytes: 10_000_000] ->
      {:ok,
       %{
         status: 200,
         url: "https://example.com/docs",
         redirects: 0,
         headers: [{"content-type", "text/html; charset=utf-8"}],
         body: """
         <html>
           <head>
             <title>Toss Docs</title>
             <style>body { color: red; }</style>
           </head>
           <body>
             <h1>Setup</h1>
             <p>Use the domain <strong>toss.im</strong>.</p>
             <ul><li>Create the account</li><li>Send pricing</li></ul>
           </body>
         </html>
         """
       }}
    end)

    assert {:ok, result} = URLContent.fetch("https://example.com/docs")
    assert result.final_url == "https://example.com/docs"
    assert result.content_type == "text/html"
    assert result.title == "Toss Docs"
    assert result.redirects_followed == 0
    assert result.truncated == false
    assert result.content =~ "Setup"
    assert result.content =~ "Use the domain toss.im."
    assert result.content =~ "- Create the account"
  end

  test "reports the final address after redirects" do
    expect(SafeHTTP, :fetch, fn "https://example.com/start", _opts ->
      {:ok,
       %{
         status: 200,
         url: "https://example.com/final",
         redirects: 1,
         headers: [{"content-type", "text/plain"}],
         body: "Final page"
       }}
    end)

    assert {:ok, result} = URLContent.fetch("https://example.com/start")
    assert result.final_url == "https://example.com/final"
    assert result.redirects_followed == 1
    assert result.content == "Final page"
  end

  test "upgrades http links to https" do
    expect(SafeHTTP, :fetch, fn "https://example.com/plain", _opts ->
      {:ok,
       %{
         status: 200,
         url: "https://example.com/plain",
         redirects: 0,
         headers: [{"content-type", "application/json"}],
         body: ~s({"name":"Toss"})
       }}
    end)

    assert {:ok, result} = URLContent.fetch("http://example.com/plain")
    assert result.content =~ ~s("name": "Toss")
  end

  test "refuses a public-looking name that resolves to an internal address" do
    Req |> reject(:run, 1)
    reject(&Mint.HTTP.connect/4)
    expect(Resolver, :resolve, fn "internal.example.test" -> {:ok, [{93, 184, 215, 14}, {127, 0, 0, 1}]} end)

    assert {:error, message} = URLContent.fetch("http://internal.example.test/")
    assert message =~ "Atlas will not fetch this URL"
  end

  test "refuses a redirect to a name that resolves to an internal address" do
    Req |> reject(:run, 1)

    stub(Resolver, :resolve, fn
      "example.com" -> {:ok, [{93, 184, 215, 14}]}
      "kubernetes.default.svc" -> {:ok, [{10, 96, 0, 1}]}
    end)

    expect(Mint.HTTP, :connect, fn :https, {93, 184, 215, 14}, 443, _opts -> {:ok, :conn} end)
    expect(Mint.HTTP, :request, fn :conn, "GET", "/start", _headers, nil -> {:ok, :conn, :ref} end)

    expect(Mint.HTTP, :recv, fn :conn, 0, _timeout ->
      {:ok, :conn,
       [{:status, :ref, 302}, {:headers, :ref, [{"location", "https://kubernetes.default.svc/"}]}, {:done, :ref}]}
    end)

    expect(Mint.HTTP, :close, fn :conn -> {:ok, :conn} end)

    assert {:error, message} = URLContent.fetch("https://example.com/start")
    assert message =~ "Atlas will not fetch this URL"
  end

  test "rejects local hosts without issuing a request" do
    reject(&SafeHTTP.fetch/2)

    assert {:error, message} = URLContent.fetch("https://localhost/private")
    assert message =~ "local or private network host"
  end

  test "rejects private IP literals without issuing a request" do
    reject(&SafeHTTP.fetch/2)

    assert {:error, message} = URLContent.fetch("http://192.168.1.20/secret")
    assert message =~ "local or private network host"
  end

  test "rejects unsupported content types" do
    expect(SafeHTTP, :fetch, fn "https://example.com/file.pdf", _opts ->
      {:ok,
       %{
         status: 200,
         url: "https://example.com/file.pdf",
         redirects: 0,
         headers: [{"content-type", "application/pdf"}],
         body: "%PDF-1.7"
       }}
    end)

    assert {:error, message} = URLContent.fetch("https://example.com/file.pdf")
    assert message =~ "Unsupported content type application/pdf"
  end
end
