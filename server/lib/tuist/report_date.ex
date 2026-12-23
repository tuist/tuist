defmodule Tuist.ReportDate do
  @moduledoc """
  Limits the date a client says a run happened.

  ClickHouse tables that hold runs are partitioned by the month of that date, so
  a client can't choose any date. Clients report a run as soon as it ends: a
  date further away comes from a wrong clock, and the time the run was received is
  closer.
  """

  @doc """
  Returns `date` when it is at most 365 days old and one day ahead, and the
  current time otherwise.
  """
  def limit(%DateTime{} = date) do
    now = DateTime.utc_now()

    if DateTime.after?(date, DateTime.add(now, -365, :day)) and DateTime.before?(date, DateTime.add(now, 1, :day)),
      do: date,
      else: now
  end
end
