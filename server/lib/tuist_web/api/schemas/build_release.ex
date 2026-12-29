defmodule TuistWeb.API.Schemas.BuildRelease do
  @moduledoc false
  alias OpenApiSpex.Schema

  require OpenApiSpex

  OpenApiSpex.schema(%{
    type: :object,
    properties: %{
      build_id: %Schema{type: :string},
      build_system: %Schema{type: :string},
      version: %Schema{type: :string},
      channel: %Schema{type: :string},
      released_at: %Schema{type: :string}
    },
    required: [:build_id, :build_system, :version, :channel, :released_at]
  })
end
