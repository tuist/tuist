defmodule Tuist.KuraTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountCacheEndpoint
  alias Tuist.DNS
  alias Tuist.Kura
  alias Tuist.Kura.Capacity
  alias Tuist.Kura.Deployment
  alias Tuist.Kura.PlacerClaims
  alias Tuist.Kura.PlacerRegions
  alias Tuist.Kura.Provisioner
  alias Tuist.Kura.Provisioner.KubernetesController
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Server
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures

  setup :set_mimic_from_context

  describe "latest_versions/1" do
    test "returns the runtime image tag from the current server deploy" do
      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "sha-abcdef123456" end)

      assert [%{version: "sha-abcdef123456", released_at: nil}] = Kura.latest_versions(10)
    end

    test "caps the result at limit" do
      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "sha-abcdef123456" end)

      assert Kura.latest_versions(0) == []
    end

    test "returns an empty list when no runtime image tag is configured" do
      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> nil end)

      assert Kura.latest_versions(10) == []
    end

    test "returns the deploy-configured runtime image tag outside dev and test" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "0.5.2" end)

      assert [%{version: "0.5.2", image_tag: "0.5.2", released_at: nil}] = Kura.latest_versions(10)
    end
  end

  describe "version_label/1" do
    test "strips the Kura release tag prefix" do
      assert Kura.version_label("kura@0.5.2") == "0.5.2"
    end

    test "leaves runtime image tags unchanged" do
      assert Kura.version_label("0.5.2") == "0.5.2"
      assert Kura.version_label("sha-abcdef123456") == "sha-abcdef123456"
    end
  end

  describe "schedule_runtime_image_deployments/0" do
    test "creates deployments for active servers behind the runtime image tag" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, server} = Kura.activate_server(server, "0.5.2")
      mark_initial_deployment_succeeded(server)

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "sha-abcdef123456" end)

      assert {:ok, %{scheduled: [%Deployment{image_tag: "sha-abcdef123456"} = deployment], failures: []}} =
               Kura.schedule_runtime_image_deployments()

      assert deployment.kura_server_id == server.id
    end

    test "creates deployments for degraded servers so a fix can reach them" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, server} = Kura.activate_server(server, "0.5.2")
      mark_initial_deployment_succeeded(server)
      {:ok, server} = Kura.fail_server(server)

      assert %Server{status: :failed, current_image_tag: "0.5.2"} = server

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "sha-abcdef123456" end)

      assert {:ok, %{scheduled: [%Deployment{image_tag: "sha-abcdef123456"} = deployment], failures: []}} =
               Kura.schedule_runtime_image_deployments()

      assert deployment.kura_server_id == server.id
    end

    test "creates deployments for replicating servers so a fix can reach them" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, server} =
        Kura.record_observation(server, %{status: :replicating, current_image_tag: "0.5.2"})

      mark_initial_deployment_succeeded(server)

      assert %Server{status: :replicating, current_image_tag: "0.5.2"} = server

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "sha-abcdef123456" end)

      assert {:ok, %{scheduled: [%Deployment{image_tag: "sha-abcdef123456"} = deployment], failures: []}} =
               Kura.schedule_runtime_image_deployments()

      assert deployment.kura_server_id == server.id
    end

    test "does not create deployments when the active server already runs the runtime image tag" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.3"
        })

      {:ok, _server} = Kura.activate_server(server, "0.5.3")

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "0.5.3" end)

      assert {:ok, %{scheduled: [], failures: []}} = Kura.schedule_runtime_image_deployments()
    end

    test "schedules a version only once per server" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, server} = Kura.activate_server(server, "0.5.2")
      mark_initial_deployment_succeeded(server)
      {:ok, _existing} = Kura.create_deployment(server, "0.5.3")

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "0.5.3" end)

      assert {:ok, %{scheduled: [], failures: []}} = Kura.schedule_runtime_image_deployments()
    end

    test "supersedes an open deployment when a newer runtime image is configured" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      [open_deployment] = server.deployments
      {:ok, _open_deployment} = Kura.mark_running(open_deployment)

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "0.5.3" end)

      assert {:ok, %{scheduled: [%Deployment{image_tag: "0.5.3"} = deployment], failures: []}} =
               Kura.schedule_runtime_image_deployments()

      superseded = Repo.get!(Deployment, open_deployment.id)
      assert superseded.status == :superseded
      assert superseded.error_message == "superseded by Kura image 0.5.3"
      assert superseded.finished_at
      assert deployment.kura_server_id == server.id

      assert Repo.aggregate(
               from(d in Deployment,
                 where: d.kura_server_id == ^server.id and d.status in [:pending, :running]
               ),
               :count
             ) == 1
    end

    test "supersedes an older open deployment even when the server already observes the new image" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      [open_deployment] = server.deployments
      {:ok, _server} = Kura.activate_server(server, "0.5.3")

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "0.5.3" end)

      assert {:ok, %{scheduled: [%Deployment{image_tag: "0.5.3"}], failures: []}} =
               Kura.schedule_runtime_image_deployments()

      assert Repo.get!(Deployment, open_deployment.id).status == :superseded
    end

    test "keeps the open deployment when the replacement image tag is invalid" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      [open_deployment] = server.deployments
      {:ok, _open_deployment} = Kura.mark_running(open_deployment)

      assert {:ok, %{scheduled: [], failures: [%{reason: %Ecto.Changeset{}}]}} =
               Kura.schedule_version_deployments("bad tag")

      assert Repo.get!(Deployment, open_deployment.id).status == :running
    end

    test "does not create deployments when no runtime image tag is configured" do
      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> nil end)

      assert {:ok, %{scheduled: [], failures: []}} = Kura.schedule_runtime_image_deployments()
    end

    test "returns per-server failures without discarding successfully scheduled deployments" do
      first_account = Accounts.get_account_from_user(AccountsFixtures.user_fixture())
      stale_account = Accounts.get_account_from_user(AccountsFixtures.user_fixture())

      {:ok, healthy} =
        Kura.create_server(%{
          account_id: first_account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, stale} =
        Kura.create_server(%{
          account_id: stale_account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, healthy} = Kura.activate_server(healthy, "0.5.2")
      {:ok, stale} = Kura.activate_server(stale, "0.5.2")
      mark_initial_deployment_succeeded(healthy)
      mark_initial_deployment_succeeded(stale)
      stale = stale |> Ecto.Changeset.change(region: "removed-region") |> Repo.update!()

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "0.5.3" end)

      assert {:ok, %{scheduled: [deployment], failures: [failure]}} =
               Kura.schedule_runtime_image_deployments()

      assert deployment.kura_server_id == healthy.id
      assert failure.server_id == stale.id
      assert failure.account_id == stale.account_id
      assert failure.region == "removed-region"
      assert failure.reason == :not_found
    end

    test "schedules the deploy-configured runtime image tag outside dev and test" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.1"
        })

      {:ok, server} = Kura.activate_server(server, "0.5.1")
      mark_initial_deployment_succeeded(server)

      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "0.5.2" end)

      assert {:ok, %{scheduled: [%Deployment{image_tag: "0.5.2"} = deployment], failures: []}} =
               Kura.schedule_runtime_image_deployments()

      assert deployment.kura_server_id == server.id
    end

    test "schedules runtime image deployments in bounded batches" do
      account_now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
      server_now = DateTime.utc_now()

      account_rows =
        for index <- 1..101 do
          %{
            name: "kura-rollout-#{index}",
            billing_email: "kura-rollout-#{index}@example.com",
            created_at: account_now,
            updated_at: account_now
          }
        end

      {101, accounts} = Repo.insert_all(Account, account_rows, returning: [:id])

      server_rows =
        accounts
        |> Enum.with_index(1)
        |> Enum.map(fn {account, index} ->
          %{
            id: Ecto.UUID.generate(),
            account_id: account.id,
            region: "local-controller",
            status: :active,
            current_image_tag: "0.5.2",
            provisioner_node_ref: "kura-rollout-#{index}",
            move_phase: :none,
            inserted_at: server_now,
            updated_at: server_now
          }
        end)

      {101, nil} = Repo.insert_all(Server, server_rows)

      assert {:ok, %{scheduled: first_batch, failures: []}} =
               Kura.schedule_version_deployments("0.5.3")

      assert length(first_batch) == 100

      assert {:ok, %{scheduled: second_batch, failures: []}} =
               Kura.schedule_version_deployments("0.5.3")

      assert length(second_batch) == 1
    end
  end

  describe "create_deployment/2" do
    setup do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        %Server{}
        |> Server.create_changeset(%{
          account_id: account.id,
          region: "local-controller",
          provisioner_node_ref: "kura-#{account.name}-local-controller"
        })
        |> Repo.insert()

      {:ok, account: account, server: server, user: user}
    end

    test "inserts a deployment row for the reconciler", %{server: server} do
      assert {:ok, %Deployment{status: :pending} = deployment} =
               Kura.create_deployment(server, "sha-abcdef123456")

      assert deployment.kura_server_id == server.id
      assert deployment.cluster_id == "local-controller"
    end

    test "allows only one open deployment per server", %{server: server} do
      assert {:ok, %Deployment{}} = Kura.create_deployment(server, "0.5.2")
      assert {:error, :deployment_in_progress} = Kura.create_deployment(server, "0.5.3")

      assert Repo.aggregate(
               from(d in Deployment,
                 where: d.kura_server_id == ^server.id and d.status in [:pending, :running]
               ),
               :count
             ) == 1
    end

    test "rejects an invalid OCI image tag", %{server: server} do
      assert {:error, %Ecto.Changeset{errors: [image_tag: _]}} =
               Kura.create_deployment(server, "bad tag")
    end
  end

  describe "list_deployments_for_account/1" do
    test "returns deployments newest first, scoped to the account" do
      user_a = AccountsFixtures.user_fixture()
      account_a = Accounts.get_account_from_user(user_a)
      user_b = AccountsFixtures.user_fixture()
      account_b = Accounts.get_account_from_user(user_b)

      {:ok, server_a} =
        %Server{}
        |> Server.create_changeset(%{
          account_id: account_a.id,
          region: "local-controller",
          provisioner_node_ref: "kura-#{account_a.name}-local-controller"
        })
        |> Repo.insert()

      {:ok, server_b} =
        %Server{}
        |> Server.create_changeset(%{
          account_id: account_b.id,
          region: "local-controller",
          provisioner_node_ref: "kura-#{account_b.name}-local-controller"
        })
        |> Repo.insert()

      {:ok, d1} = Kura.create_deployment(server_a, "0.5.0")
      {:ok, d1} = Kura.mark_running(d1)
      {:ok, _d1} = Kura.mark_succeeded(d1)
      {:ok, d2} = Kura.create_deployment(server_a, "0.5.1")
      {:ok, _other} = Kura.create_deployment(server_b, "0.5.0")

      result = Kura.list_deployments_for_account(account_a.id, 10)
      assert Enum.map(result, & &1.id) == [d2.id, d1.id]
    end
  end

  describe "create_server/1" do
    setup do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, account: account, user: user}
    end

    test "inserts a server (provisioning) and an initial deployment", %{account: account} do
      assert {:ok, server} =
               Kura.create_server(%{
                 account_id: account.id,
                 region: "local-controller",
                 image_tag: "0.5.2"
               })

      assert server.status == :provisioning

      assert [%{image_tag: "0.5.2", kura_server_id: kura_server_id}] =
               server.deployments

      assert kura_server_id == server.id
    end

    test "rejects a region that is not available in the current environment", %{account: account} do
      assert {:error, %Ecto.Changeset{errors: [region: {"is not available in this environment", _}]}} =
               Kura.create_server(%{
                 account_id: account.id,
                 region: "eu-west",
                 image_tag: "0.5.2"
               })
    end

    test "rejects an unknown region", %{account: account} do
      assert {:error, %Ecto.Changeset{errors: [region: _]}} =
               Kura.create_server(%{
                 account_id: account.id,
                 region: "moon",
                 image_tag: "0.5.2"
               })
    end

    test "rejects a duplicate (account, region)", %{account: account} do
      attrs = %{
        account_id: account.id,
        region: "local-controller",
        image_tag: "0.5.2"
      }

      assert {:ok, _} = Kura.create_server(attrs)
      assert {:error, %Ecto.Changeset{}} = Kura.create_server(attrs)
    end

    test "returns an account handle error when the generated Kubernetes name is too long" do
      user = AccountsFixtures.user_fixture(handle: String.duplicate("a", 32))
      account = Accounts.get_account_from_user(user)

      assert {:error, %Ecto.Changeset{} = changeset} =
               Kura.create_server(%{
                 account_id: account.id,
                 region: "local-controller",
                 image_tag: "0.5.2"
               })

      assert {"is too long for Kura in this region; shorten it so the generated Kubernetes resource name stays under 53 characters",
              _} = changeset.errors[:account_handle]
    end

    test "refuses an instance name another account's server already holds, even a destroyed one", %{account: account} do
      other = AccountsFixtures.organization_fixture().account
      region = Regions.get("local-controller")
      {:ok, ref} = region.provisioner.provision(account, region, %Server{})

      Repo.insert!(%Server{
        account_id: other.id,
        region: "local-controller",
        status: :destroyed,
        url: "https://other.example.com",
        provisioner_node_ref: ref
      })

      assert {:error, %Ecto.Changeset{} = changeset} =
               Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: "0.5.2"})

      assert {"produces a Kura instance name another account already uses; contact Tuist support", _} =
               changeset.errors[:account_handle]

      assert Repo.aggregate(from(s in Server, where: s.provisioner_node_ref == ^ref), :count) == 1
    end

    test "reuses an instance name the same account held before", %{account: account} do
      assert {:ok, first} =
               Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: "0.5.2"})

      first |> Ecto.Changeset.change(status: :destroyed) |> Repo.update!()

      assert {:ok, second} =
               Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: "0.5.2"})

      assert second.provisioner_node_ref == first.provisioner_node_ref
    end

    test "ignores unknown string keys instead of raising", %{account: account} do
      assert {:ok, server} =
               Kura.create_server(%{
                 "account_id" => account.id,
                 "region" => "local-controller",
                 "image_tag" => "0.5.2",
                 "ignored-#{Ecto.UUID.generate()}" => "ignored"
               })

      assert server.region == "local-controller"
    end
  end

  describe "disk footprint" do
    setup do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["us-east"] end)
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)

      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      %{account: account}
    end

    test "pins the account's plan-sized claim where the region sizes per plan", %{account: account} do
      assert {:ok, server} =
               Kura.create_server(%{account_id: account.id, region: "us-east", image_tag: "0.5.2"})

      assert server.storage_claim_size == "6Gi"
    end

    test "pins runner creation and cold return before rendering an account-sized claim", %{account: account} do
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["ber1-runners"] end)
      assert :ok = PlacerClaims.put(account, "24Gi")

      assert {:ok, server} =
               Kura.create_server(%{
                 account_id: account.id,
                 region: "ber1-runners",
                 image_tag: "0.5.2"
               })

      assert server.storage_claim_size == "24Gi"
      assert_runner_manifest_claim(server, account, "24Gi")

      :ok = PlacerClaims.put(account, "32Gi")
      assert_runner_manifest_claim(server, account, "24Gi")
      assert {:ok, returned} = server |> archive() |> Kura.return_from_archive("0.5.2")
      assert returned.storage_claim_size == "32Gi"
      assert_runner_manifest_claim(returned, account, "32Gi")
    end

    defp assert_runner_manifest_claim(server, account, expected) do
      stub(Tuist.Kura.Mesh, :self_hosted_peer_urls, fn _ -> [] end)
      account = Repo.preload(account, :subscriptions)
      region = Regions.get("ber1-runners")
      manifest = KubernetesController.manifest(server.provisioner_node_ref, "0.5.2", account, region, server)
      assert manifest["spec"]["storageSize"] == expected
    end

    test "ignores an account handed in under a mismatched id", %{account: account} do
      other = Accounts.get_account_from_user(AccountsFixtures.user_fixture())
      BillingFixtures.subscription_fixture(account_id: other.id, plan: :enterprise)

      # The handed-over account is an optimisation, not an identity: it is only
      # believed when it is the account the row is for.
      assert {:ok, server} =
               Kura.create_server(%{
                 account_id: account.id,
                 account: other,
                 region: "us-east",
                 image_tag: "0.5.2"
               })

      assert server.account_id == account.id
      assert server.storage_claim_size == "6Gi"
    end

    test "pins nothing where the region sizes every instance alike", %{account: account} do
      stub(Tuist.Environment, :dev?, fn -> true end)
      pinned_server!(account, "us-east", "50Gi")

      assert {:ok, server} =
               Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: "0.5.2"})

      assert server.storage_claim_size == nil
    end

    test "reads the plan again on the cold return, which is when the volumes are rebuilt", %{account: account} do
      {:ok, server} = Kura.create_server(%{account_id: account.id, region: "us-east", image_tag: "0.5.2"})
      assert server.storage_claim_size == "6Gi"

      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)

      assert {:ok, returned} = server |> archive() |> Kura.return_from_archive("0.5.2")

      assert returned.storage_claim_size == "16Gi"
    end

    test "leaves a serving instance on the footprint it was built with", %{account: account} do
      {:ok, server} = Kura.create_server(%{account_id: account.id, region: "us-east", image_tag: "0.5.2"})

      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)

      # Nothing re-derives it: the claim cannot be expanded under a running
      # instance on this storage class, so the upgrade lands when the volumes
      # are next built.
      assert Repo.get!(Server, server.id).storage_claim_size == "6Gi"
    end

    test "builds a warm-handoff target at the claim the account is measured at", %{account: account} do
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)

      {:ok, source} =
        %{
          account_id: account.id,
          region: "us-east",
          provisioner_node_ref: "kura-move-source",
          storage_claim_size: "24Gi"
        }
        |> Server.create_changeset()
        |> Repo.insert()

      {:ok, source} =
        source
        |> Server.status_changeset(%{
          status: :active,
          url: "https://acme-us-east-1.kura.tuist.dev",
          current_image_tag: "0.5.2"
        })
        |> Repo.update()

      assert {:ok, target} = Kura.move_server(source, "box-2")

      # Moving an instance between boxes is rebalancing, not a sizing decision:
      # the plan's 16Gi would drop two thirds of a ring sizing measures at 24Gi.
      assert target.storage_claim_size == "24Gi"
    end

    test "takes the sized claim ahead of the claim its plan buys", %{account: account} do
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      assert :ok = PlacerClaims.put(account, "18Gi")

      assert {:ok, server} =
               Kura.create_server(%{account_id: account.id, region: "us-east", image_tag: "0.5.2"})

      assert server.storage_claim_size == "18Gi"
    end

    test "keeps the sized claim across a cold return, where the plan would be read again", %{account: account} do
      assert :ok = PlacerClaims.put(account, "24Gi")
      {:ok, server} = Kura.create_server(%{account_id: account.id, region: "us-east", image_tag: "0.5.2"})

      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)

      assert {:ok, returned} = server |> archive() |> Kura.return_from_archive("0.5.2")

      assert returned.storage_claim_size == "24Gi"
    end

    test "builds a new region at the claim the account's instances are pinned at", %{account: account} do
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["us-east", "us-west"] end)
      # Pinned with no sized claim behind it, which is how every instance built
      # before sizing looks. Kura replicates the account's content into the new
      # region too, so a ring built at the plan's 16Gi would evict it in a third
      # of the time the pinned rings keep it.
      pinned_server!(account, "us-east", "50Gi")

      assert {:ok, server} =
               Kura.create_server(%{account_id: account.id, region: "us-west", image_tag: "0.5.2"})

      assert server.storage_claim_size == "50Gi"
    end

    test "builds a new region at the largest claim when the account's pins disagree", %{account: account} do
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west", "us-west"] end)
      pinned_server!(account, "us-east", "50Gi")
      pinned_server!(account, "eu-west", "16Gi")

      assert {:ok, server} =
               Kura.create_server(%{account_id: account.id, region: "us-west", image_tag: "0.5.2"})

      assert server.storage_claim_size == "50Gi"
    end

    test "builds a runner cache at the claim the account's instances are pinned at", %{account: account} do
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["ber1-runners"] end)
      pinned_server!(account, "us-east", "50Gi")

      assert {:ok, server} =
               Kura.create_server(%{account_id: account.id, region: "ber1-runners", image_tag: "0.5.2"})

      assert server.storage_claim_size == "50Gi"
    end

    test "refuses a new region that has room for the plan's claim but not the pinned one", %{account: account} do
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["us-east", "us-west"] end)
      stub(Tuist.Environment, :kura_capacity_admission_required?, fn -> true end)
      stub(Capacity, :reserved_gib, fn _region_id -> 0 end)
      stub(Capacity, :reserved_gib_by_instance, fn _region_id -> %{} end)
      stub(Capacity, :placeable?, fn _region, _server -> true end)
      # Two replicas of the plan's 16Gi fit under the line; two of 50Gi do not.
      stub(Capacity, :pressure_line_gib, fn _region_id -> 64 end)
      pinned_server!(account, "us-east", "50Gi")

      assert {:error, :capacity_exhausted} =
               Kura.create_server(%{account_id: account.id, region: "us-west", image_tag: "0.5.2"})

      refute Repo.get_by(Server, account_id: account.id, region: "us-west")
    end

    test "returns an archived region at the claim the account's other instances hold", %{account: account} do
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["us-east", "us-west"] end)
      {:ok, server} = Kura.create_server(%{account_id: account.id, region: "us-west", image_tag: "0.5.2"})
      assert server.storage_claim_size == "16Gi"
      pinned_server!(account, "us-east", "50Gi")

      assert {:ok, returned} = server |> archive() |> Kura.return_from_archive("0.5.2")

      assert returned.storage_claim_size == "50Gi"
    end

    defp pinned_server!(account, region, claim_size) do
      %{
        account_id: account.id,
        region: region,
        provisioner_node_ref: "kura-#{account.name}-#{region}",
        storage_claim_size: claim_size
      }
      |> Server.create_changeset()
      |> Repo.insert!()
    end

    # Walks a live instance down to `:archived`, which is where teardown has
    # already taken its StatefulSet and every volume with it.
    defp archive(%Server{} = server) do
      {:ok, server} =
        server
        |> Server.status_changeset(%{
          status: :active,
          url: "https://acme-us-east-1.kura.tuist.dev",
          current_image_tag: "0.5.2"
        })
        |> Repo.update()

      {:ok, server} = Kura.begin_drain(server)
      {:ok, server} = Kura.archive_server(server)
      server
    end
  end

  describe "update_egress_limits_override/3" do
    setup do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["us-east"] end)
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      # The us-east boxes advertise ~3 Gbit/s. A floor is a scheduler request, so
      # the form refuses one it cannot check against a budget.
      stub(Capacity, :egress_budget_mbps, fn _region_id -> 3000 end)

      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      # The region's own floor is Enterprise-only; without the plan the default
      # half of the pair is zero and the region's 25 never appears.
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      %{account: account, region: Kura.region("us-east")}
    end

    test "writes the pair and reports the instances it reaches", %{account: account, region: region} do
      {:ok, server} = Kura.create_server(%{account_id: account.id, region: "us-east", image_tag: "0.5.2"})

      assert {:ok, %{floor_mbps: 100, burst_mbps: 400, servers: [reached], region: ^region}} =
               Kura.update_egress_limits_override(account, region, %{
                 "kura_egress_floor_mbps" => "100",
                 "kura_egress_burst_mbps" => "400"
               })

      assert reached.id == server.id
      assert Kura.egress_limits_override(account, region) == %{floor_mbps: 100, burst_mbps: 400}
      assert Kura.effective_egress_limits(account, region) == %{floor_mbps: 100, burst_mbps: 400}
    end

    # Nothing is pinned on the row: the manifest resolves the pair from the
    # account, so the instance keeps serving exactly as it was and only its
    # desired manifest revision moves.
    test "leaves the instance row untouched", %{account: account, region: region} do
      {:ok, server} = Kura.create_server(%{account_id: account.id, region: "us-east", image_tag: "0.5.2"})
      before = Repo.get!(Server, server.id)

      {:ok, _} = Kura.update_egress_limits_override(account, region, %{"kura_egress_burst_mbps" => "200"})

      assert Repo.get!(Server, server.id).updated_at == before.updated_at
    end

    test "hands the region back to its defaults when the override is cleared", %{account: account, region: region} do
      {:ok, _server} = Kura.create_server(%{account_id: account.id, region: "us-east", image_tag: "0.5.2"})

      {:ok, _} = Kura.update_egress_limits_override(account, region, %{"kura_egress_burst_mbps" => "200"})

      assert {:ok, %{floor_mbps: nil, burst_mbps: nil, servers: [_reached]}} =
               Kura.update_egress_limits_override(account, region, %{
                 "kura_egress_floor_mbps" => "",
                 "kura_egress_burst_mbps" => ""
               })

      assert Kura.egress_limits_override(account, region) == nil
      assert Kura.effective_egress_limits(account, region) == %{floor_mbps: 25, burst_mbps: 1500}
    end

    # An archived row has no pod to annotate, so it is not something the change
    # reaches; it picks the current pair up on its cold return.
    test "leaves a row that holds no pods out of the report", %{account: account, region: region} do
      {:ok, server} = Kura.create_server(%{account_id: account.id, region: "us-east", image_tag: "0.5.2"})
      _archived = archive_server(server)

      assert {:ok, %{servers: []}} =
               Kura.update_egress_limits_override(account, region, %{"kura_egress_burst_mbps" => "200"})
    end

    test "returns the changeset when the pair does not validate", %{account: account, region: region} do
      assert {:error, changeset} =
               Kura.update_egress_limits_override(account, region, %{
                 "kura_egress_floor_mbps" => "900",
                 "kura_egress_burst_mbps" => "100"
               })

      assert changeset.errors[:kura_egress_floor_mbps]
      assert Kura.egress_limits_override(account, region) == nil
    end

    defp archive_server(%Server{} = server) do
      {:ok, server} =
        server
        |> Server.status_changeset(%{
          status: :active,
          url: "https://acme-us-east-1.kura.tuist.dev",
          current_image_tag: "0.5.2"
        })
        |> Repo.update()

      {:ok, server} = Kura.begin_drain(server)
      {:ok, server} = Kura.archive_server(server)
      server
    end
  end

  describe "move_server/2" do
    setup do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, source} =
        %{account_id: account.id, region: "eu-west", provisioner_node_ref: "kura-move-source"}
        |> Server.create_changeset()
        |> Repo.insert()

      {:ok, source} =
        source
        |> Server.status_changeset(%{
          status: :active,
          url: "https://acme-eu-west-1.kura.tuist.dev",
          current_image_tag: "0.5.2"
        })
        |> Repo.update()

      %{account: account, source: source}
    end

    test "provisions a moving_in target pinned to the destination box", %{source: source} do
      assert {:ok, target} = Kura.move_server(source, "box-2")

      assert target.move_phase == :moving_in
      assert target.target_node == "box-2"
      assert target.provisioner_node_ref != source.provisioner_node_ref
      assert [%Deployment{image_tag: "0.5.2", kura_server_id: target_id}] = target.deployments
      assert target_id == target.id

      # The source stays the steady-state owner until the target is promoted.
      assert Repo.get!(Server, source.id).move_phase == :none
    end

    test "rejects moving a server in a single-endpoint (cloud) region", %{account: account} do
      {:ok, cloud} =
        %{account_id: account.id, region: "local-controller", provisioner_node_ref: "kura-cloud-source"}
        |> Server.create_changeset()
        |> Repo.insert()

      {:ok, cloud} =
        cloud
        |> Server.status_changeset(%{status: :active, url: "https://x", current_image_tag: "0.5.2"})
        |> Repo.update()

      assert {:error, :region_not_movable} = Kura.move_server(cloud, "box-2")
    end

    test "rejects a second concurrent move", %{source: source} do
      assert {:ok, _} = Kura.move_server(source, "box-2")
      assert {:error, :move_in_progress} = Kura.move_server(source, "box-3")
    end

    test "rejects moving a server that is not a steady-state active server", %{source: source} do
      assert {:error, :not_movable} = Kura.move_server(%{source | status: :provisioning}, "box-2")
    end

    test "submits target ownership before source relinquishment and then swaps phases", %{source: source} do
      {:ok, target} = Kura.move_server(source, "box-2")
      test_process = self()

      expect(Provisioner, :rollout, 2, fn server, inputs ->
        send(test_process, {:rollout, server.id, inputs.server.move_phase})
        :ok
      end)

      assert {:ok, %Server{id: promoted_id, move_phase: :none}} = Kura.promote_move(target)
      assert promoted_id == target.id

      assert_receive {:rollout, target_id, :none}
      assert target_id == target.id
      assert_receive {:rollout, source_id, :moving_out}
      assert source_id == source.id

      assert %Server{move_phase: :none} = Repo.get!(Server, target.id)
      assert %Server{move_phase: :moving_out} = Repo.get!(Server, source.id)
    end

    test "keeps database ownership unchanged when a manifest submission fails", %{source: source} do
      {:ok, target} = Kura.move_server(source, "box-2")

      expect(Provisioner, :rollout, 2, fn server, _inputs ->
        if server.id == target.id, do: :ok, else: {:error, :source_submission_failed}
      end)

      assert {:error, :source_submission_failed} = Kura.promote_move(target)
      assert %Server{move_phase: :moving_in} = Repo.get!(Server, target.id)
      assert %Server{move_phase: :none} = Repo.get!(Server, source.id)
    end
  end

  describe "list_servers_for_account/1" do
    test "returns non-destroyed servers" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, kept} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, gone} =
        %Server{}
        |> Server.create_changeset(%{
          account_id: account.id,
          region: "eu-west",
          provisioner_node_ref: "kura-tuist-eu-west-1"
        })
        |> Repo.insert()

      {:ok, gone} = Kura.destroy_server(gone)
      {:ok, _} = Kura.mark_destroyed(gone)

      ids = account.id |> Kura.list_servers_for_account() |> Enum.map(& &1.id)
      assert kept.id in ids
      refute gone.id in ids
    end

    test "hides transient warm-handoff move rows (customer sees one server per region)" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, source} =
        %{account_id: account.id, region: "eu-west", provisioner_node_ref: "kura-move-source"}
        |> Server.create_changeset()
        |> Repo.insert()

      {:ok, source} =
        source
        |> Server.status_changeset(%{status: :active, url: "https://x", current_image_tag: "0.5.2"})
        |> Repo.update()

      {:ok, moving_in} = Kura.move_server(source, "box-2")

      ids = account.id |> Kura.list_servers_for_account() |> Enum.map(& &1.id)
      assert source.id in ids
      refute moving_in.id in ids
    end
  end

  describe "activate_server/2" do
    test "does not activate a server until the public HTTPS endpoint is ready" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      expect(Provisioner, :public_url, fn account_arg, %Server{id: id} ->
        assert account_arg.id == account.id
        assert id == server.id
        "https://localhost:4100"
      end)

      expect(Req, :get, fn "https://localhost:4100/up", opts ->
        refute Keyword.has_key?(opts, :finch)
        assert opts[:receive_timeout] == 5_000
        assert opts[:connect_options] == [timeout: 5_000]
        assert opts[:retry] == false
        {:error, %Mint.TransportError{reason: {:tls_alert, ~c"unknown ca"}}}
      end)

      assert {:error, {:public_endpoint_not_ready, "localhost", %Mint.TransportError{}}} =
               Kura.activate_server(server, "0.5.2")

      assert %Server{status: :provisioning, current_image_tag: nil, url: nil} = Repo.get!(Server, server.id)
      assert Accounts.list_account_cache_endpoints(account, :kura) == []
    end

    test "waits on a public host whose record its authoritative nameservers do not have yet" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      stub(Provisioner, :public_url, fn _account, _server -> "https://acme-eu-west-1.kura.tuist.dev" end)
      expect(DNS, :record_published, fn "acme-eu-west-1.kura.tuist.dev" -> {:error, :not_published} end)
      reject(&Req.get/2)

      assert {:error, {:public_host_not_resolvable, "acme-eu-west-1.kura.tuist.dev", :not_published}} =
               Kura.activate_server(server, "0.5.2")

      assert %Server{status: :provisioning, url: nil} = Repo.get!(Server, server.id)
    end

    test "returns endpoint not ready instead of raising when the HTTPS readiness probe cannot connect" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      expect(Provisioner, :public_url, fn account_arg, %Server{id: id} ->
        assert account_arg.id == account.id
        assert id == server.id
        "https://localhost:65534"
      end)

      assert {:error, {:public_endpoint_not_ready, "localhost", reason}} =
               Kura.activate_server(server, "0.5.2")

      refute match?(%ArgumentError{}, reason)
    end

    test "reactivates a failed server when its cache endpoint already exists" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, active} = Kura.activate_server(server, "0.5.2")
      {:ok, failed} = Kura.fail_server(active)

      assert {:ok, active_again} = Kura.activate_server(failed, "0.5.3")
      assert active_again.status == :active
      assert active_again.current_image_tag == "0.5.3"

      assert Kura.managed_cache_endpoint_urls(account) == [active_again.url]
    end

    test "an account rename keeps the published endpoint until new DNS and HTTPS are ready" do
      account = AccountsFixtures.organization_fixture().account
      {:ok, server} = Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: "0.5.2"})
      stub(Provisioner, :public_url, fn _, _ -> "http://localhost:4100" end)
      {:ok, server} = Kura.activate_server(server, "0.5.2")
      {:ok, renamed} = Accounts.update_account(account, %{name: "renamed-#{account.id}"})

      stub(Provisioner, :public_url, fn current, _ ->
        assert current.name == renamed.name
        "https://new-name.kura.tuist.dev"
      end)

      stub(DNS, :record_published, fn _ -> {:error, :not_published} end)
      assert {:error, {:public_host_not_resolvable, _, _}} = Kura.activate_server(server, "0.5.2")
      assert Kura.managed_cache_endpoint_urls(renamed) == ["http://localhost:4100"]
      stub(DNS, :record_published, fn _ -> :ok end)
      stub(Req, :get, fn _, _ -> {:error, %Mint.TransportError{reason: :closed}} end)
      assert {:error, {:public_endpoint_not_ready, _, _}} = Kura.activate_server(server, "0.5.2")
      assert Kura.managed_cache_endpoint_urls(renamed) == ["http://localhost:4100"]
      stub(Req, :get, fn _, _ -> {:ok, %Req.Response{status: 200}} end)
      assert {:ok, _} = Kura.activate_server(server, "0.5.2")
      assert Kura.managed_cache_endpoint_urls(renamed) == ["https://new-name.kura.tuist.dev"]
    end

    test "a changed public URL moves what the account resolves, leaving nothing behind" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: "0.5.2"})

      stub(Provisioner, :public_url, fn _account, _server -> "http://localhost:4100" end)
      {:ok, server} = Kura.activate_server(server, "0.5.2")
      assert Kura.managed_cache_endpoint_urls(account) == ["http://localhost:4100"]

      stub(Provisioner, :public_url, fn _account, _server -> "http://localhost:4200" end)
      {:ok, _server} = Kura.activate_server(server, "0.5.2")

      assert Kura.managed_cache_endpoint_urls(account) == ["http://localhost:4200"]
    end

    test "does not touch the account's own configured cache endpoints" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: "0.5.2"})

      # A customer-configured endpoint that happens to share the URL an
      # activation is about to render. It is the customer's row, in the table
      # that exists for it, and no Kura transition writes there.
      {:ok, _} =
        Accounts.create_account_cache_endpoint(account, %{url: "http://localhost:4100", technology: :default})

      stub(Provisioner, :public_url, fn _account, _server -> "http://localhost:4100" end)
      {:ok, server} = Kura.activate_server(server, "0.5.2")

      stub(Provisioner, :public_url, fn _account, _server -> "http://localhost:4200" end)
      {:ok, _server} = Kura.activate_server(server, "0.5.2")

      assert [%{url: "http://localhost:4100"}] = Accounts.list_account_cache_endpoints(account, :default)
    end
  end

  describe "activate_server/2 for private gateway regions" do
    # Private regions are env-gated; expose the real catalog entries so
    # `create_server` accepts them (same pattern as RunnerCacheTest).
    setup do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["eu-west", "ber1-runners"]
      end)

      :ok
    end

    test "activates with the node-published endpoint instead of cluster DNS" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "ber1-runners",
          image_tag: "0.5.2"
        })

      expect(Provisioner, :external_endpoint, fn %Server{id: id} ->
        assert id == server.id
        {:ok, %{url: "http://10.10.0.2:30080", observed_at: DateTime.truncate(DateTime.utc_now(), :second)}}
      end)

      assert {:ok, active} = Kura.activate_server(server, "0.5.2")
      assert active.status == :active
      assert active.url == "http://10.10.0.2:30080"
      # Private servers never mirror into the CLI-facing endpoint
      # table; a developer machine can't reach the PN address.
      assert Accounts.list_account_cache_endpoints(account, :kura) == []
    end

    test "does not activate until the node-port chain is observed" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "ber1-runners",
          image_tag: "0.5.2"
        })

      expect(Provisioner, :external_endpoint, fn %Server{} ->
        {:error, :private_endpoint_not_ready}
      end)

      assert {:error, :private_endpoint_not_ready} = Kura.activate_server(server, "0.5.2")
      assert %Server{status: :provisioning, url: nil} = Repo.get!(Server, server.id)
    end
  end

  describe "refresh_private_server_url/1" do
    setup do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["eu-west", "ber1-runners"]
      end)

      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "ber1-runners",
          image_tag: "0.5.2"
        })

      expect(Provisioner, :external_endpoint, fn %Server{} ->
        {:ok, %{url: "http://10.10.0.2:30080", observed_at: DateTime.truncate(DateTime.utc_now(), :second)}}
      end)

      {:ok, active} = Kura.activate_server(server, "0.5.2")
      %{server: active}
    end

    test "migrates the stored NodePort URL only after the private gateway is ready", %{server: server} do
      expect(Provisioner, :external_endpoint, fn %Server{} -> {:error, :private_endpoint_not_ready} end)
      assert :ok = Kura.refresh_private_server_url(server)
      assert Repo.get!(Server, server.id).url == "http://10.10.0.2:30080"

      url = "https://account-ber1-runners.kura.tuist.dev"

      expect(Provisioner, :external_endpoint, fn %Server{} ->
        {:ok, %{url: url, observed_at: DateTime.truncate(DateTime.utc_now(), :second)}}
      end)

      assert :ok = Kura.refresh_private_server_url(server)
      assert Repo.get!(Server, server.id).url == url
    end

    test "updates the URL when the primary pod moved nodes", %{server: server} do
      expect(Provisioner, :external_endpoint, fn %Server{id: id} ->
        assert id == server.id
        {:ok, %{url: "http://10.10.0.5:30080", observed_at: DateTime.truncate(DateTime.utc_now(), :second)}}
      end)

      assert :ok = Kura.refresh_private_server_url(server)
      assert %Server{url: "http://10.10.0.5:30080"} = Repo.get!(Server, server.id)
    end

    test "keeps the last known URL while the endpoint is unobservable", %{server: server} do
      expect(Provisioner, :external_endpoint, fn %Server{} ->
        {:error, :private_endpoint_not_ready}
      end)

      assert :ok = Kura.refresh_private_server_url(server)
      assert %Server{url: "http://10.10.0.2:30080"} = Repo.get!(Server, server.id)
    end

    test "rereading the same controller observation does not extend endpoint readiness", %{server: server} do
      observed_at = DateTime.add(DateTime.truncate(DateTime.utc_now(), :second), -90)

      expect(Provisioner, :external_endpoint, 2, fn %Server{} ->
        {:ok, %{url: server.url, observed_at: observed_at}}
      end)

      assert :ok = Kura.refresh_private_server_url(server)
      assert Repo.get!(Server, server.id).last_ready_at == observed_at
      assert :ok = Kura.refresh_private_server_url(Repo.get!(Server, server.id))
      assert Repo.get!(Server, server.id).last_ready_at == observed_at
    end

    test "heartbeats last_ready_at without rewriting the URL when the endpoint is unchanged", %{server: server} do
      past = ~U[2020-01-01 00:00:00Z]
      # Re-fetch after backdating so the struct the reconciler passes carries
      # the stale last_ready_at (mirrors a fresh-from-DB load each tick); else
      # the changeset sees no change and skips the heartbeat write.
      backdated = Server |> Repo.get!(server.id) |> Ecto.Changeset.change(last_ready_at: past) |> Repo.update!()

      expect(Provisioner, :external_endpoint, fn %Server{} ->
        {:ok, %{url: "http://10.10.0.2:30080", observed_at: DateTime.truncate(DateTime.utc_now(), :second)}}
      end)

      assert :ok = Kura.refresh_private_server_url(backdated)
      refreshed = Repo.get!(Server, server.id)
      assert refreshed.url == "http://10.10.0.2:30080"
      assert DateTime.after?(refreshed.last_ready_at, past)
    end

    test "stops heartbeating last_ready_at while the endpoint is unobservable", %{server: server} do
      stamp = ~U[2020-01-01 00:00:00Z]
      Server |> Repo.get!(server.id) |> Ecto.Changeset.change(last_ready_at: stamp) |> Repo.update!()

      expect(Provisioner, :external_endpoint, fn %Server{} ->
        {:error, :private_endpoint_not_ready}
      end)

      assert :ok = Kura.refresh_private_server_url(server)
      refreshed = Repo.get!(Server, server.id)
      assert DateTime.compare(refreshed.last_ready_at, stamp) == :eq
    end

    test "is a no-op outside a private gateway region" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # Only a private gateway region carries an endpoint worth refreshing; anywhere
      # else the URL is Service DNS and never moves.
      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "eu-west",
          image_tag: "0.5.2"
        })

      reject(&Provisioner.external_endpoint/1)

      assert :ok = Kura.refresh_private_server_url(%{server | status: :active})
    end

    test "is a no-op for non-active servers", %{server: server} do
      reject(&Provisioner.external_endpoint/1)

      assert :ok = Kura.refresh_private_server_url(%{server | status: :provisioning})
    end
  end

  describe "runner_cache_endpoint_url/2 readiness gating" do
    setup do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["eu-west", "ber1-runners"]
      end)

      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "ber1-runners",
          image_tag: "0.5.2"
        })

      expect(Provisioner, :external_endpoint, fn %Server{} ->
        {:ok, %{url: "http://10.10.0.2:30080", observed_at: DateTime.truncate(DateTime.utc_now(), :second)}}
      end)

      {:ok, active} = Kura.activate_server(server, "0.5.2")

      %{account: account, server: active}
    end

    test "routes to the private endpoint while the readiness heartbeat is fresh", %{
      account: account,
      server: server
    } do
      # activate_server/2 stamps last_ready_at, so a just-activated node serves at once.
      assert Kura.runner_cache_endpoint_url(account, :macos, "ber1") == server.url
    end

    test "falls back to the public cache once the heartbeat goes stale", %{account: account, server: server} do
      stale = ~U[2020-01-01 00:00:00Z]
      Server |> Repo.get!(server.id) |> Ecto.Changeset.change(last_ready_at: stale) |> Repo.update!()

      assert Kura.runner_cache_endpoint_url(account, :macos, "ber1") == nil
    end

    test "falls back when the node was never observed ready", %{account: account, server: server} do
      Server |> Repo.get!(server.id) |> Ecto.Changeset.change(last_ready_at: nil) |> Repo.update!()

      assert Kura.runner_cache_endpoint_url(account, :macos, "ber1") == nil
    end

    # The heartbeat-exempt path for cluster-DNS private servers has no test:
    # every private region is node-port today, so the configuration cannot be
    # built. `private_runner_cache_url/2` keeps the branch because it is what a
    # private region that omits `data_plane` would fall back to.
  end

  describe "runner_cache_endpoint_url/3 site routing" do
    setup do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["eu-west", "ber1-runners"]
      end)

      stub(Provisioner, :external_endpoint, fn %Server{region: region} ->
        {:ok,
         %{url: "https://tuist-#{region}.kura.tuist.dev", observed_at: DateTime.truncate(DateTime.utc_now(), :second)}}
      end)

      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} = Kura.create_server(%{account_id: account.id, region: "ber1-runners", image_tag: "0.5.2"})
      {:ok, _active} = Kura.activate_server(server, "0.5.2")

      %{account: account}
    end

    test "a fleet racked at a site takes that site's cache", %{account: account} do
      assert Kura.runner_cache_endpoint_url(account, :macos, "ber1") == "https://tuist-ber1-runners.kura.tuist.dev"
    end

    test "a fleet at no site never takes a site's cache", %{account: account} do
      assert Kura.runner_cache_endpoint_url(account, :macos) == nil
    end

    test "a fleet at a site without a cache gets none rather than another site's", %{account: account} do
      assert Kura.runner_cache_endpoint_url(account, :macos, "ams1") == nil
      assert Kura.runner_cache_endpoint_url(account, :macos, "larch") == nil
    end

    test "a site without a serving node of its own falls back to another site's through its entrance", %{
      account: account
    } do
      [alder] = Repo.all(from(s in Server, where: s.account_id == ^account.id and s.region == "ber1-runners"))
      via_larch = "https://tuist-ber1-runners-via-larch.kura.tuist.dev"
      fresh = DateTime.to_iso8601(DateTime.truncate(DateTime.utc_now(), :second))
      set_entrances = &(alder |> Repo.reload!() |> Ecto.Changeset.change(&1) |> Repo.update!())

      set_entrances.(gateway_entrances: %{"larch" => %{"url" => via_larch, "observed_at" => fresh}})
      assert Kura.runner_cache_endpoint_url(account, :macos, "larch") == via_larch
      # Alder's own jobs keep alder's own host; an entrance is never handed to
      # the site it belongs to.
      assert Kura.runner_cache_endpoint_url(account, :macos, "ber1") == "https://tuist-ber1-runners.kura.tuist.dev"

      # A stale entrance observation is not handed out: larch's gateway is dark.
      set_entrances.(gateway_entrances: %{"larch" => %{"url" => via_larch, "observed_at" => "2020-01-01T00:00:00Z"}})
      assert Kura.runner_cache_endpoint_url(account, :macos, "larch") == nil

      # Nor is a fresh entrance to a node that itself stopped serving.
      set_entrances.(
        gateway_entrances: %{"larch" => %{"url" => via_larch, "observed_at" => fresh}},
        last_ready_at: ~U[2020-01-01 00:00:00Z]
      )

      assert Kura.runner_cache_endpoint_url(account, :macos, "larch") == nil
    end
  end

  describe "runner_cache_endpoint_url/2 public in-cluster fallback" do
    setup do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)

      stub(Tuist.Environment, :kura_available_region_ids, fn ->
        ["ca-east", "eu-west", "us-east", "us-west", "ber1-runners"]
      end)

      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      %{account: account}
    end

    test "hands linux fleets the in-cluster form of the instance the CLI resolves",
         %{account: account} do
      activate_public_server!(account, "eu-west")

      handle = String.downcase(account.name)

      assert Kura.runner_cache_endpoint_url(account, :linux) ==
               "http://kura-#{handle}-eu-west-1.kura.svc.cluster.local:4000"
    end

    test "prefers the account's eu-west instance among the CLI's candidates", %{account: account} do
      activate_public_server!(account, "us-east")
      activate_public_server!(account, "ca-east")
      server = activate_public_server!(account, "eu-west")

      handle = String.downcase(account.name)
      internal = "http://kura-#{handle}-eu-west-1.kura.svc.cluster.local:4000"

      assert Kura.runner_cache_endpoint_url(account, :linux) == internal
      assert Kura.public_cache_endpoint_url(account, internal) == server.url
      assert Kura.public_cache_endpoint_url(account, "http://unmatched-cache:4000") == nil

      other_account = Accounts.get_account_from_user(AccountsFixtures.user_fixture())
      assert Kura.public_cache_endpoint_url(other_account, internal) == nil
    end

    test "falls back to the account's first instance when it has none in eu-west",
         %{account: account} do
      activate_public_server!(account, "us-west")
      activate_public_server!(account, "us-east")

      handle = String.downcase(account.name)

      # "First" is stable region order: us-east sorts before us-west.
      assert Kura.runner_cache_endpoint_url(account, :linux) ==
               "http://kura-#{handle}-us-east-1.kura.svc.cluster.local:4000"
    end

    test "stages nothing when the account has no Kura endpoints provisioned", %{account: account} do
      assert Kura.runner_cache_endpoint_url(account, :linux) == nil
    end

    test "never stages registered self-hosted endpoints", %{account: account} do
      stub(Accounts, :kura_cache_endpoint_urls, fn _account ->
        ["https://kura.customer.example.com"]
      end)

      # Externally reachable — the CLI's own selection handles them.
      assert Kura.runner_cache_endpoint_url(account, :linux) == nil
    end

    test "excludes mirrored URLs whose server is no longer active", %{account: account} do
      server = activate_public_server!(account, "eu-west")

      Server |> Repo.get!(server.id) |> Ecto.Changeset.change(status: :failed) |> Repo.update!()

      assert Kura.runner_cache_endpoint_url(account, :linux) == nil
    end

    test "keeps a moved server's -m instance name", %{account: account} do
      server = activate_public_server!(account, "eu-west")

      handle = String.downcase(account.name)

      # After a warm-handoff move the Service is named after the -m ref
      # while the mirrored customer URL — what the candidate match keys
      # on — is unchanged.
      Server
      |> Repo.get!(server.id)
      |> Ecto.Changeset.change(provisioner_node_ref: "kura-#{handle}-eu-west-1-m")
      |> Repo.update!()

      assert Kura.runner_cache_endpoint_url(account, :linux) ==
               "http://kura-#{handle}-eu-west-1-m.kura.svc.cluster.local:4000"

      assert Kura.public_cache_endpoint_url(account, "http://kura-#{handle}-eu-west-1-m.kura.svc.cluster.local:4000") ==
               server.url

      assert Kura.public_cache_endpoint_url(account, "http://kura-#{handle}-eu-west-1.kura.svc.cluster.local:4000") == nil
    end

    test "never hands macOS fleets a cluster-DNS URL", %{account: account} do
      activate_public_server!(account, "eu-west")

      assert Kura.runner_cache_endpoint_url(account, :macos) == nil
    end

    test "macOS stays on default resolution when its private node's heartbeat is stale, despite an active public server",
         %{account: account} do
      {:ok, private} =
        Kura.create_server(%{account_id: account.id, region: "ber1-runners", image_tag: "0.5.2"})

      expect(Provisioner, :external_endpoint, fn %Server{} ->
        {:ok, %{url: "http://10.10.0.2:30815", observed_at: DateTime.truncate(DateTime.utc_now(), :second)}}
      end)

      {:ok, active_private} = Kura.activate_server(private, "0.5.2")

      stale = ~U[2020-01-01 00:00:00Z]
      Server |> Repo.get!(active_private.id) |> Ecto.Changeset.change(last_ready_at: stale) |> Repo.update!()

      activate_public_server!(account, "eu-west")

      # The Tart VMs can't resolve cluster Service DNS, so a stale private
      # node must fail macOS over to the public cache (nil), never to the
      # in-cluster fallback URL.
      assert Kura.runner_cache_endpoint_url(account, :macos, "ber1") == nil
    end

    test "prefers a serving private runner-cache node over the public fallback", %{account: account} do
      activate_public_server!(account, "eu-west")

      {:ok, private} =
        Kura.create_server(%{account_id: account.id, region: "ber1-runners", image_tag: "0.5.2"})

      expect(Provisioner, :external_endpoint, fn %Server{} ->
        {:ok, %{url: "http://10.10.0.2:30815", observed_at: DateTime.truncate(DateTime.utc_now(), :second)}}
      end)

      {:ok, active_private} = Kura.activate_server(private, "0.5.2")

      # activate_server/2 stamps last_ready_at, so the node serves at once and
      # wins over the public server's in-cluster URL.
      assert Kura.runner_cache_endpoint_url(account, :macos, "ber1") == active_private.url
    end

    test "requires an active, CLI-visible public server", %{account: account} do
      {:ok, _server} =
        Kura.create_server(%{account_id: account.id, region: "eu-west", image_tag: "0.5.2"})

      assert Kura.runner_cache_endpoint_url(account, :linux) == nil
    end

    test "is nil for accounts without any server", %{account: account} do
      assert Kura.runner_cache_endpoint_url(account, :linux) == nil
    end
  end

  describe "lifecycle transitions against a concurrent destroy" do
    setup do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: "0.5.2"})

      {:ok, server} = Kura.activate_server(server, "0.5.2")

      %{account: account, server: server}
    end

    test "begin_drain/1 refuses a server destroyed since it was read", %{server: server} do
      {:ok, _} = Kura.destroy_server(server)

      assert {:error, :not_drainable} = Kura.begin_drain(server)
      assert Repo.get!(Server, server.id).status == :destroying
    end

    test "a decision from an earlier drain cannot stop or complete a later one", %{server: server} do
      {:ok, first} = Kura.begin_drain(server)
      {:ok, active} = Kura.cancel_drain(first)
      {:ok, second} = Kura.begin_drain(active)

      assert {:error, :not_draining} = Kura.cancel_drain(first)
      assert {:error, :not_archivable} = Kura.archive_server(first)
      assert Repo.reload!(second).status == :drain_pending
      assert {:ok, %{status: :archived}} = Kura.archive_server(second)
    end

    test "a deployment read before begin_drain/1 cancelled it stays cancelled", %{server: server} do
      stale = Repo.get_by!(Deployment, kura_server_id: server.id, status: :pending)

      {:ok, _draining} = Kura.begin_drain(server)
      assert Repo.reload!(stale).status == :cancelled

      assert {:error, _changeset} = Kura.mark_running(stale)
      assert Repo.reload!(stale).status == :cancelled
    end

    test "a deployment read before its server row was deleted cannot reopen and closes as a no-op", %{server: server} do
      stale = Repo.get_by!(Deployment, kura_server_id: server.id, status: :pending)

      Repo.delete!(Repo.get!(Server, server.id))
      refute Repo.reload(stale)

      assert {:error, :not_found} = Kura.mark_running(stale)
      assert {:ok, _} = Kura.mark_succeeded(stale)
      assert {:ok, _} = Kura.mark_failed(stale, "rollout failed")
      assert {:ok, _} = Kura.mark_cancelled(stale, "server destroyed")
      assert {:ok, _} = Kura.mark_superseded(stale, "superseded")
      refute Repo.reload(stale)
    end

    test "cancel_drain/1 refuses a server destroyed since it was read", %{account: account, server: server} do
      {:ok, draining} = Kura.begin_drain(server)
      {:ok, _} = Kura.destroy_server(draining)

      assert {:error, :not_draining} = Kura.cancel_drain(draining)
      assert Repo.get!(Server, server.id).status == :destroying
      assert Accounts.list_account_cache_endpoints(account, :kura) == []
    end

    test "archive_server/1 refuses a server destroyed since it was read", %{server: server} do
      {:ok, draining} = Kura.begin_drain(server)
      {:ok, _} = Kura.destroy_server(draining)

      assert {:error, :not_archivable} = Kura.archive_server(draining)
      assert Repo.get!(Server, server.id).status == :destroying
    end
  end

  describe "destroy_servers_for_account/1" do
    test "tears down and marks destroyed every server, including one still provisioning" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, provisioning} =
        Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: "0.5.2"})

      {:ok, active} =
        %{account_id: account.id, region: "eu-west", provisioner_node_ref: "kura-teardown-eu-west-1"}
        |> Server.create_changeset()
        |> Repo.insert()

      {:ok, active} =
        active
        |> Server.status_changeset(%{status: :active, url: "https://x", current_image_tag: "0.5.2"})
        |> Repo.update()

      test_pid = self()

      expect(Provisioner, :destroy, 2, fn server ->
        send(test_pid, {:destroyed, server.id})
        :ok
      end)

      assert :ok = Kura.destroy_servers_for_account(account.id)

      assert_received {:destroyed, id} when id == provisioning.id
      assert_received {:destroyed, id} when id == active.id
      assert Repo.get!(Server, provisioning.id).status == :destroyed
      assert Repo.get!(Server, active.id).status == :destroyed
    end
  end

  describe "destroy_server/1" do
    test "marks destroying, which stops the account resolving it" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, server} = Kura.activate_server(server, "0.5.2")
      assert server.status == :active
      assert Kura.managed_cache_endpoint_urls(account) == [server.url]

      assert {:ok, server} = Kura.destroy_server(server)
      assert server.status == :destroying
      assert Kura.managed_cache_endpoint_urls(account) == []
    end

    test "leaves the account's own cache endpoint with the same URL alone" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, server} = Kura.activate_server(server, "0.5.2")

      {:ok, default_endpoint} =
        %AccountCacheEndpoint{}
        |> AccountCacheEndpoint.create_changeset(%{
          account_id: account.id,
          technology: :default,
          url: server.url
        })
        |> Repo.insert()

      assert {:ok, _server} = Kura.destroy_server(server)

      assert Kura.managed_cache_endpoint_urls(account) == []
      assert [endpoint] = Accounts.list_account_cache_endpoints(account, :default)
      assert endpoint.id == default_endpoint.id
    end
  end

  describe "retry_server/2" do
    test "flips the failed row back to :provisioning and appends a new deployment" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      mark_initial_deployment_failed(server)
      {:ok, failed} = Kura.fail_server(server)

      assert {:ok, %Server{id: id, status: :provisioning, region: "local-controller"} = retried} =
               Kura.retry_server(failed, "0.5.3")

      assert id == server.id
      assert %Server{status: :provisioning} = Repo.get!(Server, server.id)

      image_tags =
        retried.deployments
        |> Enum.map(& &1.image_tag)
        |> Enum.sort()

      assert image_tags == ["0.5.2", "0.5.3"]
    end

    test "broadcasts :updated for the retried row" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      :ok = Kura.subscribe_to_account(account.id)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      assert_receive {:kura_server, :created, _}

      mark_initial_deployment_failed(server)
      {:ok, failed} = Kura.fail_server(server)
      {:ok, _retried} = Kura.retry_server(failed, "0.5.3")

      assert_receive {:kura_server, :updated, %{id: id, status: :provisioning}}
      assert id == server.id
    end

    test "rechecks the locked server before appending a retry deployment" do
      account = Accounts.get_account_from_user(AccountsFixtures.user_fixture())

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      mark_initial_deployment_failed(server)
      {:ok, failed} = Kura.fail_server(server)

      assert {:ok, _retried} = Kura.retry_server(failed, "0.5.3")
      assert {:error, :not_retryable} = Kura.retry_server(failed, "0.5.3")

      assert Repo.aggregate(
               from(d in Deployment,
                 where: d.kura_server_id == ^server.id and d.status in [:pending, :running]
               ),
               :count
             ) == 1
    end

    test "refuses to retry a previously-active server" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      {:ok, server} = Kura.activate_server(server, "0.5.2")
      {:ok, server} = Kura.fail_server(server)

      assert {:error, :not_retryable} = Kura.retry_server(server, "0.5.3")
      assert %Server{status: :failed, current_image_tag: "0.5.2"} = Repo.get!(Server, server.id)
    end

    test "refuses to retry a server that's not in :failed state" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      assert {:error, :not_retryable} = Kura.retry_server(server, "0.5.3")
    end
  end

  describe "subscribe_to_account/1" do
    test "broadcasts created/updated/destroyed events to the account topic" do
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      :ok = Kura.subscribe_to_account(account.id)

      {:ok, server} =
        Kura.create_server(%{
          account_id: account.id,
          region: "local-controller",
          image_tag: "0.5.2"
        })

      assert_receive {:kura_server, :created, %{id: id1}}
      assert id1 == server.id

      {:ok, _} = Kura.activate_server(server, "0.5.2")
      assert_receive {:kura_server, :updated, _}

      {:ok, _} = Kura.destroy_server(server)
      assert_receive {:kura_server, :updated, %{status: :destroying}}
    end
  end

  # A public server as `activate_server/2` leaves it: active, public
  # `url`, and the URL mirrored into `account_cache_endpoints`. The
  # fallback intersects mirror and active servers, so tests need both.
  defp mark_initial_deployment_succeeded(server) do
    deployment = Repo.get_by!(Deployment, kura_server_id: server.id)
    {:ok, deployment} = Kura.mark_running(deployment)
    {:ok, _deployment} = Kura.mark_succeeded(deployment)
  end

  defp mark_initial_deployment_failed(server) do
    deployment = Repo.get_by!(Deployment, kura_server_id: server.id)
    {:ok, deployment} = Kura.mark_running(deployment)
    {:ok, _deployment} = Kura.mark_failed(deployment, "apply failed")
  end

  defp activate_public_server!(account, region) do
    handle = String.downcase(account.name)
    url = "https://#{handle}-#{region}-1.kura.tuist.dev"

    {:ok, server} = Kura.create_server(%{account_id: account.id, region: region, image_tag: "0.5.2"})

    server =
      Server
      |> Repo.get!(server.id)
      |> Ecto.Changeset.change(status: :active, url: url, current_image_tag: "0.5.2")
      |> Repo.update!()

    server
  end

  describe "managed_cache_endpoint_urls/2" do
    test "offers an account its active public instances and nothing else" do
      account = Accounts.get_account_from_user(AccountsFixtures.user_fixture())
      server = activate_public_server!(account, "local-controller")

      assert Kura.managed_cache_endpoint_urls(account) == [server.url]

      # Every state that takes an instance out of service takes it out of
      # resolution, because resolution reads the status rather than a copy of
      # the URL kept somewhere else.
      {:ok, _} = Kura.begin_drain(Repo.reload!(server))
      assert Kura.managed_cache_endpoint_urls(account) == []

      {:ok, _} = Kura.cancel_drain(Repo.reload!(server))
      assert Kura.managed_cache_endpoint_urls(account) == [server.url]

      {:ok, _} = Kura.destroy_server(Repo.reload!(server))
      assert Kura.managed_cache_endpoint_urls(account) == []
    end

    test "keeps offering an active instance whose region the catalog no longer names" do
      # A deploy that renames a region rolls pods one at a time, so for its
      # length the rows name a region the old code has never heard of. The
      # instance is still serving; only the regions known to be private are
      # excluded, because a private URL is the one thing the CLI cannot use.
      account = Accounts.get_account_from_user(AccountsFixtures.user_fixture())
      url = "https://#{account.name}-atlantis-1.kura.tuist.dev"

      Repo.insert!(%Server{
        account_id: account.id,
        region: "atlantis",
        status: :active,
        url: url,
        current_image_tag: "0.5.2",
        provisioner_node_ref: "kura-#{account.name}-atlantis-1"
      })

      assert Kura.managed_cache_endpoint_urls(account) == [url]
    end

    test "excludes private regions, which the CLI cannot reach" do
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["ber1-runners"] end)

      account = Accounts.get_account_from_user(AccountsFixtures.user_fixture())

      Repo.insert!(%Server{
        account_id: account.id,
        region: "ber1-runners",
        status: :active,
        url: "http://kura-runner.kura.svc.cluster.local:4000",
        current_image_tag: "0.5.2",
        provisioner_node_ref: "kura-runner"
      })

      assert Kura.managed_cache_endpoint_urls(account) == []
    end

    test "puts the region nearest the caller first for a multi-region account" do
      account = placed_account()
      primary = placed_instance(account, "eu-west", :active)
      secondary = placed_instance(account, "us-east", :active)
      {:ok, _row} = PlacerRegions.put_primary(account, "eu-west")
      {:ok, _row} = PlacerRegions.put_secondary(account, "us-east")

      assert [first | _] = Kura.managed_cache_endpoint_urls(account, "FR")
      assert first == primary.url

      assert [first | _] = Kura.managed_cache_endpoint_urls(account, "US-VA")
      assert first == secondary.url
    end

    test "returns nothing for an account with no instances" do
      assert Kura.managed_cache_endpoint_urls(placed_account(), "FR") == []
    end
  end

  describe "unroutable_instance_counts/1" do
    test "counts instances that exist but cannot be resolved" do
      account = Accounts.get_account_from_user(AccountsFixtures.user_fixture())
      server = activate_public_server!(account, "local-controller")

      assert Kura.unroutable_instance_counts(["local-controller"]) == %{}

      {:ok, _} = Kura.fail_server(server)

      assert Kura.unroutable_instance_counts(["local-controller"]) == %{"local-controller" => 1}
      assert Kura.unroutable_instance_counts([]) == %{}
    end

    test "does not count an instance the lifecycle took out of service on purpose" do
      account = Accounts.get_account_from_user(AccountsFixtures.user_fixture())
      server = activate_public_server!(account, "local-controller")

      {:ok, _} = Kura.begin_drain(server)

      assert Kura.unroutable_instance_counts(["local-controller"]) == %{}
    end
  end

  defp placed_account do
    user = AccountsFixtures.user_fixture()
    Accounts.get_account_from_user(user)
  end

  defp placed_instance(account, region, status) do
    Repo.insert!(%Server{
      account_id: account.id,
      region: region,
      status: status,
      url: "https://#{account.name}-#{region}-1.kura.tuist.dev",
      current_image_tag: "0.5.2",
      provisioner_node_ref: "kura-#{account.id}-#{region}"
    })
  end
end
