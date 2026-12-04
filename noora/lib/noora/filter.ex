defmodule Noora.Filter do
  @moduledoc """
  A comprehensive filtering system with dropdown and active filter components.

  ## Overview

  The filter system consists of two main components:
  - `filter_dropdown/1` - A dropdown to add new filters
  - `active_filter/1` - Displays and manages active filters

  ## Filter Configuration

  Filters are defined using the `Noora.Filter.Filter` struct with the following fields:

  - `:id` - Unique identifier for the filter (e.g., "status", "created_at")
  - `:display_name` - Human-readable name shown in the UI
  - `:type` - Filter type (`:text`, `:number`, or `:option`)
  - `:options` - List of available options (for `:option` type only)
  - `:options_display_names` - Map of option values to display names
  - `:options_badge_colors` - Map of option values to `Noora.Badge` colors, to show the chosen value as a badge, such as a status
  - `:operator` - Comparison operator (e.g., `:==`, `:=~`, `:<`)
  - `:value` - Current filter value

  ### Filter Types and Operators

  - **Text filters** (`:text`) - Support operators: `:==` (is), `:=~` (contains), `:"!=~"` (does not contain)
  - **Number filters** (`:number`) - Support operators: `:==`, `:<`, `:>`, `:<=`, `:>=`
  - **Option filters** (`:option`) - Support operators: `:==` (is), `:!=` (is not)
  - **List filters** (`:list`) - Support operators: `:=~` (contains), `:"!=~"` (does not contain) — for array/list fields

  ## LiveView Setup

  ### 1. Define Available Filters

  ```elixir
  @impl true
  def mount(_params, _session, socket) do
    available_filters = [
      %Noora.Filter.Filter{
        id: "status",
        display_name: "Status",
        searchable: false,
        type: :option,
        options: [:active, :inactive, :pending],
        options_display_names: %{
          active: "Active",
          inactive: "Inactive",
          pending: "Pending"
        }
      },
      %Noora.Filter.Filter{
        id: "name",
        display_name: "Name",
        type: :text
      },
      %Noora.Filter.Filter{
        id: "amount",
        display_name: "Amount",
        type: :number
      }
    ]

    {:ok, assign(socket, available_filters: available_filters, active_filters: [])}
  end
  ```

  ### 2. Handle Filter Events

  ```elixir
  @impl true
  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    # Add the selected filter with the Operations helper
    params = Noora.Filter.Operations.add_filter_to_query(filter_id, socket)
    {:noreply, push_patch(socket, to: ~p"/items?\#{params}")}
  end

  @impl true
  def handle_event("update_filter", params, socket) do
    # Update filter value or operator
    updated_params = Noora.Filter.Operations.update_filters_in_query(params, socket)
    {:noreply, push_patch(socket, to: ~p"/items?\#{updated_params}")}
  end
  ```

  ### 3. Parse Filters from URL

  ```elixir
  @impl true
  def handle_params(params, _uri, socket) do
    active_filters = Noora.Filter.Operations.decode_filters_from_query(
      params,
      socket.assigns.available_filters
    )

    {:noreply, assign(socket, active_filters: active_filters)}
  end
  ```

  ### 4. Render the Components

  ```heex
  <div class="flex gap-2">
    <.filter_dropdown
      id="add-filter"
      available_filters={@available_filters}
      active_filters={@active_filters}
      on_select="add_filter"
    />

    <.active_filter :for={filter <- @active_filters} filter={filter} />
    <.clear_filters active_filters={@active_filters} />
  </div>
  ```

  ## Integration with Flop

  The filter system integrates seamlessly with Flop for query building:

  ```elixir
  def list_items(params, available_filters) do
    active_filters = Noora.Filter.Operations.decode_filters_from_query(params, available_filters)
    flop_filters = Noora.Filter.Operations.convert_filters_to_flop(active_filters)

    Flop.validate_and_run(Item, %{filters: flop_filters}, for: Item)
  end
  ```

  ## URL Parameter Format

  Filters are stored in URL parameters using the pattern:
  - `filter_{id}_op` - The operator (e.g., "==", "=~")
  - `filter_{id}_val` - The value

  Example: `?filter_status_op===&filter_status_val=active&filter_amount_op=>&filter_amount_val=100`
  """

  use Phoenix.Component

  import Noora.Badge
  import Noora.Button
  import Noora.Dropdown
  import Noora.Icon
  import Noora.Menu, only: [menu_item: 1]
  import Noora.TextInput

  alias Phoenix.LiveView.JS

  defmodule Filter do
    @moduledoc """
    Represents a filter configuration with its current state.
    ## Fields
    - `:id` - Unique identifier for the filter
    - `:display_name` - Human-readable name shown in the UI
    - `:type` - Filter type (`:text`, `:number`, or `:option`)
    - `:options` - List of available options (for `:option` type only)
    - `:options_display_names` - Map of option values to display names
    - `:options_badge_colors` - Map of option values to `Noora.Badge` colors, such as `%{"failure" => "destructive", "success" => "success"}`. An `:option` filter shows its chosen value as a badge, which suits values people recognize by color, such as statuses.
    - `:operator` - Comparison operator (e.g., `:==`, `:=~`, `:<`)
    - `:value` - Current filter value
    - `:searchable` - Whether the value menu of an `:option` filter has a search box (default `true`)
    - `:placeholder` - Placeholder of a `:text` filter's value field, such as `"e.g. AppCore"`. Defaults to Enter and the display name, such as \"Enter module\".
    """
    defstruct [
      :id,
      :field,
      :display_name,
      :type,
      :options,
      :options_display_names,
      :options_badge_colors,
      :operator,
      :value,
      :placeholder,
      searchable: true
    ]
  end

  defmodule Operations do
    @moduledoc false
    alias Noora.Filter.Filter

    @valid_actions [:change_value, :change_operator, :delete, :clear]

    def update_filters(current_filters, :change_value, params) do
      filter_id = params["payload_filter_id"]
      new_value = params["value"]

      Enum.map(current_filters, fn filter ->
        if filter.id == filter_id do
          %{filter | value: new_value}
        else
          filter
        end
      end)
    end

    def update_filters(current_filters, :change_operator, params) do
      filter_id = params["payload_filter_id"]

      Enum.map(current_filters, fn
        %Filter{id: ^filter_id} = filter ->
          case coerce_operator(params["value"], filter) do
            nil -> filter
            new_operator -> %{filter | operator: new_operator}
          end

        filter ->
          filter
      end)
    end

    def update_filters(current_filters, :delete, params) do
      filter_id = params["payload_filter_id"]
      Enum.reject(current_filters, &(&1.id == filter_id))
    end

    def update_filters(current_filters, :clear, params) do
      filter_ids = payload_filter_ids(params)
      Enum.reject(current_filters, &(&1.id in filter_ids))
    end

    def add_filter_to_query(filter_id, socket, params \\ nil) do
      params = params || URI.decode_query(socket.assigns.uri.query)
      filter = Enum.find(socket.assigns.available_filters, &(&1.id == filter_id))
      filter_params = encode_filters_to_query([filter])

      params |> Map.merge(filter_params) |> Map.drop(["before", "after"])
    end

    def update_filters_in_query(params, socket, query_params \\ nil) do
      query_params = query_params || URI.decode_query(socket.assigns.uri.query)

      current_filters =
        decode_filters_from_query(query_params, socket.assigns.available_filters)

      case coerce_action(params["type"]) do
        nil ->
          query_params

        :delete ->
          filter_id = params["payload_filter_id"]

          Map.drop(query_params, [
            "filter_#{filter_id}_op",
            "filter_#{filter_id}_val",
            # Reset pagination
            "before",
            "after"
          ])

        :clear ->
          filter_keys = Enum.flat_map(payload_filter_ids(params), &["filter_#{&1}_op", "filter_#{&1}_val"])
          # Reset pagination
          Map.drop(query_params, filter_keys ++ ["before", "after"])

        action ->
          updated_filters = update_filters(current_filters, action, params)
          filter_params = encode_filters_to_query(updated_filters)

          query_params
          |> Map.merge(filter_params)
          # Reset pagination
          |> Map.drop(["before", "after"])
      end
    end

    def to_flop_filter(%Filter{value: nil}), do: []
    def to_flop_filter(%Filter{value: ""}), do: []

    def to_flop_filter(%Filter{id: id, operator: operator, value: value, options_display_names: display_names})
        when is_map(display_names) and not is_nil(value) do
      option_key =
        display_names
        |> Enum.find(fn {_k, v} -> to_string(v) == to_string(value) end)
        |> case do
          {key, _} -> key
          nil -> value
        end

      [%{field: String.to_existing_atom(id), op: to_flop_operator(operator), value: option_key}]
    end

    def to_flop_filter(%Filter{field: field, operator: operator, value: value}) do
      [%{field: field, op: to_flop_operator(operator), value: value}]
    end

    def convert_filters_to_flop(filters) when is_list(filters) do
      Enum.flat_map(filters, &to_flop_filter/1)
    end

    defp to_flop_operator(:"!=~"), do: :not_ilike
    defp to_flop_operator(operator), do: operator

    def encode_filters_to_query(filters) when is_list(filters) do
      Enum.reduce(filters, %{}, fn filter, acc ->
        acc
        |> Map.put("filter_#{filter.id}_op", to_string(filter.operator))
        |> Map.put(
          "filter_#{filter.id}_val",
          if(is_nil(filter.value), do: "", else: to_string(filter.value))
        )
      end)
    end

    def decode_filters_from_query(params, available_filters) when is_map(params) and is_list(available_filters) do
      params
      |> extract_filter_ids()
      |> Enum.flat_map(&build_filter(&1, params, available_filters))
    end

    # Extract filter IDs from query parameters
    defp extract_filter_ids(params) do
      params
      |> Map.keys()
      |> Enum.filter(&String.starts_with?(&1, "filter_"))
      |> Enum.map(fn key ->
        Regex.run(~r/^filter_([^_]+(?:_[^_]+)*)_(?:op|val)$/, key, capture: :all_but_first)
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&List.first/1)
      |> Enum.uniq()
    end

    # Build a filter from ID, params, and available filters
    defp build_filter(id, params, available_filters) do
      with base_filter when not is_nil(base_filter) <-
             Enum.find(available_filters, &(&1.id == id)),
           op_str when not is_nil(op_str) <- params["filter_#{id}_op"],
           operator when not is_nil(operator) <- coerce_operator(op_str, base_filter) do
        val = normalize_value(params["filter_#{id}_val"])
        processed_val = coerce_option_value(val, base_filter)

        create_filter(base_filter, operator, processed_val)
      else
        _ -> []
      end
    end

    defp coerce_operator(op, filter) when is_atom(op) do
      if op in Noora.Filter.operators(filter), do: op
    end

    defp coerce_operator(op_str, filter) when is_binary(op_str) do
      Enum.find(Noora.Filter.operators(filter), fn op -> to_string(op) == op_str end)
    end

    defp coerce_operator(_, _), do: nil

    @doc """
    The ids of the filters an `update_filter` event acts on: the one filter of
    a change or delete, or every filter a `clear` removes.
    """
    def payload_filter_ids(%{"payload_filter_ids" => ids}), do: String.split(ids, ",", trim: true)
    def payload_filter_ids(%{"payload_filter_id" => id}) when is_binary(id), do: [id]
    def payload_filter_ids(_params), do: []

    defp coerce_action(action_str) do
      Enum.find(@valid_actions, fn action -> to_string(action) == action_str end)
    end

    defp normalize_value(nil), do: nil
    defp normalize_value(""), do: nil
    defp normalize_value(val), do: val

    defp coerce_option_value(nil, _), do: nil

    defp coerce_option_value(val, %{type: :option} = filter) do
      case Enum.find(filter.options, fn opt -> to_string(opt) == val end) do
        nil -> val
        opt -> opt
      end
    end

    defp coerce_option_value(val, %{type: :percentage}) do
      case Float.parse(val) do
        {float_val, ""} -> float_val
        _ -> val
      end
    end

    defp coerce_option_value(val, _), do: val

    defp create_filter(base_filter, operator, val) do
      if base_filter.type == :option && !is_nil(val) && !Enum.member?(base_filter.options, val) do
        []
      else
        [%{base_filter | operator: operator, value: val}]
      end
    end
  end

  attr(:available_filters, :list, required: true, doc: "List of available filters to choose from")
  attr(:active_filters, :list, required: true, doc: "List of currently active filters")
  attr(:id, :string, required: true, doc: "Unique ID for the dropdown")
  attr(:label, :string, default: "Filter", doc: "Label for the dropdown")

  attr(:all_used_label, :string,
    default: "All filters in use",
    doc: "Label of the disabled menu item the dropdown lists once every available filter is active"
  )

  attr(:on_select, :string,
    default: "add_filter",
    doc: "Event to trigger when a filter is selected"
  )

  attr(:rest, :global, doc: "Additional attributes")

  def filter_dropdown(assigns) do
    assigns =
      assign(assigns, :filtered_filters, filter_available_filters(assigns.available_filters, assigns.active_filters))

    # Once every filter is active the dropdown still opens, to a disabled item
    # saying why there is nothing left to add, so the toolbar keeps its shape.
    ~H"""
    <.dropdown
      :if={@available_filters != []}
      id={@id}
      label={@label}
      on_select={@on_select}
      {@rest}
    >
      <:icon><.filter /></:icon>
      <.menu_item
        :for={filter <- @filtered_filters}
        value={filter.id}
        label={filter.display_name}
      />
      <.menu_item
        :if={@filtered_filters == []}
        value="all-filters-in-use"
        label={@all_used_label}
        disabled
      />
    </.dropdown>
    """
  end

  defp filter_available_filters(available_filters, active_filters) do
    active_filter_ids = Enum.map(active_filters, & &1.id)
    Enum.reject(available_filters, fn filter -> filter.id in active_filter_ids end)
  end

  attr(:filter, Filter, required: true)

  def active_filter(assigns) do
    ~H"""
    <%!-- Chips slide into the gap a removed one leaves (NooraFilterChip). --%>
    <div
      id={@filter.id}
      class="noora-filter"
      phx-hook="NooraFilterChip"
      data-empty={is_nil(@filter.value)}
    >
      <span data-part="label">{@filter.display_name}</span>
      <div
        :if={length(operators(@filter)) > 1}
        id={"filter-#{@filter.id}-operator-dropdown"}
        phx-hook="NooraDropdown"
        data-part="dropdown"
        data-on-select="update_filter"
        data-close-on-select
        data-meta-type="change_operator"
        data-meta-payload_filter_id={@filter.id}
        data-positioning-offset-main-axis={8}
      >
        <div data-part="trigger">{operator_text(@filter.operator)}</div>
        <div data-part="positioner">
          <div class="noora-dropdown-content noora-menu-panel" data-part="content">
            <div data-part="items">
              <.menu_item
                :for={operator <- operators(@filter)}
                value={operator}
                label={operator_text(operator)}
              />
            </div>
          </div>
        </div>
      </div>
      <span :if={length(operators(@filter)) == 1} data-part="label">
        {operator_text(@filter.operator)}
      </span>
      <div
        :if={@filter.type === :option}
        id={"filter-#{@filter.id}-value-dropdown"}
        phx-hook="NooraDropdown"
        data-part="dropdown"
        data-on-select="update_filter"
        data-close-on-select
        data-meta-type="change_value"
        data-meta-payload_filter_id={@filter.id}
        data-positioning-offset-main-axis={8}
        data-filled={!is_nil(@filter.value)}
      >
        <div data-part="trigger" data-badge={not is_nil(badge_color(@filter, @filter.value))}>
          <.badge
            :if={badge_color(@filter, @filter.value)}
            label={get_display_value(@filter)}
            color={badge_color(@filter, @filter.value)}
            style="light-fill"
            size="medium"
          />
          <%= if is_nil(badge_color(@filter, @filter.value)) do %>
            {get_display_value(@filter)}
          <% end %>
        </div>
        <div data-part="positioner">
          <div class="noora-dropdown-content noora-menu-panel" data-part="content">
            <div :if={@filter.searchable} data-part="search">
              <input
                type="text"
                placeholder="Search..."
                data-part="search-input"
              />
            </div>
            <div data-part="items">
              <.menu_item
                :for={option <- @filter.options}
                value={option}
                label={option_label(@filter, option)}
              />
            </div>
          </div>
        </div>
      </div>
      <div
        :if={@filter.type !== :option}
        id={"filter-#{@filter.id}-value-popover"}
        phx-hook="NooraPopover"
        data-part="popover"
        data-positioning-placement="bottom-start"
        data-close-on-interact-outside
        data-close-on-escape
        data-filled={!is_nil(@filter.value)}
      >
        <div data-part="trigger">{get_display_value(@filter)}</div>
        <div data-part="positioner">
          <div data-part="content">
            <%!-- Applying closes the popup, as Cancel does. --%>
            <form
              id={"filter-#{@filter.id}-value-form"}
              phx-hook="NooraFilterValueForm"
              phx-submit={
                JS.push("update_filter")
                |> JS.dispatch("phx:close-popover",
                  detail: %{id: "filter-#{@filter.id}-value-popover"}
                )
              }
              autocomplete="off"
            >
              <input type="hidden" name="type" value="change_value" />
              <input type="hidden" name="payload_filter_id" value={@filter.id} />
              <div
                :if={@filter.type in [:number, :percentage]}
                id={"filter-#{@filter.id}-value-stepper"}
                phx-hook="NooraNumberStepper"
                data-part="stepper"
              >
                <.ghost_button
                  type="button"
                  variant="secondary"
                  size="medium"
                  data-step="down"
                  aria-label="Decrease"
                >
                  <.minus />
                </.ghost_button>
                <div data-part="value">
                  <input
                    id={"filter-#{@filter.id}-value-input"}
                    type="number"
                    name="value"
                    value={@filter.value}
                    placeholder="0"
                    min="0"
                    max={if @filter.type == :percentage, do: 100}
                    step={if @filter.type == :percentage, do: 0.1, else: 1}
                    aria-label={"Filter by #{@filter.display_name}"}
                    phx-hook="PlaceCursorAtEnd"
                  />
                  <span
                    id={"filter-#{@filter.id}-value-reels"}
                    data-part="reels"
                    phx-update="ignore"
                    aria-hidden="true"
                  ></span>
                </div>
                <.ghost_button
                  type="button"
                  variant="secondary"
                  size="medium"
                  data-step="up"
                  aria-label="Increase"
                >
                  <.plus />
                </.ghost_button>
              </div>
              <.text_input
                :if={@filter.type not in [:number, :percentage]}
                name="value"
                type="basic"
                value={@filter.value}
                placeholder={value_placeholder(@filter)}
                aria-label={"Filter by #{@filter.display_name}"}
                phx-hook="PlaceCursorAtEnd"
              />
              <div data-part="actions">
                <.button
                  type="button"
                  variant="secondary"
                  size="small"
                  label="Cancel"
                  phx-click={
                    JS.dispatch("phx:close-popover",
                      detail: %{id: "filter-#{@filter.id}-value-popover"}
                    )
                  }
                />
                <.button
                  type="submit"
                  size="small"
                  label="Apply"
                  disabled={is_nil(@filter.value) or String.trim(to_string(@filter.value)) == ""}
                />
              </div>
            </form>
          </div>
        </div>
      </div>
      <button
        data-part="delete-icon"
        phx-click="update_filter"
        phx-value-type="delete"
        phx-value-payload_filter_id={@filter.id}
      >
        <.trash />
      </button>
    </div>
    """
  end

  @doc """
  A button that removes every active filter at once, for after the active
  filters. It shows only while two or more filters are active and sends
  `update_filter` with type `clear` and the filters' comma-separated ids in
  `payload_filter_ids`, which `Operations` handles.
  """
  attr(:active_filters, :list, required: true, doc: "List of currently active filters")
  attr(:label, :string, default: "Clear filters", doc: "Label for the button")
  attr(:rest, :global, doc: "Additional attributes")

  def clear_filters(assigns) do
    ~H"""
    <.ghost_button
      :if={length(@active_filters) >= 2}
      type="button"
      variant="secondary"
      size="small"
      label={@label}
      phx-click="update_filter"
      phx-value-type="clear"
      phx-value-payload_filter_ids={Enum.map_join(@active_filters, ",", & &1.id)}
      {@rest}
    />
    """
  end

  def operators(%Filter{type: :option, operator: operator}) when operator in [:contains, :not_contains],
    do: [:contains, :not_contains]

  def operators(%Filter{type: type}), do: operators(type)

  def operators(:option), do: [:==, :!=]
  def operators(:text), do: [:==, :=~, :"!=~"]
  def operators(:number), do: [:==, :<, :>, :<=, :>=]
  def operators(:percentage), do: [:==, :<, :>, :<=, :>=]
  def operators(:list), do: [:=~, :"!=~"]

  def operator_text(:==), do: "is"
  def operator_text(:!=), do: "is not"
  def operator_text(:=~), do: "contains"
  def operator_text(:"!=~"), do: "does not contain"
  def operator_text(:contains), do: "contains"
  def operator_text(:not_contains), do: "does not contain"
  def operator_text(:<), do: "less than"
  def operator_text(:>), do: "greater than"
  def operator_text(:<=), do: "less than or equal to"
  def operator_text(:>=), do: "greater than or equal to"
  def operator_text(operator), do: to_string(operator)

  defp get_display_value(%Filter{value: nil}), do: "Enter value"

  defp get_display_value(%Filter{type: :option, value: value, options_display_names: display_names})
       when is_map(display_names) and not is_nil(value) do
    # Value could be an atom, integer, or string
    Map.get(display_names, value, value)
  end

  defp get_display_value(%Filter{value: value}), do: value

  defp option_label(%Filter{options_display_names: display_names}, option) when is_map(display_names),
    do: Map.get(display_names, option, to_string(option))

  defp option_label(_filter, option), do: to_string(option)

  defp badge_color(%Filter{options_badge_colors: colors}, option) when is_map(colors) and not is_nil(option),
    do: Map.get(colors, option)

  defp badge_color(_filter, _option), do: nil

  defp value_placeholder(%Filter{placeholder: placeholder}) when is_binary(placeholder), do: placeholder

  # Lowercases the name's first letter unless the name has other capitals,
  # so "Module" reads "Enter module" and "CI runner" stays as written.
  defp value_placeholder(%Filter{display_name: name}) do
    {first, rest} = String.next_grapheme(name)
    if rest == String.downcase(rest), do: "Enter #{String.downcase(first)}#{rest}", else: "Enter #{name}"
  end
end
