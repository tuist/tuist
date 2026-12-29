defmodule Tuist.MCP.Components.Tools.DevinIntegrationTools do
  @moduledoc false

  alias Tuist.FeatureFlags
  alias Tuist.MCP.Formatter
  alias Tuist.MCP.Tool, as: MCPTool

  # The integration holds a Devin token and runs Devin sessions on the
  # account's sandboxes, so, as on the dashboard, every call requires an
  # account administrator and the Devin flag.
  def authorize_account(arguments, assigns) do
    with {:ok, account} <- MCPTool.resolve_and_authorize_account(arguments, assigns, :agent_integrations_update, :account) do
      if FeatureFlags.devin_integration_enabled?(account),
        do: {:ok, account},
        else: {:error, "The Devin integration is not enabled for this account."}
    end
  end

  def integration_schema do
    %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "enabled" => %{"type" => "boolean"},
        "linux_outpost_id" => %{
          "type" => ["string", "null"],
          "description" => "The tuist-linux outpost Tuist serves; choose it as the session's machine in Devin."
        },
        "macos_outpost_id" => %{"type" => ["string", "null"], "description" => "The tuist-macos outpost Tuist serves."},
        "xcode_version" => %{"type" => ["string", "null"], "description" => "The Xcode Mac sessions get."},
        "max_sessions" => %{"type" => "integer"},
        "last_error" => %{"type" => ["string", "null"]},
        "last_polled_at" => %{"type" => ["string", "null"]}
      },
      "required" => [
        "id",
        "enabled",
        "linux_outpost_id",
        "macos_outpost_id",
        "xcode_version",
        "max_sessions",
        "last_error",
        "last_polled_at"
      ],
      "additionalProperties" => false
    }
  end

  def optional_integration_schema do
    %{
      "type" => "object",
      "properties" => %{"integration" => Map.put(integration_schema(), "type", ["object", "null"])},
      "required" => ["integration"],
      "additionalProperties" => false
    }
  end

  def serialize(nil), do: nil

  def serialize(integration) do
    %{
      id: integration.id,
      enabled: integration.enabled,
      linux_outpost_id: integration.linux_outpost_id,
      macos_outpost_id: integration.macos_outpost_id,
      xcode_version: integration.xcode_version,
      max_sessions: integration.max_sessions,
      last_error: integration.last_error,
      last_polled_at: Formatter.iso8601(integration.last_polled_at)
    }
  end

  def account_handle_property, do: %{"type" => "string", "description" => "The account or organization handle."}
end

defmodule Tuist.MCP.Components.Tools.GetDevinIntegration do
  @moduledoc """
  Show an account's Devin integration.
  """

  use Tuist.MCP.Tool,
    name: "get_devin_integration",
    title: "Get Devin Integration",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.DevinIntegrationTools.account_handle_property()
      },
      "required" => ["account_handle"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.DevinIntegrationTools.optional_integration_schema()

  alias Tuist.MCP.Components.Tools.DevinIntegrationTools
  alias Tuist.Sandboxes.DevinIntegrations

  @impl EMCP.Tool
  def description,
    do:
      "Show whether Devin is connected to an account, like Settings → Integrations → Devin: the tuist-linux and " <>
        "tuist-macos outposts whose sessions run in the account's sandboxes, the session limit, and the last error " <>
        "Tuist got from Devin. `integration` is null when Devin was never connected. Never returns the token. " <>
        "Requires account administrator permission."

  def execute(conn, arguments) do
    with {:ok, account} <- DevinIntegrationTools.authorize_account(arguments, conn.assigns) do
      {:ok, %{integration: account.id |> DevinIntegrations.get() |> DevinIntegrationTools.serialize()}}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ConnectDevin do
  @moduledoc """
  Connect a Devin organization to an account through a Devin service user token.
  """

  use Tuist.MCP.Tool,
    name: "connect_devin",
    title: "Connect Devin",
    read_only_hint: false,
    destructive_hint: false,
    open_world_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.DevinIntegrationTools.account_handle_property(),
        "api_token" => %{
          "type" => "string",
          "description" =>
            "Secret. A Devin service user token, `cog_...`, with the Outposts permission. Only pass a token the user explicitly provided."
        },
        "xcode_version" => %{
          "type" => "string",
          "description" => "The Xcode version Mac sessions get, such as 26.1. Defaults to the newest Tuist serves."
        },
        "max_sessions" => %{
          "type" => "integer",
          "minimum" => 1,
          "maximum" => 100,
          "description" => "The most Devin sessions that run at once. Defaults to 10."
        }
      },
      "required" => ["account_handle", "api_token"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.DevinIntegrationTools.integration_schema()

  alias Tuist.MCP.Components.Tools.DevinIntegrationTools
  alias Tuist.MCP.Formatter
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Sandboxes.DevinIntegrations

  @impl EMCP.Tool
  def description,
    do:
      "Connect Devin to an account so Devin sessions run in Tuist sandboxes, like Settings → Integrations → Devin. " <>
        "Tuist checks the token with Devin, creates the tuist-linux and tuist-macos outposts in its Devin " <>
        "organization when they are missing, and starts serving their sessions; Devin users then pick one as the " <>
        "session's machine. Only a Devin administrator can create the token, in Devin's Settings → Service users, " <>
        "so ask the user for it: it is a secret, so only pass one the user explicitly provided. Connecting again " <>
        "replaces the token and settings. Never returns the token. Requires account administrator permission."

  def execute(conn, arguments) do
    params = Map.take(arguments, ["api_token", "xcode_version", "max_sessions"])

    with {:ok, account} <- DevinIntegrationTools.authorize_account(arguments, conn.assigns),
         {:ok, integration} <-
           DevinIntegrations.connect(account.id, MCPTool.authenticated_subject(conn.assigns), params) do
      {:ok, DevinIntegrationTools.serialize(integration)}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, reason} -> {:error, error_message(reason)}
    end
  end

  defp error_message(:invalid_token), do: "api_token must be a Devin service user token (cog_...)."
  defp error_message(:unauthorized), do: "Devin refused the service user's token."

  defp error_message(reason) when reason in [:forbidden, :disabled],
    do: "You don't have permission to connect Devin to this account."

  defp error_message({:unserved_xcode_version, version}), do: "Tuist doesn't serve Xcode #{version}."

  defp error_message(:different_devin_account),
    do: "The token belongs to another Devin organization. Disconnect Devin first, then connect the new one."

  defp error_message(%Ecto.Changeset{} = changeset), do: Formatter.changeset_errors(changeset)

  defp error_message(_reason), do: "Could not reach Devin. Try again."
end

defmodule Tuist.MCP.Components.Tools.DisconnectDevin do
  @moduledoc """
  Disconnect Devin from an account.
  """

  use Tuist.MCP.Tool,
    name: "disconnect_devin",
    title: "Disconnect Devin",
    read_only_hint: false,
    destructive_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.DevinIntegrationTools.account_handle_property()
      },
      "required" => ["account_handle"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.DevinIntegrationTools.optional_integration_schema()

  alias Tuist.MCP.Components.Tools.DevinIntegrationTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Sandboxes.DevinIntegrations

  @impl EMCP.Tool
  def description,
    do:
      "Disconnect Devin from an account: Tuist forgets the token and stops serving the outposts, and running Devin " <>
        "sessions lose their sandboxes, which Tuist deletes. The outposts stay in Devin until someone deletes them " <>
        "there. Confirm with the user first. `integration` is null when Devin was never connected. " <>
        "Requires account administrator permission."

  def execute(conn, arguments) do
    with {:ok, account} <- DevinIntegrationTools.authorize_account(arguments, conn.assigns),
         {:ok, integration} <- DevinIntegrations.disconnect(account.id, MCPTool.authenticated_subject(conn.assigns)) do
      {:ok, %{integration: DevinIntegrationTools.serialize(integration)}}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, reason} when reason in [:forbidden, :not_found] -> {:error, "You don't have permission to do this."}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end
end
