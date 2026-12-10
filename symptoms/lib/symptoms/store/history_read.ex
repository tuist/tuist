defmodule Symptoms.Store.HistoryRead do
  @moduledoc """
  A source's last result of one history query, an opaque binary the source
  writes, so the next baseline refresh reads only newer samples. See
  `Symptoms.Baselines`.
  """
  use Ecto.Schema

  @primary_key false
  schema "history_reads" do
    field :source, :string, primary_key: true
    field :query, :string, primary_key: true
    field :data, :binary
    field :read_at, :utc_datetime_usec
  end
end
