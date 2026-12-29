defmodule TuistWeb.API.Schemas.Webhook.TestRunFailedEvent do
  @moduledoc false
  alias TuistWeb.API.Schemas.Webhook.ProjectEvent

  require OpenApiSpex

  OpenApiSpex.schema(ProjectEvent.envelope("WebhookTestRunFailedEvent", "test_run.failed"))
end
