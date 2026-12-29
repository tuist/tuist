defmodule TuistWeb.API.Schemas.Webhook.SnapshotChangedEvent do
  @moduledoc """
  Envelope schema for the `snapshot.changed` webhook event. Fires for a
  default-branch commit that changed or removed snapshots.
  """
  alias OpenApiSpex.Schema
  alias TuistWeb.API.Schemas.Webhook.SnapshotCommit

  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "WebhookSnapshotChangedEvent",
    description:
      "Fires when a commit on the default branch changes or removes snapshots compared with the previous default-branch commit that has snapshots. The `object` describes the commit.",
    type: :object,
    required: [:id, :type, :created, :object],
    properties: %{
      id: %Schema{
        type: :string,
        format: :uuid,
        description: "UUID unique to this delivery. Use it to deduplicate when retries fire."
      },
      type: %Schema{
        type: :string,
        enum: ["snapshot.changed"],
        description: "Discriminator for the event type."
      },
      created: %Schema{
        type: :integer,
        format: :int64,
        description: "Unix timestamp (seconds) at which Tuist enqueued the delivery."
      },
      object: SnapshotCommit
    }
  })
end
