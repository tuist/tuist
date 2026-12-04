defmodule Noora.FilterTest do
  use ExUnit.Case, async: true

  alias Noora.Filter
  alias Noora.Filter.Operations

  require Phoenix.LiveViewTest

  test "text filter forms disable browser form-history suggestions" do
    html =
      Phoenix.LiveViewTest.render_component(&Filter.active_filter/1,
        filter: %Filter.Filter{
          id: "git_branch",
          field: :git_branch,
          display_name: "Branch",
          type: :text,
          operator: :=~,
          value: "main"
        }
      )

    assert html =~ ~r/<form(?=[^>]*phx-submit="[^"]*update_filter)(?=[^>]*autocomplete="off")[^>]*>/
  end

  test "text filter fields name the filter in their placeholder unless it sets one" do
    render = fn filter ->
      Phoenix.LiveViewTest.render_component(&Filter.active_filter/1,
        filter: struct(%Filter.Filter{id: "f", type: :text, operator: :==}, filter)
      )
    end

    assert render.(display_name: "Module name") =~ ~s(placeholder="Enter module name")
    assert render.(display_name: "CI runner") =~ ~s(placeholder="Enter CI runner")

    assert render.(display_name: "Module", placeholder: "e.g. AppCore") =~
             ~s(placeholder="e.g. AppCore")
  end

  test "number filters show their value in its unit, as their typed field reads it back" do
    # The same values and labels as js/filterNumber.test.js's formatNumber cases.
    chip = fn value, filter ->
      html =
        Phoenix.LiveViewTest.render_component(&Filter.active_filter/1,
          filter:
            struct(%Filter.Filter{id: "f", display_name: "Duration", type: :number, operator: :>, value: value}, filter)
        )

      [_, label] = Regex.run(~r/id="filter-f-value-popover".*?data-part="trigger">\s*([^<]+?)\s*</s, html)
      label
    end

    assert chip.("250", unit: :milliseconds) == "250 ms"
    assert chip.("1500", unit: :milliseconds) == "1.5 s"
    assert chip.("90000", unit: :milliseconds) == "1 min 30 s"
    assert chip.("3605000", unit: :milliseconds) == "1 h 5 s"
    assert chip.("300", unit: :seconds) == "5 min"
    assert chip.("1536", unit: :kilobytes) == "1.5 MB"
    assert chip.("1500", unit: :kilobytes) == "1500 KB"
    assert chip.("2048", unit: :megabytes) == "2 GB"
    assert chip.(95.5, type: :percentage) == "95.5%"
    assert chip.("1200", []) == "1200"
  end

  test "a number filter's field shows its value as text and submits the number" do
    html =
      Phoenix.LiveViewTest.render_component(&Filter.active_filter/1,
        filter: %Filter.Filter{
          id: "f",
          display_name: "Duration",
          type: :number,
          unit: :milliseconds,
          operator: :>,
          value: "90000"
        }
      )

    assert html =~ ~r/<div(?=[^>]*phx-hook="NooraFilterNumber")(?=[^>]*data-unit="milliseconds")[^>]*>/
    assert html =~ ~r/<input(?=[^>]*data-part="number-input")(?=[^>]*value="1 min 30 s")[^>]*>/
    assert html =~ ~s(<input type="hidden" name="value" value="90000">)
    refute html =~ "NooraNumberStepper"
  end

  test "the value popup's Apply button is disabled until the filter has a value" do
    apply_disabled? = fn value ->
      Phoenix.LiveViewTest.render_component(&Filter.active_filter/1,
        filter: %Filter.Filter{id: "f", display_name: "Module", type: :text, operator: :==, value: value}
      ) =~ ~r/<button(?=[^>]*type="submit")(?=[^>]*disabled)[^>]*>/
    end

    assert apply_disabled?.(nil)
    assert apply_disabled?.("  ")
    refute apply_disabled?.("AppCore")
  end

  test "clear filters shows only with two or more filters and names the filters it clears" do
    render = fn ids ->
      Phoenix.LiveViewTest.render_component(&Filter.clear_filters/1,
        active_filters: Enum.map(ids, &%Filter.Filter{id: &1, type: :text, operator: :==})
      )
    end

    refute render.(["git_branch"]) =~ "Clear filters"

    html = render.(["git_branch", "status"])
    assert html =~ "Clear filters"
    assert html =~ ~s(phx-value-payload_filter_ids="git_branch,status")
  end

  test "option filters show only their chosen value as a badge in its color" do
    render = fn value ->
      Phoenix.LiveViewTest.render_component(&Filter.active_filter/1,
        filter: %Filter.Filter{
          id: "status",
          display_name: "Status",
          type: :option,
          options: ["success", "failure", "skipped"],
          options_display_names: %{"success" => "Passed", "failure" => "Failed", "skipped" => "Skipped"},
          options_badge_colors: %{"success" => "success", "failure" => "destructive"},
          operator: :==,
          value: value
        }
      )
    end

    # The menu lists every option as plain text, so the chosen value is the only badge.
    badges = fn html -> Regex.scan(~r/class="noora-badge"[^>]*data-color="(\w+)"[^>]*>.*?<span>(\w+)<\/span>/s, html) end

    assert [[_, "destructive", "Failed"]] = badges.(render.("failure"))
    assert [] = badges.(render.("skipped"))
    assert [] = badges.(render.(nil))
  end

  test "the filter dropdown stays usable once every filter is active, listing a disabled item" do
    status = %Filter.Filter{id: "status", display_name: "Status", type: :option, options: []}
    branch = %Filter.Filter{id: "branch", display_name: "Branch", type: :text}

    render = fn available, active ->
      Phoenix.LiveViewTest.render_component(&Filter.filter_dropdown/1,
        id: "filters",
        available_filters: available,
        active_filters: active
      )
    end

    trigger = ~r/<button(?=[^>]*data-part="trigger")[^>]*>/
    all_used_item = ~r/<div(?=[^>]*data-value="all-filters-in-use")(?=[^>]*data-disabled)[^>]*>/

    some_left = render.([status, branch], [status])
    assert some_left =~ "Filter"
    refute some_left =~ "All filters in use"
    refute trigger |> Regex.run(some_left) |> hd() =~ "disabled"

    all_used = render.([status, branch], [status, branch])
    assert all_used =~ "All filters in use"
    assert all_used =~ all_used_item
    refute trigger |> Regex.run(all_used) |> hd() =~ "disabled"

    assert [] |> render.([]) |> String.trim() == ""
  end

  test "operator and value menus close when an item is picked" do
    # A menu left open through the re-render that a pick causes loses its
    # position and shows in the page's corner.
    html =
      Phoenix.LiveViewTest.render_component(&Filter.active_filter/1,
        filter: %Filter.Filter{id: "status", display_name: "Status", type: :option, options: ["a", "b"], operator: :==}
      )

    menus = Regex.scan(~r/<div(?=[^>]*phx-hook="NooraDropdown")[^>]*>/, html)
    closing = Regex.scan(~r/<div(?=[^>]*phx-hook="NooraDropdown")(?=[^>]*\sdata-close-on-select[\s=>])[^>]*>/, html)

    assert length(menus) == 2
    assert length(closing) == 2
  end

  describe "convert_filters_to_flop/1" do
    test "converts Noora negative text filters into Flop operators" do
      # When
      got =
        Operations.convert_filters_to_flop([
          %Filter.Filter{id: "module_name", field: :module_name, operator: :"!=~", value: "UITests"},
          %Filter.Filter{id: "status", field: :status, operator: :==, value: "success"}
        ])

      # Then
      assert [
               %{field: :module_name, op: :not_ilike, value: "UITests"},
               %{field: :status, op: :==, value: "success"}
             ] = got
    end
  end

  describe "decode_filters_from_query/2" do
    test "decodes custom tag operators for option filters" do
      available_filters = [
        %Filter.Filter{
          id: "custom_tags",
          field: :custom_tags,
          type: :option,
          options: ["nightly"],
          options_display_names: %{"nightly" => "nightly"},
          operator: :contains,
          value: nil
        }
      ]

      filters =
        Operations.decode_filters_from_query(
          %{"filter_custom_tags_op" => "contains", "filter_custom_tags_val" => "nightly"},
          available_filters
        )

      assert [%Filter.Filter{field: :custom_tags, operator: :contains, value: "nightly"}] = filters
    end

    test "drops filters whose operator is not supported by the filter" do
      available_filters = [custom_tags_filter()]

      filters =
        Operations.decode_filters_from_query(
          %{"filter_custom_tags_op" => "==", "filter_custom_tags_val" => "nightly"},
          available_filters
        )

      assert filters == []
    end
  end

  describe "update_filters_in_query/3" do
    test "clear removes only the named filters and resets pagination" do
      socket = %{assigns: %{available_filters: []}}

      query = %{
        "filter_git_branch_op" => "=~",
        "filter_git_branch_val" => "main",
        "filter_status_op" => "==",
        "filter_status_val" => "failure",
        "filter_module_op" => "==",
        "filter_module_val" => "AppCore",
        "sort" => "duration",
        "after" => "cursor"
      }

      assert Operations.update_filters_in_query(
               %{"type" => "clear", "payload_filter_ids" => "git_branch,status"},
               socket,
               query
             ) == %{"filter_module_op" => "==", "filter_module_val" => "AppCore", "sort" => "duration"}
    end
  end

  describe "update_filters/3" do
    test "does not update a filter with an unsupported operator" do
      filters =
        Operations.update_filters(
          [%{custom_tags_filter() | value: "nightly"}],
          :change_operator,
          %{"payload_filter_id" => "custom_tags", "value" => "=="}
        )

      assert [%Filter.Filter{operator: :contains, value: "nightly"}] = filters
    end
  end

  defp custom_tags_filter do
    %Filter.Filter{
      id: "custom_tags",
      field: :custom_tags,
      type: :option,
      options: ["nightly"],
      options_display_names: %{"nightly" => "nightly"},
      operator: :contains,
      value: nil
    }
  end
end
