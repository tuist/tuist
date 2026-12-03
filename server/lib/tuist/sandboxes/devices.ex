defmodule Tuist.Sandboxes.Devices do
  @moduledoc """
  The devices of a sandbox and its screen, for agents that reach the sandbox
  only through MCP: list, boot and capture devices, install and launch an app
  built in the sandbox, and open a URL.

  Today a device is an iOS (or other Apple platform) simulator on a macOS
  sandbox. The contract is named for devices so Android emulators can join it
  later as another `platform`; until then a Linux sandbox answers
  `:devices_unsupported`.

  Each action runs one fixed script with `Sandboxes.exec/3`, which resumes a
  paused sandbox first. The caller's values (device, app ID, path, URL) reach
  the script only as environment variables, never as shell text, so none of
  this is a general `exec`. The scripts answer failures the caller can act on
  with their own exit statuses, which become the reasons
  `Tuist.Sandboxes.Query.error/1` describes.

  `tuist sandbox screenshot` (`cli/Sources/TuistSandboxCommand`) captures the
  same way but keeps the full-size PNG; here the image is scaled to at most
  1600 pixels on its longer side and sent as a JPEG, since it goes into the
  agent's context and the synchronous exec caps stdout at 1 MiB.
  """
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Sandbox

  @unsupported 3
  @not_booted 4
  @device_not_found 5
  @app_not_found 6
  @input_unavailable 7
  @element_not_found 8
  @buttons ~w(home lock side-button siri apple-pay)
  @max_side 1600
  @boot_wait_seconds 40

  @prelude """
  set -u
  [ "$(uname)" = Darwin ] || exit #{@unsupported}
  """

  # simctl waits a long time for the screen of a device that is not booted
  # before it fails, so the capture checks first. A device matches by its
  # whole name or UDID: `iPhone 1` must not match `iPhone 17`.
  @require_booted """
  booted="$(xcrun simctl list devices booted | grep '(Booted)')"
  if [ "$TUIST_DEVICE" = booted ]; then [ -n "$booted" ] || exit #{@not_booted}
  else printf '%s\\n' "$booted" | grep -qF -e "    $TUIST_DEVICE (" -e "($TUIST_DEVICE)" || exit #{@not_booted}; fi
  """

  @screenshot_script @prelude <>
                       """
                       png="$(mktemp /tmp/tuist-screenshot.XXXXXX)"; jpg="$png.jpg"
                       trap 'rm -f "$png" "$jpg"' EXIT
                       if [ "$TUIST_TARGET" = screen ]; then
                         screencapture -x -t png "$png" >&2 || exit 1
                       else
                       #{@require_booted}  xcrun simctl io "$TUIST_DEVICE" screenshot --type=png "$png" >&2 || exit 1
                       fi
                       sips -Z #{@max_side} -s format jpeg -s formatOptions 80 "$png" --out "$jpg" >&2 || exit 1
                       sips -g pixelWidth -g pixelHeight "$jpg" | awk '/pixelWidth/ {w=$2} /pixelHeight/ {h=$2} END {print w, h}'
                       base64 < "$jpg"
                       """

  @list_script @prelude <> "xcrun simctl list devices available -j\n"

  @boot_script @prelude <>
                 """
                 xcrun simctl list devices available | grep -qF -e "    $TUIST_DEVICE (" -e "($TUIST_DEVICE)" || exit #{@device_not_found}
                 out="$(xcrun simctl boot "$TUIST_DEVICE" 2>&1)" || case "$out" in *"current state: Booted"*) ;; *) echo "$out" >&2; exit 1 ;; esac
                 open -a "$(xcode-select -p)/Applications/Simulator.app" >/dev/null 2>&1 || true
                 for _ in $(seq #{@boot_wait_seconds}); do
                   xcrun simctl list devices | grep -F -e "    $TUIST_DEVICE (" -e "($TUIST_DEVICE)" | grep -q '(Booted)' && break
                   sleep 1
                 done
                 xcrun simctl list devices available -j
                 """

  @launch_script @prelude <>
                   @require_booted <>
                   """
                   app="${TUIST_APP_ID:-}"
                   if [ -n "${TUIST_APP_PATH:-}" ]; then
                     [ -d "$TUIST_APP_PATH" ] || exit #{@app_not_found}
                     xcrun simctl install "$TUIST_DEVICE" "$TUIST_APP_PATH" >&2 || exit 1
                     [ -n "$app" ] || app="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TUIST_APP_PATH/Info.plist")" || exit 1
                   fi
                   xcrun simctl get_app_container "$TUIST_DEVICE" "$app" >/dev/null 2>&1 || exit #{@app_not_found}
                   xcrun simctl launch --terminate-running-process "$TUIST_DEVICE" "$app" >&2 || exit 1
                   printf '%s' "$app"
                   """

  @open_url_script @prelude <> @require_booted <> ~s(xcrun simctl openurl "$TUIST_DEVICE" "$TUIST_URL" >&2 || exit 1\n)

  # AXe (installed by infra/runner-image) needs a UDID for every command, so
  # the device, `booted` or a booted device's whole name or UDID, resolves to
  # one first. Images built before it answer `input_unavailable`.
  @resolve_udid """
  axe=/opt/axe/axe
  [ -x "$axe" ] || exit #{@input_unavailable}
  udid="$(xcrun simctl list devices booted | sed -nE 's/^ +(.*) \\(([0-9A-F-]{36})\\) \\(Booted\\).*/\\1|\\2/p' | while IFS='|' read -r name id; do
    if [ "$TUIST_DEVICE" = booted ] || [ "$TUIST_DEVICE" = "$name" ] || [ "$TUIST_DEVICE" = "$id" ]; then echo "$id"; break; fi
  done)"
  [ -n "$udid" ] || exit #{@not_booted}
  """

  # One input per call. Text goes through stdin, never the command line; a
  # tap by label or ID waits up to 5 seconds for the element to appear.
  @input_script @prelude <>
                  @resolve_udid <>
                  """
                  run() { out="$("$axe" --output json "$@" --udid "$udid" 2>&1)" && return 0
                    case "$out" in *'"elementNotFound"'*) exit #{@element_not_found} ;; esac
                    printf '%s\\n' "$out" >&2; exit 1; }
                  case "$TUIST_INPUT" in
                    tap)
                      if [ -n "${TUIST_ID:-}" ]; then run tap --id "$TUIST_ID" --wait-timeout 5
                      elif [ -n "${TUIST_LABEL:-}" ]; then run tap --label "$TUIST_LABEL" --wait-timeout 5
                      else run tap -x "$TUIST_X" -y "$TUIST_Y"; fi ;;
                    swipe) run swipe --start-x "$TUIST_X" --start-y "$TUIST_Y" --end-x "$TUIST_END_X" --end-y "$TUIST_END_Y" ;;
                    type)
                      out="$(printf '%s' "$TUIST_TEXT" | "$axe" --output json type --stdin --udid "$udid" 2>&1)" || { printf '%s\\n' "$out" >&2; exit 1; } ;;
                    key) run key "$TUIST_KEY" ;;
                    button) run button "$TUIST_BUTTON" ;;
                    *) exit 1 ;;
                  esac
                  printf '%s' "$udid"
                  """

  # Reading the tree fails for a moment while an app launches or a screen
  # changes ("No translation object returned"), as it did twice on a busy
  # production Mac on 2026-12-02, so the read gets three tries a second apart.
  @describe_ui_script @prelude <>
                        @resolve_udid <>
                        """
                        for attempt in 1 2 3; do
                          tree="$("$axe" describe-ui --minimal-keys --udid "$udid")" && { printf '%s\\n%s' "$udid" "$tree"; exit 0; }
                          sleep 1
                        done
                        exit 1
                        """

  # The compilation cache proxy's launch agent ran at login, before the Mac
  # had a Tuist session (its snapshot's build removes the one it stored), and
  # `tuist cache-proxy` exits cleanly when signed out, so nothing restarts it:
  # the session's first build then compiled from scratch beside the store the
  # snapshot holds (166 s and 2,231 Swift compiles against 14 s and 13 with
  # the proxy, measured 2026-12-01). This command's identity signs the CLI in
  # (`tuist auth token` stores the session, as any token lookup does) and the
  # agent starts on it. A running proxy is left alone. The identity is the
  # Mac's creator's, so it never exceeds their cache access; without any, the
  # command gets no credential and the proxy stays stopped.
  @start_cache_proxy_script """
  target="$HOME/.local/state/tuist/cas-launch-target.json"
  if [ -n "${TUIST_OIDC_TOKEN:-}" ] && [ -f "$target" ]; then
    tuist="$(/usr/bin/plutil -extract executable raw -o - "$target" 2>/dev/null || true)"
    if [ -x "$tuist" ] && "$tuist" auth token >/dev/null 2>&1; then
      launchctl kickstart "gui/$(id -u)/tuist.cas-proxy" >/dev/null 2>&1 || true
    fi
  fi
  """

  # The image's newest Pro iPhone (iPhone 18 Pro on Xcode 27.2), else its
  # first iPhone.
  @background_boot_script @prelude <>
                            @start_cache_proxy_script <>
                            """
                            available="$(xcrun simctl list devices available)"
                            device="$(printf '%s\\n' "$available" | sed -nE 's/^ +iPhone ([0-9]+) Pro \\(([0-9A-F-]{36})\\).*/\\1 \\2/p' | sort -rn | head -1 | cut -d' ' -f2)"
                            [ -n "$device" ] || device="$(printf '%s\\n' "$available" | sed -nE 's/^ +iPhone.* \\(([0-9A-F-]{36})\\).*/\\1/p' | head -1)"
                            [ -n "$device" ] || exit #{@device_not_found}
                            xcrun simctl boot "$device" || exit 1
                            xcrun simctl bootstatus "$device" -b >/dev/null
                            """

  @doc false
  def screenshot_script, do: @screenshot_script

  @doc """
  The available devices, each with its `id` (a simulator's UDID), `name`,
  `platform` (such as `ios`), `runtime` (such as `iOS 27.2`) and `state`
  (`Booted`, `Shutdown`, `Booting`).
  """
  def list(%Sandbox{} = sandbox) do
    with {:ok, stdout} <- run(sandbox, @list_script, %{}), do: devices(stdout)
  end

  @doc """
  Boots the device named by `device` (a name or ID) and opens the Simulator
  app, waiting up to #{@boot_wait_seconds} seconds for it to finish booting.
  Booting a booted one succeeds. Returns the device, whose `state` is still
  `Booting` when it took longer.
  """
  def boot(%Sandbox{} = sandbox, device) do
    with {:ok, stdout} <- run(sandbox, @boot_script, %{"TUIST_DEVICE" => device}, @boot_wait_seconds + 15, device),
         {:ok, devices} <- devices(stdout) do
      case Enum.find(devices, &(&1.id == device)) || Enum.find(devices, &(&1.name == device)) do
        nil -> {:error, {:device_not_found, device}}
        found -> {:ok, found}
      end
    end
  end

  @doc """
  Starts booting the image's newest Pro iPhone as a sandbox command and
  answers at once, so a Mac a session builds on has a booted simulator by
  the time its first build ends instead of booting one cold after it: a
  first boot took 20–28 seconds until ready and the Mac stayed busy for
  about a minute after (measured on Xcode 27.2, 2026-11).

  Before that it starts the compilation cache proxy, signed in with the CI
  grant the Mac's snapshot was built with, bounded by the cache access of
  `created_by`, who created the Mac (`{:repository_mac, created_by}`, see
  `Tuist.Sandboxes.CommandCredentials`).
  """
  def boot_in_background(%Sandbox{platform: :darwin} = sandbox, created_by) do
    # It boots the simulator while the repository's setup runs.
    Commands.start(sandbox, %{
      command: "/bin/bash",
      args: ["-c", @background_boot_script],
      timeout_ms: to_timeout(minute: 5),
      started_by: {:repository_mac, created_by},
      await_setup: false
    })
  end

  @doc """
  Launches the app with `app_id` (an iOS bundle ID) on `device` (default: the
  booted one), installing it first from `app_path`, an `.app` in the sandbox,
  when given. A running copy is restarted. Returns the app ID it launched.
  """
  def launch(%Sandbox{} = sandbox, opts) do
    env = %{
      "TUIST_DEVICE" => opts[:device] || "booted",
      "TUIST_APP_ID" => opts[:app_id] || "",
      "TUIST_APP_PATH" => opts[:app_path] || ""
    }

    with {:ok, app_id} <- run(sandbox, @launch_script, env, 120, opts[:device]),
         do: {:ok, %{app_id: app_id, device: env["TUIST_DEVICE"]}}
  end

  @doc "Opens `url` (a web page or the app's deep link) on `device` (default: the booted one)."
  def open_url(%Sandbox{} = sandbox, url, device \\ nil) do
    env = %{"TUIST_DEVICE" => device || "booted", "TUIST_URL" => url}
    with {:ok, _} <- run(sandbox, @open_url_script, env, 60, device), do: {:ok, %{url: url, device: env["TUIST_DEVICE"]}}
  end

  @doc false
  def input_script, do: @input_script

  @doc """
  Sends one input to `device` (default: the booted one) with AXe: `tap` at
  `x`/`y` points, or on the element with accessibility `id` or `label`;
  `swipe` from `x`/`y` to `end_x`/`end_y`; `type` of `text`; `key` (a HID
  usage code, such as 40 for Return); or `button` (`home`, `lock`,
  `side-button`, `siri`, `apple-pay`). Coordinates are points, the units the
  accessibility tree's frames use, not screenshot pixels. Returns the input
  and the device's UDID.
  """
  def input(%Sandbox{} = sandbox, params) do
    with {:ok, env} <- input_env(params),
         {:ok, udid} <- run(sandbox, @input_script, env, 60, params["device"]) do
      {:ok, %{input: params["input"], device: udid}}
    end
  end

  @doc """
  The accessibility tree of `device` (default: the booted one): each element's
  label, identifier, value, frame (in points), role and type, with its
  children. Returns the device's UDID and the root `elements`.
  """
  def describe_ui(%Sandbox{} = sandbox, device \\ nil) do
    env = %{"TUIST_DEVICE" => device || "booted"}

    with {:ok, stdout} <- run(sandbox, @describe_ui_script, env, 60, device),
         [udid, json] <- String.split(stdout, "\n", parts: 2),
         {:ok, elements} <- decode_elements(json) do
      {:ok, %{device: udid, elements: elements}}
    else
      {:error, _reason} = error -> error
      _ -> {:error, {:simulator_failed, "The sandbox sent no accessibility tree."}}
    end
  end

  defp decode_elements(json) do
    case JSON.decode(json) do
      {:ok, elements} when is_list(elements) -> {:ok, elements}
      {:ok, %{} = element} -> {:ok, [element]}
      _ -> :error
    end
  end

  defp input_env(params) do
    base = %{"TUIST_DEVICE" => params["device"] || "booted", "TUIST_INPUT" => params["input"]}

    case input_env(params["input"], params) do
      {:ok, env} -> {:ok, Map.merge(base, env)}
      {:error, message} -> {:error, {:invalid_input, message}}
    end
  end

  defp input_env("tap", params) do
    cond do
      present?(params["id"]) -> {:ok, %{"TUIST_ID" => params["id"]}}
      present?(params["label"]) -> {:ok, %{"TUIST_LABEL" => params["label"]}}
      points?(params, ["x", "y"]) -> {:ok, points(params, x: "x", y: "y")}
      true -> {:error, "A tap needs `x` and `y`, an `id` or a `label`."}
    end
  end

  defp input_env("swipe", params) do
    if points?(params, ["x", "y", "end_x", "end_y"]),
      do: {:ok, points(params, x: "x", y: "y", end_x: "end_x", end_y: "end_y")},
      else: {:error, "A swipe needs `x`, `y`, `end_x` and `end_y`."}
  end

  defp input_env("type", params) do
    if present?(params["text"]), do: {:ok, %{"TUIST_TEXT" => params["text"]}}, else: {:error, "Typing needs `text`."}
  end

  defp input_env("key", %{"key" => key}) when is_integer(key) and key in 0..255,
    do: {:ok, %{"TUIST_KEY" => Integer.to_string(key)}}

  defp input_env("key", _params),
    do: {:error, "A key needs `key`, a HID usage code from 0 to 255, such as 40 for Return."}

  defp input_env("button", params) do
    if params["button"] in @buttons,
      do: {:ok, %{"TUIST_BUTTON" => params["button"]}},
      else: {:error, "A button needs `button`: one of #{Enum.join(@buttons, ", ")}."}
  end

  defp input_env(_input, _params), do: {:error, "`input` is one of tap, swipe, type, key or button."}

  defp present?(value), do: is_binary(value) and value != ""
  defp points?(params, keys), do: Enum.all?(keys, &(is_number(params[&1]) and params[&1] >= 0))

  # AXe takes points as decimals; integers and floats both print as plain numbers.
  defp points(params, keys) do
    Map.new(keys, fn {name, key} ->
      value = params[key]
      text = if is_float(value), do: :erlang.float_to_binary(value, [:compact, decimals: 2]), else: to_string(value)
      {"TUIST_" <> String.upcase(Atom.to_string(name)), text}
    end)
  end

  @doc """
  Captures `device` (default: the booted one), or with `target: :screen` the
  sandbox's whole screen, as a JPEG. Returns its base64 `data`, `width` and
  `height`.
  """
  def screenshot(%Sandbox{} = sandbox, opts \\ []) do
    target = Keyword.get(opts, :target, :device)
    device = opts[:device]
    env = %{"TUIST_TARGET" => Atom.to_string(target), "TUIST_DEVICE" => device || "booted"}

    with {:ok, stdout} <- run(sandbox, @screenshot_script, env, 60, device),
         [size, data] <- String.split(stdout, "\n", parts: 2),
         [width, height] <- String.split(size),
         {width, ""} <- Integer.parse(width),
         {height, ""} <- Integer.parse(height),
         data = String.replace(data, ~r/\s/, ""),
         {:ok, _} <- Base.decode64(data) do
      {:ok, %{data: data, mime_type: "image/jpeg", width: width, height: height}}
    else
      {:error, _reason} = error -> error
      _ -> {:error, {:simulator_failed, "The sandbox sent no image."}}
    end
  end

  # Linux sandboxes answer before exec, which would resume a paused one only to fail.
  defp run(sandbox, script, env, timeout_seconds \\ 60, device \\ nil)
  defp run(%Sandbox{platform: :linux}, _script, _env, _timeout_seconds, _device), do: {:error, :devices_unsupported}

  defp run(sandbox, script, env, timeout_seconds, device) do
    case Sandboxes.exec(sandbox, ["/bin/bash", "-c", script], env: env, timeout_ms: timeout_seconds * 1000) do
      {:ok, %{exit_code: 0, stdout: stdout}} -> {:ok, stdout}
      {:ok, %{exit_code: exit_code, stderr: stderr}} -> {:error, exit_error(exit_code, device, stderr)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp exit_error(@unsupported, _device, _stderr), do: :devices_unsupported
  defp exit_error(@not_booted, device, _stderr), do: {:device_not_booted, device}
  defp exit_error(@device_not_found, device, _stderr), do: {:device_not_found, device}
  defp exit_error(@app_not_found, _device, _stderr), do: :app_not_found
  defp exit_error(@input_unavailable, _device, _stderr), do: :input_unavailable
  defp exit_error(@element_not_found, _device, _stderr), do: :element_not_found
  defp exit_error(_exit_code, _device, stderr), do: {:simulator_failed, stderr}

  defp devices(stdout) do
    case JSON.decode(stdout) do
      {:ok, %{"devices" => by_runtime}} ->
        {:ok,
         for {runtime, devices} <- Enum.sort(by_runtime), device <- devices do
           {platform, runtime} = runtime_name(runtime)

           %{
             id: device["udid"],
             name: device["name"],
             platform: platform,
             runtime: runtime,
             state: device["state"]
           }
         end}

      _ ->
        {:error, {:simulator_failed, "simctl listed no devices."}}
    end
  end

  # com.apple.CoreSimulator.SimRuntime.iOS-27-2 -> {"ios", "iOS 27.2"}
  defp runtime_name(identifier) do
    case identifier |> String.split(".") |> List.last() |> String.split("-") do
      [platform | version] when version != [] -> {String.downcase(platform), "#{platform} #{Enum.join(version, ".")}"}
      _ -> {nil, identifier}
    end
  end
end
