defmodule Atlas.Engineering.Errors.DropBuckets do
  @moduledoc false

  # Keep the first sample, but count every lost update in each batch.
  def add(buckets, reason, meta, now) do
    count = Map.get(meta, :count, 1)
    initial = Map.merge(%{count: count, first_at: now, last_at: now, sample: ""}, meta)

    Map.update(buckets, reason, initial, fn bucket ->
      %{bucket | count: bucket.count + count, last_at: now}
    end)
  end
end
