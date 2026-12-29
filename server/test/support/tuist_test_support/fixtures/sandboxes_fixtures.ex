defmodule TuistTestSupport.Fixtures.SandboxesFixtures do
  @moduledoc false

  alias Tuist.Repo
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.AgentSession
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshotCopy
  alias Tuist.Sandboxes.Sandbox
  alias TuistTestSupport.Fixtures.AccountsFixtures

  def agent_environment_fixture(opts \\ []) do
    account = Keyword.get_lazy(opts, :account, fn -> AccountsFixtures.account_fixture() end)

    attrs = %{
      account_id: account.id,
      kind: Keyword.get(opts, :kind, :managed_agents),
      anthropic_environment_id:
        Keyword.get(opts, :anthropic_environment_id, "env_#{TuistTestSupport.Utilities.unique_integer()}"),
      environment_key: Keyword.get(opts, :environment_key, "sk-ant-env-#{TuistTestSupport.Utilities.unique_integer()}"),
      anthropic_api_key: Keyword.get(opts, :anthropic_api_key),
      anthropic_organization_id: Keyword.get(opts, :anthropic_organization_id),
      anthropic_workspace_id: Keyword.get(opts, :anthropic_workspace_id),
      anthropic_service_account_id: Keyword.get(opts, :anthropic_service_account_id),
      anthropic_federation_rule_id: Keyword.get(opts, :anthropic_federation_rule_id),
      agent_model: Keyword.get(opts, :agent_model, "claude-sonnet-5"),
      agent_system_prompt: Keyword.get(opts, :agent_system_prompt),
      setup_script: Keyword.get(opts, :setup_script),
      name: Keyword.get(opts, :name, "environment"),
      platform: Keyword.get(opts, :platform, :linux),
      template: Keyword.get(opts, :template, "default"),
      vcpus: Keyword.get(opts, :vcpus, 2),
      memory_mb: Keyword.get(opts, :memory_mb, 4096),
      workspace_gb: Keyword.get(opts, :workspace_gb, 10),
      max_idle_seconds: Keyword.get(opts, :max_idle_seconds, 30),
      pause_grace_seconds: Keyword.get(opts, :pause_grace_seconds, 30),
      enabled: Keyword.get(opts, :enabled, true)
    }

    %AgentEnvironment{}
    |> AgentEnvironment.create_changeset(attrs)
    |> AgentEnvironment.cache_agent_changeset(Keyword.get(opts, :anthropic_agent_id))
    |> Repo.insert!()
  end

  def agent_session_fixture(opts \\ []) do
    account = Keyword.get_lazy(opts, :account, fn -> AccountsFixtures.account_fixture() end)

    agent_environment =
      Keyword.get_lazy(opts, :agent_environment, fn ->
        agent_environment_fixture(account: account, anthropic_api_key: "sk-ant-api-fixture")
      end)

    Repo.insert!(%AgentSession{
      account_id: account.id,
      agent_environment_id: agent_environment.id,
      anthropic_session_id:
        Keyword.get(opts, :anthropic_session_id, "sesn_#{TuistTestSupport.Utilities.unique_integer()}"),
      anthropic_agent_id: Keyword.get(opts, :anthropic_agent_id, "agent_fixture"),
      sandbox_id: Keyword.get(opts, :sandbox_id),
      title: Keyword.get(opts, :title, "Fix the build"),
      prompt: Keyword.get(opts, :prompt, "Fix the build and open a pull request."),
      repository_url: Keyword.get(opts, :repository_url),
      repository_ref: Keyword.get(opts, :repository_ref),
      model: Keyword.get(opts, :model, "claude-sonnet-5"),
      budget_cents: Keyword.get(opts, :budget_cents),
      platform: Keyword.get(opts, :platform),
      xcode_version: Keyword.get(opts, :xcode_version),
      last_status: Keyword.get(opts, :last_status, "running"),
      last_stop_reason: Keyword.get(opts, :last_stop_reason),
      created_by_user_id: Keyword.get(opts, :created_by_user_id)
    })
  end

  @doc """
  A cloud simulator host as a stubbed `Tuist.Sandboxes.create_sandbox/3`
  answers it: inserted in a transaction with the create's `before_insert:`
  check and `after_insert:` hook, which takes the simulator's slot on it.
  `attrs` go to `sandbox_fixture/1`, a Mac by default.
  """
  def simulator_host_fixture(account, create_opts, attrs \\ []) do
    Repo.transaction(fn ->
      with :ok <- Keyword.get(create_opts, :before_insert, fn -> :ok end).(),
           host = sandbox_fixture([account: account, platform: :darwin, template: "macos", simulator_host: true] ++ attrs),
           :ok <- Keyword.get(create_opts, :after_insert, fn _host -> :ok end).(host) do
        host
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def sandbox_fixture(opts \\ []) do
    account = Keyword.get_lazy(opts, :account, fn -> AccountsFixtures.account_fixture() end)

    Repo.insert!(%Sandbox{
      id: Keyword.get(opts, :id),
      account_id: account.id,
      agent_environment_id: Keyword.get(opts, :agent_environment_id),
      provider_environment_id: Keyword.get(opts, :provider_environment_id),
      anthropic_session_id: Keyword.get(opts, :anthropic_session_id),
      purpose: Keyword.get(opts, :purpose, :agent),
      platform: Keyword.get(opts, :platform, :linux),
      amp_orb_id: Keyword.get(opts, :amp_orb_id),
      amp_integration_id: Keyword.get(opts, :amp_integration_id),
      devin_integration_id: Keyword.get(opts, :devin_integration_id),
      devin_session_id: Keyword.get(opts, :devin_session_id),
      amp_base_snapshot_id: Keyword.get(opts, :amp_base_snapshot_id),
      amp_snapshot_lineage_id: Keyword.get(opts, :amp_snapshot_lineage_id),
      repository: Keyword.get(opts, :repository),
      name: Keyword.get(opts, :name),
      labels: Keyword.get(opts, :labels),
      egress: Keyword.get(opts, :egress),
      egress_policy_id: Keyword.get(opts, :egress_policy_id),
      simulator_host: Keyword.get(opts, :simulator_host, false),
      created_by_user_id: Keyword.get(opts, :created_by_user_id),
      template: Keyword.get(opts, :template, "default"),
      template_tag: Keyword.get(opts, :template_tag, "sha-abc"),
      vcpus: Keyword.get(opts, :vcpus, 2),
      memory_mb: Keyword.get(opts, :memory_mb, 4096),
      memory_limit_mb: Keyword.get(opts, :memory_limit_mb),
      metered_memory_bytes: Keyword.get(opts, :metered_memory_bytes),
      workspace_gb: Keyword.get(opts, :workspace_gb, 10),
      state: Keyword.get(opts, :state, :running),
      node_name: Keyword.get(opts, :node_name, "node-#{TuistTestSupport.Utilities.unique_integer()}"),
      node_uid: Keyword.get(opts, :node_uid),
      resident: Keyword.get(opts, :resident, false),
      hostname: Keyword.get(opts, :hostname, "sbx-fixture"),
      residency_work_id: Keyword.get(opts, :residency_work_id),
      residency_epoch: Keyword.get(opts, :residency_epoch, 0),
      last_active_at: opts |> Keyword.get(:last_active_at) |> truncate(),
      guest_cpu_ms: Keyword.get(opts, :guest_cpu_ms),
      guaranteed_cpu_milli: Keyword.get(opts, :guaranteed_cpu_milli),
      paused_at: opts |> Keyword.get(:paused_at) |> truncate(),
      error_message: Keyword.get(opts, :error_message),
      archive_key: Keyword.get(opts, :archive_key),
      archive_store: Keyword.get(opts, :archive_store),
      archive_upload_id: Keyword.get(opts, :archive_upload_id),
      archive_bytes: Keyword.get(opts, :archive_bytes),
      archive_sha256: Keyword.get(opts, :archive_sha256),
      archive_memory: Keyword.get(opts, :archive_memory),
      archive_attempted_at: opts |> Keyword.get(:archive_attempted_at) |> truncate(),
      archived_at: opts |> Keyword.get(:archived_at) |> truncate(),
      archive_cached_epoch: Keyword.get(opts, :archive_cached_epoch),
      lifetime_seconds: Keyword.get(opts, :lifetime_seconds),
      guest_grant: Keyword.get(opts, :guest_grant),
      expires_at: opts |> Keyword.get(:expires_at) |> truncate(),
      persistent: Keyword.get(opts, :persistent, false),
      retention_days: Keyword.get(opts, :retention_days),
      storage_metered_at: opts |> Keyword.get(:storage_metered_at) |> truncate(),
      inserted_at: opts |> Keyword.get(:inserted_at) |> truncate()
    })
  end

  def disk_snapshot_fixture(opts \\ []) do
    account = Keyword.get_lazy(opts, :account, fn -> AccountsFixtures.account_fixture() end)

    agent_environment_id = Keyword.get(opts, :agent_environment_id)
    # A user snapshot (`Tuist.Sandboxes.snapshot/2`) has an expiry and no Amp id.
    expires_at = opts |> Keyword.get(:expires_at) |> truncate()

    Repo.insert!(%DiskSnapshot{
      account_id: account.id,
      amp_snapshot_id:
        Keyword.get_lazy(opts, :amp_snapshot_id, fn ->
          if is_nil(agent_environment_id) and is_nil(expires_at),
            do: "snapshot-#{TuistTestSupport.Utilities.unique_integer()}"
        end),
      expires_at: expires_at,
      name: Keyword.get(opts, :name),
      guest_grant: Keyword.get(opts, :guest_grant),
      created_by_user_id: Keyword.get(opts, :created_by_user_id),
      lineage_id: Keyword.get(opts, :lineage_id),
      agent_environment_id: agent_environment_id,
      repository: Keyword.get(opts, :repository),
      setup_sha256: Keyword.get(opts, :setup_sha256),
      source_sandbox_id: Keyword.get(opts, :source_sandbox_id),
      node_name: Keyword.get(opts, :node_name, "node-a"),
      template: Keyword.get(opts, :template, "default"),
      template_tag: Keyword.get(opts, :template_tag, "sha-abc"),
      rootfs_source: Keyword.get(opts, :rootfs_source),
      workspace_gb: Keyword.get(opts, :workspace_gb, 10),
      platform: Keyword.get(opts, :platform, :linux),
      disk_bytes: Keyword.get(opts, :disk_bytes),
      state: Keyword.get(opts, :state, :ready),
      last_used_at: opts |> Keyword.get(:last_used_at, DateTime.utc_now()) |> truncate(),
      archive_store: Keyword.get(opts, :archive_store),
      archive_key: Keyword.get(opts, :archive_key),
      archive_upload_id: Keyword.get(opts, :archive_upload_id),
      archive_bytes: Keyword.get(opts, :archive_bytes),
      archive_sha256: Keyword.get(opts, :archive_sha256),
      archive_tail: Keyword.get(opts, :archive_tail),
      archived_at: opts |> Keyword.get(:archived_at) |> truncate(),
      archive_attempted_at: opts |> Keyword.get(:archive_attempted_at) |> truncate()
    })
  end

  def disk_snapshot_copy_fixture(%DiskSnapshot{} = snapshot, opts \\ []) do
    Repo.insert!(%DiskSnapshotCopy{
      disk_snapshot_id: snapshot.id,
      node_name: Keyword.get(opts, :node_name, "node-b"),
      state: Keyword.get(opts, :state, :ready),
      last_used_at: opts |> Keyword.get(:last_used_at, DateTime.utc_now()) |> truncate()
    })
  end

  defp truncate(nil), do: nil
  defp truncate(%DateTime{} = datetime), do: DateTime.truncate(datetime, :second)
end
