defmodule Tuist.Runners.AdmissionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Tuist.Runners.Concurrency

  laws "runner admission" do
    # Resource access is on maps, and validation traverses a literal list.
    # Successful proofs must show these unsupported paths are unreachable.
    cutoff(&:elixir_erl_pass.no_parens_remote/2)
    cutoff(&Enumerable.reduce/3)
    cutoff(&Enum.predicate_range/5)

    law(
      integer_resources(
        used_cpu,
        used_memory,
        limit_cpu,
        limit_memory,
        requested_cpu,
        requested_memory
      ),
      requires:
        is_integer(used_cpu) and is_integer(used_memory) and is_integer(limit_cpu) and
          is_integer(limit_memory) and is_integer(requested_cpu) and is_integer(requested_memory),
      expects:
        Concurrency.fits?(
          %{vcpus: used_cpu, memory_gb: used_memory},
          %{vcpus: limit_cpu, memory_gb: limit_memory},
          %{vcpus: requested_cpu, memory_gb: requested_memory}
        ) ==
          (used_cpu >= 0 and used_memory >= 0 and limit_cpu > 0 and limit_memory > 0 and
             requested_cpu > 0 and requested_memory > 0 and
             used_cpu + requested_cpu <= limit_cpu and
             used_memory + requested_memory <= limit_memory),
      proof: ~LEAN"""
      cases used_cpu <;> simp_all [«integer_resources:requires/6», Erlang.erlang.«is_integer/1»]
      cases used_memory <;> simp_all
      cases limit_cpu <;> simp_all
      cases limit_memory <;> simp_all
      cases requested_cpu <;> simp_all
      cases requested_memory <;> simp_all
      refine ⟨0, ?_⟩
      intro depth _
      simp [«integer_resources:ensures/6», Elixir.Tuist.Runners.Concurrency.«fits?/3»,
        Elixir.Tuist.Runners.Concurrency.«valid_usage?/1»,
        Elixir.Tuist.Runners.Concurrency.«valid_capacity?/1», Lynx.Term.getMapKeys, List.find?,
        Elixir.Enum.«all?/2», Elixir.Enum.«predicate_list/3»,
        Erlang.erlang.«is_integer/1», Erlang.erlang.«not/1», Erlang.erlang.«==/2»,
        Erlang.erlang.«is_list/1», Elixir.Tuist.Runners.Concurrency.«-valid_usage?/1-fun-0-/1»,
        Elixir.Tuist.Runners.Concurrency.«-valid_capacity?/1-fun-0-/1», Lynx.Except.andAlso]
      repeat' (split <;> simp_all)
      """
    )

    law(noninteger_resources(value),
      requires: not is_integer(value),
      expects:
        Concurrency.fits?(%{vcpus: value, memory_gb: 3}, %{vcpus: 8, memory_gb: 16}, %{
          vcpus: 2,
          memory_gb: 5
        }) == false and
          Concurrency.fits?(%{vcpus: 1, memory_gb: value}, %{vcpus: 8, memory_gb: 16}, %{
            vcpus: 2,
            memory_gb: 5
          }) == false and
          Concurrency.fits?(%{vcpus: 1, memory_gb: 3}, %{vcpus: value, memory_gb: 16}, %{
            vcpus: 2,
            memory_gb: 5
          }) == false and
          Concurrency.fits?(%{vcpus: 1, memory_gb: 3}, %{vcpus: 8, memory_gb: value}, %{
            vcpus: 2,
            memory_gb: 5
          }) == false and
          Concurrency.fits?(%{vcpus: 1, memory_gb: 3}, %{vcpus: 8, memory_gb: 16}, %{
            vcpus: value,
            memory_gb: 5
          }) == false and
          Concurrency.fits?(%{vcpus: 1, memory_gb: 3}, %{vcpus: 8, memory_gb: 16}, %{
            vcpus: 2,
            memory_gb: value
          }) == false,
      proof: ~LEAN"""
      have invalid : Erlang.erlang.«is_integer/1» value = Except.ok Lynx.Term.false := by
        cases value <;> simp_all [«noninteger_resources:requires/1», Erlang.erlang.«is_integer/1»,
          Erlang.erlang.«not/1»]
      have validInteger (n : Int) : Erlang.erlang.«is_integer/1» (.integer n) = Except.ok Lynx.Term.true := rfl
      refine ⟨0, ?_⟩
      intro depth _
      simp [«noninteger_resources:ensures/1», Elixir.Tuist.Runners.Concurrency.«fits?/3»,
        Elixir.Tuist.Runners.Concurrency.«valid_usage?/1»,
        Elixir.Tuist.Runners.Concurrency.«valid_capacity?/1», Lynx.Term.getMapKeys, List.find?,
        Elixir.Enum.«all?/2», Elixir.Enum.«predicate_list/3», invalid, validInteger,
        Erlang.erlang.«not/1», Erlang.erlang.«==/2»,
        Erlang.erlang.«is_list/1», Elixir.Tuist.Runners.Concurrency.«-valid_usage?/1-fun-0-/1»,
        Elixir.Tuist.Runners.Concurrency.«-valid_capacity?/1-fun-0-/1», Lynx.Except.andAlso]
      """
    )
  end

  test "CPU and memory independently bound admission, with inclusive limits" do
    used = %{vcpus: 3, memory_gb: 7}
    limit = %{vcpus: 8, memory_gb: 20}

    for {requested, expected} <- [
          {%{vcpus: 4, memory_gb: 12}, true},
          {%{vcpus: 5, memory_gb: 12}, true},
          {%{vcpus: 4, memory_gb: 13}, true},
          {%{vcpus: 5, memory_gb: 13}, true},
          {%{vcpus: 6, memory_gb: 1}, false},
          {%{vcpus: 1, memory_gb: 14}, false}
        ] do
      assert Concurrency.fits?(used, limit, requested) == expected
    end

    assert Concurrency.fits?(%{vcpus: 0, memory_gb: 0}, limit, limit)
    refute Concurrency.fits?(%{vcpus: 9, memory_gb: 0}, limit, %{vcpus: 1, memory_gb: 1})
  end

  test "invalid resources fail closed in every input field" do
    inputs = [%{vcpus: 1, memory_gb: 3}, %{vcpus: 8, memory_gb: 16}, %{vcpus: 2, memory_gb: 5}]

    for position <- 0..2, field <- [:vcpus, :memory_gb], invalid <- [-1, 1.0, nil, "2", false] do
      [used, limit, requested] = List.update_at(inputs, position, &Map.put(&1, field, invalid))
      refute Concurrency.fits?(used, limit, requested)
    end

    for position <- 1..2, field <- [:vcpus, :memory_gb] do
      [used, limit, requested] = List.update_at(inputs, position, &Map.put(&1, field, 0))
      refute Concurrency.fits?(used, limit, requested)
    end

    for position <- 0..2, malformed <- [nil, [], %{}, %{vcpus: 2}, %{memory_gb: 5}] do
      [used, limit, requested] = List.replace_at(inputs, position, malformed)
      refute Concurrency.fits?(used, limit, requested)
    end
  end
end
