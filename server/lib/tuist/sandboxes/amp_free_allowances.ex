defmodule Tuist.Sandboxes.AmpFreeAllowances do
  @moduledoc """
  On tuist.dev, a verified Amp creator gets the free allowance on one
  account per UTC calendar month: the first account a running Orb of theirs
  claims it on. Every other account they run Orbs on that month is refused,
  however old it is. The free allowance is one per person, the way Fly.io
  ties its free plan to one card and GitHub Codespaces its free quota to one
  personal account.

  A claim is one `amp_free_allowances` row per creator and month, keyed by
  the SHA-256 of the creator ID. It outlives the Orb, and deleting the
  account leaves the month claimed (`account_id` nilified), so neither
  deleting Orbs nor deleting accounts gives the allowance back.

  ## States

  `state/2` reads which of these holds for an account and an Orb; it never
  writes. Only `claim/2` writes, and only for a running Orb, so a refused
  create or resume never spends a creator's month on the account it was
  refused on.

  | State | When |
  | --- | --- |
  | `:not_applicable` | not tuist.dev, or the sandbox has no verified creator yet |
  | `:unclaimed` | no account holds the creator's allowance this month |
  | `:held` | this account holds it |
  | `:claimed_elsewhere` | another account, or a deleted one, holds it |

  | From | Event | To |
  | --- | --- | --- |
  | `:not_applicable` | `CaptureAmpCreatorWorker` captures the creator | `:unclaimed`, `:held` or `:claimed_elsewhere` |
  | `:unclaimed` | `claim/2` on a running Orb | `:held` |
  | `:held`, `:claimed_elsewhere` | the UTC month ends | `:unclaimed` |
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Sandboxes.Sandbox

  @type state :: :not_applicable | :unclaimed | :held | :claimed_elsewhere

  @doc "Which state holds for `account` and its Orb `sandbox` this month. Reads only."
  def state(%Account{} = account, %Sandbox{} = sandbox) do
    case key(sandbox) do
      nil ->
        :not_applicable

      {month, digest} ->
        holders =
          Repo.all(
            from c in "amp_free_allowances",
              where: c.month == ^month and c.creator_digest == ^digest,
              select: c.account_id
          )

        case holders do
          [] -> :unclaimed
          [account_id] when account_id == account.id -> :held
          _ -> :claimed_elsewhere
        end
    end
  end

  @doc """
  Claims the creator's allowance for `account` when `sandbox` is running and
  nobody holds it this month, then returns the state. The first claim wins;
  a later one changes nothing.
  """
  def claim(%Account{} = account, %Sandbox{state: :running} = sandbox) do
    with {month, digest} <- key(sandbox) do
      Repo.insert_all("amp_free_allowances", [%{month: month, creator_digest: digest, account_id: account.id}],
        on_conflict: :nothing
      )
    end

    state(account, sandbox)
  end

  def claim(%Account{} = account, %Sandbox{} = sandbox), do: state(account, sandbox)

  defp key(%Sandbox{amp_creator_user_id: creator}) when is_binary(creator) and creator != "" do
    if Environment.tuist_hosted?() do
      {Date.beginning_of_month(DateTime.to_date(DateTime.utc_now())), :crypto.hash(:sha256, creator)}
    end
  end

  defp key(_sandbox), do: nil

  def prune do
    month = Date.beginning_of_month(DateTime.to_date(DateTime.utc_now()))
    Repo.delete_all(from c in "amp_free_allowances", where: c.month < ^month)
  end
end
