defmodule TuistWeb.API.Schemas.Webhook.PreviewPublishedEvent do
  @moduledoc false
  alias TuistWeb.API.Schemas.Webhook.ProjectEvent

  require OpenApiSpex

  OpenApiSpex.schema(ProjectEvent.envelope("WebhookPreviewPublishedEvent", "preview.published"))
end
