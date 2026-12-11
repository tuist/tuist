defmodule TuistOps.JIT.Workers.RevertWorkerTest do
  @moduledoc """
  RevertWorker is the freshness backstop: at TTL it flips the
  Elevation row to `reverted` so the policy endpoint stops
  returning the env-write group. The policy endpoint ALSO filters
  by `expires_at > now`, so a missed run can't keep an expired
  elevation alive — but the row-flip is what closes the Slack
  card and what shows up in audit queries.

  These tests pin the contract: row transitions correctly, the
  worker is idempotent on replay, and missing rows degrade
  gracefully (don't infinite-retry).
  """

  use TuistOps.DataCase, async: true
  use Mimic

  alias TuistOps.Repo
  alias TuistOps.GitHub.OrgMembership
  alias TuistOps.JIT.Elevation
  alias TuistOps.JIT.Request
  alias TuistOps.JIT.SlackClient
  alias TuistOps.JIT.Workers.RevertWorker

  setup :verify_on_exit!

  setup do
    # Slack updates are best-effort; default to OK so tests focus
    # on the DB transition. Tests that care override.
    stub(SlackClient, :update_message, fn _, _, _ -> :ok end)
    :ok
  end

  defp insert_active_elevation!(opts \\ []) do
    expires_at =
      opts
      |> Keyword.get(:expires_at, DateTime.add(DateTime.utc_now(), 60, :second))
      |> DateTime.truncate(:second)

    request =
      %Request{
        requester_email: "marek@tuist.dev",
        requester_slack_id: "U_M",
        target_group: Keyword.get(opts, :target_group, "group:tuist-staging-write"),
        github_login: Keyword.get(opts, :github_login),
        intent: "test",
        ttl_seconds: 60,
        slack_channel_id: "C_TEST",
        slack_message_ts: "1700000000.0001",
        expires_at: expires_at,
        status: "approved"
      }
      |> Repo.insert!()

    %Elevation{
      request_id: request.id,
      requester_email: request.requester_email,
      target_group: request.target_group,
      github_login: request.github_login,
      github_user_id: Keyword.get(opts, :github_user_id),
      status: Keyword.get(opts, :status, "active"),
      expires_at: expires_at,
      reverted_at: Keyword.get(opts, :reverted_at)
    }
    |> Repo.insert!()
  end

  defp run_worker(elevation_id, job_overrides \\ []) do
    %Oban.Job{args: %{"elevation_id" => elevation_id}, attempt: 1, max_attempts: 5}
    |> struct!(job_overrides)
    |> RevertWorker.perform()
  end

  defp insert_github_elevation!(opts \\ []) do
    insert_active_elevation!(
      Keyword.merge([target_group: "github:org-admin", github_login: "esnunes"], opts)
    )
  end

  describe "perform/1" do
    test "active row → flips to reverted with reverted_at stamped" do
      elev = insert_active_elevation!()

      assert :ok = run_worker(elev.id)

      reloaded = Repo.get!(Elevation, elev.id)
      assert reloaded.status == "reverted"
      assert %DateTime{} = reloaded.reverted_at
    end

    test "already-reverted row → no-op, doesn't update reverted_at" do
      original_reverted_at = DateTime.truncate(~U[2024-01-01 00:00:00Z], :second)
      elev = insert_active_elevation!(status: "reverted", reverted_at: original_reverted_at)

      assert :ok = run_worker(elev.id)

      reloaded = Repo.get!(Elevation, elev.id)
      assert reloaded.status == "reverted"
      assert DateTime.compare(reloaded.reverted_at, original_reverted_at) == :eq
    end

    test "elevation row deleted out-of-band → returns :ok (avoids retry loop)" do
      # Integer PK; pick an id guaranteed not to collide.
      assert :ok = run_worker(999_999_999)
    end

    test "row past expires_at but still active → flips to reverted on the SAME perform" do
      # If RevertWorker's TTL-scheduled run fires after expires_at
      # (worker queue backlog), the row is still flipped — TTL
      # filtering is a defence-in-depth at the policy endpoint, not
      # something the worker checks before flipping.
      elev =
        insert_active_elevation!(expires_at: DateTime.add(DateTime.utc_now(), -10, :second))

      assert :ok = run_worker(elev.id)

      assert Repo.get!(Elevation, elev.id).status == "reverted"
    end

    test "updates the Slack approval card with a closed-state payload" do
      elev = insert_active_elevation!()

      expect(SlackClient, :update_message, fn channel, ts, blocks ->
        assert channel == "C_TEST"
        assert ts == "1700000000.0001"
        assert is_list(blocks) or is_map(blocks)
        :ok
      end)

      assert :ok = run_worker(elev.id)
    end

    test "Slack update failure does NOT fail the revert" do
      elev = insert_active_elevation!()

      stub(SlackClient, :update_message, fn _, _, _ -> {:error, :slack_down} end)

      # Must still succeed: the DB transition is authoritative;
      # Slack update is cosmetic.
      assert :ok = run_worker(elev.id)
      assert Repo.get!(Elevation, elev.id).status == "reverted"
    end
  end

  describe "perform/1 — GitHub admin elevation" do
    test "demotes the login back to member, then flips the row" do
      elev = insert_github_elevation!()

      stub(OrgMembership, :membership, fn "esnunes" ->
        {:ok, %{state: "active", role: "admin"}}
      end)

      expect(OrgMembership, :set_role, fn "esnunes", "member" ->
        {:ok, %{state: "active", role: "member"}}
      end)

      assert :ok = run_worker(elev.id)
      assert Repo.get!(Elevation, elev.id).status == "reverted"
    end

    test "a login already demoted or gone from the org only flips the row" do
      reject(&OrgMembership.set_role/2)

      for membership <- [{:ok, %{state: "active", role: "member"}}, {:error, :not_member}] do
        elev = insert_github_elevation!()
        stub(OrgMembership, :membership, fn _ -> membership end)

        assert :ok = run_worker(elev.id)
        assert Repo.get!(Elevation, elev.id).status == "reverted"
      end
    end

    test "demotes the promoted account after it renames its login" do
      elev = insert_github_elevation!(github_user_id: 4242)

      # The old login no longer resolves; the account is an owner under its new one.
      stub(OrgMembership, :membership, fn "esnunes" -> {:error, :not_member} end)
      stub(OrgMembership, :admin_login, fn 4242 -> {:ok, "esnunes-new"} end)

      expect(OrgMembership, :set_role, fn "esnunes-new", "member" ->
        {:ok, %{state: "active", role: "member", user_id: 4242}}
      end)

      assert :ok = run_worker(elev.id)
      assert Repo.get!(Elevation, elev.id).status == "reverted"
    end

    test "leaves a standing owner who took over the old login and demotes the renamed account" do
      elev = insert_github_elevation!(github_user_id: 4242)

      stub(OrgMembership, :membership, fn "esnunes" ->
        {:ok, %{state: "active", role: "admin", user_id: 9999}}
      end)

      stub(OrgMembership, :admin_login, fn 4242 -> {:ok, "esnunes-new"} end)

      expect(OrgMembership, :set_role, fn "esnunes-new", "member" ->
        {:ok, %{state: "active", role: "member", user_id: 4242}}
      end)

      assert :ok = run_worker(elev.id)
    end

    test "an account that is an owner under neither lookup only flips the row" do
      reject(&OrgMembership.set_role/2)
      stub(OrgMembership, :admin_login, fn 4242 -> {:error, :not_admin} end)

      for current_login <- [{:ok, "esnunes-new"}, {:error, :not_found}] do
        elev = insert_github_elevation!(github_user_id: 4242)

        stub(OrgMembership, :membership, fn
          "esnunes" -> {:error, :not_member}
          "esnunes-new" -> {:ok, %{state: "active", role: "member", user_id: 4242}}
        end)

        stub(OrgMembership, :login_for_user_id, fn 4242 -> current_login end)

        assert :ok = run_worker(elev.id)
        assert Repo.get!(Elevation, elev.id).status == "reverted"
      end
    end

    test "demotes a renamed owner the owner list leaves out" do
      elev = insert_github_elevation!(github_user_id: 4242)
      stub(OrgMembership, :admin_login, fn 4242 -> {:error, :not_admin} end)
      stub(OrgMembership, :login_for_user_id, fn 4242 -> {:ok, "esnunes-new"} end)

      stub(OrgMembership, :membership, fn
        "esnunes" -> {:error, :not_member}
        "esnunes-new" -> {:ok, %{state: "active", role: "admin", user_id: 4242}}
      end)

      expect(OrgMembership, :set_role, fn "esnunes-new", "member" ->
        {:ok, %{state: "active", role: "member", user_id: 4242}}
      end)

      assert :ok = run_worker(elev.id)
      assert Repo.get!(Elevation, elev.id).status == "reverted"
    end

    test "the hidden-owner check retries when the login changes hands mid-lookup" do
      elev = insert_github_elevation!(github_user_id: 4242)
      stub(OrgMembership, :admin_login, fn 4242 -> {:error, :not_admin} end)
      stub(OrgMembership, :login_for_user_id, fn 4242 -> {:ok, "esnunes-new"} end)
      reject(&OrgMembership.set_role/2)

      stub(OrgMembership, :membership, fn
        "esnunes" -> {:error, :not_member}
        "esnunes-new" -> {:ok, %{state: "active", role: "member", user_id: 7777}}
      end)

      assert {:error, {:unexpected_membership, _}} = run_worker(elev.id)
      assert Repo.get!(Elevation, elev.id).status == "active"
    end

    test "a demote answered for another account retries" do
      elev = insert_github_elevation!(github_user_id: 4242)

      stub(OrgMembership, :membership, fn "esnunes" ->
        {:ok, %{state: "active", role: "admin", user_id: 4242}}
      end)

      stub(OrgMembership, :set_role, fn "esnunes", "member" ->
        {:ok, %{state: "active", role: "member", user_id: 7777}}
      end)

      assert {:error, {:unexpected_membership, _}} = run_worker(elev.id)
      assert Repo.get!(Elevation, elev.id).status == "active"
    end

    test "a rename racing the demote retries instead of reporting a revert" do
      elev = insert_github_elevation!(github_user_id: 4242)
      stub(OrgMembership, :membership, fn _ -> {:error, :not_member} end)
      stub(OrgMembership, :admin_login, fn 4242 -> {:ok, "esnunes-new"} end)
      reject(&SlackClient.update_message/3)

      for answer <- [
            {:error, :not_member},
            {:ok, %{state: "pending", role: "member", user_id: 7777}}
          ] do
        stub(OrgMembership, :set_role, fn "esnunes-new", "member" -> answer end)

        assert {:error, _} = run_worker(elev.id)
        assert Repo.get!(Elevation, elev.id).status == "active"
      end
    end

    test "a failed demote returns an error so Oban retries, leaving the row active" do
      elev = insert_github_elevation!()
      stub(OrgMembership, :membership, fn _ -> {:ok, %{state: "active", role: "admin"}} end)
      stub(OrgMembership, :set_role, fn _, _ -> {:error, {:github_status, 502, %{}}} end)
      reject(&SlackClient.update_message/3)

      assert {:error, {:github_status, 502, _}} = run_worker(elev.id)
      assert Repo.get!(Elevation, elev.id).status == "active"
    end

    test "the last failed attempt marks the row revert_failed and flags the Slack card" do
      elev = insert_github_elevation!()
      stub(OrgMembership, :membership, fn _ -> {:error, {:github_status, 502, %{}}} end)

      expect(SlackClient, :update_message, fn _, _, [%{text: %{text: text}}] ->
        assert text =~ "revert failed"
        assert text =~ "esnunes"
        :ok
      end)

      assert {:error, _} = run_worker(elev.id, attempt: 5)

      reloaded = Repo.get!(Elevation, elev.id)
      assert reloaded.status == "revert_failed"
      assert reloaded.revert_failure_reason =~ "502"
    end
  end

  describe "Oban uniqueness" do
    test "queued under the elevation_id key in the :revert queue" do
      job = RevertWorker.new(%{"elevation_id" => "abc"})
      assert job.changes.queue == "revert"
      assert is_list(job.changes.unique[:fields])
      assert :args in job.changes.unique[:fields]
      assert :elevation_id in job.changes.unique[:keys]
    end
  end
end
