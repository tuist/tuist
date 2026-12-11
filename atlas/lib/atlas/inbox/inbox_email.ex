defmodule Atlas.Inbox.InboxEmail do
  @moduledoc """
  Persisted record of a raw RFC 822 message delivered by the Cloudflare email
  worker. The controller writes the row inside the request, then an Oban worker
  picks it up and runs DKIM authorization, the LLM agent, and attachment storage
  with retries.
  """

  use Atlas.Schema

  import Ecto.Changeset

  alias Atlas.Users.User

  @statuses ~w(pending processed ignored failed)

  schema "inbox_emails" do
    field :raw_email, :binary
    field :envelope_from, :string
    field :envelope_to, :string
    field :received_at, :utc_datetime
    field :status, :string, default: "pending"
    field :processed_at, :utc_datetime
    field :outcome, :map
    field :last_error, :string
    field :sender_accepted_at, :utc_datetime

    belongs_to :sender_accepted_by, User

    timestamps()
  end

  def create_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:raw_email, :envelope_from, :envelope_to, :received_at])
    |> validate_required([:raw_email, :received_at])
  end

  def status_changeset(inbox_email, attrs) do
    inbox_email
    |> cast(attrs, [:status, :processed_at, :outcome, :last_error])
    |> validate_inclusion(:status, @statuses)
  end

  @doc """
  Marks the email as vouched for by `user` and resets it for processing.
  """
  def accept_sender_changeset(inbox_email, user_id) do
    change(inbox_email,
      sender_accepted_at: DateTime.utc_now() |> DateTime.truncate(:second),
      sender_accepted_by_id: user_id,
      status: "pending",
      processed_at: nil,
      outcome: nil,
      last_error: nil
    )
  end
end
