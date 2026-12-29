defmodule TuistWeb.API.Schemas.AccountImageVersion do
  @moduledoc """
  A source an account image converted: its first build or an update.
  """

  alias OpenApiSpex.Schema

  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "AccountImageVersion",
    type: :object,
    properties: %{
      id: %Schema{type: :string, format: :uuid},
      source: %Schema{type: :string},
      sandbox_template: %Schema{
        type: :string,
        nullable: true,
        description: "The template sandboxes booted while this version was current."
      },
      build_id: %Schema{type: :string, format: :uuid},
      current: %Schema{type: :boolean, description: "Whether the image runs this version now."},
      converted_at: %Schema{type: :string, format: :"date-time"}
    },
    required: [:id, :source, :sandbox_template, :build_id, :current, :converted_at]
  })
end
