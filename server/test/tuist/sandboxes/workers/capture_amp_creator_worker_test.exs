defmodule Tuist.Sandboxes.Workers.CaptureAmpCreatorWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.OIDC
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Workers.CaptureAmpCreatorWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @tag :tmp_dir
  test "captures a signed creator once with Amp outside the bridge's PATH", %{tmp_dir: home} do
    uuid = Ecto.UUID.generate()
    sandbox = sandbox_fixture(amp_orb_id: "amp-" <> uuid, platform: :darwin)
    amp = Path.join(home, ".amp/bin/amp")
    File.mkdir_p!(Path.dirname(amp))
    File.write!(amp, "#!/bin/sh\n[ \"$*\" = 'orb id-token --audience https://tuist.dev' ] || exit 1\nprintf 'proof\\n'\n")
    File.chmod!(amp, 0o755)

    stub(Sandboxes, :exec_running, fn _, command, _ ->
      {stdout, code} =
        System.cmd("/bin/sh", ["-c", ~S(exec "$@"), "sh" | command],
          env: [{"HOME", home}, {"PATH", "/usr/bin:/bin"}],
          stderr_to_stdout: true
        )

      {:ok, %{exit_code: code, stdout: stdout}}
    end)

    stub(OIDC, :amp_creator, fn "proof", "https://tuist.dev" ->
      {:ok,
       %{
         user_id: "user_creator",
         name: "amp-name",
         username: "amp-name",
         email: "creator@example.com",
         thread_id: "T-" <> uuid
       }}
    end)

    assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})

    assert %{
             amp_creator_user_id: "user_creator",
             amp_creator_username: "amp-name",
             amp_creator_name: "amp-name",
             amp_creator_email: "creator@example.com",
             state: :running
           } = Repo.reload!(sandbox)

    reject(&Sandboxes.exec_running/3)
    assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})
  end

  test "enriches the same creator's email without changing originally captured labels" do
    uuid = Ecto.UUID.generate()

    sandbox =
      [amp_orb_id: "amp-" <> uuid]
      |> sandbox_fixture()
      |> Ecto.Changeset.change(
        amp_creator_user_id: "user_creator",
        amp_creator_name: "original-name",
        amp_creator_username: "original-handle"
      )
      |> Repo.update!()

    stub(Sandboxes, :exec_running, fn _, _, _ -> {:ok, %{exit_code: 0, stdout: "proof"}} end)

    stub(OIDC, :amp_creator, fn _, _ ->
      {:ok,
       %{
         user_id: "user_creator",
         name: "new-name",
         username: "new-handle",
         email: "creator@example.com",
         thread_id: "T-" <> uuid
       }}
    end)

    assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})

    assert %{
             amp_creator_user_id: "user_creator",
             amp_creator_name: "original-name",
             amp_creator_username: "original-handle",
             amp_creator_email: "creator@example.com"
           } = Repo.reload!(sandbox)
  end

  test "refuses another user's email even when the creator is captured while collecting the proof" do
    for already_captured <- [true, false] do
      uuid = Ecto.UUID.generate()
      sandbox = sandbox_fixture(amp_orb_id: "amp-" <> uuid)

      original_creator = [
        amp_creator_user_id: "user_original",
        amp_creator_name: "original-name",
        amp_creator_username: "original-handle"
      ]

      if already_captured, do: sandbox |> Ecto.Changeset.change(original_creator) |> Repo.update!()

      stub(Sandboxes, :exec_running, fn _, _, _ ->
        if !already_captured, do: sandbox |> Ecto.Changeset.change(original_creator) |> Repo.update!()
        {:ok, %{exit_code: 0, stdout: "proof"}}
      end)

      stub(OIDC, :amp_creator, fn _, _ ->
        {:ok,
         %{
           user_id: "user_other",
           name: "other-name",
           username: "other-handle",
           email: "other@example.com",
           thread_id: "T-" <> uuid
         }}
      end)

      assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})

      assert %{
               amp_creator_user_id: "user_original",
               amp_creator_name: "original-name",
               amp_creator_username: "original-handle",
               amp_creator_email: nil
             } = Repo.reload!(sandbox)
    end
  end

  test "a stale proof cannot overwrite email captured while collecting it" do
    uuid = Ecto.UUID.generate()

    sandbox =
      [amp_orb_id: "amp-" <> uuid]
      |> sandbox_fixture()
      |> Ecto.Changeset.change(amp_creator_user_id: "user_creator", amp_creator_name: "original-name")
      |> Repo.update!()

    stub(Sandboxes, :exec_running, fn _, _, _ ->
      sandbox |> Ecto.Changeset.change(amp_creator_email: "first@example.com") |> Repo.update!()
      {:ok, %{exit_code: 0, stdout: "proof"}}
    end)

    stub(OIDC, :amp_creator, fn _, _ ->
      {:ok,
       %{
         user_id: "user_creator",
         name: "new-name",
         username: "new-handle",
         email: "later@example.com",
         thread_id: "T-" <> uuid
       }}
    end)

    assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})

    assert %{
             amp_creator_user_id: "user_creator",
             amp_creator_name: "original-name",
             amp_creator_username: nil,
             amp_creator_email: "first@example.com"
           } = Repo.reload!(sandbox)
  end

  test "counts the Orb against the account member with the creator's verified email, never an outsider" do
    now = DateTime.utc_now()
    member = AccountsFixtures.user_fixture(email: "member@example.com", email_verified_at: now)
    _outsider = AccountsFixtures.user_fixture(email: "outsider@example.com", email_verified_at: now)
    _unverified = AccountsFixtures.user_fixture(email: "unverified@example.com")
    %{account: account} = AccountsFixtures.organization_fixture(creator: member, preload: [:account])

    for {email, expected} <- [
          {"Member@Example.com", member.id},
          {"outsider@example.com", nil},
          {"unverified@example.com", nil}
        ] do
      uuid = Ecto.UUID.generate()
      sandbox = sandbox_fixture(account: account, amp_orb_id: "amp-" <> uuid)
      stub(Sandboxes, :exec_running, fn _, _, _ -> {:ok, %{exit_code: 0, stdout: "proof"}} end)

      stub(OIDC, :amp_creator, fn _, _ ->
        {:ok, %{user_id: "user_creator", name: nil, username: nil, email: email, thread_id: "T-" <> uuid}}
      end)

      assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})
      assert Repo.reload!(sandbox).created_by_user_id == expected
    end
  end

  test "does not infer an email from the captured display label" do
    uuid = Ecto.UUID.generate()
    sandbox = sandbox_fixture(amp_orb_id: "amp-" <> uuid)
    stub(Sandboxes, :exec_running, fn _, _, _ -> {:ok, %{exit_code: 0, stdout: "proof"}} end)

    stub(OIDC, :amp_creator, fn _, _ ->
      {:ok, %{user_id: "user_creator", name: "creator@example.com", username: nil, email: nil, thread_id: "T-" <> uuid}}
    end)

    assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})

    assert %{amp_creator_user_id: "user_creator", amp_creator_name: "creator@example.com", amp_creator_email: nil} =
             Repo.reload!(sandbox)
  end

  test "waits quietly for the Orb's identity during a slow detached setup" do
    uuid = Ecto.UUID.generate()
    sandbox = sandbox_fixture(amp_orb_id: "amp-" <> uuid)

    stub(OIDC, :amp_creator, fn "proof", _ ->
      {:ok, %{user_id: "user_creator", name: "amp-name", username: nil, thread_id: "T-" <> uuid}}
    end)

    stub(Sandboxes, :exec_running, fn _, _, _ ->
      {:ok, %{exit_code: 1, stdout: "sensitive output", stderr: "No workload identity request token is available."}}
    end)

    # The production setup that exposed this failure took 10 minutes 48 seconds.
    inserted_at = DateTime.add(DateTime.utc_now(), -648, :second)

    assert {:snooze, 10} =
             perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id}, inserted_at: inserted_at)

    stub(Sandboxes, :exec_running, fn _, _, _ -> {:ok, %{exit_code: 0, stdout: "proof"}} end)
    assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id}, inserted_at: inserted_at)
    assert %{amp_creator_user_id: "user_creator", state: :running} = Repo.reload!(sandbox)
  end

  test "reports once without guest output when the Orb's identity never appears" do
    sandbox = sandbox_fixture(amp_orb_id: "amp-" <> Ecto.UUID.generate())

    stub(Sandboxes, :exec_running, fn _, _, _ ->
      {:ok, %{exit_code: 1, stdout: "sensitive output", stderr: "sensitive error"}}
    end)

    sandbox_id = sandbox.id

    # Exactly one report: a report while still waiting would use up this call.
    expect(Sentry, :capture_message, fn "Amp Orb never produced a creator identity token", opts ->
      assert opts[:extra] == %{sandbox_id: sandbox_id, exit_code: 1}
      {:ok, "event"}
    end)

    assert {:snooze, 10} =
             perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id},
               inserted_at: DateTime.add(DateTime.utc_now(), -59, :minute)
             )

    assert {:cancel, {:creator_command_failed, 1}} =
             perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id},
               inserted_at: DateTime.add(DateTime.utc_now(), -1, :hour)
             )
  end

  test "a pause racing creator capture waits quietly and never resumes the Orb" do
    sandbox = sandbox_fixture(amp_orb_id: "amp-" <> Ecto.UUID.generate())
    reject(&OIDC.amp_creator/2)
    reject(&Sandboxes.exec/3)
    reject(&Sentry.capture_message/2)

    # The daemon starts pausing before the control plane updates the running row.
    for reason <- ["sandbox is being paused: #{sandbox.id}", "sandbox is not running: #{sandbox.id}"] do
      stub(Sandboxes, :exec_running, fn _, _, _ -> {:error, reason} end)
      assert {:snooze, 10} = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})
      assert is_nil(Repo.reload!(sandbox).amp_creator_user_id)
    end

    sandbox |> Ecto.Changeset.change(state: :paused) |> Repo.update!()
    reject(&Sandboxes.exec_running/3)
    assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})
    assert Repo.reload!(sandbox).state == :paused
  end

  test "captures the creator when the Orb resumes before the snoozed retry" do
    uuid = Ecto.UUID.generate()
    sandbox = sandbox_fixture(amp_orb_id: "amp-" <> uuid)
    reject(&Sandboxes.exec/3)
    reject(&Sentry.capture_message/2)

    stub(Sandboxes, :exec_running, fn _, _, _ ->
      {:error, "sandbox is being paused: #{sandbox.id}"}
    end)

    assert {:snooze, 10} = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})
    assert is_nil(Repo.reload!(sandbox).amp_creator_user_id)

    # The lifecycle completes a pause and resume between attribution attempts.
    sandbox |> Ecto.Changeset.change(state: :paused) |> Repo.update!()
    sandbox |> Repo.reload!() |> Ecto.Changeset.change(state: :running) |> Repo.update!()

    stub(Sandboxes, :exec_running, fn _, _, _ -> {:ok, %{exit_code: 0, stdout: "proof"}} end)

    stub(OIDC, :amp_creator, fn "proof", "https://tuist.dev" ->
      {:ok,
       %{
         user_id: "user_creator",
         name: "amp-name",
         username: "amp-handle",
         email: "creator@example.com",
         thread_id: "T-" <> uuid
       }}
    end)

    assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id}, attempt: 2)

    assert %{
             amp_creator_user_id: "user_creator",
             amp_creator_name: "amp-name",
             amp_creator_username: "amp-handle",
             amp_creator_email: "creator@example.com",
             state: :running
           } = Repo.reload!(sandbox)
  end

  for reason <- [:not_connected, :node_disconnected] do
    test "waits quietly through #{reason} and captures the creator after reconnecting" do
      uuid = Ecto.UUID.generate()
      sandbox = sandbox_fixture(amp_orb_id: "amp-" <> uuid)
      inserted_at = DateTime.add(DateTime.utc_now(), -59, :minute)
      reject(&Sandboxes.exec/3)
      reject(&Sentry.capture_message/2)

      stub(Sandboxes, :exec_running, fn _, _, _ -> {:error, unquote(reason)} end)

      for _ <- 1..2 do
        assert {:snooze, 10} =
                 perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id}, inserted_at: inserted_at)

        assert %{amp_creator_user_id: nil, state: :running} = Repo.reload!(sandbox)
      end

      stub(Sandboxes, :exec_running, fn _, _, _ -> {:ok, %{exit_code: 0, stdout: "proof"}} end)

      stub(OIDC, :amp_creator, fn "proof", "https://tuist.dev" ->
        {:ok, %{user_id: "user_creator", name: "amp-name", username: nil, thread_id: "T-" <> uuid}}
      end)

      assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id}, inserted_at: inserted_at)
      assert %{amp_creator_user_id: "user_creator", state: :running} = Repo.reload!(sandbox)
    end

    test "reports once and cancels when #{reason} outlasts the identity deadline" do
      sandbox = sandbox_fixture(amp_orb_id: "amp-" <> Ecto.UUID.generate())
      sandbox_id = sandbox.id
      reason = unquote(reason)
      stub(Sandboxes, :exec_running, fn _, _, _ -> {:error, reason} end)
      reject(&Sandboxes.exec/3)
      reject(&OIDC.amp_creator/2)

      expect(Sentry, :capture_message, fn "Amp Orb creator attribution could not reach its node", opts ->
        assert opts[:level] == :warning
        assert opts[:extra] == %{sandbox_id: sandbox_id, reason: reason}
        {:ok, "event"}
      end)

      assert {:snooze, 10} =
               perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id},
                 inserted_at: DateTime.add(DateTime.utc_now(), -59, :minute)
               )

      assert {:cancel, {:creator_unavailable, ^reason}} =
               perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id},
                 inserted_at: DateTime.add(DateTime.utc_now(), -1, :hour)
               )

      assert %{amp_creator_user_id: nil, state: :running} = Repo.reload!(sandbox)
    end
  end

  test "preserves genuine execution failure reasons for retries" do
    sandbox = sandbox_fixture(amp_orb_id: "amp-" <> Ecto.UUID.generate())

    for reason <- [:timeout, "guest agent unavailable"] do
      stub(Sandboxes, :exec_running, fn _, _, _ -> {:error, reason} end)

      assert {:error, {:creator_unavailable, ^reason}} =
               perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})
    end
  end

  test "reports an invalid proof once and stops, but retries proofs Amp's current keys may verify" do
    sandbox = sandbox_fixture(amp_orb_id: "amp-" <> Ecto.UUID.generate())
    sandbox_id = sandbox.id
    stub(Sandboxes, :exec_running, fn _, _, _ -> {:ok, %{exit_code: 0, stdout: "untrusted proof"}} end)
    stub(OIDC, :amp_creator, fn _, _ -> {:error, :invalid_token} end)

    expect(Sentry, :capture_message, fn "Amp Orb creator proof was rejected", opts ->
      assert opts[:extra] == %{sandbox_id: sandbox_id, reason: :invalid_creator_proof}
      {:ok, "event"}
    end)

    assert {:cancel, :invalid_creator_proof} = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})
    assert is_nil(Repo.reload!(sandbox).amp_creator_user_id)

    reject(&Sentry.capture_message/2)

    for reason <- [:invalid_signature, :jwks_unavailable] do
      stub(OIDC, :amp_creator, fn _, _ -> {:error, reason} end)

      assert {:error, {:creator_unavailable, ^reason}} =
               perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})
    end
  end

  test "does not trust another thread's proof and does not resume paused sandboxes" do
    sandbox = sandbox_fixture(amp_orb_id: "amp-" <> Ecto.UUID.generate())
    stub(Sandboxes, :exec_running, fn _, _, _ -> {:ok, %{exit_code: 0, stdout: "proof"}} end)

    stub(OIDC, :amp_creator, fn _, _ ->
      {:ok, %{user_id: "user_wrong", name: "wrong", thread_id: "T-" <> Ecto.UUID.generate()}}
    end)

    stub(Sentry, :capture_message, fn _, _ -> {:ok, "event"} end)
    assert {:cancel, :creator_thread_mismatch} = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: sandbox.id})
    assert is_nil(Repo.reload!(sandbox).amp_creator_user_id)

    paused = sandbox_fixture(amp_orb_id: "amp-" <> Ecto.UUID.generate(), state: :paused)
    reject(&Sandboxes.exec_running/3)
    assert :ok = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: paused.id})
  end
end
