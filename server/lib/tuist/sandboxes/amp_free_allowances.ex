defmodule Tuist.Sandboxes.AmpFreeAllowances do
  @moduledoc """
  A verified Amp creator can use one new Air account per UTC month. Only
  running Orbs claim it: a failed resume must not consume a creator's choice.
  The claim outlives the Orb and deleting the account leaves the month spent.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Sandboxes.Sandbox

  def claimed_elsewhere?(%Account{} = account, %Sandbox{amp_creator_user_id: creator} = sandbox)
      when is_binary(creator) and creator != "" do
    now = DateTime.utc_now()

    if Environment.tuist_hosted?() and NaiveDateTime.diff(DateTime.to_naive(now), account.created_at, :day) < 30 do
      month = Date.beginning_of_month(DateTime.to_date(now))
      digest = :crypto.hash(:sha256, creator)

      if sandbox.state == :running do
        Repo.insert_all("amp_free_allowances", [%{month: month, creator_digest: digest, account_id: account.id}],
          on_conflict: :nothing
        )
      end

      Repo.exists?(
        from c in "amp_free_allowances",
          where: c.month == ^month and c.creator_digest == ^digest,
          where: is_nil(c.account_id) or c.account_id != ^account.id
      )
    else
      false
    end
  end

  def claimed_elsewhere?(_account, _sandbox), do: false

  def prune do
    month = Date.beginning_of_month(DateTime.to_date(DateTime.utc_now()))
    Repo.delete_all(from c in "amp_free_allowances", where: c.month < ^month)
  end
end
