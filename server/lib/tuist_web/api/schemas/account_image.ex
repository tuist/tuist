defmodule TuistWeb.API.Schemas.AccountImage do
  @moduledoc """
  An account image: a digest-pinned OCI image and the state of its conversion.
  """

  alias OpenApiSpex.Schema

  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "AccountImage",
    type: :object,
    properties: %{
      id: %Schema{type: :string, format: :uuid},
      name: %Schema{type: :string},
      source: %Schema{
        type: :string,
        nullable: true,
        description:
          "The digest-pinned OCI image the image runs. For an image built from a Dockerfile, the image Tuist built into its registry; null until the first build pushed it."
      },
      dockerfile: %Schema{
        type: :string,
        nullable: true,
        description:
          "The Dockerfile Tuist builds this image from, or null for an image registered by source. Each build runs it in an isolated VM with public internet access and pushes the result to Tuist's image registry."
      },
      source_ref: %Schema{
        type: :string,
        nullable: true,
        description:
          "The tag `source` was resolved from, such as docker.io/library/ubuntu:24.04; null when the image was registered by digest. An update without a source resolves it again."
      },
      target_platform: %Schema{type: :string, description: "Requested build platform, currently linux/amd64."},
      state: %Schema{
        type: :string,
        description:
          "registered, queued, building, converted, failed or expired. A converted image boots Linux sandboxes through `sandbox_template`, and Linux runner profiles can run it through `account_image_id`. Its sandbox artifact expires seven days after the build; an expired image can no longer start sandboxes but still runs on runners."
      },
      sandbox_template: %Schema{
        type: :string,
        nullable: true,
        description: "Template to create a Linux sandbox from this image, set while the image is converted."
      },
      build_id: %Schema{type: :string, format: :uuid, nullable: true},
      build_error: %Schema{
        type: :string,
        nullable: true,
        description: "Why the last build failed, as a stable code such as conversion_failed or build_deadline_exceeded."
      },
      build_message: %Schema{
        type: :string,
        nullable: true,
        description:
          "The builder's own explanation of a failed build, such as a missing file the sandbox needs, when it gave one."
      },
      build_phase: %Schema{
        type: :string,
        nullable: true,
        description:
          "While the image builds: queued, building (its Dockerfile) or converting (to a sandbox template); null otherwise. Its builds and their output are at `GET .../images/{image_id}/builds`."
      },
      pending_update: %Schema{
        type: :object,
        nullable: true,
        description:
          "A new source being built for this image (`PATCH` the image). The image keeps running `source` until the update's state is converted, when the update replaces `source` and `sandbox_template` and disappears; a failed update stays here, with its error, until the next update.",
        properties: %{
          source: %Schema{type: :string, nullable: true},
          source_ref: %Schema{type: :string, nullable: true},
          dockerfile: %Schema{type: :string, nullable: true},
          state: %Schema{type: :string, description: "registered, queued, building or failed."},
          build_id: %Schema{type: :string, format: :uuid, nullable: true},
          build_error: %Schema{type: :string, nullable: true},
          build_message: %Schema{type: :string, nullable: true},
          build_phase: %Schema{type: :string, nullable: true}
        },
        required: [:state]
      },
      used_by: %Schema{
        type: :array,
        description:
          "The runner profiles and agent environments that run this image. An image can't be deleted while any use it.",
        items: %Schema{
          type: :object,
          properties: %{
            kind: %Schema{type: :string, description: "runner_profile or agent_environment."},
            id: %Schema{type: :integer},
            name: %Schema{type: :string}
          },
          required: [:kind, :id, :name]
        }
      },
      inserted_at: %Schema{type: :string, format: :"date-time"},
      updated_at: %Schema{type: :string, format: :"date-time"}
    },
    required: [:id, :name, :target_platform, :state, :used_by, :inserted_at, :updated_at]
  })
end
