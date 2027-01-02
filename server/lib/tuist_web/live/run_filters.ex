defmodule TuistWeb.RunFilters do
  @moduledoc false

  def decode(params, filters) do
    # Noora drops options outside the current list. Restore only the bookmarked
    # actor, keeping numeric accounts distinct from verified user references.
    filters =
      Enum.map(filters, fn
        %{id: key} = filter when key in ["ran_by", "quarantined_by"] ->
          actor = actor_option(params["filter_#{key}_val"])

          if is_nil(actor) or actor in filter.options do
            filter
          else
            %{filter | options: [actor | filter.options]}
          end

        filter ->
          filter
      end)

    Noora.Filter.Operations.decode_filters_from_query(params, filters)
  end

  defp actor_option("user:" <> id = value) do
    if positive_id(id), do: value
  end

  defp actor_option(value), do: positive_id(value)

  defp positive_id(value) when is_binary(value) and byte_size(value) <= 19 do
    with {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 <- Integer.parse(value),
         true <- to_string(id) == value do
      id
    else
      _ -> nil
    end
  end

  defp positive_id(_), do: nil
end
