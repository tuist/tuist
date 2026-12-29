defmodule Tuist.Sandboxes.Devices do
  @moduledoc """
  The devices of a sandbox and its screen, for agents that reach the sandbox
  only through MCP: list, boot and capture devices, install and launch an app
  built in the sandbox, and open a URL.

  A device is an iOS (or other Apple platform) simulator on a macOS sandbox,
  or an Android emulator (`android?/1`), driven by its own scripts with the
  same contract: the SDK emulator on a Linux sandbox of the `android`
  template, or Cuttlefish on a Linux sandbox on a Mac (`cuttlefish?/1`),
  which takes the same actions but recording and the live view. Any other
  Linux sandbox answers `:devices_unsupported`.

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
  alias Tuist.Sandboxes.ClaudeCodeSnapshots
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Sandbox

  @unsupported 3
  @not_booted 4
  @device_not_found 5
  @app_not_found 6
  @input_unavailable 7
  @element_not_found 8
  @not_created 9
  @not_simulator_app 10
  @not_recording 11
  @crash_not_found 12
  @view_unavailable 13
  @runtime_not_found 14
  @saved_runtime_gone 15
  @network_unavailable 16
  @request_not_found 17
  @buttons ~w(home lock side-button siri apple-pay)
  @max_side 1600
  @boot_wait_seconds 40
  @background_boot_defer_seconds 120
  @background_boot_wait_seconds 60
  @create_wait_seconds 60
  @axe_warm_seconds 30
  # How long a restore waits for an earlier one of the same device to end.
  @restore_wait_seconds 120
  # Below the exec's 1 MiB stdout cap, with room for the size line.
  @max_output_bytes 900_000
  @max_log_seconds 600
  @max_recording_seconds 300
  @recording_stop_wait_seconds 20
  # A capture keeps every request on the Mac. A first read takes the newest of
  # them, and the HAR as many of the newest as fit its size.
  @max_network_requests 1000
  @max_network_read_bytes 800_000
  @max_network_body_bytes 300_000
  @max_har_bytes 200_000_000
  @emulator_boot_seconds 120
  @cuttlefish_boot_seconds 300
  @android_template "android"
  # What `simctl` on Xcode 27.2 offers (`simctl location <device> list`,
  # `simctl help ui`, `simctl help privacy`; there is no camera service).
  @location_scenarios %{
    "city_run" => "City Run",
    "city_bicycle_ride" => "City Bicycle Ride",
    "freeway_drive" => "Freeway Drive"
  }
  @default_route_speed 20
  @max_route_points 1000
  @max_push_bytes 4096
  @appearances ~w(light dark)
  @content_sizes ~w(extra-small small medium large extra-large extra-extra-large extra-extra-extra-large
                    accessibility-medium accessibility-large accessibility-extra-large
                    accessibility-extra-extra-large accessibility-extra-extra-extra-large)
  @status_bar_fields %{
    "time" => "TUIST_TIME",
    "data_network" => "TUIST_DATA_NETWORK",
    "wifi_mode" => "TUIST_WIFI_MODE",
    "wifi_bars" => "TUIST_WIFI_BARS",
    "cellular_mode" => "TUIST_CELLULAR_MODE",
    "cellular_bars" => "TUIST_CELLULAR_BARS",
    "operator_name" => "TUIST_OPERATOR_NAME",
    "battery_state" => "TUIST_BATTERY_STATE",
    "battery_level" => "TUIST_BATTERY_LEVEL"
  }
  @privacy_services ~w(all calendar contacts-limited contacts location location-always photos-add photos
                       media-library microphone motion reminders siri)

  # The background services a simulator we boot starts without, as launchd
  # labels: simslim's default profile for iOS 27.2 (MobAI-App/simslim 0.17.0,
  # MIT), less push (`apsd`), StoreKit testing (`storekitd`) and universal
  # links (`swcd`), and less every service behind a framework an app can call:
  # Photos, Contacts, Calendar, Reminders, widgets and Live Activities, App
  # Intents, Spotlight, CallKit, CloudKit and accounts, Wallet and Apple Pay,
  # HealthKit, HomeKit, speech, on-device models and MapKit snapshots.
  # PosterBoard is among them. What stays off is Apple's own apps, analytics,
  # sync and Siri. On a cloud simulator Mac (8 vCPU / 24 GiB, iOS 27.2 clones
  # of the image's warm iPhone 18 Pro) a first clone booted in about 5 s
  # instead of 10 and held about 6.8 GB instead of 10.6 GB. Four held up
  # while each rendered nonstop; a fifth swapped (2026-12-17).
  #
  # `navd` stays on: the home screen's Maps widget retries its
  # `com.apple.navigationService` without pause when it is off, about 45,000
  # log lines a second that kept the simulator's diagnosticd on two cores and
  # delayed simstream's frames by up to 650 ms in the hardware encoder
  # (iOS 27.3, 2026-12-18). `@enabled_services` takes it out of the overrides
  # of devices booted before.
  @enabled_services ~w(com.apple.navd)

  @disabled_services ~w(
    com.apple.ClipServices.clipserviced com.apple.FamilyControlsAgent
    com.apple.GameController.gamecontrollerd com.apple.Maps.geocorrectiond
    com.apple.Maps.mapspushd com.apple.Maps.mapssyncd com.apple.PosterBoard
    com.apple.RemoteManagementAgent com.apple.Safari.History
    com.apple.Safari.SafeBrowsing.Service com.apple.Safari.passwordbreachd
    com.apple.SafariBookmarksSyncAgent com.apple.ScreenTimeAgent
    com.apple.ScreenTimeSettingsAgent com.apple.SecureBackupDaemon
    com.apple.StatusKitAgent com.apple.TrustedPeersHelper com.apple.UsageTrackingAgent
    com.apple.WebBookmarks.webbookmarksd com.apple.accessibility.axassetsd
    com.apple.activityawardsd com.apple.activitysharingd com.apple.amsaccountsd
    com.apple.amsengagementd com.apple.amsondevicestoraged com.apple.announced
    com.apple.ap.adprivacyd com.apple.ap.promotedcontentd
    com.apple.appleaccounttransparencyd com.apple.appleidsetupd
    com.apple.appstorecomponentsd com.apple.appstored com.apple.askpermissiond
    com.apple.asktod com.apple.assetsubscriptiond com.apple.assistant_cdmd
    com.apple.assistant_service com.apple.avatarsd com.apple.businessservicesd
    com.apple.carkitd com.apple.cdpd com.apple.ckdiscretionaryd
    com.apple.cloudsettingssyncagent com.apple.communicationtrustd com.apple.companiond
    com.apple.contacts.postersyncd com.apple.coreidvd com.apple.countryd
    com.apple.dataaccess.dataaccessd com.apple.deviceaccessd com.apple.devicecheckd
    com.apple.diagnosticextensionsd com.apple.email.maild com.apple.exchangesyncd
    com.apple.facetimemessagestored com.apple.familycircled com.apple.familynotification
    com.apple.feedbackd com.apple.financed com.apple.findmy.findmylocated
    com.apple.finhealthd com.apple.fitcore com.apple.fitcore.session
    com.apple.fitnesscoachingd com.apple.fitnessintelligenced com.apple.followupd
    com.apple.gamesaved com.apple.generativeexperiencesd com.apple.geoanalyticsd
    com.apple.healthappd com.apple.healthcontentd com.apple.healtheventsd
    com.apple.healthrecordsd com.apple.homeeventsd com.apple.icloudmailagent
    com.apple.icloudsubscriptionoptimizerd com.apple.identityservicesd com.apple.ids_simd
    com.apple.imautomatichistorydeletionagent com.apple.imcore.imtransferagent
    com.apple.imdpersistence.IMDPersistenceAgent com.apple.ind com.apple.itunescloudd
    com.apple.itunesstored com.apple.jetpackassetd com.apple.knowledgeconstructiond
    com.apple.managedassetsd com.apple.managedconfiguration.passcodenagd
    com.apple.maps.destinationd com.apple.mediaanalysisd com.apple.mediaanalysisd.service
    com.apple.medialibraryd com.apple.mediastream.mstreamd com.apple.mlhostd
    com.apple.musicd com.apple.naturallanguaged com.apple.newsd
    com.apple.parsec-fbf com.apple.parsecd com.apple.peopled com.apple.photoanalysisd
    com.apple.photosface com.apple.proactiveeventtrackerd
    com.apple.protectedcloudstorage.protectedcloudkeysyncing com.apple.purplebuddy.budd
    com.apple.rapportd com.apple.remotemanagementd com.apple.replicatord
    com.apple.rtcreportingd com.apple.safarifetcherd com.apple.searchtoold
    com.apple.securityuploadd com.apple.siri.acousticsignature
    com.apple.siri.context.service com.apple.siriinferenced com.apple.siriknowledged
    com.apple.sociallayerd com.apple.sosd com.apple.speechmodeltrainingd
    com.apple.spotlightknowledged com.apple.spotlightknowledged.updater
    com.apple.stickersd com.apple.storagedatad com.apple.suggestd com.apple.syncdefaultsd
    com.apple.textunderstandingd com.apple.tipsd com.apple.triald com.apple.tvremoted
    com.apple.videosubscriptionsd com.apple.voicebankingd com.apple.wcd com.apple.weatherd
    com.apple.webkit.adattributiond com.apple.webkit.webpushd com.apple.webprivacyd
  )

  # Writes those overrides into the device's launchd store, the
  # `disabled.plist` that `launchctl disable` would write and that CoreSimulator
  # keeps on the host (`$overrides`), so the device boots without the services
  # and keeps them off on its later boots. `simctl clone` does not copy it.
  # Six services per PlistBuddy: from 15 `-c` commands in one call it
  # overflows its stack and aborts after saving, leaving a crash report each
  # time (macOS 27.2, 2026-12-17).
  @disable_services_script "mkdir -p \"$overrides\"\n" <>
                             "/usr/libexec/PlistBuddy " <>
                             Enum.map_join(@enabled_services, " ", &"-c 'Delete :#{&1}'") <>
                             " \"$overrides/disabled.plist\" >/dev/null 2>&1\n" <>
                             Enum.map_join(
                               Enum.chunk_every(@disabled_services, 6),
                               "\n",
                               fn services ->
                                 "/usr/libexec/PlistBuddy " <>
                                   Enum.map_join(
                                     services,
                                     " ",
                                     &"-c 'Delete :#{&1}' -c 'Add :#{&1} bool true'"
                                   ) <> " \"$overrides/disabled.plist\" >/dev/null 2>&1"
                               end
                             )

  # With `TUIST_SESSION`, `sim` works in that session's own CoreSimulator
  # device set, so agent sessions sharing a Mac neither list nor drive each
  # other's devices: a convenience between sessions of one account, not a
  # security boundary. A macOS user per session would separate more, but its
  # simulators boot in about 30 seconds every time instead of 4, as if never
  # booted (measured on a staging Mac, 2026-12-03), because that user has no
  # login session. `$HOME/.tuist/created-devices` lists the devices
  # `create_device` cloned into the default set, which it never clones from and
  # which are the only ones there `delete_device` removes.
  @prelude """
  set -u
  [ "$(uname)" = Darwin ] || exit #{@unsupported}
  set_dir=""
  if [ -n "${TUIST_SESSION:-}" ]; then
    case "$TUIST_SESSION" in .* | *[!A-Za-z0-9._-]*) exit 1 ;; esac
    set_dir="$HOME/.tuist/simulator-sessions/$TUIST_SESSION"
    mkdir -p "$set_dir" || exit 1
  fi
  sim() { if [ -n "$set_dir" ]; then xcrun simctl --set "$set_dir" "$@"; else xcrun simctl "$@"; fi; }
  created="$HOME/.tuist/created-devices"
  background_boot="$HOME/.tuist/background-boot"
  # A device action in the default set needs the Mac's simulator, which
  # `boot_in_background/2` may still be deferring or booting: it asks for it
  # now and waits for that boot to end.
  await_background_boot() {
    [ -z "$set_dir" ] || return 0
    local pid
    pid="$(cat "$background_boot.pid" 2>/dev/null)" || return 0
    kill -0 "$pid" 2>/dev/null || return 0
    touch "$background_boot.now"
    for _ in $(seq #{@background_boot_wait_seconds}); do kill -0 "$pid" 2>/dev/null || return 0; sleep 1; done
  }
  """

  # simctl waits a long time for the screen of a device that is not booted
  # before it fails, so the capture checks first. A device matches by its
  # whole name or UDID: `iPhone 1` must not match `iPhone 17`.
  @require_booted """
  await_background_boot
  booted="$(sim list devices booted | grep '(Booted)')"
  if [ "$TUIST_DEVICE" = booted ]; then [ -n "$booted" ] || exit #{@not_booted}
  else printf '%s\\n' "$booted" | grep -qF -e "    $TUIST_DEVICE (" -e "($TUIST_DEVICE)" || exit #{@not_booted}; fi
  """

  # The whole screen is captured as JPEG: a 2560x1600 PNG took 140-180 ms
  # to write and 45 ms more to convert, a JPEG 60 ms (2026-12-21).
  @screenshot_script @prelude <>
                       """
                       raw="$(mktemp /tmp/tuist-screenshot.XXXXXX)"; jpg="$raw.jpg"
                       trap 'rm -f "$raw" "$jpg"' EXIT
                       if [ "$TUIST_TARGET" = screen ]; then
                         screencapture -x -t jpg "$raw" >&2 || exit 1
                       else
                       #{@require_booted}  sim io "$TUIST_DEVICE" screenshot --type=png "$raw" >&2 || exit 1
                       fi
                       sips -Z #{@max_side} -s format jpeg -s formatOptions 80 "$raw" --out "$jpg" >&2 || exit 1
                       sips -g pixelWidth -g pixelHeight "$jpg" | awk '/pixelWidth/ {w=$2} /pixelHeight/ {h=$2} END {print w, h}'
                       base64 < "$jpg"
                       """

  @list_script @prelude <> "sim list devices available -j\n"

  # Network capture. A session's device gets libTuistNetwork.dylib
  # (infra/simstream/network) in its own launchd environment right after it
  # boots, before anything is installed (or, restored, launched), so every app launched on it records
  # its requests to the session's capture directory and no app needs a
  # relaunch. Only processes this device's launchd_sim starts inherit it: the
  # Mac and the other simulators on it never load the library. A device on an
  # image without the library, or created before it shipped, has no capture
  # directory and answers `@network_unavailable`.
  @network_lib "/opt/simstream/libTuistNetwork.dylib"
  @network """
  netdir="$HOME/.tuist/network/${TUIST_SESSION:-}"
  enable_network() {
    [ -n "$set_dir" ] && [ -f #{@network_lib} ] || return 0
    mkdir -p "$netdir" || return 0
    sim spawn "$1" launchctl setenv TUIST_NETWORK_DIR "$netdir" >&2 &&
      sim spawn "$1" launchctl setenv DYLD_INSERT_LIBRARIES #{@network_lib} >&2 || rm -rf "$netdir"
  }
  """

  # The Simulator app shows only the default set, so a session's device boots
  # without a window.
  @boot_script @prelude <>
                 @network <>
                 """
                 sim list devices available | grep -qF -e "    $TUIST_DEVICE (" -e "($TUIST_DEVICE)" || exit #{@device_not_found}
                 out="$(sim boot "$TUIST_DEVICE" 2>&1)" || case "$out" in *"current state: Booted"*) ;; *) echo "$out" >&2; exit 1 ;; esac
                 [ -n "$set_dir" ] || open -a "$(xcode-select -p)/Applications/Simulator.app" >/dev/null 2>&1 || true
                 for _ in $(seq #{@boot_wait_seconds}); do
                   sim list devices | grep -F -e "    $TUIST_DEVICE (" -e "($TUIST_DEVICE)" | grep -q '(Booted)' && break
                   sleep 1
                 done
                 # A boot drops the device's launchd environment, and capture with it.
                 [ ! -d "$netdir" ] || enable_network "$TUIST_DEVICE"
                 sim list devices available -j
                 """

  # A clone of a device the image booted once (warm-simulators.sh in
  # infra/macos-xcode-image) boots in about 4 seconds, a new device in about
  # 30 (measured, 2026-12-01 and 2026-12-03), so `create_device` clones a
  # shut-down device of that type from the default set: a warm one (its data
  # is about 2 GB, a never-booted one's about 18 MB) before a cold one, then
  # the newest runtime. Devices it made are never sources, so one session's
  # data never reaches another. Without a source it creates the device. A
  # second device of a name is named `<name> #2`, so matching by whole name
  # still finds one. Prints the new UDID, then the set's devices.
  # `src`: the shut-down device named `$TUIST_DEVICE` in the default set to
  # clone, warm first, then newest runtime, never one `create_device` made.
  # `pick_order` set to `newest` puts the newest runtime first instead.
  # `$TUIST_RUNTIME` (such as `iOS 27.2`) limits it to that runtime, whose
  # identifier, one that runs the device type, lands in `runtime_id`; a Mac
  # without one exits `@runtime_not_found`, naming those it has.
  # With `prepared` set, a device of that set comes first; `src_set` is the
  # set `src` is in, empty for the default one.
  @pick_source """
  mkdir -p "$HOME/.tuist" && touch "$created" || exit 1
  devices="$HOME/Library/Developer/CoreSimulator/Devices"
  runtime_id=""
  if [ -n "${TUIST_RUNTIME:-}" ]; then
    runtimes="$(xcrun simctl list runtimes -j)" || exit 1
    runtime_id="$(printf '%s' "$runtimes" | /opt/homebrew/bin/jq -r --arg r "$TUIST_RUNTIME" --arg n "$TUIST_DEVICE" \\
      '[.runtimes[] | select(.isAvailable and .name == $r and any(.supportedDeviceTypes[]; .name == $n)) | .identifier] | first // empty')"
    [ -n "$runtime_id" ] || {
      printf '%s' "$runtimes" | /opt/homebrew/bin/jq -r --arg n "$TUIST_DEVICE" \\
        '[.runtimes[] | select(.isAvailable and any(.supportedDeviceTypes[]; .name == $n)) | .name] | unique | join(", ")' >&2
      exit #{@runtime_not_found}; }
  fi
  src=""; src_set=""
  if [ -n "${prepared:-}" ] && [ -d "$prepared" ]; then
    src="$(xcrun simctl --set "$prepared" list devices available -j | /opt/homebrew/bin/jq -r --arg n "$TUIST_DEVICE" --arg rid "$runtime_id" \\
      '[.devices | to_entries[] | select($rid == "" or .key == $rid) | .value[] | select(.name == $n and .state == "Shutdown") | .udid] | first // empty')"
    [ -z "$src" ] || src_set="$prepared"
  fi
  [ -n "$src" ] || src="$(xcrun simctl list devices available -j | /opt/homebrew/bin/jq -r --arg n "$TUIST_DEVICE" --arg rid "$runtime_id" \\
    '.devices | to_entries[] | .key as $rt | select($rid == "" or $rt == $rid) | .value[] | select(.name == $n and .state == "Shutdown") | "\\($rt | split(".") | last) \\(.udid)"' |
    while read -r runtime udid; do
      grep -qx "$udid" "$created" && continue
      kb="$(du -sk "$devices/$udid/data" 2>/dev/null | cut -f1)"
      if [ "${kb:-0}" -gt 512000 ]; then warm=1; else warm=0; fi
      echo "$warm $runtime $udid"
    done | if [ "${pick_order:-}" = newest ]; then sort -k2,2Vr -k1,1nr; else sort -k1,1nr -k2,2Vr; fi | head -1 | cut -d' ' -f3)"
  """

  # A simulator's resident helper, `simstream agent`
  # (`Tuist.Sandboxes.SimulatorHelper`), run by a launch agent in the Mac's
  # GUI session so it outlives commands and leaves the idle pause alone (a
  # running sandbox command would keep the Mac awake). launchd restarts it
  # after a crash, not after a clean exit, which is how simstream ends when
  # its device shuts down. Its token arrives in the plist's environment
  # (mode 0600), never as an argument `ps` shows. Only a session's device has
  # one, and only on an image whose simstream has the `agent` command.
  @helper_bin "/opt/simstream/simstream"
  @helper """
  helper_label="dev.tuist.simulator.${TUIST_SESSION:-}"
  helper_plist="$HOME/Library/LaunchAgents/$helper_label.plist"
  remove_helper() {
    launchctl bootout "gui/$(id -u)/$helper_label" >/dev/null 2>&1
    rm -f "$helper_plist" "$HOME/.tuist/helpers/${TUIST_SESSION:-}.log"
  }
  install_helper() {
    [ -n "$set_dir" ] || return 1
    case "${TUIST_HELPER_PORT:-}" in "" | *[!0-9]*) return 1 ;; esac
    case "${TUIST_HELPER_TOKEN:-}" in "" | *[!A-Za-z0-9_-]*) return 1 ;; esac
    [ "$(#{@helper_bin} capabilities 2>/dev/null)" = agent ] || return 1
    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.tuist/helpers" || return 1
    (umask 077; cat > "$helper_plist" <<PLIST
  <?xml version="1.0" encoding="UTF-8"?>
  <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
  <plist version="1.0"><dict>
  <key>Label</key><string>$helper_label</string>
  <key>ProgramArguments</key><array><string>#{@helper_bin}</string><string>agent</string><string>--udid</string><string>$1</string><string>--device-set</string><string>$set_dir</string><string>--control-port</string><string>$TUIST_HELPER_PORT</string></array>
  <key>EnvironmentVariables</key><dict><key>SIMSTREAM_TOKEN</key><string>$TUIST_HELPER_TOKEN</string></dict>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>1</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>$HOME/.tuist/helpers/$TUIST_SESSION.log</string>
  </dict></plist>
  PLIST
    ) || return 1
    launchctl bootout "gui/$(id -u)/$helper_label" >/dev/null 2>&1
    launchctl bootstrap "gui/$(id -u)" "$helper_plist" >&2 || { remove_helper; return 1; }
    for _ in $(seq 50); do nc -z 127.0.0.1 "$TUIST_HELPER_PORT" >/dev/null 2>&1 && return 0; sleep 0.1; done
    remove_helper
    return 1
  }
  """

  # Boots the device `$udid` a create cloned or a restore unpacked, and prints
  # its UDID, whether it got its resident helper, and the set's devices.
  # Without `@disabled_services`, as `boot_in_background/2` boots: a clone's
  # first boot saturated all 8 vCPUs for 60 to 90 s, slowing the other
  # simulators on its Mac (production, 2026-12-14). The overrides live on the
  # Mac, outside the device, so a restore on another Mac writes them again.
  # AXe's first read of a new device sets up its automation session: on a Mac
  # a minute after boot it took 26 s, or timed out after 15 s, and the next
  # read answered in under a second (iOS 27.2, production, 2026-12-11). So the
  # boot pays it instead of the caller's first describe-ui.
  # A device that kept its app database (`app_database`) answers that read in
  # about 3 seconds, so its boot does not wait for one.
  @boot_created """
  overrides="/private/var/tmp/com.apple.CoreSimulator.SimDevice.$udid"
  #{@disable_services_script}
  sim boot "$udid" >&2 || exit 1
  sim bootstatus "$udid" -b >/dev/null 2>&1 &
  waiter=$!
  for _ in $(seq #{@create_wait_seconds * 10}); do kill -0 "$waiter" 2>/dev/null || break; sleep 0.1; done
  kill "$waiter" 2>/dev/null
  if [ -z "${app_database:-}" ] && [ -x /opt/axe/axe ]; then
    env ${set_dir:+AXE_DEVICE_SET_PATH="$set_dir"} /opt/axe/axe describe-ui --udid "$udid" >/dev/null 2>&1 &
    warmer=$!
    for _ in $(seq #{@axe_warm_seconds}); do kill -0 "$warmer" 2>/dev/null || break; sleep 1; done
    kill "$warmer" 2>/dev/null
  fi
  enable_network "$udid" &
  network=$!
  # The second line says whether the device got its resident helper.
  helper=0
  [ -z "${TUIST_HELPER_PORT:-}" ] || ! install_helper "$udid" || helper=1
  wait "$network"
  printf '%s\\n%s\\n' "$udid" "$helper"
  sim list devices available -j
  """

  # The devices the image prepared for cloning, in a device set of their own
  # (infra/runner-image/prepare-simulators.sh). They booted at `prepared_as`,
  # the path their files name, as long as a session's, and then moved, so a
  # path a clone still carries leads nowhere: Siri's `assistant` in each clone
  # wrote to the source's Shortcuts database while it did (2026-12-24).
  @prepared """
  prepared="$HOME/.tuist/prepared-simulators"
  prepared_as="$HOME/.tuist/simulator-sessions/prepared-0000-0000-0000-000000000000"
  """

  # Points a clone's LaunchServices database at the clone: `$1` is the
  # database, `$2` the folder it names and `$3` the clone's, equally long.
  # A clone's copy names its source's folder, and iOS then runs the clone's
  # apps in the source's containers, so Safari's cookies in one simulator
  # reached the next (iOS 27.3, 2026-12-24). Without a database iOS rebuilds
  # it, showing the Apple logo for about 5 s more. The file's header holds
  # its length at byte 12 and, at byte 6, the low 16 bits of a CRC-32 of what
  # follows byte 100, seeded with 0x6e797267; iOS rebuilds a database whose
  # checksum is wrong. Fails without writing on any other format.
  @move_app_database ~S"""
  move_app_database() {
    /usr/bin/perl - "$@" <<'PERL'
  use strict;
  use Compress::Raw::Zlib ();
  my ($file, $from, $to) = @ARGV;
  sub checksum { Compress::Raw::Zlib::crc32(substr($_[0], 100, unpack('V', substr($_[0], 12, 4)) - 100), 0x6e797267) & 0xffff }
  length $from == length $to or die "The clone's folder is not as long as its source's.\n";
  open my $in, '<:raw', $file or die "$file: $!\n";
  my $data = do { local $/; <$in> };
  length $data > 100 && substr($data, 0, 4) eq 'bdsl' && checksum($data) == unpack('v', substr($data, 6, 2))
    or die "Unknown LaunchServices database format.\n";
  $data =~ s/\Q$from\E/$to/g or die "The LaunchServices database does not name its device.\n";
  $data =~ m{/CoreSimulator/Devices/} and die "The LaunchServices database names another device.\n";
  substr($data, 6, 2) = pack('v', checksum($data));
  open my $out, '>:raw', "$file.new" or die "$file.new: $!\n";
  print $out $data;
  close $out or die "$file.new: $!\n";
  rename "$file.new", $file or die "$file: $!\n";
  PERL
  }
  """

  @create_script @prelude <>
                   @prepared <>
                   @move_app_database <>
                   @pick_source <>
                   @helper <>
                   @network <>
                   """
                   count="$(sim list devices | grep -cF -e "    $TUIST_DEVICE (" -e "    $TUIST_DEVICE #")"
                   name="$TUIST_DEVICE"; [ "$count" -eq 0 ] || name="$TUIST_DEVICE #$((count + 1))"
                   if [ -n "$src" ]; then
                     udid="$(xcrun simctl ${src_set:+--set "$src_set"} clone "$src" "$name" ${set_dir:+"$set_dir"})" || exit 1
                     # Only a prepared device's database can move to the clone:
                     # the image warmed the default set's devices as `admin`, and
                     # with their database Safari listed a nil URL at launch and
                     # aborted (production, 2026-12-10). The device rebuilds a
                     # missing one at boot.
                     lsd="${set_dir:-$devices}/$udid/data/var/db/lsd"
                     if [ -n "$src_set" ] &&
                       move_app_database "$lsd"/com.apple.LaunchServices-*.csstore "$prepared_as/$src" "${set_dir:-$devices}/$udid" >&2
                     then app_database=1; else rm -rf "$lsd"; fi
                   else
                     err="$(mktemp /tmp/tuist-create.XXXXXX)"; trap 'rm -f "$err"' EXIT
                     udid="$(sim create "$name" "$TUIST_DEVICE" ${runtime_id:+"$runtime_id"} 2>"$err")" || {
                       grep -q "Invalid device type" "$err" && exit #{@device_not_found}
                       cat "$err" >&2; exit 1; }
                   fi
                   [ -n "$set_dir" ] || echo "$udid" >> "$created"
                   """ <> @boot_created

  # Saves a session's device to `$TUIST_UPLOAD_URL` and prints the saved
  # copy's size, leaving the device shut down on the Mac for `discard` to
  # remove once the server recorded the save. The copy is the device's
  # directory (its `device.plist` and `data`: apps, their data, the keychain,
  # settings, Safari's cookies) and its network capture as a zstd tar, without `MobileAsset`, the
  # assets iOS downloads and downloads again: 3.7 GB of the 4.8 GB a device
  # held after a few minutes of use, which left a 353 MB copy, packed in 3 s
  # (production, 2026-12-22). Their unfinished downloads stay out too: one
  # iOS was still unpacking had a 28 MB resource fork, which tar wrote as a
  # header it refuses to read (2026-12-24). So the copy is also read back
  # before the save counts. A failed save boots the device again and
  # restarts its helper, so it stays as it was.
  @save_script @prelude <>
                 @helper <>
                 @network <>
                 """
                 [ -n "$set_dir" ] || exit 1
                 case "$TUIST_DEVICE" in "" | *[!A-Fa-f0-9-]*) exit 1 ;; esac
                 [ -d "$set_dir/$TUIST_DEVICE" ] || exit #{@device_not_found}
                 archive="$(mktemp /tmp/tuist-save.XXXXXX)"
                 restore_device() {
                   rm -f "$archive"
                   sim boot "$TUIST_DEVICE" >/dev/null 2>&1
                   launchctl kickstart "gui/$(id -u)/$helper_label" >/dev/null 2>&1
                   echo "$1" >&2
                   exit 1
                 }
                 sim shutdown "$TUIST_DEVICE" >/dev/null 2>&1
                 for _ in $(seq 30); do
                   sim list devices | grep -F "($TUIST_DEVICE)" | grep -q '(Shutdown)' && break
                   sleep 1
                 done
                 sim list devices | grep -F "($TUIST_DEVICE)" | grep -q '(Shutdown)' || restore_device "The device did not shut down."
                 capture=""; [ ! -d "$netdir" ] || capture=1
                 ( set -o pipefail
                   cd "$set_dir" &&
                     tar -cf - --exclude "$TUIST_DEVICE/data/private/var/MobileAsset" \\
                       --exclude "$TUIST_DEVICE/data/Library/Caches/com.apple.nsurlsessiond/Downloads/com.apple.MobileAsset.DownloadService" \\
                       "$TUIST_DEVICE" \\
                       ${capture:+-C "$HOME/.tuist/network" "$TUIST_SESSION"} |
                     /opt/homebrew/bin/zstd -T0 -3 -q -c > "$archive" ) || restore_device "Packing the device failed."
                 ( set -o pipefail; /opt/homebrew/bin/zstd -d -q -c "$archive" | tar -tf - >/dev/null ) ||
                   restore_device "The packed device cannot be read back."
                 curl -gfsS --retry 3 -H 'x-ms-blob-type: BlockBlob' -T "$archive" "$TUIST_UPLOAD_URL" >&2 ||
                   restore_device "Uploading the saved device failed."
                 wc -c < "$archive" | tr -d ' '
                 rm -f "$archive"
                 """

  # Takes a session's device off the Mac without `simctl delete`. CoreSimulator
  # reads a set once: it never sees a device unpacked into a set it loaded
  # without that device, or deleted it from, and a restore onto that Mac then
  # fails. A device whose folder went and came back boots (iOS 27.3,
  # 2026-12-24). So this calls `sim` only while the set holds the device.
  @discard """
  discard_device() {
    remove_helper
    [ ! -f "$set_dir/$1/device.plist" ] || sim shutdown "$1" >/dev/null 2>&1
    rm -rf "$set_dir/$1" "$netdir"
  }
  """

  @discard_script @prelude <>
                    @helper <>
                    @network <>
                    @discard <>
                    """
                    [ -n "$set_dir" ] || exit 1
                    case "$TUIST_DEVICE" in "" | *[!A-Fa-f0-9-]*) exit 1 ;; esac
                    discard_device "$TUIST_DEVICE"
                    rm -rf "$HOME/.tuist/recordings/$TUIST_SESSION"
                    """

  # Unpacks a device `save` stored into the session's set under its own UDID
  # and boots it as a create does. Any failure removes what it unpacked, so
  # the Mac is left without the device and the saved copy stays the only one.
  # A Mac without the device's runtime cannot boot it, now or on a retry, and
  # exits `@saved_runtime_gone`. The copy comes in 8 ranges at once: over one
  # connection the same storage took 6 to 148 s for 400 MB, in ranges 2 to
  # 18 s (production, 2026-12-23). Storage that ignores ranges is streamed.
  # A script outlives the server and the connection that started it, so a
  # restore sent again waits for the first and answers the device it booted,
  # which `$restored` marks with the copy it came from, so a device left from
  # an earlier pause is never taken for it, and whether it got its helper.
  @restore_script @prelude <>
                    @helper <>
                    @network <>
                    @discard <>
                    """
                    [ -n "$set_dir" ] || exit 1
                    udid="$TUIST_DEVICE"
                    case "$udid" in "" | *[!A-Fa-f0-9-]*) exit 1 ;; esac
                    restored="$set_dir/$udid/tuist-restored"
                    running="/tmp/tuist-restore-$TUIST_SESSION.pid"
                    first="$(cat "$running" 2>/dev/null)"
                    if [ -n "$first" ]; then
                      for _ in $(seq #{@restore_wait_seconds}); do kill -0 "$first" 2>/dev/null || break; sleep 1; done
                      ! kill -0 "$first" 2>/dev/null || { echo "Another restore of the device is still running." >&2; exit 1; }
                    fi
                    if [ "$(head -n 1 "$restored" 2>/dev/null)" = "$TUIST_COPY" ] && sim list devices | grep -F "($udid)" | grep -q '(Booted)'; then
                      printf '%s\n%s\n' "$udid" "$(sed -n 2p "$restored")"
                      sim list devices available -j
                      exit
                    fi
                    echo $$ > "$running"
                    work="$(mktemp -d /tmp/tuist-restore.XXXXXX)" || exit 1
                    trap 'status=$?; rm -rf "$work" "$running"; if [ "$status" -ne 0 ]; then discard_device "$udid"; rm -rf "$set_dir/$TUIST_SESSION"; fi' EXIT
                    # What a restore that was killed left behind.
                    discard_device "$udid"
                    size="$(curl -gfsS --retry 3 -r 0-0 -D - -o /dev/null "$TUIST_DOWNLOAD_URL" | tr -d '\\r' |
                      awk -F/ 'tolower($1) ~ /^content-range:/ { print $2 }')"
                    saved_copy() {
                      case "$size" in "" | *[!0-9]*) curl -gfsS --retry 3 "$TUIST_DOWNLOAD_URL"; return ;; esac
                      local chunk=$((size / 8 + 1)) i pids=""
                      for i in 0 1 2 3 4 5 6 7; do
                        [ $((i * chunk)) -lt "$size" ] || break
                        curl -gfsS --retry 3 -r "$((i * chunk))-$(((i + 1) * chunk - 1))" -o "$work/$i" "$TUIST_DOWNLOAD_URL" &
                        pids="$pids $!"
                      done
                      for i in $pids; do wait "$i" || return 1; done
                      cat "$work"/[0-7]
                    }
                    ( set -o pipefail
                      saved_copy | /opt/homebrew/bin/zstd -d -q -c | tar -xf - -C "$set_dir" ) ||
                      { echo "Downloading the saved device failed." >&2; exit 1; }
                    rm -f "$restored"
                    [ -f "$set_dir/$udid/device.plist" ] || { echo "The saved copy holds no device." >&2; exit 1; }
                    rm -rf "$work"
                    # Its capture, with the switches that say what it records.
                    if [ -d "$set_dir/$TUIST_SESSION" ]; then
                      mkdir -p "$HOME/.tuist/network" && mv "$set_dir/$TUIST_SESSION" "$netdir" || exit 1
                    fi
                    runtime_id="$(/usr/libexec/PlistBuddy -c 'Print :runtime' "$set_dir/$udid/device.plist")" || exit 1
                    runtimes="$(xcrun simctl list runtimes -j)" || exit 1
                    printf '%s' "$runtimes" | /opt/homebrew/bin/jq -e --arg id "$runtime_id" \\
                      'any(.runtimes[]; .isAvailable and .identifier == $id)' >/dev/null || exit #{@saved_runtime_gone}
                    """ <> @boot_created <> ~S(printf '%s\n%s\n' "$TUIST_COPY" "$helper" > "$restored") <> "\n"

  # Only a device `create_device` made: any in a session's set, and those
  # `$created` lists in the default set, so the image's warm devices stay.
  @delete_script @prelude <>
                   @helper <>
                   @network <>
                   """
                   sim list devices | grep -qF "($TUIST_DEVICE)" || exit #{@device_not_found}
                   [ -n "$set_dir" ] || grep -qx "$TUIST_DEVICE" "$created" 2>/dev/null || exit #{@not_created}
                   [ -z "$set_dir" ] || remove_helper
                   sim shutdown "$TUIST_DEVICE" >/dev/null 2>&1
                   sim delete "$TUIST_DEVICE" >&2 || exit 1
                   if [ -z "$set_dir" ]; then grep -vx "$TUIST_DEVICE" "$created" > "$created.tmp"; mv "$created.tmp" "$created"
                   else rm -rf "$HOME/.tuist/recordings/$TUIST_SESSION" "$netdir"; fi
                   """

  @launch_script @prelude <>
                   @require_booted <>
                   """
                   app="${TUIST_APP_ID:-}"
                   if [ -n "${TUIST_APP_PATH:-}" ]; then
                     [ -d "$TUIST_APP_PATH" ] || exit #{@app_not_found}
                     sim install "$TUIST_DEVICE" "$TUIST_APP_PATH" >&2 || exit 1
                     [ -n "$app" ] || app="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TUIST_APP_PATH/Info.plist")" || exit 1
                   fi
                   sim get_app_container "$TUIST_DEVICE" "$app" >/dev/null 2>&1 || exit #{@app_not_found}
                   sim launch --terminate-running-process "$TUIST_DEVICE" "$app" >&2 || exit 1
                   printf '%s' "$app"
                   """

  # Downloads the app to `$1`, in `$work`. With `TUIST_PROGRESS`, stderr also
  # gets a `@progress <bytes> <total>` line twice a second while the size is
  # known, and one with both equal once it is done (`install/3`).
  @download """
  download() {
    if [ -z "${TUIST_PROGRESS:-}" ]; then curl -fsS --retry 3 -o "$1" "$TUIST_APP_URL" >&2; return; fi
    curl -fsS --retry 3 -D "$work/headers" -o "$1" "$TUIST_APP_URL" >&2 &
    local pid=$! total bytes
    while kill -0 "$pid" 2>/dev/null; do
      total="$(awk 'tolower($1) == "content-length:" { size = $2 } END { printf "%d", size }' "$work/headers" 2>/dev/null)"
      bytes="$(wc -c 2>/dev/null <"$1" | tr -d ' ')"
      [ "${total:-0}" -gt 0 ] && [ "${bytes:-0}" -lt "$total" ] && echo "@progress ${bytes:-0} $total" >&2
      sleep 0.5
    done
    wait "$pid" || return 1
    bytes="$(wc -c <"$1" | tr -d ' ')"
    echo "@progress $bytes $bytes" >&2
  }
  """

  # The app arrives as a zip (`tuist share`'s archive) or a gzipped tar (the
  # CLI's upload of an .app) with the .app at its root, downloaded from the
  # account's storage by a URL the server signed, never one the caller chose.
  @install_script @prelude <>
                    @download <>
                    @require_booted <>
                    """
                    work="$(mktemp -d /tmp/tuist-install.XXXXXX)" || exit 1
                    trap 'rm -rf "$work"' EXIT
                    download "$work/archive" || { echo "Downloading the app failed." >&2; exit 1; }
                    mkdir "$work/app" || exit 1
                    if [ "$(head -c 2 "$work/archive")" = PK ]; then ditto -x -k "$work/archive" "$work/app" >&2
                    else tar -xzf "$work/archive" -C "$work/app" >&2; fi || { echo "The download is not a zip or gzipped tar archive." >&2; exit 1; }
                    app="$(find "$work/app" -maxdepth 2 -type d -name '*.app' | head -n 1)"
                    [ -n "$app" ] || exit #{@app_not_found}
                    /usr/libexec/PlistBuddy -c 'Print :CFBundleSupportedPlatforms' "$app/Info.plist" 2>/dev/null | grep -q iPhoneSimulator || exit #{@not_simulator_app}
                    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")" || exit 1
                    sim install "$TUIST_DEVICE" "$app" >&2 || exit 1
                    if [ "${TUIST_LAUNCH:-}" = 1 ]; then sim launch --terminate-running-process "$TUIST_DEVICE" "$id" >&2 || exit 1; fi
                    printf '%s' "$id"
                    """

  @open_url_script @prelude <> @require_booted <> ~s(sim openurl "$TUIST_DEVICE" "$TUIST_URL" >&2 || exit 1\n)

  # AXe (installed by infra/runner-image) needs a UDID for every command, so
  # the device, `booted` or a booted device's whole name or UDID, resolves to
  # one first. Images built before it answer `input_unavailable`, and so does
  # a session's device where AXe predates `--device-set` (AXe 2.2.0 sees only
  # the default set; `AXE_DEVICE_SET_PATH` points later releases at the session's).
  @resolve_udid """
  axe=/opt/axe/axe
  [ -x "$axe" ] || exit #{@input_unavailable}
  await_background_boot
  if [ -n "$set_dir" ]; then
    "$axe" describe-ui --help 2>&1 | grep -q -- --device-set || exit #{@input_unavailable}
    export AXE_DEVICE_SET_PATH="$set_dir"
  fi
  udid="$(sim list devices booted | sed -nE 's/^ +(.*) \\(([0-9A-F-]{36})\\) \\(Booted\\).*/\\1|\\2/p' | while IFS='|' read -r name id; do
    if [ "$TUIST_DEVICE" = booted ] || [ "$TUIST_DEVICE" = "$name" ] || [ "$TUIST_DEVICE" = "$id" ]; then echo "$id"; break; fi
  done)"
  [ -n "$udid" ] || exit #{@not_booted}
  """

  # One batch of ops (`batch/3`), run by `devices/batch.py` with the Xcode's
  # Python, which every image has. The ops travel in `TUIST_OPS`.
  @external_resource Path.join(__DIR__, "devices/batch.py")
  @batch_script @prelude <>
                  @resolve_udid <>
                  """
                  export TUIST_AXE="$axe" TUIST_UDID="$udid"
                  /usr/bin/python3 - <<'PY'
                  #{File.read!(Path.join(__DIR__, "devices/batch.py"))}
                  PY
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

  # A simulator logs about 70 MB a second unfiltered, so the log is always the
  # app's: its process, by the executable its installed Info.plist names.
  # Compact lines are about 175 bytes, ndjson's about 1.3 KB. Past the cap it
  # keeps the newest whole lines. Prints 1 when it cut, else 0, then the log.
  # `log` warns on stderr that it found no passwd entry; that is noise.
  @logs_script @prelude <>
                 @require_booted <>
                 """
                 app="$(sim get_app_container "$TUIST_DEVICE" "$TUIST_APP_ID" app 2>/dev/null)" || exit #{@app_not_found}
                 exe="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Info.plist")" || exit 1
                 case "$exe" in "" | *[\\"\\\\]*) echo "The app's executable name cannot be matched." >&2; exit 1 ;; esac
                 out="$(mktemp /tmp/tuist-logs.XXXXXX)" || exit 1; trap 'rm -f "$out" "$out.err"' EXIT
                 sim spawn "$TUIST_DEVICE" log show --last "${TUIST_SINCE}s" --style compact --predicate "process == \\\"$exe\\\"" >"$out" 2>"$out.err" ||
                   { grep -v getpwuid_r "$out.err" >&2; exit 1; }
                 if [ "$(wc -c < "$out")" -gt #{@max_output_bytes} ]; then echo 1; tail -c #{@max_output_bytes} "$out" | sed 1d
                 else echo 0; cat "$out"; fi
                 """

  # A crash report of an app in a simulator lands among the Mac's own, about
  # 15 seconds after the crash, and names its device in `coalitionName`
  # (`com.apple.CoreSimulator.SimDevice.<UDID>`), so only the device's
  # reports are listed or read. The device is a UDID in the session's set.
  @crash_reports """
  case "$TUIST_DEVICE" in "" | *[!0-9A-F-]*) exit #{@device_not_found} ;; esac
  sim list devices | grep -qF "($TUIST_DEVICE)" || exit #{@device_not_found}
  reports="$HOME/Library/Logs/DiagnosticReports"
  of_device() { grep -qF "com.apple.CoreSimulator.SimDevice.$TUIST_DEVICE" "$1" 2>/dev/null; }
  """

  # The newest 50, one per line: the file name, a tab, and the report's
  # first line, a JSON header with the app, its bundle ID and the time.
  @crashes_script @prelude <>
                    @crash_reports <>
                    """
                    ls -t "$reports" 2>/dev/null | grep '\\.ips$' | while IFS= read -r name; do
                      of_device "$reports/$name" && printf '%s\\t%s\\n' "$name" "$(head -n 1 "$reports/$name")"
                    done | head -n 50
                    """

  @crash_script @prelude <>
                  @crash_reports <>
                  """
                  case "$TUIST_CRASH" in "" | .* | */*) exit #{@crash_not_found} ;; esac
                  [ -f "$reports/$TUIST_CRASH" ] && of_device "$reports/$TUIST_CRASH" || exit #{@crash_not_found}
                  head -c #{@max_output_bytes} "$reports/$TUIST_CRASH"
                  """

  # A recording runs as a sandbox command (`record_start/2`), which keeps the
  # Mac from pausing under it, and stops by itself after
  # `@max_recording_seconds`. `simctl io recordVideo` finishes the
  # file on SIGINT. A recorder already running for the session is kept.
  @recording """
  rec="$HOME/.tuist/recordings/${TUIST_SESSION:-mac}"
  pid="$(cat "$rec/pid" 2>/dev/null)"
  recording() { [ -n "$pid" ] && ps -p "$pid" -o args= 2>/dev/null | grep -q recordVideo; }
  """

  @record_start_script @prelude <>
                         @require_booted <>
                         @recording <>
                         """
                         recording && exit 0
                         mkdir -p "$rec" && rm -f "$rec/video.mp4" || exit 1
                         xcrun simctl ${set_dir:+--set "$set_dir"} io "$TUIST_DEVICE" recordVideo --codec=h264 --force "$rec/video.mp4" 2>"$rec/log" &
                         recorder=$!
                         echo "$recorder" > "$rec/pid"
                         for _ in $(seq #{@max_recording_seconds}); do kill -0 "$recorder" 2>/dev/null || exit 0; sleep 1; done
                         kill -INT "$recorder" 2>/dev/null
                         wait "$recorder"
                         """

  # A live view is simstream (infra/simstream, pinned by the runner image at
  # /opt/simstream) serving the device on `TUIST_VIEW_PORT` of the Mac's
  # loopback, which the sandbox-ports gateway reaches. It runs as a sandbox
  # command (`start_view/2`), so the Mac does not pause under a viewer, and
  # exits once no viewer has been connected for `@view_idle_seconds`. Its
  # token arrives as SIMSTREAM_TOKEN, never as an argument `ps` shows.
  @view_bin "/opt/simstream/simstream"
  @view_idle_seconds 300
  @view_wait_seconds 20
  @view """
  view="$HOME/.tuist/views/${TUIST_VIEW_NAME:-${TUIST_SESSION:-mac}}"
  pid="$(cat "$view/pid" 2>/dev/null)"
  serving() { [ -n "$pid" ] && /usr/sbin/lsof -nP -a -p "$pid" -iTCP:"$TUIST_VIEW_PORT" -sTCP:LISTEN >/dev/null 2>&1; }
  """

  # Prints `running` when the device's view already serves, else `stopped`.
  @view_status_script @prelude <>
                        @require_booted <>
                        @view <>
                        """
                        [ -x #{@view_bin} ] || exit #{@view_unavailable}
                        if serving; then echo running; else rm -f "$view/pid"; echo stopped; fi
                        """

  # `exec` keeps the pid it records: the daemon replaces this shell.
  @view_serve_script @prelude <>
                       @view <>
                       """
                       mkdir -p "$view" || exit 1
                       echo $$ > "$view/pid"
                       exec #{@view_bin} serve --udid "$TUIST_DEVICE" ${set_dir:+--device-set "$set_dir"} \\
                         --port "$TUIST_VIEW_PORT" --scale "$TUIST_VIEW_SCALE" --bitrate "$TUIST_VIEW_BITRATE" --idle-exit #{@view_idle_seconds} \\
                         > "$view/out" 2> "$view/log"
                       """

  # simstream loads the simulator frameworks before it listens, which took
  # over a second on a fresh Mac (2026-12-15), so the view waits for the
  # listening socket rather than for the command to start.
  @view_wait_script @prelude <>
                      @view <>
                      """
                      for _ in $(seq #{@view_wait_seconds * 5}); do
                        pid="$(cat "$view/pid" 2>/dev/null)"
                        serving && exit 0
                        if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then break; fi
                        sleep 0.2
                      done
                      echo "The live view did not start." >&2
                      tail -c 2000 "$view/log" >&2 2>/dev/null
                      exit 1
                      """

  # The whole screen's view is simstream's `display` mode, which images
  # built before it lack; `capabilities --all` lists it. It waits for the
  # listening socket with `@view_wait_script`, under `TUIST_VIEW_NAME`.
  @desktop_view_status_script @prelude <>
                                @view <>
                                """
                                #{@view_bin} capabilities --all 2>/dev/null | grep -qw display || exit #{@view_unavailable}
                                if serving; then echo running; else rm -f "$view/pid"; echo stopped; fi
                                """

  @desktop_view_serve_script @prelude <>
                               @view <>
                               """
                               mkdir -p "$view" || exit 1
                               echo $$ > "$view/pid"
                               exec #{@view_bin} display --port "$TUIST_VIEW_PORT" --idle-exit #{@view_idle_seconds} \\
                                 > "$view/out" 2> "$view/log"
                               """

  # simctl's frames end at the screen's last change, so the stop writes the
  # file again to last until the stop (`devices/hold_last_frame.swift`, 1 s
  # for 8 s and 27 s for 5 minutes on a rack Mac, 2026-12-23). It compiles once
  # per Mac and source. Should that fail, the file goes up as simctl wrote it.
  @external_resource Path.join(__DIR__, "devices/hold_last_frame.swift")
  @hold_last_frame File.read!(Path.join(__DIR__, "devices/hold_last_frame.swift"))
  @hold_last_frame_bin "$HOME/.tuist/bin/hold-last-frame-" <>
                         (:sha256 |> :crypto.hash(@hold_last_frame) |> Base.encode16(case: :lower) |> binary_part(0, 12))

  # Stops the recorder, or takes the file of one that reached its limit, and
  # PUTs it to the account's storage. Prints its size in bytes.
  @record_stop_script @prelude <>
                        @recording <>
                        """
                        if recording; then
                          kill -INT "$pid"
                          for _ in $(seq #{@recording_stop_wait_seconds}); do recording || break; sleep 1; done
                          recording && { echo "The recorder did not stop." >&2; exit 1; }
                        fi
                        rm -f "$rec/pid"
                        [ -s "$rec/video.mp4" ] || exit #{@not_recording}
                        hold="#{@hold_last_frame_bin}"; work="$(mktemp -d)" || exit 1; trap 'rm -rf "$work"' EXIT
                        if [ ! -x "$hold" ]; then
                          cat > "$work/hold.swift" <<'SWIFT'
                        #{@hold_last_frame}
                        SWIFT
                          mkdir -p "${hold%/*}" && xcrun swiftc -O "$work/hold.swift" -o "$hold.$$" >"$work/build.log" 2>&1 &&
                            mv "$hold.$$" "$hold" || { rm -f "$hold.$$"; echo "Building hold-last-frame failed:" >&2; grep error: "$work/build.log" >&2; }
                        fi
                        if [ -x "$hold" ]; then
                          "$hold" "$rec/video.mp4" "$work/video.mp4" >/dev/null && mv "$work/video.mp4" "$rec/video.mp4"
                        fi
                        curl -gfsS --retry 3 -H 'x-ms-blob-type: BlockBlob' -T "$rec/video.mp4" "$TUIST_UPLOAD_URL" >&2 ||
                          { echo "Uploading the recording failed." >&2; exit 1; }
                        wc -c < "$rec/video.mp4" | tr -d ' '
                        rm -f "$rec/video.mp4"
                        """

  # `show` prints the request's record with its bodies, as base64, up to
  # `@max_network_body_bytes` each so the reply stays under the exec's stdout
  # cap; `har` keeps whole bodies, up to the library's 1 MB. `list` answers each
  # request once, as its last line in the read has it, and without the headers
  # only `show` and `har` use, so a first read fits its requests in one reply.
  @network_py """
  import base64, collections, datetime, json, os, sys, urllib.parse
  d = os.environ["NETDIR"]
  log = os.path.join(d, "requests.jsonl")
  op = os.environ.get("TUIST_NETWORK_OP", "list")

  def flags():
      return {"paused": os.path.exists(os.path.join(d, "paused")), "full": os.path.exists(os.path.join(d, "full"))}

  def read_record(line):
      record = json.loads(line)
      # Older recorders kept URL credentials and did not mark pending requests as full.
      if record.get("full") is not True and "@" in record.get("url", ""):
          try:
              url = urllib.parse.urlsplit(record["url"])
              if "@" in url.netloc:
                  record["url"] = url._replace(netloc=url.netloc.rsplit("@", 1)[1]).geturl()
          except ValueError:
              record["url"] = ""
      return record

  def records():
      if not os.path.exists(log):
          return []
      with open(log, "rb") as f:
          out = []
          for line in f:
              try:
                  out.append(read_record(line))
              except ValueError:
                  pass
          return out

  # Where the lines of the newest #{@max_network_requests} requests start,
  # reading back from the log's end only as far as they go.
  def newest(f, size):
      span = 1 << 20
      while True:
          start = max(0, size - span)
          f.seek(start)
          if start:
              start += len(f.readline())
          lines = f.read(max(0, size - start)).splitlines(True)
          at = start + sum(map(len, lines))
          ids = set()
          for line in reversed(lines):
              try:
                  ids.add(json.loads(line)["id"])
              except ValueError:
                  pass
              if len(ids) > #{@max_network_requests}:
                  return at
              at -= len(line)
          if start == 0 or span >= size:
              return 0
          span *= 2

  def body_path(record, kind):
      return os.path.join(d, "bodies", record["id"] + "." + ("req" if kind == "request" else "res"))

  def body(record, kind, limit):
      meta = record.get(kind + "_body")
      if not meta:
          return None
      try:
          with open(body_path(record, kind), "rb") as f:
              data = f.read(limit)
      except OSError:
          return None
      return {"size": meta.get("size", len(data)), "mime": meta.get("mime"), "kept": len(data), "base64": base64.b64encode(data).decode()}

  if op == "set":
      for name, env in (("paused", "TUIST_PAUSED"), ("full", "TUIST_FULL")):
          value = os.environ.get(env, "")
          path = os.path.join(d, name)
          if value == "true":
              open(path, "a").close()
          elif value == "false" and os.path.exists(path):
              os.remove(path)
      print(json.dumps(flags()))

  elif op == "list":
      st = os.stat(log) if os.path.exists(log) else None
      ino, size = (st.st_ino, st.st_size) if st else (0, 0)
      cursor = os.environ.get("TUIST_CURSOR", "")
      reset = True
      offset = 0
      if ":" in cursor:
          c_ino, c_off = cursor.split(":", 1)
          if c_ino == str(ino) and c_off.isdigit() and int(c_off) <= size:
              reset, offset = False, int(c_off)
      events = {}
      total = 0
      more = False
      if st:
          with open(log, "rb") as f:
              if reset:
                  offset = newest(f, size)
              f.seek(offset)
              for line in f:
                  if not line.endswith(b"\\n"):
                      break
                  try:
                      event = read_record(line)
                  except ValueError:
                      offset += len(line)
                      continue
                  event.pop("request_headers", None)
                  event.pop("response_headers", None)
                  text = json.dumps(event)
                  total += len(text) + 2 - len(events.get(event["id"], ""))
                  if events and total > #{@max_network_read_bytes}:
                      more = True
                      break
                  events[event["id"]] = text
                  offset += len(line)
      state = json.dumps(dict(flags(), cursor="%d:%d" % (ino, offset), reset=reset, more=more))
      print(state[:-1] + ', "events": [' + ", ".join(events.values()) + "]}")

  elif op == "show":
      found = None
      for record in records():
          if record.get("id") == os.environ.get("TUIST_REQUEST"):
              found = record
      if found is None:
          sys.exit(#{@request_not_found})
      for kind in ("request", "response"):
          found[kind + "_body"] = body(found, kind, #{@max_network_body_bytes})
      print(json.dumps(found))

  elif op == "har":
      def iso(ms):
          return datetime.datetime.fromtimestamp(ms / 1000, datetime.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")

      def headers(pairs):
          return [{"name": k, "value": v} for k, v in (pairs or [])]

      def content(record, kind):
          b = body(record, kind, 1 << 20)
          if not b:
              return {}
          raw = base64.b64decode(b["base64"])
          try:
              return {"text": raw.decode("utf-8")}
          except UnicodeDecodeError:
              return {"text": b["base64"], "encoding": "base64"}

      # About what a record takes in the HAR: its line, its bodies as base64,
      # and the HAR's own keys.
      def har_size(line, record):
          total = len(line) + 1000
          for kind in ("request", "response"):
              if record.get(kind + "_body"):
                  try:
                      total += os.path.getsize(body_path(record, kind)) * 4 // 3
                  except OSError:
                      pass
          return total

      def entry(r):
          t = r.get("timing") or {}
          tls = t.get("tls", -1)
          connect = t.get("connect", -1)
          request = {
              "method": r["method"], "url": r["url"], "httpVersion": r.get("protocol") or "HTTP/1.1",
              "headers": headers(r.get("request_headers")), "cookies": [], "headersSize": -1,
              "queryString": [{"name": k, "value": v} for k, v in urllib.parse.parse_qsl(urllib.parse.urlsplit(r["url"]).query, keep_blank_values=True)],
              "bodySize": r.get("request_bytes", 0),
          }
          if r.get("request_body"):
              request["postData"] = dict({"mimeType": r["request_body"].get("mime") or ""}, **content(r, "request"))
          return {
              "startedDateTime": iso(r["started_at"]), "time": max(r.get("duration_ms", 0), 0),
              "request": request,
              "response": {
                  "status": r.get("status", 0), "statusText": r.get("error") or "", "httpVersion": r.get("protocol") or "HTTP/1.1",
                  "headers": headers(r.get("response_headers")), "cookies": [], "redirectURL": "", "headersSize": -1,
                  "bodySize": r.get("response_bytes", 0),
                  "content": dict({"size": r.get("response_bytes", 0), "mimeType": r.get("mime") or ""}, **content(r, "response")),
              },
              "cache": {},
              "timings": {"blocked": -1, "dns": t.get("dns", -1), "connect": connect + max(tls, 0) if connect >= 0 else -1,
                          "ssl": tls, "send": max(t.get("send", 0), 0), "wait": max(t.get("wait", 0), 0), "receive": max(t.get("receive", 0), 0)},
              "_app": r.get("app"),
          }
      # Entries are written one by one, since a capture with bodies can be
      # larger than what is worth holding in memory.
      kept = collections.deque()
      total = left_out = 0
      if os.path.exists(log):
          with open(log, "rb") as f:
              at = 0
              for line in f:
                  try:
                      record = json.loads(line)
                  except ValueError:
                      record = {}
                  if record.get("t") == "e":
                      kept.append((at, har_size(line, record)))
                      total += kept[-1][1]
                      while total > #{@max_har_bytes} and len(kept) > 1:
                          total -= kept.popleft()[1]
                          left_out += 1
                  at += len(line)
              head = {"version": "1.2", "creator": {"name": "Tuist", "version": "1"}}
              if left_out:
                  head["comment"] = "The %d oldest requests are left out to limit the file's size." % left_out
              sys.stdout.write('{"log": ' + json.dumps(head)[:-1] + ', "entries": [')
              for index, (at, _) in enumerate(kept):
                  f.seek(at)
                  sys.stdout.write((", " if index else "") + json.dumps(entry(read_record(f.readline()))))
              print("]}}")
      else:
          print(json.dumps({"log": {"version": "1.2", "creator": {"name": "Tuist", "version": "1"}, "entries": []}}))
  """

  # One program reads and changes a capture (`TUIST_NETWORK_OP`): `list`
  # the log's lines past `TUIST_CURSOR`, `show` one request with its bodies,
  # `har` the requests as an HTTP Archive of about #{div(@max_har_bytes, 1_000_000)} MB at most, and
  # `set` the `paused` and `full` switches the library checks per request. A
  # cursor is the log's inode and a byte offset, so a cleared log, a new file,
  # starts over instead of skipping what was written past the old offset.
  @network_script @prelude <>
                    @network <>
                    """
                    [ -n "$set_dir" ] && [ -d "$netdir" ] || exit #{@network_unavailable}
                    if [ "$TUIST_NETWORK_OP" = clear ]; then rm -rf "$netdir/requests.jsonl" "$netdir/bodies"; exit 0; fi
                    if [ "$TUIST_NETWORK_OP" = har ]; then
                      har="$(mktemp /tmp/tuist-network.XXXXXX)"; trap 'rm -f "$har"' EXIT
                      NETDIR="$netdir" /usr/bin/python3 - > "$har" <<'PY' || exit 1
                    #{@network_py}
                    PY
                      curl -gfsS --retry 3 -H 'x-ms-blob-type: BlockBlob' -T "$har" "$TUIST_UPLOAD_URL" >&2 ||
                        { echo "Uploading the HAR failed." >&2; exit 1; }
                      wc -c < "$har" | tr -d ' '
                      exit 0
                    fi
                    NETDIR="$netdir" /usr/bin/python3 - <<'PY'
                    #{@network_py}
                    PY
                    """

  # The simulated world and the device's settings, one `simctl` verb each.
  # simctl answers some failures with exit status 0: `location set` when the
  # device's location service timed out, and `ui content_size` given a size it
  # does not know (Xcode 27.2, 2026-12-17). So `checked` fails on its
  # messages too, and prints the output of a run that succeeded.
  @checked """
  checked() {
    local out status
    out="$(sim "$@" 2>&1)"; status=$?
    case "$out" in *"An error was encountered"* | *"Invalid argument"*) status=1 ;; esac
    [ "$status" -eq 0 ] || { printf '%s\\n' "$out" >&2; exit 1; }
    printf '%s' "$out"
  }
  """

  # `privacy grant` for an app that is not installed succeeds doing nothing, and
  # `push` to one fails with "Source is not authorized", so both check first.
  @require_app """
  require_app() { sim get_app_container "$TUIST_DEVICE" "$1" >/dev/null 2>&1 || exit #{@app_not_found}; }
  """

  # `start` and `run` return at once and the device follows the route until
  # the next location action.
  @location_script @prelude <>
                     @require_booted <>
                     @checked <>
                     """
                     case "$TUIST_LOCATION" in
                       set) checked location "$TUIST_DEVICE" set "$TUIST_POINTS" >/dev/null ;;
                       route) printf '%s\\n' "$TUIST_POINTS" | checked location "$TUIST_DEVICE" start --speed="$TUIST_SPEED" - >/dev/null ;;
                       scenario) checked location "$TUIST_DEVICE" run "$TUIST_SCENARIO" >/dev/null ;;
                       clear) checked location "$TUIST_DEVICE" clear >/dev/null ;;
                       *) exit 1 ;;
                     esac
                     """

  @push_script @prelude <>
                 @require_booted <>
                 @checked <>
                 @require_app <>
                 """
                 require_app "$TUIST_APP_ID"
                 printf '%s' "$TUIST_PAYLOAD" | checked push "$TUIST_DEVICE" "$TUIST_APP_ID" - >/dev/null
                 """

  # Sets the options given, then prints all three, one per line.
  @settings_script @prelude <>
                     @require_booted <>
                     @checked <>
                     """
                     [ -z "${TUIST_APPEARANCE:-}" ] || checked ui "$TUIST_DEVICE" appearance "$TUIST_APPEARANCE" >/dev/null
                     [ -z "${TUIST_CONTRAST:-}" ] || checked ui "$TUIST_DEVICE" increase_contrast "$TUIST_CONTRAST" >/dev/null
                     [ -z "${TUIST_CONTENT_SIZE:-}" ] || checked ui "$TUIST_DEVICE" content_size "$TUIST_CONTENT_SIZE" >/dev/null
                     for option in appearance increase_contrast content_size; do checked ui "$TUIST_DEVICE" "$option"; echo; done
                     """

  # Each override arrives as its own variable, set only when the caller gave
  # it; an operator name may be empty, which hides it.
  @status_bar_script @prelude <>
                       @require_booted <>
                       @checked <>
                       """
                       if [ "${TUIST_CLEAR:-}" = 1 ]; then checked status_bar "$TUIST_DEVICE" clear >/dev/null; exit 0; fi
                       args=()
                       [ -z "${TUIST_TIME:-}" ] || args+=(--time "$TUIST_TIME")
                       [ -z "${TUIST_DATA_NETWORK:-}" ] || args+=(--dataNetwork "$TUIST_DATA_NETWORK")
                       [ -z "${TUIST_WIFI_MODE:-}" ] || args+=(--wifiMode "$TUIST_WIFI_MODE")
                       [ -z "${TUIST_WIFI_BARS:-}" ] || args+=(--wifiBars "$TUIST_WIFI_BARS")
                       [ -z "${TUIST_CELLULAR_MODE:-}" ] || args+=(--cellularMode "$TUIST_CELLULAR_MODE")
                       [ -z "${TUIST_CELLULAR_BARS:-}" ] || args+=(--cellularBars "$TUIST_CELLULAR_BARS")
                       [ -z "${TUIST_OPERATOR_NAME+x}" ] || args+=(--operatorName "$TUIST_OPERATOR_NAME")
                       [ -z "${TUIST_BATTERY_STATE:-}" ] || args+=(--batteryState "$TUIST_BATTERY_STATE")
                       [ -z "${TUIST_BATTERY_LEVEL:-}" ] || args+=(--batteryLevel "$TUIST_BATTERY_LEVEL")
                       [ "${#args[@]}" -gt 0 ] || exit 1
                       checked status_bar "$TUIST_DEVICE" override "${args[@]}" >/dev/null
                       """

  # The text goes through stdin, never the command line. Sandbox commands run
  # without a locale, and pbcopy then stores UTF-8 text as MacRoman.
  @utf8_locale "export LANG=en_US.UTF-8\n"

  @set_clipboard_script @prelude <>
                          @require_booted <>
                          @checked <>
                          @utf8_locale <>
                          ~s(printf '%s' "$TUIST_TEXT" | checked pbcopy "$TUIST_DEVICE" >/dev/null\n)

  # Prints 1 when the text was cut to its first bytes, else 0, then the text.
  @clipboard_script @prelude <>
                      @require_booted <>
                      @utf8_locale <>
                      """
                      out="$(mktemp /tmp/tuist-clipboard.XXXXXX)" || exit 1; trap 'rm -f "$out" "$out.err"' EXIT
                      sim pbpaste "$TUIST_DEVICE" >"$out" 2>"$out.err" && ! grep -q "An error was encountered" "$out.err" ||
                        { cat "$out.err" >&2; exit 1; }
                      if [ "$(wc -c < "$out")" -gt #{@max_output_bytes} ]; then echo 1; head -c #{@max_output_bytes} "$out"
                      else echo 0; cat "$out"; fi
                      """

  @privacy_script @prelude <>
                    @require_booted <>
                    @checked <>
                    @require_app <>
                    """
                    [ -z "${TUIST_APP_ID:-}" ] || require_app "$TUIST_APP_ID"
                    checked privacy "$TUIST_DEVICE" "$TUIST_PRIVACY" "$TUIST_SERVICE" ${TUIST_APP_ID:+"$TUIST_APP_ID"} >/dev/null
                    """

  # The apps installed on the device, read from their bundles, so a device
  # that is shut down lists them too: one per line, the bundle ID, name,
  # version and the `CFBundleURLTypes` as JSON, separated by tabs.
  @apps_script @prelude <>
                 """
                 case "$TUIST_DEVICE" in "" | *[!0-9A-F-]*) exit #{@device_not_found} ;; esac
                 sim list devices | grep -qF "($TUIST_DEVICE)" || exit #{@device_not_found}
                 key() { printf '%s' "$(/usr/bin/plutil -extract "$1" raw -o - "$app/Info.plist" 2>/dev/null)" | tr '\\t\\n' '  '; }
                 for app in "${set_dir:-$HOME/Library/Developer/CoreSimulator/Devices}/$TUIST_DEVICE"/data/Containers/Bundle/Application/*/*.app; do
                   [ -f "$app/Info.plist" ] || continue
                   name="$(key CFBundleDisplayName)"; [ -n "$name" ] || name="$(key CFBundleName)"
                   types="$(/usr/bin/plutil -extract CFBundleURLTypes json -o - "$app/Info.plist" 2>/dev/null | tr -d '\\n')"
                   printf '%s\\t%s\\t%s\\t%s\\n' "$(key CFBundleIdentifier)" "$name" "$(key CFBundleShortVersionString)" "${types:-[]}"
                 done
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
  # first iPhone, picked as `create_device` picks (a warm one first), booted
  # itself rather than a clone. A clone under the same name on the same
  # runtime made every `-destination 'platform=iOS Simulator,name=iPhone 18
  # Pro'` fail with "multiple devices matched the request" (production,
  # 2026-12-03), which broke repository setups and agents' builds, and a clone
  # under another name leaves that destination on the shut-down original.
  # `create_device` then clones another shut-down device, or creates one.
  # It must come after `@pick_source` is defined.
  # It boots without `@disabled_services`. Among them PosterBoard renders the
  # wallpaper posters on every boot and kept the device busy for the
  # session's first test: TuistNavigation's first run 30 s after the boot took
  # 11–26 s with it (median 13.9 s, 8 runs) and 4–10 s without (median 5.9 s,
  # 6 runs; Xcode 27.2, measured 2026-12-03). Launching an app after the boot
  # to warm the device up made that run slower, 14–26 s. The home screen and
  # apps still render. PosterBoard runs in the device's `user/foreground`
  # domain, which `simctl boot --disabledJob` does not reach, hence the
  # `disabled.plist` overrides. They stay for the device's later boots.
  # The boot itself waits until the session's first commands are done (a
  # command started after this one ended and none has run for 3 seconds), a
  # device action asks for it, or #{@background_boot_defer_seconds} seconds
  # pass. Booting at once kept the guest saturated (load up to 85 on 8 vCPUs,
  # `diskimagesiod` reading the runtime's image) from about 20 to 50 seconds
  # after the create, exactly when the session syncs: a 10 KB sync took 19-31 s
  # there against 1.3-2 s outside it (tuist/habits-ios, 2026-12-05). Command
  # directories present when it starts, such as those a snapshot carries, and
  # the repository's setup command, which starts alongside it, don't count.
  @defer_background_boot_script """
  mkdir -p "$HOME/.tuist" || exit 1
  rm -f "$background_boot.now"
  echo $$ > "$background_boot.pid"
  trap 'rm -f "$background_boot.pid" "$background_boot.now"' EXIT
  commands="$HOME/.cache/tuist/commands"
  before="$(ls "$commands" 2>/dev/null)"
  idle=0
  for _ in $(seq #{@background_boot_defer_seconds}); do
    [ -e "$background_boot.now" ] && break
    ended=0; running=0
    for c in "$commands"/*/; do
      id="$(basename "$c")"
      [ "$id" != "${TUIST_COMMAND_ID:-}" ] && [ "$id" != "${TUIST_SETUP_COMMAND_ID:-}" ] || continue
      printf '%s\n' "$before" | grep -qxF "$id" && continue
      if [ -e "$c/exit_code" ]; then ended=1; else running=1; fi
    done
    if [ "$ended" = 1 ] && [ "$running" = 0 ]; then idle=$((idle + 1)); [ "$idle" -lt 3 ] || break; else idle=0; fi
    sleep 1
  done
  """

  # xcrun caches its lookups per user (`$(getconf DARWIN_USER_TEMP_DIR)xcrun_db`),
  # and a Mac restored from a snapshot starts with it empty. Emptying it on a
  # warm Mac took `tuist generate` from 1.6 s to 9.4 s, and a fresh Mac's
  # first generate took 8.5 s against 1.2 s for the next (2026-12). These are
  # the lookups the CLI makes, which it runs one after another.
  @warm_xcrun_script """
  xcrun --find swiftc
  for sdk in iphoneos iphonesimulator macosx watchos appletvos xros; do
    xcrun --sdk "$sdk" --show-sdk-path &
  done
  wait
  """

  @background_boot_script @prelude <>
                            @start_cache_proxy_script <>
                            @defer_background_boot_script <>
                            """
                            available="$(xcrun simctl list devices available)"
                            TUIST_DEVICE="$(printf '%s\\n' "$available" | sed -nE 's/^ +(iPhone ([0-9]+) Pro) \\([0-9A-F-]{36}\\).*/\\2|\\1/p' | sort -t'|' -k1,1rn | head -1 | cut -d'|' -f2)"
                            [ -n "$TUIST_DEVICE" ] || TUIST_DEVICE="$(printf '%s\\n' "$available" | sed -nE 's/^ +(iPhone[^(]*[^ (]) \\([0-9A-F-]{36}\\).*/\\1/p' | head -1)"
                            [ -n "$TUIST_DEVICE" ] || exit #{@device_not_found}
                            # The session booted one itself, so a second would only load the Mac.
                            printf '%s\\n' "$available" | grep -F "    $TUIST_DEVICE (" | grep -q '(Booted)' && exit 0
                            # The device a `name=` xcodebuild destination resolves to: the newest
                            # runtime, warm or not. Booting the image's warm iOS 27.2 device
                            # while xcodebuild used 27.3 left the session a cold simulator and
                            # then two running (measured, 2026-12-16).
                            pick_order=newest
                            #{@pick_source}
                            [ -n "$src" ] || exit #{@device_not_found}
                            overrides="/private/var/tmp/com.apple.CoreSimulator.SimDevice.$src"
                            #{@disable_services_script}
                            xcrun simctl boot "$src" || exit 1
                            xcrun simctl bootstatus "$src" -b >/dev/null
                            """

  # What every Android device's scripts share, after the prelude of its
  # emulator (`@android_prelude`, `@cuttlefish_prelude`) set `s`, the
  # session's adb serial, and `a`, adb on it.
  @android_helpers """
  quote() { python3 -c 'import os, shlex, sys; print(shlex.quote(os.environ[sys.argv[1]]))' "$1"; }
  # The caller's device is the session's emulator, or `booted` for it.
  require_emulator() {
    [ -n "$s" ] || exit #{@not_booted}
    [ "${TUIST_DEVICE:-booted}" = booted ] || [ "$TUIST_DEVICE" = "$s" ] || exit #{@not_booted}
    booted "$s" || exit #{@not_booted}
  }
  # The package an app ID names, checked to be one, and installed.
  require_package() {
    case "$1" in "" | *[!A-Za-z0-9._]*) exit #{@app_not_found} ;; esac
    a shell pm path "$1" 2>/dev/null | grep -q '^package:' || exit #{@app_not_found}
  }
  # Installs the APK at $1 (replacing a copy, test-only builds allowed) and
  # prints its package name: the third-party package whose APK path is new,
  # since every install, a reinstall too, gets a fresh code path. The
  # template has no build-tools, so `apkanalyzer manifest` cannot read it.
  install_apk() {
    before="$(a shell pm list packages -f -3 | tr -d '\\r')"
    out="$(a install -r -t "$1" 2>&1)" || {
      case "$out" in
        *INSTALL_FAILED_NO_MATCHING_ABIS*) exit #{@not_simulator_app} ;;
        *INSTALL_PARSE_FAILED*|*INSTALL_FAILED_INVALID_APK*) echo "The file is not an APK." >&2; exit #{@not_simulator_app} ;;
      esac
      printf '%s\\n' "$out" >&2; exit 1; }
    id="$(a shell pm list packages -f -3 | tr -d '\\r' | grep -vxF -e "$before" | sed -n 's/^package:.*=//p' | head -n 1)"
    [ -n "$id" ] || { echo "The APK installed, but its package was not found." >&2; exit 1; }
    printf '%s' "$id"
  }
  # Restarts the app at its launcher activity.
  launch_package() {
    activity="$(a shell cmd package resolve-activity --brief -c android.intent.category.LAUNCHER "$1" | tr -d '\\r' | tail -n 1)"
    case "$activity" in */*) ;; *) echo "The app has no launcher activity." >&2; exit 1 ;; esac
    a shell am start -W -S -n "$activity" >&2 || exit 1
  }
  # The screen's UI hierarchy (uiautomator's XML) into the file $1. A dump
  # fails while the screen animates ("could not get idle state"), so it
  # gets three tries a second apart.
  dump_ui() {
    for _ in 1 2 3; do
      a shell uiautomator dump /sdcard/tuist-ui.xml >/dev/null 2>&1 && a exec-out cat /sdcard/tuist-ui.xml > "$1" && [ -s "$1" ] && return 0
      sleep 1
    done
    return 1
  }
  """

  # Android emulators run on a Linux sandbox of an `android` template: the
  # image holds the SDK under /opt/android with one x86_64 system image, and
  # boots the KVM kernel (infra/sandbox-kvm-kernel). A session's emulator has
  # its own AVD, named by the session, and its own console port, which
  # `$emulators/<session>/port` records, so its device ID is the adb serial
  # `emulator-<port>`. Every action resolves the session's serial and drives
  # only it: adb lists every emulator of the sandbox, and the sandbox, one
  # account's, is the boundary between accounts. Values reach the emulator's
  # own shell (`adb shell` joins its arguments into one command line) only
  # as numbers, validated names, or quoted by `shlex.quote`.
  @android_prelude """
                   set -u
                   export ANDROID_HOME=/opt/android ANDROID_SDK_ROOT=/opt/android
                   [ -x "$ANDROID_HOME/emulator/emulator" ] || exit #{@unsupported}
                   export ANDROID_AVD_HOME=/workspace/.tuist/avd
                   export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
                   session="${TUIST_SESSION:-device}"
                   case "$session" in .* | *[!A-Za-z0-9._-]*) exit 1 ;; esac
                   emulators=/workspace/.tuist/emulators
                   dir="$emulators/$session"
                   s=""; [ -s "$dir/port" ] && s="emulator-$(cat "$dir/port")"
                   a() { timeout 60 adb -s "$s" "$@"; }
                   booted() { [ "$(timeout 5 adb -s "$1" shell getprop sys.boot_completed 2>/dev/null | tr -d '\\r')" = 1 ]; }
                   # Prints the sandbox's emulators (only the session's with `TUIST_SESSION`)
                   # in simctl's JSON shape, keyed by runtime (`Android-14`).
                   list() {
                     for d in "$emulators"/*/; do
                       [ -s "$d/port" ] || continue
                       name="$(basename "$d")"
                       [ -z "${TUIST_SESSION:-}" ] || [ "$name" = "$session" ] || continue
                       id="emulator-$(cat "$d/port")"
                       if booted "$id"; then state=Booted; elif adb devices | grep -q "^$id"; then state=Booting; else state=Shutdown; fi
                       jq -cn --arg id "$id" --arg name "$(cat "$d/device" 2>/dev/null)" --arg state "$state" \\
                         --arg rt "Android-$(cat "$d/release" 2>/dev/null || echo unknown)" '{rt: $rt, d: {udid: $id, name: $name, state: $state}}'
                     done | jq -s '{devices: (group_by(.rt) | map({key: .[0].rt, value: map(.d)}) | from_entries)}'
                   }
                   """ <> @android_helpers

  # Creates the session's AVD of the hardware profile `$TUIST_DEVICE` (such
  # as `pixel_7`, as `avdmanager list device -c` names them) on the image's
  # newest system image. The emulator itself starts as a sandbox command
  # (`@android_emulator_script`).
  @android_create_script @android_prelude <>
                           """
                           [ -z "$s" ] || { echo "The session already has an emulator." >&2; exit 1; }
                           case "$TUIST_DEVICE" in "" | *[!A-Za-z0-9._-]*) exit #{@device_not_found} ;; esac
                           image="$(ls -d "$ANDROID_HOME"/system-images/android-*/*/x86_64 2>/dev/null | sort -V | tail -n 1)"
                           [ -n "$image" ] || { echo "The sandbox has no Android system image." >&2; exit 1; }
                           package="$(printf '%s' "${image#"$ANDROID_HOME"/}" | tr / ';')"
                           mkdir -p "$ANDROID_AVD_HOME" "$dir" || exit 1
                           err="$(mktemp /tmp/tuist-avd.XXXXXX)"; trap 'rm -f "$err"' EXIT
                           echo no | avdmanager create avd --force -n "$session" -k "$package" -d "$TUIST_DEVICE" >/dev/null 2>"$err" || {
                             rm -rf "$dir"
                             grep -q "No device found" "$err" && exit #{@device_not_found}
                             cat "$err" >&2; exit 1; }
                           # A hardware keyboard lets `input text` reach every field.
                           echo "hw.keyboard = yes" >> "$ANDROID_AVD_HOME/$session.avd/config.ini"
                           printf '%s' "$TUIST_DEVICE" > "$dir/device"
                           """

  # Runs the session's emulator for as long as the sandbox command lives.
  # The command holds the sandbox's residency, so the sandbox never pauses
  # under a running emulator: Firecracker snapshots carry no nested state,
  # and a restored guest panicked in the emulator's KVM ioctl (staging,
  # 2026-12-14). Ports are taken under a lock, so concurrent creates on one
  # sandbox never share one. Two cores and 2 GiB each; an idle API 34
  # emulator held 3.6 GiB resident with its graphics and caches. Its gRPC
  # control port, which the live view (`@android_view_serve_script`) streams
  # from, listens on the loopback 3000 above the console port and takes only
  # the token the emulator writes to its discovery file.
  @android_emulator_script @android_prelude <>
                             """
                             [ -w /dev/kvm ] || sudo -n chmod 666 /dev/kvm 2>/dev/null
                             mkdir -p "$dir" || exit 1
                             exec 9>"$emulators/.lock"; flock 9
                             port=""
                             for p in $(seq 5554 2 5584); do
                               grep -qsx "$p" "$emulators"/*/port && continue
                               port="$p"; break
                             done
                             [ -n "$port" ] || { echo "No emulator port is free." >&2; exit 1; }
                             echo "$port" > "$dir/port"
                             exec 9>&-
                             exec emulator -avd "$session" -port "$port" -no-window -no-audio -no-boot-anim -no-snapshot \\
                               -grpc "$((port + 3000))" -grpc-use-token \\
                               -gpu swiftshader_indirect -memory 2048 -cores 2 > "$dir/log" 2>&1 < /dev/null
                             """

  # Waits for the emulator the command started to finish booting, wakes and
  # unlocks it, and keeps its screen on, since a warm one waits up to an hour
  # for its claim (`Simulators.refill_warm/0`), then prints its serial and the
  # session's devices. Two API 34 emulators cold booted in 21 and 23 s on
  # staging.
  @android_await_boot_script @android_prelude <>
                               """
                               for _ in $(seq 20); do [ -s "$dir/port" ] && break; sleep 0.5; done
                               [ -s "$dir/port" ] || { echo "The emulator did not start." >&2; exit 1; }
                               s="emulator-$(cat "$dir/port")"
                               for _ in $(seq #{@emulator_boot_seconds}); do
                                 booted "$s" && break
                                 pgrep -f -- "-avd $session" >/dev/null || { tail -n 20 "$dir/log" >&2; exit 1; }
                                 sleep 1
                               done
                               booted "$s" || { echo "The emulator did not boot in #{@emulator_boot_seconds} s." >&2; tail -n 20 "$dir/log" >&2; exit 1; }
                               a shell getprop ro.build.version.release | tr -d '\\r' > "$dir/release"
                               a shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1
                               a shell wm dismiss-keyguard >/dev/null 2>&1
                               a shell svc power stayon true >/dev/null 2>&1
                               printf '%s\\n' "$s"
                               list
                               """

  @android_list_script @android_prelude <> "list\n"

  # Stops the session's emulator, which ends its command, and removes its
  # AVD. Without a device it cleans up after a create that failed.
  @android_delete_script @android_prelude <>
                           """
                           [ -z "${TUIST_DEVICE:-}" ] || [ "$TUIST_DEVICE" = "$s" ] || exit #{@device_not_found}
                           [ -z "$s" ] || timeout 10 adb -s "$s" emu kill >/dev/null 2>&1
                           pkill -f -- "-avd $session" 2>/dev/null
                           rm -rf "$dir" "$ANDROID_AVD_HOME/$session.avd" "$ANDROID_AVD_HOME/$session.ini"
                           """

  # The emulator records its own display (`adb emu screenrecord`, VP9 in
  # WebM), which kept the emulator running under SwiftShader where Android's
  # `screenrecord` crashed it (production, 2026-12-17). It needs no command
  # of its own: the emulator's command already keeps the host awake.
  # `$dir/recording` holds when the recording started and its file, so a
  # start before its limit keeps it, as on a Mac. `adb emu` exits 0 even when
  # the emulator answers `KO`, so its answer is read.
  @android_recording """
  rec="$dir/recording"
  started="$(sed -n 1p "$rec" 2>/dev/null)"; file="$(sed -n 2p "$rec" 2>/dev/null)"
  """

  # Scaled like a screenshot, to the longer side's #{@max_side} pixels.
  @android_record_start_script @android_prelude <>
                                 @android_recording <>
                                 """
                                 require_emulator
                                 [ -n "$started" ] && [ $(( $(date +%s) - started )) -lt #{@max_recording_seconds} ] && exit 0
                                 size="$(a shell wm size | tr -d '\\r' | awk -F'[ x]' -v m=#{@max_side} '/^Physical size/ {
                                   w = $3; h = $4; l = (w > h ? w : h); if (l > m) { w = int(w * m / l / 2) * 2; h = int(h * m / l / 2) * 2 }
                                   print w "x" h }')"
                                 new="$dir/video-$(date +%s).webm"
                                 out="$(a emu screenrecord start ${size:+--size "$size"} --time-limit #{@max_recording_seconds} "$new" | tr -d '\\r')"
                                 case "$out" in
                                   *"already started"*) exit 0 ;;
                                   OK*) ;;
                                   *) echo "$out" >&2; exit 1 ;;
                                 esac
                                 [ -z "$file" ] || rm -f "$file"
                                 printf '%s\\n%s\\n' "$(date +%s)" "$new" > "$rec"
                                 """

  # Stops the recording, or takes the file of one that reached its limit,
  # converts it to an H.264 MP4 like a Mac's (8 s took 1 s, production,
  # 2026-12-17) and PUTs it to the account's storage. Prints its size in bytes.
  @android_record_stop_script @android_prelude <>
                                @android_recording <>
                                """
                                [ -z "$s" ] || a emu screenrecord stop >/dev/null 2>&1
                                rm -f "$rec"
                                [ -n "$file" ] && [ -s "$file" ] || exit #{@not_recording}
                                mp4="${file%.webm}.mp4"; trap 'rm -f "$file" "$mp4"' EXIT
                                last=""
                                for _ in $(seq #{@recording_stop_wait_seconds}); do
                                  now="$(stat -c %s "$file")"; [ "$now" = "$last" ] && break; last="$now"; sleep 0.5
                                done
                                ffmpeg -nostdin -v error -y -i "$file" -an -c:v libx264 -preset veryfast -crf 28 -pix_fmt yuv420p \\
                                  -movflags +faststart "$mp4" >&2 || { echo "Converting the recording failed." >&2; exit 1; }
                                curl -gfsS --retry 3 -H 'x-ms-blob-type: BlockBlob' -T "$mp4" "$TUIST_UPLOAD_URL" >&2 ||
                                  { echo "Uploading the recording failed." >&2; exit 1; }
                                wc -c < "$mp4" | tr -d ' '
                                """

  @android_launch_body """
  require_emulator
  app="${TUIST_APP_ID:-}"
  if [ -n "${TUIST_APP_PATH:-}" ]; then
    [ -f "$TUIST_APP_PATH" ] || exit #{@app_not_found}
    installed="$(install_apk "$TUIST_APP_PATH")" || exit $?
    [ -n "$app" ] || app="$installed"
  fi
  require_package "$app"
  launch_package "$app"
  printf '%s' "$app"
  """

  # An APK is itself a zip; an archive holding one (a zip or gzipped tar,
  # as uploads may be) is unpacked first. The download is named `.apk`
  # because `adb install` refuses any other file name.
  @android_install_script @android_prelude <>
                            @download <>
                            """
                            require_emulator
                            work="$(mktemp -d /tmp/tuist-install.XXXXXX)" || exit 1
                            trap 'rm -rf "$work"' EXIT
                            download "$work/download.apk" || { echo "Downloading the app failed." >&2; exit 1; }
                            apk="$work/download.apk"
                            if ! unzip -l "$apk" AndroidManifest.xml >/dev/null 2>&1; then
                              mkdir "$work/app" || exit 1
                              if [ "$(head -c 2 "$apk")" = PK ]; then unzip -q "$apk" -d "$work/app" >&2
                              else tar -xzf "$apk" -C "$work/app" >&2; fi || { echo "The download is not an APK, a zip or a gzipped tar archive." >&2; exit 1; }
                              apk="$(find "$work/app" -maxdepth 2 -type f -name '*.apk' | head -n 1)"
                              [ -n "$apk" ] || exit #{@app_not_found}
                            fi
                            id="$(install_apk "$apk")" || exit $?
                            if [ "${TUIST_LAUNCH:-}" = 1 ]; then launch_package "$id"; fi
                            printf '%s' "$id"
                            """

  @android_open_url_body """
  require_emulator
  a shell "am start -W -a android.intent.action.VIEW -d $(quote TUIST_URL)" >&2 || exit 1
  """

  # A tap by `id` (a resource ID, whole or after its `:id/`) or `label` (the
  # text or content description) taps the element's center, waiting up to 5
  # seconds for it. Keys are HID usage codes, as on iOS, mapped to Android
  # key codes: letters, digits, Return, Escape, Backspace, Tab, Space and the
  # arrows. Text goes through `input text`, which takes ASCII only.
  @android_input_body """
  require_emulator
  case "$TUIST_INPUT" in
    tap)
      if [ -n "${TUIST_ID:-}${TUIST_LABEL:-}" ]; then
        xml="$(mktemp /tmp/tuist-ui.XXXXXX)"; trap 'rm -f "$xml"' EXIT
        point=""
        for _ in 1 2 3 4 5; do
          dump_ui "$xml" && point="$(python3 - "$xml" <<'PY'
  import os, re, sys
  import xml.etree.ElementTree as ET
  want_id, want_label = os.environ.get("TUIST_ID", ""), os.environ.get("TUIST_LABEL", "")
  for node in ET.parse(sys.argv[1]).iter("node"):
      rid = node.get("resource-id", "")
      if (want_id and (rid == want_id or rid.endswith(":id/" + want_id))) or (
          want_label and want_label in (node.get("text"), node.get("content-desc"))):
          x1, y1, x2, y2 = map(int, re.findall("[0-9]+", node.get("bounds", "")))
          print((x1 + x2) // 2, (y1 + y2) // 2)
          break
  PY
  )"
          [ -n "$point" ] && break
          sleep 1
        done
        [ -n "$point" ] || exit #{@element_not_found}
        a shell input tap $point >&2 || exit 1
      else
        a shell input tap "${TUIST_X%.*}" "${TUIST_Y%.*}" >&2 || exit 1
      fi ;;
    swipe) a shell input swipe "${TUIST_X%.*}" "${TUIST_Y%.*}" "${TUIST_END_X%.*}" "${TUIST_END_Y%.*}" 300 >&2 || exit 1 ;;
    type)
      text="$(python3 -c 'import os, shlex; print(shlex.quote(os.environ["TUIST_TEXT"].replace(" ", "%s")))')"
      a shell "input text $text" >&2 || exit 1 ;;
    key)
      k="$TUIST_KEY"
      if [ "$k" -ge 4 ] && [ "$k" -le 29 ]; then code=$((k + 25))
      elif [ "$k" -ge 30 ] && [ "$k" -le 38 ]; then code=$((k - 22))
      else
        case "$k" in
          39) code=7 ;; 40) code=66 ;; 41) code=111 ;; 42) code=67 ;; 43) code=61 ;; 44) code=62 ;;
          79) code=22 ;; 80) code=21 ;; 81) code=20 ;; 82) code=19 ;;
          *) echo "Android has no key for HID usage $k." >&2; exit 1 ;;
        esac
      fi
      a shell input keyevent "$code" >&2 || exit 1 ;;
    button)
      case "$TUIST_BUTTON" in
        home) code=KEYCODE_HOME ;; back) code=KEYCODE_BACK ;; lock | side-button) code=KEYCODE_POWER ;;
        *) echo "Android has no $TUIST_BUTTON button." >&2; exit 1 ;;
      esac
      a shell input keyevent "$code" >&2 || exit 1 ;;
    *) exit 1 ;;
  esac
  printf '%s' "$s"
  """

  # The hierarchy in AXe's shape, so agents read one format on both
  # platforms: `AXLabel` is the content description or the text,
  # `AXUniqueId` the resource ID, and frames are in pixels, the units
  # `input` takes.
  @android_describe_ui_body """
  require_emulator
  xml="$(mktemp /tmp/tuist-ui.XXXXXX)"; trap 'rm -f "$xml"' EXIT
  dump_ui "$xml" || exit 1
  printf '%s\\n' "$s"
  python3 - "$xml" <<'PY'
  import json, re, sys
  import xml.etree.ElementTree as ET
  def element(node):
      x1, y1, x2, y2 = (list(map(int, re.findall("[0-9]+", node.get("bounds", "")))) + [0, 0, 0, 0])[:4]
      return {
          "AXLabel": node.get("content-desc") or node.get("text") or None,
          "AXUniqueId": node.get("resource-id") or None,
          "AXValue": node.get("text") or None,
          "frame": {"x": x1, "y": y1, "width": x2 - x1, "height": y2 - y1},
          "role": node.get("class"),
          "type": (node.get("class") or "").rsplit(".", 1)[-1],
          "enabled": node.get("enabled") == "true",
          "children": [element(child) for child in node if child.tag == "node"],
      }
  root = ET.parse(sys.argv[1]).getroot()
  print(json.dumps([element(child) for child in root if child.tag == "node"]))
  PY
  """

  @android_screenshot_body """
  [ "$TUIST_TARGET" = device ] || exit #{@unsupported}
  require_emulator
  png="$(mktemp /tmp/tuist-screenshot.XXXXXX)"; jpg="$png.jpg"
  trap 'rm -f "$png" "$jpg"' EXIT
  a exec-out screencap -p > "$png" && [ -s "$png" ] || exit 1
  convert "$png" -resize '#{@max_side}x#{@max_side}>' -quality 80 "jpg:$jpg" >&2 || exit 1
  identify -format '%w %h\\n' "$jpg"
  base64 -w 0 < "$jpg"
  """

  # The app's log: every line its user ID wrote to the main, system and
  # crash buffers, so a crash's stack trace (AndroidRuntime's FATAL
  # EXCEPTION) is in it. Prints 1 when it cut, else 0, then the log.
  @android_logs_script @android_prelude <>
                         """
                         require_emulator
                         require_package "$TUIST_APP_ID"
                         uid="$(a shell pm list packages -U "$TUIST_APP_ID" | tr -d '\\r' | sed -n "s/^package:$TUIST_APP_ID uid:\\([0-9]*\\).*/\\1/p" | head -n 1)"
                         [ -n "$uid" ] || exit #{@app_not_found}
                         out="$(mktemp /tmp/tuist-logs.XXXXXX)" || exit 1; trap 'rm -f "$out"' EXIT
                         a shell "logcat -d -b main -b system -b crash -v threadtime --uid=$uid -T \\$((\\$(date +%s) - $TUIST_SINCE)).000" > "$out" || exit 1
                         if [ "$(wc -c < "$out")" -gt #{@max_output_bytes} ]; then echo 1; tail -c #{@max_output_bytes} "$out" | sed 1d
                         else echo 0; cat "$out"; fi
                         """

  @android_apps_script @android_prelude <>
                         """
                         require_emulator
                         a shell 'pm list packages -3 | tr -d "\\r" | sed -n "s/^package://p" | while IFS= read -r p; do
                           [ -n "$p" ] || continue
                           v="$(dumpsys package "$p" 2>/dev/null | sed -n "s/^[[:space:]]*versionName=//p" | head -n 1 | tr -d "\\r\\t")"
                           printf "%s\\t\\t%s\\t[]\\n" "$p" "$v"
                         done'
                         """

  # An emulator's live view is emuview (infra/sandbox-image/emuview), which
  # speaks simstream's protocol from the emulator's gRPC screen stream, so it
  # runs, waits and idles out as simstream does on a Mac. A host of a
  # template from before emuview answers `:view_unavailable`, as does an
  # emulator started without its control port, which emuview exits 3 on.
  @android_view_bin "/usr/local/bin/emuview"
  @android_view """
  view="$dir/view"
  pid="$(cat "$view/pid" 2>/dev/null)"
  serving() { [ -n "$pid" ] && lsof -nP -a -p "$pid" -iTCP:"$TUIST_VIEW_PORT" -sTCP:LISTEN >/dev/null 2>&1; }
  """

  @android_view_status_script @android_prelude <>
                                @android_view <>
                                """
                                require_emulator
                                [ -x #{@android_view_bin} ] || exit #{@view_unavailable}
                                if serving; then echo running; else rm -f "$view/pid"; echo stopped; fi
                                """

  @android_view_serve_script @android_prelude <>
                               @android_view <>
                               """
                               mkdir -p "$view" || exit 1
                               echo $$ > "$view/pid"
                               exec #{@android_view_bin} serve --serial "$s" --port "$TUIST_VIEW_PORT" \\
                                 --scale "$TUIST_VIEW_SCALE" --bitrate "$TUIST_VIEW_BITRATE" --idle-exit #{@view_idle_seconds} \\
                                 > "$view/out" 2> "$view/log"
                               """

  # emuview listens once the emulator answers its first gRPC call, under a
  # second (production, 2026-12-18).
  @android_view_wait_script @android_prelude <>
                              @android_view <>
                              """
                              for _ in $(seq #{@view_wait_seconds * 5}); do
                                pid="$(cat "$view/pid" 2>/dev/null)"
                                serving && exit 0
                                if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
                                  grep -q "without its gRPC control port" "$view/log" 2>/dev/null && exit #{@view_unavailable}
                                  break
                                fi
                                sleep 0.2
                              done
                              echo "The emulator's view did not start." >&2
                              tail -c 2000 "$view/log" >&2 2>/dev/null
                              exit 1
                              """

  # Android on a `linux-*` sandbox of a rack Mac, an arm64 Linux guest with
  # nested virtualization (`cuttlefish?/1`), is Cuttlefish: Google ships no
  # arm64 Linux build of the SDK emulator. The image holds Cuttlefish's host
  # tools and one Android phone build in /opt/cuttlefish
  # (infra/linux-sandbox-image), the HOME launch_cvd runs in, so a sandbox
  # runs one emulator, Cuttlefish's first instance, whose adb serial
  # `127.0.0.1:6520` is its device ID. The session that created it owns it,
  # as `$emulators/<session>` records, and the other scripts are the SDK
  # emulator's (`@android_helpers`).
  @cuttlefish_prelude """
                      set -u
                      cf=/opt/cuttlefish
                      [ -x "$cf/bin/launch_cvd" ] || exit #{@unsupported}
                      export HOME="$cf" PATH="$cf/bin:$PATH"
                      session="${TUIST_SESSION:-device}"
                      case "$session" in .* | *[!A-Za-z0-9._-]*) exit 1 ;; esac
                      emulators=/home/runner/.tuist/emulators
                      dir="$emulators/$session"
                      serial=127.0.0.1:6520
                      s=""; [ -s "$dir/started" ] && s="$serial"
                      # A new adb server has forgotten the TCP device, so every call connects
                      # first; connecting to a connected device changes nothing.
                      a() { timeout 5 adb connect "$s" >/dev/null 2>&1; timeout 60 adb -s "$s" "$@"; }
                      booted() {
                        timeout 5 adb connect "$1" >/dev/null 2>&1
                        [ "$(timeout 5 adb -s "$1" shell getprop sys.boot_completed 2>/dev/null | tr -d '\\r')" = 1 ]
                      }
                      # launch_cvd execs `cvd create`, whose cvd_internal_start assembles the
                      # device before it starts run_cvd, which then runs it. Process names
                      # are cut to 15 characters.
                      running() { pgrep -u "$(id -u)" -x 'launch_cvd|cvd|cvd_internal_st.*|run_cvd' >/dev/null; }
                      # Prints the sandbox's emulator (only the session's with `TUIST_SESSION`)
                      # in simctl's JSON shape, keyed by runtime (`Android-17`).
                      list() {
                        for d in "$emulators"/*/; do
                          [ -s "$d/started" ] || continue
                          name="$(basename "$d")"
                          [ -z "${TUIST_SESSION:-}" ] || [ "$name" = "$session" ] || continue
                          if booted "$serial"; then state=Booted; elif running; then state=Booting; else state=Shutdown; fi
                          jq -cn --arg id "$serial" --arg name "$(cat "$d/device" 2>/dev/null)" --arg state "$state" \\
                            --arg rt "Android-$(cat "$d/release" 2>/dev/null || echo unknown)" '{rt: $rt, d: {udid: $id, name: $name, state: $state}}'
                        done | jq -s '{devices: (group_by(.rt) | map({key: .[0].rt, value: map(.d)}) | from_entries)}'
                      }
                      """ <> @android_helpers

  # Claims the sandbox's one emulator for the session, under a lock so two
  # creates never both claim it. Cuttlefish has no hardware profiles: the
  # image's build is a phone, and `$TUIST_DEVICE` only names it.
  @cuttlefish_create_script @cuttlefish_prelude <>
                              """
                              case "$TUIST_DEVICE" in "" | *[!A-Za-z0-9._-]*) exit #{@device_not_found} ;; esac
                              mkdir -p "$emulators" || exit 1
                              exec 9>"$emulators/.lock"; flock 9
                              for d in "$emulators"/*/; do
                                [ -d "$d" ] || continue
                                echo "The sandbox already runs an emulator, $(cat "$d/device" 2>/dev/null): a Linux sandbox on a Mac runs one. Delete it first." >&2
                                exit 1
                              done
                              running && { echo "Cuttlefish already runs in the sandbox outside the device tools; stop it with stop_cvd first." >&2; exit 1; }
                              mkdir -p "$dir" && printf '%s' "$TUIST_DEVICE" > "$dir/device"
                              """

  # Runs Cuttlefish for as long as the sandbox command lives, so the
  # command holds the sandbox's residency. Without `--daemon`, launch_cvd
  # streams its logs and needs a terminal, so it runs as a daemon, and the
  # command waits for run_cvd to end. launch_cvd reads
  # its parent's executable, which it may not when the parent is the guest
  # bridge's sudo, so this shell stays its parent rather than exec'ing it.
  # It takes all but two of the guest's vCPUs and all but 3 GiB of its
  # memory, at most 8 GiB, which booted Android 17 in 43 s on an 8 vCPU,
  # 16 GiB sandbox (production, 2026-12-21). The image turns on shmem huge
  # pages, without which the boot took over 20 minutes.
  @cuttlefish_emulator_script @cuttlefish_prelude <>
                                """
                                systemctl is-active --quiet cuttlefish-host-resources || sudo -n systemctl start cuttlefish-host-resources
                                cpus="$(nproc)"; cpus=$((cpus > 4 ? cpus - 2 : 2))
                                memory="$(awk '/^MemTotal:/ { m = int($2 / 1024) - 3072; if (m > 8192) m = 8192; print m }' /proc/meminfo)"
                                [ "$memory" -ge 2048 ] || { echo "The sandbox has too little memory for an emulator; create it with 8 GB or more." >&2; exit 1; }
                                date +%s > "$dir/started"
                                cd "$cf" || exit 1
                                launch_cvd --daemon --gpu_mode=guest_swiftshader --cpus="$cpus" --memory_mb="$memory" --enable_audio=false \\
                                  --report_anonymous_usage_stats=n --resume=false --boot_timeout_secs=#{@cuttlefish_boot_seconds} \\
                                  > "$dir/log" 2>&1 < /dev/null || exit 1
                                while running; do sleep 5; done
                                """

  # Waits for Android to finish booting, then wakes, unlocks and keeps the
  # screen on, as for the SDK emulator. Cuttlefish shows its lock screen
  # again after boot (and after the screen sleeps), hiding the app a first
  # launch opens, so the lock screen is turned off.
  @cuttlefish_await_boot_script @cuttlefish_prelude <>
                                  """
                                  for _ in $(seq 20); do [ -s "$dir/started" ] && break; sleep 0.5; done
                                  [ -s "$dir/started" ] || { echo "The emulator did not start." >&2; exit 1; }
                                  s="$serial"
                                  for _ in $(seq #{@cuttlefish_boot_seconds}); do
                                    booted "$s" && break
                                    running || { tail -n 20 "$dir/log" >&2; exit 1; }
                                    sleep 1
                                  done
                                  booted "$s" || { echo "The emulator did not boot in #{@cuttlefish_boot_seconds} s." >&2; tail -n 20 "$dir/log" >&2; exit 1; }
                                  a shell getprop ro.build.version.release | tr -d '\\r' > "$dir/release"
                                  a shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1
                                  a shell locksettings set-disabled true >/dev/null 2>&1
                                  a shell wm dismiss-keyguard >/dev/null 2>&1
                                  a shell svc power stayon true >/dev/null 2>&1
                                  printf '%s\\n' "$s"
                                  list
                                  """

  # Stops Cuttlefish, which ends its command, and frees the sandbox's
  # emulator. Without a device it cleans up after a create that failed,
  # leaving alone an emulator another session owns.
  @cuttlefish_delete_script @cuttlefish_prelude <>
                              """
                              [ -d "$dir" ] || { [ -z "${TUIST_DEVICE:-}" ] && exit 0; exit #{@device_not_found}; }
                              [ -z "${TUIST_DEVICE:-}" ] || [ "$TUIST_DEVICE" = "$serial" ] || exit #{@device_not_found}
                              if running; then timeout 60 stop_cvd >/dev/null 2>&1 || pkill -u "$(id -u)" -x run_cvd; fi
                              rm -rf "$dir"
                              """

  @cuttlefish_scripts %{
    list: @cuttlefish_prelude <> "list\n",
    create: @cuttlefish_create_script,
    await_boot: @cuttlefish_await_boot_script,
    emulator: @cuttlefish_emulator_script,
    delete: @cuttlefish_delete_script,
    launch: @cuttlefish_prelude <> @android_launch_body,
    open_url: @cuttlefish_prelude <> @android_open_url_body,
    input: @cuttlefish_prelude <> @android_input_body,
    describe_ui: @cuttlefish_prelude <> @android_describe_ui_body,
    screenshot: @cuttlefish_prelude <> @android_screenshot_body
  }

  @scripts %{
    list: @list_script,
    create: @create_script,
    delete: @delete_script,
    save: @save_script,
    restore: @restore_script,
    discard: @discard_script,
    boot: @boot_script,
    launch: @launch_script,
    install: @install_script,
    open_url: @open_url_script,
    batch: @batch_script,
    describe_ui: @describe_ui_script,
    logs: @logs_script,
    crashes: @crashes_script,
    crash: @crash_script,
    network: @network_script,
    record_stop: @record_stop_script,
    screenshot: @screenshot_script,
    view_status: @view_status_script,
    view_wait: @view_wait_script,
    desktop_view_status: @desktop_view_status_script,
    location: @location_script,
    push: @push_script,
    settings: @settings_script,
    status_bar: @status_bar_script,
    clipboard: @clipboard_script,
    set_clipboard: @set_clipboard_script,
    privacy: @privacy_script,
    apps: @apps_script
  }

  @android_scripts %{
    list: @android_list_script,
    create: @android_create_script,
    await_boot: @android_await_boot_script,
    emulator: @android_emulator_script,
    delete: @android_delete_script,
    launch: @android_prelude <> @android_launch_body,
    install: @android_install_script,
    open_url: @android_prelude <> @android_open_url_body,
    input: @android_prelude <> @android_input_body,
    describe_ui: @android_prelude <> @android_describe_ui_body,
    screenshot: @android_prelude <> @android_screenshot_body,
    logs: @android_logs_script,
    apps: @android_apps_script,
    record_start: @android_record_start_script,
    record_stop: @android_record_stop_script,
    view_status: @android_view_status_script,
    view_wait: @android_view_wait_script
  }

  @doc false
  def screenshot_script, do: @screenshot_script

  @doc """
  The available devices, each with its `id` (a simulator's UDID), `name`,
  `platform` (such as `ios`), `runtime` (such as `iOS 27.2`) and `state`
  (`Booted`, `Shutdown`, `Booting`).

  Every device function takes an optional `session`: with it, it works on
  that agent session's own devices, the ones `create/3` made for it in
  the session's device set; without it, on the Mac's.
  """
  def list(%Sandbox{} = sandbox, session \\ nil) do
    with {:ok, stdout} <- run(sandbox, :list, with_session(%{}, session)), do: devices(stdout)
  end

  @doc """
  Creates a device of the type named `device` (such as `iPhone 18 Pro`) and
  boots it, waiting up to #{@create_wait_seconds} seconds: a clone of one the
  image warmed boots in about 4 seconds, a new one in about 30. Returns the
  device, whose `state` is still `Booting` when it took longer. A simulator
  takes `runtime:` (such as `iOS 27.2`), else the newest runtime has it.
  """
  def create(%Sandbox{} = sandbox, device, session \\ nil, opts \\ []) do
    if sandbox.platform == :linux or android?(sandbox),
      do: create_emulator(sandbox, device, session),
      else: create_simulator(sandbox, device, session, opts)
  end

  # An emulator is the session's AVD, or a Mac's Linux sandbox's Cuttlefish,
  # run by a sandbox command that holds the sandbox's residency (so it never
  # pauses under it), then waited on until Android reports it booted. A
  # failure removes what the create made.
  defp create_emulator(sandbox, device, session) do
    env = with_session(%{"TUIST_DEVICE" => device}, session)
    boot_seconds = if cuttlefish?(sandbox), do: @cuttlefish_boot_seconds, else: @emulator_boot_seconds

    result =
      with {:ok, _} <- run(sandbox, :create, env, 120, device),
           {:ok, _command} <- start_emulator(sandbox, env),
           {:ok, stdout} <- run(sandbox, :await_boot, env, boot_seconds + 30, device),
           [serial, json] <- String.split(stdout, "\n", parts: 2),
           {:ok, devices} <- devices(json),
           %{} = found <- Enum.find(devices, &(&1.id == serial)) do
        {:ok, found}
      else
        {:error, _reason} = error -> error
        _ -> {:error, {:simulator_failed, "The sandbox did not report the emulator it created."}}
      end

    with {:error, reason} when reason != :devices_unsupported <- result,
         do: run(sandbox, :delete, Map.delete(env, "TUIST_DEVICE"), 60)

    result
  end

  # With `helper: %{port: port, token: token}`, a session's device also gets
  # its resident helper on that Mac port (`@helper`), and the device answered
  # carries `helper: true` when it did.
  defp create_simulator(sandbox, device, session, opts) do
    env =
      %{"TUIST_DEVICE" => device}
      |> with_session(session)
      |> Map.merge(if runtime = opts[:runtime], do: %{"TUIST_RUNTIME" => runtime}, else: %{})
      |> with_helper(opts[:helper])

    sandbox
    |> run(:create, env, @create_wait_seconds + @axe_warm_seconds + 30, device)
    |> booted_device(opts[:helper])
  end

  defp with_helper(env, nil), do: env

  defp with_helper(env, helper),
    do: Map.merge(env, %{"TUIST_HELPER_PORT" => to_string(helper.port), "TUIST_HELPER_TOKEN" => helper.token})

  # The create and restore scripts print the device's UDID, whether it got
  # its resident helper, then the session's devices.
  defp booted_device({:ok, stdout}, helper) do
    with [udid, helper_line, json] <- String.split(stdout, "\n", parts: 3),
         {:ok, devices} <- devices(json),
         %{} = found <- Enum.find(devices, &(&1.id == udid)) do
      {:ok, if(helper, do: Map.put(found, :helper, helper_line == "1"), else: found)}
    else
      {:error, _reason} = error -> error
      _ -> {:error, {:simulator_failed, "The sandbox did not report the device it created."}}
    end
  end

  defp booted_device({:error, _reason} = error, _helper), do: error

  @doc """
  Saves the session's simulator `device` to `upload_url` (a presigned PUT)
  and returns the saved copy's size in bytes as `{:ok, bytes}`. The device is
  left shut down on the Mac, for `delete/3` to remove once the save is
  recorded; a failed save boots it again.
  """
  def save(%Sandbox{} = sandbox, device, session, upload_url) do
    env = with_session(%{"TUIST_DEVICE" => device, "TUIST_UPLOAD_URL" => upload_url}, session)

    with {:ok, stdout} <- run(sandbox, :save, env, 300, device) do
      case Integer.parse(String.trim(stdout)) do
        {bytes, ""} when bytes > 0 -> {:ok, bytes}
        _ -> {:error, {:simulator_failed, "The sandbox did not report the saved device's size."}}
      end
    end
  end

  @doc """
  Restores the simulator `device` that `save/4` stored at `download_url`
  into the session's device set and boots it, as `create/4` does, `helper:`
  included. Returns the device, or `:saved_runtime_gone` when the Mac no
  longer has its iOS version. A failure leaves nothing of it on the Mac.
  Called again for the same `copy` after its answer was lost, it returns the
  same device; `copy` names the save, so each pause needs its own.
  """
  def restore(%Sandbox{} = sandbox, device, session, download_url, copy, opts \\ []) do
    env =
      %{"TUIST_DEVICE" => device, "TUIST_DOWNLOAD_URL" => download_url, "TUIST_COPY" => copy}
      |> with_session(session)
      |> with_helper(opts[:helper])

    sandbox
    |> run(:restore, env, 300 + @restore_wait_seconds + @create_wait_seconds + @axe_warm_seconds, device)
    |> booted_device(opts[:helper])
  end

  @doc """
  Takes the session's `device` off the Mac once it is saved, or what a restore
  left of it, so that `restore/6` can put it back on the same Mac.
  """
  def discard(%Sandbox{} = sandbox, device, session) do
    with {:ok, _} <- run(sandbox, :discard, with_session(%{"TUIST_DEVICE" => device}, session), 60, device), do: :ok
  end

  @doc """
  Deletes the device with ID `device`, which must be one `create/3` made, so
  the image's own devices stay.
  """
  def delete(%Sandbox{} = sandbox, device, session \\ nil) do
    with {:ok, _} <- run(sandbox, :delete, with_session(%{"TUIST_DEVICE" => device}, session), 60, device),
         do: {:ok, %{id: device, deleted: true}}
  end

  @doc """
  Boots the device named by `device` (a name or ID) and opens the Simulator
  app, waiting up to #{@boot_wait_seconds} seconds for it to finish booting.
  Booting a booted one succeeds. Returns the device, whose `state` is still
  `Booting` when it took longer.
  """
  def boot(%Sandbox{} = sandbox, device, session \\ nil) do
    env = with_session(%{"TUIST_DEVICE" => device}, session)

    with {:ok, stdout} <- run(sandbox, :boot, env, @boot_wait_seconds + 15, device),
         {:ok, devices} <- devices(stdout) do
      # A clone can share its name with the device it was cloned from.
      by_name = Enum.filter(devices, &(&1.name == device))

      case Enum.find(devices, &(&1.id == device)) || Enum.find(by_name, &(&1.state == "Booted")) || List.first(by_name) do
        nil -> {:error, {:device_not_found, device}}
        found -> {:ok, found}
      end
    end
  end

  @doc """
  Starts booting the image's newest Pro iPhone as a sandbox command and
  answers at once, so a Mac a session builds on has a booted simulator
  without the session asking for one: a first boot took 20–28 seconds until
  ready and the Mac stayed busy for about a minute after (measured on Xcode
  27.2, 2026-11). The boot waits for the session's first commands, such as
  its sync, to end, so they don't run on a saturated guest; a device action
  starts it at once and waits for it.

  Before that it starts the compilation cache proxy, signed in with the CI
  grant the Mac's snapshot was built with, bounded by the cache access of
  `created_by`, who created the Mac (`{:repository_mac, created_by}`, see
  `Tuist.Sandboxes.CommandCredentials`).
  """
  def boot_in_background(%Sandbox{platform: :darwin} = sandbox, created_by) do
    # It boots the simulator while the repository's setup runs, and links the
    # Metal toolchain at once, in parallel, so the session's first command
    # finds the link made (`ClaudeCodeSnapshots.link_metal_toolchain_script/0`),
    # and fills xcrun's lookup cache (`@warm_xcrun_script`) the same way.
    Commands.start(sandbox, %{
      command: "/bin/bash",
      args: [
        "-c",
        "{\n#{ClaudeCodeSnapshots.link_metal_toolchain_script()}} > /dev/null 2>&1 &\n" <>
          "{\n#{@warm_xcrun_script}} > /dev/null 2>&1 &\n" <> @background_boot_script
      ],
      # The repository's setup command (`RepositoryBoot`, the sandbox's ID)
      # starts alongside this one, so it may not exist yet when the deferral
      # notes the commands to ignore.
      env: %{"TUIST_SETUP_COMMAND_ID" => sandbox.id},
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
    env =
      with_session(
        %{
          "TUIST_DEVICE" => opts[:device] || "booted",
          "TUIST_APP_ID" => opts[:app_id] || "",
          "TUIST_APP_PATH" => opts[:app_path] || ""
        },
        opts[:session]
      )

    with {:ok, app_id} <- run(sandbox, :launch, env, @background_boot_wait_seconds + 120, opts[:device]),
         do: {:ok, %{app_id: app_id, device: env["TUIST_DEVICE"]}}
  end

  @doc """
  Downloads the zipped simulator `.app` at `url`, installs it on `device`
  (default: the booted one) and, with `launch: true`, launches it, restarting
  a running copy. Returns its bundle ID. `url` must be one the server signed:
  the Mac fetches whatever it names. `on_progress` is called in this process
  with the downloaded and total bytes while the app downloads, and with both
  equal once the install starts.
  """
  def install(%Sandbox{} = sandbox, url, opts) do
    env =
      with_session(
        %{
          "TUIST_DEVICE" => opts[:device] || "booted",
          "TUIST_APP_URL" => url,
          "TUIST_LAUNCH" => if(opts[:launch], do: "1", else: ""),
          "TUIST_PROGRESS" => if(opts[:on_progress], do: "1", else: "")
        },
        opts[:session]
      )

    with {:ok, app_id} <-
           run(sandbox, :install, env, @background_boot_wait_seconds + 600, opts[:device], opts[:on_progress]),
         do: {:ok, %{app_id: app_id, device: env["TUIST_DEVICE"], launched: opts[:launch] == true}}
  end

  @doc "Opens `url` (a web page or the app's deep link) on `device` (default: the booted one)."
  def open_url(%Sandbox{} = sandbox, url, device \\ nil, session \\ nil) do
    env = with_session(%{"TUIST_DEVICE" => device || "booted", "TUIST_URL" => url}, session)

    with {:ok, _} <- run(sandbox, :open_url, env, @background_boot_wait_seconds + 60, device),
         do: {:ok, %{url: url, device: env["TUIST_DEVICE"]}}
  end

  @doc false
  def batch_script, do: @batch_script

  @doc "The hardware buttons `input` presses."
  def buttons, do: @buttons

  @doc """
  Sends one input to an Android emulator's `device` with adb: `tap` at
  `x`/`y` pixels, or on the element with accessibility `id` or `label`;
  `swipe` from `x`/`y` to `end_x`/`end_y`; `type` of `text`; `key` (a HID
  usage code, such as 40 for Return); or `button` (`home`, `back`, `lock`).
  Returns the input and the device's serial. iOS simulators take input
  through `batch/3` (`Tuist.Sandboxes.DeviceActions`).
  """
  def input(%Sandbox{} = sandbox, params) do
    with {:ok, env} <- input_env(params),
         {:ok, udid} <- run(sandbox, :input, env, @background_boot_wait_seconds + 60, params["device"]) do
      {:ok, %{input: params["input"], device: udid}}
    end
  end

  @doc """
  Runs `ops` on `device` (default: the booted one) in order, in one call, and
  answers `%{device: udid, results: [...], failed: index | nil}` with one
  result per op that ran: `ok`, and `error`, `message` and `matches` when it
  failed. With `stop_on_error` (the default) the first failure ends the batch.

  This is the boundary the resident helper (infra/simstream) takes over: it
  answers the same batch over its own connection. Until then
  `devices/batch.py` runs it with AXe in one exec. The ops:

    * `describeUI`: `tree`, the accessibility tree in AXe's shape.
    * `find` (`label` or `id`, `wait_ms`): `element`, the one visible enabled
      element with that exact label or identifier, waiting for it; refused
      with `element_not_found`, `element_ambiguous` (several match on a
      screen that stopped changing; `matches` lists them) or
      `element_disabled`.
    * `tap` (`x` and `y`, or `find`'s selector), `fill` (`find`'s selector
      and `text`: focuses a text field and replaces its text), `swipe`,
      `type`, `key`, `button`.
    * `settle` (`quiet_ms`, `timeout_ms`): waits until the screen stopped
      changing for `quiet_ms`; `settled` false when `timeout_ms` passed first.
  """
  def batch(%Sandbox{} = sandbox, ops, opts \\ []) do
    env =
      with_session(
        %{
          "TUIST_DEVICE" => opts[:device] || "booted",
          "TUIST_OPS" => JSON.encode!(%{ops: ops, stop_on_error: Keyword.get(opts, :stop_on_error, true)})
        },
        opts[:session]
      )

    waits = Enum.sum(Enum.map(ops, &((&1[:wait_ms] || 0) + (&1[:timeout_ms] || 0))))
    timeout = @background_boot_wait_seconds + 60 + div(waits, 1000)

    with {:ok, stdout} <- run(sandbox, :batch, env, timeout, opts[:device]) do
      case JSON.decode(stdout) do
        {:ok, %{"device" => device, "results" => results} = answer} ->
          {:ok, %{device: device, results: results, failed: answer["failed"]}}

        _ ->
          {:error, {:simulator_failed, "The sandbox sent no batch result."}}
      end
    end
  end

  @doc """
  The accessibility tree of `device` (default: the booted one): each element's
  label, identifier, value, frame (in points), role and type, with its
  children. Returns the device's UDID and the root `elements`.
  """
  def describe_ui(%Sandbox{} = sandbox, device \\ nil, session \\ nil) do
    env = with_session(%{"TUIST_DEVICE" => device || "booted"}, session)

    with {:ok, stdout} <- run(sandbox, :describe_ui, env, @background_boot_wait_seconds + 60, device),
         [udid, json] <- String.split(stdout, "\n", parts: 2),
         {:ok, elements} <- decode_elements(json) do
      {:ok, %{device: udid, elements: elements}}
    else
      {:error, _reason} = error -> error
      _ -> {:error, {:simulator_failed, "The sandbox sent no accessibility tree."}}
    end
  end

  @doc """
  The last `since` seconds (default 60, at most #{@max_log_seconds}) of the
  log of the app with `app_id` on `device` (default: the booted one), in
  `log`'s compact style, cut to its newest #{@max_output_bytes} bytes
  (`truncated: true`).
  """
  def logs(%Sandbox{} = sandbox, opts) do
    since = opts[:since] || 60

    cond do
      not present?(opts[:app_id]) ->
        {:error, {:invalid_input, "`app_id` names the app whose log to read."}}

      not (is_integer(since) and since in 1..@max_log_seconds) ->
        {:error, {:invalid_input, "`since_seconds` is between 1 and #{@max_log_seconds}."}}

      true ->
        env =
          with_session(
            %{
              "TUIST_DEVICE" => opts[:device] || "booted",
              "TUIST_APP_ID" => opts[:app_id],
              "TUIST_SINCE" => Integer.to_string(since)
            },
            opts[:session]
          )

        with {:ok, stdout} <- run(sandbox, :logs, env, @background_boot_wait_seconds + 90, opts[:device]) do
          {flag, logs} =
            case String.split(stdout, "\n", parts: 2) do
              [flag, logs] -> {flag, logs}
              [flag] -> {flag, ""}
            end

          {:ok,
           %{device: env["TUIST_DEVICE"], app_id: opts[:app_id], since_seconds: since, truncated: flag == "1", logs: logs}}
        end
    end
  end

  @doc """
  The newest 50 crash reports of apps on `device`, a UDID: each report's
  `name`, which `crash/4` takes, and the `app_name`, `bundle_id`,
  `timestamp` and `bug_type` its header names. A report appears about 15
  seconds after the crash.
  """
  def crashes(%Sandbox{} = sandbox, device, session \\ nil) do
    env = with_session(%{"TUIST_DEVICE" => device}, session)

    with {:ok, stdout} <- run(sandbox, :crashes, env, 60, device) do
      crashes =
        for line <- String.split(stdout, "\n", trim: true),
            [name, header] <- [String.split(line, "\t", parts: 2)] do
          header =
            case JSON.decode(header) do
              {:ok, %{} = header} -> header
              _ -> %{}
            end

          %{
            name: name,
            app_name: header["app_name"],
            bundle_id: header["bundleID"],
            timestamp: header["timestamp"],
            bug_type: header["bug_type"]
          }
        end

      {:ok, %{device: device, crashes: crashes}}
    end
  end

  @doc "The crash report `name` that `crashes/3` listed for `device`, its first #{@max_output_bytes} bytes."
  def crash(%Sandbox{} = sandbox, device, name, session \\ nil) do
    env = with_session(%{"TUIST_DEVICE" => device, "TUIST_CRASH" => name || ""}, session)

    with {:ok, report} <- run(sandbox, :crash, env, 60, device),
         do: {:ok, %{device: device, name: name, report: report}}
  end

  @doc """
  Starts recording `device`'s screen (default: the booted one) as a sandbox
  command and answers at once. The recording stops after
  #{@max_recording_seconds} seconds unless `record_stop/3` stops it first.
  Starting while recording keeps the running recording.
  """
  def record_start(%Sandbox{} = sandbox, opts) do
    env = with_session(%{"TUIST_DEVICE" => opts[:device] || "booted"}, opts[:session])

    if sandbox.platform == :linux or android?(sandbox),
      do: record_emulator(sandbox, env, opts),
      else: record_simulator(sandbox, env)
  end

  # An SDK emulator records itself, so a script only starts it. Cuttlefish
  # has no such script and answers `:devices_unsupported`.
  defp record_emulator(sandbox, env, opts) do
    with {:ok, _} <- run(sandbox, :record_start, env, 60, opts[:device]),
         do: {:ok, %{device: env["TUIST_DEVICE"], recording: true, max_seconds: @max_recording_seconds}}
  end

  defp record_simulator(sandbox, env) do
    with {:ok, _command} <-
           Commands.start(sandbox, %{
             command: "/bin/bash",
             args: ["-c", @record_start_script],
             env: env,
             timeout_ms: to_timeout(second: @max_recording_seconds + 60),
             await_setup: false
           }),
         do: {:ok, %{device: env["TUIST_DEVICE"], recording: true, max_seconds: @max_recording_seconds}}
  end

  @doc """
  Stops the recording `record_start/2` started, or takes the one that
  reached its limit, and PUTs the MP4 to `upload_url`. Returns its size.
  """
  def record_stop(%Sandbox{} = sandbox, upload_url, opts) do
    env = with_session(%{"TUIST_UPLOAD_URL" => upload_url}, opts[:session])

    with {:ok, stdout} <- run(sandbox, :record_stop, env, @recording_stop_wait_seconds + 300, opts[:device]) do
      case Integer.parse(String.trim(stdout)) do
        {size, ""} -> {:ok, %{size_bytes: size}}
        _ -> {:error, {:simulator_failed, "The sandbox did not report the recording's size."}}
      end
    end
  end

  @doc """
  The requests a session's device recorded past `cursor` (the newest
  #{@max_network_requests} when nil), and the `cursor` to pass next. A request appears `pending` when it
  starts and again, whole, when it ends, so a caller keeps the last it saw of
  each `id`. `reset` means the capture was cleared, or the cursor is not this
  capture's, and the requests start over. `more` means more are past the
  cursor already. Also answers whether recording is `paused` and whether it
  keeps `headers_and_bodies`.
  """
  def network_requests(%Sandbox{} = sandbox, opts) do
    env = with_session(%{"TUIST_NETWORK_OP" => "list", "TUIST_CURSOR" => opts[:cursor] || ""}, opts[:session])

    with {:ok, stdout} <- run(sandbox, :network, env, 60, opts[:device]),
         {:ok, %{"events" => events} = state} <- decode_network(stdout) do
      requests =
        events
        |> Enum.reduce({%{}, []}, fn %{"id" => id} = event, {by_id, order} ->
          {Map.put(by_id, id, network_request_summary(event)), if(Map.has_key?(by_id, id), do: order, else: [id | order])}
        end)
        |> then(fn {by_id, order} -> order |> Enum.reverse() |> Enum.map(&by_id[&1]) end)

      {:ok,
       %{
         requests: requests,
         cursor: state["cursor"],
         reset: state["reset"],
         more: state["more"],
         paused: state["paused"],
         headers_and_bodies: state["full"]
       }}
    end
  end

  @doc """
  One request `network_requests/2` listed, with its headers and its bodies as
  base64 (up to #{@max_network_body_bytes} bytes each) when it was recorded
  with headers and bodies.
  """
  def network_request(%Sandbox{} = sandbox, id, opts) do
    env = with_session(%{"TUIST_NETWORK_OP" => "show", "TUIST_REQUEST" => id || ""}, opts[:session])

    with {:ok, stdout} <- run(sandbox, :network, env, 60, opts[:device]),
         {:ok, record} <- decode_network(stdout) do
      {:ok,
       record
       |> network_request_summary()
       |> Map.merge(%{
         request_headers: network_headers(record["request_headers"]),
         response_headers: network_headers(record["response_headers"]),
         request_body: network_body(record["request_body"]),
         response_body: network_body(record["response_body"])
       })}
    end
  end

  @doc """
  Pauses or resumes recording (`paused`) and keeps or drops headers and
  bodies (`headers_and_bodies`) for the requests that start next. A value
  left out stays as it is.
  """
  def network_settings(%Sandbox{} = sandbox, params, opts) do
    with {:ok, paused} <- optional_boolean(params, "paused"),
         {:ok, full} <- optional_boolean(params, "headers_and_bodies") do
      env =
        with_session(
          %{"TUIST_NETWORK_OP" => "set", "TUIST_PAUSED" => paused, "TUIST_FULL" => full},
          opts[:session]
        )

      with {:ok, stdout} <- run(sandbox, :network, env, 60, opts[:device]),
           {:ok, state} <- decode_network(stdout),
           do: {:ok, %{paused: state["paused"], headers_and_bodies: state["full"]}}
    end
  end

  @doc "Deletes what the capture recorded so far; recording goes on."
  def network_clear(%Sandbox{} = sandbox, opts) do
    env = with_session(%{"TUIST_NETWORK_OP" => "clear"}, opts[:session])
    with {:ok, _} <- run(sandbox, :network, env, 60, opts[:device]), do: {:ok, %{cleared: true}}
  end

  @doc """
  Writes the requests as an HTTP Archive and PUTs it to `upload_url`. A capture
  that would make it larger than about #{div(@max_har_bytes, 1_000_000)} MB
  loses its oldest requests. Returns the file's size.
  """
  def network_har(%Sandbox{} = sandbox, upload_url, opts) do
    env = with_session(%{"TUIST_NETWORK_OP" => "har", "TUIST_UPLOAD_URL" => upload_url}, opts[:session])

    with {:ok, stdout} <- run(sandbox, :network, env, 300, opts[:device]) do
      case Integer.parse(String.trim(stdout)) do
        {size, ""} -> {:ok, %{size_bytes: size}}
        _ -> {:error, {:simulator_failed, "The sandbox did not report the HAR's size."}}
      end
    end
  end

  defp decode_network(stdout) do
    case JSON.decode(stdout) do
      {:ok, %{} = decoded} -> {:ok, decoded}
      _ -> {:error, {:simulator_failed, "The sandbox's network capture answered something unreadable."}}
    end
  end

  defp optional_boolean(params, key) do
    case Map.get(params, key) do
      nil -> {:ok, ""}
      value when is_boolean(value) -> {:ok, to_string(value)}
      value when value in ["true", "false"] -> {:ok, value}
      _ -> {:error, {:invalid_input, "`#{key}` is true or false."}}
    end
  end

  # What the library recorded (infra/simstream/network/TuistNetwork.m): a
  # start line (`"t":"s"`) while the request runs, the whole record (`"e"`)
  # once it ended. Status 0 with an error is a request that got no response.
  defp network_request_summary(%{"t" => "e"} = record) do
    record
    |> network_request_started()
    |> Map.merge(%{
      state: if(record["error"], do: "failed", else: "complete"),
      status: if(record["status"] not in [nil, 0], do: record["status"]),
      error: record["error"],
      duration_ms: record["duration_ms"],
      request_bytes: record["request_bytes"],
      response_bytes: record["response_bytes"]
    })
  end

  defp network_request_summary(record),
    do:
      Map.merge(network_request_started(record), %{
        state: "pending",
        status: nil,
        error: nil,
        duration_ms: nil,
        request_bytes: nil,
        response_bytes: nil
      })

  defp network_request_started(record) do
    %{
      id: record["id"],
      app_id: record["app"],
      method: record["method"],
      url: record["url"],
      # Whole seconds, like the API's other timestamps: the CLI's generated client rejects fractional ones.
      started_at: record["started_at"] && DateTime.from_unix!(div(record["started_at"], 1000)),
      started_at_ms: record["started_at"],
      mime_type: record["mime"],
      protocol: record["protocol"],
      timing: network_timing(record["timing"]),
      headers_and_bodies: record["full"] == true
    }
  end

  defp network_timing(%{} = timing) do
    Map.new([:dns, :connect, :tls, :send, :wait, :receive], fn phase ->
      ms = timing[Atom.to_string(phase)]
      {phase, if(is_integer(ms) and ms >= 0, do: ms)}
    end)
  end

  defp network_timing(_timing), do: nil

  defp network_headers(pairs) when is_list(pairs), do: for([name, value] <- pairs, do: %{name: name, value: value})
  defp network_headers(_pairs), do: nil

  defp network_body(%{"base64" => base64} = body),
    do: %{size: body["size"], mime_type: body["mime"], truncated: body["kept"] < body["size"], base64: base64}

  defp network_body(_body), do: nil

  # The simulated world and the device's settings. Each takes the caller's
  # string-keyed `params` and `opts` naming the `device` (a UDID, or `booted`)
  # and `session`, validates the values before any exec, and runs one script.

  @doc "Xcode's moving location scenarios, by the names `set_location/3` takes."
  def location_scenarios, do: Map.keys(@location_scenarios)

  @doc """
  Simulates `device`'s location with exactly one of: `latitude` and
  `longitude`, a fixed point; `route`, at least two points the device
  travels between at `speed_mps` meters a second (default #{@default_route_speed});
  `scenario`, one of Xcode's moving scenarios (`location_scenarios/0`); or
  `clear: true`, which stops any route and the simulated location. A route
  or scenario keeps going until the next call. Returns the `mode` it set.
  """
  def set_location(%Sandbox{} = sandbox, params, opts) do
    with {:ok, mode, env} <- location_env(params),
         {:ok, _} <- run(sandbox, :location, device_env(env, opts), @background_boot_wait_seconds + 60, opts[:device]),
         do: {:ok, %{device: device(opts), mode: mode}}
  end

  @doc """
  Delivers `payload`, an APNs payload object with an `aps` key, of at most
  #{@max_push_bytes} bytes as JSON, to the installed app `app_id` as a remote
  notification. The simulator refuses it (`:simulator_failed`, "Source is not
  authorized") for an app that never asked for notification permission.
  """
  def push(%Sandbox{} = sandbox, params, opts) do
    with {:ok, payload} <- push_payload(Map.update(params, "payload", nil, &stringify/1)),
         env = %{"TUIST_APP_ID" => params["app_id"], "TUIST_PAYLOAD" => payload},
         {:ok, _} <-
           sandbox
           |> run(:push, device_env(env, opts), @background_boot_wait_seconds + 60, opts[:device])
           |> name_missing_app(params["app_id"]),
         do: {:ok, %{device: device(opts), app_id: params["app_id"]}}
  end

  # Push and privacy name an installed app, not one to install, so their
  # `app_not_found` carries its bundle ID and points to the installed apps.
  defp name_missing_app({:error, :app_not_found}, app_id), do: {:error, {:app_not_found, app_id}}
  defp name_missing_app(result, _app_id), do: result

  def content_sizes, do: @content_sizes

  @doc """
  Sets the given `appearance` (`light`, `dark`), `increase_contrast` (a
  boolean) and `content_size` (the Dynamic Type size, `content_sizes/0`), and
  returns all three; without any it only reads them. A value the runtime does
  not report is nil.
  """
  def settings(%Sandbox{} = sandbox, params, opts) do
    with {:ok, env} <- settings_env(params),
         {:ok, stdout} <-
           run(sandbox, :settings, device_env(env, opts), @background_boot_wait_seconds + 60, opts[:device]),
         [appearance, contrast, size] <- stdout |> String.split("\n", trim: true) |> Enum.map(&String.trim/1) do
      {:ok,
       %{
         device: device(opts),
         appearance: if(appearance in @appearances, do: appearance),
         increase_contrast: Map.get(%{"enabled" => true, "disabled" => false}, contrast),
         content_size: if(size in @content_sizes, do: size)
       }}
    else
      {:error, _reason} = error -> error
      _ -> {:error, {:simulator_failed, "The sandbox did not report the device's settings."}}
    end
  end

  def status_bar_fields, do: Map.keys(@status_bar_fields)

  @doc """
  Overrides what the status bar shows with the fields of `status_bar_fields/0`
  given in `params`, such as `time` and `battery_level`, keeping earlier
  overrides of the others, or with `clear: true` drops every override.
  Returns the overrides this call set.
  """
  def status_bar(%Sandbox{} = sandbox, params, opts) do
    overrides = Map.filter(Map.take(params, Map.keys(@status_bar_fields)), fn {_key, value} -> value != nil end)
    clear? = params["clear"] == true

    env =
      if clear?,
        do: %{"TUIST_CLEAR" => "1"},
        else: Map.new(overrides, fn {key, value} -> {@status_bar_fields[key], to_string(value)} end)

    cond do
      clear? and overrides != %{} ->
        {:error, {:invalid_input, "Pass status bar overrides or `clear: true`, not both."}}

      env == %{} ->
        {:error, {:invalid_input, "Pass at least one status bar override, or `clear: true`."}}

      true ->
        with {:ok, _} <- run(sandbox, :status_bar, device_env(env, opts), 60, opts[:device]),
             do: {:ok, %{device: device(opts), cleared: clear?, overrides: overrides}}
    end
  end

  @doc "The text on `device`'s pasteboard, its first #{@max_output_bytes} bytes (`truncated: true` past them)."
  def clipboard(%Sandbox{} = sandbox, opts) do
    with {:ok, stdout} <- run(sandbox, :clipboard, device_env(%{}, opts), 60, opts[:device]) do
      case stdout do
        "0\n" <> text -> {:ok, %{device: device(opts), text: text, truncated: false}}
        "1\n" <> text -> {:ok, %{device: device(opts), text: valid_prefix(text), truncated: true}}
        _ -> {:error, {:simulator_failed, "The sandbox did not report the pasteboard."}}
      end
    end
  end

  @doc "Puts `text` on `device`'s pasteboard, for the app to paste."
  def set_clipboard(%Sandbox{} = sandbox, text, opts) when is_binary(text) do
    with {:ok, _} <- run(sandbox, :set_clipboard, device_env(%{"TUIST_TEXT" => text}, opts), 60, opts[:device]),
         do: {:ok, %{device: device(opts), text: text, truncated: false}}
  end

  def set_clipboard(%Sandbox{}, _text, _opts), do: {:error, {:invalid_input, "Setting the clipboard needs `text`."}}

  def privacy_services, do: @privacy_services

  @doc """
  Grants, revokes or resets (`action`) the app `app_id`'s access to a
  privacy `service` (`privacy_services/0`) without the system prompt. A reset
  without `app_id` resets every app's. Some changes terminate the app.
  """
  def privacy(%Sandbox{} = sandbox, params, opts) do
    %{"action" => action, "service" => service} = Map.merge(%{"action" => nil, "service" => nil}, params)
    app_id = params["app_id"]

    cond do
      action not in ~w(grant revoke reset) ->
        {:error, {:invalid_input, "`action` is one of grant, revoke or reset."}}

      service not in @privacy_services ->
        {:error, {:invalid_input, "`service` is one of #{Enum.join(@privacy_services, ", ")}."}}

      action != "reset" and not present?(app_id) ->
        {:error, {:invalid_input, "Granting or revoking access needs the app's `app_id`."}}

      true ->
        env = %{"TUIST_PRIVACY" => action, "TUIST_SERVICE" => service, "TUIST_APP_ID" => app_id || ""}

        with {:ok, _} <-
               sandbox
               |> run(:privacy, device_env(env, opts), @background_boot_wait_seconds + 60, opts[:device])
               |> name_missing_app(app_id),
             do: {:ok, %{device: device(opts), action: action, service: service, app_id: app_id}}
    end
  end

  @doc """
  The apps installed on `device`, a UDID, with each one's `app_id`, `name`,
  `version` and the `url_schemes` it registered, which `open_url/4` opens.
  """
  def apps(%Sandbox{} = sandbox, opts) do
    with {:ok, stdout} <- run(sandbox, :apps, device_env(%{}, opts), 60, opts[:device]) do
      apps =
        for line <- String.split(stdout, "\n", trim: true),
            [id, name, version, types] <- [String.split(line, "\t", parts: 4)],
            id = String.trim(id),
            id != "" do
          %{app_id: id, name: blank_to_nil(name), version: blank_to_nil(version), url_schemes: url_schemes(types)}
        end

      {:ok, %{device: device(opts), apps: Enum.sort_by(apps, & &1.app_id)}}
    end
  end

  defp device_env(env, opts), do: Map.merge(env, with_session(%{"TUIST_DEVICE" => device(opts)}, opts[:session]))

  defp device(opts), do: opts[:device] || "booted"

  defp location_env(params) do
    point? = params["latitude"] != nil or params["longitude"] != nil

    modes = [
      point: point?,
      route: params["route"] != nil,
      scenario: params["scenario"] != nil,
      clear: params["clear"] == true
    ]

    case for({mode, true} <- modes, do: mode) do
      [mode] ->
        location_env(mode, params)

      _ ->
        {:error,
         {:invalid_input, "Pass exactly one of `latitude` and `longitude`, `route`, `scenario` or `clear: true`."}}
    end
  end

  defp location_env(:point, params) do
    case coordinate(params) do
      {:ok, point} -> {:ok, "point", %{"TUIST_LOCATION" => "set", "TUIST_POINTS" => point}}
      :error -> {:error, {:invalid_input, "A location needs `latitude` (-90 to 90) and `longitude` (-180 to 180)."}}
    end
  end

  defp location_env(:route, params), do: route_env(params)

  defp location_env(:scenario, params) do
    case Map.fetch(@location_scenarios, params["scenario"]) do
      {:ok, name} -> {:ok, "scenario", %{"TUIST_LOCATION" => "scenario", "TUIST_SCENARIO" => name}}
      :error -> {:error, {:invalid_input, "`scenario` is one of #{Enum.join(location_scenarios(), ", ")}."}}
    end
  end

  defp location_env(:clear, _params), do: {:ok, "cleared", %{"TUIST_LOCATION" => "clear"}}

  defp route_env(params) do
    speed = params["speed_mps"] || @default_route_speed
    points = if is_list(params["route"]), do: Enum.map(params["route"], &coordinate(stringify(&1))), else: [:error]

    cond do
      length(points) not in 2..@max_route_points or :error in points ->
        {:error,
         {:invalid_input,
          "A `route` needs 2 to #{@max_route_points} points, each with `latitude` (-90 to 90) and `longitude` (-180 to 180)."}}

      not (is_number(speed) and speed > 0 and speed <= 1000) ->
        {:error, {:invalid_input, "`speed_mps` must be above 0 and at most 1000 meters a second."}}

      true ->
        {:ok, "route",
         %{
           "TUIST_LOCATION" => "route",
           "TUIST_POINTS" => Enum.map_join(points, "\n", fn {:ok, point} -> point end),
           "TUIST_SPEED" => decimal(speed, 2)
         }}
    end
  end

  # simctl reads '.' decimals and a ',' between latitude and longitude.
  defp coordinate(%{"latitude" => lat, "longitude" => lon})
       when is_number(lat) and lat >= -90 and lat <= 90 and is_number(lon) and lon >= -180 and lon <= 180,
       do: {:ok, "#{decimal(lat, 7)},#{decimal(lon, 7)}"}

  defp coordinate(_point), do: :error

  defp decimal(value, decimals), do: :erlang.float_to_binary(value * 1.0, [:compact, decimals: decimals])

  defp push_payload(%{"app_id" => app_id, "payload" => %{"aps" => %{}} = payload})
       when is_binary(app_id) and app_id != "" do
    json = JSON.encode!(payload)

    if byte_size(json) <= @max_push_bytes,
      do: {:ok, json},
      else:
        {:error,
         {:invalid_input,
          "The push `payload` is #{byte_size(json)} bytes as JSON; APNs takes at most #{@max_push_bytes}."}}
  end

  defp push_payload(_params),
    do:
      {:error,
       {:invalid_input,
        ~s(A push needs `app_id` and `payload`, an object with an `aps` object, such as {"aps": {"alert": "Hello"}}.)}}

  defp settings_env(params) do
    errors =
      [
        params["appearance"] not in [nil | @appearances] && "`appearance` is light or dark.",
        params["increase_contrast"] not in [nil, true, false] && "`increase_contrast` is true or false.",
        params["content_size"] not in [nil | @content_sizes] &&
          "`content_size` is one of #{Enum.join(@content_sizes, ", ")}."
      ]

    case Enum.find(errors, & &1) do
      nil ->
        {:ok,
         Map.reject(
           %{
             "TUIST_APPEARANCE" => params["appearance"],
             "TUIST_CONTRAST" =>
               case params["increase_contrast"] do
                 true -> "enabled"
                 false -> "disabled"
                 nil -> nil
               end,
             "TUIST_CONTENT_SIZE" => params["content_size"]
           },
           fn {_key, value} -> is_nil(value) end
         )}

      message ->
        {:error, {:invalid_input, message}}
    end
  end

  defp url_schemes(json) do
    case JSON.decode(json) do
      {:ok, types} when is_list(types) ->
        types
        |> Enum.flat_map(fn
          %{"CFBundleURLSchemes" => schemes} when is_list(schemes) -> Enum.filter(schemes, &is_binary/1)
          _type -> []
        end)
        |> Enum.uniq()

      _ ->
        []
    end
  end

  defp blank_to_nil(value) do
    case String.trim(value) do
      "" -> nil
      value -> value
    end
  end

  # The API's validation casts nested objects' keys to atoms; MCP leaves them strings.
  defp stringify(%{} = map), do: Map.new(map, fn {key, value} -> {to_string(key), stringify(value)} end)
  defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  defp stringify(value), do: value

  # A cut at a byte count can split a character.
  defp valid_prefix(text) do
    case :unicode.characters_to_binary(text) do
      valid when is_binary(valid) -> valid
      {_error, valid, _rest} -> valid
    end
  end

  @doc """
  Makes `device`'s live view serve on `port` of its host, starting simstream
  on a Mac, or emuview on an Android host, as a sandbox command unless it
  already serves there, and answers once it listens. `token` is the one
  viewers present to the daemon, `encoding` the share of the device's
  resolution it encodes (`scale`) and its bitrate in Mbit/s (`bitrate`).
  """
  def start_view(%Sandbox{} = sandbox, opts) do
    env =
      with_session(
        %{"TUIST_DEVICE" => opts[:device], "TUIST_VIEW_PORT" => Integer.to_string(opts[:port])},
        opts[:session]
      )

    # A view that already serves needs no wait, which saves a reopen one
    # exec on the Mac.
    with {:ok, status} <- run(sandbox, :view_status, env, 30, opts[:device]) do
      case String.trim(status) do
        "running" -> :ok
        _stopped -> serve_view(sandbox, env, opts)
      end
    end
  end

  defp serve_view(sandbox, env, opts) do
    with :ok <- start_serving(sandbox, env, opts),
         {:ok, _} <- run(sandbox, :view_wait, env, @view_wait_seconds + 30, opts[:device]) do
      :ok
    end
  end

  defp start_serving(sandbox, env, opts) do
    encoding = opts[:encoding] || %{}

    env =
      Map.merge(env, %{
        "SIMSTREAM_TOKEN" => opts[:token],
        "TUIST_VIEW_SCALE" => to_string(Map.get(encoding, :scale, 1)),
        "TUIST_VIEW_BITRATE" => to_string(Map.get(encoding, :bitrate, 12))
      })

    script = if android?(sandbox), do: @android_view_serve_script, else: @view_serve_script

    case Commands.start(sandbox, %{command: "/bin/bash", args: ["-c", script], env: env, await_setup: false}) do
      {:ok, _command} -> :ok
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Makes a macOS sandbox's whole screen serve as a live view on `port` of the
  guest's loopback (simstream's `display` mode), as a sandbox command unless
  it already serves there, and answers once it listens. `token` is the one
  viewers present to simstream. `{:error, :view_unavailable}` means the
  sandbox's image predates the mode.
  """
  def start_desktop_view(%Sandbox{} = sandbox, opts) do
    env = %{"TUIST_VIEW_NAME" => "desktop", "TUIST_VIEW_PORT" => Integer.to_string(opts[:port])}

    with {:ok, status} <- run(sandbox, :desktop_view_status, env, 30) do
      if String.trim(status) == "running" do
        :ok
      else
        command = %{
          command: "/bin/bash",
          args: ["-c", @desktop_view_serve_script],
          env: Map.put(env, "SIMSTREAM_TOKEN", opts[:token]),
          await_setup: false,
          # simstream exits on its own once nobody watches; the limit only
          # caps a view someone keeps open.
          timeout_ms: to_timeout(hour: 6)
        }

        with {:ok, _command} <- Commands.start(sandbox, command),
             {:ok, _} <- run(sandbox, :view_wait, env, @view_wait_seconds + 30),
             do: :ok
      end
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
    base =
      with_session(%{"TUIST_DEVICE" => params["device"] || "booted", "TUIST_INPUT" => params["input"]}, params["session"])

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
    env = with_session(%{"TUIST_TARGET" => Atom.to_string(target), "TUIST_DEVICE" => device || "booted"}, opts[:session])

    with {:ok, stdout} <- run(sandbox, :screenshot, env, @background_boot_wait_seconds + 60, device),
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

  # The emulator lives as long as its command; a simulator unused for 15
  # minutes is deleted long before the command's 6-hour limit.
  defp start_emulator(sandbox, env) do
    Commands.start(sandbox, %{
      command: "/bin/bash",
      args: ["-c", if(cuttlefish?(sandbox), do: @cuttlefish_emulator_script, else: @android_emulator_script)],
      env: env,
      timeout_ms: to_timeout(hour: 6)
    })
  end

  defp with_session(env, nil), do: env
  defp with_session(env, session), do: Map.put(env, "TUIST_SESSION", session)

  @doc """
  Whether the sandbox runs Android emulators: a Linux sandbox of the
  `#{@android_template}` template, or a Linux sandbox on a Mac
  (`cuttlefish?/1`). Other Linux sandboxes run no devices.
  """
  def android?(%Sandbox{platform: :linux, template: @android_template}), do: true
  def android?(%Sandbox{} = sandbox), do: cuttlefish?(sandbox)

  @doc """
  Whether the sandbox's Android emulator is Cuttlefish: an arm64 Linux
  sandbox on a rack Mac (`linux-*` templates), whose image holds it.
  """
  def cuttlefish?(%Sandbox{platform: :darwin, template: "linux-" <> _}), do: true
  def cuttlefish?(%Sandbox{}), do: false

  def android_template, do: @android_template

  # The action's script for the sandbox's platform. Sandboxes without one, and
  # actions Android lacks, answer before exec, which would resume a paused
  # sandbox only to fail.
  defp run(sandbox, action, env, timeout_seconds \\ 60, device \\ nil, on_progress \\ nil) do
    scripts =
      cond do
        cuttlefish?(sandbox) -> @cuttlefish_scripts
        android?(sandbox) -> @android_scripts
        sandbox.platform == :darwin -> @scripts
        true -> %{}
      end

    case_result = Map.fetch(scripts, action)

    case case_result do
      {:ok, script} -> exec(sandbox, script, env, timeout_seconds, device, on_progress)
      :error -> {:error, :devices_unsupported}
    end
  end

  defp exec(sandbox, script, env, timeout_seconds, device, on_progress) do
    opts = [env: env, timeout_ms: timeout_seconds * 1000]
    opts = if on_progress, do: [{:on_output, &report_progress(&1, on_progress)} | opts], else: opts

    case Sandboxes.exec(sandbox, ["/bin/bash", "-c", script], opts) do
      {:ok, %{exit_code: 0, stdout: stdout}} ->
        {:ok, stdout}

      {:ok, %{exit_code: exit_code, stderr: stderr}} ->
        {:error, exit_error(exit_code, device, String.replace(stderr, progress_line(), ""))}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The script writes each line at once, so a chunk holds whole lines; one cut
  # by the transport is skipped, and the next follows half a second later.
  defp report_progress({:stderr, data}, on_progress) do
    case progress_line() |> Regex.scan(data, capture: :all_but_first) |> List.last() do
      [bytes, total] -> on_progress.(String.to_integer(bytes), String.to_integer(total))
      nil -> :ok
    end
  end

  defp report_progress(_output, _on_progress), do: :ok

  defp progress_line, do: ~r/^@progress (\d+) (\d+)\n/m

  defp exit_error(@unsupported, _device, _stderr), do: :devices_unsupported
  defp exit_error(@not_booted, device, _stderr), do: {:device_not_booted, device}
  defp exit_error(@device_not_found, device, _stderr), do: {:device_not_found, device}
  defp exit_error(@app_not_found, _device, _stderr), do: :app_not_found
  defp exit_error(@input_unavailable, _device, _stderr), do: :input_unavailable
  defp exit_error(@element_not_found, _device, _stderr), do: :element_not_found
  defp exit_error(@not_created, device, _stderr), do: {:device_not_deletable, device}
  defp exit_error(@not_simulator_app, _device, _stderr), do: :not_simulator_app
  defp exit_error(@not_recording, _device, _stderr), do: :not_recording
  defp exit_error(@crash_not_found, _device, _stderr), do: :crash_not_found
  defp exit_error(@view_unavailable, _device, _stderr), do: :view_unavailable
  defp exit_error(@saved_runtime_gone, _device, _stderr), do: :saved_runtime_gone
  defp exit_error(@network_unavailable, _device, _stderr), do: :network_unavailable
  defp exit_error(@request_not_found, _device, _stderr), do: :request_not_found

  defp exit_error(@runtime_not_found, device, stderr) do
    available = String.trim(stderr)

    {:invalid_input,
     "The Mac has no such runtime for #{device}." <>
       if(available == "", do: "", else: " It has: #{available}.")}
  end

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
