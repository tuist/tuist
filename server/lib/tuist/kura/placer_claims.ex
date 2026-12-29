defmodule Tuist.Kura.PlacerClaims do
  @moduledoc """
  The claims automatic sizing chose, and the resolution around them: an
  account's claim is what its governed instances are pinned at, then the sized
  claim, then its plan's constant.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Kura.AccountPolicies
  alias Tuist.Kura.ClaimCeiling
  alias Tuist.Kura.PlacerClaim
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Server
  alias Tuist.Repo

  require Logger

  @doc """
  The account's claim: what a new instance in a storage-governed region is built
  at, and what claim sizing measures the account against.

  The largest claim pinned on the account's governed instances that still hold
  volumes comes first, then the sized claim, then the plan's. The claim is
  account-wide: Kura replicates the account's content into every instance, so
  one built smaller evicts that content sooner than the rest, and sizing raises
  such an instance to this claim once it runs short. Pins lead the sized claim
  because they can exist without one, and lead the plan because they outlive a
  change to its constants. Sizing moves every pin to the claim it applies, so
  the largest pin is the claim it measured for as long as no pin was written
  around it.
  """
  def effective_claim_size(%Account{id: account_id} = account) do
    resolve_claim_size(account, Map.get(pinned_claims([account_id]), account_id), claim_for(account))
  end

  @doc """
  `effective_claim_size/1` over a pin and a sized claim the caller already read,
  for a pass that reads them for many accounts at once.
  """
  def resolve_claim_size(%Account{} = account, pinned, sized) do
    pinned || sized || plan_claim_size(account)
  end

  @doc """
  The largest claim each account's governed instances are pinned at, by account
  id. Instances in a volumeless status hold no claim and are skipped, and an
  account with no pin is absent.

  Largest, because a baseline under what an instance holds turns a proposed
  grow into a silent shrink of that instance's volume.
  """
  def pinned_claims(account_ids) do
    account_ids
    |> region_claims()
    |> Map.new(fn {account_id, claims} -> {account_id, claims |> Map.values() |> largest_claim()} end)
    |> Map.reject(fn {_account_id, claim} -> is_nil(claim) end)
  end

  @doc """
  The largest claim pinned in each governed region, by account id and then
  region: the claim the ring an account reports from that region runs on.
  Skips what `pinned_claims/1` skips, and drops a region with no pin.
  """
  def region_claims(account_ids) do
    Server
    |> where([server], server.account_id in ^account_ids)
    |> where([server], server.region in ^governed_region_ids())
    |> where([server], server.status not in ^Tuist.Kura.volumeless_statuses())
    |> where([server], not is_nil(server.storage_claim_size))
    |> select([server], {server.account_id, server.region, server.storage_claim_size})
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &{elem(&1, 1), elem(&1, 2)})
    |> Map.new(fn {account_id, pins} ->
      claims =
        pins
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {region, claims} -> {region, largest_claim(claims)} end)
        |> Map.reject(fn {_region, claim} -> is_nil(claim) end)

      {account_id, claims}
    end)
    |> Map.reject(fn {_account_id, claims} -> claims == %{} end)
  end

  @doc """
  The claim the account's plan starts it at, which sizing then moves.
  """
  def plan_claim_size(%Account{} = account) do
    %{claim_size: claim_size} = Regions.storage_profile(AccountPolicies.sizing_plan(account))

    claim_size
  end

  @doc """
  The claim sizing chose for the account, or `nil` when it never sized it.
  """
  def claim_for(%Account{id: account_id}) do
    case Repo.get_by(PlacerClaim, account_id: account_id) do
      nil -> nil
      %PlacerClaim{claim_size: claim_size} -> claim_size
    end
  end

  @doc """
  Writes `claim_size` as the account's sized claim. Runs inside the caller's
  transaction; reaching running instances is the caller's job, exactly like
  the operator override path.
  """
  def put(%Account{id: account_id}, claim_size) when is_binary(claim_size) do
    %PlacerClaim{}
    |> PlacerClaim.changeset(%{account_id: account_id, claim_size: claim_size})
    |> Repo.insert(
      on_conflict: {:replace, [:claim_size, :updated_at]},
      conflict_target: :account_id
    )
    |> case do
      {:ok, _claim} -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc """
  The ceiling staff set for each account, by account id, for the accounts that
  have one (see `Tuist.Kura.ClaimCeiling`). An absent account grows to its
  plan's ceiling.
  """
  def ceilings(account_ids) do
    ClaimCeiling
    |> where([ceiling], ceiling.account_id in ^account_ids)
    |> select([ceiling], {ceiling.account_id, ceiling.ceiling})
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Sets how far sizing may grow the account's claim, or with `nil` hands the
  ceiling back to its plan. Leaves the sized claim and its evidence window
  alone: the next sweep grows the account if its rollups already ask for it.

  `set_by` is the operator's handle and `reason` why, as a claim proposal's
  `resolved_by` records who applied it: the row keeps both, and a log line
  records every change, including a removal.
  """
  def put_ceiling(%Account{id: account_id}, ceiling, set_by, reason)
      when is_binary(set_by) and set_by != "" and is_binary(reason) and reason != "" do
    with :ok <- write_ceiling(account_id, ceiling, set_by, reason) do
      Logger.info(
        "kura: claim ceiling of account #{account_id} set to #{ceiling || "its plan's"} by #{set_by}: #{inspect(reason)}"
      )
    end
  end

  defp write_ceiling(account_id, nil, _set_by, _reason) do
    Repo.delete_all(where(ClaimCeiling, [ceiling], ceiling.account_id == ^account_id))
    :ok
  end

  defp write_ceiling(account_id, ceiling, set_by, reason) when is_binary(ceiling) do
    %ClaimCeiling{}
    |> ClaimCeiling.changeset(%{account_id: account_id, ceiling: ceiling, set_by: set_by, reason: reason})
    |> Repo.insert(on_conflict: {:replace, [:ceiling, :set_by, :reason, :updated_at]}, conflict_target: :account_id)
    |> case do
      {:ok, _ceiling} -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc """
  The largest of `claims` by the bytes it names, or `nil` when none parses.
  """
  def largest_claim(claims) do
    claims
    |> Enum.flat_map(fn claim ->
      case Regions.parse_storage_quantity(claim) do
        {:ok, bytes} -> [{claim, bytes}]
        :error -> []
      end
    end)
    |> case do
      [] -> nil
      parsed -> parsed |> Enum.max_by(&elem(&1, 1)) |> elem(0)
    end
  end

  # Region configuration, not runtime availability: an instance in a governed
  # region holds its account's claim wherever the control plane runs.
  defp governed_region_ids do
    Regions.all()
    |> Enum.filter(&Regions.storage_governed?/1)
    |> Enum.map(& &1.id)
  end
end
