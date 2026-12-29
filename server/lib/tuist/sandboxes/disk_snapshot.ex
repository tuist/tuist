defmodule Tuist.Sandboxes.DiskSnapshot do
  @moduledoc """
  A copy of a paused sandbox's rootfs and workspace disks, kept on the
  node that held the sandbox (`node_name`). New Amp Orbs of the same project
  are created from it instead of the template, so they skip the project's
  setup.

  `amp_snapshot_id` is the identifier Amp chooses (`ORB_SNAPSHOT_ID`); the
  row id names the copy on the node. A newer save under the same Amp
  identifier supersedes the older copies.

  A Claude Code repository snapshot has no Amp identifier: it is keyed by
  its `agent_environment`, `repository` (`owner/name`) and the SHA-256 of
  the environment's setup script it ran (`Tuist.Sandboxes.ClaudeCodeSnapshots`),
  per `template`. Its build is a row of that key in state `building`, with no
  node and the same id as its builder sandbox, which becomes `failed` when the
  build fails; at most one of either exists per key. A `darwin` snapshot of a
  Linux environment ran its macOS setup script, for the Macs its sessions
  create.

  `platform` is the OS of the sandbox it was saved from. A macOS host keeps
  its snapshots as stopped Tart VMs whose overlay holds only what the guest
  wrote, measured as `disk_bytes`; they are archived and copied like Linux
  ones, but only onto hosts running the image they were saved from. A
  Linux snapshot's `disk_bytes` is the blocks its source's rootfs and
  workspace allocated when the save measured them, which it reserves on
  its node instead of its ceiling (`DiskSnapshots.save/2`).

  A user snapshot is one an account took of its own sandbox through the API
  (`Tuist.Sandboxes.snapshot/3`): it has an `expires_at`, which neither Amp's
  nor Claude Code's have, an optional `name`, the source's `guest_grant`, which
  a sandbox created from it inherits, and its creator. Nothing supersedes it,
  and it is deleted at its expiry or by its account, not after a spell unused.

  A Linux snapshot can also keep its source's memory image (`memory_mb`
  set, `DiskSnapshots.save_user/3` with `memory: true`): a sandbox of its
  shape (`vcpus`, `memory_mb`) created from it on its node restores that
  memory, so the source's processes keep running in it, instead of cold
  booting the disks. `memory_bytes` is what the image allocates there, and
  `disk_bytes` counts it too. Its archive and copies on other nodes hold
  the disks only.

  Once ready, a Linux copy is also uploaded to object storage (the `archive_*`
  fields, like a sandbox archive's) so any node can create a sandbox from
  it. An archived snapshot whose node copy is gone keeps its row with a
  nil `node_name`.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.User
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Sandbox

  @states [:building, :failed, :saving, :ready]

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "sandbox_disk_snapshots" do
    field :amp_snapshot_id, :string
    field :lineage_id, :string
    field :node_name, :string
    field :template, :string
    field :template_tag, :string
    # What the rootfs was built from apart from the tools drive's binaries,
    # as the node reported for `template_tag` (sandboxd's TemplateInfo).
    # A template of another tag with the same source boots the snapshot
    # with its own guest binaries.
    field :rootfs_source, :string
    field :workspace_gb, :integer
    field :state, Ecto.Enum, values: @states, default: :saving
    field :last_used_at, :utc_datetime
    field :archive_store, :string
    field :archive_key, :string
    field :archive_upload_id, :string
    field :archive_bytes, :integer
    field :archive_sha256, :string
    # `%{"key_version" => v, "id" => id}` of a sealed archive (`Archives`).
    field :archive_seal, :map
    # `%{"tail_offset" => o, "tail_sha256" => s}` of an archive whose disks
    # are chunked ahead of its disk stream (`"lazy_disks" => true`) or whose
    # memory image is (`"compat"`, the nodes that restore it warm; `Archives`).
    field :archive_tail, :map
    field :archived_at, :utc_datetime
    field :archive_attempted_at, :utc_datetime
    field :repository, :string
    field :setup_sha256, :string
    field :platform, Ecto.Enum, values: [:linux, :darwin], default: :linux
    field :disk_bytes, :integer
    # The commit of the repository's default branch a macOS repository
    # snapshot's build cloned, as GitHub reported it when the build began.
    field :commit_sha, :string
    # User snapshots (`Tuist.Sandboxes.snapshot/3`).
    field :expires_at, :utc_datetime
    field :name, :string
    field :guest_grant, :map
    # The source sandbox's egress policy, which sandboxes created from it take.
    field :egress, :map
    # The named policy that `egress` came from, if any (`EgressPolicies`).
    field :egress_policy_id, Ecto.UUID
    field :created_by_account_token_id, Ecto.UUID
    # Snapshots with memory (`vcpus` and `memory_mb` fix their shape).
    field :vcpus, :integer
    field :memory_mb, :integer
    field :memory_bytes, :integer

    belongs_to :account, Account
    belongs_to :source_sandbox, Sandbox, type: :binary_id
    belongs_to :agent_environment, AgentEnvironment
    belongs_to :created_by_user, User

    timestamps(type: :utc_datetime)
  end

  def create_changeset(snapshot, attrs) do
    snapshot
    |> cast(attrs, [
      :account_id,
      :amp_snapshot_id,
      :lineage_id,
      :source_sandbox_id,
      :node_name,
      :template,
      :template_tag,
      :rootfs_source,
      :workspace_gb,
      :last_used_at,
      :agent_environment_id,
      :repository,
      :setup_sha256,
      :platform,
      :disk_bytes,
      :commit_sha,
      :expires_at,
      :name,
      :guest_grant,
      :egress,
      :egress_policy_id,
      :created_by_user_id,
      :created_by_account_token_id,
      :vcpus,
      :memory_mb
    ])
    |> validate_required([:account_id, :node_name, :template, :workspace_gb, :last_used_at])
    |> validate_key()
  end

  # Amp names its snapshots; a Claude Code snapshot is named by its
  # environment, repository and setup script instead, and a user snapshot by
  # its id alone.
  defp validate_key(changeset) do
    cond do
      get_field(changeset, :expires_at) ->
        validate_length(changeset, :name, max: 255)

      get_field(changeset, :agent_environment_id) ->
        validate_required(changeset, [:repository, :setup_sha256])

      true ->
        changeset
        |> validate_required([:amp_snapshot_id])
        |> validate_length(:amp_snapshot_id, min: 1, max: 255)
    end
  end

  def build_changeset(attrs) do
    %__MODULE__{state: :building}
    |> cast(attrs, [
      :account_id,
      :agent_environment_id,
      :repository,
      :setup_sha256,
      :template,
      :workspace_gb,
      :platform,
      :last_used_at
    ])
    |> validate_required([
      :account_id,
      :agent_environment_id,
      :repository,
      :setup_sha256,
      :template,
      :workspace_gb,
      :last_used_at
    ])
    |> unique_constraint([:agent_environment_id, :repository, :setup_sha256, :template],
      name: :sandbox_disk_snapshots_repository_template_build_index
    )
  end

  def update_changeset(snapshot, attrs) do
    cast(snapshot, attrs, [
      :state,
      :last_used_at,
      :disk_bytes,
      :node_name,
      :archive_store,
      :archive_key,
      :archive_upload_id,
      :archive_bytes,
      :archive_sha256,
      :archive_seal,
      :archive_tail,
      :archived_at,
      :archive_attempted_at,
      :memory_bytes
    ])
  end

  @doc "Whether the snapshot keeps its source's memory image."
  def memory?(%__MODULE__{memory_mb: memory_mb}), do: is_integer(memory_mb)
end
