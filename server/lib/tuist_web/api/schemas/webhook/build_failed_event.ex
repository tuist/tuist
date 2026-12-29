defmodule TuistWeb.API.Schemas.Webhook.BuildFailedEvent do
  @moduledoc false
  alias TuistWeb.API.Schemas.Webhook.ProjectEvent

  require OpenApiSpex

  OpenApiSpex.schema(ProjectEvent.envelope("WebhookBuildFailedEvent", "build.failed"))
end
