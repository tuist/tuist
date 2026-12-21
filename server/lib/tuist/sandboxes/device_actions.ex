defmodule Tuist.Sandboxes.DeviceActions do
  @moduledoc """
  What a device action answers an agent: the input it sent and, with
  `then_describe`, the screen it left once it stopped changing, so an agent
  needs no tap, sleep and `describe-ui` round of its own.

  This module owns every decision about the screen: which element a label or
  identifier names (`matches/2`: visible, not under a sheet or the keyboard,
  copies of a remote view counted once, actionable ones first), when several
  matches, a disabled one or a covered one are refused, when the screen
  settled, and what `screen/2` shows. What runs on the device is primitives:
  read the tree, tap a point, swipe, type, press a key or a button, settle.

  A cloud simulator with a resident helper (`SimulatorHelper`) runs them one
  message each, 50 to 200 ms from here, so the find and settle loops run
  here. The helper has no modifier keys, so a `fill` selects the field's text
  and types over it with one script exec. Without a helper, or when it does
  not answer before anything was sent, the action runs as one batch of ops
  on the Mac (`Devices.batch/3`, `devices/batch.py`), whose `find` keeps the
  same rules in step, since every tree read there costs an exec.

  The screen (`screen/2`) is the tree reduced to what an agent decides on:
  `affordances`, the enabled elements it can act on, each with the exact
  `input` arguments that act on it; `disabled`, the ones it cannot yet; and
  `text`, what the screen says outside them.
  """
  alias Tuist.Sandboxes.Devices
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.SimulatorHelper

  # Keep in step with `devices/batch.py`, whose `find` decides what a label
  # names.
  @actionable %{
    ios:
      ~w(Button Link Cell TextField SecureTextField SearchField TextView TextArea Switch Toggle Slider Stepper CheckBox RadioButton PopUpButton MenuItem Tab ComboBox Incrementor DisclosureTriangle),
    android: ~w(Button ImageButton EditText CheckBox Switch RadioButton ToggleButton CompoundButton Spinner SeekBar)
  }
  # Elements that only group others; they draw nothing of their own.
  @containers ~w(Group Application GenericElement)
  @fields %{
    ios: ~w(TextField SecureTextField SearchField TextView TextArea),
    android: ~w(EditText)
  }
  @element_errors %{
    "element_not_found" => :element_not_found,
    "element_ambiguous" => :element_ambiguous,
    "element_disabled" => :element_disabled,
    "not_a_field" => :not_a_field,
    "element_covered" => :element_covered
  }
  @default_wait_seconds 5
  @max_wait_seconds 30
  @settle %{quiet_ms: 300, timeout_ms: 5000}
  @max_affordances 60
  @max_disabled 30
  @max_text 60
  @max_text_length 200
  @helper_timeout_ms 60_000
  # A helper reads the tree in 50 to 200 ms, so a find polls it often.
  @poll_ms 100
  # The keyboard comes up as a tapped field takes focus.
  @focus_ms 300

  @doc """
  Sends one input (`Devices.input/2`'s params, plus `fill`) and, with
  `then_describe`, answers the settled `screen` too. A tap or fill by `label`
  or `id` waits up to `wait_seconds` (default #{@default_wait_seconds}) for
  exactly one enabled element a tap reaches and refuses several, a disabled
  one or a covered one, listing them. `helper:` is the cloud simulator whose
  resident helper runs it, when it has one.
  """
  def input(%Sandbox{} = sandbox, params, opts \\ []) do
    cond do
      Devices.android?(sandbox) ->
        android_input(sandbox, params)

      # The helper can't pinch or rotate yet.
      helper = params["input"] not in ~w(pinch rotate) && helper(sandbox, opts[:helper]) ->
        case helper_input(helper, params) do
          {:error, :helper_unavailable} -> ios_input(sandbox, params)
          result -> result
        end

      true ->
        ios_input(sandbox, params)
    end
  end

  @doc """
  The device's screen: with `short`, only `screen/2`'s lists; otherwise the
  whole accessibility tree, read by the simulator's helper (`helper:`) when it
  has one and by `Devices.describe_ui/3` otherwise.
  """
  def describe(%Sandbox{} = sandbox, params, opts \\ []) do
    with {:ok, ui} <- read_ui(sandbox, helper(sandbox, opts[:helper]), params) do
      if params["short"] in [true, "true"],
        do: {:ok, %{device: ui.device, screen: screen(ui.elements, platform(sandbox))}},
        else: {:ok, ui}
    end
  end

  defp read_ui(sandbox, helper, params) do
    case helper && helper_tree(helper) do
      {:ok, device, tree} ->
        {:ok, %{device: device, elements: tree}}

      result when result in [nil, {:error, :helper_unavailable}] ->
        Devices.describe_ui(sandbox, params["device"], params["session"])

      error ->
        error
    end
  end

  defp helper(%Sandbox{} = host, %Simulator{platform: :ios, state: :ready, helper_port: port} = simulator)
       when is_integer(port), do: %{host: host, simulator: simulator}

  defp helper(_host, _simulator), do: nil

  # Reads are harmless, so until the input itself went out an unanswered
  # helper runs the whole action as a script instead (`input/3`).
  defp helper_input(helper, params) do
    with {:ok, op} <- input_op(params) do
      describe? = params["then_describe"] == true

      with {:ok, _device, before} <- if(describe?, do: helper_tree(helper), else: {:ok, nil, nil}),
           {:ok, device, element} <- helper_send(helper, op, params) do
        answer = Map.merge(%{input: params["input"], device: device}, if(element, do: %{element: element}, else: %{}))
        if describe?, do: with_screen(helper, answer, before), else: {:ok, answer}
      end
    end
  end

  defp with_screen(helper, answer, before) do
    with {:ok, screen} <- after_sent(helper_screen(helper, before)), do: {:ok, Map.put(answer, :screen, screen)}
  end

  defp helper_send(helper, %{op: "fill"} = op, params) do
    with {:ok, node, point} <- find(helper, op),
         :ok <- field(node, op),
         {:ok, device} <- helper_tap(helper, point) do
      # The text goes in by script: selecting it takes Cmd+A, which the helper lacks.
      Process.sleep(@focus_ms)
      replace = %{op: "replace_text", text: op.text, clear: present?(node["AXValue"])}

      with {:ok, answer} <- Devices.batch(helper.host, [replace], device: params["device"], session: params["session"]),
           {:ok, _} <- batch_result(answer),
           do: {:ok, device, summary(node)}
    end
  end

  defp helper_send(helper, %{op: "tap"} = op, _params) when is_map_key(op, :id) or is_map_key(op, :label) do
    with {:ok, node, point} <- find(helper, op),
         {:ok, device} <- helper_tap(helper, point),
         do: {:ok, device, summary(node)}
  end

  defp helper_send(helper, op, _params) do
    with {:ok, reply} <- helper_run(helper, [op]), do: {:ok, reply["device"], nil}
  end

  defp helper_tap(helper, %{"x" => x, "y" => y}) do
    case helper_run(helper, [%{op: "tap", x: x, y: y}]) do
      {:ok, reply} -> {:ok, reply["device"]}
      error -> error
    end
  end

  defp helper_screen(helper, before) do
    settle = Map.put(@settle, :op, "settle")

    with {:ok, %{"results" => [settled, %{"elements" => tree}]}} <- helper_run(helper, [settle, %{op: "describe_ui"}]) do
      {:ok,
       Map.merge(screen(tree, :ios), %{
         changed: signature(before) != signature(tree),
         settled: settled["settled"] == true,
         settle_ms: round(settled["ms"] || 0)
       })}
    end
  end

  # Once the input went out it must not run again as a script.
  defp after_sent({:error, :helper_unavailable}),
    do: {:error, {:simulator_failed, "The simulator's helper stopped answering after the input was sent."}}

  defp after_sent(result), do: result

  defp helper_tree(helper) do
    case helper_run(helper, [%{op: "describe_ui"}]) do
      {:ok, %{"results" => [%{"elements" => tree}]} = reply} when is_list(tree) -> {:ok, reply["device"], tree}
      {:ok, _reply} -> {:error, {:simulator_failed, "The sandbox sent no accessibility tree."}}
      error -> error
    end
  end

  defp helper_run(%{host: host, simulator: simulator}, ops) do
    case SimulatorHelper.run(simulator, host, ops, @helper_timeout_ms) do
      {:ok, %{"ok" => true} = reply} -> {:ok, reply}
      {:ok, %{"error" => error}} -> {:error, helper_error(error, simulator)}
      {:ok, _reply} -> {:error, {:simulator_failed, "The simulator's helper sent no result."}}
      {:error, _reason} = error -> error
    end
  end

  defp helper_error(%{"code" => "device_not_booted"}, simulator), do: {:device_not_booted, simulator.device_id}
  defp helper_error(%{"code" => "input_unavailable"}, _simulator), do: :input_unavailable
  # Text no US key types, or a button SimEngine lacks: the script sends it.
  defp helper_error(%{"code" => "unsupported"}, _simulator), do: :helper_unavailable

  defp helper_error(%{"code" => code, "message" => message}, _simulator) when code in ["invalid_op", "invalid_request"],
    do: {:invalid_input, message}

  defp helper_error(error, _simulator), do: {:simulator_failed, error["message"] || "The simulator's helper failed."}

  # Waits until exactly one enabled element a tap reaches has the selector's
  # label or identifier. Several on a screen that stopped changing are refused
  # at once; a disabled or covered one is waited on, since forms enable their
  # buttons as fields fill and sheets and the keyboard go away.
  defp find(helper, op) do
    find(helper, op, System.monotonic_time(:millisecond) + op.wait_ms, nil)
  end

  defp find(helper, op, deadline, previous) do
    with {:ok, _device, tree} <- helper_tree(helper) do
      {found, hidden} = matches(tree, op)
      current = signature(tree)

      cond do
        match?([_], found) and hd(found)["enabled"] != false ->
          {:ok, hd(found), center(hd(found), bounds(tree))}

        length(found) > 1 and current == previous ->
          ambiguous(found, op)

        System.monotonic_time(:millisecond) >= deadline ->
          refuse(found, hidden, op)

        true ->
          Process.sleep(@poll_ms)
          find(helper, op, deadline, current)
      end
    end
  end

  defp refuse(found, _hidden, op) when length(found) > 1, do: ambiguous(found, op)

  defp refuse([], [_ | _] = hidden, op),
    do:
      {:error,
       {:element_covered, "The #{selector_text(op)} is under a sheet or the keyboard.",
        Enum.map(Enum.take(hidden, 10), &summary/1)}}

  defp refuse([node], _hidden, op),
    do: {:error, {:element_disabled, "The #{selector_text(op)} is disabled.", [summary(node)]}}

  defp refuse([], [], op), do: {:error, {:element_not_found, "The screen has no #{selector_text(op)}.", []}}

  defp ambiguous(found, op),
    do:
      {:error,
       {:element_ambiguous, "The #{selector_text(op)} matches #{length(found)} elements.",
        Enum.map(Enum.take(found, 10), &summary/1)}}

  defp field(node, op) do
    cond do
      fillable?(node, :ios) ->
        :ok

      node["type"] in @fields.ios ->
        {:error, {:not_a_field, "The #{selector_text(op)} is a #{node["type"]} that only shows text.", [summary(node)]}}

      true ->
        {:error, {:not_a_field, "The #{selector_text(op)} is a #{node["type"]}, not a text field.", [summary(node)]}}
    end
  end

  # Text that only shows, such as a paragraph with links, reads as a TextArea
  # too, and typing into it does nothing: a field holding a link is not one.
  # (Its role description, "Group", does not tell: Messages' editable message
  # field has it as well.)
  defp fillable?(node, platform),
    do: node["type"] in @fields[platform] and not Enum.any?(all_elements(node["children"] || []), &(&1["type"] == "Link"))

  defp selector_text(%{id: id}), do: "element with the identifier #{JSON.encode!(id)}"
  defp selector_text(%{label: label}), do: "element with the label #{JSON.encode!(label)}"
  defp selector_text(%{x: x, y: y}), do: "text field at (#{x}, #{y})"

  # Keep in step with `devices/batch.py`'s `matches`: the outermost visible
  # elements whose label or identifier is exactly the selector's, split into
  # those a tap reaches and those under a sheet or the keyboard (`covers_for/3`).
  # A remote view (a system sheet) appears twice in AXe's tree, so copies with
  # the same type, label, identifier and frame are one element, and a button
  # and the text inside it share a label, so actionable ones count first.
  defp matches(tree, op) do
    context = %{platform: :ios, bounds: bounds(tree), covers: [], selected?: selected(op)}
    {found, hidden} = match_nodes(tree, context, false, {[], []})

    {found |> Enum.reverse() |> unique() |> prefer_actionable(),
     hidden |> Enum.reverse() |> unique() |> prefer_actionable()}
  end

  defp match_nodes(nodes, context, inside_match, acc) do
    overlays = Enum.map(nodes, &overlay(&1, context))

    nodes
    |> Enum.with_index(1)
    |> Enum.reduce(acc, fn {node, later}, {found, hidden} ->
      covers = covers_for(node, Enum.drop(overlays, later), context)

      hit =
        not inside_match and context.selected?.(node) and node["type"] != "Application" and
          visible?(node, context.bounds)

      acc =
        cond do
          not hit -> {found, hidden}
          covered?(node, %{context | covers: covers}) -> {found, [node | hidden]}
          true -> {[node | found], hidden}
        end

      match_nodes(node["children"] || [], %{context | covers: covers}, inside_match or hit, acc)
    end)
  end

  defp selected(%{id: id}), do: &(&1["AXUniqueId"] == id)
  defp selected(%{label: label}), do: &(&1["AXLabel"] == label)
  defp selected(%{x: x, y: y}), do: &(fillable?(&1, :ios) and contains?(&1, x, y))

  defp contains?(%{"frame" => %{"x" => left, "y" => top, "width" => w, "height" => h}}, x, y)
       when is_number(left) and is_number(top) and is_number(w) and is_number(h),
       do: x >= left and x <= left + w and y >= top and y <= top + h

  defp contains?(_node, _x, _y), do: false

  defp unique(nodes), do: Enum.uniq_by(nodes, &identity/1)

  defp prefer_actionable([_, _ | _] = nodes) do
    case Enum.filter(nodes, &(&1["type"] in @actionable.ios)) do
      [] -> nodes
      actionable -> actionable
    end
  end

  defp prefer_actionable(nodes), do: nodes

  defp summary(node) do
    %{
      "type" => node["type"],
      "label" => node["AXLabel"],
      "id" => node["AXUniqueId"],
      "value" => node["AXValue"],
      "enabled" => node["enabled"] != false,
      "frame" => node["frame"]
    }
  end

  defp batch_result(%{failed: nil} = answer), do: {:ok, answer}
  defp batch_result(answer), do: answer(answer, nil, false)

  defp ios_input(sandbox, params) do
    with {:ok, op} <- input_op(params) do
      describe? = params["then_describe"] == true
      ops = if describe?, do: [%{op: "describeUI"}, op, Map.put(@settle, :op, "settle"), %{op: "describeUI"}], else: [op]

      with {:ok, answer} <- Devices.batch(sandbox, ops, device: params["device"], session: params["session"]) do
        answer(answer, params["input"], describe?)
      end
    end
  end

  defp answer(%{failed: nil, device: device, results: results}, input, describe?) do
    base = Map.merge(%{input: input, device: device}, element(results))

    if describe? do
      [%{"tree" => before}, _input, settle, %{"tree" => after_tree}] = results

      {:ok,
       Map.put(
         base,
         :screen,
         Map.merge(screen(after_tree, :ios), %{
           changed: signature(before) != signature(after_tree),
           settled: settle["settled"],
           settle_ms: settle["waited_ms"]
         })
       )}
    else
      {:ok, base}
    end
  end

  defp answer(%{failed: index, results: results}, _input, _describe?) do
    failure = Enum.at(results, index)

    case Map.fetch(@element_errors, failure["error"]) do
      {:ok, reason} -> {:error, {reason, failure["message"], failure["matches"] || []}}
      :error -> {:error, failure_reason(failure)}
    end
  end

  # An image whose AXe predates pinch or rotate.
  defp failure_reason(%{"error" => "input_unavailable"}), do: :input_unavailable
  defp failure_reason(failure), do: {:simulator_failed, failure["message"] || ""}

  defp element(results) do
    case Enum.find(results, &Map.has_key?(&1, "element")) do
      %{"element" => element} -> %{element: element}
      nil -> %{}
    end
  end

  # Android's scripts keep their one-shot input; a described input reads the
  # screen until two reads agree, since there is no batch to settle in.
  defp android_input(sandbox, params) do
    cond do
      params["input"] == "fill" ->
        {:error, {:invalid_input, "`fill` is not available on Android emulators yet: tap the field, then type."}}

      params["input"] in ~w(pinch rotate) ->
        {:error, {:invalid_input, "`#{params["input"]}` is not available on Android emulators yet."}}

      params["then_describe"] == true ->
        with {:ok, before} <- Devices.describe_ui(sandbox, params["device"], params["session"]),
             {:ok, result} <- Devices.input(sandbox, params),
             {:ok, after_tree, settled, waited} <- android_settle(sandbox, params, System.monotonic_time(:millisecond)) do
          {:ok,
           Map.put(
             result,
             :screen,
             Map.merge(screen(after_tree, :android), %{
               changed: signature(before.elements) != signature(after_tree),
               settled: settled,
               settle_ms: waited
             })
           )}
        end

      true ->
        Devices.input(sandbox, params)
    end
  end

  defp android_settle(sandbox, params, started, previous \\ nil) do
    with {:ok, %{elements: tree}} <- Devices.describe_ui(sandbox, params["device"], params["session"]) do
      waited = System.monotonic_time(:millisecond) - started

      cond do
        previous != nil and signature(previous) == signature(tree) -> {:ok, tree, true, waited}
        waited >= @settle.timeout_ms -> {:ok, tree, false, waited}
        true -> android_settle(sandbox, params, started, tree)
      end
    end
  end

  defp input_op(params) do
    wait_ms = round(min(params["wait_seconds"] || @default_wait_seconds, @max_wait_seconds) * 1000)
    op(params["input"], selector(params), wait_ms, params)
  end

  defp op("tap", %{} = selector, wait_ms, _params), do: {:ok, Map.merge(%{op: "tap", wait_ms: wait_ms}, selector)}

  defp op("tap", nil, _wait_ms, p),
    do:
      valid(points?(p, ["x", "y"]), %{op: "tap", x: p["x"], y: p["y"]}, "A tap needs `x` and `y`, an `id` or a `label`.")

  defp op("fill", selector, wait_ms, p) do
    # Without an id or label, the text field at `x`/`y`, as `screen` offers a field that has neither.
    target = selector || (points?(p, ["x", "y"]) && %{x: p["x"], y: p["y"]})

    if target do
      valid(
        present?(p["text"]),
        Map.merge(%{op: "fill", wait_ms: wait_ms, text: p["text"]}, target),
        "A fill needs `text`, the field's new text."
      )
    else
      valid(false, nil, "A fill needs the field's `id`, `label`, or `x` and `y`.")
    end
  end

  defp op("swipe", _selector, _wait_ms, p),
    do:
      valid(
        points?(p, ["x", "y", "end_x", "end_y"]),
        %{op: "swipe", x: p["x"], y: p["y"], end_x: p["end_x"], end_y: p["end_y"]},
        "A swipe needs `x`, `y`, `end_x` and `end_y`."
      )

  defp op("type", _selector, _wait_ms, p),
    do: valid(present?(p["text"]), %{op: "type", text: p["text"]}, "Typing needs `text`.")

  defp op("key", _selector, _wait_ms, p),
    do:
      valid(
        is_integer(p["key"]) and p["key"] in 0..255,
        %{op: "key", key: p["key"]},
        "A key needs `key`, a HID usage code from 0 to 255, such as 40 for Return."
      )

  defp op("button", _selector, _wait_ms, p),
    do:
      valid(
        p["button"] in Devices.buttons(),
        %{op: "button", button: p["button"]},
        "A button needs `button`: one of #{Enum.join(Devices.buttons(), ", ")}."
      )

  defp op("pinch", _selector, _wait_ms, p) do
    scale = p["scale"]

    cond do
      not (is_number(scale) and scale >= 0.05 and scale <= 10 and scale != 1) ->
        valid(
          false,
          nil,
          "A pinch needs `scale`, the fingers' end distance over their start: above 1 zooms in, below 1 out."
        )

      p["x"] == nil and p["y"] == nil ->
        {:ok, %{op: "pinch", scale: scale}}

      true ->
        valid(
          points?(p, ["x", "y"]),
          %{op: "pinch", scale: scale, x: p["x"], y: p["y"]},
          "A pinch's center needs both `x` and `y`, or neither for the screen's center."
        )
    end
  end

  defp op("rotate", _selector, _wait_ms, p),
    do:
      valid(
        p["direction"] in ~w(left right),
        %{op: "rotate", direction: p["direction"]},
        "Rotating needs `direction`: left or right."
      )

  defp op(_input, _selector, _wait_ms, _params),
    do: valid(false, nil, "`input` is one of tap, fill, swipe, type, key, button, pinch or rotate.")

  defp valid(true, op, _message), do: {:ok, op}
  defp valid(false, _op, message), do: {:error, {:invalid_input, message}}

  defp selector(params) do
    cond do
      present?(params["id"]) -> %{id: params["id"]}
      present?(params["label"]) -> %{label: params["label"]}
      true -> nil
    end
  end

  defp present?(value), do: is_binary(value) and value != ""
  defp points?(params, keys), do: Enum.all?(keys, &(is_number(params[&1]) and params[&1] >= 0))

  @doc """
  The screen an agent decides on, from an accessibility tree in AXe's shape:
  `affordances` (enabled elements to act on, each with the `input` arguments
  that act on it: a `fill` for a text field, else a `tap`, by `id` when the
  screen has one element with it, else by `label` when only one actionable
  element has it, else by point), `disabled` and `text` (labels and values
  outside any of them, in tree order). Elements wholly off the screen, under
  a sheet or the keyboard (`covers_for/3`), and the keyboard's keys are left out;
  `keyboard` says the keyboard is up, so text goes in with `type`. `truncated`
  says a list was cut.
  """
  def screen(tree, platform \\ :ios) do
    context = %{platform: platform, bounds: bounds(tree), covers: []}
    found = collect(tree, context, %{actionable: [], text: [], keyboard: false})
    # A remote view (a system sign-in sheet) appears twice in AXe's tree.
    actionable = found.actionable |> Enum.reverse() |> Enum.uniq_by(&identity/1)
    {enabled, disabled} = Enum.split_with(actionable, &(&1["enabled"] != false))
    ids = tree |> all_elements() |> Enum.uniq_by(&identity/1) |> Enum.map(& &1["AXUniqueId"]) |> Enum.frequencies()
    labels = Enum.frequencies(Enum.map(actionable, & &1["AXLabel"]))
    text = found.text |> Enum.reverse() |> Enum.uniq() |> Enum.map(&String.slice(&1, 0, @max_text_length))

    %{
      affordances: enabled |> Enum.take(@max_affordances) |> Enum.map(&affordance(&1, context, ids, labels)),
      disabled: disabled |> Enum.take(@max_disabled) |> Enum.map(&brief/1),
      text: Enum.take(text, @max_text),
      keyboard: found.keyboard,
      truncated: length(enabled) > @max_affordances or length(disabled) > @max_disabled or length(text) > @max_text
    }
  end

  # Each node is covered by what the later siblings of it and of its ancestors
  # draw over the screen (`overlay/2`, `covers_for/3`). Lists build in reverse.
  defp collect(nodes, context, found) do
    overlays = Enum.map(nodes, &overlay(&1, context))

    nodes
    |> Enum.with_index(1)
    |> Enum.reduce(found, fn {node, later}, found ->
      covers = covers_for(node, Enum.drop(overlays, later), context)
      collect_node(node, %{context | covers: covers}, found)
    end)
  end

  defp collect_node(node, context, found) do
    children = node["children"] || []
    visible = visible?(node, context.bounds)

    cond do
      keyboard_keys?(node) ->
        %{found | keyboard: true}

      not visible and children == [] ->
        found

      visible and node["type"] in @actionable[context.platform] ->
        found = if covered?(node, context), do: found, else: %{found | actionable: [node | found.actionable]}
        # Controls inside a control (a switch in a cell) are affordances too;
        # their text belongs to the control.
        %{collect(children, context, found) | text: found.text}

      true ->
        collect(children, context, %{found | text: Enum.reverse(uncovered_text(node, context), found.text)})
    end
  end

  # Keep in step with `devices/batch.py`'s `overlay`. iOS draws a sheet, an
  # alert, a search view or the keyboard as a later layer that spans the
  # screen, over the layers before it (`covers_for/3`).
  # What covers a node: its ancestors' covers and, when it is itself a layer
  # spanning the screen, what later layers draw. A bar (a toolbar, a tab bar)
  # is drawn over the layers that follow it whatever its place in the tree:
  # Safari lists its start page, whose hidden tab bar sits at the top, after
  # the toolbar it lies under.
  defp covers_for(node, later, context) do
    if context.bounds && spans?(node, context.bounds),
      do: context.covers ++ Enum.concat(later),
      else: context.covers
  end

  # What such a layer covers is, for each of its surfaces (the outermost parts that do not span the screen, such as the
  # sheet's card or the keyboard), the box around its
  # elements other than groups. The box, not the elements: a sheet's
  # background is a group, and the rows under it showed through between its
  # controls. A layer with only a floating search bar covers only the bar.
  defp overlay(node, %{platform: :ios, bounds: {_width, _height} = bounds}) do
    if spans?(node, bounds),
      do: node |> surfaces(bounds) |> Enum.flat_map(&content_box(&1, bounds)),
      else: []
  end

  defp overlay(_node, _context), do: []

  defp surfaces(node, bounds) do
    if node["type"] in @containers and spans?(node, bounds),
      do: Enum.flat_map(node["children"] || [], &surfaces(&1, bounds)),
      else: [node]
  end

  defp content_box(node, {width, height} = bounds) do
    rects =
      for element <- all_elements([node]),
          element["type"] not in @containers,
          visible?(element, bounds),
          %{"x" => x, "y" => y, "width" => w, "height" => h} = element["frame"],
          do: {max(x, 0), max(y, 0), min(x + w, width), min(y + h, height)}

    case rects do
      [] ->
        []

      rects ->
        [
          {rects |> Enum.map(&elem(&1, 0)) |> Enum.min(), rects |> Enum.map(&elem(&1, 1)) |> Enum.min(),
           rects |> Enum.map(&elem(&1, 2)) |> Enum.max(), rects |> Enum.map(&elem(&1, 3)) |> Enum.max()}
        ]
    end
  end

  defp spans?(%{"frame" => %{"x" => x, "y" => y, "width" => w, "height" => h}}, {width, height})
       when is_number(x) and is_number(y) and is_number(w) and is_number(h),
       do: x <= 0.5 and y <= 0.5 and x + w >= width - 0.5 and y + h >= height - 0.5

  defp spans?(_node, _bounds), do: false

  # An element is covered when its center, where a tap lands, is.
  defp covered?(node, %{covers: covers, bounds: bounds}) do
    case midpoint(node, bounds) do
      {cx, cy} ->
        Enum.any?(covers, fn {left, top, right, bottom} -> cx >= left and cx <= right and cy >= top and cy <= bottom end)

      nil ->
        false
    end
  end

  # The keys of iOS's keyboard sit under `UIKeyboardLayoutStar ...`.
  defp keyboard_keys?(node), do: String.starts_with?(node["AXUniqueId"] || "", "UIKeyboardLayout")

  defp uncovered_text(node, context), do: if(covered?(node, context), do: [], else: own_text(node))

  defp own_text(%{"type" => "Application"}), do: []

  defp own_text(node) do
    [node["AXLabel"], node["AXValue"]]
    |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
    |> Enum.uniq()
  end

  defp affordance(node, context, ids, labels) do
    node
    |> brief()
    |> Map.put(:input, Map.merge(%{"input" => action(node, context.platform)}, target(node, context.bounds, ids, labels)))
  end

  defp action(node, platform), do: if(fillable?(node, platform), do: "fill", else: "tap")

  defp target(node, bounds, ids, labels) do
    id = node["AXUniqueId"]
    label = node["AXLabel"]

    cond do
      present?(id) and ids[id] == 1 -> %{"id" => id}
      present?(label) and labels[label] == 1 -> %{"label" => label}
      true -> center(node, bounds)
    end
  end

  defp center(node, bounds) do
    case midpoint(node, bounds) do
      {x, y} -> %{"x" => Float.round(x * 1.0, 1), "y" => Float.round(y * 1.0, 1)}
      nil -> %{}
    end
  end

  # Where a tap on the element lands: the middle of its part on the screen,
  # so a text taller than the screen is tapped where it shows.
  defp midpoint(%{"frame" => %{"x" => x, "y" => y, "width" => w, "height" => h}}, bounds)
       when is_number(x) and is_number(y) and is_number(w) and is_number(h) do
    {left, top, right, bottom} =
      case bounds do
        {width, height} -> {max(x, 0), max(y, 0), min(x + w, width), min(y + h, height)}
        nil -> {x, y, x + w, y + h}
      end

    {(left + right) / 2, (top + bottom) / 2}
  end

  defp midpoint(_node, _bounds), do: nil

  defp brief(node) do
    %{type: node["type"], label: node["AXLabel"], id: node["AXUniqueId"], value: node["AXValue"]}
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Map.new()
  end

  defp identity(node) do
    frame = node["frame"] || %{}
    {node["type"], node["AXLabel"], node["AXUniqueId"], Enum.map(~w(x y width height), &round(frame[&1] || 0))}
  end

  defp all_elements(nodes), do: Enum.flat_map(nodes, &[&1 | all_elements(&1["children"] || [])])

  defp bounds([%{"frame" => %{"width" => width, "height" => height}} | _]) when width > 0 and height > 0,
    do: {width, height}

  defp bounds(_tree), do: nil

  defp visible?(%{"frame" => %{"x" => x, "y" => y, "width" => width, "height" => height}}, bounds)
       when is_number(width) and is_number(height) and width > 0 and height > 0 do
    case bounds do
      {screen_width, screen_height} -> x < screen_width and y < screen_height and x + width > 0 and y + height > 0
      nil -> true
    end
  end

  defp visible?(_node, _bounds), do: false

  # What a change of screen is: labels, values, enabled states and whole-point
  # frames. Key order and sub-point jitter between reads are not changes.
  defp signature(nodes) do
    Enum.map(nodes, fn node ->
      frame = node["frame"] || %{}

      {node["type"], node["AXLabel"], node["AXUniqueId"], node["AXValue"], node["enabled"],
       Enum.map(~w(x y width height), &round(frame[&1] || 0)), signature(node["children"] || [])}
    end)
  end

  defp platform(sandbox), do: if(Devices.android?(sandbox), do: :android, else: :ios)
end
