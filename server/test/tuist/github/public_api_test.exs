defmodule Tuist.GitHub.PublicAPITest do
  use ExUnit.Case, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Docs.ReleaseStatus
  alias Tuist.Environment
  alias Tuist.GitHub.Releases
  alias Tuist.KeyValueStore

  @moduletag capture_log: true

  @mint_url "https://api.github.com/app/installations/456/access_tokens"

  setup_all do
    {_, pem} = {:rsa, 2048} |> JOSE.JWK.generate_key() |> JOSE.JWK.to_pem()
    %{pem: pem}
  end

  setup %{pem: pem} do
    # Without a cache, every read shows which credential it would use.
    stub(KeyValueStore, :get, fn _, _ -> nil end)
    stub(KeyValueStore, :get_or_update, fn _, _, fetch -> fetch.() end)
    stub(Environment, :github_public_read_app, fn -> %{app_id: "123", installation_id: "456", private_key: pem} end)
    stub(Environment, :github_token_update_package_releases, fn -> "pat" end)
    :ok
  end

  test "reads releases with an installation token of the read-only App", %{pem: pem} do
    stub_mint(201)
    stub_github(200)

    Releases.get_latest_app_release()

    assert_received {:mint, url, "Bearer " <> jwt}
    assert url == @mint_url
    assert {true, %JOSE.JWT{fields: %{"iss" => "123"}}, _} = JOSE.JWT.verify(JOSE.JWK.from_pem(pem), jwt)
    assert credentials() == ["Bearer app-token"]
  end

  test "reads release status with an installation token of the read-only App" do
    stub_mint(201)
    stub_github(500)

    ReleaseStatus.get(:cli)

    assert [_ | _] = credentials = credentials()
    assert Enum.uniq(credentials) == ["Bearer app-token"]
  end

  test "uses the personal access token when no App is configured" do
    stub(Environment, :github_public_read_app, fn -> nil end)
    stub_github(200)

    Releases.get_latest_app_release()

    assert credentials() == ["Bearer pat"]
  end

  test "uses the personal access token when GitHub does not mint a token" do
    stub_mint(401)
    stub_github(200)

    Releases.get_latest_app_release()

    assert credentials() == ["Bearer pat"]
  end

  test "uses the personal access token when the App's private key is malformed, without logging the key", %{pem: pem} do
    # Without its first line of base64 the key decodes to bytes that the
    # exception's message quotes.
    [header, _first | rest] = String.split(pem, "\n")
    malformed = Enum.join([header | rest], "\n")

    stub(Environment, :github_public_read_app, fn ->
      %{app_id: "123", installation_id: "456", private_key: malformed}
    end)

    stub_github(200)

    log = capture_log(fn -> Releases.get_latest_app_release() end)

    assert credentials() == ["Bearer pat"]
    assert [line] = log |> String.split("\n") |> Enum.filter(&(&1 =~ "Could not mint"))
    assert line =~ ~r/Could not mint a public read token: \w+$/
  end

  test "mints one token for several reads, without retrying" do
    cache = String.to_atom("public-api-#{UUIDv7.generate()}")
    start_supervised!({Cachex, name: cache})

    stub(KeyValueStore, :get_or_update, fn
      [Tuist.GitHub.App | _] = key, opts, fetch ->
        Mimic.call_original(KeyValueStore, :get_or_update, [key, Keyword.put(opts, :cache, cache), fetch])

      _key, _opts, fetch ->
        fetch.()
    end)

    stub_mint(201)
    stub_github(200)

    Releases.get_latest_app_release()
    Releases.get_latest_app_release()

    assert credentials() == ["Bearer app-token", "Bearer app-token"]
    assert_received {:mint_options, opts}
    assert opts[:retry] == false
    assert opts[:receive_timeout] == 3_000
    refute_received {:mint_options, _}
  end

  test "reads without a credential when none is configured" do
    stub(Environment, :github_public_read_app, fn -> nil end)
    stub(Environment, :github_token_update_package_releases, fn -> nil end)
    stub_github(200)

    Releases.get_latest_app_release()

    assert credentials() == [nil]
  end

  for status <- [401, 403] do
    test "repeats the read without the credential when GitHub answers #{status}" do
      stub(Environment, :github_public_read_app, fn -> nil end)

      release = %{
        "published_at" => "2026-12-20T12:00:00Z",
        "name" => "App 1.0.0",
        "tag_name" => "app@1.0.0",
        "html_url" => "https://github.com/release",
        "assets" => [%{"name" => "Tuist.dmg", "browser_download_url" => "https://github.com/Tuist.dmg"}]
      }

      stub(Req, :get, fn _url, opts ->
        if credential(opts),
          do: {:ok, %Req.Response{status: unquote(status), body: %{}}},
          else: {:ok, %Req.Response{status: 200, body: [release]}}
      end)

      assert Releases.get_latest_app_release().tag_name == "app@1.0.0"
    end
  end

  defp stub_mint(status) do
    test = self()

    stub(Req, :post, fn opts ->
      send(test, {:mint, opts[:url], credential(opts)})
      send(test, {:mint_options, opts})
      {:ok, %Req.Response{status: status, body: %{"token" => "app-token", "expires_at" => "2099-01-01T00:00:00Z"}}}
    end)
  end

  defp stub_github(status) do
    test = self()

    stub(Req, :get, fn _url, opts ->
      send(test, {:read, credential(opts)})
      {:ok, %Req.Response{status: status, body: []}}
    end)
  end

  defp credentials do
    receive do
      {:read, credential} -> [credential | credentials()]
    after
      0 -> []
    end
  end

  defp credential(opts) do
    Enum.find_value(opts[:headers], fn {name, value} -> if String.downcase(name) == "authorization", do: value end)
  end
end
