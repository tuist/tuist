defmodule AtlasWeb.UnverifiedInboxMailLive do
  @moduledoc """
  Inbox mail whose sender Atlas could not verify by DKIM. It never reaches the
  email agent, the timeline or contacts unless a person with `accounts:write`
  accepts it here.
  """
  use AtlasWeb, :live_view
  use Noora

  import AtlasWeb.CoreComponents, only: []

  alias Atlas.Inbox
  alias Atlas.Users
  alias AtlasWeb.Utilities.Query

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Unverified inbox mail"))
     |> assign(:can_accept?, Users.has_scope?(socket.assigns.current_user, "accounts:write"))
     |> assign(:uri, %URI{query: ""})}
  end

  def handle_params(params, uri, socket) do
    {:noreply, socket |> assign(:uri, URI.parse(uri)) |> assign_entries(params)}
  end

  def handle_event("accept", %{"id" => id}, socket) do
    socket =
      case Inbox.accept_unverified_email(id, socket.assigns.current_user) do
        {:ok, _email} ->
          put_flash(socket, :info, gettext("Accepted. Atlas is processing the email."))

        {:error, :unauthorized} ->
          put_flash(socket, :error, gettext("You need write access to accounts to accept mail."))

        {:error, _reason} ->
          put_flash(socket, :error, gettext("That email is no longer waiting for review."))
      end

    {:noreply, assign_entries(socket, URI.decode_query(socket.assigns.uri.query || ""))}
  end

  # Accepting the last row of the last page would leave that page empty, so
  # fall back to the new last page.
  defp assign_entries(socket, params) do
    {entries, meta} =
      case Inbox.list_unverified_emails(params) do
        {[], %{current_page: page, total_pages: pages}} when page > 1 and pages >= 1 ->
          Inbox.list_unverified_emails(Map.put(params, "page", to_string(pages)))

        result ->
          result
      end

    socket |> assign(:entries, entries) |> assign(:meta, meta)
  end

  defp subject_label(subject) when is_binary(subject) and subject != "", do: subject
  defp subject_label(_subject), do: gettext("(no subject)")

  def render(assigns) do
    ~H"""
    <div id="unverified-inbox-mail">
      <div data-part="header">
        <div data-part="text">
          <h1 data-part="title">{gettext("Unverified inbox mail")}</h1>
          <p data-part="description">
            {gettext(
              "Mail to the Atlas inbox whose sender could not be verified. It was not added to any timeline and created no contacts. Accept a message only when you know it is genuine and want everyone listed on the account shown: Atlas then files it there and may add its participants as contacts."
            )}
          </p>
        </div>
      </div>

      <.card title={gettext("Waiting for review")} icon="mail" data-part="unverified-card">
        <.card_section>
          <.table id="unverified-inbox-mail-table" rows={@entries} row_key={&"unverified-#{&1.id}"}>
            <:col :let={entry} label={gettext("Sender")}>
              <.text_and_description_cell
                label={entry.sender || "-"}
                description={account_description(entry)}
              />
            </:col>
            <:col :let={entry} label={gettext("Subject")}>
              <.text_and_description_cell
                label={subject_label(entry.subject)}
                description={Calendar.strftime(entry.received_at, "%b %-d, %Y %H:%M")}
              />
            </:col>
            <:col :let={entry} label={gettext("Participants")}>
              <ul data-part="participants" id={"participants-#{entry.id}"}>
                <li :for={address <- entry.participants}>{address}</li>
              </ul>
            </:col>
            <:col :let={entry} label={gettext("Reason")}>
              <.badge_cell label={reason_label(entry.reason)} color="attention" style="light-fill" />
            </:col>
            <:col :let={entry} :if={@can_accept?} label="">
              <.button
                id={"accept-#{entry.id}"}
                label={gettext("Accept")}
                variant="secondary"
                size="small"
                type="button"
                phx-click="accept"
                phx-value-id={entry.id}
                data-confirm={confirmation(entry)}
              />
            </:col>
            <:empty_state>
              <.table_empty_state
                title={gettext("Nothing to review")}
                subtitle={gettext("Every inbox email came from a verified sender.")}
              />
            </:empty_state>
          </.table>

          <.pagination_group
            :if={@meta.total_pages > 1}
            id="unverified-inbox-mail-pagination"
            current_page={@meta.current_page}
            number_of_pages={@meta.total_pages}
            page_patch={fn page -> "?#{Query.put(@uri.query, "page", page)}" end}
          />
        </.card_section>
      </.card>
    </div>
    """
  end

  defp account_description(%{account: %{name: name}}), do: gettext("Would be filed on %{account}", account: name)
  defp account_description(_entry), do: gettext("No matching account")

  # The signature proves the sender, but anyone resending the mail can add
  # recipients it does not cover.
  defp confirmation(%{account: %{name: _name}, reason: "unknown_sender"} = entry) do
    filing_confirmation(entry) <>
      " " <> gettext("Only the sender is verified. The other addresses may have been added by someone else.")
  end

  defp confirmation(%{account: %{name: _name}} = entry) do
    filing_confirmation(entry) <> " " <> gettext("The sender address is not proven and may be forged.")
  end

  defp confirmation(%{reason: "unknown_sender"} = entry) do
    no_account_confirmation(entry) <>
      " " <> gettext("To let this sender through, add them as a contact on their account first.")
  end

  defp confirmation(entry), do: no_account_confirmation(entry)

  defp filing_confirmation(%{account: %{name: name}} = entry) do
    gettext(
      "Accept mail from %{sender}? Atlas will file it on %{account} and may add these participants as contacts there: %{participants}.",
      sender: entry.sender,
      account: name,
      participants: Enum.join(entry.participants, ", ")
    )
  end

  defp no_account_confirmation(entry) do
    gettext(
      "Accept mail from %{sender}? It matches no account, so Atlas will not add it to a timeline or add contacts.",
      sender: entry.sender
    )
  end

  defp reason_label("no_single_from"), do: gettext("No single From address")
  defp reason_label("no_aligned_signature"), do: gettext("Not signed by the sender's domain")
  defp reason_label("unknown_sender"), do: gettext("Signed, but the sender is on no account")
  defp reason_label(_reason), do: gettext("Sender not verified")
end
