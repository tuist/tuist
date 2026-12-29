defmodule Tuist.Sandboxes.FreeCompute do
  @moduledoc """
  Whether a sandbox may run on an account's free allowance: the one
  decision every sandbox create, adopt and resume refusal and the minute
  sweep that pauses spent sandboxes read.

  ## States

  `state/3` returns the first row that holds. It combines the account's own
  allowance (`Tuist.Runners.Allowance.state/1`) with its Amp creator's
  (`Tuist.Sandboxes.AmpFreeAllowances.state/2`), and stores nothing of its own.

  | State | When | Refused? |
  | --- | --- | --- |
  | `:not_billed` | sandboxes (simulator hosts: simulators) are not billed yet | no |
  | `:trial` | a runner trial covers the account | no |
  | `:billed` | a paid plan bills the account | no |
  | `:spent` | the account used this month's free minutes | yes |
  | `:unverified` | a hosted Orb failed creator verification or went an hour without it | yes |
  | `:claimed_elsewhere` | the Orb's Amp creator spent this month's allowance on another account | yes |
  | `:free` | otherwise | no |

  A refused create or resume answers `:allowance_exhausted`, and the sweep
  pauses a refused running sandbox with its files. Running sandboxes are
  checked with `mode: :claim`, which claims the creator's allowance for the
  account first (`AmpFreeAllowances.claim/2`); creates and resumes use
  `:check`, which only reads, so a refused one claims nothing.

  `:capture_failed` ends the grace period for this run. A resume cannot
  extend the deadline beyond one hour from Orb creation.
  Simulator hosts are not Orbs: they skip the Amp creator's allowance.
  """
  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Runners.Allowance
  alias Tuist.Sandboxes.AmpFreeAllowances
  alias Tuist.Sandboxes.Pricing
  alias Tuist.Sandboxes.Sandbox

  @type state :: :not_billed | :trial | :billed | :spent | :unverified | :claimed_elsewhere | :free
  @type mode :: :check | :claim | :capture_failed

  def state(%Account{} = account, %Sandbox{} = sandbox, mode) when mode in [:check, :claim, :capture_failed] do
    if billed?(sandbox) do
      case Allowance.state(account) do
        :free -> creator_state(account, sandbox, mode)
        own -> own
      end
    else
      :not_billed
    end
  end

  @doc "True for the states that refuse a create or resume and pause a running sandbox."
  def refused?(state), do: state in [:spent, :unverified, :claimed_elsewhere]

  defp billed?(%Sandbox{simulator_host: true}), do: Pricing.simulators_billing_started?()
  defp billed?(_sandbox), do: Pricing.billing_started?()

  defp creator_state(_account, %Sandbox{simulator_host: true}, _mode), do: :free

  defp creator_state(_account, %Sandbox{amp_creator_user_id: creator, amp_orb_id: id, inserted_at: created}, mode)
       when creator in [nil, ""] and not is_nil(id) do
    if Environment.tuist_hosted?() and
         (mode == :capture_failed or (not is_nil(created) and DateTime.diff(DateTime.utc_now(), created, :hour) >= 1)),
       do: :unverified,
       else: :free
  end

  defp creator_state(account, sandbox, mode) do
    creator =
      case mode do
        :claim -> AmpFreeAllowances.claim(account, sandbox)
        _ -> AmpFreeAllowances.state(account, sandbox)
      end

    if creator == :claimed_elsewhere, do: :claimed_elsewhere, else: :free
  end
end
