defmodule Tuist.SandboxesTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.ClickHouseRepo
  alias Tuist.Images.Image
  alias Tuist.Kubernetes.Client
  alias Tuist.Repo
  alias Tuist.Runners.VolumeAffinities
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Archives
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.ProviderEnvironment
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxCommand
  alias Tuist.Sandboxes.SandboxEvent
  alias Tuist.Sandboxes.UsageEvent
  alias Tuist.Sandboxes.Workers.ArchiveSandboxesWorker
  alias Tuist.Sandboxes.Workers.PauseIdleOrbWorker
  alias Tuist.Sandboxes.Workers.PauseSandboxWorker
  alias Tuist.Storage

  defp events(%Sandbox{id: id}) do
    ClickHouseRepo.all(from(e in SandboxEvent, where: e.sandbox_id == ^id, order_by: e.inserted_at, select: e.event))
  end

  test "a thread's sandbox is left out of the account's sandbox list and lookup" do
    account = account_fixture()
    thread = Repo.insert!(%ProviderEnvironment{account_id: account.id, external_key: "threads/#{Ecto.UUID.generate()}"})
    other = Repo.insert!(%ProviderEnvironment{account_id: account.id, external_key: "orb-provider/1"})
    hidden = sandbox_fixture(account: account, provider_environment_id: thread.id)
    shown = sandbox_fixture(account: account, provider_environment_id: other.id)
    plain = sandbox_fixture(account: account)

    assert Enum.sort(Enum.map(Sandboxes.list_sandboxes(account), & &1.id)) == Enum.sort([shown.id, plain.id])
    assert Sandboxes.count_sandboxes(account) == 2
    assert Sandboxes.count_sandboxes_by_state(account).running == 2
    assert {:error, :not_found} = Sandboxes.get_sandbox(account, hidden.id)
    assert {:ok, _} = Sandboxes.get_sandbox(account, shown.id)
  end

  test "creator matching excludes organizations, disabled users and fallback labels" do
    user = user_fixture()
    disabled = user_fixture()
    disabled |> Ecto.Changeset.change(disabled_at: DateTime.utc_now(:second)) |> Repo.update!()
    %{account: organization} = organization_fixture(preload: [:account])

    sandboxes =
      for {username, name} <- [
            {organization.name, organization.name},
            {disabled.account.name, disabled.account.name},
            {nil, user.account.name}
          ] do
        sandbox_fixture()
        |> Ecto.Changeset.change(amp_creator_user_id: "user_amp", amp_creator_username: username, amp_creator_name: name)
        |> Repo.update!()
      end

    assert Enum.map(Sandboxes.preload_creators(sandboxes), & &1.creator_actor) == [
             %{name: organization.name, source: :reported},
             %{name: disabled.account.name, source: :reported},
             %{name: user.account.name, source: :reported}
           ]
  end

  test "creator email matching requires verification and prefers email over a conflicting username" do
    verified_at = DateTime.utc_now(:second)
    creator = user_fixture(email_verified_at: verified_at)
    other = user_fixture()
    unverified = user_fixture()
    disabled = user_fixture(email_verified_at: verified_at)
    disabled |> Ecto.Changeset.change(disabled_at: verified_at) |> Repo.update!()
    inactive = user_fixture(email_verified_at: verified_at)
    inactive |> Ecto.Changeset.change(active: false) |> Repo.update!()

    sandboxes =
      for {email, username, label} <- [
            {String.upcase(creator.email), other.account.name, "different-amp-name"},
            {unverified.email, nil, "unverified"},
            {disabled.email, nil, "disabled"},
            {inactive.email, nil, "inactive"},
            {nil, nil, creator.email}
          ] do
        sandbox_fixture()
        |> Ecto.Changeset.change(
          amp_creator_user_id: "user_amp",
          amp_creator_email: email,
          amp_creator_username: username,
          amp_creator_name: label
        )
        |> Repo.update!()
      end

    assert Enum.map(Sandboxes.preload_creators(sandboxes), & &1.creator_actor) == [
             %{name: creator.account.name, source: :matched},
             %{name: "unverified", source: :reported},
             %{name: "disabled", source: :reported},
             %{name: "inactive", source: :reported},
             %{name: creator.email, source: :reported}
           ]
  end

  test "Anthropic creators come from the session's authenticated creator in the same account and environment" do
    account = account_fixture()
    creator = user_fixture()
    environment = agent_environment_fixture(account: account)
    session = agent_session_fixture(account: account, agent_environment: environment, created_by_user_id: creator.id)

    sandbox =
      sandbox_fixture(
        account: account,
        agent_environment_id: environment.id,
        anthropic_session_id: session.anthropic_session_id
      )

    external =
      sandbox_fixture(account: account, agent_environment_id: environment.id, anthropic_session_id: "session_external")

    other_environment = agent_environment_fixture(account: account)

    wrong_environment =
      sandbox_fixture(
        account: account,
        agent_environment_id: other_environment.id,
        anthropic_session_id: session.anthropic_session_id
      )

    assert Enum.map(
             Sandboxes.preload_creators([sandbox, external, wrong_environment]),
             & &1.creator_actor
           ) == [
             %{name: creator.account.name, source: :matched},
             %{name: nil, source: :unknown},
             %{name: nil, source: :unknown}
           ]

    other_account = account_fixture()
    sandbox |> Ecto.Changeset.change(account_id: other_account.id) |> Repo.update!()
    assert [%{creator_actor: %{name: nil, source: :unknown}}] = Sandboxes.preload_creators([Repo.reload!(sandbox)])
    sandbox |> Repo.reload!() |> Ecto.Changeset.change(account_id: account.id) |> Repo.update!()

    creator |> Ecto.Changeset.change(disabled_at: DateTime.utc_now(:second)) |> Repo.update!()
    assert [%{creator_actor: %{name: nil, source: :unknown}}] = Sandboxes.preload_creators([sandbox])
  end

  test "creators of API and CLI sandboxes come from the recorded user or account token" do
    account = account_fixture()
    creator = user_fixture()
    disabled = user_fixture()
    disabled |> Ecto.Changeset.change(disabled_at: DateTime.utc_now(:second)) |> Repo.update!()
    token = account_token_fixture(account: account, name: "ci-token")

    sandboxes =
      for attrs <- [
            [created_by_user_id: creator.id],
            [created_by_account_token_id: token.id],
            [created_by_user_id: disabled.id],
            []
          ] do
        [account: account] |> sandbox_fixture() |> Ecto.Changeset.change(attrs) |> Repo.update!()
      end

    assert Enum.map(Sandboxes.preload_creators(sandboxes), & &1.creator_actor) == [
             %{name: creator.account.name, source: :matched},
             %{name: "ci-token", source: :reported},
             %{name: nil, source: :unknown},
             %{name: nil, source: :unknown}
           ]
  end

  describe "agent environments" do
    test "create_agent_environment/2 stores the key encrypted and lists it back without it" do
      account = account_fixture()

      assert {:ok, %AgentEnvironment{} = agent_environment} =
               Sandboxes.create_agent_environment(account, %{
                 anthropic_environment_id: "env_123",
                 environment_key: "sk-ant-secret",
                 name: "prod",
                 vcpus: 4,
                 memory_mb: 8192
               })

      assert agent_environment.environment_key == "sk-ant-secret"
      assert agent_environment.vcpus == 4
      assert agent_environment.template == "default"

      %{rows: [[stored_key]]} =
        Repo.query!("SELECT environment_key FROM sandbox_agent_environments WHERE id = $1", [agent_environment.id])

      refute stored_key == "sk-ant-secret"
      refute inspect(agent_environment) =~ "sk-ant-secret"

      assert [%AgentEnvironment{id: id}] = Sandboxes.list_agent_environments(account)
      assert id == agent_environment.id
      assert {:ok, %AgentEnvironment{}} = Sandboxes.get_agent_environment(account, agent_environment.id)
      assert {:error, :not_found} = Sandboxes.get_agent_environment(account_fixture(), agent_environment.id)
    end

    test "create_agent_environment/2 rejects a duplicate anthropic environment id" do
      agent_environment = agent_environment_fixture(anthropic_environment_id: "env_dup")

      assert {:error, changeset} =
               Sandboxes.create_agent_environment(account_fixture(), %{
                 anthropic_environment_id: agent_environment.anthropic_environment_id,
                 environment_key: "key"
               })

      assert %{anthropic_environment_id: ["has already been taken"]} = errors_on(changeset)
    end

    test "a Linux environment boots only its own account's converted image, which it keeps from deletion" do
      account = account_fixture()
      sha256 = String.duplicate("c3", 32)
      source = "docker.io/library/ubuntu@sha256:#{String.duplicate("a1", 32)}"

      converted = fn owner, name ->
        {:ok, image} = Tuist.Images.register(owner, %{name: name, source: source})

        image
        |> Ecto.Changeset.change(state: "converted", build_id: Ecto.UUID.generate(), artifact: %{"sha256" => sha256})
        |> Repo.update!()
      end

      image = converted.(account, "ubuntu")
      foreign = converted.(account_fixture(), "ubuntu")
      {:ok, registered} = Tuist.Images.register(account, %{name: "unconverted", source: source})
      attrs = %{anthropic_environment_id: "env_image", environment_key: "key"}

      for id <- [foreign.id, registered.id] do
        assert {:error, changeset} = Sandboxes.create_agent_environment(account, Map.put(attrs, :account_image_id, id))
        assert errors_on(changeset).account_image_id == ["must be one of this account's converted images"]
      end

      assert {:error, changeset} =
               Sandboxes.create_agent_environment(
                 account,
                 Map.merge(attrs, %{platform: :darwin, account_image_id: image.id})
               )

      assert errors_on(changeset).account_image_id == ["is only available for Linux environments"]

      # Naming the template directly would boot the image without keeping it.
      assert {:error, changeset} =
               Sandboxes.create_agent_environment(account, Map.put(attrs, :template, "img-" <> sha256))

      assert errors_on(changeset).template == ["select an account image with account_image_id"]

      assert {:ok, environment} = Sandboxes.create_agent_environment(account, Map.put(attrs, :account_image_id, image.id))
      assert environment.template == "img-" <> sha256
      assert Tuist.Images.delete(account, image.id) == {:error, :in_use}

      assert {:ok, environment} = Sandboxes.update_agent_environment(environment, %{account_image_id: nil})
      assert environment.template == "default"
      assert :ok = Tuist.Images.delete(account, image.id)
    end

    test "delete_agent_environment/1 deletes the environment's sandboxes on their nodes first" do
      account = account_fixture()
      agent_environment = agent_environment_fixture(account: account)

      sandbox =
        sandbox_fixture(
          account: account,
          agent_environment_id: agent_environment.id,
          anthropic_session_id: "session_1",
          node_name: "node-a"
        )

      sandbox_id = sandbox.id

      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{}} end)

      assert {:ok, _deleted} = Sandboxes.delete_agent_environment(agent_environment)
      assert Repo.get(AgentEnvironment, agent_environment.id) == nil
      assert Repo.get(Sandbox, sandbox_id) == nil
    end
  end

  describe "create_sandbox/2" do
    test "inserts the row, boots the VM on a node with the template and records the placement" do
      account = account_fixture()

      expect(Capacity, :place, fn %{node_name: nil, template: "default"} -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a", "create", args, opts ->
        assert opts[:timeout] == 120_000
        assert %Sandbox{state: :creating} = Repo.get(Sandbox, args.sandbox_id)
        assert args.hostname == "sbx-" <> String.slice(args.sandbox_id, 0, 8)
        assert args.template == "default"
        # Every Linux sandbox bursts to 16 vCPUs and 16 GiB; its shape picks the request.
        assert args.vcpus == 16
        assert args.memory_mb == 16_384
        assert args.memory_request_mb == 4096
        assert args.workspace_gb == 10
        refute Map.has_key?(args, :xcode_version)
        {:ok, %{"boot_ms" => 180, "template_tag" => "sha-1"}}
      end)

      assert {:ok, %Sandbox{} = sandbox} = Sandboxes.create_sandbox(account, %{})
      assert sandbox.state == :running
      assert sandbox.node_name == "node-a"
      assert sandbox.template_tag == "sha-1"
      assert sandbox.hostname == "sbx-" <> String.slice(sandbox.id, 0, 8)
      assert sandbox.last_active_at
      assert [%Sandbox{id: id}] = Sandboxes.list_sandboxes(account)
      assert id == sandbox.id
      assert events(sandbox) == ["created", "started"]

      # Placed at once, so almost none of the boot passed before the create.
      assert [%{boot_source: "template", node_name: "node-a", wait_ms: wait_ms}] =
               ClickHouseRepo.all(
                 from(e in SandboxEvent,
                   where: e.sandbox_id == ^sandbox.id and e.event == "started",
                   select: %{boot_source: e.boot_source, node_name: e.node_name, wait_ms: e.wait_ms}
                 )
               )

      assert wait_ms < 1_000
    end

    test "installs the account's converted image from its artifact before booting it" do
      account = account_fixture()
      sha256 = String.duplicate("c3", 32)
      template = "img-" <> sha256
      key = "images/#{account.id}/artifact.tar.gz"

      Repo.insert!(%Image{
        account_id: account.id,
        name: "ubuntu",
        source: "docker.io/library/ubuntu@sha256:#{String.duplicate("a1", 32)}",
        state: "converted",
        artifact: %{"sha256" => sha256, "key" => key}
      })

      expect(Capacity, :place, fn %{template: ^template} -> {:ok, "node-a"} end)
      expect(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{name: "node-a", templates: [], account_images: true}} end)

      expect(Storage, :generate_download_url, fn ^key, %{id: account_id}, opts ->
        assert account_id == account.id
        assert opts[:expires_in] == 1800
        "https://storage.example/artifact"
      end)

      expect(Nodes, :call, fn "node-a", "install_template", install, _opts ->
        assert install == %{
                 name: template,
                 tag: binary_part(sha256, 0, 12),
                 artifact: %{url: "https://storage.example/artifact", sha256: sha256},
                 rootfs_bytes: 16 * 1024 * 1024 * 1024
               }

        {:ok, %{"install_ms" => 20_000}}
      end)

      expect(Nodes, :call, fn "node-a", "create", %{template: ^template}, _opts ->
        {:ok, %{"boot_ms" => 90, "template_tag" => binary_part(sha256, 0, 12)}}
      end)

      assert {:ok, %Sandbox{state: :running, template: ^template}} =
               Sandboxes.create_sandbox(account, %{template: template})

      # Another account cannot boot the same bytes, though a node holds them.
      reject(&Capacity.place/1)
      assert {:error, :image_not_runnable} = Sandboxes.create_sandbox(account_fixture(), %{template: template})
    end

    test "sends a template install again once a node that dropped it reconnects" do
      account = account_fixture()
      sha256 = String.duplicate("d4", 32)
      template = "img-" <> sha256

      Repo.insert!(%Image{
        account_id: account.id,
        name: "ubuntu",
        source: "docker.io/library/ubuntu@sha256:#{String.duplicate("a1", 32)}",
        state: "converted",
        artifact: %{"sha256" => sha256, "key" => "images/#{account.id}/artifact.tar.gz"}
      })

      old_socket = spawn(fn -> :ok end)
      new_socket = spawn(fn -> :ok end)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://storage.example/artifact" end)
      expect(Capacity, :place, fn %{template: ^template} -> {:ok, "node-a"} end)
      expect(Nodes, :lookup, fn "node-a" -> {:ok, old_socket, %{name: "node-a", templates: [], account_images: true}} end)

      expect(Nodes, :await_reconnect, fn "node-a", ^old_socket, _wait_ms ->
        {:ok, new_socket, %{name: "node-a"}}
      end)

      expect(Nodes, :call, fn "node-a", "install_template", %{name: ^template}, _opts -> {:error, :node_disconnected} end)

      expect(Nodes, :call, fn "node-a", "install_template", %{name: ^template}, _opts ->
        {:ok, %{"installed" => false}}
      end)

      expect(Nodes, :call, fn "node-a", "create", %{template: ^template}, _opts ->
        {:ok, %{"boot_ms" => 90, "template_tag" => binary_part(sha256, 0, 12)}}
      end)

      assert {:ok, %Sandbox{state: :running, template: ^template}} =
               Sandboxes.create_sandbox(account, %{template: template})
    end

    test "boots a Linux sandbox at the burst ceiling and sends its request" do
      account = account_fixture()
      expect(Capacity, :place, 2, fn _sandbox -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a", "create", args, _opts ->
        assert args.memory_mb == 16_384
        assert args.memory_request_mb == 4096
        {:ok, %{"boot_ms" => 180}}
      end)

      assert {:ok, %Sandbox{memory_mb: 4096, memory_limit_mb: 16_384}} = Sandboxes.create_sandbox(account, %{})

      # A request at the ceiling boots at itself, and a caller cannot set
      # the ceiling.
      expect(Nodes, :call, fn "node-a", "create", args, _opts ->
        assert args.memory_mb == 16_384
        refute Map.has_key?(args, :memory_request_mb)
        {:ok, %{"boot_ms" => 180}}
      end)

      assert {:ok, %Sandbox{memory_mb: 16_384, memory_limit_mb: nil}} =
               Sandboxes.create_sandbox(account, %{vcpus: 8, memory_mb: 16_384, memory_limit_mb: 45_056})
    end

    test "sends a Linux sandbox's egress policy with the Tuist URL's host, and refuses an invalid or macOS one" do
      account = account_fixture()
      expect(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)
      app_host = URI.parse(Tuist.Environment.app_url()).host

      expect(Nodes, :call, fn "node-a", "create", %{egress: egress}, _opts ->
        assert egress.cidrs -- ["#{app_host}/32"] == ["10.1.0.0/16"]
        assert egress.domains -- [app_host] == ["api.example.com", "*.example.org"]
        {:ok, %{"boot_ms" => 180}}
      end)

      assert {:ok, %Sandbox{egress: stored}} =
               Sandboxes.create_sandbox(account, %{
                 egress: %{"cidrs" => ["10.1.2.3/16"], "domains" => ["API.Example.com.", "*.example.org"]}
               })

      # Stored normalized: the network of the CIDR, lowercase names.
      assert stored == %{
               "cidrs" => ["10.1.0.0/16"],
               "domains" => ["api.example.com", "*.example.org"],
               "mode" => "enforce"
             }

      for bad <- [
            %{"cidrs" => ["example.com"]},
            %{"cidrs" => ["2001:db8::/32"]},
            %{"domains" => ["exa mple.com"]},
            %{"domains" => ["*"]},
            %{"ports" => [443]},
            %{"mode" => "log"},
            %{"domains" => List.duplicate("a.example.com", Tuist.Sandboxes.Egress.max_entries() + 1)}
          ] do
        assert {:error, %Ecto.Changeset{errors: [egress: _]}} = Sandboxes.create_sandbox(account, %{egress: bad})
      end

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Sandboxes.create_sandbox(account, %{platform: :darwin, vcpus: 8, memory_mb: 8192, egress: %{}})

      assert {"is Linux only for now", _} = errors[:egress]
    end

    test "creates a sandbox without internet that still reaches Tuist" do
      account = account_fixture()
      expect(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a", "create", %{egress: egress}, _opts ->
        assert egress.cidrs ++ egress.domains != []
        {:ok, %{"boot_ms" => 180}}
      end)

      assert {:ok, %Sandbox{egress: %{"cidrs" => [], "domains" => []}}} =
               Sandboxes.create_sandbox(account, %{egress: %{}})
    end

    test "does not resume a restricted sandbox on a node that no longer enforces egress" do
      sandbox =
        sandbox_fixture(state: :paused, node_name: "node-a", egress: %{"cidrs" => [], "domains" => []})

      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{egress: false}} end)
      reject(&Nodes.call/4)

      assert {:error, :egress_unsupported} = Sandboxes.resume(sandbox)
      assert Repo.reload!(sandbox).state == :paused
    end

    test "records a claimed warm VM as the boot source" do
      account = account_fixture()
      expect(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"boot_ms" => 900, "warm" => true}} end)

      assert {:ok, sandbox} = Sandboxes.create_sandbox(account, %{})

      assert [%{boot_source: "warm"}] =
               ClickHouseRepo.all(
                 from(e in SandboxEvent,
                   where: e.sandbox_id == ^sandbox.id and e.event == "started",
                   select: %{boot_source: e.boot_source}
                 )
               )
    end

    test "applies the requested shape" do
      account = account_fixture()

      expect(Capacity, :place, fn %{template: "xcode"} -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a",
                              "create",
                              %{template: "xcode", vcpus: 16, memory_mb: 16_384, workspace_gb: 40},
                              _ ->
        {:ok, %{}}
      end)

      assert {:ok, %Sandbox{vcpus: 16, memory_mb: 16_384, workspace_gb: 40, template: "xcode"}} =
               Sandboxes.create_sandbox(account, %{template: "xcode", vcpus: 8, memory_mb: 16_384, workspace_gb: 40})
    end

    test "marks the sandbox as errored when no node can host it" do
      account = account_fixture()
      expect(Capacity, :place, fn _ -> {:error, :no_node} end)

      assert {:error, :no_node} = Sandboxes.create_sandbox(account, %{})

      assert [%Sandbox{state: :error, node_name: nil, error_message: message} = sandbox] =
               Sandboxes.list_sandboxes(account)

      assert message =~ "no node"
      assert events(sandbox) == ["created", "failed"]
    end

    test "a create refused for room records no events and, with capacity_wait_ms, waits for room on the same row" do
      account = account_fixture()
      refused_ref = TuistTestSupport.TelemetryCapture.attach_event_handlers([[:tuist, :sandboxes, :refused]])
      expect(Capacity, :place, 3, fn _ -> {:error, :no_capacity} end)

      assert {:error, :no_capacity} = Sandboxes.create_sandbox(account, %{}, capacity_wait_ms: 25)

      assert [%Sandbox{state: :error, node_name: nil} = refused] = Sandboxes.list_sandboxes(account)
      assert events(refused) == []
      # One refusal for the create, however many placements it waited through.
      assert_received {[:tuist, :sandboxes, :refused], ^refused_ref, %{count: 1}, %{operation: :create}}
      refute_received {[:tuist, :sandboxes, :refused], ^refused_ref, _measurements, _metadata}

      expect(Capacity, :place, 2, fn _ -> {:error, :no_capacity} end)
      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      assert {:ok, %Sandbox{state: :running} = sandbox} = Sandboxes.create_sandbox(account, %{}, capacity_wait_ms: 5_000)
      assert events(sandbox) == ["created", "started"]

      # The two refusals' polls (10 ms each in tests) came before the create.
      assert [%{wait_ms: wait_ms, duration_ms: duration_ms}] =
               ClickHouseRepo.all(
                 from(e in SandboxEvent,
                   where: e.sandbox_id == ^sandbox.id and e.event == "started",
                   select: %{wait_ms: e.wait_ms, duration_ms: e.duration_ms}
                 )
               )

      assert wait_ms >= 20
      assert wait_ms <= duration_ms
    end

    test "a create without capacity_wait_ms answers a refusal at once" do
      account = account_fixture()
      expect(Capacity, :place, fn _ -> {:error, :no_capacity} end)

      assert {:error, :no_capacity} = Sandboxes.create_sandbox(account, %{})
    end

    test "an unowned simulator host boots for no account, records nothing, and leaves no row when refused" do
      attrs = %{platform: :linux, template: "android", vcpus: 4, memory_mb: 8192, workspace_gb: 16}
      expect(Capacity, :place, fn %{account_id: nil, simulator_host: true} -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"template_tag" => "sha-1"}} end)

      assert {:ok, %Sandbox{state: :running, account_id: nil, node_name: "node-a"} = sandbox} =
               Sandboxes.create_unowned_sandbox(attrs)

      assert events(sandbox) == []

      expect(Capacity, :place, fn _ -> {:error, :no_capacity} end)
      assert {:error, :no_capacity} = Sandboxes.create_unowned_sandbox(attrs)
      assert Repo.all(from(s in Sandbox, where: is_nil(s.account_id), select: s.id)) == [sandbox.id]
    end

    test "a before_insert refusal answers the create without a row or a placement" do
      account = account_fixture()
      reject(Capacity, :place, 1)
      refuse = fn -> {:error, :fleet_full} end
      attrs = %{platform: :linux, template: "android", vcpus: 4, memory_mb: 8192, workspace_gb: 16}

      # As `Simulators` creates an account's emulator host.
      stub(Tuist.FeatureFlags, :cloud_simulators_enabled?, fn _account -> true end)

      assert {:error, :fleet_full} =
               Sandboxes.create_sandbox(account, attrs, before_insert: refuse, simulator_host: true)

      assert {:error, :fleet_full} = Sandboxes.create_unowned_sandbox(attrs, before_insert: refuse)
      refute Repo.exists?(from(s in Sandbox, where: s.account_id == ^account.id or is_nil(s.account_id)))
    end

    test "an unowned Mac boots the bundle template of its Xcode and macOS release" do
      stub(Tuist.Environment, :macos_sandbox_bundles, fn ->
        [%{name: "bundle-27-macos-27", os_version: "macos-27", xcode_versions: ["27.2"]}]
      end)

      stub(Tuist.Environment, :macos_sandbox_xcode_versions, fn -> ["27.2"] end)

      expect(Capacity, :place, fn %{template: template} ->
        send(self(), {:placed, template})
        {:error, :no_capacity}
      end)

      Sandboxes.create_unowned_sandbox(%{
        platform: :darwin,
        vcpus: 8,
        memory_mb: 24_576,
        xcode_version: "27.2",
        os_version: "macos-27"
      })

      assert_received {:placed, "macos-bundle-27-macos-27-xcode-27-2"}
    end

    test "marks the sandbox as errored when the node rejects the create" do
      account = account_fixture()
      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:error, "jailer exited with status 1"} end)

      assert {:error, "jailer exited with status 1"} = Sandboxes.create_sandbox(account, %{})
      assert [%Sandbox{state: :error, error_message: "jailer exited with status 1"}] = Sandboxes.list_sandboxes(account)
    end

    test "rejects an invalid shape without touching a node" do
      reject(&Capacity.place/1)
      assert {:error, %Ecto.Changeset{}} = Sandboxes.create_sandbox(account_fixture(), %{vcpus: 0})
    end

    test "refuses a platform the account may not create on without a row, and still creates on the other" do
      account = account_fixture()
      account_id = account.id
      stub(Tuist.FeatureFlags, :sandbox_platform_enabled?, fn %{id: ^account_id}, platform -> platform == :linux end)

      # The API passes the platform as a string; Amp Orbs pass an atom.
      assert {:error, {:platform_not_enabled, :darwin}} = Sandboxes.create_sandbox(account, %{platform: "darwin"})
      assert {:error, {:platform_not_enabled, :darwin}} = Sandboxes.create_sandbox(account, %{platform: :darwin})
      assert Repo.all(from(s in Sandbox, where: s.account_id == ^account_id)) == []

      expect(Capacity, :place, fn %{template: "default"} -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a", "create", _args, _opts ->
        {:ok, %{"boot_ms" => 180, "template_tag" => "sha-1"}}
      end)

      assert {:ok, %Sandbox{platform: :linux, state: :running}} = Sandboxes.create_sandbox(account, %{})
    end

    test "only an emulator host boots the android template, whose guest gets /dev/kvm" do
      account = account_fixture()
      account_id = account.id

      test_pid = self()

      stub(Capacity, :place, fn sandbox ->
        send(test_pid, {:placed, sandbox.simulator_host})
        {:ok, "node-a"}
      end)

      stub(Capacity, :holding_nodes, fn _template -> [] end)

      # A plain create naming the template, as the API, CLI or `create_sandbox` would.
      assert {:error, :template_reserved} = Sandboxes.create_sandbox(account, %{platform: :linux, template: "android"})

      # The API, CLI and MCP `create_sandbox` path, for an account token that only uses sandboxes.
      token = %Tuist.Accounts.AuthenticatedAccount{
        account: account,
        scopes: ["account:sandboxes:write"],
        all_projects: true
      }

      assert {:error, reason} =
               Query.run(:create, account, %{"platform" => "linux", "template" => "android"}, token)

      assert %{code: "invalid_parameters"} = Query.error(reason)
      refute_received {:placed, _}
      assert Repo.all(from(s in Sandbox, where: s.account_id == ^account_id)) == []

      stub(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"boot_ms" => 180}} end)
      stub(Tuist.FeatureFlags, :cloud_simulators_enabled?, fn _account -> true end)

      assert {:ok, %Sandbox{template: "android", simulator_host: true}} =
               Sandboxes.create_sandbox(account, %{platform: :linux, template: "android"}, simulator_host: true)

      assert_received {:placed, true}
    end

    test "opens a simulator's Mac under the cloud simulators flag instead of the sandbox platform flags" do
      account = account_fixture()
      stub(Tuist.FeatureFlags, :sandbox_platform_enabled?, fn _account, _platform -> false end)
      stub(Tuist.FeatureFlags, :cloud_simulators_enabled?, fn _account -> false end)

      assert {:error, {:platform_not_enabled, :darwin}} =
               Sandboxes.create_sandbox(account, %{platform: :darwin}, simulator_host: true)

      stub(Tuist.FeatureFlags, :cloud_simulators_enabled?, fn _account -> true end)
      result = Sandboxes.create_sandbox(account, %{platform: :darwin}, simulator_host: true)
      refute match?({:error, {:platform_not_enabled, _}}, result)
      assert {:error, {:platform_not_enabled, :darwin}} = Sandboxes.create_sandbox(account, %{platform: :darwin})
    end

    test "refuses a Linux VM on a Mac without its flag, or with an Xcode, before touching a node" do
      account = account_fixture()
      account_id = account.id
      stub(Tuist.FeatureFlags, :apple_silicon_linux_sandboxes_enabled?, fn %{id: ^account_id} -> false end)

      assert {:error, {:platform_not_enabled, :apple_silicon_linux}} =
               Sandboxes.create_sandbox(account, %{template: "linux-arm64"})

      stub(Tuist.FeatureFlags, :apple_silicon_linux_sandboxes_enabled?, fn %{id: ^account_id} -> true end)

      assert {:error, :invalid_parameters} =
               Sandboxes.create_sandbox(account, %{template: "linux-arm64", xcode_version: "26.0"})

      assert Repo.all(from(s in Sandbox, where: s.account_id == ^account_id)) == []
    end
  end

  test "platform_defaults/1 puts a Linux template without a platform on the Macs" do
    assert %{platform: :darwin, template: "linux-arm64", vcpus: 8, memory_mb: 8192} =
             Sandboxes.platform_defaults(%{template: "linux-arm64"})

    assert %{platform: :linux, template: "linux-arm64"} =
             Sandboxes.platform_defaults(%{platform: :linux, template: "linux-arm64"})

    assert Sandboxes.workspace(%Sandbox{platform: :darwin, template: "linux-arm64"}) == "/home/runner/work"
    assert Sandboxes.workspace(%Sandbox{platform: :darwin, template: "macos"}) == "/Users/runner/work"
  end

  describe "pause/1 and resume/1" do
    test "pause/1 snapshots a running sandbox after syncing its disks" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_work_id: "amp:orb", residency_epoch: 3)
      sandbox_id = sandbox.id

      expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: ^sandbox_id, sync_disks: true}, _opts ->
        {:ok, %{"snapshot_ms" => 300, "mem_bytes" => 1024}}
      end)

      assert {:ok, %Sandbox{state: :paused, paused_at: %DateTime{}, residency_work_id: nil, residency_epoch: 4}} =
               Sandboxes.pause(sandbox)

      assert %Sandbox{state: :paused, residency_work_id: nil, residency_epoch: 4} = Repo.reload!(sandbox)
      assert events(sandbox) == ["paused"]
    end

    test "pause/1 bills the time since the last report from the CPU and memory the node read as it paused" do
      # 2 GiB of memory: a guarantee of half a vCPU, 10 s of CPU over 20 s.
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", memory_mb: 2048)
      old_daemon = sandbox_fixture(state: :running, node_name: "node-a")

      Repo.update_all(from(s in Sandbox, where: s.id in ^[sandbox.id, old_daemon.id]),
        set: [metered_cpu_ms: 10_000, metered_at: DateTime.add(DateTime.utc_now(), -20, :second)]
      )

      stub(Nodes, :call, fn "node-a", "pause", %{sandbox_id: id}, _opts ->
        if id == sandbox.id,
          # 2612 MiB at the pause: 500 MiB past the request and the VMM's 64 MiB.
          do:
            {:ok,
             %{
               "snapshot_ms" => 300,
               "mem_bytes" => 1024,
               "cpu_ms" => 30_000,
               "memory_anon_bytes" => 2500 * 1024 * 1024,
               "memory_file_bytes" => 112 * 1024 * 1024
             }},
          else: {:ok, %{"snapshot_ms" => 300, "mem_bytes" => 1024}}
      end)

      assert {:ok, %Sandbox{state: :paused, metered_at: nil}} = Sandboxes.pause(sandbox)
      assert {:ok, %Sandbox{state: :paused}} = Sandboxes.pause(old_daemon)

      assert [%{sandbox_id: sandbox_id, used: 20_000, billed: 20_000, duration_ms: duration_ms, excess: excess}] =
               ClickHouseRepo.all(
                 from(u in UsageEvent,
                   where: u.sandbox_id in ^[sandbox.id, old_daemon.id],
                   select: %{
                     sandbox_id: u.sandbox_id,
                     used: u.used_cpu_ms,
                     billed: u.billed_cpu_ms,
                     duration_ms: u.duration_ms,
                     excess: u.excess_memory_mib_ms
                   }
                 )
               )

      assert sandbox_id == sandbox.id
      assert duration_ms in 20_000..20_500
      assert excess == 500 * duration_ms
    end

    test "pause/1 leaves the sandbox running when the node refuses" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:error, "worker running"} end)

      assert {:error, "worker running"} = Sandboxes.pause(sandbox)
      assert %Sandbox{state: :running} = Repo.reload!(sandbox)
    end

    test "pause/1 records a pause the node finished after its connection dropped" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 3)
      sandbox_id = sandbox.id
      old_socket = spawn(fn -> :ok end)
      stub(Nodes, :lookup, fn "node-a" -> {:ok, old_socket, %{name: "node-a"}} end)

      expect(Nodes, :await_reconnect, fn "node-a", ^old_socket, _wait_ms ->
        {:ok, spawn(fn -> :ok end), %{name: "node-a"}}
      end)

      expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: ^sandbox_id}, _opts -> {:error, :node_disconnected} end)

      expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: ^sandbox_id}, _opts ->
        {:error, "sandbox is not running: #{sandbox_id} is paused"}
      end)

      assert {:ok, %Sandbox{state: :paused, residency_epoch: 4}} = Sandboxes.pause(sandbox)
      assert %Sandbox{state: :paused, paused_at: %DateTime{}} = Repo.reload!(sandbox)
      assert events(sandbox) == ["paused"]
    end

    test "pause/1 records a pause the node made for a replica that stopped before it answered" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 3)
      sandbox_id = sandbox.id

      expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: ^sandbox_id}, _opts ->
        {:error, "sandbox is not running: #{sandbox_id} is paused"}
      end)

      assert {:ok, %Sandbox{state: :paused, residency_epoch: 4}} = Sandboxes.pause(sandbox)
      assert events(sandbox) == ["paused"]
    end

    test "pause/1 leaves the sandbox running when its node does not come back" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      expect(Nodes, :await_reconnect, fn "node-a", _gone, _wait_ms -> {:error, :not_connected} end)
      expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:error, :node_disconnected} end)

      assert {:error, :node_disconnected} = Sandboxes.pause(sandbox)
      assert %Sandbox{state: :running} = Repo.reload!(sandbox)
    end

    test "pause/1 refuses a sandbox that is not running" do
      assert {:error, {:invalid_state, :paused}} = Sandboxes.pause(sandbox_fixture(state: :paused))
      assert {:error, {:invalid_state, :error}} = Sandboxes.pause(sandbox_fixture(state: :error))
    end

    test "resume/1 restores a paused sandbox" do
      node_visible()
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a", paused_at: DateTime.utc_now())
      sandbox_id = sandbox.id

      expect(Nodes, :call, fn "node-a", "resume", %{sandbox_id: ^sandbox_id}, opts ->
        assert opts[:timeout] == 120_000
        {:ok, %{"restore_ms" => 90}}
      end)

      assert {:ok, %Sandbox{state: :running, paused_at: nil, last_active_at: %DateTime{}}} = Sandboxes.resume(sandbox)
    end

    test "resume/1 refuses an android sandbox that is not an emulator host, paused or archived" do
      node_visible()
      reject(&Nodes.call/4)

      # Rows from before `create_sandbox/3` refused the template.
      paused = sandbox_fixture(state: :paused, node_name: "node-a", template: "android", simulator_host: false)
      archived = sandbox_fixture(state: :archived, template: "android", simulator_host: false)

      assert {:error, :template_reserved} = Sandboxes.resume(paused)
      assert {:error, :template_reserved} = Sandboxes.ensure_running(archived)
      assert %Sandbox{state: :paused} = Repo.reload!(paused)
      assert %Sandbox{state: :archived} = Repo.reload!(archived)
    end

    test "resume/1 keeps the sandbox paused when its node is away" do
      node_visible()
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:error, :not_connected} end)

      assert {:error, :not_connected} = Sandboxes.resume(sandbox)
      assert %Sandbox{state: :paused} = Repo.reload!(sandbox)
    end

    test "resume/1 marks the sandbox as errored when the node fails the restore" do
      node_visible()
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:error, "snapshot load failed"} end)

      assert {:error, "snapshot load failed"} = Sandboxes.resume(sandbox)
      assert %Sandbox{state: :error, error_message: "snapshot load failed"} = Repo.reload!(sandbox)
    end

    test "resume/1 holds the memory reservation through the restore and drops it on a transient failure" do
      node_visible()
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a")

      expect(Nodes, :call, fn "node-a", "resume", %{sandbox_id: sandbox_id}, _opts ->
        assert %Sandbox{state: :resuming} = Repo.get(Sandbox, sandbox_id)
        {:error, :timeout}
      end)

      assert {:error, :timeout} = Sandboxes.resume(sandbox)
      assert %Sandbox{state: :paused} = Repo.reload!(sandbox)
    end

    test "resume/1 refuses without touching the node when the node has no room" do
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a")
      expect(Capacity, :admit, fn %Sandbox{state: :paused}, _opts -> {:error, :no_capacity} end)
      reject(&Nodes.call/4)

      assert {:error, :no_capacity} = Sandboxes.resume(sandbox)
      assert %Sandbox{state: :paused} = Repo.reload!(sandbox)
    end

    test "resume/1 restores a cached sandbox on another node when its own node has no room" do
      sandbox =
        sandbox_fixture(
          state: :paused,
          node_name: "node-a",
          paused_at: DateTime.add(DateTime.utc_now(), -30, :minute),
          residency_epoch: 2,
          archive_cached_epoch: 2,
          archive_key: "sandbox-archives/cached.sbxa",
          archive_bytes: 1024,
          archive_sha256: "abc123",
          archived_at: DateTime.add(DateTime.utc_now(), -10, :minute)
        )

      expect(Capacity, :admit, fn %Sandbox{state: :paused}, _opts -> {:error, :no_capacity} end)
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: id}, _opts when id == sandbox.id -> {:ok, %{}} end)
      expect(Storage, :generate_download_url, fn "sandbox-archives/cached.sbxa", _account, _opts -> "https://s3/get" end)
      expect(Capacity, :place, fn %Sandbox{state: :creating} -> {:ok, "node-b"} end)

      expect(Nodes, :call, fn "node-b", "create", %{from_archive: %{url: "https://s3/get"}}, _opts ->
        {:ok, %{"boot_ms" => 900}}
      end)

      expect(Storage, :delete_object, fn "sandbox-archives/cached.sbxa", _account -> :ok end)

      assert {:ok, %Sandbox{state: :running, node_name: "node-b"}} = Sandboxes.resume(sandbox)
      refute_enqueued(worker: ArchiveSandboxesWorker, args: %{sandbox_id: sandbox.id})
    end

    test "ensure_running/1 resumes only when paused" do
      node_visible()
      running = sandbox_fixture(state: :running)
      assert {:ok, ^running} = Sandboxes.ensure_running(running)

      paused = sandbox_fixture(state: :paused, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)
      assert {:ok, %Sandbox{state: :running}} = Sandboxes.ensure_running(paused)

      assert {:error, {:invalid_state, :error}} = Sandboxes.ensure_running(sandbox_fixture(state: :error))
    end

    test "ensure_running/1 waits for a restore in flight instead of refusing the creating sandbox" do
      archived = sandbox_fixture(state: :archived, archived_at: DateTime.utc_now(), node_name: nil)
      test_pid = self()

      # An earlier request's restore: it holds the lock while the row says creating.
      restore =
        Task.async(fn ->
          Sandboxes.with_sandbox_lock(archived.id, fn ->
            creating = archived |> Ecto.Changeset.change(state: :creating) |> Repo.update!()
            send(test_pid, {:creating, creating})
            assert_receive :boot_done, 5_000
            creating |> Ecto.Changeset.change(state: :running, node_name: "node-b") |> Repo.update()
          end)
        end)

      assert_receive {:creating, creating}, 5_000
      waiting = Task.async(fn -> Sandboxes.ensure_running(creating) end)
      refute Task.yield(waiting, 200)

      send(restore.pid, :boot_done)
      assert {:ok, %Sandbox{state: :running}} = Task.await(restore)
      assert {:ok, %Sandbox{state: :running, node_name: "node-b"}} = Task.await(waiting)
    end

    test "ensure_running/1 refuses a creating sandbox no request is booting" do
      reject(&Nodes.call/4)

      assert {:error, {:invalid_state, :creating}} =
               Sandboxes.ensure_running(sandbox_fixture(state: :creating, node_name: nil))
    end
  end

  describe "delete/1" do
    test "tears the VM down on its node and removes the row" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      sandbox_id = sandbox.id

      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^sandbox_id}, _opts ->
        assert %Sandbox{state: :deleted} = Repo.get(Sandbox, sandbox_id)
        {:ok, %{}}
      end)

      assert {:ok, %Sandbox{}} = Sandboxes.delete(sandbox)
      assert Repo.get(Sandbox, sandbox_id) == nil
      assert events(sandbox) == ["deleted"]
    end

    test "deletes a macOS sandbox on its host's current incarnation, not the row's" do
      sandbox =
        sandbox_fixture(state: :error, node_name: "node-a", platform: :darwin, node_uid: "node-uid-before")

      sandbox_id = sandbox.id
      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{platform: "darwin", generation: "node-uid-now"}} end)

      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^sandbox_id, node_uid: "node-uid-now"}, _opts ->
        {:ok, %{}}
      end)

      assert {:ok, %Sandbox{}} = Sandboxes.delete(sandbox)
      assert Repo.get(Sandbox, sandbox_id) == nil
    end

    test "removes the row when the node is not connected" do
      sandbox = sandbox_fixture(state: :paused, node_name: "node-gone")
      expect(Nodes, :call, fn "node-gone", "delete", _args, _opts -> {:error, :not_connected} end)

      assert {:ok, %Sandbox{}} = Sandboxes.delete(sandbox)
      assert Repo.get(Sandbox, sandbox.id) == nil
    end

    test "removes a row that never reached a node" do
      sandbox = sandbox_fixture(state: :error, node_name: nil)
      reject(&Nodes.call/4)

      assert {:ok, %Sandbox{}} = Sandboxes.delete(sandbox)
      assert Repo.get(Sandbox, sandbox.id) == nil
    end

    test "succeeds for a sandbox another delete removed while it waited for the lock" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      Repo.delete!(sandbox)
      reject(&Nodes.call/4)

      assert {:ok, %Sandbox{}} = Sandboxes.delete(sandbox)
    end

    test "a delete after placement stops the boot before the node receives create" do
      account = account_fixture()

      expect(Capacity, :place, fn sandbox ->
        assert {:ok, _} = Sandboxes.delete(sandbox)
        {:ok, "node-a"}
      end)

      reject(&Nodes.call/4)
      assert {:error, :deleted} = Sandboxes.create_sandbox(account, %{})
    end

    test "a create its node failed because the sandbox was deleted meanwhile answers deleted and leaves the delete alone" do
      account = account_fixture()

      expect(Capacity, :place, fn sandbox ->
        Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [node_name: "node-a"])
        {:ok, "node-a"}
      end)

      # The delete in flight marked the row and waits on the node, which, as a
      # Mac does when the delete cancels the create's wait for capacity,
      # fails the create.
      expect(Nodes, :call, fn "node-a", "create", %{sandbox_id: sandbox_id}, _opts ->
        Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox_id),
          set: [state: :deleted, delete_requested_at: DateTime.utc_now(:second)]
        )

        {:error, "sandbox was deleted while its create waited for capacity"}
      end)

      assert {:error, :deleted} = Sandboxes.create_sandbox(account, %{})

      assert [%Sandbox{state: :deleted, error_message: nil}] =
               Repo.all(from(s in Sandbox, where: s.account_id == ^account.id))
    end

    test "a create that finishes after its sandbox was deleted tears its VM down" do
      account = account_fixture()
      test_pid = self()

      # Placement records the node on the row, as `Capacity.place/1` does.
      expect(Capacity, :place, fn sandbox ->
        Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [node_name: "node-a"])
        {:ok, "node-a"}
      end)

      # The account deletes the sandbox while its VM is still booting. The node
      # answers the delete before the VM exists, so the row goes away.
      expect(Nodes, :call, fn "node-a", "create", %{sandbox_id: sandbox_id}, _opts ->
        assert {:ok, _deleted} = Sandbox |> Repo.get!(sandbox_id) |> Sandboxes.delete()
        {:ok, %{"boot_ms" => 180}}
      end)

      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)

      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: sandbox_id}, _opts ->
        send(test_pid, {:torn_down, sandbox_id})
        {:ok, %{}}
      end)

      assert {:error, :deleted} = Sandboxes.create_sandbox(account, %{})
      assert Repo.all(from(s in Sandbox, where: s.account_id == ^account.id)) == []
      assert_received {:torn_down, _sandbox_id}
    end

    test "a create that finishes after its sandbox's delete failed retries the delete" do
      account = account_fixture()

      expect(Capacity, :place, fn sandbox ->
        Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [node_name: "node-a"])
        {:ok, "node-a"}
      end)

      # The node cannot delete the VM it is still creating, so the delete fails.
      expect(Nodes, :call, fn "node-a", "create", %{sandbox_id: sandbox_id}, _opts ->
        assert {:error, :timeout} = Sandbox |> Repo.get!(sandbox_id) |> Sandboxes.delete()
        {:ok, %{"boot_ms" => 180}}
      end)

      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:error, :timeout} end)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)

      assert {:error, :deleted} = Sandboxes.create_sandbox(account, %{})
      assert Repo.all(from(s in Sandbox, where: s.account_id == ^account.id)) == []
    end

    test "a create still heals an error the stuck-create reaper wrote while it booted" do
      account = account_fixture()

      expect(Capacity, :place, fn sandbox ->
        Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [node_name: "node-a"])
        {:ok, "node-a"}
      end)

      expect(Nodes, :call, fn "node-a", "create", %{sandbox_id: sandbox_id}, _opts ->
        Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox_id),
          set: [state: :error, error_message: "missing on node"]
        )

        {:ok, %{"boot_ms" => 180}}
      end)

      assert {:ok, %Sandbox{state: :running}} = Sandboxes.create_sandbox(account, %{})
    end

    test "keeps the row as errored when the node fails the delete" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:error, "netns busy"} end)

      assert {:error, "netns busy"} = Sandboxes.delete(sandbox)
      assert %Sandbox{state: :error, error_message: "netns busy"} = Repo.reload!(sandbox)
    end

    test "keeps an errored row errored when its delete fails with the same error" do
      sandbox =
        sandbox_fixture(
          platform: :darwin,
          state: :error,
          node_name: "node-a",
          error_message: "node disconnected during the operation"
        )

      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:error, :node_disconnected} end)

      assert {:error, :node_disconnected} = Sandboxes.delete(sandbox)
      assert %Sandbox{state: :error} = Repo.reload!(sandbox)
    end
  end

  describe "exec/3" do
    test "streams the command output back and returns the exit code" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      sandbox_id = sandbox.id

      expect(Nodes, :call, fn "node-a", "exec", args, opts ->
        assert %{sandbox_id: ^sandbox_id, cmd: ["/bin/bash", "-lc", "ls"], cwd: "/workspace", timeout_ms: 5_000} = args
        # Outlasts sandboxd's hold on the exec: its deadline, `timeout_ms`
        # plus 10 s, and up to 5 s to kill the guest process.
        assert opts[:timeout] > 5_000 + 10_000 + 5_000
        opts[:on_stream].({:stdout, "a\n"})
        opts[:on_stream].({:stderr, "warn\n"})
        opts[:on_stream].({:stdout, "b\n"})
        {:ok, %{"exit_code" => 3}}
      end)

      assert {:ok, %{exit_code: 3, stdout: "a\nb\n", stderr: "warn\n"}} =
               Sandboxes.exec(sandbox, ["/bin/bash", "-lc", "ls"], timeout_ms: 5_000)
    end

    test "resumes a paused sandbox before running the command" do
      node_visible()
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a")

      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)

      assert {:ok, %{exit_code: 0, stdout: "", stderr: ""}} = Sandboxes.exec(sandbox, ["/bin/true"])
      assert %Sandbox{state: :running} = Repo.reload!(sandbox)
    end

    test "waits out a pause the command raced with, then resumes the sandbox and runs it" do
      node_visible()
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")

      # The idle pause reached the node first; by the time the exec retries,
      # the row says paused.
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts ->
        sandbox |> Ecto.Changeset.change(state: :paused) |> Repo.update!()
        {:error, "sandbox is being paused: #{sandbox.id}"}
      end)

      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)

      assert {:ok, %{exit_code: 0}} = Sandboxes.exec(sandbox, ["/bin/true"])
      assert %Sandbox{state: :running} = Repo.reload!(sandbox)
    end

    test "returns the node error" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:error, :timeout} end)

      assert {:error, :timeout} = Sandboxes.exec(sandbox, ["/bin/sleep", "100"])
    end
  end

  describe "open_pty/1 and open_port/3 on Linux" do
    # The node refuses the admission while it pauses the sandbox; by the time
    # the admission retries, the pause committed and the row says paused.
    setup do
      node_visible()

      stub(Nodes, :lookup, fn "node-a" ->
        {:ok, self(), %{direct_exec_endpoint: "http://10.0.0.7:7071", port_relay_endpoint: "10.0.0.7:7072"}}
      end)

      sandbox = sandbox_fixture(state: :running, node_name: "node-a")

      refuse = fn ->
        sandbox |> Ecto.Changeset.change(state: :paused) |> Repo.update!()
        {:error, "sandbox is being paused: #{sandbox.id}"}
      end

      %{sandbox: sandbox, refuse: refuse}
    end

    test "a terminal waits out a pause it raced with and resumes the sandbox", %{sandbox: sandbox, refuse: refuse} do
      expect(Nodes, :call, fn "node-a", "open_pty", _args, _opts -> refuse.() end)
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)
      expect(Nodes, :call, fn "node-a", "open_pty", _args, _opts -> {:ok, %{}} end)

      assert {:ok, %{relay_host: "10.0.0.7", relay_port: 7071}} = Sandboxes.open_pty(sandbox)
      assert %Sandbox{state: :running} = Repo.reload!(sandbox)
    end

    test "a port waits out a pause it raced with and resumes the sandbox", %{sandbox: sandbox, refuse: refuse} do
      expect(Nodes, :call, fn "node-a", "open_port", _args, _opts -> refuse.() end)
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)
      expect(Nodes, :call, fn "node-a", "open_port", %{port: 22}, _opts -> {:ok, %{}} end)

      assert {:ok, %{relay_host: "10.0.0.7", relay_port: 7072}} = Sandboxes.open_port(sandbox, 22)
      assert %Sandbox{state: :running} = Repo.reload!(sandbox)
    end
  end

  describe "residencies and node events" do
    test "worker_exited clears the residency, bumps the epoch and schedules the pause" do
      agent_environment = agent_environment_fixture(pause_grace_seconds: 45)

      sandbox =
        sandbox_fixture(
          state: :running,
          node_name: "node-a",
          agent_environment_id: agent_environment.id,
          anthropic_session_id: "session_1",
          residency_work_id: "work_1",
          residency_epoch: 1
        )

      assert :ok =
               Sandboxes.handle_node_event("node-a", %{
                 "event" => "worker_exited",
                 "sandbox_id" => sandbox.id,
                 "exit_code" => 0,
                 "duration_ms" => 10
               })

      assert %Sandbox{residency_work_id: nil, residency_epoch: 2, last_active_at: %DateTime{}} = Repo.reload!(sandbox)

      assert [job] = all_enqueued(worker: PauseSandboxWorker)
      assert job.args == %{"sandbox_id" => sandbox.id, "residency_epoch" => 2}
      assert DateTime.diff(job.scheduled_at, DateTime.utc_now()) in 40..46
    end

    test "a second worker_exited replaces the pending pause with the newer epoch" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 0)

      assert :ok = Sandboxes.handle_node_event("node-a", %{"event" => "worker_exited", "sandbox_id" => sandbox.id})
      assert {:ok, _} = Sandboxes.begin_residency(Repo.reload!(sandbox), "work_2")
      assert :ok = Sandboxes.handle_node_event("node-a", %{"event" => "worker_exited", "sandbox_id" => sandbox.id})

      assert [job] = all_enqueued(worker: PauseSandboxWorker)
      assert job.args == %{"sandbox_id" => sandbox.id, "residency_epoch" => 3}
    end

    test "a late worker_exited of an earlier worker leaves the next turn's residency alone" do
      sandbox =
        sandbox_fixture(state: :running, node_name: "node-a", residency_work_id: "work_1", residency_epoch: 1)

      # The node frees work_1's slot before its exit reaches the server, so
      # work_2's turn can start first.
      assert {:ok, _} = Sandboxes.begin_residency(Repo.reload!(sandbox), "work_2")

      assert :ok =
               Sandboxes.handle_node_event("node-a", %{
                 "event" => "worker_exited",
                 "sandbox_id" => sandbox.id,
                 "work_id" => "work_1"
               })

      assert %Sandbox{residency_work_id: "work_2", residency_epoch: 2} = Repo.reload!(sandbox)
      assert [] = all_enqueued(worker: PauseSandboxWorker)

      assert :ok =
               Sandboxes.handle_node_event("node-a", %{
                 "event" => "worker_exited",
                 "sandbox_id" => sandbox.id,
                 "work_id" => "work_2"
               })

      assert %Sandbox{residency_work_id: nil, residency_epoch: 3} = Repo.reload!(sandbox)
      assert [%{args: %{"residency_epoch" => 3}}] = all_enqueued(worker: PauseSandboxWorker)
    end

    test "a report's finished work ends that residency when its worker_exited was lost, not a newer one" do
      sandbox =
        sandbox_fixture(state: :running, node_name: "node-a", residency_work_id: "work_2", residency_epoch: 1)

      # A daemon handover stopped the worker after its server connection
      # closed, so only the next daemon's reports say the work finished.
      report = fn work_id ->
        %{"sandboxes" => [%{"id" => sandbox.id, "state" => "running", "finished_work_id" => work_id}]}
      end

      assert :ok = Sandboxes.reconcile_node_report("node-a", report.("work_1"))
      assert %Sandbox{residency_work_id: "work_2", residency_epoch: 1} = Repo.reload!(sandbox)

      assert :ok = Sandboxes.reconcile_node_report("node-a", report.("work_2"))
      assert %Sandbox{residency_work_id: nil, residency_epoch: 2} = Repo.reload!(sandbox)
      assert [%{args: %{"residency_epoch" => 2}}] = all_enqueued(worker: PauseSandboxWorker)
    end

    test "worker_exited for an unknown sandbox is ignored" do
      assert :ok =
               Sandboxes.handle_node_event("node-a", %{"event" => "worker_exited", "sandbox_id" => Ecto.UUID.generate()})

      assert [] = all_enqueued(worker: PauseSandboxWorker)
    end

    test "sandbox_died marks the sandbox as errored and ends its residency" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_work_id: "work_1", residency_epoch: 4)

      assert :ok =
               Sandboxes.handle_node_event("node-a", %{
                 "event" => "sandbox_died",
                 "sandbox_id" => sandbox.id,
                 "reason" => "firecracker exited"
               })

      assert %Sandbox{state: :error, error_message: "firecracker exited", residency_work_id: nil, residency_epoch: 5} =
               Repo.reload!(sandbox)

      assert events(sandbox) == ["failed"]
    end

    test "another node's worker_exited and sandbox_died leave a sandbox alone" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-b", residency_work_id: "work_1", residency_epoch: 1)
      placing = sandbox_fixture(state: :creating, node_name: nil)

      for event <- [
            %{"event" => "worker_exited", "sandbox_id" => sandbox.id},
            %{"event" => "worker_exited", "sandbox_id" => sandbox.id, "work_id" => "work_1"},
            %{"event" => "sandbox_died", "sandbox_id" => sandbox.id, "reason" => "firecracker exited"},
            %{"event" => "sandbox_died", "sandbox_id" => placing.id, "reason" => "firecracker exited"}
          ] do
        assert :ok = Sandboxes.handle_node_event("node-a", event)
      end

      assert %Sandbox{state: :running, residency_work_id: "work_1", residency_epoch: 1} = Repo.reload!(sandbox)
      assert %Sandbox{state: :creating, node_name: nil} = Repo.reload!(placing)
      assert [] = all_enqueued(worker: PauseSandboxWorker)
    end
  end

  describe "reconcile_node_report/2" do
    test "a node pause ends residency and records its observation time, including already paused legacy rows" do
      for state <- [:running, :paused] do
        sandbox =
          [
            state: state,
            node_name: "node-a",
            amp_orb_id: "orb-#{state}",
            residency_work_id: "amp:orb",
            residency_epoch: 3
          ]
          |> sandbox_fixture()
          |> backdate(60)

        report = %{"sandboxes" => [%{"id" => sandbox.id, "state" => "paused"}]}
        before_report = DateTime.utc_now(:second)
        assert :ok = Sandboxes.reconcile_node_report("node-a", report)

        assert %Sandbox{state: :paused, paused_at: %DateTime{} = at, residency_work_id: nil, residency_epoch: 4} =
                 Repo.reload!(sandbox)

        refute DateTime.before?(at, before_report)
        assert Archives.archivable?(Repo.reload!(sandbox))

        assert :ok = Sandboxes.reconcile_node_report("node-a", report)
        assert %Sandbox{paused_at: ^at, residency_epoch: 4} = Repo.reload!(sandbox)
      end
    end

    test "a report that a sandbox runs again stamps running_since, and one that it paused clears it" do
      sandbox = [state: :paused, node_name: "node-a"] |> sandbox_fixture() |> backdate(60)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => sandbox.id, "state" => "running"}]})

      assert %Sandbox{state: :running, running_since: %DateTime{}} = running = Repo.reload!(sandbox)
      backdate(running, 60)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => sandbox.id, "state" => "paused"}]})

      assert %Sandbox{state: :paused, running_since: nil} = Repo.reload!(sandbox)
    end

    test "a report from the node of a sandbox whose delete failed finishes the delete instead of reviving it" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      sandbox_id = sandbox.id

      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:error, :node_disconnected} end)
      assert {:error, :node_disconnected} = Sandboxes.delete(sandbox)

      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{}} end)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => sandbox_id, "state" => "running"}]})

      assert Repo.get(Sandbox, sandbox_id) == nil
      assert events(sandbox) == ["failed", "deleted"]
    end

    test "reports retry a failing delete less often the longer it fails, and the failures add no events" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      report = %{"sandboxes" => [%{"id" => sandbox.id, "state" => "running"}]}
      etcd_full = "etcdserver: mvcc: database space exceeded"

      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:error, etcd_full} end)
      assert {:error, ^etcd_full} = Sandboxes.delete(sandbox)
      requested_at = DateTime.add(DateTime.utc_now(:second), -600, :second)

      # Failing for 10 minutes, last tried 30 s ago: the next try waits for the minute.
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [delete_requested_at: requested_at])
      backdate(sandbox, 30)
      assert :ok = Sandboxes.reconcile_node_report("node-a", report)

      # Failing for 10 minutes, last tried 61 s ago: it goes again, keeping the request's time.
      backdate(sandbox, 61)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:error, etcd_full} end)
      assert :ok = Sandboxes.reconcile_node_report("node-a", report)
      assert %Sandbox{state: :error, delete_requested_at: ^requested_at} = Repo.reload!(sandbox)

      # Failing for 1 minute, last tried 5 s ago: still too soon after a minute of failures.
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
        set: [delete_requested_at: DateTime.add(DateTime.utc_now(:second), -65, :second)]
      )

      backdate(sandbox, 5)
      assert :ok = Sandboxes.reconcile_node_report("node-a", report)

      # Once the node can delete again, the next due retry finishes it.
      backdate(sandbox, 60)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)
      assert :ok = Sandboxes.reconcile_node_report("node-a", report)

      assert Repo.get(Sandbox, sandbox.id) == nil
      assert events(sandbox) == ["failed", "deleted"]
    end

    test "a delayed paused report cannot end a freshly started turn" do
      sandbox =
        sandbox_fixture(state: :running, node_name: "node-a", residency_work_id: "amp:new", residency_epoch: 7)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => sandbox.id, "state" => "paused"}]})

      assert %Sandbox{state: :running, paused_at: nil, residency_work_id: "amp:new", residency_epoch: 7} =
               Repo.reload!(sandbox)
    end

    test "a paused copy on a former node cannot release the current node's residency" do
      sandbox =
        [state: :running, node_name: "node-b", residency_work_id: "amp:new", residency_epoch: 7]
        |> sandbox_fixture()
        |> backdate(60)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => sandbox.id, "state" => "paused"}]})

      assert %Sandbox{
               state: :running,
               node_name: "node-b",
               paused_at: nil,
               residency_work_id: "amp:new",
               residency_epoch: 7
             } =
               Repo.reload!(sandbox)

      assert events(sandbox) == []
    end

    test "repairs a missing pause time without residency, but preserves a known pause time" do
      known_time = DateTime.add(DateTime.utc_now(:second), -3600, :second)

      for paused_at <- [nil, known_time] do
        sandbox = sandbox_fixture(state: :paused, node_name: "node-a", paused_at: paused_at)
        report = %{"sandboxes" => [%{"id" => sandbox.id, "state" => "paused"}]}

        assert :ok = Sandboxes.reconcile_node_report("node-a", report)
        assert %Sandbox{paused_at: %DateTime{} = recorded, residency_epoch: 0} = Repo.reload!(sandbox)
        if paused_at, do: assert(recorded == known_time)
        assert Archives.archivable?(Repo.reload!(sandbox))
      end
    end

    test "a resume between reading and applying a paused report wins" do
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a", residency_work_id: "amp:old", residency_epoch: 3)

      expect(Repo, :update_all, fn query, updates ->
        Mimic.call_original(Repo, :update_all, [
          from(s in Sandbox, where: s.id == ^sandbox.id),
          [set: [state: :running, residency_work_id: "amp:new", paused_at: nil], inc: [residency_epoch: 1]]
        ])

        Mimic.call_original(Repo, :update_all, [query, updates])
      end)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => sandbox.id, "state" => "paused"}]})

      assert %Sandbox{state: :running, residency_work_id: "amp:new", residency_epoch: 4, paused_at: nil} =
               Repo.reload!(sandbox)

      assert events(sandbox) == []
    end

    test "records guest activity only when the guest used CPU since the last activity" do
      quiet_since = DateTime.truncate(DateTime.add(DateTime.utc_now(), -100, :second), :second)
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", guest_cpu_ms: 1000, last_active_at: quiet_since)
      report = fn cpu_ms -> %{"sandboxes" => [%{"id" => sandbox.id, "state" => "running", "cpu_ms" => cpu_ms}]} end

      # 100 seconds at 2% of one vCPU is 2 s of CPU.
      assert :ok = Sandboxes.reconcile_node_report("node-a", report.(2500))
      assert %Sandbox{guest_cpu_ms: 1000, last_active_at: ^quiet_since} = Repo.reload!(sandbox)

      assert :ok = Sandboxes.reconcile_node_report("node-a", report.(4000))
      assert %Sandbox{guest_cpu_ms: 4000, last_active_at: active_at} = Repo.reload!(sandbox)
      assert DateTime.after?(active_at, quiet_since)

      # A new VM process starts its count again.
      assert :ok = Sandboxes.reconcile_node_report("node-a", report.(50))
      assert %Sandbox{guest_cpu_ms: 50} = Repo.reload!(sandbox)
    end

    test "bills a running Linux sandbox the larger of its memory's CPU floor and the CPU it used at each report" do
      # 2 GiB of memory: a floor of half a vCPU, above its quarter-core guarantee.
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", memory_mb: 2048)
      darwin = sandbox_fixture(state: :running, node_name: "node-a", platform: :darwin, vcpus: 8, memory_mb: 8192)
      execution = sandbox_fixture(state: :running, node_name: "node-a", purpose: :remote_execution)

      report = fn cpu_ms, seconds_since_last ->
        Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id and not is_nil(s.metered_at)),
          set: [metered_at: DateTime.add(DateTime.utc_now(), -seconds_since_last, :second)]
        )

        reported = for s <- [sandbox, darwin, execution], do: %{"id" => s.id, "state" => "running", "cpu_ms" => cpu_ms}
        assert :ok = Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => reported})
      end

      # The first report of a run bills the CPU its VM used since it started.
      report.(5_000, 0)
      # Idle for 30 s: half a vCPU over 30 s is 15 s.
      report.(6_000, 30)
      # Bursting: 29 s of CPU in 30 s.
      report.(35_000, 30)
      # A gap, such as a server restart, bills the floor for one minute.
      report.(36_000, 600)
      # A new VM process counts from zero.
      report.(2_000, 30)

      rows =
        ClickHouseRepo.all(
          from(u in UsageEvent,
            where: u.sandbox_id in ^[sandbox.id, darwin.id, execution.id],
            order_by: u.inserted_at,
            select: %{sandbox_id: u.sandbox_id, used: u.used_cpu_ms, billed: u.billed_cpu_ms}
          )
        )

      assert Enum.all?(rows, &(&1.sandbox_id == sandbox.id))
      assert [5_000, 1_000, 29_000, 1_000, 2_000] = Enum.map(rows, & &1.used)
      assert [5_000, idle, 29_000, gap, new_process] = Enum.map(rows, & &1.billed)
      assert idle in 15_000..15_100 and new_process in 15_000..15_100 and gap in 30_000..30_100

      # A pause ends the run, so the next one starts its metering over. The
      # report adopts a pause once the last running report has settled, and
      # bills the time since the last report up to the CPU reading the node
      # took at the pause: 7 s used in 10 s, above the floor's 5 s.
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
        set: [
          updated_at: DateTime.add(DateTime.utc_now(:second), -60, :second),
          metered_at: DateTime.add(DateTime.utc_now(), -10, :second)
        ]
      )

      paused = %{"sandboxes" => [%{"id" => sandbox.id, "state" => "paused", "cpu_ms" => 9_000}]}
      assert :ok = Sandboxes.reconcile_node_report("node-a", paused)
      assert %Sandbox{state: :paused, metered_cpu_ms: nil, metered_at: nil} = Repo.reload!(sandbox)

      # The paused sandbox keeps reporting that reading; it is billed once.
      assert :ok = Sandboxes.reconcile_node_report("node-a", paused)

      usage =
        ClickHouseRepo.all(
          from(u in UsageEvent,
            where: u.sandbox_id == ^sandbox.id,
            order_by: u.inserted_at,
            select: %{used: u.used_cpu_ms, billed: u.billed_cpu_ms}
          )
        )

      assert [%{used: 7_000, billed: 7_000}] = Enum.drop(usage, 5)
    end

    test "bills a running Linux sandbox the memory its VM held past its request" do
      # 2 GiB of guest memory and the VMM's 64 MiB: 2112 MiB before any excess.
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", memory_mb: 2048)
      mib = 1024 * 1024

      report = fn reading, seconds_since_last ->
        Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id and not is_nil(s.metered_at)),
          set: [metered_at: DateTime.add(DateTime.utc_now(), -seconds_since_last, :second)]
        )

        reported = Map.merge(%{"id" => sandbox.id, "state" => "running", "cpu_ms" => 1_000}, reading)
        assert :ok = Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [reported]})
      end

      # The first report of a run covers no interval.
      report.(%{"memory_anon_bytes" => 3000 * mib, "memory_file_bytes" => 112 * mib}, 0)
      # 3112 MiB held for 30 s: 1000 MiB past the request, anonymous and file pages alike.
      report.(%{"memory_anon_bytes" => 3000 * mib, "memory_file_bytes" => 112 * mib}, 30)
      # Under its request it is billed the request alone.
      report.(%{"memory_anon_bytes" => 1500 * mib, "memory_file_bytes" => 100 * mib}, 30)
      # A daemon that does not read the VM's memory leaves no excess.
      report.(%{}, 30)

      rows =
        ClickHouseRepo.all(
          from(u in UsageEvent,
            where: u.sandbox_id == ^sandbox.id,
            order_by: u.inserted_at,
            select: %{used: u.used_memory_bytes, excess: u.excess_memory_mib_ms}
          )
        )

      assert [3112, 3112, 1600, 0] = Enum.map(rows, &div(&1.used, mib))
      assert [0, excess, 0, 0] = Enum.map(rows, & &1.excess)
      assert excess in (1000 * 30_000)..(1000 * 30_100)
      # Placement charges a bursting sandbox the last reading; a report
      # without one keeps it.
      assert Repo.reload!(sandbox).metered_memory_bytes == 1600 * mib
    end

    test "queues a pause for a running Orb whose guest has been quiet for ten minutes" do
      quiet_since = DateTime.truncate(DateTime.add(DateTime.utc_now(), -601, :second), :second)

      orb =
        sandbox_fixture(
          state: :running,
          node_name: "node-a",
          amp_orb_id: "orb-quiet",
          residency_work_id: "amp:orb-quiet",
          guest_cpu_ms: 1000,
          last_active_at: quiet_since
        )

      recent =
        sandbox_fixture(
          state: :running,
          node_name: "node-a",
          amp_orb_id: "orb-recent",
          guest_cpu_ms: 1000,
          last_active_at: DateTime.add(DateTime.utc_now(), -300, :second)
        )

      api = sandbox_fixture(state: :running, node_name: "node-a", guest_cpu_ms: 1000, last_active_at: quiet_since)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{
                 "sandboxes" => for(s <- [orb, recent, api], do: %{"id" => s.id, "state" => "running", "cpu_ms" => 1100})
               })

      assert [%Oban.Job{args: args}] = all_enqueued(worker: PauseIdleOrbWorker)
      assert args == %{"sandbox_id" => orb.id, "last_active_at" => DateTime.to_iso8601(quiet_since)}
    end

    test "never treats a guest as quiet before its node reports CPU time" do
      orb =
        sandbox_fixture(
          state: :running,
          node_name: "node-a",
          amp_orb_id: "orb-old-daemon",
          last_active_at: DateTime.add(DateTime.utc_now(), -3600, :second)
        )

      assert :ok = Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => orb.id, "state" => "running"}]})
      assert [] = all_enqueued(worker: PauseIdleOrbWorker)
    end

    test "does not downgrade a resuming sandbox the node still lists as paused" do
      sandbox = sandbox_fixture(state: :resuming, node_name: "node-a", template_tag: "sha-1")

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{
                 "sandboxes" => [%{"id" => sandbox.id, "state" => "paused", "template_tag" => "sha-2"}]
               })

      assert %Sandbox{state: :resuming, template_tag: "sha-2"} = Repo.reload!(sandbox)
    end

    test "adopts reported sandboxes, errors the missing ones and deletes orphans" do
      reported = sandbox_fixture(state: :error, node_name: "node-a", error_message: "missing on node")
      moved = sandbox_fixture(state: :running, node_name: "node-b")

      missing =
        [state: :paused, node_name: "node-a", residency_work_id: "work_9", residency_epoch: 1]
        |> sandbox_fixture()
        |> backdate(60)

      untouched = sandbox_fixture(state: :creating, node_name: nil)
      # Created a moment ago: the report may predate it.
      just_created = sandbox_fixture(state: :running, node_name: "node-a")
      orphan_id = Ecto.UUID.generate()

      moved_id = moved.id

      expect(Nodes, :call, 2, fn "node-a", "delete", %{sandbox_id: id}, _opts when id in [orphan_id, moved_id] ->
        {:ok, %{}}
      end)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{
                 "sandboxes" => [
                   %{"id" => reported.id, "state" => "paused", "template_tag" => "sha-2"},
                   %{"id" => moved.id, "state" => "running"},
                   %{"id" => orphan_id, "state" => "running"},
                   %{"id" => "not-a-uuid", "state" => "running"}
                 ]
               })

      assert %Sandbox{state: :paused, node_name: "node-a", template_tag: "sha-2", error_message: nil} =
               Repo.reload!(reported)

      # A running copy on another node than the row's is stale: it goes, and the row stays.
      assert %Sandbox{state: :running, node_name: "node-b"} = Repo.reload!(moved)

      assert %Sandbox{state: :error, node_name: "node-a", error_message: "missing on node", residency_work_id: nil} =
               Repo.reload!(missing)

      assert %Sandbox{state: :creating, node_name: nil} = Repo.reload!(untouched)
      assert %Sandbox{state: :running, error_message: nil} = Repo.reload!(just_created)
    end

    test "no report places a sandbox that is on no node" do
      refused = sandbox_fixture(state: :error, node_name: nil, error_message: "no node had room")

      released =
        [state: :error, node_name: nil, error_message: "node left the cluster", last_active_at: DateTime.utc_now()]
        |> sandbox_fixture()
        |> backdate(600)

      placing = sandbox_fixture(state: :creating, node_name: nil)
      stale_failed_create = [state: :error, node_name: nil] |> sandbox_fixture() |> backdate(600)

      # Only the copy of a create that failed long ago, and never came up,
      # goes; the rest may be placed on the reporter next or hold a session.
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: id}, _opts ->
        assert id == stale_failed_create.id
        {:ok, %{}}
      end)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{
                 "sandboxes" => [
                   %{"id" => refused.id, "state" => "running"},
                   %{"id" => released.id, "state" => "running"},
                   %{"id" => placing.id, "state" => "error", "error" => "boom"},
                   %{"id" => stale_failed_create.id, "state" => "running"}
                 ]
               })

      assert %Sandbox{state: :error, node_name: nil, error_message: "no node had room"} = Repo.reload!(refused)
      assert %Sandbox{state: :error, node_name: nil, error_message: "node left the cluster"} = Repo.reload!(released)
      assert %Sandbox{state: :creating, node_name: nil} = Repo.reload!(placing)
      assert %Sandbox{state: :error, node_name: nil} = Repo.reload!(stale_failed_create)
    end

    test "never moves a sandbox that lives on another node to the reporting node" do
      running =
        sandbox_fixture(state: :running, node_name: "node-b", residency_work_id: "work_1", residency_epoch: 1)

      paused = [state: :paused, node_name: "node-b"] |> sandbox_fixture() |> backdate(60)
      resuming = sandbox_fixture(state: :resuming, node_name: "node-b")
      errored = sandbox_fixture(state: :error, node_name: "node-b")
      test_pid = self()

      # Whatever node-a says of them (no state, a state sandboxd never
      # sends, a late restore still `creating`, a running copy of a row
      # now paused elsewhere), node-a gets none of these sandboxes' commands
      # and credentials; only its own stale copies are deleted.
      expect(Nodes, :call, 4, fn "node-a", "delete", %{sandbox_id: id}, _opts ->
        send(test_pid, {:deleted, id})
        {:ok, %{}}
      end)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{
                 "sandboxes" => [
                   %{"id" => running.id, "finished_work_id" => "work_1"},
                   %{"id" => paused.id, "state" => "running"},
                   %{"id" => resuming.id, "state" => "stopped"},
                   %{"id" => errored.id, "state" => "creating"}
                 ]
               })

      for %Sandbox{id: id} <- [running, paused, resuming, errored], do: assert_receive({:deleted, ^id})

      assert %Sandbox{state: :running, node_name: "node-b", residency_work_id: "work_1"} = Repo.reload!(running)
      assert %Sandbox{state: :paused, node_name: "node-b"} = Repo.reload!(paused)
      assert %Sandbox{state: :resuming, node_name: "node-b"} = Repo.reload!(resuming)
      assert %Sandbox{state: :error, node_name: "node-b"} = Repo.reload!(errored)
    end

    test "deletes a host's copy of a failed macOS create the server released" do
      released =
        [
          platform: :darwin,
          state: :error,
          node_name: nil,
          error_message: "no node has memory or disk left for the sandbox"
        ]
        |> sandbox_fixture()
        |> backdate(3600)

      # Still being placed: a report may list it before the row settles.
      fresh = sandbox_fixture(platform: :darwin, state: :error, node_name: nil)
      released_id = released.id
      test_pid = self()

      expect(Nodes, :call, fn "mac-a", "delete", %{sandbox_id: ^released_id}, _opts ->
        send(test_pid, :deleted)
        {:ok, %{}}
      end)

      assert :ok =
               Sandboxes.reconcile_node_report("mac-a", %{
                 "platform" => "darwin",
                 "sandboxes" => [
                   %{
                     "id" => released.id,
                     "state" => "error",
                     "error" => "sandbox VM is missing; cold-boot fallback refused"
                   },
                   %{"id" => fresh.id, "state" => "error"}
                 ]
               })

      assert_receive :deleted
      assert %Sandbox{state: :error, node_name: nil} = Repo.reload!(released)
      assert %Sandbox{state: :error, node_name: nil} = Repo.reload!(fresh)
    end

    test "leaves a sandbox being deleted alone" do
      deleting = sandbox_fixture(state: :deleted, node_name: "node-a")
      reject(&Nodes.call/4)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => deleting.id, "state" => "running"}]})

      assert %Sandbox{state: :deleted} = Repo.reload!(deleting)
    end

    test "leaves execution VMs to their scheduler" do
      reported = sandbox_fixture(state: :creating, node_name: "node-a")
      unreported = sandbox_fixture(state: :running, node_name: "node-a")

      for sandbox <- [reported, unreported] do
        sandbox |> Ecto.Changeset.change(purpose: :remote_execution) |> Repo.update!()
      end

      reject(&Nodes.call/4)

      assert :ok =
               Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => reported.id, "state" => "error"}]})

      assert %Sandbox{state: :creating, error_message: nil} = Repo.reload!(reported)
      assert %Sandbox{state: :running, error_message: nil} = Repo.reload!(unreported)
    end
  end

  describe "listing an account's sandboxes" do
    test "leaves out execution VMs" do
      account = account_fixture()
      agent = sandbox_fixture(account: account, vcpus: 2)

      [account: account, vcpus: 8]
      |> sandbox_fixture()
      |> Ecto.Changeset.change(purpose: :remote_execution)
      |> Repo.update!()

      assert [%Sandbox{id: id}] = Sandboxes.list_sandboxes(account)
      assert id == agent.id
      assert Sandboxes.count_sandboxes(account) == 1
      assert Sandboxes.sandbox_vcpus(account) == [2]
      assert %{running: 1} = Sandboxes.count_sandboxes_by_state(account)
    end
  end

  defp backdate(sandbox, seconds) do
    at = DateTime.utc_now() |> DateTime.add(-seconds, :second) |> DateTime.truncate(:second)
    Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [updated_at: at])
    Repo.reload!(sandbox)
  end

  describe "reconcile_node_report/2 with in-flight and failed sandboxes" do
    test "settles a resuming sandbox the node already runs" do
      sandbox = sandbox_fixture(state: :resuming, node_name: "node-a")
      reject(&Nodes.call/4)

      Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => sandbox.id, "state" => "running"}]})

      assert %Sandbox{state: :running} = Repo.reload!(sandbox)
    end

    test "moves a resuming sandbox whose caller died back to paused once it has been stuck long enough" do
      sandbox = [state: :resuming, node_name: "node-a"] |> sandbox_fixture() |> backdate(600)

      Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => sandbox.id, "state" => "paused"}]})

      assert %Sandbox{state: :paused} = Repo.reload!(sandbox)
    end

    test "errors a sandbox the node reports in error with the node's reason" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_work_id: "work_1", residency_epoch: 2)

      Sandboxes.reconcile_node_report("node-a", %{
        "sandboxes" => [%{"id" => sandbox.id, "state" => "error", "error" => "sandbox is missing rootfs.ext4"}]
      })

      assert %Sandbox{
               state: :error,
               error_message: "sandbox is missing rootfs.ext4",
               residency_work_id: nil,
               residency_epoch: 3
             } =
               Repo.reload!(sandbox)
    end

    test "frees the slot of an errored Mac its host checkpointed or stopped" do
      # A host checkpoints a VM whose guest stopped answering, or stops one
      # it cannot recover, instead of holding its slot (tart-kubelet's
      # `stopFailingAfter`); the row must follow.
      errored = fn ->
        sandbox_fixture(
          state: :error,
          error_message: "guest returned no completion proof",
          node_name: "mac-a",
          node_uid: "mac-a-1",
          platform: :darwin,
          resident: true,
          last_active_at: DateTime.utc_now()
        )
      end

      checkpointed = errored.()
      stopped = errored.()

      Sandboxes.reconcile_node_report("mac-a", %{
        "generation" => "mac-a-1",
        "platform" => "darwin",
        "sandboxes" => [
          %{"id" => checkpointed.id, "state" => "paused", "resident" => false},
          %{"id" => stopped.id, "state" => "error", "resident" => false, "error" => "stopped after failing"}
        ]
      })

      assert %Sandbox{state: :paused, resident: false, error_message: nil, paused_at: %DateTime{}} =
               Repo.reload!(checkpointed)

      assert %Sandbox{state: :error, resident: false, node_name: "mac-a"} = Repo.reload!(stopped)
    end

    test "puts a restore whose node lost the lazy disks it was loading back to archived, even once errored" do
      restore = fn opts ->
        [
          node_name: "node-a",
          archived_at: DateTime.utc_now(),
          archive_key: "sandbox-archives/x.sbxa",
          archive_memory: %{"lazy_disks" => true, "loading_since" => DateTime.to_iso8601(DateTime.utc_now())}
        ]
        |> Keyword.merge(opts)
        |> sandbox_fixture()
      end

      running = restore.(state: :running, amp_orb_id: "amp-1", residency_work_id: "amp:amp-1", residency_epoch: 2)
      errored = restore.(state: :error, error_message: "daemon restarted while loading")
      loaded = restore.(state: :running, archive_memory: %{"lazy_disks" => true, "loaded" => true})
      reject(&Nodes.call/4)

      Sandboxes.reconcile_node_report("node-a", %{
        "sandboxes" =>
          for(
            sandbox <- [running, errored, loaded],
            do: %{"id" => sandbox.id, "state" => "error", "error" => "restarted"}
          )
      })

      for sandbox <- [running, errored] do
        # The next restore may boot cold, which would never clear `loading_since`.
        assert %Sandbox{
                 state: :archived,
                 node_name: nil,
                 residency_work_id: nil,
                 archive_key: "sandbox-archives/x.sbxa",
                 archive_memory: %{"lazy_disks" => true} = memory
               } = Repo.reload!(sandbox)

        refute Map.has_key?(memory, "loading_since")
      end

      assert %Sandbox{residency_epoch: 3} = Repo.reload!(running)
      # The running restore stopped; the errored one had already.
      assert events(running) == ["failed"]
      # The row read before the revert holds no error; the event keeps the node's.
      assert ClickHouseRepo.all(from(e in SandboxEvent, where: e.sandbox_id == ^running.id, select: e.error_message)) == [
               "restarted"
             ]

      assert events(errored) == []
      assert %Sandbox{state: :error, error_message: "restarted", node_name: "node-a"} = Repo.reload!(loaded)
    end

    test "leaves a restore running on another node alone when its former node reports its stale copy in error" do
      restored =
        sandbox_fixture(
          state: :running,
          node_name: "node-b",
          residency_work_id: "amp:amp-1",
          archived_at: DateTime.utc_now(),
          archive_key: "sandbox-archives/x.sbxa",
          archive_memory: %{"lazy_disks" => true, "loading_since" => DateTime.to_iso8601(DateTime.utc_now())}
        )

      restored_id = restored.id
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^restored_id}, _opts -> {:ok, %{}} end)

      Sandboxes.reconcile_node_report("node-a", %{
        "sandboxes" => [%{"id" => restored.id, "state" => "error", "error" => "restarted"}]
      })

      assert %Sandbox{state: :running, node_name: "node-b", residency_work_id: "amp:amp-1", error_message: nil} =
               Repo.reload!(restored)
    end

    test "deletes the late copy of a timed-out restore instead of adopting it while a retry restores on another node" do
      # Production, 2026-11-26: node-a finished a restore after the server
      # gave up on it; adopting its report made the row running, the archive
      # was deleted under node-b's restore, and both copies were lost.
      retry =
        sandbox_fixture(
          state: :creating,
          node_name: "node-b",
          archived_at: DateTime.utc_now(),
          archive_key: "sandbox-archives/x.sbxa",
          archive_memory: %{"lazy_disks" => true}
        )

      retry_id = retry.id
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: ^retry_id}, _opts -> {:ok, %{}} end)

      Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => retry.id, "state" => "running"}]})

      assert %Sandbox{state: :creating, node_name: "node-b", archive_key: "sandbox-archives/x.sbxa"} =
               Repo.reload!(retry)

      assert events(retry) == []
    end

    test "keeps the archive of a restore its own node reports running before the create answer" do
      # Production, 2026-11-28: the replica waiting on the create shut down,
      # the node's report made the row running, and the archive was deleted
      # while the resumed sandbox still read its disks from it.
      restore =
        sandbox_fixture(
          state: :creating,
          node_name: "node-a",
          archived_at: DateTime.utc_now(),
          archive_key: "sandbox-archives/x.sbxa",
          archive_memory: %{"lazy_disks" => true}
        )

      Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => [%{"id" => restore.id, "state" => "running"}]})

      assert %Sandbox{
               state: :running,
               node_name: "node-a",
               archive_key: "sandbox-archives/x.sbxa",
               archive_memory: %{"lazy_disks" => true, "loading_since" => _}
             } = Repo.reload!(restore)
    end

    test "errors a creating sandbox the node never got once it has been stuck, and leaves a fresh one alone" do
      stuck = [state: :creating, node_name: "node-a"] |> sandbox_fixture() |> backdate(600)
      fresh = sandbox_fixture(state: :creating, node_name: "node-a")
      resuming = [state: :resuming, node_name: "node-a"] |> sandbox_fixture() |> backdate(60)

      Sandboxes.reconcile_node_report("node-a", %{"sandboxes" => []})

      assert %Sandbox{state: :error, error_message: "missing on node"} = Repo.reload!(stuck)
      assert %Sandbox{state: :creating} = Repo.reload!(fresh)
      assert %Sandbox{state: :error, error_message: "missing on node"} = Repo.reload!(resuming)
    end
  end

  describe "release_removed_nodes/0" do
    test "releases the Linux sandboxes of a disconnected node whose Kubernetes Node is gone" do
      account = account_fixture()
      on_gone = &sandbox_fixture(Keyword.merge([account: account, node_name: "node-gone"], &1))

      running = on_gone.(state: :running, amp_orb_id: "amp-1", residency_work_id: "amp:amp-1", residency_epoch: 2)
      paused = on_gone.(state: :paused, paused_at: DateTime.utc_now())
      restoring = on_gone.(state: :creating, archived_at: DateTime.utc_now(), archive_key: "sandbox-archives/x.sbxa")

      loading =
        on_gone.(
          state: :running,
          archived_at: DateTime.utc_now(),
          archive_key: "sandbox-archives/y.sbxa",
          archive_memory: %{"lazy_disks" => true}
        )

      macos = on_gone.(state: :paused, platform: :darwin)
      execution = on_gone.(state: :running, purpose: :remote_execution)
      away = sandbox_fixture(account: account, state: :running, node_name: "node-away")
      unknown = sandbox_fixture(account: account, state: :running, node_name: "node-api-down")
      live = sandbox_fixture(account: account, state: :running, node_name: "node-live")

      stub(Nodes, :connected?, fn name -> name == "node-live" end)

      stub(Client, :get_node, fn
        "node-gone", _opts -> {:error, :not_found}
        "node-away", _opts -> {:ok, %{"metadata" => %{"name" => "node-away"}}}
        "node-api-down", _opts -> {:error, :timeout}
      end)

      Sandboxes.release_removed_nodes()

      assert %Sandbox{state: :error, node_name: nil, residency_work_id: nil, residency_epoch: 3} = Repo.reload!(running)
      assert %Sandbox{state: :error, node_name: nil} = Repo.reload!(paused)
      assert %Sandbox{state: :archived, node_name: nil} = Repo.reload!(restoring)
      assert %Sandbox{state: :archived, node_name: nil} = Repo.reload!(loading)
      assert %Sandbox{state: :paused, node_name: "node-gone"} = Repo.reload!(macos)
      assert %Sandbox{state: :running, node_name: "node-gone"} = Repo.reload!(execution)
      assert %Sandbox{state: :running, node_name: "node-away"} = Repo.reload!(away)
      assert %Sandbox{state: :running, node_name: "node-api-down"} = Repo.reload!(unknown)
      assert %Sandbox{state: :running, node_name: "node-live"} = Repo.reload!(live)
    end
  end

  describe "fail_abandoned_creates/0" do
    test "errors a create whose caller died before a host took it, and frees the account's limit" do
      account = account_fixture()
      account |> Ecto.Changeset.change(sandbox_macos_vcpus_limit: 8) |> Repo.update!()
      mac = [account: account, state: :creating, platform: :darwin, vcpus: 8, node_name: nil]

      abandoned = mac |> sandbox_fixture() |> backdate(660)
      # Still inside the longest wait for room a create may ask for.
      waiting = [state: :creating, node_name: nil] |> sandbox_fixture() |> backdate(330)
      # Its node's report settles it, and the archive tier an interrupted restore.
      placed = [state: :creating, node_name: "node-a"] |> sandbox_fixture() |> backdate(660)

      restore =
        [state: :creating, node_name: nil, archived_at: DateTime.utc_now(), archive_key: "sandbox-archives/x.sbxa"]
        |> sandbox_fixture()
        |> backdate(660)

      execution = [state: :creating, node_name: nil, purpose: :remote_execution] |> sandbox_fixture() |> backdate(660)

      requested = %Sandbox{platform: :darwin, vcpus: 8, memory_mb: 24_576}
      admit = fn -> Concurrency.admit(account.id, requested, fn -> {:ok, :admitted} end) end
      assert {:error, :sandbox_macos_concurrency_limit} = admit.()

      Sandboxes.fail_abandoned_creates()

      assert %Sandbox{state: :error, error_message: "the create was interrupted" <> _} = Repo.reload!(abandoned)
      for sandbox <- [waiting, placed, restore, execution], do: assert(Repo.reload!(sandbox).state == :creating)
      assert {:ok, :admitted} = admit.()
    end
  end

  describe "stranded_sandboxes/0" do
    test "counts the live Linux rows of nodes whose daemon is away while the Kubernetes Node exists" do
      account = account_fixture()
      on = &sandbox_fixture(Keyword.merge([account: account, node_name: "node-away"], &1))

      on.(state: :paused)
      on.(state: :running)
      # Errored rows are the drain's to clear, macOS hosts recover with their VMs,
      # and execution VMs belong to their scheduler.
      on.(state: :error)
      on.(state: :paused, platform: :darwin)
      on.(state: :running, purpose: :remote_execution)
      sandbox_fixture(account: account, state: :paused, node_name: "node-gone")
      sandbox_fixture(account: account, state: :paused, node_name: "node-api-down")
      sandbox_fixture(account: account, state: :running, node_name: "node-live")

      stub(Nodes, :connected?, fn name -> name == "node-live" end)

      stub(Client, :get_node, fn
        "node-away", _opts -> {:ok, %{"metadata" => %{"name" => "node-away"}}}
        "node-gone", _opts -> {:error, :not_found}
        "node-api-down", _opts -> {:error, :timeout}
      end)

      assert Sandboxes.stranded_sandboxes() == %{"node-away" => 2}
    end
  end

  describe "pause_idle/2" do
    test "pauses a running sandbox with no residency and matching epoch" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 4)
      sandbox_id = sandbox.id
      expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{}} end)

      assert {:ok, %Sandbox{state: :paused}} = Sandboxes.pause_idle(sandbox.id, residency_epoch: 4)
    end

    test "skips a sandbox with a residency or a newer epoch" do
      resident = sandbox_fixture(state: :running, node_name: "node-a", residency_work_id: "work_1")
      newer = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 5)
      reject(&Nodes.call/4)

      assert {:ok, :skipped} = Sandboxes.pause_idle(resident.id)
      assert {:ok, :skipped} = Sandboxes.pause_idle(newer.id, residency_epoch: 4)
    end

    test "never pauses a simulator's Mac, which runs until its last simulator is reaped" do
      host = sandbox_fixture(state: :running, node_name: "node-a", platform: :darwin, simulator_host: true)
      reject(&Nodes.call/4)

      assert {:ok, :skipped} = Sandboxes.pause_idle(host.id, residency_epoch: host.residency_epoch)
      assert Repo.reload!(host).state == :running
    end

    test "does not wait for a sandbox another process holds the lock of when asked not to" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      test_pid = self()

      holder =
        spawn(fn ->
          Sandboxes.with_sandbox_lock(sandbox.id, fn ->
            send(test_pid, :locked)

            receive do
              :release -> :ok
            end
          end)
        end)

      assert_receive :locked
      reject(&Nodes.call/4)

      assert {:error, :locked} = Sandboxes.pause_idle(sandbox.id, wait: false)
      send(holder, :release)
    end
  end

  describe "residencies" do
    test "begin_residency/2 refuses a sandbox that is not running" do
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a")

      assert {:error, :not_running} = Sandboxes.begin_residency(sandbox, "work_1")
      assert %Sandbox{residency_work_id: nil, residency_epoch: 0} = Repo.reload!(sandbox)
    end

    test "begin and end increment the epoch from the row, not from a stale struct" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 0)

      assert {:ok, %Sandbox{residency_epoch: 1}} = Sandboxes.begin_residency(sandbox, "work_1")
      assert {:ok, %Sandbox{residency_epoch: 2, residency_work_id: nil}} = Sandboxes.end_residency(sandbox)
    end
  end

  describe "exec/3 output" do
    test "drops output past the cap as it arrives and replaces invalid UTF-8" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a")
      chunk = :binary.copy("a", 256 * 1024)

      expect(Nodes, :call, fn "node-a", "exec", _args, opts ->
        for _ <- 1..12, do: opts[:on_stream].({:stdout, chunk})
        opts[:on_stream].({:stderr, <<0xFF, 0xFE, "tail">>})
        {:message_queue_len, queued} = Process.info(self(), :message_queue_len)
        assert queued <= 5
        {:ok, %{"exit_code" => 0}}
      end)

      assert {:ok, %{stdout: stdout, stderr: stderr, stdout_truncated: true, stderr_truncated: false}} =
               Sandboxes.exec(sandbox, ["yes"])

      assert byte_size(stdout) == 1_048_576
      assert String.valid?(stderr)
      assert stderr =~ "tail"
    end
  end

  test "exec/3 does not flag output of exactly the cap as truncated" do
    sandbox = sandbox_fixture(state: :running, node_name: "node-a")

    expect(Nodes, :call, fn "node-a", "exec", _args, opts ->
      opts[:on_stream].({:stdout, :binary.copy("a", 1_048_576)})
      {:ok, %{"exit_code" => 0}}
    end)

    assert {:ok, %{stdout_truncated: false, stderr_truncated: false}} = Sandboxes.exec(sandbox, ["yes"])
  end

  describe "limits and shapes" do
    test "running sandboxes are bounded by the account's CPU and memory quota, not by a count" do
      account = account_fixture()
      # 10 × 2 vCPU / 4 GiB stays inside the default 32 vCPU / 64 GiB quota.
      for _ <- 1..10, do: sandbox_fixture(account: account, state: :running, node_name: "node-a")
      paused = sandbox_fixture(account: account, state: :paused, node_name: "node-a")

      expect(Capacity, :place, fn _sandbox -> {:error, :no_capacity} end)
      assert {:error, :no_capacity} = Sandboxes.create_sandbox(account, %{})

      expect(Capacity, :admit, fn _sandbox, _opts -> {:error, :no_capacity} end)
      assert {:error, :no_capacity} = Sandboxes.resume(paused)
    end

    test "refuses a shape the nodes do not offer" do
      reject(&Capacity.place/1)

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Sandboxes.create_sandbox(account_fixture(), %{vcpus: 4, memory_mb: 4096})

      assert Keyword.has_key?(errors, :memory_mb)

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Sandboxes.create_sandbox(account_fixture(), %{workspace_gb: 500})

      assert Keyword.has_key?(errors, :workspace_gb)
    end
  end

  describe "idle pauses" do
    test "a create schedules the idle pause and an exec replaces it with a later one" do
      account = account_fixture()
      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      assert {:ok, %Sandbox{id: id, residency_epoch: 0}} = Sandboxes.create_sandbox(account, %{})

      assert [%Oban.Job{args: %{"sandbox_id" => ^id, "residency_epoch" => 0}, scheduled_at: first}] =
               all_enqueued(worker: PauseSandboxWorker)

      Process.sleep(1100)
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:ok, %{"exit_code" => 0}} end)
      assert {:ok, %{exit_code: 0}} = Sandboxes.exec(Repo.get!(Sandbox, id), ["true"])

      assert [%Oban.Job{args: %{"sandbox_id" => ^id}, scheduled_at: second}] = all_enqueued(worker: PauseSandboxWorker)
      assert DateTime.after?(second, first)
    end

    test "on a node shared with CI, a create or resume leaves its client ten seconds before the idle pause" do
      Repo.insert!(%Tuist.Sandboxes.SandboxNode{
        name: "node-a",
        pod_name: "sandboxd-a",
        memory_limit_bytes: 1_073_741_824
      })

      node_visible()
      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      assert {:ok, %Sandbox{id: id}} = Sandboxes.create_sandbox(account_fixture(), %{})

      assert [%Oban.Job{args: %{"sandbox_id" => ^id}, scheduled_at: scheduled_at}] =
               all_enqueued(worker: PauseSandboxWorker)

      assert DateTime.diff(scheduled_at, DateTime.utc_now()) in 8..10

      paused = sandbox_fixture(state: :paused, node_name: "node-a")
      paused_id = paused.id
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)
      assert {:ok, %Sandbox{state: :running}} = Sandboxes.resume(paused)

      assert %Oban.Job{scheduled_at: scheduled_at} =
               Enum.find(all_enqueued(worker: PauseSandboxWorker), &(&1.args["sandbox_id"] == paused_id))

      assert DateTime.diff(scheduled_at, DateTime.utc_now()) in 8..10
    end

    test "a resume through the API schedules the idle pause" do
      node_visible()
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a", residency_epoch: 3)
      sandbox_id = sandbox.id
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)

      assert {:ok, %Sandbox{state: :running}} = Sandboxes.resume(sandbox)

      assert [%Oban.Job{args: %{"sandbox_id" => ^sandbox_id, "residency_epoch" => 3}}] =
               all_enqueued(worker: PauseSandboxWorker)
    end

    test "a restore's memory_loaded pauses it again when idle, after the node refused while its disks loaded" do
      idle = sandbox_fixture(state: :running, node_name: "node-a", residency_epoch: 5)
      busy = sandbox_fixture(state: :running, node_name: "node-a", residency_work_id: "work_1")
      elsewhere = sandbox_fixture(state: :running, node_name: "node-b")
      idle_id = idle.id

      for sandbox <- [idle, busy, elsewhere] do
        assert :ok = Sandboxes.handle_node_event("node-a", %{"event" => "memory_loaded", "sandbox_id" => sandbox.id})
      end

      assert [%Oban.Job{args: %{"sandbox_id" => ^idle_id, "residency_epoch" => 5}}] =
               all_enqueued(worker: PauseSandboxWorker)
    end

    test "a residency starting after the resume turns the scheduled idle pause into a no-op" do
      node_visible()
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a", residency_epoch: 3)
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)

      assert {:ok, %Sandbox{residency_epoch: 4}} = Sandboxes.prepare_residency(sandbox, "work_1")
      assert [%Oban.Job{args: args}] = all_enqueued(worker: PauseSandboxWorker)

      reject(&Nodes.call/4)
      assert :ok = perform_job(PauseSandboxWorker, args)
      assert %Sandbox{state: :running} = Repo.reload!(sandbox)
    end
  end

  describe "create_sandbox/3 with a cache" do
    setup do
      cache = %{
        volume_id: Ecto.UUID.generate(),
        scope: String.duplicate("a", 64),
        generation: 3,
        base_generation: 7,
        image_digest: String.duplicate("b", 40),
        content_digest: String.duplicate("c", 64)
      }

      expect(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)
      %{account: account_fixture(), cache: cache}
    end

    defp node_info(info), do: stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), info} end)

    test "grants it on a node that accepts grants, attaches it to template creates and holds the master", %{
      account: account,
      cache: cache
    } do
      node_info(%{cache_grants: true, cache_drive_in_template: true})
      expect(VolumeAffinities, :holds_volume?, fn "node-a", scope -> scope == cache.scope end)

      expect(Nodes, :call, fn "node-a", "create", args, _opts ->
        refute Map.has_key?(args, :caches)

        assert args.cache_grant == %{
                 id: args.sandbox_id,
                 scope: cache.scope,
                 base_generation: 7,
                 image_digest: cache.image_digest,
                 content_digest: cache.content_digest
               }

        {:ok, %{"boot_ms" => 170}}
      end)

      assert {:ok, sandbox} = Sandboxes.create_sandbox(account, %{}, caches: [cache])
      assert sandbox.cache_volume_id == cache.volume_id
      assert sandbox.cache_generation == 7
    end

    test "records the generation the node attached when it lent an older one", %{account: account, cache: cache} do
      node_info(%{cache_grants: true, cache_drive_in_template: true})
      stub(VolumeAffinities, :holds_volume?, fn "node-a", _scope -> true end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"boot_ms" => 170, "cache_generation" => 5}} end)

      assert {:ok, sandbox} = Sandboxes.create_sandbox(account, %{}, caches: [cache])
      assert sandbox.cache_volume_id == cache.volume_id
      assert sandbox.cache_generation == 5
    end

    test "keeps the record of the cache it received through an archive and restore", %{account: account, cache: cache} do
      node_info(%{cache_grants: true, cache_drive_in_template: true})
      stub(VolumeAffinities, :holds_volume?, fn _node, _scope -> true end)
      stub(Nodes, :connected_nodes, fn -> [%{name: "node-a", templates: []}] end)
      stub(Storage, :supports_signed_upload_headers?, fn _account -> true end)
      stub(Storage, :multipart_generate_url, fn key, "upload-1", part, _account, _opts -> "https://s3/#{key}?#{part}" end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"boot_ms" => 170, "cache_generation" => 5}} end)
      assert {:ok, sandbox} = Sandboxes.create_sandbox(account, %{}, caches: [cache])

      expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:ok, %{}} end)
      assert {:ok, %Sandbox{state: :paused}} = Sandboxes.pause(sandbox)

      expect(Storage, :multipart_start, fn _key, _account -> {:ok, "upload-1"} end)

      expect(Nodes, :call, fn "node-a", "archive", _args, _opts ->
        {:ok, %{"parts" => [%{"part_number" => 1, "etag" => ~s("e1")}], "bytes" => 1, "sha256" => "abc"}}
      end)

      expect(Storage, :multipart_complete_upload, fn _key, "upload-1", _parts, _account -> :ok end)
      expect(Storage, :object_exists?, fn _key, _account -> true end)
      expect(Nodes, :call, fn "node-a", "delete", _args, _opts -> {:ok, %{}} end)
      assert {:ok, %Sandbox{state: :archived}} = Archives.archive(sandbox)

      # The restore cold boots the archived disks, with no cache grant.
      expect(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
      expect(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a", "create", args, _opts ->
        refute Map.has_key?(args, :cache_grant)
        assert Map.has_key?(args, :from_archive)
        {:ok, %{"boot_ms" => 900}}
      end)

      expect(Storage, :delete_object, fn _key, _account -> :ok end)

      assert {:ok, %Sandbox{state: :running} = restored} = Sandboxes.resume(Repo.reload!(sandbox))
      assert restored.cache_volume_id == cache.volume_id
      assert restored.cache_generation == 5
      assert %Sandbox{cache_volume_id: volume_id, cache_generation: 5} = Repo.reload!(sandbox)
      assert volume_id == cache.volume_id
    end

    test "creates without it where the node cannot attach it", %{account: account, cache: cache} do
      # The node's shape snapshots carry no placeholder, so a template create
      # would have to cold boot.
      node_info(%{cache_grants: true, cache_drive_in_template: false})
      stub(VolumeAffinities, :holds_volume?, fn _node, _scope -> true end)

      expect(Nodes, :call, fn "node-a", "create", args, _opts ->
        refute Map.has_key?(args, :cache_grant)
        refute Map.has_key?(args, :caches)
        {:ok, %{"boot_ms" => 170}}
      end)

      assert {:ok, sandbox} = Sandboxes.create_sandbox(account, %{}, caches: [cache])
      assert is_nil(sandbox.cache_volume_id)
      assert is_nil(sandbox.cache_generation)
    end

    test "retries without it when the node no longer holds the master", %{account: account, cache: cache} do
      node_info(%{cache_grants: true, cache_drive_in_template: true})
      stub(VolumeAffinities, :holds_volume?, fn _node, _scope -> true end)

      expect(Nodes, :call, 2, fn "node-a", "create", args, _opts ->
        if Map.has_key?(args, :cache_grant),
          do: {:error, "invalid cache image: this node holds no copy of the granted cache"},
          else: {:ok, %{"boot_ms" => 1200}}
      end)

      assert {:ok, sandbox} = Sandboxes.create_sandbox(account, %{}, caches: [cache])
      assert sandbox.state == :running
      assert is_nil(sandbox.cache_volume_id)
    end

    test "does not retry other create failures without it", %{account: account, cache: cache} do
      node_info(%{cache_grants: true, cache_drive_in_template: true})
      stub(VolumeAffinities, :holds_volume?, fn _node, _scope -> true end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:error, "jailer exited with status 1"} end)

      assert {:error, "jailer exited with status 1"} = Sandboxes.create_sandbox(account, %{}, caches: [cache])
    end
  end

  describe "create_sandbox/3 with a cache from a disk snapshot archive" do
    setup do
      account = account_fixture()

      cache = %{
        volume_id: Ecto.UUID.generate(),
        scope: String.duplicate("a", 64),
        generation: 3,
        base_generation: 7,
        image_digest: String.duplicate("b", 40),
        content_digest: String.duplicate("c", 64)
      }

      # No node holds the snapshot any more, so the new sandbox restores
      # its archive (no memory image) and cold boots.
      snapshot =
        disk_snapshot_fixture(
          account: account,
          node_name: nil,
          archived_at: DateTime.utc_now(),
          archive_key: "snapshot.sbxa",
          archive_bytes: 100,
          archive_sha256: "deadbeef"
        )

      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
      stub(VolumeAffinities, :holds_volume?, fn node, scope -> node == "node-a" and scope == cache.scope end)
      %{account: account, cache: cache, snapshot: snapshot}
    end

    defp archive_nodes(info) do
      nodes = [Map.merge(%{name: "node-a", cache_grants: true}, info), %{name: "node-b", cache_grants: true}]
      stub(Nodes, :connected_nodes, fn -> nodes end)
      stub(Nodes, :lookup, fn name -> {:ok, self(), Enum.find(nodes, &(&1.name == name))} end)
    end

    test "grants it on the node holding the master when the daemon takes grants with archives", %{
      account: account,
      cache: cache,
      snapshot: snapshot
    } do
      archive_nodes(%{cache_grants_from_archive: true})

      expect(Capacity, :place, fn _sandbox, _filter, opts ->
        assert opts[:prefer] == ["node-a"]
        {:ok, "node-a"}
      end)

      expect(Nodes, :call, fn "node-a", "create", args, _opts ->
        assert args.from_archive.url == "https://s3/get"
        assert args.cache_grant.scope == cache.scope
        assert args.cache_grant.base_generation == 7
        {:ok, %{"boot_ms" => 900}}
      end)

      assert {:ok, sandbox} = Sandboxes.create_sandbox(account, %{}, from_disk_snapshot: snapshot, caches: [cache])
      assert sandbox.cache_volume_id == cache.volume_id
      assert sandbox.cache_generation == 7
    end

    test "grants the best cache the snapshot's node holds when it lacks the first", %{account: account, cache: cache} do
      [missing, held, worse] =
        for c <- ["d", "e", "f"], do: %{cache | volume_id: Ecto.UUID.generate(), scope: String.duplicate(c, 64)}

      snapshot = disk_snapshot_fixture(account: account, node_name: "node-a")
      archive_nodes(%{})
      stub(VolumeAffinities, :holds_volume?, fn "node-a", scope -> scope in [held.scope, worse.scope] end)
      expect(Capacity, :place_on_node, fn _sandbox, ["node-a"] -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a", "create", args, _opts ->
        assert args.from_disk_snapshot == snapshot.id
        assert args.cache_grant.scope == held.scope
        refute Map.has_key?(args, :caches)
        {:ok, %{"boot_ms" => 250}}
      end)

      assert {:ok, sandbox} =
               Sandboxes.create_sandbox(account, %{}, from_disk_snapshot: snapshot, caches: [missing, held, worse])

      assert sandbox.cache_volume_id == held.volume_id
    end

    test "restores without it on a daemon that refuses grants with archives", %{
      account: account,
      cache: cache,
      snapshot: snapshot
    } do
      # A daemon without `cache_grants_from_archive` would refuse the grant,
      # so placement prefers no node and the create carries none.
      archive_nodes(%{cache_drive_in_template: true})

      expect(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)

      expect(Nodes, :call, fn "node-a", "create", args, _opts ->
        assert Map.has_key?(args, :from_archive)
        refute Map.has_key?(args, :cache_grant)
        {:ok, %{"boot_ms" => 900}}
      end)

      assert {:ok, sandbox} = Sandboxes.create_sandbox(account, %{}, from_disk_snapshot: snapshot, caches: [cache])
      assert is_nil(sandbox.cache_volume_id)
    end
  end

  describe "lifetimes" do
    defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds, :second)

    test "extend/2 starts the lifetime again, with a new length when given, up to a day" do
      sandbox = sandbox_fixture(state: :running, lifetime_seconds: 7200, expires_at: ago(60))

      assert {:ok, %Sandbox{lifetime_seconds: 7200, expires_at: expires_at}} = Sandboxes.extend(sandbox, nil)
      assert_in_delta DateTime.diff(expires_at, DateTime.utc_now()), 7200, 5

      assert {:ok, %Sandbox{lifetime_seconds: 86_400, expires_at: expires_at}} = Sandboxes.extend(sandbox, 86_400)
      assert_in_delta DateTime.diff(expires_at, DateTime.utc_now()), 86_400, 5

      assert {:error, %Ecto.Changeset{}} = Sandboxes.extend(sandbox, 86_401)
      assert %Sandbox{lifetime_seconds: 86_400} = Repo.reload!(sandbox)
    end

    test "extend/2 moves running default-timeout commands to the new expiry and leaves explicit timeouts" do
      sandbox = sandbox_fixture(state: :running, lifetime_seconds: 7200, expires_at: ago(-600))
      soon = DateTime.add(DateTime.utc_now(:second), 300)

      command = fn attrs ->
        Repo.insert!(
          struct(
            %SandboxCommand{
              id: Ecto.UUID.generate(),
              sandbox_id: sandbox.id,
              account_id: sandbox.account_id,
              command: "serve-sim",
              deadline_at: soon
            },
            attrs
          )
        )
      end

      server = command.(default_timeout: true)
      bounded = command.(default_timeout: false)
      finished = command.(default_timeout: true, status: :exited)
      later = DateTime.add(DateTime.utc_now(:second), 86_400)
      beyond = command.(default_timeout: true, deadline_at: later)

      assert {:ok, %Sandbox{expires_at: expires_at}} = Sandboxes.extend(sandbox, 14_400)

      assert Repo.reload!(server).deadline_at == expires_at
      assert Repo.reload!(bounded).deadline_at == soon
      assert Repo.reload!(finished).deadline_at == soon
      # An extension never shortens a deadline.
      assert Repo.reload!(beyond).deadline_at == later
    end

    test "extend/2 refuses a sandbox an integration owns" do
      orb = sandbox_fixture(state: :running, amp_orb_id: "orb-1")
      assert {:error, :no_lifetime} = Sandboxes.extend(orb, 3600)
    end

    test "expire_sandboxes/0 pauses expired running sandboxes and leaves the rest alone" do
      account = account_fixture()
      expired = sandbox_fixture(account: account, node_name: "node-a", lifetime_seconds: 300, expires_at: ago(10))
      live = sandbox_fixture(account: account, node_name: "node-a", lifetime_seconds: 300, expires_at: ago(-600))
      unbounded = sandbox_fixture(account: account, node_name: "node-a")
      # Integrations own these, even with a stray expiry.
      orb = sandbox_fixture(account: account, node_name: "node-a", amp_orb_id: "orb-1", expires_at: ago(10))

      expired_id = expired.id

      # Forced: a guest that keeps reporting work must not outlive its lifetime.
      expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: ^expired_id, force: true}, _opts -> {:ok, %{}} end)

      Sandboxes.expire_sandboxes()

      assert %Sandbox{state: :paused} = Repo.reload!(expired)
      for sandbox <- [live, unbounded, orb], do: assert(%Sandbox{state: :running} = Repo.reload!(sandbox))
    end

    test "a simulator host is deleted when its lifetime ends, and the API never pauses, archives or extends it" do
      # Paused or archived, its simulators would keep billing until reaped;
      # extended, they could outlive what billing reads.
      account = account_fixture()

      host =
        sandbox_fixture(
          account: account,
          node_name: "node-a",
          simulator_host: true,
          lifetime_seconds: 300,
          expires_at: ago(-600)
        )

      params = %{"sandbox_id" => host.id}

      for action <- [:pause, :resume, :archive, :extend],
          do: assert({:error, :simulator_host} = Query.run(action, account, params))

      host |> Ecto.Changeset.change(expires_at: DateTime.truncate(ago(10), :second)) |> Repo.update!()
      stub(Nodes, :call, fn "node-a", _action, _args, _opts -> {:ok, %{}} end)

      Sandboxes.expire_sandboxes()

      refute Repo.reload(host)
    end

    test "expire_sandboxes/0 cancels a running command with a note, pauses, and a read does not resume it" do
      account = account_fixture()
      busy = sandbox_fixture(account: account, node_name: "node-a", lifetime_seconds: 300, expires_at: ago(10))

      command =
        Repo.insert!(%SandboxCommand{
          id: Ecto.UUID.generate(),
          sandbox_id: busy.id,
          account_id: account.id,
          command: "xcodebuild",
          status: :running,
          deadline_at: DateTime.truncate(ago(-3600), :second)
        })

      busy_id = busy.id
      command_id = command.id

      expect(Nodes, :call, 2, fn
        "node-a", "exec", %{sandbox_id: ^busy_id, env: %{"TUIST_COMMAND_ID" => ^command_id} = env}, _opts ->
          assert env["TUIST_REASON"] == "cancelled"
          assert env["TUIST_NOTE"] =~ "lifetime ended"
          {:ok, %{"exit_code" => 0}}

        "node-a", "pause", %{sandbox_id: ^busy_id}, _opts ->
          {:ok, %{}}
      end)

      Sandboxes.expire_sandboxes()

      assert %Sandbox{state: :paused} = paused = Repo.reload!(busy)
      assert %SandboxCommand{status: :cancelled} = Repo.reload!(command)

      # The client's next read answers from the row instead of resuming the sandbox.
      reject(&Nodes.call/4)
      assert {:ok, %{status: "cancelled", complete: true}} = Tuist.Sandboxes.Commands.read(paused, command_id)
    end

    test "a restore or resume a report brings up starts a new lifetime, so the expiry sweep leaves it running" do
      # Production, 2026-12-10: a dashboard restore's caller went away, the
      # node's report made the row running with the lifetime that ended the
      # night before, and the sweep paused it a second later.
      restore =
        sandbox_fixture(
          state: :creating,
          node_name: "node-a",
          lifetime_seconds: 7200,
          expires_at: ago(43_200),
          archived_at: DateTime.utc_now(),
          archive_key: "sandbox-archives/x.sbxa"
        )

      resume = sandbox_fixture(state: :resuming, node_name: "node-a", lifetime_seconds: 600, expires_at: ago(60))
      # A sandbox the node reports running on its own keeps its lifetime.
      running = sandbox_fixture(state: :running, node_name: "node-a", lifetime_seconds: 7200, expires_at: ago(-60))

      Sandboxes.reconcile_node_report("node-a", %{
        "sandboxes" => Enum.map([restore, resume, running], &%{"id" => &1.id, "state" => "running"})
      })

      assert %Sandbox{state: :running, expires_at: restore_expires_at} = Repo.reload!(restore)
      assert_in_delta DateTime.diff(restore_expires_at, DateTime.utc_now()), 7200, 5
      assert %Sandbox{state: :running, expires_at: resume_expires_at} = Repo.reload!(resume)
      assert_in_delta DateTime.diff(resume_expires_at, DateTime.utc_now()), 600, 5
      assert Repo.reload!(running).expires_at == running.expires_at

      reject(&Nodes.call/4)
      Sandboxes.expire_sandboxes()

      for sandbox <- [restore, resume], do: assert(%Sandbox{state: :running} = Repo.reload!(sandbox))
    end

    test "pause_long_running/0 pauses Orbs, agent and persistent sandboxes idle 12 h, and any after 24 h" do
      account = account_fixture()
      environment = agent_environment_fixture(account: account)

      long_running = fn hours, attrs ->
        account
        |> then(&sandbox_fixture([account: &1, node_name: "node-a"] ++ attrs))
        |> Ecto.Changeset.change(running_since: DateTime.truncate(ago(hours * 3600), :second))
        |> Repo.update!()
      end

      idle_orb = long_running.(13, amp_orb_id: "orb-idle")
      idle_agent = long_running.(13, agent_environment_id: environment.id, anthropic_session_id: "s1")
      in_turn = long_running.(13, amp_orb_id: "orb-turn", residency_work_id: "amp:turn")
      hard = long_running.(25, amp_orb_id: "orb-hard", residency_work_id: "amp:long-turn")
      young = long_running.(11, amp_orb_id: "orb-young")
      # A persistent sandbox has no lifetime to end it, so the cap does.
      persistent = long_running.(25, persistent: true)
      # API sandboxes end by their lifetime instead.
      api = long_running.(25, [])

      paused_ids = MapSet.new([idle_orb.id, idle_agent.id, hard.id, persistent.id])

      expect(Nodes, :call, 4, fn "node-a", "pause", %{sandbox_id: id}, _opts ->
        assert id in paused_ids
        {:ok, %{}}
      end)

      Sandboxes.pause_long_running()

      for sandbox <- [idle_orb, idle_agent, hard, persistent] do
        assert %Sandbox{state: :paused, running_since: nil, residency_work_id: nil} = Repo.reload!(sandbox)
      end

      for sandbox <- [in_turn, young, api], do: assert(%Sandbox{state: :running} = Repo.reload!(sandbox))
    end

    test "running_since is stamped when a sandbox starts running and cleared when it stops" do
      sandbox = sandbox_fixture(state: :creating, node_name: "node-a")
      assert is_nil(sandbox.running_since)

      running = sandbox |> Sandbox.update_changeset(%{state: :running}) |> Repo.update!()
      assert %DateTime{} = running.running_since
      # A write that keeps it running keeps the time.
      assert running |> Sandbox.update_changeset(%{last_active_at: ago(0)}) |> Repo.update!() |> Map.get(:running_since) ==
               running.running_since

      expect(Nodes, :call, fn "node-a", "pause", args, _opts ->
        refute Map.has_key?(args, :force)
        {:ok, %{}}
      end)

      assert {:ok, %Sandbox{state: :paused, running_since: nil}} = Sandboxes.pause(running)
    end

    test "expire_sandboxes/0 archives an expired paused Mac once its host evicted it" do
      paused_at = ago(120)

      evicted =
        sandbox_fixture(
          platform: :darwin,
          state: :paused,
          paused_at: paused_at,
          resident: false,
          expires_at: ago(60),
          lifetime_seconds: 300
        )

      resident =
        sandbox_fixture(
          platform: :darwin,
          state: :paused,
          paused_at: paused_at,
          resident: true,
          expires_at: ago(60),
          lifetime_seconds: 300
        )

      reject(&Nodes.call/4)
      Sandboxes.expire_sandboxes()

      assert_enqueued(worker: ArchiveSandboxesWorker, args: %{sandbox_id: evicted.id})
      refute_enqueued(worker: ArchiveSandboxesWorker, args: %{sandbox_id: resident.id})
    end

    test "a resume starts a new lifetime" do
      sandbox =
        sandbox_fixture(
          state: :paused,
          node_name: "node-a",
          paused_at: ago(600),
          lifetime_seconds: 3600,
          expires_at: ago(300)
        )

      stub(Capacity, :admit, fn sandbox, _opts -> {:ok, sandbox} end)
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)

      assert {:ok, %Sandbox{state: :running, expires_at: expires_at}} = Sandboxes.resume(sandbox)
      assert_in_delta DateTime.diff(expires_at, DateTime.utc_now()), 3600, 5
    end

    test "a Mac's guest CPU does not extend its session, but an Orb's does" do
      quiet_since = DateTime.truncate(ago(100), :second)

      mac =
        sandbox_fixture(
          platform: :darwin,
          state: :running,
          node_name: "mac-a",
          guest_cpu_ms: 1000,
          last_active_at: quiet_since
        )

      orb =
        sandbox_fixture(
          platform: :darwin,
          state: :running,
          node_name: "mac-a",
          amp_orb_id: "orb-1",
          guest_cpu_ms: 1000,
          last_active_at: quiet_since
        )

      report =
        for sandbox <- [mac, orb], do: %{"id" => sandbox.id, "state" => "running", "cpu_ms" => 90_000, "resident" => true}

      assert :ok = Sandboxes.reconcile_node_report("mac-a", %{"sandboxes" => report})

      assert %Sandbox{last_active_at: ^quiet_since} = Repo.reload!(mac)
      assert %Sandbox{last_active_at: active_at} = Repo.reload!(orb)
      assert DateTime.after?(active_at, quiet_since)
    end
  end

  describe "update_egress/3" do
    test "gives a running sandbox's node the new policy with the Tuist hosts, then stores it" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", egress: %{"cidrs" => [], "domains" => []})
      app_host = URI.parse(Tuist.Environment.app_url()).host
      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{egress: true, egress_changes: true}} end)

      expect(Nodes, :call, fn "node-a", "set_egress", %{sandbox_id: id, egress: egress}, _opts ->
        assert id == sandbox.id
        assert egress.domains -- [app_host] == ["api.example.com"]
        assert egress.mode == "observe"
        {:ok, %{}}
      end)

      assert {:ok, %Sandbox{egress: stored}} =
               Sandboxes.update_egress(sandbox, %{"domains" => ["API.example.com"], "mode" => "observe"}, nil)

      assert stored == %{"cidrs" => [], "domains" => ["api.example.com"], "mode" => "observe"}
      assert Repo.reload!(sandbox).egress == stored

      # null opens it: the node gets no policy.
      expect(Nodes, :call, fn "node-a", "set_egress", %{egress: nil}, _opts -> {:ok, %{}} end)
      assert {:ok, %Sandbox{egress: nil}} = Sandboxes.update_egress(sandbox, nil, nil)
    end

    test "keeps the stored policy when the node can't take the change" do
      policy = %{"cidrs" => [], "domains" => [], "mode" => "enforce"}
      sandbox = sandbox_fixture(state: :paused, node_name: "node-a", egress: policy)

      # A node that predates changes would keep enforcing its old copy.
      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{egress: true}} end)
      assert {:error, :egress_change_unsupported} = Sandboxes.update_egress(sandbox, nil, nil)

      stub(Nodes, :lookup, fn "node-a" -> {:error, :not_found} end)
      assert {:error, :node_unavailable} = Sandboxes.update_egress(sandbox, nil, nil)
      assert Repo.reload!(sandbox).egress == policy

      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{egress: true, egress_changes: true}} end)
      expect(Nodes, :call, fn "node-a", "set_egress", _args, _opts -> {:error, :timeout} end)
      user = user_fixture()

      # A lost answer can hide a change the guest already has.
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, {:egress_change_failed, :timeout}} = Sandboxes.update_egress(sandbox, nil, user)
        end)

      assert log =~ "to nil by user #{user.id} failed and may be in force"
      assert Repo.reload!(sandbox).egress == policy
    end

    test "stores an archived sandbox's policy for its restore, and refuses macOS and bad policies" do
      archived = sandbox_fixture(state: :archived, node_name: nil)
      reject(&Nodes.call/4)
      assert {:ok, %Sandbox{egress: %{"domains" => []}}} = Sandboxes.update_egress(archived, %{}, nil)

      assert {:error, {:invalid_input, "`egress` " <> _}} = Sandboxes.update_egress(archived, %{"mode" => "log"}, nil)
      assert {:error, :egress_linux_only} = Sandboxes.update_egress(sandbox_fixture(platform: :darwin), %{}, nil)
      assert {:error, {:invalid_state, :error}} = Sandboxes.update_egress(sandbox_fixture(state: :error), %{}, nil)
    end
  end

  describe "egress change limits" do
    test "an account's policy and sandbox changes share a limit a minute; what changes nothing is free" do
      sandbox = sandbox_fixture(state: :archived, node_name: nil)

      {:ok, policy} =
        Sandboxes.EgressPolicies.create(sandbox.account_id, %{name: "ci", egress: %{"domains" => ["0.test"]}})

      for _ <- 1..130, do: assert({:ok, _} = Sandboxes.EgressPolicies.update(policy, %{name: "ci"}))

      # 130 changes reach the limit of 60 even when a new minute starts on the way.
      results =
        for i <- 1..130 do
          egress = %{"domains" => ["#{i}.test"]}

          if rem(i, 2) == 0,
            do: Sandboxes.update_egress(sandbox, egress, nil),
            else: Sandboxes.EgressPolicies.update(policy, %{egress: egress})
        end

      {changed, refused} = Enum.split_with(results, &match?({:ok, _}, &1))
      assert length(changed) in 59..120
      assert Enum.all?(refused, &match?({:error, {:egress_change_limit, seconds}} when seconds in 1..60, &1))

      changes = from(c in Sandboxes.EgressChange, where: c.account_id == ^sandbox.account_id)
      assert Repo.aggregate(changes, :count) == length(changed) + 1

      # Another account has its own.
      other = sandbox_fixture(state: :archived, node_name: nil)
      assert {:ok, _} = Sandboxes.update_egress(other, %{}, nil)
    end

    test "a refused change reaches neither the node nor the sandbox" do
      sandbox = sandbox_fixture(state: :running, node_name: "node-a", egress: nil)
      day = to_timeout(day: 1)

      stub(Tuist.RateLimit.InMemory, :hit, fn
        _key, ^day, _limit, _increment -> {:deny, 1_500}
        _key, _window, _limit, _increment -> {:allow, 1}
      end)

      reject(&Nodes.call/4)
      assert {:error, {:egress_change_limit, 2}} = Sandboxes.update_egress(sandbox, %{}, nil)
      assert Repo.reload!(sandbox).egress == nil
    end
  end

  describe "EgressLog.ingest/2" do
    test "stores a node's records of its own sandboxes and reads them back by destination" do
      sandbox =
        sandbox_fixture(
          state: :running,
          node_name: "node-a",
          egress: %{"cidrs" => [], "domains" => ["a.test"], "mode" => "observe"}
        )

      elsewhere = sandbox_fixture(state: :running, node_name: "node-b")
      now = System.system_time(:millisecond)
      record = fn attrs -> Map.merge(%{"count" => 1, "first_seen_ms" => now - 1000, "last_seen_ms" => now}, attrs) end

      :ok =
        Sandboxes.EgressLog.ingest("node-a", %{
          "sandboxes" => [
            %{
              "sandbox_id" => sandbox.id,
              "records" => [
                record.(%{"kind" => "dns", "host" => "a.test", "verdict" => "allowed", "count" => 3}),
                record.(%{"kind" => "dns", "host" => "registry.npmjs.org", "verdict" => "observed"}),
                record.(%{"kind" => "dns", "host" => "registry.npmjs.org", "verdict" => "observed", "count" => 2}),
                record.(%{
                  "kind" => "connection",
                  "addr" => "198.51.100.7",
                  "port" => 443,
                  "protocol" => "tcp",
                  "verdict" => "observed"
                }),
                record.(%{
                  "kind" => "connection",
                  "addr" => "203.0.113.9",
                  "port" => 22,
                  "protocol" => "tcp",
                  "verdict" => "denied"
                }),
                record.(%{"kind" => "dns", "host" => "x.test", "verdict" => "maybe"}),
                record.(%{"kind" => "dns", "host" => "y.test", "verdict" => "denied", "count" => 0})
              ]
            },
            # Another node's sandbox: this node can't speak for it.
            %{
              "sandbox_id" => elsewhere.id,
              "records" => [record.(%{"kind" => "dns", "host" => "z.test", "verdict" => "denied"})]
            }
          ]
        })

      %{records: records, suggested_egress: suggested} = Sandboxes.EgressLog.traffic(sandbox)
      summary = Enum.map(records, &{&1.verdict, &1.host || &1.addr, &1.count})

      # Refused first, then the busiest; the two npm rows are summed.
      assert summary == [
               {"denied", "203.0.113.9", 1},
               {"observed", "registry.npmjs.org", 3},
               {"observed", "198.51.100.7", 1},
               {"allowed", "a.test", 3}
             ]

      assert suggested == %{
               "cidrs" => ["198.51.100.7/32"],
               "domains" => ["a.test", "registry.npmjs.org"],
               "mode" => "enforce"
             }

      assert %{records: []} = Sandboxes.EgressLog.traffic(elsewhere)
    end

    test "suggests only names a policy can hold, as many as fit, whatever the guest looked up" do
      own = for i <- 1..498, do: "own#{i}.test"

      sandbox =
        sandbox_fixture(node_name: "node-a", egress: %{"cidrs" => [], "domains" => own, "mode" => "observe"})

      now = System.system_time(:millisecond)

      # `*.com` would allow every .com name, and a policy trims spaces; the
      # rest are no domains at all.
      lookups = [
        {"*.com", 9},
        {" *.net", 9},
        {"\t*.org", 9},
        {"a-.example.com", 8},
        {"sp ace.test", 7},
        {"b.test", 3},
        {"a.test", 2},
        {"c.test", 1}
      ]

      :ok =
        Sandboxes.EgressLog.ingest("node-a", %{
          "sandboxes" => [
            %{
              "sandbox_id" => sandbox.id,
              "records" =>
                for {host, count} <- lookups do
                  %{
                    "kind" => "dns",
                    "host" => host,
                    "verdict" => "observed",
                    "count" => count,
                    "first_seen_ms" => now,
                    "last_seen_ms" => now
                  }
                end
            }
          ]
        })

      assert %{records: records, suggested_egress: suggested} = Sandboxes.EgressLog.traffic(sandbox)
      assert length(records) == 8
      # 500 entries at most: the sandbox's own, then the busiest.
      assert suggested == %{"cidrs" => [], "domains" => own ++ ["b.test", "a.test"], "mode" => "enforce"}
    end
  end

  describe "new destinations" do
    # `older` started 20 days ago and reached a few destinations 10 days ago,
    # so the account's log starts well over a week before `fresh`, created an
    # hour ago.
    setup do
      account = account_fixture()
      now = DateTime.utc_now()
      ms = fn at -> DateTime.to_unix(at, :millisecond) end
      ago = fn amount, unit -> DateTime.add(now, -amount, unit) end

      older = sandbox_fixture(account: account, node_name: "node-a", inserted_at: ago.(20, :day))
      fresh = sandbox_fixture(account: account, node_name: "node-a", inserted_at: ago.(1, :hour))

      record = fn kind, destination, verdict, at ->
        base = %{
          "kind" => kind,
          "verdict" => verdict,
          "count" => 1,
          "first_seen_ms" => ms.(at),
          "last_seen_ms" => ms.(at)
        }

        case kind do
          "dns" -> Map.put(base, "host", destination)
          "connection" -> Map.merge(base, %{"addr" => destination, "port" => 443, "protocol" => "tcp"})
        end
      end

      ingest = fn sandbox, records ->
        :ok =
          Sandboxes.EgressLog.ingest("node-a", %{"sandboxes" => [%{"sandbox_id" => sandbox.id, "records" => records}]})
      end

      ingest.(older, [
        record.("dns", "github.com", "allowed", ago.(10, :day)),
        # Refused, but still a first reach.
        record.("dns", "blocked.test", "denied", ago.(10, :day)),
        # Reached by `older` an hour before `fresh` was created, and only after it.
        record.("dns", "recent.test", "allowed", ago.(2, :hour)),
        record.("dns", "late.test", "allowed", ago.(30, :minute))
      ])

      ingest.(fresh, [
        record.("dns", "github.com", "allowed", ago.(5, :minute)),
        # The connection after github.com's lookup: keyed by the name, not its never-seen address.
        "connection"
        |> record.("140.82.121.4", "allowed", ago.(5, :minute))
        |> Map.put("host", "github.com"),
        record.("dns", "blocked.test", "allowed", ago.(5, :minute)),
        record.("dns", "recent.test", "allowed", ago.(5, :minute)),
        record.("dns", "late.test", "allowed", ago.(5, :minute)),
        record.("dns", "telemetry.example", "observed", ago.(5, :minute)),
        # A bare address no lookup named.
        record.("connection", "203.0.113.73", "denied", ago.(5, :minute))
      ])

      %{account: account, older: older, fresh: fresh, record: record, ingest: ingest, ago: ago}
    end

    test "flags what no sandbox in the account reached before the sandbox was created", %{fresh: fresh} do
      log = Sandboxes.EgressLog.traffic(fresh)
      flags = Map.new(log.records, &{{&1.kind, &1.host || &1.addr}, &1.new})

      assert flags == %{
               {"dns", "github.com"} => false,
               {"connection", "github.com"} => false,
               {"dns", "blocked.test"} => false,
               {"dns", "recent.test"} => false,
               {"dns", "late.test"} => true,
               {"dns", "telemetry.example"} => true,
               {"connection", "203.0.113.73"} => true
             }

      assert Enum.sort(log.new_destinations) == ["203.0.113.73", "late.test", "telemetry.example"]

      github = Enum.find(log.records, &(&1.kind == "dns" and &1.host == "github.com"))
      assert DateTime.diff(fresh.inserted_at, github.account_first_seen, :day) >= 9
    end

    test "says nothing until the account's log goes back a week before the sandbox", %{
      record: record,
      ingest: ingest,
      ago: ago
    } do
      account = account_fixture()
      started = sandbox_fixture(account: account, node_name: "node-a", inserted_at: ago.(3, :day))
      fresh = sandbox_fixture(account: account, node_name: "node-a", inserted_at: ago.(1, :hour))
      ingest.(started, [record.("dns", "github.com", "allowed", ago.(3, :day))])
      ingest.(fresh, [record.("dns", "telemetry.example", "allowed", ago.(5, :minute))])

      assert %{records: [%{new: nil}], new_destinations: []} = Sandboxes.EgressLog.traffic(fresh)
    end

    test "marks the account's destinations first reached in the last week", %{account: account, ago: ago} do
      rows = Sandboxes.EgressLog.account_traffic(account.id, {ago.(1, :day), DateTime.utc_now()})

      assert Map.new(rows, &{&1.destination, &1.new}) == %{
               "github.com" => false,
               "blocked.test" => false,
               "recent.test" => true,
               "late.test" => true,
               "telemetry.example" => true,
               "203.0.113.73" => true
             }

      assert %{"github.com" => %{at: at}} = Sandboxes.EgressLog.first_reached(account.id, ["github.com"])
      assert DateTime.diff(DateTime.utc_now(), at, :day) >= 9
    end
  end

  # Resume admission budgets only a node it can see, so these tests, which
  # mock the node's commands, make it visible with nothing to budget against.
  defp node_visible, do: stub(Nodes, :await_lookup, fn _node -> {:ok, self(), %{}} end)
end
