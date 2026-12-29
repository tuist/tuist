defmodule TuistWeb.API.Schemas.Webhook.SnapshotCommit do
  @moduledoc """
  The `object` payload of the `snapshot.changed` webhook event.

  Mirrors `Tuist.Snapshots.webhook_object/3`; keep both in sync when adding
  fields.
  """
  alias OpenApiSpex.Schema

  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "WebhookSnapshotCommit",
    description: "The default-branch commit that changed or removed snapshots.",
    type: :object,
    required: [
      :account_handle,
      :project_handle,
      :project_id,
      :url,
      :git_commit_sha,
      :changed_count,
      :removed_count,
      :images
    ],
    properties: %{
      account_handle: %Schema{type: :string, description: "Handle of the account that owns the project."},
      project_handle: %Schema{type: :string, description: "Handle of the project the commit belongs to."},
      project_id: %Schema{type: :integer, description: "Identifier of the project the commit belongs to."},
      url: %Schema{type: :string, description: "The commit's snapshots in the Tuist dashboard."},
      git_commit_sha: %Schema{type: :string, description: "The commit that changed the snapshots."},
      git_branch: %Schema{type: :string, nullable: true, description: "The project's default branch."},
      previous_commit_sha: %Schema{
        type: :string,
        nullable: true,
        description:
          "The commit it was compared with: the previous default-branch commit with snapshots, which may be several commits back."
      },
      amp_thread_id: %Schema{
        type: :string,
        nullable: true,
        description: "The Amp thread named by the commit's `Amp-Thread-ID` trailer, when it has one."
      },
      amp_thread_url: %Schema{type: :string, nullable: true, description: "Link to that Amp thread."},
      changed_count: %Schema{type: :integer, description: "How many images the commit changed."},
      removed_count: %Schema{type: :integer, description: "How many images the commit removed."},
      images: %Schema{
        type: :array,
        description: "The changed and removed images, at most 100.",
        items: %Schema{
          type: :object,
          required: [:name, :set_name, :status],
          properties: %{
            name: %Schema{type: :string, description: "The image's path in the snapshot set."},
            set_name: %Schema{type: :string, description: "The snapshot set the image belongs to."},
            status: %Schema{type: :string, description: "What happened to the image: changed or removed."},
            content_hash: %Schema{
              type: :string,
              nullable: true,
              description: "SHA-256 of the image, or null when it was removed."
            },
            previous_content_hash: %Schema{
              type: :string,
              nullable: true,
              description: "SHA-256 of the image at the previous commit."
            }
          }
        }
      }
    }
  })
end
