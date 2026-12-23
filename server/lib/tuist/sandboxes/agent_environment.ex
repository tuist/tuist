defmodule Tuist.Sandboxes.AgentEnvironment do
  @moduledoc """
  An Anthropic self-hosted environment connected to an account, served
  with one sandbox per session from the template and shape stored here.
  `environment_key` is Cloak-encrypted at rest via `Tuist.Vault.Binary`.

  `kind` says which product the environment belongs to. A `:managed_agents`
  environment (`env_...`) is polled by the server with its environment key.
  A `:claude_code` environment (`ccpool_...`, a Claude Code cloud
  environment) stores its environment secret in `environment_key`; a
  provider workload runs its on-demand orchestrator, and each session's
  runner starts in the session's sandbox (`Tuist.Sandboxes.ClaudeCodeRunners`).
  Its `max_idle_seconds` is how long an idle session keeps its runner, and
  its optional `setup_script` makes a repository's sandboxes repo-ready: a
  builder sandbox runs it on the repository and saves the disks, and new
  sessions boot from that snapshot (`Tuist.Sandboxes.ClaudeCodeSnapshots`).
  A Linux one's optional `macos_setup_script` does the same for the Macs its
  sessions create with the `create_sandbox` MCP tool for a repository.

  A `:repository_setup` (`Tuist.Sandboxes.RepositorySetups`) is no Anthropic
  environment: it holds one `repository` and, as `macos_setup_script`, the
  command that runs the `prebuild` its `tuist.toml` names, which prepares the
  Macs any caller of the sandbox API creates for it the same way. No Claude
  Code or Managed Agents code reads it.

  `anthropic_api_key` (also Cloak-encrypted) is the organization API key
  the server uses to start sessions on the environment. Instead of a key, an
  environment can carry the four Workload Identity Federation ids
  (`anthropic_organization_id`, `anthropic_workspace_id`,
  `anthropic_service_account_id`, `anthropic_federation_rule_id`), all or
  none; the server then exchanges Tuist-signed tokens for short-lived ones
  (`Tuist.Sandboxes.Anthropic.Federation`). `anthropic_agent_id`
  caches the agent Tuist created for `agent_model` and `agent_system_prompt`;
  changing either clears the cache so the next session creates a new one.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Images.Image
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Xcode
  alias Tuist.Vault.Binary

  @derive {Inspect, except: [:environment_key, :anthropic_api_key]}
  schema "sandbox_agent_environments" do
    field :kind, Ecto.Enum,
      values: [:managed_agents, :claude_code, :gemini_managed_agents, :repository_setup],
      default: :managed_agents

    field :anthropic_environment_id, :string
    field :environment_key, Binary, redact: true
    field :anthropic_api_key, Binary, redact: true
    field :anthropic_organization_id, :string
    field :anthropic_workspace_id, :string
    field :anthropic_service_account_id, :string
    field :anthropic_federation_rule_id, :string
    field :anthropic_agent_id, :string
    field :agent_model, :string, default: "claude-sonnet-5"
    field :agent_system_prompt, :string
    field :setup_script, :string
    field :macos_setup_script, :string
    field :repository, :string
    field :name, :string
    field :platform, Ecto.Enum, values: [:linux, :darwin], default: :linux
    field :template, :string, default: "default"
    # The Xcode a macOS environment's sandboxes boot; nil is the default
    # Xcode. `template` follows it (`Tuist.Sandboxes.Xcode`).
    field :xcode_version, :string
    # A `:repository_setup` row only: the macOS release its repository's
    # `tuist.toml` pins next to `xcode_version` (`Tuist.Sandboxes.RepositorySetups`).
    field :os_version, :string
    field :vcpus, :integer, default: 2
    field :memory_mb, :integer, default: 4096
    field :workspace_gb, :integer, default: 10
    field :max_idle_seconds, :integer, default: 30
    field :pause_grace_seconds, :integer, default: 30
    field :enabled, :boolean, default: true

    belongs_to :account, Account
    # A Linux environment's sessions boot this converted account image, whose
    # template (`img-<sha256>`) `template` then holds
    # (`Tuist.Sandboxes.create_agent_environment/2`). While an environment selects
    # it, the image keeps its sandbox artifact (`Tuist.Images.CleanupBuildWorker`).
    belongs_to :account_image, Image, type: UUIDv7
    # The egress policy a Linux environment's new sandboxes get; nil is the
    # account's default (`Tuist.Sandboxes.EgressPolicies.agent_attrs/2`).
    field :egress_policy_id, Ecto.UUID

    timestamps(type: :utc_datetime)
  end

  @federation_fields [
    :anthropic_organization_id,
    :anthropic_workspace_id,
    :anthropic_service_account_id,
    :anthropic_federation_rule_id
  ]

  def federation_fields, do: @federation_fields

  # The script travels as one argument of the guest command, and Linux caps
  # a single argument at 128 KiB.
  @setup_script_max_bytes 65_536

  def create_changeset(agent_environment, attrs) do
    agent_environment
    |> cast(attrs, [
      :kind,
      :platform,
      :account_id,
      :anthropic_environment_id,
      :environment_key,
      :anthropic_api_key,
      :agent_model,
      :agent_system_prompt,
      :setup_script,
      :macos_setup_script,
      :name,
      :anthropic_organization_id,
      :anthropic_workspace_id,
      :anthropic_service_account_id,
      :anthropic_federation_rule_id,
      :template,
      :xcode_version,
      :vcpus,
      :memory_mb,
      :workspace_gb,
      :max_idle_seconds,
      :pause_grace_seconds,
      :enabled,
      :account_image_id,
      :egress_policy_id
    ])
    |> foreign_key_constraint(:account_image_id)
    |> validate_required([:account_id, :anthropic_environment_id, :environment_key, :template, :agent_model])
    |> validate_inclusion(:kind, [:managed_agents, :claude_code, :gemini_managed_agents])
    |> validate_egress_policy()
    |> validate_length(:anthropic_environment_id, min: 1, max: 255)
    |> validate_environment_id()
    |> validate_length(:environment_key, min: 1)
    |> validate_agent_fields()
    |> validate_length(:name, max: 100)
    |> validate_format(:template, ~r/^[a-z0-9]([-a-z0-9]*[a-z0-9])?$/)
    |> Xcode.validate()
    |> Sandbox.validate_shape()
    |> validate_number(:max_idle_seconds, greater_than: 0, less_than_or_equal_to: 3600)
    |> validate_number(:pause_grace_seconds, greater_than_or_equal_to: 0, less_than_or_equal_to: 3600)
    |> unique_constraint(:anthropic_environment_id)
  end

  def update_changeset(agent_environment, attrs) do
    agent_environment
    |> cast(attrs, [
      :anthropic_api_key,
      :agent_model,
      :agent_system_prompt,
      :setup_script,
      :macos_setup_script,
      :account_image_id,
      :egress_policy_id,
      :xcode_version | @federation_fields
    ])
    |> foreign_key_constraint(:account_image_id)
    |> validate_required([:agent_model])
    |> validate_egress_policy()
    |> validate_agent_fields()
    |> Xcode.validate()
    |> put_xcode_template()
    |> reset_cached_agent()
  end

  @doc """
  A repository setup: the account, the repository's connected `owner/name`
  and the command that runs its committed `prebuild`. Its Macs take the default macOS shape and pick
  their Xcode when they are created.
  """
  def repository_setup_changeset(agent_environment, attrs) do
    agent_environment
    |> cast(attrs, [:account_id, :repository, :macos_setup_script, :setup_script, :xcode_version, :os_version])
    |> put_change(:kind, :repository_setup)
    |> put_change(:platform, :darwin)
    |> put_change(:template, Xcode.template(nil))
    |> then(&put_change(&1, :name, get_field(&1, :repository)))
    |> validate_required([:account_id, :repository])
    |> validate_setup_command()
    |> validate_length(:macos_setup_script, max: @setup_script_max_bytes, count: :bytes)
    |> validate_length(:setup_script, max: @setup_script_max_bytes, count: :bytes)
    |> unique_constraint([:account_id, :repository], name: :sandbox_agent_environments_repository_setup_index)
  end

  # A repository setup runs a committed `prebuild` on macOS
  # (`macos_setup_script`), on Linux (`setup_script`), or both.
  defp validate_setup_command(changeset) do
    if get_field(changeset, :macos_setup_script) in [nil, ""] and get_field(changeset, :setup_script) in [nil, ""],
      do: add_error(changeset, :macos_setup_script, "or setup_script is required"),
      else: changeset
  end

  # A changed Xcode changes the template the environment's next sandboxes
  # boot. Sandboxes it already has keep theirs.
  defp put_xcode_template(%Ecto.Changeset{valid?: true} = changeset) do
    case fetch_change(changeset, :xcode_version) do
      {:ok, version} -> put_change(changeset, :template, Xcode.template(version))
      :error -> changeset
    end
  end

  defp put_xcode_template(changeset), do: changeset

  @doc """
  Validates the four federation ids on their own, all required, for the
  dashboard's connect flow, which checks them before the environment exists.
  """
  def federation_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, @federation_fields)
    |> validate_required(@federation_fields)
    |> validate_federation_fields()
  end

  def cache_agent_changeset(agent_environment, anthropic_agent_id) do
    change(agent_environment, anthropic_agent_id: anthropic_agent_id)
  end

  # Claude Code names its environments `ccpool_...`, so one cannot be
  # connected as another kind. Gemini environment IDs are bare resource
  # identifiers without path traversal segments or `environments/` prefix.
  @valid_gemini_environment_id ~r/\A[a-zA-Z0-9._:-]+\z/

  defp validate_environment_id(changeset) do
    kind = get_field(changeset, :kind)

    validate_change(changeset, :anthropic_environment_id, fn :anthropic_environment_id, id ->
      if valid_environment_id?(kind, id),
        do: [],
        else: [anthropic_environment_id: "does not name a #{kind} environment"]
    end)
  end

  defp valid_environment_id?(:claude_code, id), do: String.starts_with?(id, "ccpool_")

  defp valid_environment_id?(:gemini_managed_agents, id) do
    not String.starts_with?(id, "ccpool_") and id not in [".", ".."] and not String.contains?(id, "..") and
      Regex.match?(@valid_gemini_environment_id, id)
  end

  defp valid_environment_id?(_kind, id), do: not String.starts_with?(id, "ccpool_")

  defp validate_agent_fields(changeset) do
    changeset
    |> validate_length(:anthropic_api_key, min: 1)
    |> validate_length(:agent_model, min: 1, max: 255)
    |> validate_length(:agent_system_prompt, max: 100_000)
    |> validate_length(:setup_script, max: @setup_script_max_bytes, count: :bytes)
    |> validate_length(:macos_setup_script, max: @setup_script_max_bytes, count: :bytes)
    |> validate_setup_script()
    |> validate_macos_setup_script()
    |> validate_federation_fields()
  end

  # Only Claude Code runners start from a repository's snapshot.
  defp validate_setup_script(changeset) do
    if get_field(changeset, :setup_script) in [nil, ""] or get_field(changeset, :kind) == :claude_code,
      do: changeset,
      else: add_error(changeset, :setup_script, "is only supported by Claude Code environments")
  end

  # A macOS session builds on its own Mac; only a Linux session creates one
  # through `create_sandbox`. A repository setup holds nothing else.
  defp validate_macos_setup_script(changeset) do
    if get_field(changeset, :macos_setup_script) in [nil, ""] or
         get_field(changeset, :kind) == :repository_setup or
         (get_field(changeset, :kind) == :claude_code and get_field(changeset, :platform) == :linux),
       do: changeset,
       else: add_error(changeset, :macos_setup_script, "is only supported by Linux Claude Code environments")
  end

  # macOS sandboxes follow no egress policy yet.
  defp validate_egress_policy(changeset) do
    if get_change(changeset, :egress_policy_id) && get_field(changeset, :platform) != :linux,
      do: add_error(changeset, :egress_policy_id, "is only available for Linux environments"),
      else: EgressPolicies.validate_choice(changeset)
  end

  # The token exchange needs every id, so a partial set is rejected rather
  # than left to fail on the first session.
  defp validate_federation_fields(changeset) do
    changeset =
      if Enum.any?(@federation_fields, &get_field(changeset, &1)),
        do: validate_required(changeset, @federation_fields, message: "is required with the other federation ids"),
        else: changeset

    changeset
    |> validate_format(:anthropic_organization_id, ~r/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i,
      message: "must be the organization's UUID"
    )
    |> validate_format(:anthropic_workspace_id, ~r/^wrkspc_[A-Za-z0-9_-]+$/, message: "must be a wrkspc_ id")
    |> validate_format(:anthropic_service_account_id, ~r/^svac_[A-Za-z0-9_-]+$/, message: "must be a svac_ id")
    |> validate_format(:anthropic_federation_rule_id, ~r/^fdrl_[A-Za-z0-9_-]+$/, message: "must be a fdrl_ id")
  end

  defp reset_cached_agent(changeset) do
    if changed?(changeset, :agent_model) or changed?(changeset, :agent_system_prompt) do
      put_change(changeset, :anthropic_agent_id, nil)
    else
      changeset
    end
  end
end
