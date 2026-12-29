defmodule AtlasWeb.UnverifiedInboxMailLiveTest do
  use AtlasWeb.ConnCase, async: true
  use Oban.Testing, repo: Atlas.Repo

  import Phoenix.LiveViewTest

  alias Atlas.Accounts.Account
  alias Atlas.Inbox
  alias Atlas.Inbox.InboxEmail
  alias Atlas.Inbox.Workers.IngestEmail
  alias Atlas.Repo

  setup do
    raw =
      "From: maya-#{System.unique_integer([:positive])}@acme.example\nTo: inbox@atlas.tuist.dev\nSubject: Renewal\n\nHello."

    {:ok, row} = Inbox.persist_inbound(raw)
    {:ignored, :unauthorized_sender} = Inbox.process_inbound(row.id)
    %{row: row}
  end

  test "readers see unverified mail but cannot accept it", %{conn: conn, row: row} do
    {conn, _user} = log_in_user(conn, %{scopes: [:"accounts:read"]})
    {:ok, view, _html} = live(conn, ~p"/commercial/sales/unverified-mail")

    assert has_element?(view, "#unverified-#{row.id}", "Renewal")
    assert has_element?(view, "#unverified-#{row.id}", "Not signed by the sender's domain")
    refute has_element?(view, "#accept-#{row.id}")
  end

  test "writers accept a message, which queues it and removes it from the list", %{conn: conn, row: row} do
    {conn, user} = log_in_user(conn, %{scopes: [:"accounts:write"]})
    {:ok, view, _html} = live(conn, ~p"/commercial/sales/unverified-mail")

    view |> element("#accept-#{row.id}") |> render_click()

    refute has_element?(view, "#unverified-#{row.id}")
    assert Repo.get!(InboxEmail, row.id).sender_accepted_by_id == user.id
    assert_enqueued(worker: IngestEmail, args: %{"inbox_email_id" => row.id})
  end

  test "says which account a message would join, or that it would join none", %{conn: conn, row: unmatched} do
    domain = "customer#{System.unique_integer([:positive])}.example"

    %Account{}
    |> Account.changeset(%{
      account_key: "account:#{domain}",
      name: "Customer",
      segment: :customer,
      primary_domain: domain
    })
    |> Repo.insert!()

    # The sender is a stranger; only the copied customer matches.
    raw = "From: consultant@agency.example\nTo: inbox@atlas.tuist.dev\nCc: buyer@#{domain}\nSubject: Intro\n\nHello."
    {:ok, matched} = Inbox.persist_inbound(raw)
    {:ignored, :unauthorized_sender} = Inbox.process_inbound(matched.id)

    {conn, _user} = log_in_user(conn, %{scopes: [:"accounts:write"]})
    {:ok, view, _html} = live(conn, ~p"/commercial/sales/unverified-mail")

    assert has_element?(view, "#unverified-#{matched.id}", "Would be filed on Customer")

    assert has_element?(
             view,
             "#accept-#{matched.id}[data-confirm*='file it on Customer'][data-confirm*='may be forged']"
           )

    refute has_element?(view, "#accept-#{matched.id}[data-confirm*='Only the sender is verified']")

    matched |> Ecto.Changeset.change(outcome: signed_stranger()) |> Repo.update!()
    unmatched |> Ecto.Changeset.change(outcome: signed_stranger()) |> Repo.update!()
    {:ok, signed_view, _html} = live(conn, ~p"/commercial/sales/unverified-mail")
    assert has_element?(signed_view, "#accept-#{matched.id}[data-confirm*='Only the sender is verified']")
    refute has_element?(signed_view, "#accept-#{matched.id}[data-confirm*='may be forged']")
    assert has_element?(signed_view, "#accept-#{unmatched.id}[data-confirm*='add them as a contact']")

    assert has_element?(view, "#unverified-#{unmatched.id}", "No matching account")
    assert has_element?(view, "#accept-#{unmatched.id}[data-confirm*='matches no account']")
  end

  test "a hostile message cannot take the page down", %{conn: conn, row: row} do
    many = Enum.map_join(1..10_000, ",\n ", &"a@d#{&1}.example")

    for headers <- [
          "Cc: #{many}",
          "Cc: a\0b@x.example",
          <<"Cc: a", 0xFF, "b@x.example">>,
          "Reply-To: =?utf-8?Q?a=FF?=@x.example"
        ] do
      {:ok, hostile} =
        Inbox.persist_inbound("From: m@evil.example\nTo: inbox@atlas.tuist.dev\n#{headers}\nSubject: H\n\nHello.")

      assert {:ignored, :unauthorized_sender} = Inbox.process_inbound(hostile.id)
    end

    {:ok, invalid_from} = Inbox.persist_inbound(<<"From: a", 0xFF, "b@x.example\nSubject: =?utf-8?Q?H=FF?=\n\nHello.">>)
    assert {:ignored, :unauthorized_sender} = Inbox.process_inbound(invalid_from.id)

    {conn, _user} = log_in_user(conn, %{scopes: [:"accounts:read"]})
    {:ok, view, _html} = live(conn, ~p"/commercial/sales/unverified-mail")
    assert has_element?(view, "#unverified-#{row.id}")
    assert has_element?(view, "#unverified-#{invalid_from.id}")
    # The page reaches the browser as JSON, which must be valid UTF-8.
    assert String.valid?(render(view))
  end

  defp signed_stranger,
    do: %{"status" => "ignored", "reason" => "unauthorized_sender", "sender_check" => "unknown_sender"}

  test "people without accounts:read cannot open the page", %{conn: conn} do
    {conn, _user} = log_in_user(conn, %{scopes: []})

    assert {:error, {_kind, _redirect}} = live(conn, ~p"/commercial/sales/unverified-mail")
  end
end
