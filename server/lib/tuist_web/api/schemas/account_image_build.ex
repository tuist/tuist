defmodule TuistWeb.API.Schemas.AccountImageBuild do
  @moduledoc """
  One build of an account image: its first build or an update's.
  """

  alias OpenApiSpex.Schema

  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "AccountImageBuild",
    type: :object,
    properties: %{
      build_id: %Schema{type: :string, format: :uuid},
      kind: %Schema{type: :string, enum: ["build", "update"], description: "The image's own build, or an update's."},
      source: %Schema{
        type: :string,
        nullable: true,
        description: "The digest-pinned source it converted; for a Dockerfile, set once the Dockerfile built."
      },
      dockerfile: %Schema{type: :string, nullable: true, description: "The Dockerfile it built, if any."},
      state: %Schema{
        type: :string,
        enum: ["queued", "building", "converting", "converted", "failed"],
        description: "building: Tuist builds the Dockerfile. converting: it converts the image to a sandbox template."
      },
      build_error: %Schema{type: :string, nullable: true, description: "Why it failed, as a stable code."},
      build_message: %Schema{type: :string, nullable: true, description: "The builder's explanation of a failure."},
      requested_at: %Schema{type: :string, format: :"date-time"},
      finished_at: %Schema{type: :string, format: :"date-time", nullable: true},
      log: %Schema{
        type: :string,
        nullable: true,
        description:
          "Only when reading one build: the last 256 KiB of its Dockerfile build's output, live while the Dockerfile builds. Null for images from a public source."
      }
    },
    required: [:build_id, :kind, :source, :dockerfile, :state, :requested_at, :finished_at]
  })
end
