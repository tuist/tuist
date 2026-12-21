defmodule AtlasWeb.UnverifiedInboxMailLiveTest do
  use AtlasWeb.ConnCase, async: true
  use Oban.Testing, repo: Atlas.Repo

  import Phoenix.LiveViewTest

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

  test "people without accounts:read cannot open the page", %{conn: conn} do
    {conn, _user} = log_in_user(conn, %{scopes: []})

    assert {:error, {_kind, _redirect}} = live(conn, ~p"/commercial/sales/unverified-mail")
  end
end
