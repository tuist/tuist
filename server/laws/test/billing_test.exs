defmodule Tuist.BillingLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Tuist.Billing.UsagePricing
  alias Tuist.Runners.Prepaid

  laws "cache allowance" do
    law(either_allowance(egress, requests),
      requires: is_integer(egress) and is_integer(requests),
      ensures:
        UsagePricing.cache_allowance_reached?(%{egress_megabytes: egress, requests: requests}) ==
          (egress >= 100_000 or requests >= 1_000_000),
      proof: ~LEAN"""
      cases egress <;> cases requests <;>
        simp_all [«either_allowance:requires/2», Erlang.erlang.«is_integer/1»]
      simp [«either_allowance:ensures/2», Elixir.Tuist.Billing.UsagePricing.«cache_allowance_reached?/1»,
        Elixir.Tuist.Billing.UsagePricing.«included_egress_megabytes/0»,
        Lynx.Term.getMapKeys, List.find?]
      split <;> simp_all
      """
    )

    law(missing_usage(count),
      requires: is_integer(count) or is_nil(count),
      ensures:
        UsagePricing.cache_allowance_reached?(%{egress_megabytes: nil, requests: count}) ==
          (count || 0) >= 1_000_000 and
          UsagePricing.cache_allowance_reached?(%{egress_megabytes: count, requests: nil}) ==
            (count || 0) >= 100_000,
      proof: ~LEAN"""
      cases count <;> simp_all [«missing_usage:requires/1», Erlang.erlang.«is_integer/1», Erlang.erlang.«==/2»]
      all_goals simp_all [«missing_usage:ensures/1», Elixir.Tuist.Billing.UsagePricing.«cache_allowance_reached?/1»,
        Elixir.Tuist.Billing.UsagePricing.«included_egress_megabytes/0»,
        Lynx.Term.getMapKeys, List.find?, Lynx.Except.andAlso]
      split <;> simp_all
      """
    )
  end

  laws "prepaid rounding" do
    law(full_purchase(paid, granted),
      requires: is_integer(paid) and paid >= 0 and is_integer(granted) and granted > 0,
      ensures: Prepaid.purchased_value(granted, paid, granted) == paid,
      proof: ~LEAN"""
      cases paid <;> cases granted <;>
        simp_all [«full_purchase:requires/2», Erlang.erlang.«is_integer/1»]
      rename_i paid granted
      obtain ⟨paidNonneg, grantedPos⟩ := requires
      have grantedNonzero : granted ≠ 0 := by omega
      have halfNonneg : 0 ≤ granted / 2 := Int.ediv_nonneg (by omega) (by omega)
      have halfSmall : granted / 2 < granted := by omega
      have numeratorNonneg : 0 ≤ granted * paid + granted / 2 :=
        Int.add_nonneg (Int.mul_nonneg (by omega) paidNonneg) halfNonneg
      simp [«full_purchase:ensures/2», Elixir.Tuist.Runners.Prepaid.«purchased_value/3»,
        Int.tdiv_eq_ediv_of_nonneg (by omega : 0 ≤ granted), numeratorNonneg, grantedNonzero,
        Int.mul_add_ediv_left paid (granted / 2) grantedNonzero,
        Int.ediv_eq_zero_of_lt halfNonneg halfSmall]
      """
    )

    law(nearest_cent(cents, paid, granted),
      requires:
        is_integer(cents) and cents >= 0 and is_integer(paid) and paid >= 0 and
          is_integer(granted) and granted > 0,
      ensures:
        (
          rounded = Prepaid.purchased_value(cents, paid, granted)

          -granted < 2 * (rounded * granted - cents * paid) and
            2 * (rounded * granted - cents * paid) <= granted
        ),
      proof: ~LEAN"""
      cases cents <;> cases paid <;> cases granted <;>
        simp_all [«nearest_cent:requires/3», Erlang.erlang.«is_integer/1»]
      rename_i cents paid granted
      obtain ⟨centsNonneg, paidNonneg, grantedPos⟩ := requires
      have grantedNonzero : granted ≠ 0 := by omega
      have numeratorNonneg : 0 ≤ cents * paid + granted / 2 :=
        Int.add_nonneg (Int.mul_nonneg centsNonneg paidNonneg)
          (Int.ediv_nonneg (by omega) (by omega))
      have lower := Int.lt_ediv_mul (cents * paid + granted / 2) grantedPos
      have upper := Int.ediv_mul_le (cents * paid + granted / 2) grantedNonzero
      have below : -granted < 2 * ((cents * paid + granted / 2) / granted * granted - cents * paid) := by omega
      have above : 2 * ((cents * paid + granted / 2) / granted * granted - cents * paid) ≤ granted := by omega
      simp [«nearest_cent:ensures/3», Elixir.Tuist.Runners.Prepaid.«purchased_value/3»,
        Int.tdiv_eq_ediv_of_nonneg (by omega : 0 ≤ granted), numeratorNonneg, grantedNonzero,
        below, above, Lynx.Except.andAlso]
      """
    )
  end

  test "allowances are independent and inclusive, including absent counters" do
    for {egress, requests, expected} <- [
          {99_999, 999_999, false},
          {100_000, 0, true},
          {0, 1_000_000, true},
          {100_001, 0, true},
          {nil, 999_999, false},
          {nil, 1_000_000, true},
          {99_999, nil, false},
          {100_000, nil, true}
        ] do
      assert UsagePricing.cache_allowance_reached?(%{
               egress_megabytes: egress,
               requests: requests
             }) ==
               expected
    end
  end

  test "prepaid cents round to nearest with half-cent ties upwards" do
    for {cents, paid, granted, expected} <- [
          {0, 7, 12, 0},
          {5, 7, 12, 3},
          {6, 7, 12, 4},
          {7, 7, 12, 4},
          {12, 7, 12, 7},
          {1, 1, 3, 0},
          {2, 1, 3, 1},
          {19, 0, 23, 0},
          {18, 7, 12, 11}
        ] do
      assert Prepaid.purchased_value(cents, paid, granted) == expected
    end
  end
end
