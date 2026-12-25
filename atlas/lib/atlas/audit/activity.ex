defmodule Atlas.Audit.Activity do
  use Atlas.Schema

  import Ecto.Changeset

  alias Atlas.Users.User

  @interfaces ~w(dashboard mcp slack api worker system)
  @string_fields [
    :action,
    :interface,
    :actor_email,
    :actor_name,
    :actor_role,
    :target_type,
    :target_id,
    :target_label
  ]

  @derive {
    Flop.Schema,
    filterable: [:action, :interface, :actor_id, :actor_email, :target_type, :target_id],
    sortable: [:occurred_at, :inserted_at],
    default_limit: 25,
    max_limit: 100
  }

  @replace_chunk_bytes 4096

  schema "audit_activities" do
    field :action, :string
    field :interface, :string
    field :occurred_at, :utc_datetime
    field :actor_email, :string
    field :actor_name, :string
    field :actor_role, :string
    field :target_type, :string
    field :target_id, :string
    field :target_label, :string
    field :metadata, :map, default: %{}

    belongs_to :actor, User

    timestamps()
  end

  def interfaces, do: @interfaces

  def changeset(activity, attrs) do
    activity
    |> cast(attrs, [
      :action,
      :interface,
      :occurred_at,
      :actor_id,
      :actor_email,
      :actor_name,
      :actor_role,
      :target_type,
      :target_id,
      :target_label,
      :metadata
    ])
    |> put_default_occurred_at()
    |> normalize_string_fields()
    |> update_change(:target_label, &truncate/1)
    |> update_change(:target_id, &truncate/1)
    |> update_change(:metadata, &replace_nul/1)
    |> validate_required([:action, :interface, :occurred_at])
    |> validate_inclusion(:interface, @interfaces)
    |> foreign_key_constraint(:actor_id)
  end

  defp put_default_occurred_at(changeset) do
    case get_field(changeset, :occurred_at) do
      nil -> put_change(changeset, :occurred_at, DateTime.utc_now() |> DateTime.truncate(:second))
      _occurred_at -> changeset
    end
  end

  defp normalize_string_fields(changeset) do
    Enum.reduce(@string_fields, changeset, fn field, changeset ->
      update_change(changeset, field, &normalize_string/1)
    end)
  end

  # Labels, target IDs and metadata repeat caller-written text. An insert that
  # overflows a column or holds a NUL raises, which would lose the record of
  # something that already happened. PostgreSQL counts code points, so the cut
  # keeps the whole characters that fit in 255 of them, and reads no further than
  # it has to because the text can be megabytes long.
  defp truncate(nil), do: nil

  defp truncate(value) do
    prefix = value |> Stream.unfold(&String.next_codepoint/1) |> Enum.take(256)

    if length(prefix) <= 255 do
      value
    else
      # The last character is either cut short or ends past the limit.
      prefix
      |> Enum.join()
      |> String.graphemes()
      |> Enum.drop(-1)
      |> case do
        [] -> prefix |> Enum.take(255) |> Enum.join()
        characters -> Enum.join(characters)
      end
    end
  end

  # Replaced rather than deleted: otherwise an ignored argument named "query\0"
  # would overwrite the "query" that ran, and the record would show the wrong one.
  defp replace_nul(value) when is_binary(value) do
    size = byte_size(value)

    # String.replace/3 lists every match first, which takes 100 MB for a million,
    # so a long string goes through it in chunks.
    cond do
      size <= @replace_chunk_bytes ->
        String.replace(value, "\0", "\uFFFD")

      :binary.match(value, "\0") == :nomatch ->
        value

      true ->
        chunks =
          for offset <- 0..(size - 1)//@replace_chunk_bytes do
            pieces =
              value
              |> binary_part(offset, min(@replace_chunk_bytes, size - offset))
              |> :binary.split("\0", [:global])
              |> Enum.intersperse("\uFFFD")

            # A few pieces are copied once, below; many take more room than the text.
            if length(pieces) > 64, do: IO.iodata_to_binary(pieces), else: pieces
          end

        IO.iodata_to_binary(chunks)
    end
  end

  defp replace_nul(value) when is_list(value), do: Enum.map(value, &replace_nul/1)

  defp replace_nul(value) when is_map(value) and not is_struct(value),
    do: Map.new(value, fn {key, item} -> {replace_nul(key), replace_nul(item)} end)

  defp replace_nul(value), do: value

  defp normalize_string(nil), do: nil

  defp normalize_string(value) when is_binary(value) do
    value
    |> replace_nul()
    |> String.trim()
    |> case do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_string(value), do: to_string(value)
end
