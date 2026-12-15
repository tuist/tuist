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
      source: %Schema{type: :string},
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
      inserted_at: %Schema{type: :string, format: :"date-time"},
      updated_at: %Schema{type: :string, format: :"date-time"}
    },
    required: [:id, :name, :source, :target_platform, :state, :inserted_at, :updated_at]
  })
end
