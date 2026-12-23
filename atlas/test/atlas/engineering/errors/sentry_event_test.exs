defmodule Atlas.Engineering.Errors.SentryEventTest do
  use ExUnit.Case, async: true

  alias Atlas.Engineering.Errors.SentryEvent

  describe "parse/1 timestamp" do
    test "keeps the time an SDK reports, in every format SDKs send" do
      now = DateTime.utc_now()

      for reported <- [
            now,
            DateTime.add(now, -89, :day),
            DateTime.add(now, 23, :hour)
          ] do
        naive = reported |> DateTime.to_naive() |> NaiveDateTime.to_iso8601()

        assert timestamp(DateTime.to_iso8601(reported)) == reported
        assert timestamp(naive) == reported
        assert timestamp(DateTime.to_unix(reported)) == DateTime.truncate(reported, :second) |> with_microseconds()
        assert_in_delta DateTime.diff(timestamp(DateTime.to_unix(reported, :microsecond) / 1_000_000), reported), 0, 1
      end
    end

    test "uses the time the event was received for a date outside the retention window" do
      now = DateTime.utc_now()

      for reported <- [DateTime.add(now, -91, :day), DateTime.add(now, 25, :hour)] do
        assert_received_now(DateTime.to_iso8601(reported))
        assert_received_now(DateTime.to_unix(reported))
      end
    end

    test "uses the time the event was received for a value that is not a date" do
      for value <- [nil, "yesterday", %{}, 1.0e308, -1.0e308, Integer.pow(10, 40), 253_402_300_800] do
        assert_received_now(value)
      end
    end
  end

  defp timestamp(value), do: SentryEvent.parse(%{"timestamp" => value}).timestamp

  defp with_microseconds(datetime), do: %{datetime | microsecond: {0, 6}}

  defp assert_received_now(value) do
    before = DateTime.utc_now()
    timestamp = timestamp(value)

    assert DateTime.compare(timestamp, before) in [:gt, :eq]
    assert DateTime.compare(timestamp, DateTime.utc_now()) in [:lt, :eq]
  end
end
