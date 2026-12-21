defmodule TuistWeb.SSHKeyLinkLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Accounts.SSHKeyRequest
  alias Tuist.Accounts.UserSSHKey
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @line "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINFEsnJya0txcg1SZkOfrSdOPrEn7tRoYodGuu10BWr+"

  setup %{conn: conn} do
    {:ok, conn: %{conn | remote_ip: {203, 0, 113, [:positive] |> :erlang.unique_integer() |> rem(254) |> Kernel.+(1)}}}
  end

  test "a freshly signed-in member adds the key their terminal waits on", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    {:ok, code, _} = SSHKeyRequest.start(@line, "203.0.113.7")

    conn =
      post(conn, ~p"/users/log_in", %{
        "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
      })

    {:ok, view, html} = conn |> recycle() |> live(~p"/auth/ssh/#{code}")
    assert html =~ SSHKeyRequest.format(code)
    assert html =~ "203.0.113.7"

    html = view |> form("#ssh-key-link-form", ssh_key: %{name: "MacBook"}) |> render_submit()

    # Approving adds nothing; the page shows the code the terminal types.
    assert has_element?(view, "#ssh-key-confirmation")
    assert UserSSHKey.list(user) == []
    assert SSHKeyRequest.status(code, @line) == :approved

    [confirmation] =
      html |> Floki.parse_document!() |> Floki.find("#ssh-key-confirmation [data-part=code]") |> Enum.map(&Floki.text/1)

    assert {:ok, _} = SSHKeyRequest.confirm(code, @line, confirmation)
    assert [%{name: "MacBook"}] = UserSSHKey.list(user)
  end

  test "a stale session signs in again first, and an unknown code has expired", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    {:ok, code, _} = SSHKeyRequest.start(@line, nil)

    now = DateTime.utc_now()
    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, -301) end)
    conn = log_in_user(conn, user)
    stub(Tuist.Time, :utc_now, fn -> now end)

    {:ok, view, _} = live(conn, ~p"/auth/ssh/#{code}")
    refute has_element?(view, "#ssh-key-link-form")
    assert has_element?(view, "a[href^='/users/reauthenticate?return_to=%2Fauth%2Fssh%2F#{code}']")

    {:ok, _view, html} = live(conn, ~p"/auth/ssh/BBBBBBBB")
    assert html =~ "This link has expired"
  end

  test "a name longer than a key's shows an error instead of a code", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    {:ok, code, _} = SSHKeyRequest.start(@line, nil)

    {:ok, view, _} = conn |> log_in_user(user) |> live(~p"/auth/ssh/#{code}")
    view |> form("#ssh-key-link-form", ssh_key: %{name: String.duplicate("a", 300)}) |> render_submit()

    assert has_element?(view, "#ssh-key-error")
    refute has_element?(view, "#ssh-key-confirmation")
    assert SSHKeyRequest.status(code, @line) == :pending
  end

  test "signing in from a signed-out link returns to the link", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    {:ok, code, _} = SSHKeyRequest.start(@line, nil)

    conn = get(conn, ~p"/auth/ssh/#{code}")
    assert redirected_to(conn) == "/users/log_in?#{URI.encode_query(%{return_to: "/auth/ssh/#{code}"})}"

    conn =
      conn
      |> recycle()
      |> post(~p"/users/log_in", %{
        "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
      })

    assert redirected_to(conn) == "/auth/ssh/#{code}"

    # Someone else's link: the signed-in visitor lands on the page with a
    # fresh session and approves, but without the terminal typing the code
    # the page shows, nothing reaches their profile.
    {:ok, view, _} = conn |> recycle() |> live(~p"/auth/ssh/#{code}")
    view |> form("#ssh-key-link-form", ssh_key: %{name: "MacBook"}) |> render_submit()

    assert has_element?(view, "#ssh-key-confirmation")
    assert UserSSHKey.list(user) == []
    assert SSHKeyRequest.status(code, @line) == :approved
  end
end
