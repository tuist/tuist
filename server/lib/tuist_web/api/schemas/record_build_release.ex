defmodule TuistWeb.API.Schemas.RecordBuildRelease do
  @moduledoc false
  alias OpenApiSpex.Schema

  require OpenApiSpex

  OpenApiSpex.schema(%{
    type: :object,
    properties: %{
      version: %Schema{type: :string, minLength: 1, maxLength: 128},
      channel: %Schema{type: :string, minLength: 1, maxLength: 64, description: "Defaults to production."},
      released_at: %Schema{
        type: :string,
        description: "ISO 8601 timestamp with offset. Defaults to the first report time."
      }
    },
    required: [:version],
    additionalProperties: false
  })
end
