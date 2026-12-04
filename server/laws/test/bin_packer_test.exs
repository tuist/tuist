defmodule Tuist.Shards.BinPackerLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Tuist.Shards.BinPacker

  laws "explicit shard count" do
    # Explicit counts and empty inventories never enter duration estimation.
    # Lynx requires the proofs to show these cutoffs are unreachable.
    cutoff(&Enum.map/2)
    cutoff(&Enum.sum/1)

    law(empty_inventory(total),
      requires: is_integer(total),
      expects: BinPacker.determine_shard_count([], total: total) == 1,
      proof: ~LEAN"""
      simp [«empty_inventory:ensures/1», Elixir.Tuist.Shards.BinPacker.«determine_shard_count/2»,
        Elixir.Keyword.«get/2», Elixir.Keyword.«get/3», Erlang.lists.«keyfind/3»,
        Erlang.erlang.«is_list/1», Erlang.erlang.«is_atom/1», Erlang.erlang.«length/1»,
        Erlang.erlang.«==/2», Erlang.erlang.«=:=/2», Lynx.Except.andAlso]
      """
    )

    law(requested_count(units, total),
      requires:
        is_list(units) and is_integer(total) and is_integer(length(units)) and length(units) > 0,
      expects:
        BinPacker.determine_shard_count(units, total: total) == min(max(total, 1), length(units)),
      proof: ~LEAN"""
      cases total <;>
        simp_all [«requested_count:requires/2», Erlang.erlang.«is_integer/1»]
      rename_i total
      obtain ⟨⟨listValid, integerLength⟩, positive⟩ := requires
      cases lengthEq : Erlang.erlang.«length/1» units with
      | error error => simp [lengthEq] at positive
      | ok size =>
        cases size <;> simp_all [Erlang.erlang.«>/2»]
        rename_i size
        have nonzero : size ≠ 0 := by intro equal; simp [equal] at positive
        simp only [«requested_count:ensures/2», Elixir.Tuist.Shards.BinPacker.«determine_shard_count/2»,
          listValid]
        simp [Elixir.Keyword.«get/2», Elixir.Keyword.«get/3», Erlang.lists.«keyfind/3»,
          Erlang.erlang.«is_atom/1», Erlang.erlang.«is_list/1»,
          Erlang.erlang.«==/2», Erlang.erlang.«=:=/2», Erlang.erlang.«/=/2»,
          Lynx.Except.andAlso, lengthEq, nonzero,
          Erlang.erlang.«max/2», Erlang.erlang.«min/2»]
      """
    )
  end

  test "explicit count boundaries have concrete witnesses" do
    units = [{"Slow", 90}, {"Fast", 2}, {"Medium", 17}]

    for {requested, expected} <- [{-7, 1}, {0, 1}, {1, 1}, {2, 2}, {3, 3}, {4, 3}, {1_000_000, 3}] do
      assert BinPacker.determine_shard_count(units, total: requested) == expected
      assert BinPacker.determine_shard_count([], total: requested) == 1
    end
  end
end
