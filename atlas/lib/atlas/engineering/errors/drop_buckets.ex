defmodule Atlas.Engineering.Errors.DropBuckets do
  @moduledoc false

  # Keep the first sample, but count every lost update in each batch and
  # the longest outage reported.
  def add(buckets, reason, meta, now) do
    count = Map.get(meta, :count, 1)
    initial = Map.merge(%{count: count, first_at: now, last_at: now, sample: ""}, meta)

    Map.update(buckets, reason, initial, fn bucket ->
      bucket = %{bucket | count: bucket.count + count, last_at: now}

      case meta do
        %{outage_ms: outage_ms} -> Map.update(bucket, :outage_ms, outage_ms, &max(&1, outage_ms))
        _ -> bucket
      end
    end)
  end
end
