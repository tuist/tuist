defmodule TuistWeb.API.AuditLogController do
  @moduledoc "Who changed an account's settings (`Tuist.Accounts.Audit`)."
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts.Audit
  alias TuistWeb.API.Authorization.AuthorizationPlug
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.Error

  plug(TuistWeb.Plugs.LoaderPlug)

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug(AuthorizationPlug, {:account, :audit_log, :read})

  tags ["Audit log"]

  # No enums, so that a client keeps reading the log when it gains an entry.
  @event %Schema{
    title: "AuditEvent",
    type: :object,
    properties: %{
      id: %Schema{type: :integer},
      action: %Schema{
        type: :string,
        description: "What happened: #{Enum.map_join(Audit.actions(), ", ", &"`#{&1}`")}. More may be added."
      },
      resource_type: %Schema{
        type: :string,
        description: "What it happened to: #{Enum.map_join(Audit.resource_types(), ", ", &"`#{&1}`")}. More may be added."
      },
      resource_id: %Schema{type: :string},
      resource_name: %Schema{type: :string, nullable: true, description: "What the resource was called at the time."},
      vault_name: %Schema{type: :string, nullable: true, description: "The vault, for vaults and their secrets."},
      project: %Schema{
        type: :string,
        nullable: true,
        description: "The project a vault was connected to or disconnected from, or `*` for all of them."
      },
      actor_type: %Schema{
        type: :string,
        description:
          "Who did it: `user`, `account_token`, `project_token`, `connected_app` (an app a user connected), `agent`, `system` (Tuist itself) or `unknown`. More may be added."
      },
      actor_name: %Schema{
        type: :string,
        nullable: true,
        description:
          "The user's handle, the token's name or the project's handle. For an app or agent without a token of its own, the user who connected it. Null when Tuist can't name it, for example once it is deleted."
      },
      inserted_at: %Schema{type: :string, format: :"date-time"}
    },
    required: [:id, :action, :resource_type, :resource_id, :actor_type, :inserted_at]
  }

  operation(:index,
    summary: "List who changed the account's settings.",
    description:
      "The account's audit log, newest first: who changed its vaults, webhooks, workload trust policies, images and Amp connections. It never holds a secret's value. The jobs that received a secret are in the vaults' own log. Tokens need the `account:audit_log:read` scope and access to all projects.",
    operation_id: "listAuditEvents",
    parameters: [
      account_handle: [in: :path, type: :string, required: true, description: "The handle of the account."],
      action: [
        in: :query,
        schema: %Schema{type: :string, enum: Audit.actions()},
        description: "Only events with this action."
      ],
      resource_type: [
        in: :query,
        schema: %Schema{type: :string, enum: Audit.resource_types()},
        description: "Only events of this kind of resource."
      ],
      page_size: [in: :query, schema: %Schema{type: :integer, minimum: 1, maximum: 100, default: 20}],
      after: [
        in: :query,
        schema: %Schema{type: :integer, minimum: 1, maximum: 9_223_372_036_854_775_807},
        description: "The `next_cursor` of the previous page."
      ]
    ],
    responses: %{
      ok:
        {"Events", "application/json",
         %Schema{
           title: "AuditEvents",
           type: :object,
           properties: %{
             events: %Schema{type: :array, items: @event},
             next_cursor: %Schema{type: :integer, nullable: true, description: "Null on the last page."}
           },
           required: [:events, :next_cursor]
         }},
      bad_request: {"The request is invalid", "application/json", Error},
      forbidden: {"Forbidden", "application/json", Error},
      not_found: {"No such account", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def index(%{assigns: %{selected_account: account}} = conn, params) do
    conditions = for name <- [:action, :resource_type], value = params[name], do: {name, :==, value}

    {events, cursor} =
      Audit.list_page(account, page_size: params[:page_size], after: params[:after], conditions: conditions)

    json(conn, %{events: Audit.serialize(events), next_cursor: cursor})
  end
end
