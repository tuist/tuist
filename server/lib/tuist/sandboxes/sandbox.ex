defmodule Tuist.Sandboxes.Sandbox do
  @moduledoc """
  A Firecracker sandbox VM living on one sandboxd node. Created from a
  template snapshot, paused to the node's disk when idle, resumed when
  the next agent turn arrives. An Amp Orb paused for a few minutes has its
  disks uploaded to object storage (`archive_*` fields) and stays `paused`
  on its node, whose jail is then only a cache (`archive_cached_epoch`);
  once that jail is dropped, or an Orb without one has been paused long
  enough, it is `archived`: it has no node, and its next spawn restores it
  on any node (`Tuist.Sandboxes.Archives`).

  `residency_work_id` names the Anthropic work item whose worker is
  currently running inside the VM. `residency_epoch` increments every
  time a residency ends; the scheduled pause carries the epoch it was
  enqueued for and no-ops when a newer residency has started since.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Egress

  @states [:creating, :running, :resuming, :paused, :archived, :error, :deleted]
  # The shapes (vcpus, memory_mb) accounts can request. Each one costs a
  # template build and a memory image on every node that serves it, so the
  # list is short and matches the nodes' ALLOWED_SHAPES (chart
  # `sandboxes.allowedShapes`).
  @shapes [{1, 2048}, {2, 4096}, {4, 8192}, {8, 16_384}, {16, 32_768}, {16, 45_056}]
  @darwin_shapes [{8, 8192}, {8, 16_384}, {8, 24_576}]
  # A Linux agent sandbox boots with this many vCPUs whatever shape it asks
  # for: its shape picks the memory, and the guest bursts up to these vCPUs
  # into its node's idle cores. Its guarantee (`guaranteed_cpu_milli/1`) is
  # what it holds, and what it is billed when idle.
  @burst_vcpus 16
  # The memory a Linux agent sandbox's guest boots with, whatever its
  # request: the 16 GiB shape's template, so bursting adds no template.
  @burst_memory_mb 16_384
  # A Linux agent sandbox is guaranteed a vCPU per this much memory, the
  # hosts' own ratio (32 vCPUs to 128 GB), so the guarantees of the
  # sandboxes a host's memory holds never outgrow its cores.
  @mb_per_guaranteed_vcpu 4096
  # The guarantees a Linux agent sandbox's creator can pick above its
  # memory's, in millicores. A node's daemon can be guaranteed at most its
  # chart's `sandboxes.maxCpu`, so the largest stays well below it.
  @guaranteed_cpu_choices [1000, 2000, 4000, 8000]
  @max_workspace_gb 100
  # The longest retention a persistent sandbox takes: ten years.
  @max_retention_days 3650
  # How long a sandbox created through the account API may run after each
  # create or resume (`lifetime_seconds`): two hours unless its creator asks
  # for between five minutes and a day, and extendable within the same range.
  # Names and labels the creator chooses (`create_changeset/2`), to find a
  # sandbox again without storing its id. The forms are permissive enough
  # for a LangGraph thread id or a ComputeSDK name, and leave out spaces and
  # `/` so a name works as an SSH user (`ssh <name>@tuist.run`).
  @name_format ~r/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/
  # What `ssh <target>@tuist.run` reads as an id prefix, so no name takes this
  # form: another member's sandbox would answer to the prefix of yours.
  @id_like ~r/\A[0-9a-f-]+\z/i
  @max_name_length 128
  @label_key_format ~r/\A[A-Za-z0-9]([A-Za-z0-9._\/-]*[A-Za-z0-9])?\z/
  @max_label_key_length 63
  @max_label_value_length 255
  @max_labels 32
  @default_lifetime_seconds 7200
  @min_lifetime_seconds 300
  @max_lifetime_seconds 86_400

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "sandboxes" do
    field :purpose, Ecto.Enum, values: [:agent, :remote_execution], default: :agent
    # The Zero to Bazel run whose agent or validation this sandbox runs. Set
    # only by `Sandboxes.create_sandbox/3`'s `bazel_migration_id:`; nobody
    # sees or reaches inside such a sandbox (`Sandboxes.creator_access?/2`).
    field :bazel_migration_id, :binary_id
    # Renewed by the owning remote-execution scheduler; lapsed rows are reaped.
    field :execution_lease_expires_at, :utc_datetime
    field :anthropic_session_id, :string
    field :amp_orb_id, :string
    field :amp_base_snapshot_id, :string
    field :amp_snapshot_lineage_id, :string
    # The Amp snapshot ID a Linux Orb last paused with when its repository
    # has a `[sandbox.linux]` prebuild: Tuist records it, with `repository`,
    # instead of saving the Orb's disks (`Tuist.Sandboxes.AmpOrbs`).
    field :amp_paused_snapshot_id, :string
    # The repository a Mac created through the account API was prepared
    # for, whose macOS snapshot it boots from or would have, or the one a
    # Linux Orb's checkout tracks.
    field :repository, :string
    field :amp_creator_user_id, :string
    field :amp_creator_verified_at, :utc_datetime
    field :amp_creator_username, :string
    field :amp_creator_name, :string
    field :amp_creator_email, :string
    field :creator_actor, :map, virtual: true
    field :template, :string
    # The Xcode a create asked for, which picked `template`; not stored, the
    # template is what a macOS sandbox keeps (`Tuist.Sandboxes.Xcode`).
    field :xcode_version, :string, virtual: true
    # The macOS release a create asked for next to it, which picked the
    # template among the images holding that Xcode; not stored either.
    field :os_version, :string, virtual: true
    # The disk snapshot a create's boot cloned or restored, which can differ
    # from the one it asked for: a snapshot only its busy host holds boots
    # the template. Set only on the struct the create answers.
    field :booted_disk_snapshot_id, :binary_id, virtual: true
    field :template_tag, :string
    field :vcpus, :integer
    # The memory the sandbox is guaranteed (its request) and billed for at
    # least. A Linux agent sandbox's guest boots with `memory_limit_mb`
    # instead, which the server sets (`put_memory_limit/1`), and bursts into
    # it (`boot_memory_mb/1`).
    field :memory_mb, :integer
    field :memory_limit_mb, :integer
    field :workspace_gb, :integer
    # NULL is the default guarantee (`guaranteed_cpu_milli/1`).
    field :guaranteed_cpu_milli, :integer
    field :state, Ecto.Enum, values: @states, default: :creating
    field :node_name, :string
    field :platform, Ecto.Enum, values: [:linux, :darwin], default: :linux
    field :node_uid, :string
    field :resident, :boolean, default: false
    field :hostname, :string
    field :residency_work_id, :string
    field :residency_epoch, :integer, default: 0
    field :last_active_at, :utc_datetime
    field :guest_cpu_ms, :integer
    # The VM's CPU time and when a report last billed it (`Sandboxes`'
    # metering); cleared with `guest_cpu_ms` when the sandbox pauses.
    field :metered_cpu_ms, :integer
    field :metered_at, :utc_datetime_usec
    # The memory (Pss) the VM held at the last report, kept across a pause:
    # placement charges a bursting sandbox the larger of it and its request
    # (`Capacity.charge_bytes/1`), and a resume brings that memory back.
    field :metered_memory_bytes, :integer
    field :paused_at, :utc_datetime
    # Set by `Capacity.reclaim_one/2`; every pause write resets it.
    field :paused_for_room, :boolean, default: false
    # When the sandbox last started running; nil while it is not running.
    # `Tuist.Sandboxes.pause_long_running/0` pauses Orbs and agent sandboxes
    # that ran too long by it.
    field :running_since, :utc_datetime
    field :error_message, :string
    # When a delete was asked for; kept on a row whose delete failed so a
    # create still in flight does not bring the sandbox back.
    field :delete_requested_at, :utc_datetime
    field :archive_key, :string
    field :archive_store, :string
    field :archive_upload_id, :string
    field :archive_bytes, :integer
    field :archive_sha256, :string
    # Set when the archive holds the memory image ahead of its disks:
    # `tail_offset` and `tail_sha256` locate the disk stream, `compat` is
    # the snapshot compatibility of nodes that can resume it warm, and
    # `loading_since` marks a warm restore still reading memory from it.
    field :archive_memory, :map
    # `%{"key_version" => v, "id" => id}` of a sealed archive (`Archives`).
    field :archive_seal, :map
    # See `Tuist.Sandboxes.CommandCredentials`: set once, never by a caller's params.
    field :guest_grant, :map
    # What the guest may reach (`Tuist.Sandboxes.Egress`); nil is open.
    field :egress, :map
    # The named policy (`Tuist.Sandboxes.EgressPolicies`) `egress` was copied
    # from, nil for a policy of its own or a deleted one.
    field :egress_policy_id, Ecto.UUID
    # Hosts the agent running in it needs, reached whatever `egress` says.
    # Set by the integration that creates it, never by a caller's params.
    field :agent_hosts, {:array, :string}
    field :archive_attempted_at, :utc_datetime
    field :archived_at, :utc_datetime
    # Set when a paused sandbox's archive was uploaded and its jail kept on
    # its node as a cache: the residency epoch of that pause. The jail is a
    # copy of the archive only while the row is still paused in this epoch
    # (`Tuist.Sandboxes.Archives.cached?/1`); a resume makes the archive stale.
    field :archive_cached_epoch, :integer
    # The runner cache volume and saved generation the sandbox's cache drive
    # was copied from at creation (`Tuist.Runners.CacheVolumes.sandbox_caches/2`).
    field :cache_volume_id, Ecto.UUID
    field :cache_generation, :integer
    # A sandbox created through the account API runs at most this long after
    # each create or resume, until `expires_at`; then it is paused and
    # archived (`Tuist.Sandboxes.pause_expired/0`). Most integration-owned
    # sandboxes have neither and never expire; a Devin session's keeps an
    # hour's lifetime its session worker extends.
    field :lifetime_seconds, :integer
    field :expires_at, :utc_datetime
    # A persistent Linux sandbox, which its creator asked for instead of a
    # lifetime: it runs until it idles, sleeps paused and then archived, and
    # retention never deletes it. Its archive is billed as storage while it
    # sleeps, up to `storage_metered_at` (`Tuist.Sandboxes.meter_storage/0`).
    field :persistent, :boolean, default: false
    field :storage_metered_at, :utc_datetime
    # Days a persistent sandbox may sleep before retention deletes it, when
    # its creator set one; nil keeps it until it is deleted.
    field :retention_days, :integer
    # Chosen by the creator or generated (`Names`), unique among the account's sandboxes that are
    # not deleted (`sandboxes_account_id_name_index`).
    field :name, :string
    # String keys to string values, chosen by the creator and filtered on
    # with containment. NULL on rows created before labels.
    field :labels, :map

    belongs_to :account, Account
    belongs_to :provider_environment, Tuist.Sandboxes.ProviderEnvironment, type: :binary_id
    belongs_to :amp_integration, Tuist.Sandboxes.AmpIntegration, type: :binary_id
    # The Devin integration and session the sandbox runs Devin's worker for
    # (`Tuist.Sandboxes.Workers.DevinSessionWorker`).
    belongs_to :devin_integration, Tuist.Sandboxes.DevinIntegration, type: :binary_id
    field :devin_session_id, :string
    belongs_to :agent_environment, AgentEnvironment
    # The Tuist user whose per-member limit the sandbox counts against
    # (`Tuist.Sandboxes.Concurrency`); nil when no person can be named.
    belongs_to :created_by_user, Tuist.Accounts.User
    # The account token that created it when no user did, which alone
    # reaches inside under creator-only access (`Tuist.Sandboxes.creator_access?/2`).
    field :created_by_account_token_id, Ecto.UUID
    # A Mac or Android host of the account's cloud simulators
    # (`Tuist.Sandboxes.Simulators`), set by the server and never cast, so a
    # caller cannot take its own sandbox off billing.
    field :simulator_host, :boolean, default: false

    timestamps(type: :utc_datetime)
  end

  def states, do: @states
  def shapes, do: @shapes
  def shapes(:darwin), do: @darwin_shapes
  def shapes(_platform), do: @shapes
  def max_workspace_gb, do: @max_workspace_gb
  def burst_vcpus, do: @burst_vcpus
  def max_name_length, do: @max_name_length
  def max_labels, do: @max_labels
  def max_label_key_length, do: @max_label_key_length
  def max_label_value_length, do: @max_label_value_length
  def guaranteed_cpu_choices, do: @guaranteed_cpu_choices

  @doc """
  The memory a sandbox's guest boots with: its limit when it bursts above
  its request, otherwise its request. The node holds it at the request with
  the guest's balloon, which deflates when its processes need more.
  """
  def boot_memory_mb(%{memory_limit_mb: limit, memory_mb: request}) when is_integer(limit) and limit > request, do: limit

  def boot_memory_mb(%{memory_mb: memory_mb}), do: memory_mb

  @doc """
  The CPU, in millicores, a sandbox (or an agent environment's shape) is
  guaranteed, and billed for at least, while it runs. A Linux agent sandbox
  bursts past it up to its vCPUs and is guaranteed a quarter vCPU per GiB of
  memory, or what its creator picked when that is more. A macOS sandbox,
  which cannot burst, holds every vCPU. A remote execution VM holds every
  vCPU of its shape, or, when it bursts (`RemoteExecution.Settings.boot_vcpus/2`),
  the shape's vCPUs it was reserved with. A node whose daemon runs each
  VM in its own cgroup holds it per sandbox; otherwise its sandboxes share
  their guarantees.
  """
  def guaranteed_cpu_milli(%{platform: :darwin, vcpus: vcpus}), do: vcpus * 1000

  def guaranteed_cpu_milli(%{purpose: :remote_execution, vcpus: vcpus} = sandbox),
    do: Map.get(sandbox, :guaranteed_cpu_milli) || vcpus * 1000

  def guaranteed_cpu_milli(%{memory_mb: memory_mb} = sandbox),
    do: max(Map.get(sandbox, :guaranteed_cpu_milli) || 0, memory_cpu_milli(memory_mb))

  defp memory_cpu_milli(memory_mb), do: div(memory_mb * 1000, @mb_per_guaranteed_vcpu)

  @doc "Millicores as vCPUs, whole when they are."
  def vcpus(milli) when rem(milli, 1000) == 0, do: div(milli, 1000)
  def vcpus(milli), do: milli / 1000

  @doc "Whether a Linux sandbox's creator picked more than its memory's guarantee, which only some nodes hold."
  def picked_guarantee?(sandbox),
    do: burst?(sandbox) and guaranteed_cpu_milli(sandbox) > memory_cpu_milli(sandbox.memory_mb)

  @doc "Whether the sandbox bursts past its guarantee: a Linux agent sandbox does."
  def burst?(%{platform: :darwin}), do: false
  def burst?(%{purpose: :remote_execution}), do: false
  def burst?(_sandbox), do: true

  @doc """
  Validates `:vcpus` and `:memory_mb` against the offered shapes and caps
  `:workspace_gb`. Shared with agent environments, whose shape every
  sandbox of the environment takes.
  """
  def validate_shape(changeset) do
    vcpus = get_field(changeset, :vcpus)
    memory_mb = get_field(changeset, :memory_mb)

    shapes = shapes(get_field(changeset, :platform))

    changeset =
      if is_nil(vcpus) or is_nil(memory_mb) or {vcpus, memory_mb} in shapes do
        changeset
      else
        offered = Enum.map_join(shapes, ", ", fn {v, m} -> "#{v}x#{m}" end)
        add_error(changeset, :memory_mb, "vcpus x memory_mb must be one of #{offered}")
      end

    validate_number(changeset, :workspace_gb, greater_than: 0, less_than_or_equal_to: @max_workspace_gb)
  end

  # A simulator host may boot without an account, for the warm pool
  # (`Tuist.Sandboxes.create_unowned_sandbox/2`).
  defp required_on_create(%__MODULE__{simulator_host: true}), do: [:template, :vcpus, :memory_mb, :workspace_gb]
  defp required_on_create(_sandbox), do: [:account_id, :template, :vcpus, :memory_mb, :workspace_gb]

  def create_changeset(sandbox, attrs) do
    sandbox
    |> cast(attrs, [
      :platform,
      :account_id,
      :purpose,
      :agent_environment_id,
      :anthropic_session_id,
      :amp_orb_id,
      :amp_base_snapshot_id,
      :amp_snapshot_lineage_id,
      :repository,
      :amp_integration_id,
      :devin_integration_id,
      :devin_session_id,
      :provider_environment_id,
      :template,
      :xcode_version,
      :os_version,
      :vcpus,
      :memory_mb,
      :workspace_gb,
      :guaranteed_cpu_milli,
      :lifetime_seconds,
      :persistent,
      :retention_days,
      :name,
      :labels,
      :guest_grant,
      :egress,
      :egress_policy_id,
      :agent_hosts,
      :created_by_user_id,
      :created_by_account_token_id,
      :bazel_migration_id
    ])
    |> validate_required(required_on_create(sandbox))
    |> validate_egress()
    |> validate_persistent()
    |> validate_lifetime()
    |> validate_name()
    |> validate_labels()
    |> validate_guaranteed_cpu()
    |> validate_format(:template, ~r/^[a-z0-9]([-a-z0-9]*[a-z0-9])?$/)
    |> Tuist.Sandboxes.Xcode.validate()
    |> validate_shape()
    |> put_burst_vcpus()
    |> put_memory_limit()
    |> unique_constraint([:agent_environment_id, :anthropic_session_id])
    |> unique_constraint([:account_id, :amp_orb_id])
    |> unique_constraint(:provider_environment_id)
    |> unique_constraint([:devin_integration_id, :devin_session_id])
    |> unique_constraint(:name, name: :sandboxes_account_id_name_index, message: "is taken")
    |> foreign_key_constraint(:created_by_account_token_id)
  end

  @doc """
  Sets the sandbox's lifetime and starts it now: it expires `seconds` from now.
  """
  def lifetime_changeset(sandbox, seconds) do
    sandbox
    |> cast(%{lifetime_seconds: seconds}, [:lifetime_seconds])
    |> validate_required([:lifetime_seconds])
    |> validate_lifetime()
  end

  def default_lifetime_seconds, do: @default_lifetime_seconds
  def max_lifetime_seconds, do: @max_lifetime_seconds

  defp validate_lifetime(changeset) do
    changeset =
      validate_number(changeset, :lifetime_seconds,
        greater_than_or_equal_to: @min_lifetime_seconds,
        less_than_or_equal_to: @max_lifetime_seconds
      )

    case get_field(changeset, :lifetime_seconds) do
      seconds when changeset.valid? and is_integer(seconds) ->
        expires_at = DateTime.utc_now() |> DateTime.add(seconds) |> DateTime.truncate(:second)
        put_change(changeset, :expires_at, expires_at)

      _ ->
        changeset
    end
  end

  # Persistent sandboxes are Linux only: a paused Mac's memory restores only
  # on the host that saved it, and Macs share their disks with CI, so a Mac
  # cannot sleep in the archive tier without losing its processes. A
  # persistent sandbox replaces the lifetime rather than outliving it.
  defp validate_persistent(changeset) do
    cond do
      get_field(changeset, :persistent) != true and not is_nil(get_field(changeset, :retention_days)) ->
        add_error(changeset, :retention_days, "only a persistent sandbox takes a retention")

      get_field(changeset, :persistent) != true ->
        changeset

      get_field(changeset, :platform) == :darwin or get_field(changeset, :purpose) == :remote_execution ->
        add_error(changeset, :persistent, "only Linux sandboxes can be persistent")

      not is_nil(get_field(changeset, :lifetime_seconds)) ->
        add_error(changeset, :lifetime_seconds, "a persistent sandbox has no lifetime")

      true ->
        validate_number(changeset, :retention_days,
          greater_than_or_equal_to: 1,
          less_than_or_equal_to: @max_retention_days
        )
    end
  end

  def max_retention_days, do: @max_retention_days

  def name_valid?(name), do: is_binary(name) and String.length(name) in 1..@max_name_length and name =~ @name_format

  @doc "Whether `target` could be (part of) a sandbox id: only hex digits and `-`."
  def id_like?(target), do: is_binary(target) and target =~ @id_like

  defp validate_name(changeset) do
    changeset
    |> validate_length(:name, min: 1, max: @max_name_length)
    |> validate_format(:name, @name_format,
      message: "must start with a letter or digit and hold only letters, digits, `.`, `_` and `-`"
    )
    |> validate_change(:name, fn :name, name ->
      if id_like?(name), do: [name: "must not look like a sandbox id: use a letter after f, `.` or `_`"], else: []
    end)
  end

  @doc "Whether `labels` is a map of label keys to label values, at most `max_labels/0` of them."
  def labels_valid?(labels) when is_map(labels) do
    map_size(labels) <= @max_labels and Enum.all?(labels, fn {key, value} -> label_key?(key) and label_value?(value) end)
  end

  def labels_valid?(_labels), do: false

  defp label_key?(key), do: is_binary(key) and String.length(key) <= @max_label_key_length and key =~ @label_key_format
  defp label_value?(value), do: is_binary(value) and String.length(value) <= @max_label_value_length

  defp validate_egress(changeset) do
    case Egress.normalize(get_change(changeset, :egress)) do
      {:ok, nil} ->
        changeset

      {:ok, egress} ->
        if get_field(changeset, :platform) == :darwin,
          do: add_error(changeset, :egress, "is Linux only for now"),
          else: put_change(changeset, :egress, egress)

      {:error, message} ->
        add_error(changeset, :egress, message)
    end
  end

  defp validate_labels(changeset) do
    validate_change(changeset, :labels, fn :labels, labels ->
      if labels_valid?(labels),
        do: [],
        else: [
          labels:
            "must hold at most #{@max_labels} keys of letters, digits, `.`, `_`, `/` and `-` (at most #{@max_label_key_length} characters, starting and ending with a letter or digit) to strings of at most #{@max_label_value_length} characters"
        ]
    end)
  end

  # Only a Linux agent sandbox bursts, so only its guarantee is picked; a
  # macOS sandbox and a remote execution VM hold every vCPU.
  defp validate_guaranteed_cpu(changeset) do
    case get_field(changeset, :guaranteed_cpu_milli) do
      nil ->
        changeset

      _milli ->
        if get_field(changeset, :platform) == :darwin or get_field(changeset, :purpose) == :remote_execution,
          do: add_error(changeset, :guaranteed_cpu_milli, "only Linux sandboxes take a CPU guarantee"),
          else:
            validate_inclusion(changeset, :guaranteed_cpu_milli, @guaranteed_cpu_choices,
              message: "must be one of #{Enum.map_join(@guaranteed_cpu_choices, ", ", &vcpus/1)} vCPUs"
            )
    end
  end

  # Every Linux agent sandbox boots its guest at `@burst_memory_mb` and
  # bursts into it above its request; a larger request boots at itself. The
  # ceiling is ours, not the caller's: a bursting sandbox is billed at most
  # its ceiling.
  defp put_memory_limit(%Ecto.Changeset{valid?: true} = changeset) do
    request = get_field(changeset, :memory_mb)

    if get_field(changeset, :platform) == :darwin or get_field(changeset, :purpose) == :remote_execution or
         request >= @burst_memory_mb,
       do: put_change(changeset, :memory_limit_mb, nil),
       else: put_change(changeset, :memory_limit_mb, @burst_memory_mb)
  end

  defp put_memory_limit(changeset), do: changeset

  # Remote execution VMs keep their shape: their scheduler sizes actions
  # against it.
  defp put_burst_vcpus(%Ecto.Changeset{valid?: true} = changeset) do
    if get_field(changeset, :platform) == :darwin or get_field(changeset, :purpose) == :remote_execution,
      do: changeset,
      else: put_change(changeset, :vcpus, @burst_vcpus)
  end

  defp put_burst_vcpus(changeset), do: changeset

  def update_changeset(sandbox, attrs) do
    sandbox
    |> cast(attrs, [
      :template_tag,
      :state,
      :node_name,
      :node_uid,
      :resident,
      :hostname,
      :residency_work_id,
      :residency_epoch,
      :last_active_at,
      :guest_cpu_ms,
      :paused_at,
      :paused_for_room,
      :error_message,
      :delete_requested_at,
      :archive_key,
      :archive_store,
      :archive_upload_id,
      :archive_bytes,
      :archive_sha256,
      :archive_memory,
      :archive_seal,
      :archive_attempted_at,
      :archived_at,
      :archive_cached_epoch,
      :cache_volume_id,
      :cache_generation
    ])
    |> validate_required([:state])
    |> stamp_running_since()
  end

  # Every write through `update_changeset/2` that changes the state keeps
  # `running_since`: stamped on entering `running`, cleared on leaving it.
  defp stamp_running_since(changeset) do
    case fetch_change(changeset, :state) do
      {:ok, :running} -> put_change(changeset, :running_since, DateTime.utc_now(:second))
      {:ok, _other} -> put_change(changeset, :running_since, nil)
      :error -> changeset
    end
  end
end
