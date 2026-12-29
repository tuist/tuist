defmodule Tuist.Sandboxes.Workers.CaptureAmpCreatorWorker do
  @moduledoc "Verifies an Orb's creator after boot and checks its free compute allowance."
  use Oban.Worker,
    queue: :default,
    max_attempts: 20,
    unique: [keys: [:sandbox_id], states: [:available, :scheduled, :executing], period: :infinity]

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.User
  alias Tuist.OIDC
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Sandbox

  @audience "https://tuist.dev"
  # Until its creator is captured, an Orb holds a place in the per-member limit
  # unattributed Orbs share (`Tuist.Sandboxes.Concurrency`). Amp writes the
  # identity about a minute after bootstrap, so a short poll frees the place soon.
  @identity_poll_seconds 10
  @identity_wait_limit_ms to_timeout(hour: 1)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"sandbox_id" => id}} = job) do
    case Repo.get(Sandbox, id) do
      %Sandbox{amp_orb_id: "amp-" <> uuid, state: :running} = sandbox
      when is_nil(sandbox.amp_creator_user_id) or is_nil(sandbox.amp_creator_email) ->
        result = capture(sandbox, "T-" <> uuid, job)

        # Email enrichment can fail after the creator has already been verified.
        if is_nil(sandbox.amp_creator_user_id) do
          case result do
            {:cancel, _} -> Sandboxes.enforce_amp_allowance(sandbox, :capture_failed)
            {:error, _} when job.attempt >= job.max_attempts -> Sandboxes.enforce_amp_allowance(sandbox, :capture_failed)
            _ -> :ok
          end
        end

        result

      _ ->
        :ok
    end
  end

  # Keep trying while the Orb runs, without resuming it or delaying its startup.
  @impl Oban.Worker
  def backoff(_job), do: @identity_poll_seconds

  # The Tuist member with the creator's verified email, both sides verified,
  # becomes whose per-member sandbox limit the Orb counts against from its
  # next resume (`Tuist.Sandboxes.Concurrency`). Its first boot already ran.
  defp link_member(sandbox, email) do
    with %User{} = user <-
           Repo.one(
             from(u in User,
               where:
                 u.email == ^String.downcase(email) and not is_nil(u.email_verified_at) and
                   u.active == true and is_nil(u.disabled_at)
             )
           ),
         %Account{} = account <- Repo.get(Account, sandbox.account_id),
         true <- member?(user, account) do
      Repo.update_all(
        from(s in Sandbox, where: s.id == ^sandbox.id and is_nil(s.created_by_user_id)),
        set: [created_by_user_id: user.id]
      )
    end

    :ok
  end

  defp member?(%User{id: id}, %Account{user_id: id}), do: true

  defp member?(user, %Account{organization_id: organization_id}) when not is_nil(organization_id) do
    case Accounts.get_organization_by_id(organization_id) do
      {:ok, organization} -> Accounts.belongs_to_organization?(user, organization)
      _ -> false
    end
  end

  defp member?(_user, _account), do: false

  defp capture(sandbox, thread_id, job) do
    # The guest's existing Amp workload identity signs the proof. Never accept
    # arbitrary guest output as a user ID, persist the JWT, or log its output.
    # Use the image binary on Linux and only known bootstrap locations on macOS.
    args = ["orb", "id-token", "--audience", @audience]

    command =
      case sandbox.platform do
        :linux ->
          ["/usr/local/bin/amp" | args]

        :darwin ->
          script = ~S"""
          for bin in "$HOME/.amp/bin/amp" /opt/homebrew/bin/amp /usr/local/bin/amp; do
            if [ -x "$bin" ]; then exec "$bin" "$@"; fi
          done
          exit 127
          """

          ["/bin/sh", "-c", script, "sh" | args]
      end

    with {:ok, %{exit_code: 0, stdout: token}} <- Sandboxes.exec_running(sandbox, command, timeout_ms: 10_000),
         {:ok, creator} <- OIDC.amp_creator(String.trim(token), @audience),
         true <- creator.thread_id == thread_id do
      running_orb =
        from(s in Sandbox,
          where: s.id == ^sandbox.id and s.amp_orb_id == ^sandbox.amp_orb_id and s.state == :running
        )

      # Competing proofs can only capture the first creator. Email enrichment
      # independently checks that creator, never replacing their original labels.
      {_, captured} =
        Repo.update_all(
          from(s in running_orb, where: is_nil(s.amp_creator_user_id), select: s),
          set: [
            amp_creator_user_id: creator.user_id,
            amp_creator_verified_at: DateTime.utc_now(:second),
            amp_creator_username: creator.username,
            amp_creator_name: creator.name
          ]
        )

      if email = Map.get(creator, :email) do
        Repo.update_all(
          from(s in running_orb,
            where: s.amp_creator_user_id == ^creator.user_id and is_nil(s.amp_creator_email)
          ),
          set: [amp_creator_email: email]
        )

        link_member(sandbox, email)
      end

      Enum.each(captured, &Sandboxes.enforce_amp_allowance/1)
      :ok
    else
      # Amp writes the Orb's workload identity minutes after boot, while its
      # detached setup runs; until then the command exits 1 with "No workload
      # identity request token is available". That wait is expected, so poll
      # without spending attempts or reporting each one as an error. Giving up
      # is reported once, since Oban does not report cancelled jobs.
      {:ok, %{exit_code: code}} when is_integer(code) ->
        if DateTime.diff(DateTime.utc_now(), job.inserted_at, :millisecond) < @identity_wait_limit_ms do
          {:snooze, @identity_poll_seconds}
        else
          Sentry.capture_message("Amp Orb never produced a creator identity token",
            level: :warning,
            extra: %{sandbox_id: sandbox.id, exit_code: code}
          )

          {:cancel, {:creator_command_failed, code}}
        end

      # The daemon fences exec as soon as a pause starts, before the running
      # database row changes. Let the next poll observe the settled lifecycle;
      # never hold a residency or resume an Orb just to collect attribution.
      {:error, "sandbox is being paused: " <> _} ->
        {:snooze, @identity_poll_seconds}

      {:error, "sandbox is not running: " <> _} ->
        {:snooze, @identity_poll_seconds}

      # A disconnected node can return with the Orb still running. Poll within
      # the same identity deadline instead of reporting every transport retry.
      {:error, reason} when reason in [:not_connected, :node_disconnected] ->
        if DateTime.diff(DateTime.utc_now(), job.inserted_at, :millisecond) < @identity_wait_limit_ms do
          {:snooze, @identity_poll_seconds}
        else
          Sentry.capture_message("Amp Orb creator attribution could not reach its node",
            level: :warning,
            extra: %{sandbox_id: sandbox.id, reason: reason}
          )

          {:cancel, {:creator_unavailable, reason}}
        end

      # A verified token that proves no creator, or proves another thread's,
      # fails the same way on every retry.
      {:error, :invalid_token} ->
        give_up(sandbox, :invalid_creator_proof)

      false ->
        give_up(sandbox, :creator_thread_mismatch)

      {:error, reason} ->
        {:error, {:creator_unavailable, reason}}

      _ ->
        {:error, :creator_unavailable}
    end
  end

  defp give_up(sandbox, reason) do
    Sentry.capture_message("Amp Orb creator proof was rejected",
      level: :warning,
      extra: %{sandbox_id: sandbox.id, reason: reason}
    )

    {:cancel, reason}
  end
end
