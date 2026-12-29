defmodule Tuist.Kura.PlacementProposalsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Mimic

  alias Tuist.Accounts
  alias Tuist.KeyValueStore
  alias Tuist.Kubernetes.Client
  alias Tuist.Kura
  alias Tuist.Kura.AccountPolicies
  alias Tuist.Kura.OriginRollup
  alias Tuist.Kura.PlacementProposal
  alias Tuist.Kura.PlacementProposals
  alias Tuist.Kura.PlacerRegion
  alias Tuist.Kura.PlacerRegions
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Server
  alias Tuist.Kura.StorageRollup
  alias Tuist.Repo
  alias Tuist.Runners.WorkflowJob
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures

  setup :set_mimic_from_context

  @today Date.utc_today()

  setup do
    stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
    stub(Tuist.Environment, :dev?, fn -> false end)
    stub(Tuist.Environment, :test?, fn -> false end)
    stub(Tuist.Environment, :kura_available_region_ids, fn -> ["us-east", "us-west", "eu-west"] end)

    :ok
  end

  describe "sweep/1" do
    test "opens a relocation when traffic has durably moved" do
      account = paid_account()
      insert_server!(account, "us-east", held_for_days: 60)
      seed_hits_moved_to_paris(account)

      assert {:ok, %{evaluated: 1, open: 1}} = PlacementProposals.sweep(@today)

      assert %PlacementProposal{kind: :relocate, from_region: "us-east", to_region: "eu-west", status: :open} =
               PlacementProposals.open_proposal_for(account)
    end

    test "corrects a first placement on a week of evidence rather than waiting a month" do
      # First placement is a guess: the region is chosen the moment a build
      # first asks, from whatever origin history exists then. Waiting for the
      # relocation rung would leave that guess standing for a quarter.
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 7, 20)

      assert {:ok, %{evaluated: 1, open: 1}} = PlacementProposals.sweep(@today)

      assert %PlacementProposal{kind: :correct, from_region: "us-east", to_region: "eu-west", status: :open} =
               PlacementProposals.open_proposal_for(account)
    end

    test "leaves a settled placement to the slower rung" do
      # Past the correction window the account has a cache worth keeping, so
      # the decision belongs to the relocation rung instead — which reaches the
      # same answer, against its own floors and its own once-a-quarter budget.
      account = paid_account()
      insert_server!(account, "us-east", held_for_days: 30)
      seed_hits_moved_to_paris(account)

      assert {:ok, %{evaluated: 1, open: 1}} = PlacementProposals.sweep(@today)

      assert %PlacementProposal{kind: :relocate, from_region: "us-east", to_region: "eu-west", status: :open} =
               PlacementProposals.open_proposal_for(account)
    end

    test "corrects a guess once and never again" do
      # Applying records a placement row, which makes the primary decided; the
      # rung only ever replaces a region nothing chose.
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 7, 20)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      proposal = PlacementProposals.open_proposal_for(account)
      assert {:ok, %{kind: :correct}} = Kura.apply_placement_proposal(proposal, "operator@tuist.dev")
      assert PlacerRegions.primary_region(account) == "eu-west"
      assert PlacerRegions.retiring_regions(account) == ["us-east"]

      # Traffic swings back; the guess has already been replaced by a decision,
      # so this is a relocation to be judged on a month, not another correction.
      seed_runs(account, "US-VA", 7, 40)

      assert {:ok, %{open: 0}} = PlacementProposals.sweep(@today)
    end

    test "a correction does not spend the quarterly relocation budget" do
      # Replacing a guess is the system arriving at an answer rather than
      # changing its mind, so it must not use up the one move a quarter that a
      # genuine relocation gets.
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 7, 20)
      {:ok, _summary} = PlacementProposals.sweep(@today)
      {:ok, _applied} = Kura.apply_placement_proposal(PlacementProposals.open_proposal_for(account), "op@tuist.dev")

      assert [] =
               PlacementProposal
               |> Repo.all()
               |> Enum.filter(&(&1.kind == :relocate and &1.status == :applied))
    end

    test "corrects a first placement that spilled for room once the preferred region has it" do
      # The spill row holds the account against a room reading that moves, but
      # it is a guess like any first placement, so the fast rung still applies.
      account = paid_account()
      insert_server!(account, "us-west")
      spill!(account, "us-west", preferred: "us-east")
      seed_runs(account, "US-VA", 7, 20)
      room(%{"us-east" => true, "us-west" => true})

      assert {:ok, %{evaluated: 1, open: 1}} = PlacementProposals.sweep(@today)

      assert %PlacementProposal{kind: :correct, from_region: "us-west", to_region: "us-east", status: :open} =
               PlacementProposals.open_proposal_for(account)
    end

    test "corrects a first placement seeded where the project was created" do
      # Where a project was created is not necessarily where its builds run, so
      # the seed's row is a guess like any first placement and the fast rung
      # still applies.
      account = paid_account()
      insert_server!(account, "us-west")
      seeded_at_creation!(account, "us-west")
      seed_runs(account, "US-VA", 7, 20)
      room(%{"us-east" => true, "us-west" => true})

      assert {:ok, %{evaluated: 1, open: 1}} = PlacementProposals.sweep(@today)

      assert %PlacementProposal{kind: :correct, from_region: "us-west", to_region: "us-east", status: :open} =
               PlacementProposals.open_proposal_for(account)
    end

    test "proposes nothing into a region that has no room" do
      # The traffic still points at the preferred region, but the scheduler
      # could not place an instance there; it maps onto the region the account
      # already serves until the preferred one has room again.
      account = paid_account()
      insert_server!(account, "us-west")
      spill!(account, "us-west", preferred: "us-east")
      seed_runs(account, "US-VA", 7, 20)
      room(%{"us-east" => false, "us-west" => true})

      assert {:ok, %{evaluated: 1, open: 0}} = PlacementProposals.sweep(@today)
      assert PlacementProposals.open_proposal_for(account) == nil
    end

    test "keeps mapping traffic onto a region the account already serves, however full" do
      # Full means no room for a newcomer. The instance already there needs
      # none, and dropping the region from the map would read the account's
      # own traffic as a reason to move it out.
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "US-VA", 7, 20)
      room(%{"us-east" => false, "us-west" => true})

      assert {:ok, %{evaluated: 1, open: 0}} = PlacementProposals.sweep(@today)
      assert PlacementProposals.open_proposal_for(account) == nil
    end

    test "opens nothing for an account whose traffic is where it already is" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "US-VA", 30, 20)

      assert {:ok, %{evaluated: 1, open: 0}} = PlacementProposals.sweep(@today)
      assert PlacementProposals.open_proposal_for(account) == nil
    end

    test "leaves an account an operator pinned entirely alone" do
      # The pin is this feature's per-account rollback, so it has to mean the
      # placer stops looking rather than that its proposals stop being applied.
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)

      {:ok, _assignment} =
        AccountPolicies.assign_service_region(account, "us-east", AccountsFixtures.user_fixture(), "Pinned")

      assert {:ok, %{evaluated: 0, open: 0}} = PlacementProposals.sweep(@today)
      assert PlacementProposals.open_proposal_for(account) == nil
    end

    test "leaves an account whose primary is a region the catalog does not name alone" do
      # The rows can name a region this code has never heard of for the length
      # of a deploy that renames one. An account is only looked at through an
      # instance in a region that is known, so it takes a second region to get
      # here at all, and that is the account a drain could actually proceed on.
      # Read as a misplacement, the unknown primary would be moved off an
      # instance that is serving it.
      account = paid_account()

      Repo.insert!(%Server{
        account_id: account.id,
        region: "atlantis",
        status: :active,
        url: "https://#{account.name}-atlantis-1.kura.tuist.dev",
        current_image_tag: "0.5.2",
        provisioner_node_ref: "kura-#{account.name}-atlantis-1"
      })

      insert_server!(account, "us-east")
      {:ok, _primary} = PlacerRegions.put_primary(account, "atlantis")
      seed_runs(account, "FR", 30, 20)

      assert {:ok, %{evaluated: 1, open: 0}} = PlacementProposals.sweep(@today)
      assert PlacementProposals.open_proposal_for(account) == nil
    end

    test "leaves an account whose live instance is in a region the catalog does not name alone, without placement rows" do
      # Without placement rows the sweep reads the live instances, and a live
      # region the catalog does not name has to count there too, or the account
      # is placed as if it held only its known region.
      account = paid_account()

      Repo.insert!(%Server{
        account_id: account.id,
        region: "atlantis",
        status: :active,
        url: "https://#{account.name}-atlantis-1.kura.tuist.dev",
        current_image_tag: "0.5.2",
        provisioner_node_ref: "kura-#{account.name}-atlantis-1"
      })

      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)

      assert {:ok, %{evaluated: 1, open: 0}} = PlacementProposals.sweep(@today)
      assert PlacementProposals.open_proposal_for(account) == nil
    end

    test "refreshes the evidence on an unchanged recommendation rather than churning rows" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)

      {:ok, _first} = PlacementProposals.sweep(@today)
      opened = PlacementProposals.open_proposal_for(account)

      {:ok, _second} = PlacementProposals.sweep(@today)
      still_open = PlacementProposals.open_proposal_for(account)

      assert still_open.id == opened.id
      assert Repo.aggregate(PlacementProposal, :count) == 1
    end

    test "supersedes an open proposal the evidence no longer supports" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)

      {:ok, _first} = PlacementProposals.sweep(@today)
      opened = PlacementProposals.open_proposal_for(account)

      Repo.delete_all(OriginRollup)
      seed_runs(account, "US-VA", 30, 20)

      {:ok, _second} = PlacementProposals.sweep(@today)

      assert PlacementProposals.open_proposal_for(account) == nil
      assert Repo.get(PlacementProposal, opened.id).status == :superseded
      assert Repo.get(PlacementProposal, opened.id).resolved_by == "sweep"
    end

    test "keeps at most one open proposal per account" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)

      {:ok, _first} = PlacementProposals.sweep(@today)

      Repo.delete_all(OriginRollup)
      seed_runs(account, "US-OR", 30, 20)

      {:ok, _second} = PlacementProposals.sweep(@today)

      assert Repo.aggregate(from(p in PlacementProposal, where: p.status == :open), :count) == 1
    end

    test "moves the primary to the held region serving the hits for an account reading them" do
      account = paid_account()
      insert_server!(account, "us-east", held_for_days: 60)
      insert_server!(account, "us-west", held_for_days: 60)
      seed_rollups(account, "us-east", 28, 100)
      seed_rollups(account, "us-west", 28, 30_000)
      FunWithFlags.enable(:kura_placement_served_signal, for_actor: account)

      assert {:ok, %{evaluated: 1, open: 1}} = PlacementProposals.sweep(@today)

      assert %PlacementProposal{kind: :relocate, from_region: "us-east", to_region: "us-west", evidence: evidence} =
               PlacementProposals.open_proposal_for(account)

      assert evidence["signal"] == "majority_of_hits_moved"
    end

    test "opens a region from the origins of the hits for an account reading them" do
      account = paid_account()
      insert_server!(account, "us-east", held_for_days: 60)
      seed_rollups(account, "us-east", 28, 20_000)
      seed_origin_hits(account, "US-VA", 14, 15_000)
      seed_origin_hits(account, "FR", 14, 5_000)
      FunWithFlags.enable(:kura_placement_served_signal, for_actor: account)

      assert {:ok, %{evaluated: 1, open: 1}} = PlacementProposals.sweep(@today)

      assert %PlacementProposal{kind: :expand, to_region: "eu-west", evidence: evidence} =
               PlacementProposals.open_proposal_for(account)

      assert evidence["signal"] == "projected_hits"
      assert is_integer(evidence["projected_gib"]) and evidence["projected_gib"] > 0
    end

    test "reads no hits for an account outside the rollout" do
      account = paid_account()
      insert_server!(account, "us-east", held_for_days: 60)
      insert_server!(account, "us-west", held_for_days: 60)
      seed_rollups(account, "us-east", 28, 100)
      seed_rollups(account, "us-west", 28, 30_000)

      assert {:ok, %{evaluated: 1, open: 0}} = PlacementProposals.sweep(@today)
    end

    test "does not reopen a region the account gave up on what it served" do
      account = paid_account()
      insert_server!(account, "us-east", held_for_days: 60)
      seed_rollups(account, "us-east", 28, 20_000)
      seed_origin_hits(account, "US-VA", 14, 15_000)
      seed_origin_hits(account, "FR", 14, 5_000)
      FunWithFlags.enable(:kura_placement_served_signal, for_actor: account)

      Repo.insert!(%PlacementProposal{
        account_id: account.id,
        kind: :retire,
        from_region: "eu-west",
        evidence: %{"signal" => "hits_below_floor"},
        status: :applied,
        resolved_by: "automatic",
        resolved_at: DateTime.truncate(DateTime.add(DateTime.utc_now(), -10 * 86_400, :second), :second)
      })

      assert {:ok, %{evaluated: 1, open: 0}} = PlacementProposals.sweep(@today)
    end

    test "places an account running Linux CI beside the runners" do
      account = paid_account()
      insert_server!(account, "us-east", held_for_days: 60)
      insert_linux_job!(account)

      assert {:ok, %{open: 1}} = PlacementProposals.sweep(@today)

      assert %PlacementProposal{kind: :expand, to_region: "eu-west", evidence: %{"signal" => "linux_compute"}} =
               PlacementProposals.open_proposal_for(account)
    end

    test "places an account running remote actions beside its workers" do
      account = paid_account()
      insert_server!(account, "us-east", held_for_days: 60)

      Tuist.IngestRepo.insert_all(Tuist.RemoteExecution.UsageEvent, [
        %{
          id: UUIDv7.generate(),
          account_id: account.id,
          project_id: 1,
          sandbox_id: UUIDv7.generate(),
          mode: "scheduled",
          vcpus: 2,
          memory_mb: 4096,
          duration_ms: 1_000,
          inserted_at: @today |> Date.add(-3) |> NaiveDateTime.new!(~T[12:00:00.000000])
        }
      ])

      assert {:ok, _summary} = PlacementProposals.sweep(@today)

      assert %PlacementProposal{kind: :expand, to_region: "eu-west"} = PlacementProposals.open_proposal_for(account)
    end

    test "places an account beside the Linux compute when it first asks for remote execution" do
      account = paid_account()
      other = paid_account()
      insert_server!(account, "us-east", held_for_days: 60)
      insert_server!(other, "us-east", held_for_days: 60)

      assert %PlacementProposal{kind: :expand, to_region: "eu-west", evidence: %{"signal" => "linux_compute"}} =
               PlacementProposals.sweep_compute_account(account.id, @today)

      assert PlacementProposals.open_proposal_for(other) == nil
    end

    test "keeps a US-resident account out of Europe when it asks for remote execution" do
      account = paid_account()
      {:ok, account} = account |> Ecto.Changeset.change(region: :usa) |> Repo.update()
      insert_server!(account, "us-east", held_for_days: 60)

      assert PlacementProposals.sweep_compute_account(account.id, @today) == nil
    end

    test "keeps a US-resident account running Linux CI out of Europe" do
      account = paid_account()
      {:ok, account} = account |> Ecto.Changeset.change(region: :usa) |> Repo.update()
      insert_server!(account, "us-east", held_for_days: 60)
      insert_linux_job!(account)

      assert {:ok, _summary} = PlacementProposals.sweep(@today)

      assert PlacementProposals.open_proposal_for(account) == nil
    end

    test "reads an account the backfill never reached from its live instances" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)

      assert PlacerRegions.serving_regions(account) == []

      assert {:ok, %{open: 1}} = PlacementProposals.sweep(@today)
      assert %PlacementProposal{from_region: "us-east"} = PlacementProposals.open_proposal_for(account)
    end
  end

  describe "apply_placement_proposal/2" do
    test "relocating writes the destination as primary and keeps a source that still serves" do
      # A quarter of the hits still come from near us-east, which a Pro account
      # keeps as a secondary; giving the source up is the unit tests' business.
      account = paid_account()
      insert_server!(account, "us-east", held_for_days: 60)
      seed_hits_moved_to_paris(account)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      proposal = PlacementProposals.open_proposal_for(account)

      assert {:ok, %{kind: :relocate, to_region: "eu-west"}} =
               Kura.apply_placement_proposal(proposal, "operator@tuist.dev")

      assert PlacerRegions.primary_region(account) == "eu-west"
      assert PlacerRegions.retiring_regions(account) == []
      assert account |> PlacerRegions.serving_regions() |> Enum.sort() == ["eu-west", "us-east"]
      assert Repo.get(PlacementProposal, proposal.id).status == :applied
      assert Repo.get(PlacementProposal, proposal.id).resolved_by == "operator@tuist.dev"
    end

    test "the destination becomes the account's service region" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      {:ok, _outcome} =
        account |> PlacementProposals.open_proposal_for() |> Kura.apply_placement_proposal("operator@tuist.dev")

      assert {:ok, %{service_region: "eu-west"}} = AccountPolicies.resolve(account)
    end

    test "a retiring region is not one the account should be running in" do
      # It still serves until its drain starts, but nothing may provision it or
      # hold its demand clock warm, or the lifecycle would rebuild what the
      # retirement is removing.
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      {:ok, _outcome} =
        account |> PlacementProposals.open_proposal_for() |> Kura.apply_placement_proposal("operator@tuist.dev")

      assert AccountPolicies.serving_regions(account) == ["eu-west"]
      assert account |> PlacerRegions.claimed_regions() |> Enum.sort() == ["eu-west", "us-east"]
    end

    test "expanding adds a secondary and keeps the primary" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_second_site_in_paris(account)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      proposal = PlacementProposals.open_proposal_for(account)
      assert proposal.kind == :expand

      assert {:ok, %{kind: :expand, to_region: "eu-west"}} =
               Kura.apply_placement_proposal(proposal, "operator@tuist.dev")

      assert PlacerRegions.primary_region(account) == "us-east"
      assert account |> AccountPolicies.serving_regions() |> Enum.sort() == ["eu-west", "us-east"]
    end

    test "does not propose giving up the region it just expanded into" do
      # End to end on the flapping guard: the fortnight of traffic that opens a
      # region is less than the retirement window's worth, so without the age
      # gate the very next sweep would propose closing it again.
      account = paid_account()
      insert_server!(account, "us-east")
      seed_second_site_in_paris(account)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      {:ok, _outcome} =
        account |> PlacementProposals.open_proposal_for() |> Kura.apply_placement_proposal("operator@tuist.dev")

      assert account |> PlacerRegions.serving_regions() |> Enum.sort() == ["eu-west", "us-east"]

      {:ok, _second} = PlacementProposals.sweep(@today)

      assert PlacementProposals.open_proposal_for(account) == nil
    end

    test "refuses a proposal whose premises have changed" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      proposal = PlacementProposals.open_proposal_for(account)

      # Somebody else moved the account first.
      {:ok, _row} = PlacerRegions.put_primary(account, "us-west")

      assert Kura.apply_placement_proposal(proposal, "operator@tuist.dev") == {:error, :stale_proposal}
      assert Repo.get(PlacementProposal, proposal.id).status == :superseded
      assert Repo.get(PlacementProposal, proposal.id).resolved_by == "stale_on_apply"
      assert PlacerRegions.primary_region(account) == "us-west"
    end

    test "refuses a proposal into a region that filled up since it was opened" do
      account = paid_account()
      insert_server!(account, "us-west")
      spill!(account, "us-west", preferred: "us-east")
      seed_runs(account, "US-VA", 7, 20)
      room(%{"us-east" => true, "us-west" => true})
      {:ok, _summary} = PlacementProposals.sweep(@today)
      proposal = PlacementProposals.open_proposal_for(account)

      room(%{"us-east" => false, "us-west" => true})

      assert Kura.apply_placement_proposal(proposal, "operator@tuist.dev") == {:error, :stale_proposal}

      assert %PlacementProposal{status: :superseded, resolved_by: "stale_on_apply"} =
               Repo.get!(PlacementProposal, proposal.id)

      assert PlacerRegions.primary_region(account) == "us-west"
    end

    test "refuses a proposal that is no longer open" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      proposal = PlacementProposals.open_proposal_for(account)
      {:ok, _dismissed} = PlacementProposals.dismiss(proposal, "operator@tuist.dev")

      assert Kura.apply_placement_proposal(proposal, "someone.else@tuist.dev") == {:error, :stale_proposal}
      assert PlacerRegions.primary_region(account) == nil
    end

    test "materialises the account's current placement before changing it" do
      # Without this, applying a relocation to an account the backfill never
      # reached would write the destination and leave the source with no row to
      # retire, stranding it.
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      assert Repo.aggregate(PlacerRegion, :count) == 0

      {:ok, _outcome} =
        account |> PlacementProposals.open_proposal_for() |> Kura.apply_placement_proposal("operator@tuist.dev")

      assert Repo.aggregate(PlacerRegion, :count) == 2
    end
  end

  describe "the automatic budget" do
    test "counts only what the sweep applied on its own" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      {:ok, _outcome} =
        account |> PlacementProposals.open_proposal_for() |> Kura.apply_placement_proposal("operator@tuist.dev")

      since = DateTime.add(DateTime.utc_now(), -3600, :second)

      assert PlacementProposals.automatic_applies_since(since) == %{correct: 0, relocate: 0, expand: 0, retire: 0}
    end

    test "counts an automatic apply" do
      account = paid_account()
      insert_server!(account, "us-east")
      seed_runs(account, "FR", 30, 20)
      {:ok, _summary} = PlacementProposals.sweep(@today)

      {:ok, _outcome} =
        account |> PlacementProposals.open_proposal_for() |> Kura.apply_placement_proposal("automatic")

      since = DateTime.add(DateTime.utc_now(), -3600, :second)

      assert PlacementProposals.automatic_applies_since(since) == %{correct: 1, relocate: 0, expand: 0, retire: 0}
    end
  end

  test "dismiss/2 closes an open proposal and refuses a closed one" do
    account = paid_account()
    insert_server!(account, "us-east")
    seed_runs(account, "FR", 30, 20)
    {:ok, _summary} = PlacementProposals.sweep(@today)

    proposal = PlacementProposals.open_proposal_for(account)

    assert {:ok, %PlacementProposal{status: :dismissed}} = PlacementProposals.dismiss(proposal, "operator@tuist.dev")
    assert PlacementProposals.dismiss(proposal, "operator@tuist.dev") == {:error, :not_open}
  end

  defp insert_linux_job!(account) do
    Repo.insert!(%WorkflowJob{
      workflow_job_id: System.unique_integer([:positive]),
      account_id: account.id,
      status: "completed",
      platform: "linux",
      fleet_name: "tuist-tuist-runner-pool-linux-4vcpu-16gb",
      enqueued_at: DateTime.utc_now(),
      claimed_at: DateTime.utc_now()
    })
  end

  defp paid_account do
    user = AccountsFixtures.user_fixture()
    account = Accounts.get_account_from_user(user)
    BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)

    account
  end

  defp insert_server!(account, region, opts \\ []) do
    {:ok, server} =
      %Server{}
      |> Server.create_changeset(%{
        account_id: account.id,
        region: region,
        provisioner_node_ref: "kura-#{account.name}-#{region}"
      })
      |> Repo.insert()

    # How long the account has been served here is what separates correcting a
    # first placement from relocating a settled one, and it is read from the
    # row's age. A test seeding a month of traffic has to age the placement to
    # match, or it describes an account that was never served while it ran.
    case Keyword.get(opts, :held_for_days) do
      nil ->
        server

      days ->
        inserted_at = DateTime.add(DateTime.utc_now(), -days * 24 * 3600, :second)

        server
        |> Ecto.Changeset.change(inserted_at: inserted_at)
        |> Repo.update!()
    end
  end

  defp spill!(account, region, preferred: preferred) do
    {:ok, _row} =
      PlacerRegions.put_primary(account, region, %{
        "signal" => PlacerRegion.capacity_spill_signal(),
        "preferred_region" => preferred,
        "plan" => "pro"
      })

    account
  end

  defp seeded_at_creation!(account, region) do
    {:ok, _row} = PlacerRegions.put_primary(account, region, %{"signal" => PlacerRegion.creation_origin_signal()})

    account
  end

  # Room is read from a region's nodes and what is scheduled on them, so a
  # region here is one box named after it: a full one carries a pod holding its
  # whole disk, a roomy one carries nothing, and a region left out cannot be
  # read, which the placer treats as room.
  defp room(rooms) do
    stub(KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)

    stub(Client, :list_nodes, fn selector, _opts ->
      region = Enum.find(Regions.all(), &(Regions.node_label_selector(&1) == selector))

      if region && Map.has_key?(rooms, region.id) do
        {:ok, %{"items" => [box(region.id)]}}
      else
        {:error, :unavailable}
      end
    end)

    stub(Client, :list_persistent_volumes, fn _opts -> {:ok, []} end)

    stub(Client, :list_pods_on_node, fn name, _opts ->
      if Map.fetch!(rooms, name), do: {:ok, []}, else: {:ok, [pod_holding_disk("800Gi")]}
    end)
  end

  defp box(name) do
    %{
      "metadata" => %{"name" => name},
      "status" => %{
        "conditions" => [%{"type" => "Ready", "status" => "True"}],
        "allocatable" => %{
          "cpu" => "32",
          "memory" => "128Gi",
          "ephemeral-storage" => "800Gi",
          "tuist.dev/memory-ceiling-mib" => "262144",
          "tuist.dev/egress-mbps" => "1500",
          "pods" => "110"
        }
      }
    }
  end

  defp pod_holding_disk(disk) do
    %{
      "status" => %{"phase" => "Running"},
      "spec" => %{"containers" => [%{"resources" => %{"requests" => %{"ephemeral-storage" => disk}}}]}
    }
  end

  # us-east, the only region the account holds, serves every hit, and three in
  # four of them come from Paris.
  defp seed_hits_moved_to_paris(account) do
    FunWithFlags.enable(:kura_placement_served_signal, for_actor: account)
    seed_rollups(account, "us-east", 28, 20_000)
    seed_origin_hits(account, "FR", 14, 15_000)
    seed_origin_hits(account, "US-VA", 14, 5_000)
  end

  # A quarter of the hits us-east serves come from Paris.
  defp seed_second_site_in_paris(account) do
    FunWithFlags.enable(:kura_placement_served_signal, for_actor: account)
    seed_rollups(account, "us-east", 28, 20_000)
    seed_origin_hits(account, "US-VA", 14, 15_000)
    seed_origin_hits(account, "FR", 14, 5_000)
  end

  defp seed_runs(account, origin, days, runs_per_day) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    rows =
      for offset <- 0..(days - 1) do
        %{
          account_id: account.id,
          origin: origin,
          date: Date.add(@today, -offset),
          run_count: runs_per_day,
          demand_count: 0,
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all(OriginRollup, rows)
  end

  defp seed_origin_hits(account, origin, days, hits_per_day) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    rows =
      for offset <- 0..(days - 1) do
        %{
          account_id: account.id,
          origin: origin,
          date: Date.add(@today, -offset),
          run_count: 0,
          demand_count: 0,
          hit_count: hits_per_day,
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all(OriginRollup, rows)
  end

  defp seed_rollups(account, region, days, hits_per_day) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    rows =
      for offset <- 0..(days - 1) do
        %{
          account_id: account.id,
          region: region,
          date: Date.add(@today, -offset),
          snapshot_count: 1,
          hit_count: hits_per_day,
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all(StorageRollup, rows)
  end
end
