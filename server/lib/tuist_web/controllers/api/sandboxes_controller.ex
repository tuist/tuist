defmodule TuistWeb.API.SandboxesController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Anthropic.Federation
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.DevinIntegrations
  alias Tuist.Sandboxes.Files
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Schemas, as: SandboxSchemas
  alias Tuist.Sandboxes.Simulators
  alias Tuist.Sandboxes.Uploads
  alias TuistWeb.API.Authorization.AuthorizationPlug
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.SandboxError, as: Error
  alias TuistWeb.BodyDiskLimiter
  alias TuistWeb.Plugs.RequireSandboxesPlug
  alias TuistWeb.RemoteIp

  require Logger

  plug(TuistWeb.Plugs.LoaderPlug)

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  # A cloud simulator's device actions run fixed scripts on its Mac, so they
  # need the same guest access as `exec` there (`require_simulator_guest_access/2`).
  @simulator_actions [
    :simulator_input,
    :simulator_ui,
    :simulator_screenshot,
    :simulator_launch,
    :simulator_open_url,
    :simulator_install,
    :simulator_upload,
    :simulator_logs,
    :simulator_crashes,
    :simulator_crash,
    :simulator_network_requests,
    :simulator_network_request,
    :update_simulator_network,
    :clear_simulator_network,
    :export_simulator_network_har,
    :simulator_view,
    :start_simulator_recording,
    :stop_simulator_recording,
    :set_simulator_location,
    :push_simulator_notification,
    :show_simulator_settings,
    :update_simulator_settings,
    :set_simulator_status_bar,
    :get_simulator_clipboard,
    :set_simulator_clipboard,
    :set_simulator_privacy,
    :list_simulator_apps
  ]

  # Open to accounts with `:cloud_simulators` and no sandboxes flag.
  @simulator_endpoints [:index_simulators, :create_simulator, :delete_simulator | @simulator_actions]

  # Members, and account tokens with `account:sandboxes:write`, use and
  # manage every sandbox in the account (`:sandboxes_write`). Agent
  # environments, which hold Anthropic credentials, and Orb dispatch stay
  # admin-only, and so does reaching inside a sandbox that serves an
  # integration (`require_guest_access/2`).
  @member_actions [
    :index,
    :analytics,
    :usage,
    :show_settings,
    :create,
    :show,
    :exec,
    :connect_port,
    :tunnel_port,
    :listen_port,
    :start_command,
    :index_commands,
    :show_command,
    :stream_command_logs,
    :write_command_stdin,
    :cancel_command,
    :create_upload,
    :write_file,
    :read_file,
    :pause,
    :resume,
    :extend,
    :view,
    :update_egress,
    :open_egress,
    :egress_log,
    :list_egress_policies,
    :show_egress_policy,
    :delete,
    :archive,
    :list_snapshots,
    :show_snapshot,
    :create_snapshot,
    :delete_snapshot,
    :create_prebuild,
    :index_simulators,
    :create_simulator,
    :delete_simulator
    | @simulator_actions
  ]

  # The actions that run code in the guest, read what ran there or hand it
  # files. A snapshot copies everything the guest holds, its egress policy
  # keeps what it holds in, and its egress log is what ran there reached.
  @guest_actions [
    :create_snapshot,
    :update_egress,
    :open_egress,
    :egress_log,
    :view,
    :exec,
    :connect_port,
    :tunnel_port,
    :listen_port,
    :start_command,
    :index_commands,
    :show_command,
    :stream_command_logs,
    :write_command_stdin,
    :cancel_command,
    :create_upload,
    :write_file,
    :read_file
  ]

  plug AuthorizationPlug, {:account, :sandboxes, :write} when action in @member_actions
  plug AuthorizationPlug, {:account, :account, :sandbox_settings_update} when action not in @member_actions
  plug RequireSandboxesPlug when action not in @simulator_endpoints
  plug RequireSandboxesPlug, :simulators when action in @simulator_endpoints
  plug :require_guest_access when action in @guest_actions
  plug :require_simulator_guest_access when action in @simulator_actions

  # `:not_connected` is the Orb's node away (its daemon restarting): the
  # resume never reached it, so the spawn is safe to retry, as on the
  # managed endpoint (`TuistWeb.AmpOrbsController`).
  @orb_admission_refusals [
    :no_capacity,
    :not_connected,
    :sandbox_concurrency_limit,
    :sandbox_macos_concurrency_limit,
    :sandbox_member_concurrency_limit,
    :sandbox_account_busy,
    :server_draining,
    :locked
  ]

  @agent_environment_schema %Schema{
    title: "SandboxAgentEnvironment",
    description:
      "A self-hosted agent environment served by the account's sandboxes: a Claude Managed Agents environment, a Claude Code cloud environment, or a Gemini Managed Agents environment.",
    type: :object,
    properties: %{
      id: %Schema{type: :integer},
      kind: %Schema{
        type: :string,
        description: "The environment kind: `managed_agents`, `claude_code`, or `gemini_managed_agents`.",
        default: "managed_agents"
      },
      environment_id: %Schema{
        type: :string,
        description: "The provider's environment identifier."
      },
      anthropic_environment_id: %Schema{type: :string},
      name: %Schema{type: :string, nullable: true},
      platform: %Schema{type: :string, enum: ["linux", "darwin"], default: "linux"},
      template: %Schema{type: :string},
      xcode_version: %Schema{
        type: :string,
        nullable: true,
        description: "The Xcode a macOS environment's sandboxes boot; null is the default Xcode."
      },
      account_image_id: %Schema{
        type: :string,
        format: :uuid,
        nullable: true,
        description:
          "The account image a Linux environment's sessions boot instead of the default template: one of the account's converted images, whose sandbox template `template` then names. null boots the default template. The image keeps its artifact while an environment selects it, and cannot be deleted. Sessions that already have a sandbox keep theirs."
      },
      egress_policy_id: %Schema{
        type: :string,
        format: :uuid,
        nullable: true,
        description:
          "The egress policy the Linux sandboxes of new sessions get, on top of the hosts the agent needs. null is the account's default policy, if any."
      },
      vcpus: %Schema{type: :integer},
      memory_mb: %Schema{type: :integer},
      workspace_gb: %Schema{type: :integer},
      max_idle_seconds: %Schema{type: :integer},
      pause_grace_seconds: %Schema{type: :integer},
      enabled: %Schema{type: :boolean},
      has_api_key: %Schema{
        type: :boolean,
        description:
          "Whether an Anthropic API key is stored. Tuist starts agent sessions with it unless the federation ids are set."
      },
      anthropic_organization_id: %Schema{type: :string, nullable: true},
      anthropic_workspace_id: %Schema{type: :string, nullable: true},
      anthropic_service_account_id: %Schema{type: :string, nullable: true},
      anthropic_federation_rule_id: %Schema{type: :string, nullable: true},
      federation_issuer_url: %Schema{
        type: :string,
        description:
          "The account's OpenID Connect issuer to register as a Custom OIDC federation issuer in the Claude Console."
      },
      federation_subject: %Schema{
        type: :string,
        description: "The sub claim of the tokens Tuist signs for this environment."
      },
      anthropic_agent_id: %Schema{
        type: :string,
        nullable: true,
        description: "The Anthropic agent Tuist created for this environment's model and system prompt."
      },
      agent_model: %Schema{type: :string},
      agent_system_prompt: %Schema{type: :string, nullable: true},
      setup_script: %Schema{type: :string, nullable: true},
      macos_setup_script: %Schema{type: :string, nullable: true},
      inserted_at: %Schema{type: :string, format: "date-time"},
      updated_at: %Schema{type: :string, format: "date-time"}
    },
    required: [
      :id,
      :anthropic_environment_id,
      :platform,
      :template,
      :xcode_version,
      :account_image_id,
      :egress_policy_id,
      :vcpus,
      :memory_mb,
      :workspace_gb,
      :max_idle_seconds,
      :pause_grace_seconds,
      :enabled,
      :has_api_key,
      :anthropic_organization_id,
      :anthropic_workspace_id,
      :anthropic_service_account_id,
      :anthropic_federation_rule_id,
      :federation_issuer_url,
      :federation_subject,
      :anthropic_agent_id,
      :agent_model,
      :agent_system_prompt,
      :setup_script,
      :macos_setup_script,
      :inserted_at,
      :updated_at
    ]
  }

  @agent_properties %{
    egress_policy_id: %Schema{
      type: :string,
      nullable: true,
      description:
        "Linux environments: the ID of the account's egress policy that the sandboxes of new sessions get, on top of the hosts the agent needs. null uses the account's default policy, if any; requests can also send an empty string for it. Sessions that already have a sandbox keep their rules."
    },
    account_image_id: %Schema{
      type: :string,
      nullable: true,
      description:
        "The account image a Linux environment's sessions boot instead of the default template: one of the account's converted images, whose sandbox template `template` then names. null boots the default template; requests can also send an empty string for it. The image keeps its artifact while an environment selects it, and cannot be deleted. Sessions that already have a sandbox keep theirs."
    },
    anthropic_api_key: %Schema{
      type: :string,
      description: "An Anthropic API key with access to the environment's organization. Never returned."
    },
    anthropic_organization_id: %Schema{
      type: :string,
      nullable: true,
      description:
        "Workload Identity Federation: the Anthropic organization UUID. Set it with the other three federation ids to start sessions without an API key."
    },
    anthropic_workspace_id: %Schema{
      type: :string,
      nullable: true,
      description: "Workload Identity Federation: the workspace (wrkspc_...) the minted tokens are scoped to."
    },
    anthropic_service_account_id: %Schema{
      type: :string,
      nullable: true,
      description: "Workload Identity Federation: the service account (svac_...) the tokens act as."
    },
    anthropic_federation_rule_id: %Schema{
      type: :string,
      nullable: true,
      description:
        "Workload Identity Federation: the federation rule (fdrl_...) that maps Tuist's tokens to the service account."
    },
    agent_model: %Schema{type: :string, minLength: 1, maxLength: 255, description: "The model agent sessions run."},
    agent_system_prompt: %Schema{
      type: :string,
      maxLength: 100_000,
      nullable: true,
      description: "System prompt of the agent Tuist creates. Defaults to a sandbox-aware coding prompt."
    },
    setup_script: %Schema{
      type: :string,
      nullable: true,
      description:
        "Claude Code environments: a Bash script that prepares a repository, such as installing dependencies or prebuilding. When a session finds no snapshot of its repository, a builder sandbox clones the default branch, runs the script there as the sandbox's user for up to an hour and saves the disks; later sessions boot from that snapshot. On macOS a build starts only on a host with no other VM and both VM slots free. Changing the script or the image builds each repository again. At most 64 KB."
    },
    macos_setup_script: %Schema{
      type: :string,
      nullable: true,
      description:
        "Linux Claude Code environments: a Bash script that prepares the Macs the environment's sessions create with the `create_sandbox` MCP tool for a repository connected to one of the account's projects, such as `mise install`, generating the project and building the scheme the session will run. When such a Mac finds no snapshot for its repository and Xcode, a builder Mac clones the default branch to `$HOME/work/<name>`, runs the script there for up to an hour and saves the disks; later Macs of that Xcode boot from that snapshot. A build starts only on a host with no other VM and both VM slots free. At most 64 KB."
    }
  }

  @sandbox_schema SandboxSchemas.sandbox()

  @exec_result_schema %Schema{
    title: "SandboxExecResult",
    type: :object,
    properties: %{
      exit_code: %Schema{type: :integer, nullable: true},
      stdout: %Schema{type: :string},
      stderr: %Schema{type: :string},
      stdout_truncated: %Schema{
        type: :boolean,
        description: "Whether stdout was cut at 1 MiB. Start the command with `startSandboxCommand` to read all of it."
      },
      stderr_truncated: %Schema{type: :boolean, description: "Whether stderr was cut at 1 MiB."}
    },
    required: [:exit_code, :stdout, :stderr]
  }

  @account_parameters [
    account_handle: [in: :path, type: :string, required: true, description: "The account handle."]
  ]

  @sandbox_parameters @account_parameters ++
                        [sandbox_id: [in: :path, type: :string, required: true, description: "The sandbox identifier."]]

  @shape_properties SandboxSchemas.shape()

  @wait_for_capacity %Schema{
    type: :boolean,
    default: true,
    description:
      "Whether the request waits up to 25 seconds for room when every host is busy (`fleet_busy`) or the account is at its limit (`account_limit`, `member_limit`). False answers those at once, for callers that fall back to another provider."
  }

  @error_responses %{
    forbidden: {"Forbidden", "application/json", Error},
    too_many_requests: %{
      Responses.authorization_throttled()
      | description:
          "The account's sandbox limits (`account_limit`) or a member's (`member_limit`), each answered only after the server waited for room and with a `retry-after` longer than that wait, its create rate (`rate_limited`, with `retry-after`), or too many unauthorized requests.",
        content: %{"application/json" => %OpenApiSpex.MediaType{schema: Error}}
    }
  }

  @node_error_responses %{
    conflict: {"The sandbox is not in a state that allows the operation", "application/json", Error},
    bad_gateway: {"The sandbox node rejected the operation", "application/json", Error},
    service_unavailable: {"No sandbox node is available", "application/json", Error},
    gateway_timeout: {"The sandbox node did not answer in time", "application/json", Error}
  }

  operation(:dispatch_amp_orb,
    tags: ["Sandbox agent environments"],
    summary: "Dispatch an Amp orb lifecycle job.",
    description:
      "Idempotently spawns, pauses or deletes an account's Orb. Uses the installed Firecracker template; arbitrary OCI images are not imported. A pause with `snapshot_id` saves the Orb's disks as a project snapshot, and a spawn of a new Orb with a saved `snapshot_id` starts from it.",
    operation_id: "dispatchAmpOrb",
    parameters:
      @account_parameters ++
        [
          orb_id: [
            in: :path,
            required: true,
            schema: %Schema{type: :string, minLength: 1, maxLength: 255, pattern: "^[a-zA-Z0-9_-]+$"}
          ]
        ],
    request_body:
      {"Orb job", "application/json",
       %Schema{
         title: "DispatchAmpOrb",
         type: :object,
         properties:
           Map.merge(@shape_properties, %{
             operation: %Schema{type: :string, enum: ["spawn", "pause", "delete"]},
             orb_token: %Schema{type: :string, minLength: 1, maxLength: 16_384, writeOnly: true},
             amp_url: %Schema{type: :string, format: :uri, pattern: "^https://", maxLength: 2048},
             snapshot_id: %Schema{
               type: :string,
               pattern: "^[A-Za-z0-9._:-]{1,255}$",
               description: "Amp's project snapshot identifier (ORB_SNAPSHOT_ID)."
             }
           }),
         required: [:operation]
       }},
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        no_content: "The Orb operation completed",
        bad_request: {"Invalid job", "application/json", Error}
      })
  )

  def dispatch_amp_orb(
        %{assigns: %{selected_account: account}, params: %{orb_id: orb_id}, body_params: params} = conn,
        _params
      ) do
    if params.operation == "spawn" and is_nil(Map.get(params, :orb_token)) do
      conn |> put_status(:bad_request) |> json(%{message: "orb_token is required for spawn."})
    else
      case Sandboxes.dispatch_amp_orb(account, orb_id, params) do
        {:ok, _sandbox} ->
          send_resp(conn, :no_content, "")

        {:error, :orb_bootstrap_failed} ->
          conn |> put_status(:bad_gateway) |> json(%{message: "Orb bootstrap failed. Check the sandbox image."})

        {:error, reason}
        when reason in @orb_admission_refusals or
               (is_tuple(reason) and elem(reason, 0) == :host_busy) ->
          conn |> put_resp_header("x-tuist-orb-retry", "admission") |> sandbox_error(reason)

        {:error, reason} ->
          sandbox_error(conn, reason)
      end
    end
  end

  operation(:create_agent_environment,
    tags: ["Sandbox agent environments"],
    summary: "Connect a self-hosted agent environment.",
    description:
      "Stores the environment key encrypted and starts serving the environment's work queue with sandboxes shaped by the given template and resources.",
    operation_id: "createSandboxAgentEnvironment",
    parameters: @account_parameters,
    request_body:
      {"Agent environment params", "application/json",
       %Schema{
         title: "CreateSandboxAgentEnvironment",
         type: :object,
         properties:
           @shape_properties
           |> Map.merge(@agent_properties)
           |> Map.merge(%{
             kind: %Schema{
               type: :string,
               enum: ["managed_agents", "claude_code", "gemini_managed_agents"],
               default: "managed_agents",
               description:
                 "managed_agents connects a Claude Managed Agents environment (env_...); claude_code connects a Claude Code cloud environment (ccpool_...); gemini_managed_agents connects a Gemini Managed Agents self-hosted environment."
             },
             environment_id: %Schema{
               type: :string,
               description:
                 "The provider environment identifier (alias for `anthropic_environment_id`; preferred for `gemini_managed_agents`)."
             },
             anthropic_environment_id: %Schema{
               type: :string,
               description:
                 "The environment identifier: env_... for managed_agents, ccpool_... for claude_code, or the Gemini environment id for gemini_managed_agents."
             },
             environment_key: %Schema{
               type: :string,
               description:
                 "The environment key: the Managed Agents environment key, Claude Code environment secret, or Gemini self-hosted environment_key. Required unless `gemini_api_key` is provided for `gemini_managed_agents`. Never returned."
             },
             gemini_api_key: %Schema{
               type: :string,
               description:
                 "For `gemini_managed_agents`: a one-time Gemini API key used only to create a new `self_hosted` environment on Google's API and capture its `environment_id` and `environment_key`. Never stored or returned."
             },
             name: %Schema{type: :string, maxLength: 100, nullable: true},
             max_idle_seconds: %Schema{type: :integer, minimum: 1, maximum: 3600},
             pause_grace_seconds: %Schema{type: :integer, minimum: 0, maximum: 3600}
           }),
         required: []
       }},
    responses:
      Map.merge(@error_responses, %{
        created: {"Agent environment", "application/json", @agent_environment_schema},
        bad_request: {"Invalid params", "application/json", Error},
        bad_gateway: {"Upstream provider error", "application/json", Error}
      })
  )

  def create_agent_environment(%{assigns: %{selected_account: account}, body_params: body_params} = conn, _params) do
    attrs =
      Map.take(body_params, [
        :kind,
        :anthropic_environment_id,
        :environment_key,
        :gemini_api_key,
        :anthropic_api_key,
        :agent_model,
        :agent_system_prompt,
        :setup_script,
        :macos_setup_script,
        :anthropic_organization_id,
        :anthropic_workspace_id,
        :anthropic_service_account_id,
        :anthropic_federation_rule_id,
        :name,
        :platform,
        :template,
        :xcode_version,
        :account_image_id,
        :egress_policy_id,
        :vcpus,
        :memory_mb,
        :workspace_gb,
        :max_idle_seconds,
        :pause_grace_seconds
      ])

    attrs =
      case Map.get(body_params, :environment_id) do
        id when is_binary(id) and id != "" -> Map.put_new(attrs, :anthropic_environment_id, id)
        _ -> attrs
      end

    case Sandboxes.create_agent_environment(account, attrs, TuistWeb.Authentication.authenticated_subject(conn)) do
      {:ok, agent_environment} ->
        log_setup_scripts(conn, agent_environment, attrs)
        conn |> put_status(:created) |> json(serialize_agent_environment(agent_environment))

      {:error, {:gemini_create_failed, :unauthorized}} ->
        conn |> put_status(:bad_request) |> json(%{message: "Gemini rejected the provided gemini_api_key."})

      {:error, {:gemini_create_failed, reason}} ->
        Logger.warning(
          "sandboxes: failed to create Gemini self-hosted environment",
          account_id: account.id,
          reason: inspect(reason)
        )

        conn
        |> put_status(:bad_gateway)
        |> json(%{message: "Failed to create a Gemini self-hosted environment. Try again."})

      {:error, :credentials_revoked} ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})

      {:error, %Ecto.Changeset{} = changeset} ->
        sandbox_error(conn, changeset)
    end
  end

  operation(:update_agent_environment,
    tags: ["Sandbox agent environments"],
    summary: "Update an agent environment.",
    description:
      "Sets how Tuist authenticates to Anthropic to start agent sessions (an API key, or the four Workload Identity Federation ids, which take precedence), the model, the system prompt, a Claude Code environment's setup scripts and a macOS environment's Xcode. Changing the model or the prompt drops the cached agent so the next session creates a new one.",
    operation_id: "updateSandboxAgentEnvironment",
    parameters:
      @account_parameters ++
        [agent_environment_id: [in: :path, type: :integer, required: true, description: "The agent environment id."]],
    request_body:
      {"Agent environment params", "application/json",
       %Schema{
         title: "UpdateSandboxAgentEnvironment",
         type: :object,
         properties:
           Map.put(@agent_properties, :xcode_version, %Schema{
             type: :string,
             nullable: true,
             description:
               "A macOS environment's Xcode, one of those the server's macOS sandboxes serve; null is the default Xcode. Sessions that already have a sandbox keep theirs."
           })
       }},
    responses:
      Map.merge(@error_responses, %{
        ok: {"Agent environment", "application/json", @agent_environment_schema},
        bad_request: {"Invalid params", "application/json", Error},
        not_found: {"The agent environment was not found", "application/json", Error}
      })
  )

  def update_agent_environment(
        %{
          assigns: %{selected_account: account},
          params: %{agent_environment_id: agent_environment_id},
          body_params: body_params
        } = conn,
        _params
      ) do
    attrs =
      body_params
      |> Map.take([
        :anthropic_api_key,
        :agent_model,
        :agent_system_prompt,
        :setup_script,
        :macos_setup_script,
        :account_image_id,
        :egress_policy_id,
        :xcode_version | AgentEnvironment.federation_fields()
      ])
      # Clients whose encoders drop nil fields, such as the generated Swift one, send "" to clear these.
      |> Map.replace_lazy(:account_image_id, &if(&1 == "", do: nil, else: &1))
      |> Map.replace_lazy(:egress_policy_id, &if(&1 == "", do: nil, else: &1))

    with {:ok, agent_environment} <- Sandboxes.get_agent_environment(account, agent_environment_id),
         {:ok, agent_environment} <- Sandboxes.update_agent_environment(agent_environment, attrs) do
      log_setup_scripts(conn, agent_environment, attrs)
      json(conn, serialize_agent_environment(agent_environment))
    else
      {:error, :not_found} -> not_found(conn, "Agent environment not found.")
      {:error, %Ecto.Changeset{} = changeset} -> sandbox_error(conn, changeset)
    end
  end

  operation(:index_agent_environments,
    tags: ["Sandbox agent environments"],
    summary: "List agent environments.",
    description: "Lists the Anthropic self-hosted environments connected to the account.",
    operation_id: "listSandboxAgentEnvironments",
    parameters: @account_parameters,
    responses:
      Map.put(
        @error_responses,
        :ok,
        {"Agent environments", "application/json",
         %Schema{
           type: :object,
           properties: %{agent_environments: %Schema{type: :array, items: @agent_environment_schema}},
           required: [:agent_environments]
         }}
      )
  )

  def index_agent_environments(%{assigns: %{selected_account: account}} = conn, _params) do
    json(conn, %{
      agent_environments: account |> Sandboxes.list_agent_environments() |> Enum.map(&serialize_agent_environment/1)
    })
  end

  operation(:delete_agent_environment,
    tags: ["Sandbox agent environments"],
    summary: "Disconnect an agent environment.",
    description: "Disconnects the Anthropic environment from the account and deletes its sandboxes.",
    operation_id: "deleteSandboxAgentEnvironment",
    parameters:
      @account_parameters ++
        [agent_environment_id: [in: :path, type: :integer, required: true, description: "The agent environment id."]],
    responses:
      Map.merge(@error_responses, %{
        no_content: "The agent environment was deleted",
        not_found: {"The agent environment was not found", "application/json", Error}
      })
  )

  def delete_agent_environment(
        %{assigns: %{selected_account: account}, params: %{agent_environment_id: agent_environment_id}} = conn,
        _params
      ) do
    with {:ok, agent_environment} <- Sandboxes.get_agent_environment(account, agent_environment_id),
         {:ok, _deleted} <- Sandboxes.delete_agent_environment(agent_environment) do
      send_resp(conn, :no_content, "")
    else
      {:error, :not_found} -> not_found(conn, "Agent environment not found.")
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  @devin_integration_schema %Schema{
    title: "SandboxDevinIntegration",
    type: :object,
    properties: %{
      id: %Schema{type: :string},
      enabled: %Schema{type: :boolean},
      linux_outpost_id: %Schema{type: :string, description: "The tuist-linux outpost Tuist serves."},
      macos_outpost_id: %Schema{type: :string, description: "The tuist-macos outpost Tuist serves."},
      xcode_version: %Schema{type: :string, nullable: true},
      max_sessions: %Schema{type: :integer},
      last_error: %Schema{type: :string, nullable: true},
      last_polled_at: %Schema{type: :string, format: :"date-time", nullable: true}
    },
    required: [:id, :enabled, :linux_outpost_id, :macos_outpost_id, :max_sessions]
  }

  operation(:connect_devin,
    tags: ["Sandbox Devin integration"],
    summary: "Connect Devin.",
    description:
      "Checks the Devin service user's token, creates the tuist-linux and tuist-macos outposts in its Devin organization when they are missing, stores the token encrypted, and starts running the outposts' sessions in the account's sandboxes. Connecting again replaces the token.",
    operation_id: "connectSandboxDevinIntegration",
    parameters: @account_parameters,
    request_body:
      {"Devin integration params", "application/json",
       %Schema{
         title: "ConnectSandboxDevinIntegration",
         type: :object,
         properties: %{
           api_token: %Schema{
             type: :string,
             description: "A Devin service user token (cog_...) with Outposts write. Never returned."
           },
           xcode_version: %Schema{type: :string, nullable: true, description: "The Xcode Mac sessions get."},
           max_sessions: %Schema{type: :integer, minimum: 1, maximum: 100, default: 10}
         },
         required: [:api_token]
       }},
    responses:
      Map.merge(@error_responses, %{
        ok: {"Devin integration", "application/json", @devin_integration_schema},
        bad_request: {"Invalid params", "application/json", Error}
      })
  )

  def connect_devin(%{assigns: %{selected_account: account}, body_params: body_params} = conn, _params) do
    params =
      for {key, value} <- body_params,
          key in [:api_token, :xcode_version, :max_sessions],
          into: %{},
          do: {Atom.to_string(key), value}

    case DevinIntegrations.connect(account.id, TuistWeb.Authentication.authenticated_subject(conn), params) do
      {:ok, integration} ->
        json(conn, serialize_devin(integration))

      {:error, reason} ->
        devin_connect_error(conn, reason)
    end
  end

  defp devin_connect_error(conn, :unauthorized) do
    conn
    |> put_status(:bad_request)
    |> json(%{code: "devin_unauthorized", message: "Devin refused the service user's token."})
  end

  defp devin_connect_error(conn, :invalid_token) do
    conn
    |> put_status(:bad_request)
    |> json(%{code: "invalid_params", message: "api_token must be a Devin service user token (cog_...)."})
  end

  defp devin_connect_error(conn, %Ecto.Changeset{} = changeset), do: sandbox_error(conn, changeset)

  defp devin_connect_error(conn, reason) when reason in [:forbidden, :disabled], do: sandbox_error(conn, :forbidden)

  defp devin_connect_error(conn, {:unserved_xcode_version, _} = reason), do: sandbox_error(conn, reason)

  defp devin_connect_error(conn, :different_devin_account) do
    conn
    |> put_status(:conflict)
    |> json(%{
      code: "devin_account_changed",
      message: "The token belongs to another Devin account. Disconnect Devin first, then connect the new account."
    })
  end

  defp devin_connect_error(conn, _reason) do
    conn
    |> put_status(:bad_gateway)
    |> json(%{code: "devin_unavailable", message: "Could not reach Devin. Try again."})
  end

  operation(:show_devin,
    tags: ["Sandbox Devin integration"],
    summary: "Show the Devin integration.",
    description: "The account's Devin connection, without its token.",
    operation_id: "showSandboxDevinIntegration",
    parameters: @account_parameters,
    responses:
      Map.merge(@error_responses, %{
        ok: {"Devin integration", "application/json", @devin_integration_schema},
        not_found: {"Devin is not connected", "application/json", Error}
      })
  )

  def show_devin(%{assigns: %{selected_account: account}} = conn, _params) do
    case DevinIntegrations.get(account.id) do
      nil -> not_found(conn, "Devin is not connected.")
      integration -> json(conn, serialize_devin(integration))
    end
  end

  operation(:disconnect_devin,
    tags: ["Sandbox Devin integration"],
    summary: "Disconnect Devin.",
    description:
      "Forgets the token and stops serving the outposts. Running sessions lose their sandboxes, which are deleted.",
    operation_id: "disconnectSandboxDevinIntegration",
    parameters: @account_parameters,
    responses: Map.put(@error_responses, :no_content, "Devin was disconnected")
  )

  def disconnect_devin(%{assigns: %{selected_account: account}} = conn, _params) do
    case DevinIntegrations.disconnect(account.id, TuistWeb.Authentication.authenticated_subject(conn)) do
      {:ok, _} -> send_resp(conn, :no_content, "")
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  defp serialize_devin(integration), do: integration |> DevinIntegrations.public_status() |> Map.delete(:updated_at)

  operation(:list_prebuilds,
    tags: ["Sandbox prebuilds"],
    summary: "List prebuilds.",
    description: "Lists the account's prebuilds from the last 30 days. Requires account administration.",
    operation_id: "listPrebuilds",
    parameters: SandboxSchemas.parameters(:list_prebuilds),
    responses:
      Map.merge(@error_responses, %{
        ok: {"Prebuilds", "application/json", SandboxSchemas.response(:list_prebuilds)},
        bad_request: {"Invalid pagination", "application/json", Error}
      })
  )

  def list_prebuilds(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:list_prebuilds, account, string_keys(params)))

  operation(:show_prebuild,
    tags: ["Sandbox prebuilds"],
    summary: "Get a prebuild.",
    description: "Returns a prebuild and its retained script output. Requires account administration.",
    operation_id: "getPrebuild",
    parameters: SandboxSchemas.parameters(:show_prebuild),
    responses:
      Map.merge(@error_responses, %{
        ok: {"Prebuild", "application/json", SandboxSchemas.response(:show_prebuild)},
        not_found: {"Prebuild not found", "application/json", Error}
      })
  )

  def show_prebuild(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:show_prebuild, account, string_keys(params)))

  operation(:create_prebuild,
    tags: ["Sandbox prebuilds"],
    summary: "Start a prebuild.",
    description:
      "Starts a prebuild of the repository, the snapshot its sandboxes boot from, whatever the age of the current one and after a failed prebuild, so a CI job can keep it fresh. On `darwin` it runs the `[sandbox.macos] prebuild` script the `tuist.toml` at the root of the repository's default branch names, for `xcode_version`; on `linux`, the setup script of the account's Linux Claude Code environment. Answers the prebuild, which `GET .../prebuilds/:prebuild_id` follows. Members and account tokens with `account:sandboxes:write` can start one.",
    operation_id: "createPrebuild",
    parameters: [account_handle: [in: :path, type: :string, required: true]],
    request_body:
      {"Prebuild params", "application/json",
       %{SandboxSchemas.inputs(:create_prebuild) | title: "CreatePrebuild"}
       |> Map.update!(:properties, &Map.delete(&1, :account_handle))
       |> Map.update!(:required, &List.delete(&1, :account_handle))},
    responses:
      Map.merge(@error_responses, %{
        created: {"Prebuild", "application/json", SandboxSchemas.response(:create_prebuild)},
        bad_request: {"Invalid params", "application/json", Error},
        conflict: {"A prebuild of the same snapshot is running", "application/json", Error},
        unprocessable_entity: {"Nothing prepares the repository's sandboxes", "application/json", Error}
      })
  )

  def create_prebuild(%{assigns: %{selected_account: account}, body_params: body} = conn, _params) do
    case :create_prebuild |> Query.run(account, string_keys(body)) |> audit(conn, :create_prebuild, account) do
      {:ok, build} -> conn |> put_status(:created) |> json(build)
      error -> respond(conn, error)
    end
  end

  operation(:index,
    tags: ["Sandboxes"],
    summary: "List sandboxes.",
    description: "Newest first by default. Deleted sandboxes are not listed.",
    operation_id: "listSandboxes",
    parameters: SandboxSchemas.parameters(:list),
    responses:
      Map.merge(@error_responses, %{
        ok: {"Sandboxes", "application/json", SandboxSchemas.response(:list)},
        bad_request: {"Invalid parameters", "application/json", Error}
      })
  )

  def index(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:list, account, string_keys(params)))

  operation(:analytics,
    tags: ["Sandboxes"],
    summary: "Get sandbox analytics.",
    description:
      "vCPU-hours, sandboxes created, session, setup and time-to-start durations, and peak vCPUs and memory against the account's limits, each with its trend against the range of the same length before it. Defaults to the last 30 days; the maximum range is 90 days.",
    operation_id: "getSandboxAnalytics",
    parameters: SandboxSchemas.parameters(:analytics),
    responses:
      Map.merge(@error_responses, %{
        ok: {"Sandbox analytics", "application/json", SandboxSchemas.response(:analytics)},
        bad_request: {"Invalid parameters", "application/json", Error}
      })
  )

  def analytics(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:analytics, account, string_keys(params)))

  operation(:usage,
    tags: ["Sandboxes"],
    summary: "Get sandbox and simulator usage and charges for the current billing period.",
    description:
      "What the account's sandboxes are worth this billing period, what early access, a runner trial and the free runner minutes cover, and what is billed, per platform and per day, with where the period lands at its rate so far. The same figures as the dashboard's Sandbox usage card in `macos` and `linux`, and its Simulator usage card in `simulators`. Macs are priced per minute whatever their shape; Linux sandboxes per vCPU-hour and GiB-hour; each iOS simulator and Android emulator per minute it runs, from simulator billing's start. Sandboxes share the runners' free minutes, which runners and remote execution spend first. Amounts are in cents of `currency`. Requires an account member or an account token with `account:sandboxes:write`.",
    operation_id: "getSandboxUsage",
    parameters: SandboxSchemas.parameters(:usage),
    responses: Map.put(@error_responses, :ok, {"Sandbox usage", "application/json", SandboxSchemas.response(:usage)})
  )

  def usage(%{assigns: %{selected_account: account}} = conn, _params), do: respond(conn, Query.run(:usage, account, %{}))

  operation(:show_settings,
    tags: ["Sandboxes"],
    summary: "Get sandbox settings.",
    description:
      "The per-member limit on running sandboxes and whether only a sandbox's creator reaches inside it. Requires an account member.",
    operation_id: "getSandboxSettings",
    parameters: SandboxSchemas.parameters(:settings),
    responses: Map.put(@error_responses, :ok, {"Sandbox settings", "application/json", SandboxSchemas.settings()})
  )

  def show_settings(%{assigns: %{selected_account: account}} = conn, _params),
    do: respond(conn, Query.run(:settings, account, %{}))

  operation(:update_settings,
    tags: ["Sandboxes"],
    summary: "Update sandbox settings.",
    description:
      "Turns the per-member limit on running sandboxes on or off and sets it, and limits reaching inside a sandbox to its creator. Only the fields given change. Requires an account admin.",
    operation_id: "updateSandboxSettings",
    parameters: [account_handle: [in: :path, type: :string, required: true]],
    request_body:
      {"Settings", "application/json",
       %{SandboxSchemas.inputs(:update_settings) | title: "UpdateSandboxSettings"}
       |> Map.update!(:properties, &Map.delete(&1, :account_handle))
       |> Map.update!(:required, &List.delete(&1, :account_handle)), required: true},
    responses:
      Map.merge(@error_responses, %{
        ok: {"Sandbox settings", "application/json", SandboxSchemas.settings()},
        bad_request: {"Invalid settings", "application/json", Error}
      })
  )

  def update_settings(%{assigns: %{selected_account: account}, body_params: body} = conn, _params),
    do:
      respond(
        conn,
        Query.run(:update_settings, account, string_keys(body), TuistWeb.Authentication.authenticated_subject(conn))
      )

  operation(:create,
    tags: ["Sandboxes"],
    summary: "Create a sandbox.",
    description:
      "Boots a bare sandbox VM from the template and answers once it runs. When every host is busy it waits up to 25 seconds for one to free up before it answers 503 with the code `fleet_busy` and a `retry-after`; at the account's limit it waits the same way before it answers 429 `account_limit`. Don't retry either in a loop. `wait_for_capacity: false` answers both at once instead. With `persistent: true` (Linux only) the sandbox has no lifetime: it sleeps when idle and is never deleted for inactivity, and servers without sandbox archives answer 422 `persistent_unavailable`. Every error carries a stable `code`.",
    operation_id: "createSandbox",
    parameters: @account_parameters,
    request_body:
      {"Sandbox params", "application/json",
       %Schema{
         title: "CreateSandbox",
         type: :object,
         properties: Map.put(SandboxSchemas.create(), :wait_for_capacity, @wait_for_capacity)
       }},
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        created: {"Sandbox", "application/json", @sandbox_schema},
        bad_request: {"Invalid params", "application/json", Error},
        conflict:
          {"Another sandbox of the account has the name (`name_taken`), or the operation conflicts with the sandbox's state",
           "application/json", Error}
      })
  )

  def create(%{assigns: %{selected_account: account}, body_params: body_params} = conn, _params) do
    case Query.run(:create, account, string_keys(body_params), TuistWeb.Authentication.authenticated_subject(conn)) do
      {:ok, sandbox} -> conn |> put_status(:created) |> json(sandbox)
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  operation(:index_simulators,
    tags: ["Sandbox simulators"],
    summary: "List simulators.",
    operation_id: "listSimulators",
    parameters: @account_parameters,
    responses: Map.put(@error_responses, :ok, {"Simulators", "application/json", SandboxSchemas.response(:simulators)})
  )

  def index_simulators(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:simulators, account, string_keys(params)))

  operation(:create_simulator,
    tags: ["Sandbox simulators"],
    summary: "Create a simulator.",
    description:
      "Creates and boots a simulator of the device type on a macOS sandbox of the account that up to 4 of its simulators share, booting a new one when they are full, and answers with the `sandbox_id`, `session` and `device_id` the device actions take. With `platform: android` it is an Android emulator on a Linux sandbox of its own. With `wait_seconds`, a simulator not ready by then is answered `creating` and keeps booting; list the simulators until it is `ready` or `failed` (with `error_code` and `error_message`). Without it the request waits until the simulator is ready. A simulator unused for 10 minutes is deleted, and the Mac goes with its last simulator.",
    operation_id: "createSimulator",
    parameters: @account_parameters,
    request_body:
      {"Simulator params", "application/json",
       %{SandboxSchemas.inputs(:create_simulator) | title: "CreateSimulator"}
       |> Map.update!(:properties, &Map.delete(&1, :account_handle))
       |> Map.update!(:required, &List.delete(&1, :account_handle))},
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        created: {"Simulator", "application/json", SandboxSchemas.response(:create_simulator)},
        bad_request: {"Invalid params", "application/json", Error}
      })
  )

  def create_simulator(%{assigns: %{selected_account: account}, body_params: body} = conn, _params) do
    created_by = TuistWeb.Authentication.authenticated_subject(conn)

    case :create_simulator
         |> Query.run(account, string_keys(body), created_by)
         |> audit(conn, :create_simulator, account)
         |> track(conn, :create_simulator, %{}) do
      {:ok, simulator} -> conn |> put_status(:created) |> json(simulator)
      error -> respond(conn, error)
    end
  end

  operation(:delete_simulator,
    tags: ["Sandbox simulators"],
    summary: "Delete a simulator.",
    operation_id: "deleteSimulator",
    parameters: SandboxSchemas.parameters(:delete_simulator),
    responses:
      Map.merge(@error_responses, %{
        no_content: "The simulator was deleted",
        not_found: {"The simulator was not found", "application/json", Error}
      })
  )

  def delete_simulator(%{assigns: %{selected_account: account}} = conn, params) do
    case :delete_simulator |> Query.run(account, string_keys(params)) |> audit(conn, :delete_simulator, account) do
      {:ok, _deleted} -> send_resp(conn, :no_content, "")
      error -> respond(conn, error)
    end
  end

  @simulator_parameters @account_parameters ++
                          [
                            simulator_id: [
                              in: :path,
                              type: :string,
                              required: true,
                              description: "The simulator's `id`."
                            ]
                          ]

  @simulator_error_responses @error_responses
                             |> Map.merge(@node_error_responses)
                             |> Map.merge(%{
                               not_found:
                                 {"The simulator, its device or the element was not found", "application/json", Error},
                               bad_request: {"Invalid params", "application/json", Error},
                               unprocessable_entity:
                                 {"simctl or the simulator's helper failed (`simulator_failed`)", "application/json",
                                  Error}
                             })

  operation(:simulator_input,
    tags: ["Sandbox simulators"],
    summary: "Send input to a simulator.",
    description:
      "Taps, fills a text field, swipes, types, presses a key or a hardware button on the simulator, as `send_sandbox_device_input` does on a sandbox's device. With `then_describe`, answers the screen the input left once it stopped changing.",
    operation_id: "sendSimulatorInput",
    parameters: @simulator_parameters,
    request_body: {"Input", "application/json", SandboxSchemas.simulator_inputs(:device_input)},
    responses:
      Map.put(@simulator_error_responses, :ok, {"Input sent", "application/json", SandboxSchemas.response(:device_input)})
  )

  def simulator_input(conn, params), do: simulator_action(conn, :device_input, params)

  operation(:simulator_ui,
    tags: ["Sandbox simulators"],
    summary: "Get a simulator's accessibility tree.",
    operation_id: "getSimulatorUI",
    parameters:
      @simulator_parameters ++
        [
          short: [
            in: :query,
            type: :boolean,
            required: false,
            description:
              "Answer `screen` (what to act on, with ready input arguments, what is disabled and the text) instead of the whole tree."
          ]
        ],
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Accessibility tree", "application/json", SandboxSchemas.response(:device_ui)}
      )
  )

  def simulator_ui(conn, params), do: simulator_action(conn, :device_ui, params)

  operation(:simulator_screenshot,
    tags: ["Sandbox simulators"],
    summary: "Capture a simulator screenshot.",
    operation_id: "getSimulatorScreenshot",
    parameters: @simulator_parameters,
    responses:
      Map.put(@simulator_error_responses, :ok, {"Screenshot", "application/json", SandboxSchemas.simulator_screenshot()})
  )

  def simulator_screenshot(conn, params) do
    params = string_keys(params)

    case {:simulator, :screenshot}
         |> Query.run(conn.assigns.selected_account, params)
         |> track(conn, {:simulator, :screenshot}, params) do
      {:ok, shot} -> json(conn, Map.take(shot, [:device, :mime_type, :width, :height, :data]))
      error -> respond(conn, error)
    end
  end

  operation(:simulator_install,
    tags: ["Sandbox simulators"],
    summary: "Install an app on a simulator.",
    description:
      "Installs an iOS simulator app on the simulator, from a Preview of one of the account's projects (`preview_id`, which you must be able to read) or from an upload (`upload_id`), and with `launch: true` launches it. The simulator's Mac downloads the app from the account's storage.",
    operation_id: "installSimulatorApp",
    parameters: @simulator_parameters,
    request_body: {"Install", "application/json", SandboxSchemas.simulator_install()},
    responses:
      @simulator_error_responses
      |> Map.put(:ok, {"App installed", "application/json", SandboxSchemas.simulator_installed()})
      |> Map.put(
        :unprocessable_entity,
        {"The app does not run on a simulator, or simctl failed", "application/json", Error}
      )
  )

  def simulator_install(%{assigns: %{selected_account: account}, body_params: body} = conn, params) do
    params = Map.merge(string_keys(body), string_keys(params))

    {:simulator, :install}
    |> Query.run(account, params, TuistWeb.Authentication.authenticated_subject(conn))
    |> track(conn, {:simulator, :install}, params)
    |> then(&respond(conn, &1))
  end

  operation(:simulator_upload,
    tags: ["Sandbox simulators"],
    summary: "Create a simulator upload.",
    description:
      "Returns a presigned URL to PUT a simulator .app to, as a zip or gzipped tar with the .app at its root, and the `id` that `installSimulatorApp` takes as `upload_id`. The URL expires at `expires_at`, an hour from now, and the file is deleted soon after.",
    operation_id: "createSimulatorUpload",
    parameters: @simulator_parameters,
    responses: Map.put(@simulator_error_responses, :ok, {"Upload", "application/json", SandboxSchemas.simulator_upload()})
  )

  def simulator_upload(%{assigns: %{selected_account: account}} = conn, params) do
    case Query.run({:simulator, :upload}, account, string_keys(params)) do
      {:ok, upload} -> json(conn, Map.take(upload, [:id, :upload_url, :expires_at]))
      error -> respond(conn, error)
    end
  end

  operation(:simulator_launch,
    tags: ["Sandbox simulators"],
    summary: "Launch an app on a simulator.",
    description:
      "Launches the installed app with `app_id`, restarting a running copy. Install it first with `installSimulatorApp`.",
    operation_id: "launchSimulatorApp",
    parameters: @simulator_parameters,
    request_body: {"App", "application/json", SandboxSchemas.simulator_inputs(:launch_app)},
    responses:
      Map.put(@simulator_error_responses, :ok, {"App launched", "application/json", SandboxSchemas.response(:launch_app)})
  )

  def simulator_launch(conn, params), do: simulator_action(conn, :launch_app, params)

  operation(:simulator_open_url,
    tags: ["Sandbox simulators"],
    summary: "Open a URL on a simulator.",
    operation_id: "openSimulatorURL",
    parameters: @simulator_parameters,
    request_body: {"URL", "application/json", SandboxSchemas.simulator_inputs(:open_url)},
    responses:
      Map.put(@simulator_error_responses, :ok, {"URL opened", "application/json", SandboxSchemas.response(:open_url)})
  )

  def simulator_open_url(conn, params), do: simulator_action(conn, :open_url, params)

  operation(:simulator_logs,
    tags: ["Sandbox simulators"],
    summary: "Read an app's log on a simulator.",
    description:
      "Returns the last `since_seconds` (default 60, at most 600) of the log of the installed app with `app_id`, in `log`'s compact style, cut to its newest lines past about 900 KB (`truncated`). Only one app's log is read: the whole simulator logs tens of MB a second.",
    operation_id: "getSimulatorLogs",
    parameters: SandboxSchemas.parameters(:simulator_logs),
    responses:
      Map.put(@simulator_error_responses, :ok, {"Log", "application/json", SandboxSchemas.response(:simulator_logs)})
  )

  def simulator_logs(conn, params), do: simulator_action(conn, :logs, params)

  operation(:simulator_crashes,
    tags: ["Sandbox simulators"],
    summary: "List a simulator's crash reports.",
    description:
      "Lists the newest 50 crash reports of apps on the simulator. A report appears about 15 seconds after the crash.",
    operation_id: "listSimulatorCrashes",
    parameters: @simulator_parameters,
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Crash reports", "application/json", SandboxSchemas.response(:simulator_crashes)}
      )
  )

  def simulator_crashes(conn, params), do: simulator_action(conn, :crashes, params)

  operation(:simulator_crash,
    tags: ["Sandbox simulators"],
    summary: "Get a simulator's crash report.",
    operation_id: "getSimulatorCrash",
    parameters:
      @simulator_parameters ++
        [
          name: [
            in: :path,
            type: :string,
            required: true,
            description: "The report's `name`, as `listSimulatorCrashes` gives it."
          ]
        ],
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Crash report", "application/json", SandboxSchemas.response(:simulator_crash)}
      )
  )

  def simulator_crash(conn, params), do: simulator_action(conn, :crash, params)

  operation(:simulator_network_requests,
    tags: ["Sandbox simulators"],
    summary: "List a simulator's network requests.",
    description:
      "Lists the HTTP(S) requests the simulator's apps made through URLSession, recorded from the simulator's start: the newest ones, or with `cursor` only those recorded since the last call. A request appears `pending` while it runs and again once it ended, so keep the last of each `id`. Recording keeps the method, the URL with query values hidden, the status, timing and sizes; turn on headers and bodies with `updateSimulatorNetwork`. Safari, Apple's apps, Flutter's networking and raw sockets are not recorded. iOS simulators only.",
    operation_id: "listSimulatorNetworkRequests",
    parameters: SandboxSchemas.parameters(:simulator_network_requests),
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Requests", "application/json", SandboxSchemas.response(:simulator_network_requests)}
      )
  )

  def simulator_network_requests(conn, params), do: simulator_action(conn, :network_requests, params)

  operation(:simulator_network_request,
    tags: ["Sandbox simulators"],
    summary: "Get a simulator's network request.",
    description:
      "Returns one request with its headers and its bodies as base64 (each up to 300 KB here, the whole body up to 1 MB in the HAR), when it was recorded with headers and bodies.",
    operation_id: "getSimulatorNetworkRequest",
    parameters: SandboxSchemas.parameters(:simulator_network_request),
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Request", "application/json", SandboxSchemas.response(:simulator_network_request)}
      )
  )

  def simulator_network_request(conn, params), do: simulator_action(conn, :network_request, params)

  operation(:update_simulator_network,
    tags: ["Sandbox simulators"],
    summary: "Change what a simulator's network capture records.",
    description:
      "Pauses or resumes recording, and keeps or drops headers and bodies for the requests that start from now on. A value left out stays as it is.",
    operation_id: "updateSimulatorNetwork",
    parameters: @simulator_parameters,
    request_body: {"Settings", "application/json", SandboxSchemas.simulator_body(:update_simulator_network)},
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Settings", "application/json", SandboxSchemas.response(:update_simulator_network)}
      )
  )

  def update_simulator_network(conn, params), do: simulator_action(conn, :network_settings, params)

  operation(:clear_simulator_network,
    tags: ["Sandbox simulators"],
    summary: "Clear a simulator's network requests.",
    description: "Deletes the requests recorded so far. Recording goes on.",
    operation_id: "clearSimulatorNetwork",
    parameters: @simulator_parameters,
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Cleared", "application/json", SandboxSchemas.response(:clear_simulator_network)}
      )
  )

  def clear_simulator_network(conn, params), do: simulator_action(conn, :network_clear, params)

  operation(:export_simulator_network_har,
    tags: ["Sandbox simulators"],
    summary: "Export a simulator's network requests as a HAR file.",
    description:
      "Writes the requests as an HTTP Archive and returns where to download it. A capture past about 200 MB loses its oldest requests. The file is deleted soon after its URL expires.",
    operation_id: "exportSimulatorNetworkHar",
    parameters: @simulator_parameters,
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"HAR file", "application/json", SandboxSchemas.response(:export_simulator_network_har)}
      )
  )

  def export_simulator_network_har(conn, params), do: simulator_action(conn, :network_har, params)

  operation(:simulator_view,
    tags: ["Sandbox simulators"],
    summary: "Open a simulator's live view.",
    description:
      "Starts streaming the simulator's screen and returns a WebSocket that sends it as H.264 and takes touches, keys and text. Connect with `access_token` as the `X-Tuist-Port-Token` header and `token.<stream_token>` as the subprotocol. The stream stops 5 minutes after its last viewer leaves; opening it again restarts it.",
    operation_id: "openSimulatorView",
    parameters:
      @simulator_parameters ++
        [
          frame: [
            in: :query,
            type: :boolean,
            required: false,
            description: "Include the device's `frame`, for drawing its bezels around the stream."
          ]
        ],
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"View", "application/json", SandboxSchemas.response(:open_simulator_view)}
      )
  )

  # The access token names the caller and the OAuth grant it came through, as
  # the port endpoints' does.
  def simulator_view(%{assigns: %{selected_account: account}} = conn, params) do
    viewer =
      Sandboxes.Ports.viewer(
        TuistWeb.Authentication.authenticated_subject(conn),
        TuistWeb.Authentication.get_authorization_token_from_conn(conn)
      )

    params = string_keys(params)

    {:simulator, :view}
    |> Query.run(account, params, viewer)
    |> track(conn, {:simulator, :view}, params)
    |> then(&respond(conn, &1))
  end

  operation(:start_simulator_recording,
    tags: ["Sandbox simulators"],
    summary: "Start recording a simulator's screen.",
    description:
      "Starts recording the simulator's screen as an H.264 video and answers at once. The recording stops by itself after 5 minutes; stop it with `stopSimulatorRecording` to get the video. Starting while recording keeps the running recording.",
    operation_id: "startSimulatorRecording",
    parameters: @simulator_parameters,
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Recording", "application/json", SandboxSchemas.response(:start_simulator_recording)}
      )
  )

  def start_simulator_recording(conn, params), do: simulator_action(conn, :record_start, params)

  operation(:stop_simulator_recording,
    tags: ["Sandbox simulators"],
    summary: "Stop recording a simulator's screen.",
    description:
      "Stops the recording, or takes one that reached its 5-minute limit, and returns a URL to download the MP4 from until `expires_at`, an hour from now.",
    operation_id: "stopSimulatorRecording",
    parameters: @simulator_parameters,
    responses:
      @simulator_error_responses
      |> Map.put(:ok, {"Recording", "application/json", SandboxSchemas.response(:stop_simulator_recording)})
      |> Map.put(:conflict, {"The simulator is not recording, or not ready", "application/json", Error})
  )

  def stop_simulator_recording(conn, params), do: simulator_action(conn, :record_stop, params)

  # The simulated world and the device's settings: each runs one fixed script
  # on the simulator's Mac (`Tuist.Sandboxes.Devices`), iOS only.
  operation(:set_simulator_location,
    tags: ["Sandbox simulators"],
    summary: "Simulate a simulator's location.",
    description:
      "Sets a fixed `latitude` and `longitude`, moves the device along a `route` at `speed_mps`, runs one of Xcode's moving `scenario`s, or with `clear: true` stops them. Pass exactly one. A route or scenario keeps going until the next call.",
    operation_id: "setSimulatorLocation",
    parameters: @simulator_parameters,
    request_body: {"Location", "application/json", SandboxSchemas.simulator_body(:set_simulator_location)},
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Location set", "application/json", SandboxSchemas.response(:set_simulator_location)}
      )
  )

  def set_simulator_location(conn, params), do: simulator_action(conn, :set_location, params)

  operation(:push_simulator_notification,
    tags: ["Sandbox simulators"],
    summary: "Send a push notification to a simulator's app.",
    description:
      "Delivers an APNs `payload` to the installed app `app_id` as a remote notification, without APNs. The app must handle remote notifications to show it.",
    operation_id: "pushSimulatorNotification",
    parameters: @simulator_parameters,
    request_body: {"Notification", "application/json", SandboxSchemas.simulator_body(:push_simulator_notification)},
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Notification sent", "application/json", SandboxSchemas.response(:push_simulator_notification)}
      )
  )

  def push_simulator_notification(conn, params), do: simulator_action(conn, :push, params)

  operation(:show_simulator_settings,
    tags: ["Sandbox simulators"],
    summary: "Get a simulator's appearance, contrast and text size.",
    operation_id: "getSimulatorSettings",
    parameters: @simulator_parameters,
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Settings", "application/json", SandboxSchemas.response(:simulator_settings)}
      )
  )

  def show_simulator_settings(conn, params), do: simulator_action(conn, :settings, params)

  operation(:update_simulator_settings,
    tags: ["Sandbox simulators"],
    summary: "Change a simulator's appearance, contrast or text size.",
    description: "Sets the settings given and returns all of them. Running apps see the change at once.",
    operation_id: "updateSimulatorSettings",
    parameters: @simulator_parameters,
    request_body: {"Settings", "application/json", SandboxSchemas.simulator_body(:simulator_settings)},
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Settings", "application/json", SandboxSchemas.response(:simulator_settings)}
      )
  )

  def update_simulator_settings(conn, params), do: simulator_action(conn, :settings, params)

  operation(:set_simulator_status_bar,
    tags: ["Sandbox simulators"],
    summary: "Override what a simulator's status bar shows.",
    description:
      "Overrides the fields given, such as `time: \"9:41\"` and `battery_level: 100` for App Store screenshots, keeping earlier overrides of the others; `clear: true` drops them all.",
    operation_id: "setSimulatorStatusBar",
    parameters: @simulator_parameters,
    request_body: {"Status bar", "application/json", SandboxSchemas.simulator_body(:simulator_status_bar)},
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Status bar", "application/json", SandboxSchemas.response(:simulator_status_bar)}
      )
  )

  def set_simulator_status_bar(conn, params), do: simulator_action(conn, :status_bar, params)

  operation(:get_simulator_clipboard,
    tags: ["Sandbox simulators"],
    summary: "Read a simulator's pasteboard.",
    operation_id: "getSimulatorClipboard",
    parameters: @simulator_parameters,
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Pasteboard", "application/json", SandboxSchemas.response(:simulator_clipboard)}
      )
  )

  def get_simulator_clipboard(conn, params), do: simulator_action(conn, :clipboard, params)

  operation(:set_simulator_clipboard,
    tags: ["Sandbox simulators"],
    summary: "Put text on a simulator's pasteboard.",
    description: "Puts `text` on the pasteboard, so a paste in the app inserts it.",
    operation_id: "setSimulatorClipboard",
    parameters: @simulator_parameters,
    request_body: {"Text", "application/json", SandboxSchemas.simulator_body(:set_simulator_clipboard)},
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Pasteboard", "application/json", SandboxSchemas.response(:set_simulator_clipboard)}
      )
  )

  def set_simulator_clipboard(conn, params), do: simulator_action(conn, :set_clipboard, params)

  operation(:set_simulator_privacy,
    tags: ["Sandbox simulators"],
    summary: "Grant, revoke or reset an app's privacy permission on a simulator.",
    description:
      "Answers a permission, such as `photos` or `location`, for the installed app `app_id` so it never prompts (`grant`, `revoke`), or makes it prompt again (`reset`; without `app_id`, for every app). Some changes terminate the app.",
    operation_id: "setSimulatorPrivacy",
    parameters: @simulator_parameters,
    request_body: {"Permission", "application/json", SandboxSchemas.simulator_body(:simulator_privacy)},
    responses:
      Map.put(
        @simulator_error_responses,
        :ok,
        {"Permission", "application/json", SandboxSchemas.response(:simulator_privacy)}
      )
  )

  def set_simulator_privacy(conn, params), do: simulator_action(conn, :privacy, params)

  operation(:list_simulator_apps,
    tags: ["Sandbox simulators"],
    summary: "List the apps installed on a simulator.",
    description:
      "Lists the apps installed on the simulator, the system's left out, with each one's bundle identifier, name, version and the URL schemes it registered, which `openSimulatorURL` opens as deep links.",
    operation_id: "listSimulatorApps",
    parameters: @simulator_parameters,
    responses:
      Map.put(@simulator_error_responses, :ok, {"Apps", "application/json", SandboxSchemas.response(:simulator_apps)})
  )

  def list_simulator_apps(conn, params), do: simulator_action(conn, :apps, params)

  defp simulator_action(%{assigns: %{selected_account: account}} = conn, action, params) do
    body = if is_map(conn.body_params), do: string_keys(conn.body_params), else: %{}
    params = Map.merge(body, string_keys(params))

    {:simulator, action}
    |> Query.run(account, params)
    |> track(conn, {:simulator, action}, params)
    |> then(&respond(conn, &1))
  end

  # The simulator's timeline (`Query.record_activity/6`) tells the CLI, which
  # sends its version, apart from other API clients.
  defp track(result, conn, action, params) do
    source = if TuistWeb.Headers.get_cli_version_string(conn), do: :cli, else: :api

    Query.record_activity(
      result,
      action,
      conn.assigns.selected_account,
      params,
      TuistWeb.Authentication.authenticated_subject(conn),
      source
    )
  end

  operation(:show,
    tags: ["Sandboxes"],
    summary: "Get a sandbox.",
    operation_id: "getSandbox",
    parameters: @sandbox_parameters,
    responses:
      Map.merge(@error_responses, %{
        ok: {"Sandbox", "application/json", @sandbox_schema},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def show(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:show, account, string_keys(params)))

  operation(:exec,
    tags: ["Sandbox commands"],
    summary: "Run a command.",
    description:
      "Runs the command with `/bin/bash -lc` inside the sandbox, resuming it first when paused, and returns the exit code with the captured output, capped at 1 MiB per stream; `stdout_truncated` and `stderr_truncated` say when a stream was cut.",
    operation_id: "execSandboxCommand",
    parameters: @sandbox_parameters,
    request_body:
      {"Command params", "application/json",
       %Schema{
         title: "ExecSandboxCommand",
         type: :object,
         properties: %{
           command: %Schema{type: :string, minLength: 1, description: "The shell command to run."},
           timeout_ms: %Schema{
             type: :integer,
             minimum: 1,
             maximum: 600_000,
             description: "Kill the command after this many milliseconds (default 60000)."
           }
         },
         required: [:command]
       }},
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        ok: {"Command result", "application/json", @exec_result_schema},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def exec(
        %{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id}, body_params: body_params} = conn,
        _params
      ) do
    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      log_guest_command(conn, sandbox, "exec")
      opts = if timeout_ms = Map.get(body_params, :timeout_ms), do: [timeout_ms: timeout_ms], else: []

      case Sandboxes.exec(sandbox, ["/bin/bash", "-lc", body_params.command], opts) do
        {:ok, %{exit_code: 0} = result} ->
          Commands.record_api_success(sandbox)
          json(conn, Map.take(result, [:exit_code, :stdout, :stderr, :stdout_truncated, :stderr_truncated]))

        {:ok, result} ->
          json(conn, Map.take(result, [:exit_code, :stdout, :stderr, :stdout_truncated, :stderr_truncated]))

        {:error, reason} ->
          sandbox_error(conn, reason)
      end
    end)
  end

  operation(:connect_port,
    tags: ["Sandbox ports"],
    summary: "Connect to a sandbox port.",
    description:
      "Upgrades to a WebSocket whose binary frames carry one TCP connection to the port on the sandbox's own loopback (`127.0.0.1` or `::1`), resuming the sandbox first; for example a dev server or serve-sim. Text frames are ignored. While the connection is open the sandbox is not paused for idleness, for at most one hour. macOS and Linux sandboxes forward ports; Linux has no resumable sessions. Close code 1000 means the guest closed the port or nothing listens on it.",
    operation_id: "connectSandboxPort",
    parameters:
      @sandbox_parameters ++
        [
          port: [
            in: :path,
            type: %Schema{type: :integer, minimum: 1, maximum: 65_535},
            required: true,
            description: "The guest port."
          ],
          connection: [
            in: :query,
            type: :string,
            required: false,
            description:
              "A connection a reverse forward announced (`GET .../ports/:port/listen`): carries that connection a guest process made instead of dialing the port. Each is claimed once."
          ],
          session: [
            in: :query,
            type: :string,
            required: false,
            description:
              ~s|`new` makes the connection resumable: when the host supports it, the 101 response's `x-tuist-port-session` header names the session, and binary frames carry the host's session records instead of raw bytes. Passing that session ID instead carries the same connection on a new WebSocket for about a minute after the previous one dropped, such as during a server deploy.|
          ]
        ],
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        switching_protocols: "The WebSocket carrying the connection",
        bad_request: {"The sandbox forwards no ports (`ports_unsupported`)", "application/json", Error},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def connect_port(
        %{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id, port: port}} = conn,
        _params
      ) do
    connection = conn.query_params["connection"]
    opts = if session = conn.query_params["session"], do: [session: session], else: []

    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      opened =
        if connection && Keyword.get(opts, :session) in [nil, "new"],
          do: Sandboxes.open_reverse_port(sandbox, port, connection, opts),
          else: Sandboxes.open_port(sandbox, port, opts)

      case opened do
        {:ok, relay} ->
          log_guest_command(conn, sandbox, port_kind(port, connection, Keyword.get(opts, :session), relay))

          conn
          |> put_port_session(relay)
          |> WebSockAdapter.upgrade(TuistWeb.SandboxPortWebSock, %{sandbox: sandbox, port: port, relay: relay},
            timeout: to_timeout(minute: 65)
          )
          |> halt()

        {:error, reason} ->
          sandbox_error(conn, reason)
      end
    end)
  end

  # Session and connection ids are logged hashed: with guest access, an id
  # resumes or claims its connection. The hash still links a resume to the
  # forward that opened the session, and a claim to its listener's guest.
  defp port_kind(port, connection, session, relay) do
    through = "through #{relay.relay_host}:#{relay.relay_port}"

    cond do
      session not in [nil, "new"] ->
        "port #{port} forward resumed session #{id_hash(session)} #{through}"

      connection ->
        "port #{port} reverse forward connection #{id_hash(connection)} claimed #{through}#{in_session(relay)}"

      true ->
        "port #{port} forward #{through}#{in_session(relay)}"
    end
  end

  defp in_session(%{session: session}) when is_binary(session), do: " (session #{id_hash(session)})"
  defp in_session(_relay), do: ""

  defp id_hash(id), do: :sha256 |> :crypto.hash(id) |> Base.encode16(case: :lower) |> binary_part(0, 16)

  # The 101 names a resumable connection's session: clients learn it before
  # any frame, so a forward that waits for its client to speak still knows.
  defp put_port_session(conn, %{session: session}) when is_binary(session),
    do: put_resp_header(conn, "x-tuist-port-session", session)

  defp put_port_session(conn, _relay), do: conn

  operation(:tunnel_port,
    tags: ["Sandbox ports"],
    summary: "Open a tunnel to a sandbox port.",
    description:
      ~s|Upgrades to a WebSocket that carries many TCP connections to the port on the sandbox's own loopback, like `GET .../ports/:port/connect` for each, so a new connection costs one round trip instead of a new WebSocket. Each binary frame is one message: a kind byte, the client's big-endian 32-bit stream ID, then the payload. The client sends `O` to open a stream (JSON `{"session": "new"}`, or a session ID to resume one, and `connection` to claim a reverse forward's connection), `D` with bytes and `C` to close it. The server answers `S` (JSON `{"session": …}`, null when the host has no sessions) or `E` (JSON with the `status`, `code` and `message` of an error response), then sends `D` and, when the guest side ends, `C`. With a session, `D` carries the host's session records, as on `connect`. When the 101 carries `x-tuist-tunnel-features: early-data`, an open with `"early": true` for a new session may be followed at once by `D` with the client's resume record and first bytes, which reach the host once the stream opens; a host without sessions then answers `E` with `sessions_unsupported` and drops them. Streams open for 10 minutes; later opens answer `tunnel_expired`, and the tunnel closes once its streams end, so the client opens another. macOS and Linux sandboxes forward ports; Linux has no resumable sessions.|,
    operation_id: "tunnelSandboxPort",
    parameters:
      @sandbox_parameters ++
        [
          port: [
            in: :path,
            type: %Schema{type: :integer, minimum: 1, maximum: 65_535},
            required: true,
            description: "The guest port."
          ]
        ],
    responses:
      Map.merge(@error_responses, %{
        switching_protocols: "The WebSocket carrying the tunnel",
        bad_request: {"The sandbox forwards no ports (`ports_unsupported`)", "application/json", Error},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def tunnel_port(%{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id, port: port}} = conn, _params) do
    with_sandbox(conn, account, sandbox_id, fn
      %{platform: :darwin} = sandbox ->
        log_guest_command(conn, sandbox, "port #{port} tunnel")

        conn
        # Clients send a new session's bytes with its open only when the
        # server says it holds them (`TuistWeb.SandboxPortTunnelWebSock`).
        |> put_resp_header("x-tuist-tunnel-features", "early-data")
        |> WebSockAdapter.upgrade(TuistWeb.SandboxPortTunnelWebSock, %{sandbox: sandbox, port: port},
          timeout: to_timeout(minute: 65)
        )
        |> halt()

      _sandbox ->
        sandbox_error(conn, :ports_unsupported)
    end)
  end

  operation(:listen_port,
    tags: ["Sandbox ports"],
    summary: "Listen on a sandbox port.",
    description:
      ~s|A reverse forward, like `ssh -R`: listens on the port on the sandbox's own loopback (`127.0.0.1` and `::1`), resuming the sandbox first, and upgrades to a WebSocket whose binary frames carry newline-delimited JSON: `{"type":"listening"}` once, then `{"type":"connection","id":…}` for each connection a process in the sandbox makes, or `{"type":"error","error":…}` when the port cannot be listened on. Claim each connection within about 50 seconds by opening `GET .../ports/:port/connect?connection=<id>` and connect it wherever you choose; the sandbox never reaches anything itself. Closing this WebSocket stops listening. It keeps the sandbox from pausing for idleness for at most one hour. Only macOS sandboxes listen on ports today; others answer `ports_unsupported`.|,
    operation_id: "listenSandboxPort",
    parameters:
      @sandbox_parameters ++
        [
          port: [
            in: :path,
            type: %Schema{type: :integer, minimum: 1, maximum: 65_535},
            required: true,
            description: "The guest port to listen on."
          ]
        ],
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        switching_protocols: "The WebSocket carrying the reverse forward's announcements",
        bad_request: {"The sandbox forwards no ports (`ports_unsupported`)", "application/json", Error},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def listen_port(%{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id, port: port}} = conn, _params) do
    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      case Sandboxes.open_reverse_port(sandbox, port) do
        {:ok, relay} ->
          log_guest_command(conn, sandbox, "port #{port} reverse forward through #{relay.relay_host}:#{relay.relay_port}")

          conn
          |> WebSockAdapter.upgrade(TuistWeb.SandboxPortWebSock, %{sandbox: sandbox, port: port, relay: relay},
            timeout: to_timeout(minute: 65)
          )
          |> halt()

        {:error, reason} ->
          sandbox_error(conn, reason)
      end
    end)
  end

  @command_schema %Schema{
    title: "SandboxCommand",
    type: :object,
    properties: %{
      id: %Schema{type: :string, format: :uuid},
      command: %Schema{type: :string, description: "The shell script the command runs; argv commands appear quoted."},
      cwd: %Schema{type: :string, nullable: true},
      stdin: %Schema{type: :boolean, description: "Whether stdin stays open for `POST .../stdin`."},
      status: %Schema{
        type: :string,
        enum: ["running", "exited", "timed_out", "cancelled", "lost"],
        description: "`lost` means the command's process is gone without an exit code, such as after the guest restarted."
      },
      exit_code: %Schema{type: :integer, nullable: true},
      started_at: %Schema{type: :string, format: "date-time"},
      deadline_at: %Schema{
        type: :string,
        format: "date-time",
        description: "When the command is killed. A background command has none: it shows 9999-12-31."
      },
      finished_at: %Schema{type: :string, format: "date-time", nullable: true},
      background: %Schema{
        type: :boolean,
        description:
          "Present and true for a background command: it does not keep the sandbox awake, has no deadline, and its status updates when it is read."
      }
    },
    required: [:id, :command, :stdin, :status, :started_at, :deadline_at]
  }

  @started_command_schema %{
    @command_schema
    | title: "SandboxStartedCommand",
      properties:
        Map.merge(@command_schema.properties, %{
          stdout: %Schema{type: :string, description: "With `wait_seconds`: the output so far."},
          stderr: %Schema{type: :string, description: "With `wait_seconds`: the output so far."},
          stdout_offset: %Schema{type: :integer, description: "Where `GET .../logs` continues stdout."},
          stderr_offset: %Schema{type: :integer, description: "Where `GET .../logs` continues stderr."},
          complete: %Schema{type: :boolean, description: "The command ended and all its output is here."}
        })
  }

  @command_log_line_schema %Schema{
    title: "SandboxCommandLogLine",
    description:
      "One line of the ND-JSON log stream. `stdout` and `stderr` lines carry output and `offset`, the byte offset the stream reached, which a reconnect passes back as `stdout_offset` or `stderr_offset`. The last line is `exit`, with the command's final state, or `error`.",
    type: :object,
    properties: %{
      type: %Schema{type: :string, enum: ["stdout", "stderr", "exit", "error"]},
      data: %Schema{type: :string},
      offset: %Schema{type: :integer},
      status: %Schema{type: :string},
      exit_code: %Schema{type: :integer, nullable: true},
      message: %Schema{type: :string},
      code: %Schema{type: :string, description: "An `error` line's machine-readable code, as in error responses."}
    },
    required: [:type]
  }

  @command_parameters @sandbox_parameters ++
                        [command_id: [in: :path, type: :string, required: true, description: "The command identifier."]]

  operation(:start_command,
    tags: ["Sandbox commands"],
    summary: "Start a command.",
    description:
      "Starts the command detached in the sandbox, resuming it first, and answers at once. Stream its output with `GET .../commands/:command_id/logs`. A sandbox runs several commands at once; while any runs, it is not paused for idleness. An agent turn holding the sandbox refuses commands with 409.",
    operation_id: "startSandboxCommand",
    parameters: @sandbox_parameters,
    request_body:
      {"Command params", "application/json",
       %Schema{
         title: "StartSandboxCommand",
         type: :object,
         properties: %{
           command: %Schema{
             type: :string,
             minLength: 1,
             description: "A shell script run with `/bin/bash -l`, or the program to run when `args` is given."
           },
           args: %Schema{
             type: :array,
             items: %Schema{type: :string},
             description: "Run `command` with these arguments directly, without shell interpretation."
           },
           env: %Schema{
             type: :object,
             additionalProperties: %Schema{type: :string},
             description: "Environment variables for the command. Never stored."
           },
           cwd: %Schema{type: :string, description: "Working directory. Defaults to the sandbox's workspace."},
           stdin: %Schema{
             type: :boolean,
             description: "Keep stdin open for `POST .../stdin`. Otherwise the command reads an empty stdin."
           },
           timeout_ms: %Schema{
             type: :integer,
             minimum: 1,
             maximum: 21_600_000,
             description: "Kill the command after this many milliseconds (default one hour)."
           },
           id: %Schema{
             type: :string,
             format: :uuid,
             description:
               "The command's identifier, chosen by the client. A request sent again with the same `id`, such as after a gateway error, answers the command the first one started instead of starting another."
           },
           wait_seconds: %Schema{
             type: :integer,
             minimum: 0,
             maximum: 10,
             description:
               "Wait up to this long for the command to end and answer with its output (`stdout`, `stderr` and their offsets), so a short command needs no `GET .../logs`. When `complete` is false, stream the rest from the offsets."
           },
           background: SandboxSchemas.background_input()
         },
         required: [:command]
       }},
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        bad_request: {"The parameters are invalid", "application/json", Error},
        accepted: {"The command started", "application/json", @started_command_schema},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def start_command(
        %{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id}, body_params: body_params} = conn,
        _params
      ) do
    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      log_guest_command(conn, sandbox, "command")

      params =
        body_params
        |> Map.take([:command, :args, :env, :cwd, :stdin, :timeout_ms, :id, :wait_seconds, :background])
        |> Map.put(:started_by, TuistWeb.Authentication.authenticated_subject(conn))
        |> Map.put(:track_activation, Sandboxes.member_sandbox?(sandbox))

      with {:ok, command} <- Commands.start(sandbox, params),
           {:ok, command} <- with_output(sandbox, command, Map.get(body_params, :wait_seconds)) do
        conn |> put_status(:accepted) |> json(command)
      else
        {:error, reason} -> sandbox_error(conn, reason)
      end
    end)
  end

  # The start's own exec reads a command it started (`complete` set). One sent
  # again with the same id answers without output, so it is read here; a read
  # that fails leaves the output to `GET .../logs`, as for a client that did
  # not wait.
  defp with_output(sandbox, command, wait) when is_integer(wait) and wait > 0 and not is_map_key(command, :complete) do
    case Commands.collect(sandbox, command.id, wait) do
      {:ok, read} ->
        {:ok,
         Map.merge(
           command,
           Map.take(read, [:status, :exit_code, :finished_at, :stdout, :stderr, :stdout_offset, :stderr_offset, :complete])
         )}

      {:error, _reason} ->
        {:ok, command}
    end
  end

  defp with_output(_sandbox, command, _wait), do: {:ok, command}

  operation(:index_commands,
    tags: ["Sandbox commands"],
    summary: "List commands.",
    description: "The 100 most recent commands, newest first. Finished commands are kept for seven days.",
    operation_id: "listSandboxCommands",
    parameters: @sandbox_parameters,
    responses:
      Map.merge(@error_responses, %{
        ok:
          {"Commands", "application/json",
           %Schema{
             title: "SandboxCommands",
             type: :object,
             properties: %{commands: %Schema{type: :array, items: @command_schema}},
             required: [:commands]
           }},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def index_commands(%{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id}} = conn, _params) do
    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      log_guest_command(conn, sandbox, "list commands")
      json(conn, %{commands: Commands.list(sandbox)})
    end)
  end

  operation(:show_command,
    tags: ["Sandbox commands"],
    summary: "Get a command.",
    description: "With `wait_seconds`, waits until the command ends or the time passes.",
    operation_id: "getSandboxCommand",
    parameters:
      @command_parameters ++
        [
          wait_seconds: [
            in: :query,
            type: :integer,
            description: "Wait up to this long for the command to end, at most 50."
          ]
        ],
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        ok: {"Command", "application/json", @command_schema},
        not_found: {"The sandbox or command was not found", "application/json", Error}
      })
  )

  def show_command(%{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id} = params} = conn, _params) do
    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      log_guest_command(conn, sandbox, "show command")

      case Commands.wait(sandbox, params.command_id, Map.get(params, :wait_seconds, 0)) do
        {:ok, command} -> json(conn, command)
        {:error, :not_found} -> not_found(conn, "Command not found.")
        {:error, reason} -> sandbox_error(conn, reason)
      end
    end)
  end

  operation(:stream_command_logs,
    tags: ["Sandbox commands"],
    summary: "Stream a command's output.",
    description:
      "Streams the command's stdout and stderr as newline-delimited JSON (`application/x-ndjson`) from the given byte offsets until the command ends, then a final `exit` line. The server ends a stream after about 50 minutes without an `exit` line; reconnect with the last offsets to continue.",
    operation_id: "streamSandboxCommandLogs",
    parameters:
      @command_parameters ++
        [
          stdout_offset: [in: :query, type: :integer, description: "Byte offset to stream stdout from (default 0)."],
          stderr_offset: [in: :query, type: :integer, description: "Byte offset to stream stderr from (default 0)."]
        ],
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        ok: {"Log lines", "application/x-ndjson", @command_log_line_schema},
        not_found: {"The sandbox or command was not found", "application/json", Error}
      })
  )

  # Each read waits at most this long, which keeps every chunk well inside the
  # ~100 second idle timeout of Cloudflare and other proxies.
  @log_wait_seconds 25
  @log_stream_ms to_timeout(minute: 50)
  # A node's connection drops when its host agent restarts in a rollout or
  # its control Pod is replaced, and comes back within seconds (about 2 s
  # on 2026-12-10). The command and its output stay on the node, so the
  # stream reads again from its offsets instead of ending. Kept short so
  # the stream stays well inside the proxies' idle timeout.
  @log_reconnect_ms to_timeout(second: 20)

  def stream_command_logs(
        %{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id} = params} = conn,
        _params
      ) do
    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      log_guest_command(conn, sandbox, "stream command logs")
      offsets = {Map.get(params, :stdout_offset, 0), Map.get(params, :stderr_offset, 0)}

      # The first read answers before the response starts, so an unknown
      # command or an unreachable sandbox is a plain error status.
      case read_logs(sandbox, params.command_id, offsets, 0) do
        {:ok, read} ->
          conn =
            conn
            |> put_resp_content_type("application/x-ndjson")
            |> put_resp_header("cache-control", "no-store")
            |> put_resp_header("x-accel-buffering", "no")
            |> send_chunked(:ok)

          stream_logs(conn, sandbox, params.command_id, read, System.monotonic_time(:millisecond) + @log_stream_ms)

        {:error, :not_found} ->
          not_found(conn, "Command not found.")

        {:error, reason} ->
          sandbox_error(conn, reason)
      end
    end)
  end

  defp read_logs(sandbox, id, {stdout_offset, stderr_offset}, wait),
    do: Commands.read(sandbox, id, stdout_offset: stdout_offset, stderr_offset: stderr_offset, wait_seconds: wait)

  defp stream_logs(conn, sandbox, id, read, deadline) do
    case send_lines(conn, log_lines(read)) do
      {:ok, conn} ->
        if read.complete or System.monotonic_time(:millisecond) >= deadline,
          do: conn,
          else: continue_logs(conn, sandbox, id, read, deadline)

      # The client went away.
      {:error, _reason} ->
        conn
    end
  end

  defp continue_logs(conn, sandbox, id, read, deadline) do
    offsets = {read.stdout_offset, read.stderr_offset}

    next =
      Nodes.await(
        fn ->
          case read_logs(sandbox, id, offsets, @log_wait_seconds) do
            {:error, reason} = error when reason in [:node_disconnected, :not_connected] -> {:retry, error}
            result -> result
          end
        end,
        @log_reconnect_ms
      )

    case next do
      {:ok, next} ->
        stream_logs(conn, sandbox, id, next, deadline)

      {:error, reason} ->
        %{code: code, message: message} = Query.error(reason)
        message = if reason == :not_found, do: "Command not found.", else: message

        case send_lines(conn, [%{type: "error", message: message, code: code}]) do
          {:ok, conn} -> conn
          # The client went away; the stream already ended for it.
          {:error, _reason} -> conn
        end
    end
  end

  defp log_lines(read) do
    Enum.filter(
      [
        read.stdout != "" && %{type: "stdout", data: read.stdout, offset: read.stdout_offset},
        read.stderr != "" && %{type: "stderr", data: read.stderr, offset: read.stderr_offset},
        read.complete && %{type: "exit", status: read.status, exit_code: read.exit_code}
      ],
      & &1
    )
  end

  defp send_lines(conn, []), do: {:ok, conn}
  defp send_lines(conn, lines), do: chunk(conn, Enum.map(lines, &[JSON.encode!(&1), ?\n]))

  operation(:write_command_stdin,
    tags: ["Sandbox commands"],
    summary: "Write to a command's stdin.",
    description:
      "Appends the data to the stdin of a command started with `stdin: true`. With `close`, ends its stdin after the data.",
    operation_id: "writeSandboxCommandStdin",
    parameters: @command_parameters,
    request_body:
      {"Stdin params", "application/json",
       %Schema{
         title: "WriteSandboxCommandStdin",
         type: :object,
         properties: %{
           data: %Schema{type: :string, format: :byte, description: "Base64-encoded bytes, at most 256 KiB decoded."},
           close: %Schema{type: :boolean, description: "End the command's stdin after the data."},
           offset: %Schema{
             type: :integer,
             minimum: 0,
             description:
               "The number of bytes written to the command's stdin before this write. With it, a write sent again, such as after a gateway error, is appended once, and a write that does not continue stdin is refused with 409."
           }
         }
       }},
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        bad_request: {"The data is not base64 or is too large", "application/json", Error},
        ok: {"Command", "application/json", @command_schema},
        not_found: {"The sandbox or command was not found", "application/json", Error}
      })
  )

  def write_command_stdin(
        %{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id} = params, body_params: body_params} =
          conn,
        _params
      ) do
    # CastAndValidate has already decoded `data` (`format: :byte`) and answered 400 when it is not base64.
    data = Map.get(body_params, :data) || ""

    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      log_guest_command(conn, sandbox, "write command stdin")

      case Commands.write_stdin(
             sandbox,
             params.command_id,
             data,
             Map.get(body_params, :close) == true,
             Map.get(body_params, :offset)
           ) do
        {:ok, command} -> json(conn, command)
        {:error, :not_found} -> not_found(conn, "Command not found.")
        {:error, reason} -> sandbox_error(conn, reason)
      end
    end)
  end

  operation(:cancel_command,
    tags: ["Sandbox commands"],
    summary: "Stop a command.",
    description: "Sends SIGTERM to the command's process group, then SIGKILL after five seconds.",
    operation_id: "cancelSandboxCommand",
    parameters: @command_parameters,
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        ok: {"Command", "application/json", @command_schema},
        not_found: {"The sandbox or command was not found", "application/json", Error}
      })
  )

  def cancel_command(%{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id} = params} = conn, _params) do
    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      log_guest_command(conn, sandbox, "cancel command")

      case Commands.cancel(sandbox, params.command_id) do
        {:ok, command} -> json(conn, command)
        {:error, :not_found} -> not_found(conn, "Command not found.")
        {:error, reason} -> sandbox_error(conn, reason)
      end
    end)
  end

  operation(:create_upload,
    tags: ["Sandboxes"],
    summary: "Create a sandbox upload.",
    description:
      "Returns presigned URLs to the account's object storage: PUT a file to `upload_url` and have a command in the sandbox GET `download_url`, which moves large files much faster than a command's stdin. Both expire at `expires_at`, an hour from now, and the file is deleted soon after.",
    operation_id: "createSandboxUpload",
    parameters: @sandbox_parameters,
    responses:
      Map.merge(@error_responses, %{
        ok:
          {"Upload", "application/json",
           %Schema{
             title: "SandboxUpload",
             type: :object,
             properties: %{
               upload_url: %Schema{type: :string, description: "Presigned URL to PUT the file to."},
               download_url: %Schema{type: :string, description: "Presigned URL to GET the file from in the sandbox."},
               expires_at: %Schema{type: :string, format: :"date-time"}
             },
             required: [:upload_url, :download_url, :expires_at]
           }},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def create_upload(%{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id}} = conn, _params) do
    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      log_guest_command(conn, sandbox, "create upload")
      json(conn, Map.delete(Uploads.create(account, sandbox), :id))
    end)
  end

  # The ingress takes request bodies up to 50 MiB (`proxy-body-size` in
  # infra/helm/tuist); larger files go through `createSandboxUpload`.
  @max_write_bytes 50 * 1024 * 1024

  @file_path_parameter [
    path: [
      in: :query,
      type: %Schema{type: :string, minLength: 1, maxLength: 4096},
      required: true,
      description: "The file's path in the sandbox, absolute or relative to the sandbox's workspace."
    ]
  ]

  operation(:write_file,
    summary: "Write a file in a sandbox.",
    description:
      "Writes the request body, as `application/octet-stream` of at most 50 MiB, to `path` in the sandbox, resuming it first when paused. A `Content-Encoding` other than `identity` is refused, so a compressed body is never written compressed. Missing parent directories are created. The file is replaced atomically, keeping an existing file's owner and mode; a symbolic link is written through, and a file whose owner the sandbox's user cannot keep is rewritten in place, which a failed write can leave partial. A new file belongs to the user `execSandboxCommand` runs as. The bytes travel through the account's storage and the sandbox downloads them with `curl`, which its image must have. Larger files go through `createSandboxUpload`.",
    operation_id: "writeSandboxFile",
    parameters: @sandbox_parameters ++ @file_path_parameter,
    request_body:
      {"The file's content", "application/octet-stream", %Schema{format: :binary, description: "The file's bytes."},
       required: true},
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        ok:
          {"File written", "application/json",
           %Schema{
             title: "SandboxFileWritten",
             type: :object,
             properties: %{
               path: %Schema{type: :string, description: "The path as requested."},
               size: %Schema{type: :integer, description: "The file's size in bytes after the write."}
             },
             required: [:path, :size]
           }},
        bad_request:
          {"The path is invalid or names a directory, or the body has a Content-Encoding", "application/json", Error},
        not_found: {"The sandbox was not found", "application/json", Error},
        request_entity_too_large: {"The body is larger than 50 MiB", "application/json", Error},
        unprocessable_entity: {"The transfer failed in the sandbox or the account's storage", "application/json", Error}
      })
  )

  def write_file(%{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id, path: path}} = conn, _params) do
    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      source = Briefly.create!()

      try do
        with {:ok, conn} <- identity_encoding(conn),
             {:ok, conn} <- receive_body(conn, source) do
          log_guest_command(conn, sandbox, "write file")

          case Files.write(account, sandbox, path, source, &BodyDiskLimiter.release/0) do
            {:ok, written} -> json(conn, written)
            {:error, reason} -> sandbox_error(conn, reason)
          end
        end
      after
        File.rm(source)
        BodyDiskLimiter.release()
      end
    end)
  end

  operation(:read_file,
    summary: "Read a file in a sandbox.",
    description:
      "Responds with the content of the regular file at `path` in the sandbox, of any size, as `application/octet-stream`, resuming the sandbox first when paused. The `x-tuist-file-size` header carries the file's size, which a client compares with the bytes it received to detect a cut transfer. The sandbox uploads the file through the account's storage with `curl`, which its image must have.",
    operation_id: "readSandboxFile",
    parameters: @sandbox_parameters ++ @file_path_parameter,
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        ok: {"The file's content", "application/octet-stream", %Schema{type: :string, format: :binary}},
        bad_request: {"The path is invalid or names a directory", "application/json", Error},
        not_found: {"The sandbox or the file was not found", "application/json", Error},
        unprocessable_entity: {"The transfer failed in the sandbox", "application/json", Error}
      })
  )

  def read_file(%{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id, path: path}} = conn, _params) do
    with_sandbox(conn, account, sandbox_id, fn sandbox ->
      log_guest_command(conn, sandbox, "read file")

      case Files.read(account, sandbox, path, &send_file_content(conn, &1, &2)) do
        {:ok, conn} -> conn
        {:error, reason} -> sandbox_error(conn, reason)
      end
    end)
  end

  defp send_file_content(conn, size, chunks) do
    conn =
      conn
      |> put_resp_content_type("application/octet-stream", nil)
      |> put_resp_header("x-tuist-file-size", Integer.to_string(size))
      |> put_resp_header("cache-control", "no-store")
      |> send_chunked(:ok)

    Enum.reduce_while(chunks, conn, fn data, conn ->
      case chunk(conn, data) do
        {:ok, conn} -> {:cont, conn}
        {:error, _reason} -> {:halt, conn}
      end
    end)
  end

  # The body is written as it arrives, so a compressed one would land
  # compressed in the sandbox.
  defp identity_encoding(conn) do
    if Enum.all?(get_req_header(conn, "content-encoding"), &(String.downcase(String.trim(&1)) in ["", "identity"])) do
      {:ok, conn}
    else
      conn
      |> put_status(:bad_request)
      |> json(%{message: "Send the file's bytes without a Content-Encoding.", code: "invalid_request"})
    end
  end

  defp receive_body(conn, path) do
    with {:disk_full, conn, size} <- File.open!(path, [:write, :binary], fn file -> read_body_into(conn, file, 0) end) do
      File.rm(path)

      # A client still sending when the connection closes may never see the
      # response, so the rest of the body is read first.
      conn
      |> discard_body(@max_write_bytes - size)
      |> put_status(:service_unavailable)
      |> put_resp_header("retry-after", "5")
      |> json(%{message: "The server is receiving too many large files. Retry shortly.", code: "server_busy"})
    end
  end

  defp discard_body(conn, remaining) when remaining > 0 do
    case Plug.Conn.read_body(conn, length: 1_048_576, read_length: 65_536, read_timeout: 30_000) do
      {:more, bytes, conn} when bytes != "" -> discard_body(conn, remaining - byte_size(bytes))
      {:error, _reason} -> conn
      {_status, _bytes, conn} -> conn
    end
  end

  defp discard_body(conn, _remaining), do: conn

  defp read_body_into(conn, file, size) do
    case Plug.Conn.read_body(conn, length: 1_048_576, read_length: 65_536, read_timeout: 30_000) do
      # A file that arrives in one read is small, so the cap never refuses it.
      {:ok, bytes, conn} when size == 0 ->
        :ok = IO.binwrite(file, bytes)
        {:ok, conn}

      {status, bytes, conn} when status in [:ok, :more] ->
        size = size + byte_size(bytes)

        cond do
          size > @max_write_bytes ->
            sandbox_error(conn, :file_too_large)

          BodyDiskLimiter.reserve(byte_size(bytes), RemoteIp.get(conn)) != :ok ->
            {:disk_full, conn, size}

          true ->
            :ok = IO.binwrite(file, bytes)
            if status == :more, do: read_body_into(conn, file, size), else: {:ok, conn}
        end

      {:error, _reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: "The request body could not be read.", code: "invalid_request"})
    end
  end

  operation(:pause,
    tags: ["Sandboxes"],
    summary: "Pause a sandbox.",
    description:
      "Snapshots the VM to the node's disk. Refused with 409 `sandbox_busy` while a worker or an exec runs, or, on a macOS sandbox, while a port connection is open: a port forward or a browser on an exposed port. Commands started with `POST .../commands` do not block a macOS pause: they freeze with the VM and continue when it resumes.",
    operation_id: "pauseSandbox",
    parameters: @sandbox_parameters,
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        ok: {"Sandbox", "application/json", @sandbox_schema},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def pause(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:pause, account, string_keys(params)))

  operation(:resume,
    tags: ["Sandboxes"],
    summary: "Resume a paused sandbox.",
    description:
      "At the account's limit it waits up to 25 seconds for a sandbox to pause or end before it answers 429 `account_limit`; `wait_for_capacity: false` answers at once.",
    operation_id: "resumeSandbox",
    parameters: @sandbox_parameters,
    request_body:
      {"Resume params", "application/json",
       %Schema{title: "ResumeSandbox", type: :object, properties: %{wait_for_capacity: @wait_for_capacity}}},
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        ok: {"Sandbox", "application/json", @sandbox_schema},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def resume(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:resume, account, params |> Map.merge(conn.body_params) |> string_keys()))

  operation(:extend,
    tags: ["Sandboxes"],
    summary: "Extend a sandbox.",
    description:
      "Starts the sandbox's lifetime again from now, with `lifetime_seconds` when given (at most 24 hours). A sandbox created through this API has its running commands cancelled and is paused and archived once its lifetime ends; persistent sandboxes and sandboxes an integration owns have no lifetime and answer 409.",
    operation_id: "extendSandbox",
    parameters: @sandbox_parameters,
    request_body:
      {"Lifetime params", "application/json",
       %Schema{title: "ExtendSandbox", type: :object, properties: %{lifetime_seconds: SandboxSchemas.lifetime()}}},
    responses:
      Map.merge(@error_responses, %{
        ok: {"Sandbox", "application/json", @sandbox_schema},
        bad_request: {"Invalid params", "application/json", Error},
        not_found: {"The sandbox was not found", "application/json", Error},
        conflict: {"The sandbox has no lifetime", "application/json", Error}
      })
  )

  def extend(%{assigns: %{selected_account: account}, body_params: body_params} = conn, params),
    do: respond(conn, Query.run(:extend, account, params |> Map.merge(body_params) |> string_keys()))

  operation(:view,
    tags: ["Sandboxes"],
    summary: "Open a macOS sandbox's live view.",
    description:
      "Starts streaming the sandbox's whole screen and returns a WebSocket that sends it as H.264 and takes mouse, scroll, key, text and paste messages. Connect with `access_token` as the `X-Tuist-Port-Token` header and `token.<stream_token>` as the subprotocol. Opening it resumes a paused sandbox; the stream stops 5 minutes after its last viewer leaves, and opening it again restarts it. `desktop_view_unsupported` (422) for a sandbox that has no screen to show, `desktop_view_unavailable` (409) for one whose image predates live view.",
    operation_id: "openSandboxView",
    parameters: @sandbox_parameters,
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        ok: {"View", "application/json", SandboxSchemas.response(:open_sandbox_view)},
        not_found: {"The sandbox was not found", "application/json", Error},
        unprocessable_entity: {"The sandbox has no screen to show", "application/json", Error}
      })
  )

  # The access token names the caller and the OAuth grant it came through, as
  # the port endpoints' does.
  def view(%{assigns: %{selected_account: account}} = conn, params) do
    viewer =
      Sandboxes.Ports.viewer(
        TuistWeb.Authentication.authenticated_subject(conn),
        TuistWeb.Authentication.get_authorization_token_from_conn(conn)
      )

    with {:ok, sandbox} <- Sandboxes.get_sandbox(account, params[:sandbox_id]),
         do: log_guest_command(conn, sandbox, "live view")

    respond(conn, Query.run(:open_sandbox_view, account, string_keys(params), viewer))
  end

  operation(:update_egress,
    tags: ["Sandboxes"],
    summary: "Change a sandbox's egress policy.",
    description:
      "Replaces a Linux sandbox's egress policy with one of the account's named policies (`egress_policy`), whose rules it copies, or with rules of its own (`egress`; `null` opens it to the internet). A running sandbox gets the new policy at once and loses its connections to destinations it no longer allows; a paused or archived one gets it when it resumes.",
    operation_id: "updateSandboxEgress",
    parameters: @sandbox_parameters,
    request_body:
      {"Egress params", "application/json",
       %{SandboxSchemas.inputs(:update_egress) | title: "UpdateSandboxEgress"}
       |> Map.update!(:properties, &Map.drop(&1, [:account_handle, :sandbox_id]))
       |> Map.put(:required, [])},
    responses:
      Map.merge(@error_responses, %{
        ok: {"Sandbox", "application/json", @sandbox_schema},
        bad_request: {"Invalid params", "application/json", Error},
        not_found: {"The sandbox or egress policy was not found", "application/json", Error},
        conflict: {"The sandbox is not running, paused or archived", "application/json", Error},
        unprocessable_entity: {"The sandbox runs macOS", "application/json", Error},
        service_unavailable: {"The sandbox's host could not take the change", "application/json", Error}
      })
  )

  def update_egress(%{assigns: %{selected_account: account}, body_params: body_params} = conn, params),
    do:
      respond(
        conn,
        Query.run(
          :update_egress,
          account,
          params |> Map.merge(body_params) |> string_keys(),
          TuistWeb.Authentication.authenticated_subject(conn)
        )
      )

  operation(:open_egress,
    tags: ["Sandboxes"],
    summary: "Open a sandbox to the internet.",
    description: "Removes a Linux sandbox's egress policy, as `PUT .../egress` with `egress: null` does.",
    operation_id: "openSandboxEgress",
    parameters: @sandbox_parameters,
    responses:
      Map.merge(@error_responses, %{
        ok: {"Sandbox", "application/json", @sandbox_schema},
        not_found: {"The sandbox was not found", "application/json", Error},
        conflict: {"The sandbox is not running, paused or archived", "application/json", Error},
        unprocessable_entity: {"The sandbox runs macOS", "application/json", Error},
        service_unavailable: {"The sandbox's host could not take the change", "application/json", Error}
      })
  )

  def open_egress(%{assigns: %{selected_account: account}} = conn, params),
    do:
      respond(
        conn,
        Query.run(
          :update_egress,
          account,
          params |> string_keys() |> Map.put("egress", nil),
          TuistWeb.Authentication.authenticated_subject(conn)
        )
      )

  @policy_parameters [
    account_handle: [in: :path, type: :string, required: true],
    policy: [in: :path, type: :string, required: true, description: "The egress policy's name or ID."]
  ]
  @policy_body_drop [:account_handle, :policy]

  operation(:list_egress_policies,
    tags: ["Sandboxes"],
    summary: "List egress policies.",
    description:
      "The account's named egress policies, the default first. Linux sandboxes take one by name (`egress_policy`) and copy its rules. Requires an account member.",
    operation_id: "listSandboxEgressPolicies",
    parameters: @account_parameters,
    responses:
      Map.put(
        @error_responses,
        :ok,
        {"Egress policies", "application/json", SandboxSchemas.response(:list_egress_policies)}
      )
  )

  def list_egress_policies(%{assigns: %{selected_account: account}} = conn, _params),
    do: respond(conn, Query.run(:list_egress_policies, account, %{}))

  operation(:show_egress_policy,
    tags: ["Sandboxes"],
    summary: "Get an egress policy.",
    description: "One of the account's named egress policies, by name or ID. Requires an account member.",
    operation_id: "getSandboxEgressPolicy",
    parameters: @policy_parameters,
    responses:
      Map.merge(@error_responses, %{
        ok: {"Egress policy", "application/json", SandboxSchemas.egress_policy()},
        not_found: {"The egress policy was not found", "application/json", Error}
      })
  )

  def show_egress_policy(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:show_egress_policy, account, string_keys(params)))

  operation(:create_egress_policy,
    tags: ["Sandboxes"],
    summary: "Create an egress policy.",
    description:
      "Adds a named egress policy. `default: true` makes it the policy new Linux sandboxes, those of agent sessions and Amp orbs included, get when they name none, replacing the previous default. Requires an account admin.",
    operation_id: "createSandboxEgressPolicy",
    parameters: @account_parameters,
    request_body:
      {"Egress policy", "application/json",
       %{SandboxSchemas.inputs(:create_egress_policy) | title: "CreateSandboxEgressPolicy"}
       |> Map.update!(:properties, &Map.delete(&1, :account_handle))
       |> Map.update!(:required, &List.delete(&1, :account_handle)), required: true},
    responses:
      Map.merge(@error_responses, %{
        created: {"Egress policy", "application/json", SandboxSchemas.egress_policy()},
        bad_request: {"Invalid policy", "application/json", Error},
        conflict: {"The account holds the most policies it may", "application/json", Error}
      })
  )

  def create_egress_policy(%{assigns: %{selected_account: account}, body_params: body} = conn, _params) do
    case Query.run(:create_egress_policy, account, string_keys(body), TuistWeb.Authentication.authenticated_subject(conn)) do
      {:ok, policy} -> conn |> put_status(:created) |> json(policy)
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  operation(:update_egress_policy,
    tags: ["Sandboxes"],
    summary: "Update an egress policy.",
    description:
      "Changes a named egress policy's name, rules or default flag; only the fields given change. Sandboxes already created keep the rules they copied; only sandboxes created afterwards get the new ones. Requires an account admin.",
    operation_id: "updateSandboxEgressPolicy",
    parameters: @policy_parameters,
    request_body:
      {"Egress policy", "application/json",
       %{SandboxSchemas.inputs(:update_egress_policy) | title: "UpdateSandboxEgressPolicy"}
       |> Map.update!(:properties, &Map.drop(&1, @policy_body_drop))
       |> Map.update!(:required, &(&1 -- @policy_body_drop)), required: true},
    responses:
      Map.merge(@error_responses, %{
        ok: {"Egress policy", "application/json", SandboxSchemas.egress_policy()},
        bad_request: {"Invalid policy", "application/json", Error},
        not_found: {"The egress policy was not found", "application/json", Error}
      })
  )

  def update_egress_policy(%{assigns: %{selected_account: account}, body_params: body} = conn, params),
    do:
      respond(
        conn,
        Query.run(
          :update_egress_policy,
          account,
          params |> Map.merge(body) |> string_keys(),
          TuistWeb.Authentication.authenticated_subject(conn)
        )
      )

  operation(:delete_egress_policy,
    tags: ["Sandboxes"],
    summary: "Delete an egress policy.",
    description:
      "Deletes a named egress policy. Sandboxes and snapshots created with it keep the rules they copied. Requires an account admin.",
    operation_id: "deleteSandboxEgressPolicy",
    parameters: @policy_parameters,
    responses:
      Map.merge(@error_responses, %{
        ok: {"The deleted egress policy", "application/json", SandboxSchemas.egress_policy()},
        not_found: {"The egress policy was not found", "application/json", Error}
      })
  )

  def delete_egress_policy(%{assigns: %{selected_account: account}} = conn, params),
    do:
      respond(
        conn,
        Query.run(
          :delete_egress_policy,
          account,
          string_keys(params),
          TuistWeb.Authentication.authenticated_subject(conn)
        )
      )

  operation(:egress_log,
    tags: ["Sandboxes"],
    summary: "Read a sandbox's egress log.",
    description:
      "What a sandbox with an egress policy looked up and connected to since `since` (default the last 24 hours, at most 30 days back), summed by destination and verdict: `allowed`, `denied`, or `observed`, which observe mode let through but enforcing would refuse. Also returns `suggested_egress`, the policy plus what observe mode let through, and `new_destinations`, the destinations no sandbox in the account had reached before this one was created.",
    operation_id: "getSandboxEgressLog",
    parameters: SandboxSchemas.parameters(:egress_log),
    responses:
      Map.merge(@error_responses, %{
        ok: {"Egress log", "application/json", SandboxSchemas.response(:egress_log)},
        bad_request: {"Invalid params", "application/json", Error},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def egress_log(%{assigns: %{selected_account: account}} = conn, params) do
    with_sandbox(conn, account, params.sandbox_id, fn sandbox ->
      log_guest_command(conn, sandbox, "egress log")
      respond(conn, Query.run(:egress_log, account, string_keys(params)))
    end)
  end

  operation(:delete,
    tags: ["Sandboxes"],
    summary: "Delete a sandbox.",
    operation_id: "deleteSandbox",
    parameters: @sandbox_parameters,
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        no_content: "The sandbox was deleted",
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def delete(%{assigns: %{selected_account: account}} = conn, params) do
    case Query.run(:delete, account, string_keys(params)) do
      {:ok, _deleted} -> send_resp(conn, :no_content, "")
      error -> respond(conn, error)
    end
  end

  operation(:archive,
    tags: ["Sandboxes"],
    summary: "Archive a paused sandbox.",
    description:
      "Queues moving the paused sandbox's disks to object storage, which frees them on its node. The sandbox stays `paused` until the upload completes and then becomes `archived`; resuming restores it.",
    operation_id: "archiveSandbox",
    parameters: @sandbox_parameters,
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        accepted: {"Sandbox", "application/json", @sandbox_schema},
        not_found: {"The sandbox was not found", "application/json", Error}
      })
  )

  def archive(%{assigns: %{selected_account: account}} = conn, params) do
    case Query.run(:archive, account, string_keys(params)) do
      {:ok, sandbox} -> conn |> put_status(:accepted) |> json(sandbox)
      error -> respond(conn, error)
    end
  end

  operation(:list_snapshots,
    tags: ["Sandbox snapshots"],
    summary: "List snapshots.",
    description: "The account's snapshots of its sandboxes, newest first, until each expires or is deleted.",
    operation_id: "listSandboxSnapshots",
    parameters: SandboxSchemas.parameters(:list_snapshots),
    responses:
      Map.merge(@error_responses, %{
        ok: {"Snapshots", "application/json", SandboxSchemas.response(:list_snapshots)},
        bad_request: {"Invalid pagination", "application/json", Error}
      })
  )

  def list_snapshots(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:list_snapshots, account, string_keys(params)))

  operation(:show_snapshot,
    tags: ["Sandbox snapshots"],
    summary: "Get a snapshot.",
    operation_id: "getSandboxSnapshot",
    parameters: SandboxSchemas.parameters(:show_snapshot),
    responses:
      Map.merge(@error_responses, %{
        ok: {"Snapshot", "application/json", SandboxSchemas.response(:show_snapshot)},
        not_found: {"Snapshot not found", "application/json", Error}
      })
  )

  def show_snapshot(%{assigns: %{selected_account: account}} = conn, params),
    do: respond(conn, Query.run(:show_snapshot, account, string_keys(params)))

  operation(:create_snapshot,
    tags: ["Sandbox snapshots"],
    summary: "Snapshot a sandbox.",
    description:
      "Saves the sandbox's disks (its root file system and workspace, not its memory) as a snapshot that new sandboxes are created from with `snapshot_id`, and answers once it is saved. A running sandbox is paused for the save and resumed right after: a Linux sandbox's processes carry on, while a running Mac restarts and loses its processes. The sandbox itself is unchanged. Snapshots are kept until `expires_in_seconds` passes (a week by default, at most 30 days) or they are deleted; an account holds at most 20. Only sandboxes created through this API can be snapshotted, by callers who can run commands in them.",
    operation_id: "createSandboxSnapshot",
    parameters: @sandbox_parameters,
    request_body:
      {"Snapshot params", "application/json",
       %{SandboxSchemas.inputs(:create_snapshot) | title: "CreateSandboxSnapshot"}
       |> Map.update!(:properties, &Map.drop(&1, [:account_handle, :sandbox_id]))
       |> Map.update!(:required, &(&1 -- [:account_handle, :sandbox_id]))},
    responses:
      @error_responses
      |> Map.merge(@node_error_responses)
      |> Map.merge(%{
        created: {"Snapshot", "application/json", SandboxSchemas.response(:create_snapshot)},
        bad_request: {"Invalid params", "application/json", Error},
        not_found: {"The sandbox was not found", "application/json", Error},
        unprocessable_entity: {"This server stores no snapshots", "application/json", Error}
      })
  )

  def create_snapshot(%{assigns: %{selected_account: account}, body_params: body} = conn, params) do
    params = params |> Map.merge(body) |> string_keys()

    # A snapshot copies everything the guest holds, so it is logged like an exec.
    with {:ok, sandbox} <- Sandboxes.get_sandbox(account, params["sandbox_id"]),
         do: log_guest_command(conn, sandbox, "snapshot")

    case Query.run(:create_snapshot, account, params, TuistWeb.Authentication.authenticated_subject(conn)) do
      {:ok, snapshot} -> conn |> put_status(:created) |> json(snapshot)
      error -> respond(conn, error)
    end
  end

  operation(:delete_snapshot,
    tags: ["Sandbox snapshots"],
    summary: "Delete a snapshot.",
    description: "Sandboxes created from it keep their files.",
    operation_id: "deleteSandboxSnapshot",
    parameters: SandboxSchemas.parameters(:delete_snapshot),
    responses:
      Map.merge(@error_responses, %{
        no_content: "The snapshot was deleted",
        not_found: {"Snapshot not found", "application/json", Error}
      })
  )

  def delete_snapshot(%{assigns: %{selected_account: account}} = conn, params) do
    case Query.run(:delete_snapshot, account, string_keys(params), TuistWeb.Authentication.authenticated_subject(conn)) do
      {:ok, _deleted} -> send_resp(conn, :no_content, "")
      error -> respond(conn, error)
    end
  end

  # CastAndValidate casts the params to atom keys; Query takes the string
  # keys MCP tools receive.
  defp string_keys(params), do: Map.new(params, fn {key, value} -> {to_string(key), value} end)

  defp respond(conn, {:ok, data}), do: json(conn, data)
  defp respond(conn, {:error, reason}), do: sandbox_error(conn, reason)

  defp with_sandbox(conn, account, sandbox_id, fun) do
    case Sandboxes.get_sandbox(account, sandbox_id) do
      {:ok, sandbox} -> fun.(sandbox)
      {:error, :not_found} -> not_found(conn, "Sandbox not found.")
    end
  end

  defp not_found(conn, message), do: conn |> put_status(:not_found) |> json(%{message: message, code: "not_found"})

  # Setup scripts run in every sandbox and prebuild of the environment, so a
  # change to one is logged with its author and the stored script's hash,
  # never its text.
  defp log_setup_scripts(conn, agent_environment, attrs) do
    changes =
      for field <- [:setup_script, :macos_setup_script], Map.has_key?(attrs, field) do
        case Map.fetch!(agent_environment, field) do
          script when is_binary(script) and script != "" ->
            "#{field} sha256 #{:sha256 |> :crypto.hash(script) |> Base.encode16(case: :lower)}"

          _ ->
            "#{field} cleared"
        end
      end

    if changes != [] do
      Sandboxes.log_account_action(
        agent_environment.account_id,
        "agent environment #{agent_environment.id} #{Enum.join(changes, ", ")}",
        TuistWeb.Authentication.authenticated_subject(conn),
        TuistWeb.Authentication.get_authorization_token_from_conn(conn)
      )
    end
  end

  defp audit(result, conn, action, account) do
    Query.audit(
      result,
      action,
      account,
      TuistWeb.Authentication.authenticated_subject(conn),
      TuistWeb.Authentication.get_authorization_token_from_conn(conn)
    )
  end

  defp log_guest_command(conn, sandbox, kind) do
    Sandboxes.log_guest_action(
      sandbox,
      kind,
      TuistWeb.Authentication.authenticated_subject(conn),
      TuistWeb.Authentication.get_authorization_token_from_conn(conn)
    )
  end

  # A member sandbox's commands share one guest user and home, so a session
  # one caller's command stored, or code one planted, reaches the next: only
  # callers whose cache access covers what its guest may hold reach inside
  # (`CommandCredentials.guest_access?/2`).
  #
  # A sandbox that serves an agent environment, an Amp Orb, a provider
  # environment or remote execution runs someone's session: its guest holds
  # their checkout and the integration's credentials, such as a Claude Code
  # session's work order. Every member manages it, but only account
  # administrators reach inside it. An account token is never an
  # administrator, which also keeps the `account:sandboxes:write` grant a
  # Claude Code session or an Orb exchanges out of everyone else's sessions.
  #
  # A simulator's Mac or an emulator's host is reached only through the
  # simulator actions (`require_simulator_guest_access/2`).
  defp require_guest_access(%{assigns: %{selected_account: account}, params: %{sandbox_id: sandbox_id}} = conn, _opts) do
    with {:ok, sandbox} <- Sandboxes.get_sandbox(account, sandbox_id),
         reason when not is_nil(reason) <-
           if(sandbox.simulator_host, do: :simulator_host, else: guest_denial(conn, account, sandbox)) do
      conn |> sandbox_error(reason) |> halt()
    else
      _ -> conn
    end
  end

  # The checks of `require_guest_access/2`, on the simulator's Mac, which is
  # logged like an `exec` there with the action alone, never its input. A
  # paused simulator has no Mac to judge, so it is restored first
  # (`Simulators.wake/2`); one still restoring is answered as such, never
  # let through unchecked.
  defp require_simulator_guest_access(
         %{assigns: %{selected_account: account}, params: %{simulator_id: simulator_id}} = conn,
         _opts
       ) do
    with {:ok, simulator} <- Simulators.get(account, simulator_id),
         {:ok, simulator} <- wake_simulator(simulator),
         {:ok, sandbox} <- Sandboxes.get_sandbox(account, simulator.sandbox_id) do
      case guest_denial(conn, account, sandbox) do
        nil ->
          log_guest_command(conn, sandbox, conn |> action_name() |> Atom.to_string() |> String.replace("_", " "))
          conn

        reason ->
          conn |> sandbox_error(reason) |> halt()
      end
    else
      {:wake_failed, reason} -> conn |> sandbox_error(reason) |> halt()
      _ -> conn
    end
  end

  defp wake_simulator(simulator) do
    case Simulators.wake(simulator) do
      {:ok, simulator} -> {:ok, simulator}
      {:error, reason} -> {:wake_failed, reason}
    end
  end

  defp guest_denial(conn, account, sandbox) do
    subject = TuistWeb.Authentication.authenticated_subject(conn)

    cond do
      not Sandboxes.creator_access?(subject, sandbox) ->
        :creator_only

      not Sandboxes.member_sandbox?(sandbox) and
          Tuist.Authorization.authorize(:account_sandbox_settings_update, subject, account) != :ok ->
        :integration_sandbox

      Sandboxes.member_sandbox?(sandbox) and not CommandCredentials.guest_access?(subject, sandbox) ->
        :guest_grant_exceeded

      true ->
        nil
    end
  end

  # `Query.error/1` decides the status, the code and the `retry-after`.
  defp sandbox_error(conn, reason) do
    %{status: status, code: code, message: message} = error = Query.error(reason)

    conn
    |> retry_after(error)
    |> put_status(status)
    |> json(%{message: message, code: code})
  end

  defp retry_after(conn, %{retry_after: seconds}), do: put_resp_header(conn, "retry-after", "#{seconds}")
  defp retry_after(conn, _error), do: conn

  defp serialize_agent_environment(%AgentEnvironment{} = agent_environment) do
    agent_environment
    |> Map.take([
      :id,
      :kind,
      :anthropic_environment_id,
      :name,
      :platform,
      :template,
      :xcode_version,
      :account_image_id,
      :egress_policy_id,
      :vcpus,
      :memory_mb,
      :workspace_gb,
      :max_idle_seconds,
      :pause_grace_seconds,
      :enabled,
      :anthropic_organization_id,
      :anthropic_workspace_id,
      :anthropic_service_account_id,
      :anthropic_federation_rule_id,
      :anthropic_agent_id,
      :agent_model,
      :agent_system_prompt,
      :setup_script,
      :macos_setup_script,
      :inserted_at,
      :updated_at
    ])
    |> Map.put(:environment_id, agent_environment.anthropic_environment_id)
    |> Map.put(:has_api_key, is_binary(agent_environment.anthropic_api_key))
    |> Map.put(:federation_issuer_url, Federation.issuer(agent_environment.account_id))
    |> Map.put(:federation_subject, Federation.subject(agent_environment))
  end
end
