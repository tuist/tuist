defmodule Tuist.RolloutStateTest do
  use ExUnit.Case, async: true

  alias Tuist.Kura.Rollout
  alias Tuist.Runners.ImageRollout

  test "only running rollouts can complete and terminal outcomes cannot change" do
    states = [:running, :paused, :completed, :aborted, :superseded]

    for schema <- [Rollout, ImageRollout], from <- states, to <- states do
      allowed = from == to or from == :running or (from == :paused and to != :completed)
      changeset = schema.update_changeset(struct!(schema, status: from), %{status: to})
      assert changeset.valid? == allowed, inspect({schema, from, to})
    end
  end
end
