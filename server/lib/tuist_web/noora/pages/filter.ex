defmodule TuistWeb.Noora.Pages.Filter do
  @moduledoc false
  use TuistWeb.Noora.Page,
    title: "Filter",
    description: "Narrows a list or table with filters people add, edit, and remove.",
    components: [{Noora.Filter, :filter_dropdown}, {Noora.Filter, :active_filter}, {Noora.Filter, :clear_filters}],
    guidelines: [
      "Describe each filter with a `Noora.Filter.Filter` struct. Its `type` sets the operators: `:option` offers is and is not, `:text` adds contains and does not contain, and `:number` compares values.",
      "Pass the same `available_filters` and `active_filters` to the filter dropdown. It lists only filters that are not active yet, and once all of them are, it opens to a disabled All filters in use item, or your `all_used_label`.",
      "Render an `active_filter` for each active filter, next to the dropdown or in a row above the table they filter, and end the row with `clear_filters`, which shows once two or more filters are active and removes them all.",
      "Keep filters in the URL. `Noora.Filter.Operations` encodes them as `filter_<id>_op` and `filter_<id>_val` query parameters and decodes them back into structs.",
      "Handle the `add_filter` event from the dropdown, or the event you pass as `on_select`, and the `update_filter` event that active filters send when their operator or value changes or when they are removed.",
      "Option filters' value menus have a search input. Set `searchable: false` on filters with a short, fixed set of options, such as statuses, so their menu is a plain list.",
      "Give number filters the `unit` their value is in, such as `:milliseconds` for a duration stored in milliseconds. People then type values with units, such as 90s, 1h 30m, or 2 MB, pick what the text means from suggestions, and see the value on the chip the same way. The value stays a number in the filter's unit, so queries don't change."
    ]

  alias Noora.Filter.Filter
  alias Noora.Filter.Operations

  @try_it_filters [
    %Filter{
      id: "status",
      display_name: "Status",
      searchable: false,
      type: :option,
      options: ["success", "failure", "skipped"],
      options_display_names: %{"success" => "Passed", "failure" => "Failed", "skipped" => "Skipped"},
      options_badge_colors: %{
        "success" => "success",
        "failure" => "destructive",
        "skipped" => "neutral"
      },
      operator: :==
    },
    %Filter{
      id: "scheme",
      display_name: "Scheme",
      type: :option,
      options: ["App", "AppTests", "Core", "CoreTests", "Networking", "NetworkingTests"],
      options_display_names: %{},
      operator: :==
    },
    %Filter{
      id: "git_branch",
      display_name: "Branch",
      type: :text,
      operator: :=~
    },
    %Filter{
      id: "duration_seconds",
      display_name: "Duration",
      type: :number,
      unit: :seconds,
      operator: :>
    }
  ]

  # Every example reacts to its filters' events, so people can edit them.
  # Try it starts without filters, so the dropdown offers all of them and
  # each one picked adds a pill to the row below it. Filter ids are element
  # ids, so they differ from example to example.
  @impl true
  def example_assigns do
    %{
      "try-it" => %{available_filters: @try_it_filters, active_filters: []},
      "types" => %{
        active_filters: [
          %Filter{
            id: "test_status",
            display_name: "Status",
            searchable: false,
            type: :option,
            options: ["success", "failure", "skipped"],
            options_display_names: %{"success" => "Passed", "failure" => "Failed", "skipped" => "Skipped"},
            options_badge_colors: %{"success" => "success", "failure" => "destructive", "skipped" => "neutral"},
            operator: :==,
            value: "failure"
          },
          %Filter{id: "branch", display_name: "Branch", type: :text, operator: :=~, value: "main"},
          %Filter{
            id: "build_duration",
            display_name: "Duration",
            type: :number,
            unit: :seconds,
            operator: :>,
            value: "300"
          }
        ]
      },
      "without-a-value" => %{
        active_filters: [
          %Filter{
            id: "environment",
            display_name: "Environment",
            type: :option,
            options: ["ci", "local"],
            options_display_names: %{"ci" => "CI", "local" => "Local"},
            operator: :==
          },
          %Filter{id: "module_name", display_name: "Module", type: :text, operator: :==, placeholder: "e.g. AppCore"}
        ]
      }
    }
  end

  # What an app's LiveView does with the events, except that it keeps the
  # filters in its URL (see the guidelines) instead of in assigns.
  @impl true
  def handle_example_event("add_filter", %{"value" => id}, %{available_filters: _} = assigns) do
    case Enum.find(assigns.available_filters, &(&1.id == id)) do
      nil -> assigns
      filter -> %{assigns | active_filters: assigns.active_filters ++ [filter]}
    end
  end

  # A map rather than String.to_existing_atom/1: the action atoms exist only once
  # Noora.Filter.Operations is loaded, which a fresh test node may not have done yet.
  @update_actions %{
    "change_value" => :change_value,
    "change_operator" => :change_operator,
    "delete" => :delete,
    "clear" => :clear
  }

  def handle_example_event("update_filter", %{"type" => type} = params, assigns) when is_map_key(@update_actions, type) do
    active_filters =
      assigns.active_filters
      |> Operations.update_filters(Map.fetch!(@update_actions, type), params)
      # Applying an empty field clears the value, as decoding it from a URL would.
      |> Enum.map(fn
        %{value: ""} = filter -> %{filter | value: nil}
        filter -> filter
      end)

    %{assigns | active_filters: active_filters}
  end

  def handle_example_event(_event, _params, assigns), do: assigns

  example "Try it",
    layout: :rows,
    description:
      "Pick filters from the dropdown, then change their operators and values or remove them. Status picks a value from a plain list, since its statuses are few and fixed, and shows it as a badge in the color `options_badge_colors` gives it, Scheme lists more options to search, Branch takes text, and Duration reads typed durations such as 90s or 1h 30m and compares them with operators such as greater than. The dropdown lists only the filters that aren't active yet, and a disabled All filters in use item once they all are." do
    ~H"""
    <.filter_dropdown
      id="filter-try-it"
      available_filters={@available_filters}
      active_filters={@active_filters}
    />
    <div>
      <.active_filter :for={filter <- @active_filters} filter={filter} />
      <.clear_filters active_filters={@active_filters} />
    </div>
    """
  end

  example "Types",
    description:
      "Option filters pick a value from a menu, with a search input unless the filter sets `searchable: false`, and `options_badge_colors` shows the chosen value as a badge for values people recognize by color, such as statuses. Text and number filters take a value in a popup, and number filters compare it with operators such as greater than." do
    ~H"""
    <.active_filter :for={filter <- @active_filters} filter={filter} />
    <.clear_filters active_filters={@active_filters} />
    """
  end

  example "Without a value",
    description:
      "Until a value is set, the filter has a dashed border and shows Enter value. A text filter's field reads Enter and its name, such as Enter module, unless the filter sets a `placeholder`, like this Module filter's e.g. AppCore." do
    ~H"""
    <.active_filter :for={filter <- @active_filters} filter={filter} />
    <.clear_filters active_filters={@active_filters} />
    """
  end
end
