defmodule Tuist.MCP.Components.Tools.VaultTools do
  @moduledoc "What the vault tools share (`Tuist.Secrets`)."

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Environment
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Secrets
  alias Tuist.Secrets.Connection
  alias Tuist.Secrets.Event

  @properties %{
    "account_handle" => %{"type" => "string", "description" => "The account handle (organization or user)."},
    "vault" => %{"type" => "string", "description" => "The vault's name."},
    "name" => %{"type" => "string", "description" => "The secret's name, an environment variable name."},
    "feature" => %{"type" => "string", "enum" => Connection.features()},
    "project" => %{
      "type" => "string",
      "description" =>
        "For remote_builds: the handle of the project whose remote builds receive the vault's secrets, or * for all."
    },
    "repository" => %{
      "type" => "string",
      "description" =>
        "For workflows: the owner/name of the GitHub repository whose workflows receive the vault's secrets."
    }
  }

  @doc "The schema of a connection's target, which depends on its feature."
  def targets, do: Map.take(@properties, ["project", "repository"])

  @doc "A schema that requires the account's handle and these properties, and takes the `optional` ones."
  def input_schema(required \\ [], optional \\ %{}) do
    required = ["account_handle" | required]

    %{
      "type" => "object",
      "properties" => @properties |> Map.take(required) |> Map.merge(optional),
      "required" => required,
      "additionalProperties" => false
    }
  end

  def output_schema(properties) do
    %{
      "type" => "object",
      "properties" => properties,
      "required" => Map.keys(properties),
      "additionalProperties" => false
    }
  end

  def vault_schema do
    output_schema(%{
      "name" => %{"type" => "string"},
      "connections" =>
        output_schema(%{
          "remote_builds" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "description" => "The projects whose remote builds receive the secrets. * stands for all."
          },
          "workflows" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "description" =>
              "The GitHub repositories whose workflows receive the secrets, when a push to the default branch starts them."
          }
        }),
      "secrets" => %{
        "type" => "array",
        "items" =>
          output_schema(%{
            "name" => %{"type" => "string"},
            "last_used_at" => %{"type" => ["string", "null"], "description" => "When a job last received it."},
            "updated_at" => %{"type" => "string"}
          })
      }
    })
  end

  def vault_output, do: output_schema(%{"vault" => vault_schema()})

  def event_schema do
    text = %{"type" => ["string", "null"]}

    output_schema(%{
      "id" => %{"type" => "integer"},
      "type" => %{"type" => "string", "enum" => Event.types()},
      "vault_name" => %{"type" => "string"},
      "secret_name" => text,
      "source" => text,
      "user" => text,
      "token_name" => text,
      "feature" => text,
      "repository" => text,
      "project" => text,
      "workflow_job_id" => %{"type" => ["integer", "null"]},
      "commit_sha" => text,
      "inserted_at" => %{"type" => "string"}
    })
  end

  @doc "The account, for a subject who may `:read` or `:update` its secrets, as the API requires."
  def authorize(arguments, assigns, action) do
    with {:ok, account} <- MCPTool.resolve_and_authorize_account(arguments, assigns, action, :secrets) do
      if Environment.runners_available?(),
        do: {:ok, account},
        else: {:error, "Runners are not enabled for this account."}
    end
  end

  @doc "Runs `fun`, a change of `Tuist.Secrets`, with the account and who the log names for it."
  def change(conn, arguments, fun) do
    with {:ok, account} <- authorize(arguments, conn.assigns, :update) do
      case fun.(account, actor(conn.assigns)) do
        {:ok, vault} -> {:ok, vault}
        {:error, reason} -> {:error, Secrets.error_message(reason)}
      end
    end
  end

  @doc "As `change/3`, for a change of the vault the arguments name, which it returns."
  def change_vault(conn, %{"vault" => name} = arguments, fun) do
    result =
      change(conn, arguments, fn account, actor ->
        with {:ok, vault} <- Secrets.get_vault_by_name(account, name), do: fun.(vault, actor)
      end)

    with {:ok, vault} <- result, do: {:ok, %{vault: Secrets.serialize(vault)}}
  end

  # Claimed agents can have a user alongside the credential that authenticated.
  defp actor(%{current_subject: %AuthenticatedAccount{} = subject, current_user: %User{} = user}),
    do: Secrets.actor(%{subject | issued_by: subject.issued_by || user}, :mcp)

  defp actor(assigns), do: assigns |> MCPTool.authenticated_subject() |> Secrets.actor(:mcp)
end

defmodule Tuist.MCP.Components.Tools.ListVaults do
  @moduledoc "List an account's vaults, without the values of their secrets."

  use Tuist.MCP.Tool,
    name: "list_vaults",
    title: "List Vaults",
    read_only_hint: true,
    schema: Tuist.MCP.Components.Tools.VaultTools.input_schema(),
    output_schema:
      Tuist.MCP.Components.Tools.VaultTools.output_schema(%{
        "vaults" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.VaultTools.vault_schema()}
      })

  alias Tuist.MCP.Components.Tools.VaultTools
  alias Tuist.Secrets

  @impl EMCP.Tool
  def description,
    do:
      "List an account's vaults: the names of the secrets in each, and what it is connected to and so receives them. Only remote builds started by someone signed in who can manage the account's secrets receive any, never those of agents or tokens. Values are never returned."

  def execute(conn, arguments) do
    with {:ok, account} <- VaultTools.authorize(arguments, conn.assigns, :read) do
      {:ok, %{vaults: account |> Secrets.list_vaults() |> Enum.map(&Secrets.serialize/1)}}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListVaultEvents do
  @moduledoc "List the changes, deliveries and refusals of an account's vaults."

  use Tuist.MCP.Tool,
    name: "list_vault_events",
    title: "List Vault Events",
    read_only_hint: true,
    schema:
      Tuist.MCP.Components.Tools.VaultTools.input_schema([], %{
        "vault" => %{"type" => "string", "description" => "Only this vault's entries, also once it is deleted."},
        "secret_name" => %{
          "type" => "string",
          "description" => "Only entries of secrets with this name, also once they are deleted."
        },
        "type" => %{"type" => "string", "enum" => Tuist.Secrets.Event.types()},
        "page_size" => %{"type" => "integer", "minimum" => 1, "maximum" => 100, "description" => "20 by default."},
        "after" => %{
          "type" => "integer",
          "minimum" => 1,
          "maximum" => 9_223_372_036_854_775_807,
          "description" => "The next_cursor of the previous page."
        }
      }),
    output_schema:
      Tuist.MCP.Components.Tools.VaultTools.output_schema(%{
        "events" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.VaultTools.event_schema()},
        "next_cursor" => %{"type" => ["integer", "null"]}
      })

  alias Tuist.MCP.Components.Tools.VaultTools
  alias Tuist.Secrets

  @impl EMCP.Tool
  def description,
    do:
      "List what happened to an account's vaults, newest first: who changed them, which jobs received a secret (delivered), and which were of a connected project but not started by someone signed in who can manage secrets (refused). Values are never recorded."

  def execute(conn, arguments) do
    with {:ok, account} <- VaultTools.authorize(arguments, conn.assigns, :read) do
      {events, cursor} =
        Secrets.list_events(account,
          vault_name: arguments["vault"],
          secret_name: arguments["secret_name"],
          type: arguments["type"],
          page_size: arguments["page_size"],
          after: arguments["after"]
        )

      {:ok, %{events: Enum.map(events, &Secrets.serialize_event/1), next_cursor: cursor}}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.CreateVault do
  @moduledoc "Create an empty vault."

  use Tuist.MCP.Tool,
    name: "create_vault",
    title: "Create Vault",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.MCP.Components.Tools.VaultTools.input_schema(["vault"]),
    output_schema: Tuist.MCP.Components.Tools.VaultTools.vault_output()

  alias Tuist.MCP.Components.Tools.VaultTools
  alias Tuist.Secrets

  @impl EMCP.Tool
  def description,
    do:
      "Create an empty vault in an account. Its name takes letters, digits, hyphens and underscores. The user adds its secrets and connects it to projects, on the dashboard under Settings > Vaults or with `tuist secret`. Agents can't."

  def execute(conn, %{"vault" => name} = arguments) do
    with {:ok, vault} <- VaultTools.change(conn, arguments, &Secrets.create_vault(&1, name, &2)),
         do: {:ok, %{vault: Secrets.serialize(vault)}}
  end
end

defmodule Tuist.MCP.Components.Tools.DeleteVault do
  @moduledoc "Delete a vault with its secrets."

  use Tuist.MCP.Tool,
    name: "delete_vault",
    title: "Delete Vault",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.MCP.Components.Tools.VaultTools.input_schema(["vault"]),
    output_schema: Tuist.MCP.Components.Tools.VaultTools.output_schema(%{"deleted" => %{"type" => "boolean"}})

  alias Tuist.MCP.Components.Tools.VaultTools
  alias Tuist.Secrets

  @impl EMCP.Tool
  def description,
    do:
      "Delete a vault with all of its secrets and connections. Jobs that need them fail afterwards. Its log stays. Ask the user first."

  def execute(conn, arguments) do
    delete = fn account, actor ->
      with {:ok, vault} <- Secrets.get_vault_by_name(account, arguments["vault"]), do: Secrets.delete_vault(vault, actor)
    end

    with {:ok, _vault} <- VaultTools.change(conn, arguments, delete), do: {:ok, %{deleted: true}}
  end
end

defmodule Tuist.MCP.Components.Tools.DisconnectVault do
  @moduledoc "Take a connection from a vault."

  use Tuist.MCP.Tool,
    name: "disconnect_vault",
    title: "Disconnect Vault",
    read_only_hint: false,
    destructive_hint: true,
    schema:
      Tuist.MCP.Components.Tools.VaultTools.input_schema(
        ["vault", "feature"],
        Tuist.MCP.Components.Tools.VaultTools.targets()
      ),
    output_schema: Tuist.MCP.Components.Tools.VaultTools.vault_output()

  alias Tuist.MCP.Components.Tools.VaultTools
  alias Tuist.Secrets

  @impl EMCP.Tool
  def description,
    do:
      "Take a connection from a vault, named as list_vaults returns it. Pass `project` for remote_builds and `repository` for workflows. Its jobs stop receiving the secrets, and fail if they need them. While the vault is connected to *, every project's builds still receive them. Only the user can connect it again."

  def execute(conn, %{"feature" => feature} = arguments) do
    target = arguments[if(feature == "workflows", do: "repository", else: "project")]
    VaultTools.change_vault(conn, arguments, &Secrets.disconnect(&1, feature, target, &2))
  end
end

defmodule Tuist.MCP.Components.Tools.SetSecret do
  @moduledoc "Change the value of a vault's secret."

  use Tuist.MCP.Tool,
    name: "set_secret",
    title: "Set Secret",
    read_only_hint: false,
    destructive_hint: true,
    schema:
      (
        schema = Tuist.MCP.Components.Tools.VaultTools.input_schema(["vault", "name"])

        value = %{
          "type" => "string",
          "minLength" => 1,
          "maxLength" => 32_768,
          "description" =>
            "The value. It stays in this conversation, so prefer to have the user set it on the dashboard or with `tuist secret set`."
        }

        schema |> put_in(["properties", "value"], value) |> update_in(["required"], &(&1 ++ ["value"]))
      ),
    output_schema: Tuist.MCP.Components.Tools.VaultTools.vault_output()

  alias Tuist.MCP.Components.Tools.VaultTools
  alias Tuist.Secrets

  @impl EMCP.Tool
  def description,
    do:
      "Change the value of a secret a vault already has. Everything the vault is connected to receives the new one. Only the user can add a secret, on the dashboard under Settings > Vaults or with `tuist secret set`."

  def execute(conn, %{"name" => name, "value" => value} = arguments),
    do: VaultTools.change_vault(conn, arguments, &Secrets.put_secret(&1, name, value, &2))
end

defmodule Tuist.MCP.Components.Tools.DeleteSecret do
  @moduledoc "Delete a secret from a vault."

  use Tuist.MCP.Tool,
    name: "delete_secret",
    title: "Delete Secret",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.MCP.Components.Tools.VaultTools.input_schema(["vault", "name"]),
    output_schema: Tuist.MCP.Components.Tools.VaultTools.vault_output()

  alias Tuist.MCP.Components.Tools.VaultTools
  alias Tuist.Secrets

  @impl EMCP.Tool
  def description, do: "Delete a secret from a vault. Remote builds that need it fail afterwards. Its log stays."

  def execute(conn, %{"name" => name} = arguments),
    do: VaultTools.change_vault(conn, arguments, &Secrets.delete_secret(&1, name, &2))
end
