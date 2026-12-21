defmodule Tuist.Oban.Run do
  @moduledoc """
  Counts a job's runs, snoozed ones included.

  A snooze doesn't spend an attempt: Oban rolls `attempt` back and counts the
  snooze in `meta["snoozed"]`. Workers that bound how long they keep snoozing,
  or tell one run from the next, count runs instead, which every run raises
  whether the one before it snoozed or failed.
  """

  def number(%Oban.Job{attempt: attempt, meta: meta}), do: attempt + Map.get(meta, "snoozed", 0)
end
