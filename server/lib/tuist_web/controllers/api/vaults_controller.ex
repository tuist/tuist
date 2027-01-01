defmodule TuistWeb.API.VaultsController do
  @moduledoc """
  An account's vaults (`Tuist.Secrets`): their secrets, what receives them, and
  their log. Values are never returned.
  """
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Environment
  alias Tuist.Secrets
  alias Tuist.Secrets.Connection
  alias Tuist.Secrets.Event
  alias TuistWeb.API.Authorization.AuthorizationPlug
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.Authentication
  alias TuistWeb.Headers

  plug(TuistWeb.Plugs.LoaderPlug)

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug(AuthorizationPlug, {:account, :secrets, :read} when action in [:index, :events])

  plug(
    AuthorizationPlug,
    {:account, :secrets, :update}
    when action in [:create, :delete, :connect, :disconnect, :put_secret, :delete_secret]
  )

  plug(:require_runners)
  plug(:load_vault when action in [:delete, :connect, :disconnect, :put_secret, :delete_secret])

  tags ["Vaults"]

  @account_parameters [
    account_handle: [in: :path, type: :string, required: true, description: "The handle of the account."]
  ]

  @vault_parameters @account_parameters ++
                      [vault_name: [in: :path, type: :string, required: true, description: "The vault's name."]]

  @secret_parameters @vault_parameters ++
                       [
                         secret_name: [
                           in: :path,
                           type: :string,
                           required: true,
                           description: "The secret's name, which is the environment variable jobs see."
                         ]
                       ]

  @feature %Schema{type: :string, enum: Connection.features(), description: "The feature whose jobs receive the secrets."}
  @project %Schema{
    type: :string,
    description:
      "For `remote_builds`, which require it: the handle of the project whose remote builds receive the secrets, or `*` for all of them."
  }
  @repository %Schema{
    type: :string,
    description:
      "For `workflows`, which require it: the `owner/name` of the GitHub repository whose workflows receive the secrets."
  }

  @vault %Schema{
    title: "Vault",
    type: :object,
    properties: %{
      name: %Schema{type: :string},
      secrets: %Schema{
        type: :array,
        items: %Schema{
          title: "VaultSecret",
          type: :object,
          properties: %{
            name: %Schema{type: :string},
            last_used_at: %Schema{
              type: :string,
              format: :"date-time",
              nullable: true,
              description: "When a job last received it."
            },
            updated_at: %Schema{type: :string, format: :"date-time"}
          },
          required: [:name, :last_used_at, :updated_at]
        }
      },
      connections: %Schema{
        title: "VaultConnections",
        type: :object,
        description:
          "What can receive the vault's secrets, with a key for each feature. Without any, nothing does. More features may be added.",
        properties: %{
          remote_builds: %Schema{
            type: :array,
            items: %Schema{type: :string},
            description: "The handles of the projects whose remote builds receive them. `*` stands for all projects."
          },
          workflows: %Schema{
            type: :array,
            items: %Schema{type: :string},
            description: "The GitHub repositories whose workflows receive them, as `owner/name`."
          }
        }
      }
    },
    required: [:name, :secrets, :connections]
  }

  # No enums, so that a client keeps reading the log when it gains an entry.
  @event %Schema{
    title: "VaultEvent",
    type: :object,
    properties: %{
      id: %Schema{type: :integer},
      type: %Schema{
        type: :string,
        description:
          "What happened: #{Enum.map_join(Event.types(), ", ", &"`#{&1}`")}. `delivered` names a job that received the secret. `refused` is a remote build of a project the vault is connected to that nobody who can manage the secrets started while signed in."
      },
      vault_name: %Schema{type: :string},
      secret_name: %Schema{type: :string, nullable: true},
      source: %Schema{
        type: :string,
        nullable: true,
        description: "For a change, where it came from: `dashboard`, `cli`, `api`, `mcp` or `system`."
      },
      user: %Schema{
        type: :string,
        nullable: true,
        description: "The handle of the user who made the change or started the job."
      },
      token_name: %Schema{
        type: :string,
        nullable: true,
        description: "The account token that made the change or started the job."
      },
      feature: %Schema{type: :string, nullable: true},
      repository: %Schema{type: :string, nullable: true},
      project: %Schema{type: :string, nullable: true},
      workflow_job_id: %Schema{type: :integer, nullable: true, description: "The runner job."},
      commit_sha: %Schema{type: :string, nullable: true},
      inserted_at: %Schema{type: :string, format: :"date-time"}
    },
    required: [:id, :type, :vault_name, :inserted_at]
  }

  @errors %{
    bad_request: {"The request is invalid", "application/json", Error},
    forbidden: {"Forbidden", "application/json", Error},
    not_found: {"No such vault or secret, or runners are not enabled", "application/json", Error},
    too_many_requests: Responses.authorization_throttled()
  }

  @change_responses Map.merge(@errors, %{
                      ok: {"The vault", "application/json", @vault},
                      unprocessable_entity: {"The change is invalid", "application/json", Error}
                    })

  operation(:index,
    summary: "List the account's vaults.",
    description:
      "The account's vaults, with the names of their secrets and what receives them. Values are never returned. Tokens need the `account:secrets:read` scope.",
    operation_id: "listVaults",
    parameters: @account_parameters,
    responses:
      Map.put(
        @errors,
        :ok,
        {"Vaults", "application/json",
         %Schema{
           title: "Vaults",
           type: :object,
           properties: %{vaults: %Schema{type: :array, items: @vault}},
           required: [:vaults]
         }}
      )
  )

  def index(%{assigns: %{selected_account: account}} = conn, _params),
    do: json(conn, %{vaults: account |> Secrets.list_vaults() |> Enum.map(&Secrets.serialize/1)})

  operation(:create,
    summary: "Create a vault.",
    description:
      "Creates an empty vault. Nothing receives its secrets until it is connected. Tokens need the `account:secrets:write` scope.",
    operation_id: "createVault",
    parameters: @account_parameters,
    request_body:
      {"Vault", "application/json",
       %Schema{
         title: "CreateVault",
         type: :object,
         properties: %{
           name: %Schema{
             type: :string,
             minLength: 1,
             maxLength: 64,
             description: "Letters, digits, hyphens and underscores, starting with a letter or digit."
           }
         },
         required: [:name]
       }},
    responses: @change_responses
  )

  def create(%{assigns: %{selected_account: account}, body_params: %{name: name}} = conn, _params),
    do: account |> Secrets.create_vault(name, actor(conn)) |> respond(conn)

  operation(:delete,
    summary: "Delete a vault.",
    description:
      "Deletes the vault with its secrets and connections. Its log stays. Tokens need the `account:secrets:write` scope.",
    operation_id: "deleteVault",
    parameters: @vault_parameters,
    responses: Map.put(@errors, :no_content, "The vault was deleted")
  )

  def delete(%{assigns: %{vault: vault}} = conn, _params) do
    case Secrets.delete_vault(vault, actor(conn)) do
      {:ok, _vault} -> send_resp(conn, :no_content, "")
      error -> respond(error, conn)
    end
  end

  operation(:connect,
    summary: "Connect a vault.",
    description:
      "Lets a project's remote builds, or a repository's workflows, receive the vault's secrets, now and as they change. Only remote builds started by someone signed in who can manage the account's secrets receive them, and only workflows that a push to the default branch starts. Only someone signed in can connect a vault, not an account token.",
    operation_id: "connectVault",
    parameters: @vault_parameters,
    request_body:
      {"Connection", "application/json",
       %Schema{
         title: "ConnectVault",
         type: :object,
         properties: %{feature: @feature, project: @project, repository: @repository},
         required: [:feature]
       }},
    responses: @change_responses
  )

  def connect(%{assigns: %{vault: vault}, body_params: %{feature: feature} = params} = conn, _params),
    do: vault |> Secrets.connect(feature, target(params), actor(conn)) |> respond(conn)

  defp target(%{feature: "workflows"} = params), do: params[:repository]
  defp target(params), do: params[:project]

  operation(:disconnect,
    summary: "Disconnect a vault.",
    description:
      "Takes a connection from the vault. One it doesn't have is refused. While the vault is connected to `*`, every project still receives its secrets. Tokens need the `account:secrets:write` scope.",
    operation_id: "disconnectVault",
    parameters:
      @vault_parameters ++
        [
          feature: [in: :query, required: true, schema: @feature],
          project: [in: :query, required: false, schema: @project],
          repository: [in: :query, required: false, schema: @repository]
        ],
    responses: @change_responses
  )

  def disconnect(%{assigns: %{vault: vault}} = conn, %{feature: feature} = params),
    do: vault |> Secrets.disconnect(feature, target(params), actor(conn)) |> respond(conn)

  operation(:put_secret,
    summary: "Create or change a secret.",
    description:
      "Stores an encrypted value in the vault. Jobs that receive it see it as an environment variable, masked in their logs. Tokens need the `account:secrets:write` scope and can only change the value of a secret that exists. Only someone signed in can create one.",
    operation_id: "putVaultSecret",
    parameters: @secret_parameters,
    request_body:
      {"Secret", "application/json",
       %Schema{
         title: "PutVaultSecret",
         type: :object,
         properties: %{value: %Schema{type: :string, minLength: 1, maxLength: 32_768}},
         required: [:value]
       }},
    responses: @change_responses
  )

  def put_secret(%{assigns: %{vault: vault}, body_params: %{value: value}} = conn, %{secret_name: name}),
    do: vault |> Secrets.put_secret(name, value, actor(conn)) |> respond(conn)

  operation(:delete_secret,
    summary: "Delete a secret.",
    description: "Deletes the vault's secret. Its log stays. Tokens need the `account:secrets:write` scope.",
    operation_id: "deleteVaultSecret",
    parameters: @secret_parameters,
    responses: @change_responses
  )

  def delete_secret(%{assigns: %{vault: vault}} = conn, %{secret_name: name}),
    do: vault |> Secrets.delete_secret(name, actor(conn)) |> respond(conn)

  operation(:events,
    summary: "List what happened to the account's vaults.",
    description:
      "The log of the account's vaults, newest first: every change, and every job that received a secret or was refused one. It never holds a value. Tokens need the `account:secrets:read` scope.",
    operation_id: "listVaultEvents",
    parameters:
      @account_parameters ++
        [
          vault_name: [in: :query, type: :string, description: "Only this vault's entries, also once it is deleted."],
          secret_name: [
            in: :query,
            type: :string,
            description: "Only entries of secrets with this name, also once they are deleted."
          ],
          type: [
            in: :query,
            schema: %Schema{type: :string, enum: Event.types()},
            description: "Only entries of this type."
          ],
          page_size: [in: :query, schema: %Schema{type: :integer, minimum: 1, maximum: 100, default: 20}],
          after: [
            in: :query,
            schema: %Schema{type: :integer, minimum: 1, maximum: 9_223_372_036_854_775_807},
            description: "The `next_cursor` of the previous page."
          ]
        ],
    responses:
      Map.put(
        @errors,
        :ok,
        {"Entries", "application/json",
         %Schema{
           title: "VaultEvents",
           type: :object,
           properties: %{
             events: %Schema{type: :array, items: @event},
             next_cursor: %Schema{type: :integer, nullable: true, description: "Null on the last page."}
           },
           required: [:events, :next_cursor]
         }}
      )
  )

  def events(%{assigns: %{selected_account: account}} = conn, params) do
    opts = params |> Map.take([:vault_name, :secret_name, :type, :page_size, :after]) |> Map.to_list()
    {events, cursor} = Secrets.list_events(account, opts)
    json(conn, %{events: Enum.map(events, &Secrets.serialize_event/1), next_cursor: cursor})
  end

  defp respond({:ok, vault}, conn), do: json(conn, Secrets.serialize(vault))

  defp respond({:error, reason}, conn) do
    status =
      cond do
        reason in [:vault_not_found, :secret_not_found] -> :not_found
        reason == :sign_in_required -> :forbidden
        true -> :unprocessable_entity
      end

    conn |> put_status(status) |> json(%{message: Secrets.error_message(reason)})
  end

  # The CLI sends its version, which other clients could also claim.
  defp actor(conn) do
    source = if Headers.get_cli_version_string(conn), do: :cli, else: :api
    conn |> Authentication.authenticated_subject() |> Secrets.actor(source)
  end

  defp load_vault(%{assigns: %{selected_account: account}, path_params: %{"vault_name" => name}} = conn, _opts) do
    case Secrets.get_vault_by_name(account, name) do
      {:ok, vault} -> assign(conn, :vault, vault)
      error -> error |> respond(conn) |> halt()
    end
  end

  defp require_runners(conn, _opts) do
    if Environment.runners_available?(),
      do: conn,
      else: conn |> put_status(:not_found) |> json(%{message: "Runners are not enabled for this account."}) |> halt()
  end
end
