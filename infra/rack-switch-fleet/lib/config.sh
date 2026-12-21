# shellcheck shell=bash
# Rendering a switch's configuration, and comparing it with what the switch has.
#
# Sourced by fleet.sh and by the bats tests. Every function here is pure text:
# nothing in this file talks to a switch.

FLEET_ROOT="${FLEET_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
FLEET_MODELS="$FLEET_ROOT/models.json"
FLEET_NODE_MODELS="$FLEET_ROOT/node_models.json"
FLEET_AWK="$FLEET_ROOT/lib/normalize.awk"
FLEET_TRANSCRIPT_AWK="$FLEET_ROOT/lib/transcript.awk"
FLEET_MERGE_AWK="$FLEET_ROOT/lib/merge.awk"

# The lines the render does not own, in one place because two copies of this
# list drift: a pattern added to the normaliser but not the merger is a line
# that reads as absent and then gets deleted on the next replace.
#
# This list is evidence from ber1-tor-b, not a fleet law. ber1-tor-a holds
# configuration that switch has never had, and ber1-mgmt is a different model
# entirely, so neither's unmanaged set is known. `replace` therefore reports
# every line it would remove rather than trusting this list to be complete.
# Where the compute half of the rack's inventory lives, when set: the tuist
# chart's values file for the rack's env otherwise (fleet_rack_values). A node
# that is a cluster-managed machine points at its RackHost by name rather than
# restating it, so the two inventories are connected by reference and not by
# two people keeping two records in step.
FLEET_RACK_VALUES="${FLEET_RACK_VALUES:-}"

FLEET_UNMANAGED='^user name |^system-time ntp '
export FLEET_UNMANAGED

fleet_site_file() { echo "$FLEET_ROOT/sites/$1.json"; }

# The env whose cluster the rack belongs to, from the site's
# kubernetes.namespace, by the tuist chart's convention: production deploys to
# `tuist` and every other env to `tuist-<env>`. Every place that needs the
# rack's env (the deploy workflows, the install stick, the card passwords, the
# values the render reads) asks this, so moving the rack is changing that one
# field.
fleet_site_env() {
  local site_file="$1" namespace
  namespace="$(jq -r '.kubernetes.namespace // empty' "$site_file")"
  case "$namespace" in
    tuist) echo production;;
    tuist-?*) echo "${namespace#tuist-}";;
    *)
      echo "error: $(basename "$site_file")'s kubernetes.namespace '$namespace' names no env; it is tuist or tuist-<env>" >&2
      return 1;;
  esac
}

# The tuist chart's values file the site's RackHosts and RackLinuxHosts are
# declared in: FLEET_RACK_VALUES when set, the rack's env's otherwise.
fleet_rack_values() {
  local site_file="$1" env
  if [ -n "$FLEET_RACK_VALUES" ]; then
    echo "$FLEET_RACK_VALUES"
    return 0
  fi
  env="$(fleet_site_env "$site_file")" || return 1
  echo "$FLEET_ROOT/../helm/tuist/values-managed-$env.yaml"
}

# Helm values for infra/helm/rack-switch-controller. One controller reconciles
# every RackSwitch in its env's namespace, so its values come from every site
# in the env of the one given: the namespace they share; from the one site
# with an Omada controller, the Omada site, the address the controller tells
# switches to connect back to and the items its ExternalSecrets read; and from
# the sites with PicOS switches, the 1Password items of the controller's SSH
# key and of the password admin gets, which they all name alike, since one
# controller has one key. JSON, which Helm reads as YAML.
fleet_controller_values() {
  local site_file="$1" env other
  local -a sites=()
  env="$(fleet_site_env "$site_file")" || return 1
  for other in "$(dirname "$site_file")"/*.json; do
    [ "$(fleet_site_env "$other" 2>/dev/null)" = "$env" ] && sites+=("$other")
  done
  jq -e -s --arg env "$env" '
    ([.[].kubernetes.namespace] | unique) as $namespaces |
    [.[] | select(.management.controller != null)] as $omada |
    ([.[] | select(.management.picos.ssh_key_item != null) | .management.picos |
      {sshKeyItem: .ssh_key_item, adminPasswordItem: .admin_password_item}] | unique) as $picos |
    if ($namespaces | length) != 1 then error("the sites in \($env) name namespaces \($namespaces | join(", ")); one controller watches one")
    elif ($omada | length) > 1 then error("\($omada | map(.site) | join(" and ")) both have an Omada controller in \($env); a switch can be adopted by only one")
    elif ($picos | length) > 1 then error("the PicOS sites in \($env) name different controller items; one controller has one key")
    else
      {watchNamespace: $namespaces[0]} +
      (if ($omada | length) == 1 then $omada[0].management.controller | {
        omada: {site, controllerAddress: (.address // "")},
        credentials: {omadaApiItem: .credential_item, deviceAccountItem: .device_account_item}
      } else {} end) +
      (if ($picos | length) == 1 then {picos: $picos[0]} else {} end)
    end
  ' "${sites[@]}"
}

# Helm values for infra/helm/rack-edge: the site whose rendered files it runs.
fleet_edge_values() { jq -e '{site: .site}' "$1"; }

# What else names the rack's env has to agree with kubernetes.namespace: the
# vault the controller's credentials are in, the Omada controller's tailnet
# name in that env's chart values, and the tuist chart values that declare the
# rack's hosts and runner pools, which no other env may declare too. Two envs
# declaring one rack means two operators adopting the same boxes and two
# servers answering the same dispatch label. The charts are read from infra/helm,
# or the directory a second argument names.
fleet_check_env() {
  local site_file="$1" helm="${2:-$FLEET_ROOT/../helm}" env site bad="" vault url address host omada_values hostname values other
  env="$(fleet_site_env "$site_file")" || return 1
  site="$(jq -r '.site' "$site_file")"

  if jq -e '.management.controller != null' "$site_file" >/dev/null; then
    vault="$(jq -r '.management.controller.vault // empty' "$site_file")"
    if [ -n "$vault" ] && [ "$vault" != "tuist-k8s-$env" ]; then
      bad+="management.controller.vault is $vault, but the rack is in $env, whose cluster reads tuist-k8s-$env"$'\n'
    fi
    address="$(jq -r '.management.controller.address // empty' "$site_file")"
    if ! [[ "$address" =~ ^100\.([0-9]{1,3})\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || (( BASH_REMATCH[1] < 64 || BASH_REMATCH[1] > 127 )); then
      bad+="management.controller.address '$address' is not a tailnet address (100.64.0.0/10): set it to the Omada controller's tailnet IP in $env"$'\n'
    fi
    url="$(jq -r '.management.controller.url // empty' "$site_file")"
    host="${url#https://}"; host="${host%%[:/]*}"
    omada_values="$helm/omada/values-$env.yaml"
    if [ ! -f "$omada_values" ]; then
      bad+="the rack is in $env, which has no Omada controller values ($(basename "$omada_values"))"$'\n'
    else
      hostname="$(yq -r '."omada-controller-helm".service.annotations."tailscale.com/hostname" // ""' "$omada_values")"
      if [ "${host%%.*}" != "$hostname" ]; then
        bad+="management.controller.url names $host, but $env's Omada controller is $hostname on the tailnet"$'\n'
      fi
    fi
  fi

  values="$helm/tuist/values-managed-$env.yaml"
  [ -f "$values" ] || bad+="the rack is in $env, which has no $(basename "$values")"$'\n'
  for other in "$helm"/tuist/values-managed-*.yaml; do
    [ "$other" = "$values" ] && continue
    [ "$(basename "$other")" = values-managed-common.yaml ] && continue
    # shellcheck disable=SC2016  # $default is yq's
    if [ "$(SITE="$site" yq '
        ([.rackFleet | select(.enabled == true and .site == strenv(SITE))] | length) +
        ([.rackLinuxFleet | select(.enabled == true and .site == strenv(SITE))] | length) +
        ([.rackLinuxFleet | select(.enabled == true) | .site as $default | .hosts[]? | select((.site // $default) == strenv(SITE))] | length) +
        ([.runnersFleet.pools[]? | select(.site == strenv(SITE))] | length)' "$other")" != 0 ]; then
      bad+="$(basename "$other") declares $site's hosts or runner pools, but the rack is in $env"$'\n'
    fi
  done

  if [ -n "$bad" ]; then
    printf 'error: %s' "$bad" | sed '2,$s/^/error: /' >&2
    return 1
  fi
}

fleet_device() {
  local site_file="$1" name="$2" device
  device="$(jq -c --arg n "$name" '.devices[] | select(.name == $n)' "$site_file")"
  if [ -z "$device" ]; then
    echo "error: $name is not in $(basename "$site_file"); known: $(jq -r '[.devices[].name] | join(", ")' "$site_file")" >&2
    return 1
  fi
  echo "$device"
}

# Devices in the order they may be changed, smallest blast radius first.
fleet_apply_order() { jq -r '[.devices[]] | sort_by(.apply_order) | .[].name' "$1"; }

fleet_model() {
  local model="$1" spec
  spec="$(jq -c --arg m "$model" '.[$m] // empty' "$FLEET_MODELS")"
  if [ -z "$spec" ]; then
    echo "error: unknown switch model '$model'; add it to models.json" >&2
    return 1
  fi
  echo "$spec"
}

# The operating system a switch model runs: omada (TP-Link, written through the
# Omada controller or over SSH by rack:fleet) unless models.json says picos
# (written by the rack switch controller over SSH and NETCONF).
fleet_model_os() { jq -r --arg m "$1" '.[$m].os // "omada"' "$FLEET_MODELS"; }

# A device's switch operating system.
fleet_device_os() {
  local site_file="$1" name="$2"
  fleet_model_os "$(jq -r --arg n "$name" '.devices[] | select(.name == $n) | .model' "$site_file")"
}

fleet_normalize() { tr -d '\000' | awk -v mode=normalize -v unmanaged="$FLEET_UNMANAGED" -f "$FLEET_AWK"; }
fleet_context()   { tr -d '\000' | awk -v mode=context   -v unmanaged="$FLEET_UNMANAGED" -f "$FLEET_AWK"; }
fleet_clean()     { tr -d '\000' | awk -v mode=clean     -v unmanaged="$FLEET_UNMANAGED" -f "$FLEET_AWK"; }

# NUL is dropped here rather than in the normalisers because awk truncates a
# record at NUL, which silently loses whichever configuration line the pager
# happened to erase itself in front of.
fleet_strip_transcript() { tr -d '\000' | awk -v command="$1" -f "$FLEET_TRANSCRIPT_AWK"; }

# Every port of a switch that something is known to be plugged into, as
# "port<TAB>purpose<TAB>peer<TAB>detail", in port order.
#
# This is the join between the rack's machines and its switch ports: node links
# come from `nodes`, and the ports that face something which is not a node (the
# ISL, the router uplink) come from the switch's own entry. Reading both into
# one map is what lets a port's configuration be derived from the role of
# whatever is on the other end, so racking a machine is a data edit.
fleet_port_map() {
  local site_file="$1" switch="$2"
  jq -r --arg s "$switch" '
    (.devices[] | select(.name == $s) | (.ports // {}) | to_entries[] |
      "\(.key)\t\(.value.purpose)\t\(.value.peer)\t\(.value.media)"),
    (.nodes[]? as $n | $n.links[] | select(.switch == $s and .port != null) |
      "\(.port)\t\(.purpose // "data")\t\($n.name)\t\($n.role)/\(.nic // "?")")
  ' "$site_file" | sort -n -k1,1
}

# Nothing may claim a port twice, and nothing may claim a port the switch does
# not have. A rack grows by editing this data, so the data has to be checked.
fleet_check_port_map() {
  local site_file="$1" switch="$2" spec="$3" available product port duplicates map
  IFS=$'\x1f' read -r available product < <(jq -r '[([.port_groups[] | range(.first; .last + 1)] | map(tostring) | join(" ")), .product] | map(tostring) | join("\u001f")' <<<"$spec")
  map="$(fleet_port_map "$site_file" "$switch")"
  while IFS=$'\t' read -r port _purpose peer _detail; do
    [ -n "$port" ] || continue
    case " $available " in
      *" $port "*) ;;
      *) echo "error: $switch port $port (to $peer) does not exist on a $product" >&2
         return 1;;
    esac
  done <<<"$map"
  duplicates="$(cut -f1 <<<"$map" | uniq -d)"
  if [ -n "$duplicates" ]; then
    echo "error: $switch has more than one thing on port(s): $(tr '\n' ' ' <<<"$duplicates")" >&2
    return 1
  fi
}

# A link has to name an interface the node's hardware actually has, and a
# management link has to land on one that carries out-of-band.
#
# On an MS-01 the out-of-band interface is the i226-LM and the i226-V beside it
# is an identical-looking socket with no AMT at all, so a management link
# recorded without its NIC is a link that gets patched into the wrong hole.
fleet_check_node_interfaces() {
  local site_file="$1" bad
  bad="$(jq -r --slurpfile hardware "$FLEET_NODE_MODELS" '
    $hardware[0] as $hw |
    .nodes[]? as $n |
    ($hw[$n.hardware // ""] // null) as $model |
    if $model == null then "\($n.name): unknown hardware \($n.hardware // "(none)")"
    else
      $n.links[] |
      if ($model.interfaces[.nic // ""] // null) == null
      then "\($n.name): no interface \(.nic // "(none)") on a \($model.product)"
      elif .purpose == "management" and ($model.interfaces[.nic].out_of_band // null) == null
      then "\($n.name): management link on \(.nic), which carries no out-of-band on a \($model.product)"
      else empty
      end
    end
  ' "$site_file")"
  if [ -n "$bad" ]; then
    echo "error: node links do not match their hardware:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

# A node whose hardware declares an out-of-band interface needs exactly one
# management link, and it goes to the management switch rather than through a
# ToR. A node whose hardware declares none needs zero.
#
# The rule is scoped to the hardware rather than to "every node" because a Mac
# mini has no out-of-band network path at all: Apple silicon has no BMC and no
# AMT, so its recovery is a PDU outlet cycle and its console is a crash cart
# wheeled to the box. Requiring a management link of one would be wrong, and
# allowing one would record a cable that cannot exist. The minis are the bulk of
# this rack, so this is the common case rather than the exception.
#
# A site with no management switch, like rack 2, has each side's management
# ports cabled into the opposite ToR, so a dead ToR's side stays reachable
# through the other one. There a management link has to land on a ToR other
# than the one the node depends on: the one its data link is on, the one an
# edge provisions, or, for power gear, the one its chain's minis are on (a PDU
# through the nodes it powers, a transfer switch through its PDUs, a KVM
# through the PDU it is powered from). A node none of those name yet is held
# to landing on a ToR at all.
fleet_check_management_links() {
  local site_file="$1" management_switch bad
  management_switch="$(jq -r '.devices[] | select(.role == "mgmt") | .name' "$site_file")"
  # A mini's PDU is its RackHost's outlet, in the cluster inventory.
  local values outlets='{}'
  values="$(fleet_rack_values "$site_file" 2>/dev/null)" || values=""
  if [ -f "$values" ]; then
    outlets="$(yq -o=json '[.rackFleet.hosts[]? | {"key": .name, "value": (.power.pdu // "")}] | from_entries' "$values" 2>/dev/null)" || outlets=""
    [ -n "$outlets" ] || outlets='{}'
  fi
  bad="$(jq -r --slurpfile hardware "$FLEET_NODE_MODELS" --arg mgmt "$management_switch" --argjson outlets "$outlets" '
    $hardware[0] as $hw |
    ([.devices[] | select(.role == "tor") | .name]) as $tors |
    . as $site |
    def data_tors($n): [$n.links[] | select(.purpose == "data" and .switch != null) | .switch] | unique;
    def own_tor($n): data_tors($n) as $d |
      if ($d | length) == 1 then $d
      elif $n.tor_management != null then [$n.tor_management.switch]
      else [] end;
    def pdu_tors($p): [$site.nodes[]? | select((.pdu // $outlets[.rack_host // ""] // null) == $p) | data_tors(.)[]] | unique;
    def home($n):
      if $n.hardware == "evmafc20a" then pdu_tors($n.name)
      elif $n.hardware == "eats16n" then [$site.nodes[]? | select(.ats == $n.name) | pdu_tors(.name)[]] | unique
      elif $n.pdu != null and (data_tors($n) | length) == 0 then pdu_tors($n.pdu)
      else own_tor($n) end;
    .nodes[]? |
    ([($hw[.hardware // ""].interfaces // {}) | to_entries[] |
      select(.value.out_of_band != null)] | length > 0) as $has_oob |
    [.links[] | select(.purpose == "management")] as $m |
    if $has_oob | not then
      if ($m | length) > 0
      then "\(.name): a \($hw[.hardware].product) has no out-of-band interface, so it cannot have a management link"
      else empty end
    elif ($m | length) != 1 then "\(.name): \($m | length) management links, expected exactly 1"
    elif $mgmt != "" then
      if $m[0].switch != $mgmt then "\(.name): management link goes to \($m[0].switch), not \($mgmt)" else empty end
    elif ($tors | index($m[0].switch)) == null then "\(.name): management link goes to \($m[0].switch), which is not one of the ToRs"
    elif (home(.) | index($m[0].switch)) != null
    then "\(.name): management link goes to \($m[0].switch), the ToR it depends on; it belongs on the opposite one"
    else empty end
  ' "$site_file")"
  if [ -n "$bad" ]; then
    echo "error: out-of-band paths are wrong:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

# Sensors are addressed on a bus rather than patched into a port, and the bus
# has three rules that fail silently when broken: every address on a chain has
# to be unique, address 0 is never detected, and exactly one probe, the last,
# carries the termination. Get any of them wrong and the chain does not
# enumerate, with nothing naming the cause. Same class of trap as i226-LM versus
# i226-V, so it is checked the same way.
fleet_check_sensor_chains() {
  local site_file="$1" bad
  bad="$(jq -r '
    [.nodes[].name] as $names |
    [.nodes[]? | select(.attachment != null)] as $sensors |
    [
      $sensors[] | select(.attachment.address == 0) |
        "\(.name): Modbus address 0 is never detected"
    ] + [
      $sensors[] | select(.attachment.host as $h | $names | index($h) | not) |
        "\(.name): attached to \(.attachment.host), which is not a node in this site"
    ] + [
      $sensors | group_by(.attachment.host)[] |
      select((map(.attachment.address) | length) != (map(.attachment.address) | unique | length)) |
        "\(.[0].attachment.host): two probes share a Modbus address"
    ] + [
      $sensors | group_by(.attachment.host)[] |
      (map(select(.attachment.terminator)) | length) as $terminators |
      select($terminators != 1) |
        "\(.[0].attachment.host): \($terminators) terminated probes on the chain, expected exactly 1"
    ] | .[]
  ' "$site_file")"
  if [ -n "$bad" ]; then
    echo "error: sensor bus is wrong:" >&2
    printf '%s\n' "$bad" | sed 's/^/  /' >&2
    return 1
  fi
}

# Power runs feed -> ATS -> load, or feed -> ATS -> PDU -> load. A node or
# switch names the device its cord goes into, `ats` or `pdu`, never both, and a
# PDU names its ATS, so everything resolves to exactly one transfer switch: the
# unit of failure. The pairs that exist so one of them survives (edges, storage,
# ToRs) must resolve to different ones, or one ATS takes both.
fleet_check_power() {
  local site_file="$1" bad
  bad="$(jq -r '
    ([.nodes[]? | select(.hardware == "eats16n") | .name]) as $atses |
    ([.nodes[]? | select(.hardware == "evmafc20a") | {key: .name, value: .ats}] | from_entries) as $pdus |
    [.nodes[]?, .devices[]] as $all |
    ([(.feeds // [])[].name]) as $feed_names |
    def feeder: if .ats != null then .ats elif .pdu != null then $pdus[.pdu] else null end;
    [
      $all[] | select(.ats != null and .pdu != null) |
        "\(.name): names both ats and pdu; a cord goes into one of them"
    ] + [
      # Dual-PSU gear takes the facility feeds directly, one cord per PSU.
      $all[] | select(.feeds != null) |
        if .ats != null or .pdu != null then "\(.name): names feeds and an ats or pdu; its cords go into one or the other"
        elif (.feeds | length) == 0 or (.feeds | unique | length) != (.feeds | length) then "\(.name): feeds \(.feeds | tojson) are not distinct feeds, one per PSU"
        else (.feeds[] | select(. as $f | $feed_names | index($f) | not)) as $f | "\(.name): feed \($f) is not one of the site'"'"'s feeds" end
    ] + [
      $all[] | select(.ats != null and (.ats as $a | $atses | index($a) | not)) |
        "\(.name): ats \(.ats) is not a transfer switch in this site"
    ] + [
      $all[] | select(.pdu != null and (.pdu as $p | $pdus | has($p) | not)) |
        "\(.name): pdu \(.pdu) is not a PDU in this site"
    ] + [
      $all[] | select(.hardware == "evmafc20a" and (.ats == null or .pdu != null)) |
        "\(.name): a PDU is fed by a transfer switch, so it names an ats and no pdu"
    ] + [
      $all[] | select(.hardware == "eats16n" and (.ats != null or .pdu != null)) |
        "\(.name): a transfer switch takes the facility feeds, not another power device"
    ] + [
      $all[] | select(.hardware == "eats16n" and (.preferred_source | IN(1, 2) | not)) |
        "\(.name): preferred_source is \(.preferred_source // "missing"); a transfer switch prefers source 1 (feed A) or 2 (feed B)"
    ] + [
      $all[] | select(.hardware != "eats16n" and .preferred_source != null) |
        "\(.name): only a transfer switch has a preferred_source"
    ] + [
      ([$all[] | select(.role == "edge")], [$all[] | select(.role == "storage")],
       [$all[] | select(.role == "tor")]) |
      [.[] | {name, role, ats: feeder} | select(.ats != null)] |
      select(length == 2 and .[0].ats == .[1].ats) |
        "\(.[0].name) and \(.[1].name) both resolve to \(.[0].ats), so one transfer switch takes the pair"
    ] + [
      $all[] | select(.role == "edge" or .role == "storage" or .role == "tor") | select(feeder == null and .feeds == null) |
        "\(.name): one of the \(.role) pair, but names no ats, pdu or feeds, so which transfer switch it shares cannot be checked"
    ] + [
      # The feed cords into a transfer switch are cables like any other, so
      # each source names the feed behind it, once.
      select([$all[] | select(.hardware == "eats16n")] | length > 0) |
      (1, 2) as $source | [(.feeds // [])[] | select(.source == $source)] |
      if length == 0 then "the site has transfer switches but names no feed for source \($source)"
      elif length > 1 then "source \($source) has more than one feed: \(map(.name) | join(", "))"
      else empty end
    ] + [
      [$all[] | select(.mgmt_address != null)] | group_by(.mgmt_address)[] | select(length > 1) |
        "\(map(.name) | join(" and ")) share management address \(.[0].mgmt_address)"
    ] | .[]
  ' "$site_file")" || return 1
  if [ -n "$bad" ]; then
    echo "error: power chain is wrong:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

# Every link has to point at a switch the site actually has.
fleet_check_nodes() {
  local site_file="$1" bad
  bad="$(jq -r '
    [.devices[].name] as $switches |
    .nodes[]? as $n | $n.links[] | select(.switch as $s | $switches | index($s) | not) |
    "\($n.name) -> \(.switch)"
  ' "$site_file")"
  if [ -n "$bad" ]; then
    echo "error: node links point at switches this site does not have: $bad" >&2
    return 1
  fi
}

# The site's wiring record has to describe ports the model actually has.
#
# The controller refuses a port name with parentheses in it, measured on an
# SX3832, and accepts spaces and hyphens; the render stays inside what is known
# to pass rather than fail halfway through a write.
fleet_check_ports() {
  local device="$1" spec="$2" bad
  bad="$(jq -r --argjson spec "$spec" '
    ([$spec.port_groups[] | range(.first; .last + 1) | tostring]) as $available |
    ([(.ports // {}) | keys[] | select(. as $p | $available | index($p) | not)] | first) as $missing |
    ([(.ports // {})[] | .description // empty, (.lags[]? | .name // empty)] | map(select(test("^[A-Za-z0-9 ._-]{1,32}$") | not)) | join(", ")) as $refused |
    if $missing != null then "\(.name) declares port \($missing), which a \($spec.product) does not have"
    elif $refused != "" then "\(.name) has port or lag names the controller would refuse: \($refused) (letters, digits, space, . _ - only)"
    else empty end
  ' <<<"$device")"
  if [ -n "$bad" ]; then
    echo "error: $bad" >&2
    return 1
  fi
}

# The controller tells lags apart by name, and LACP facing a plain port takes the
# link down, so an ISL is a lag at both ends or at neither.
fleet_check_lags() {
  local site_file="$1" bad
  bad="$(jq -r --slurpfile models "$FLEET_MODELS" '
    . as $site |
    (reduce (
       (.devices[] as $d | ($d.ports // {}) | to_entries[] |
         {switch: $d.name, port: (.key | tonumber), peer: .value.peer, nic: null}),
       (.nodes[]? as $n | $n.links[] | select(.port != null) |
         {switch, port, peer: $n.name, nic})
     ) as $c ({}; .["\($c.switch):\($c.port)"] = $c)) as $cables |
    .devices[] as $d |
    ($models[0][$d.model] // {}) as $model |
    ([($model.port_groups // [])[] | range(.first; .last + 1)]) as $available |
    ($d.lags // []) as $lags |
    (
      ($lags | group_by(.id)[] | select(length > 1) |
        "\($d.name): lag \(.[0].id) is declared \(length) times"),
      ($lags | map(.name // "lag\(.id)") | group_by(.)[] | select(length > 1) |
        "\($d.name): \(length) lags are named \(.[0]); the controller tells lags apart by name"),
      ($lags[] | select((.ports | length) < 2) |
        "\($d.name): lag \(.id) has \(.ports | length) port(s); a lag needs at least 2"),
      ([$lags[].ports[]] | group_by(.)[] | select(length > 1) |
        "\($d.name): port \(.[0]) is in more than one lag"),
      ($lags[] | .id as $id | .ports[] | select(. as $p | $available | index($p) | not) |
        "\($d.name): lag \($id) port \(.) does not exist on a \($model.product // $d.model)"),
      ($lags[] | .id as $id | .ports[] | select($cables["\($d.name):\(.)"] == null) |
        "\($d.name): lag \($id) port \(.) has no cable recorded on it"),
      ($lags[] | .id as $id | [.ports[] | $cables["\($d.name):\(.)"] | select(. != null) | .peer] |
        unique | select(length > 1) |
        "\($d.name): lag \($id) goes to more than one peer: \(join(", "))"),
      ($lags[] | .id as $id | [.ports[] | $cables["\($d.name):\(.)"] | select(. != null and .nic != null) | .nic] |
        group_by(.)[] | select(length > 1) |
        "\($d.name): lag \($id) has \(length) cables from one NIC, \(.[0])"),
      ([($d.ports // {}) | to_entries[] | select(.value.purpose == "isl") |
         {port: (.key | tonumber), peer: .value.peer}] | group_by(.peer)[] |
        .[0].peer as $peer | map(.port) as $mine |
        [$lags[] | select(.ports as $lp | $mine | any(. as $m | $lp | index($m)))] as $mine_lags |
        $site.devices[] | select(.name == $peer) |
        [(.ports // {}) | to_entries[] | select(.value.purpose == "isl" and .value.peer == $d.name) | .key | tonumber] as $theirs |
        [(.lags // [])[] | select(.ports as $lp | $theirs | any(. as $m | $lp | index($m)))] as $their_lags |
        if ($mine | length) != ($theirs | length) then
          "\($d.name): \($mine | length) ISL cable(s) to \($peer), which records \($theirs | length) back"
        elif ($mine_lags | length) > 1 then
          "\($d.name): the ISL to \($peer) is split across lags \($mine_lags | map(.id) | join(", "))"
        elif ($mine_lags | length) == 1 and ($mine - $mine_lags[0].ports | length) > 0 then
          "\($d.name): ISL port(s) \($mine - $mine_lags[0].ports | map(tostring) | join(", ")) to \($peer) are outside lag \($mine_lags[0].id)"
        elif (($mine_lags | length) > 0) != (($their_lags | length) > 0) then
          "\($d.name): the ISL to \($peer) is a lag on one end only, and LACP facing a plain port takes the link down"
        else empty end)
    )
  ' "$site_file")"
  if [ -n "$bad" ]; then
    echo "error: lags are wrong:" >&2
    printf '%s\n' "$bad" | sed 's/^/  /' >&2
    return 1
  fi
}

# The network an interface address sits in: 192.168.50.1/24 is 192.168.50.0/24.
fleet_network() {
  local cidr="$1" bits octets masks out="" i
  bits="${cidr#*/}"
  IFS=. read -r -a octets <<<"${cidr%/*}"
  IFS=. read -r -a masks <<<"$(fleet_prefix_mask "$bits")"
  for i in 0 1 2 3; do out+="${out:+.}$(( octets[i] & masks[i] ))"; done
  echo "$out/$bits"
}

# The length of a prefix: 10.10.0.0/24 is 24. Text without a slash is its own.
fleet_prefix_length() { local length="${1#*/}"; echo "${length%%/*}"; }

# A prefix length as the dotted mask the switch CLI takes: 10 is 255.192.0.0.
fleet_prefix_mask() {
  local bits="$1" mask="" octet
  for _ in 1 2 3 4; do
    if (( bits >= 8 )); then octet=255; bits=$(( bits - 8 )); else octet=$(( 256 - (1 << (8 - bits)) )); bits=0; fi
    mask+="${mask:+.}$octet"
  done
  echo "$mask"
}

# Every port a device's model has, with what the site asks of it, one per line:
# prefix, unit, n, description, spanning tree (true|false), lag id or empty,
# tagged VLAN ids comma separated, and the native VLAN id or empty for the
# management VLAN, split by the unit separator (\x1f): `read`
# collapses runs of a whitespace separator such as a tab, so an empty field
# would shift the rest. A port in a lag takes the
# lag's name as its description, which is what the controller writes, and its
# VLANs are the lag's. A port that names no VLANs carries every site VLAN
# tagged, which is what the controller does with a port on its `All` profile,
# except the VLANs `carried_by` the edges: those are tagged only on the ports
# facing an edge node's data links and on the ISL, so traffic between the two
# edges stays on the switches that join them. A port facing a node whose role
# is on the machines segment carries that segment's VLAN untagged and nothing
# else, so the machine never sees the management VLAN. A `wan` port carries the
# site's WAN VLAN untagged and nothing else once the site has one, so the
# upstream sees the edges and nothing of the rack; without one it stays on the
# management VLAN, the way a router uplink into it is cabled. An `inter_site`
# port, the carrier's link to another site's rack, carries the edges' link
# VLAN (management.edge.inter_site.vlan) untagged and nothing else the same
# way, so neither site's VLANs, which reuse the same ids, cross it. Until the
# site's link is `live` (management.edge.inter_site.status), no edge port or
# ISL tags that VLAN, so landing the link's ports changes nothing a live port
# carries; once it is, the edges' legs and the ISL carry it tagged like the
# other VLANs `carried_by` the edges, so either edge reaches the link.
#
# At a site with no management switch the management VLAN is one the edges
# carry, and a port carries it untagged only when a management link lands on
# it. Every other port's untagged VLAN is 1, which reaches nothing: a mini
# racked before its node is recorded sits on no segment rather than on the
# management one, and a port facing an edge or the other ToR carries the
# management VLAN tagged with the rest. A node link's `native_vlan` overrides
# its port's untagged VLAN and drops it from the tagged ones, such as the
# management VLAN on the port of an edge whose installer asks for DHCP untagged.
# A node link's `vlans` adds VLANs that port carries tagged on top of the rest,
# such as the inter-site VLAN on one edge leg for a test across the link.
fleet_port_settings() {
  local site_file="$1" device="$2" spec="$3"
  jq -r --argjson d "$device" --argjson spec "$spec" '
    ([.vlans[]? | select(.carried_by == null) | .id]) as $site_vlans |
    ([.vlans[]? | select(.carried_by == "edges") | .id] -
      (if .management.edge.inter_site.status == "live" then [] else [.management.edge.inter_site.vlan // empty] end)) as $edge_vlans |
    (.management.vlan as $v | $edge_vlans | index($v) != null) as $management_on_uplinks |
    ([.nodes[]? | .links[] | select(.purpose == "management" and .switch == $d.name and .port != null) | .port]) as $management_ports |
    (.management.edge.wan.vlan // null) as $wan_vlan |
    ([.nodes[]? | select(.role == "edge") | .links[] |
      select(.purpose == "data" and .switch == $d.name and .port != null) | .port]) as $edge_ports |
    (.management.edge.machines.vlan // null) as $machines_vlan |
    ([(.node_roles // {}) | to_entries[] | select(.value.segment == "machines") | .key]) as $machine_roles |
    ([.nodes[]? | select(.role as $r | $machine_roles | index($r)) | .links[] |
      select(.purpose == "data" and .switch == $d.name and .port != null) | .port]) as $machine_ports |
    ([.nodes[]? | .links[] | select(.switch == $d.name and .port != null and .native_vlan != null) | {key: (.port | tostring), value: .native_vlan}] | from_entries) as $link_natives |
    ([.nodes[]? | .links[] | select(.switch == $d.name and .port != null and .vlans != null) | {key: (.port | tostring), value: .vlans}] | from_entries) as $link_vlans |
    ($d.lags // []) as $lags |
    $spec.port_groups[] as $g |
    range($g.first; $g.last + 1) as $n |
    ($d.ports[($n | tostring)] // {}) as $p |
    ([$lags[] | select(.ports | index($n))] | first) as $lag |
    (if $lag then [$lag.ports[]] else [$n] end) as $members |
    (($members | any(. as $m | $edge_ports | index($m))) or
      ($members | any(. as $m | $d.ports[($m | tostring)].purpose == "isl"))) as $edge_facing |
    ($machines_vlan != null and ($members | any(. as $m | $machine_ports | index($m)))) as $machine_facing |
    ($wan_vlan != null and $lag == null and $p.purpose == "wan") as $wan_facing |
    (.management.edge.inter_site.vlan // null) as $link_vlan |
    ($link_vlan != null and $lag == null and $p.purpose == "inter_site") as $link_facing |
    [ $g.prefix, $g.unit, ($n | tostring),
      (if $lag then ($lag.name // "lag\($lag.id)") else ($p.description // "") end),
      ((if $p | has("spanning_tree") then $p.spanning_tree else true end) | tostring),
      (if $lag then ($lag.id | tostring) else "" end),
      ((if $wan_facing or $link_facing then []
        elif $machine_facing then ((if $lag then $lag.vlans else $p.vlans end) // [])
        else (if $lag then ($lag.vlans // $site_vlans) else ($p.vlans // $site_vlans) end) +
          (if $edge_facing then $edge_vlans else [] end) + ($link_vlans[($n | tostring)] // []) end) - [$link_natives[($n | tostring)]] | unique | map(tostring) | join(",")),
      (if $link_natives[($n | tostring)] != null then ($link_natives[($n | tostring)] | tostring)
       elif $wan_facing then ($wan_vlan | tostring) elif $link_facing then ($link_vlan | tostring) elif $machine_facing then ($machines_vlan | tostring)
       elif $management_on_uplinks and ($members | any(. as $m | $management_ports | index($m)) | not) then "1"
       else "" end)
    ] | join("\u001f")
  ' "$site_file"
}

# Every check that reads the whole site rather than one device: the ones
# fleet_render runs on each call.
fleet_check_site() {
  local site_file="$1"
  fleet_check_nodes "$site_file" || return 1
  fleet_check_rack_hosts "$site_file" || return 1
  fleet_check_node_interfaces "$site_file" || return 1
  fleet_check_management_links "$site_file" || return 1
  fleet_check_sensor_chains "$site_file" || return 1
  fleet_check_power "$site_file" || return 1
  fleet_check_lags "$site_file" || return 1
  fleet_check_contracted_power "$site_file" || return 1
  fleet_check_power_budget "$site_file" || return 1
}

# The draw at which the site's Mac minis take no new runner VMs: a chain
# (a transfer switch and its PDUs) at chain_amps, or all the switches together
# at the contracted power in effect less other_watts, the gear that draws
# outside them. Optional: a site without it holds nothing back. other_watts
# below every contracted step, so each step leaves the chains a budget.
fleet_check_power_budget() {
  local site_file="$1" bad
  bad="$(jq -r '
    if .power_budget == null then empty else
      .power_budget as $b |
      [
        ($b.chain_amps | select(type != "number" or . <= 0) |
          "chain_amps \(tojson) is not a current in amperes above 0")
      ] + [
        ($b.other_watts // 0) | select(type != "number" or . < 0 or . != floor) |
          "other_watts \(tojson) is not a whole number of watts, 0 or more"
      ] + [
        (.contracted_power // [])[] | select((($b.other_watts // 0) | type) == "number" and .watts <= ($b.other_watts // 0)) |
          "other_watts \($b.other_watts) leaves the chains nothing of the \(.watts) W contracted from \(.from)"
      ] | .[]
    end
  ' "$site_file")" || return 1
  if [ -n "$bad" ]; then
    echo "error: power_budget is wrong:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

# The colocation contract's power, as steps that each apply from a day (UTC)
# until the next one's. Optional: a site without it has no cap to alert on.
fleet_check_contracted_power() {
  local site_file="$1" bad
  bad="$(jq -r '
    (.contracted_power // []) as $steps |
    [
      $steps[] | select((.from | type) != "string" or
        ((try (.from | strptime("%Y-%m-%d") | mktime | strftime("%Y-%m-%d")) catch null) != .from)) |
        "from \(.from | tojson) is not a day in the form YYYY-MM-DD"
    ] + [
      $steps[] | select((.watts | type) != "number" or .watts < 1 or .watts != (.watts | floor)) |
        "\(.from): watts \(.watts | tojson) is not a whole number of watts above 0"
    ] + [
      $steps | group_by(.from)[] | select(length > 1) |
        "\(.[0].from) has more than one step"
    ] | .[]
  ' "$site_file")" || return 1
  if [ -n "$bad" ]; then
    echo "error: contracted_power is wrong:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

# Whether a site is ready for someone to go and rack it: what larch's bring-up
# found missing one visit at a time, any of which needs someone at the rack or
# a deploy while they wait. Every gap at once, not the first. Reads the site's
# values file (or the second argument) and the tailnet policy (or the third).
#  - power: contracted_power and power_budget, once the site has minis, so the
#    chains hold runner VMs back below what the sockets carry.
#  - MACs: a ToR's, which its edge answers DHCP for alone, and each power
#    card's, which the edge reserves its address by.
#  - the first edge (the first VRRP member, the one nothing else can reach)
#    declared with its TPM check code: the internet boot server takes
#    announcements only from hosts with one. Never the empty-key hash
#    e3b0-c442-98fc-1c14, the hash of empty input that an early
#    `rack-node check-code` printed when it could not read the TPM's key.
#  - a boot server for the site, which every other host installs from.
#  - each planned node whose model arrives preinstalled (`preinstall_product`
#    in node_models.json) listed in rackLinuxFleet.preinstall.products and
#    declared without bootMAC, so it announces its product and installs beside
#    its installer partition. Otherwise the install takes the whole largest
#    drive for /, a storage node's data drive, as larch-store-a's did.
#  - each mini's /32 in the env's tailnet SSH grant (infra/tailscale/acls.json),
#    which the operator dials it through before it joins the tailnet.
fleet_check_ready() {
  local site_file="$1" values="${2:-}" acls="${3:-$FLEET_ROOT/../tailscale/acls.json}" env inventory policy bad
  [ -n "$values" ] || values="$(fleet_rack_values "$site_file")" || return 1
  env="$(fleet_site_env "$site_file")" || return 1
  inventory="$(yq -o=json '{
      "linuxSite": (.rackLinuxFleet.site // ""), "linux": (.rackLinuxFleet.hosts // []),
      "boot": (.rackLinuxFleet.boot // {}),
      "preinstalled": (.rackLinuxFleet.preinstall.products // []),
      "fleetSite": (.rackFleet.site // ""), "minis": (.rackFleet.hosts // [])}' "$values")" || return 1
  # The policy is HuJSON: comments and trailing commas.
  policy="$(sed -E 's#^[[:space:]]*//.*$##' "$acls" | perl -0pe 's/,(\s*[\]}])/$1/g')" || return 1
  bad="$(jq -r --argjson inv "$inventory" --argjson policy "$policy" --arg env "$env" --slurpfile hw "$FLEET_NODE_MODELS" '
    .site as $site |
    ([$policy.grants[]? | select((.ip // []) | index("tcp:22")) |
      select((.src // []) | index("tag:tuist-k8s-\($env)")) | .dst[]]) as $ssh |
    ([$inv.minis[] | select((.site // $inv.fleetSite) == $site)]) as $minis |
    ([$inv.linux[] | select((.site // $inv.linuxSite) == $site)]) as $linux |
    (.management.edge.vrrp.members[0].node // "") as $first |
    (if any(.nodes[]?; .rack_host != null) then
      (if (.contracted_power // []) == [] then "no contracted_power: nothing to alert on before the colocation contract'\''s cap" else empty end),
      (if .power_budget == null then "no power_budget: the minis take runner VMs whatever the chains draw" else empty end)
    else empty end),
    (.devices[] | select(.role == "tor" and (.mac // "") == "") |
      "\(.name) has no mac: its edge answers DHCP for that MAC alone"),
    (.nodes[]? | select(.role == "power" and (.mgmt_address // "") != "" and (.mac // "") == "") |
      "\(.name) has no mac: the edge reserves its card'\''s address by it"),
    ($linux[] | select(.tpmCheckCode == "e3b0-c442-98fc-1c14") |
      "\(.hostname): tpmCheckCode e3b0-c442-98fc-1c14 is the empty-key hash, not its TPM'\''s"),
    (if $first == "" then "no management.edge.vrrp.members: no first edge"
     elif ([$linux[] | select(.hostname == $first)] | length) == 0 then "\($first), the first edge, is not in rackLinuxFleet.hosts"
     elif ([$linux[] | select(.hostname == $first and (.tpmCheckCode // "") != "")] | length) == 0 then
       "\($first), the first edge, has no tpmCheckCode: the internet boot server will not take its announcement"
     else empty end),
    (if (($inv.boot.enabled // false) and (($inv.boot.site // "") | if . == "" then $inv.linuxSite else . end) == $site)
        or any($inv.boot.sites[]?; .site == $site) then empty
     else "no boot server: rackLinuxFleet.boot.sites has no entry for \($site)" end),
    (.nodes[]? | select(.status == "planned") | . as $n |
      ($hw[0][.hardware // ""].preinstall_product // "") as $product | select($product != "") |
      (if ($inv.preinstalled | index($product)) == null then
         "\($n.name): rackLinuxFleet.preinstall.products does not list \($product), so its install would put / on its largest drive"
       else empty end),
      ($linux[] | select(.hostname == $n.name and (.bootMAC // "") != "") |
         "\($n.name) is declared with bootMAC, so it installs without announcing its product and puts / on its largest drive")),
    ($minis[] | select((.address // "") == "") | "\(.name) has no address"),
    ($minis[] | select((.address // "") != "") | "\(.address)/32" as $route | select($ssh | index($route) | not) |
      "\(.name): \(.address)/32 is not in tag:tuist-k8s-\($env)'\''s tcp:22 grant in acls.json")
  ' "$site_file")" || return 1
  if [ -n "$bad" ]; then
    echo "error: $(jq -r .site "$site_file") is not ready to rack:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

# A PicOS switch has no configuration text to render, so its ports and the
# site around it are checked here instead, the way fleet_render checks an
# Omada switch's. Skips the site-wide checks under the same FLEET_SITE_CHECKED.
fleet_check_picos() {
  local site_file="$1" name="$2" device spec
  device="$(fleet_device "$site_file" "$name")" || return 1
  spec="$(fleet_model "$(jq -r '.model' <<<"$device")")" || return 1
  fleet_check_ports "$device" "$spec" || return 1
  if [ "${FLEET_SITE_CHECKED:-}" != "$site_file" ]; then
    fleet_check_site "$site_file" || return 1
  fi
  fleet_check_port_map "$site_file" "$name" "$spec"
}

# A device's whole desired configuration, as configuration-file text.
#
# The site-wide checks are skipped when FLEET_SITE_CHECKED names this site
# file, which a caller rendering several devices sets once fleet_check_site has
# passed.
fleet_render() {
  local site_file="$1" name="$2" device spec model address baud site_checked=0
  [ "${FLEET_SITE_CHECKED:-}" = "$site_file" ] && site_checked=1
  device="$(fleet_device "$site_file" "$name")" || return 1
  IFS=$'\x1f' read -r model address baud < <(jq -r '[.model, .mgmt_address, .console_baud] | map(tostring) | join("\u001f")' <<<"$device")
  spec="$(fleet_model "$model")" || return 1
  fleet_check_ports "$device" "$spec" || return 1
  if (( ! site_checked )); then
    fleet_check_nodes "$site_file" || return 1
    fleet_check_rack_hosts "$site_file" || return 1
    fleet_check_node_interfaces "$site_file" || return 1
    fleet_check_management_links "$site_file" || return 1
    fleet_check_sensor_chains "$site_file" || return 1
    fleet_check_power "$site_file" || return 1
  fi
  fleet_check_port_map "$site_file" "$name" "$spec" || return 1
  (( site_checked )) || fleet_check_lags "$site_file" || return 1

  local vlan vlan_name netmask edge_address telnet http snmp lldp cloud stp banner
  IFS=$'\x1f' read -r vlan vlan_name netmask edge_address telnet http snmp lldp cloud stp < <(jq -r '[
      .management.vlan, .management.vlan_name, .management.netmask, (.management.edge.address // ""),
      (if .services.telnet then "telnet enable" else "telnet disable" end),
      (if .services.http then "ip http server" else "no ip http server" end),
      (if .services.snmp then "snmp-server" else "no snmp-server" end),
      (if .services.lldp then "lldp" else "no lldp" end),
      .services.cloud_controller, .services.spanning_tree
    ] | map(tostring) | join("\u001f")' "$site_file")
  banner="$(jq -r '.banner' <<<"$spec")"

  local settings
  settings="$(fleet_port_settings "$site_file" "$device" "$spec")"

  printf '%s\n#\n' "$banner"
  printf 'vlan %s\n name "%s"\n#\n' "$vlan" "$vlan_name"
  # An edge VLAN exists only on a switch that tags it somewhere.
  local id vlan_label carried=" " tagged native
  while IFS=$'\x1f' read -r _ _ _ _ _ _ tagged native; do
    carried+="${tagged//,/ } $native "
  done <<<"$settings"
  while IFS=$'\t' read -r id vlan_label; do
    printf 'vlan %s\n name "%s"\n#\n' "$id" "$vlan_label"
  done < <(jq -r --arg carried "$carried" '.vlans[]? | .id as $id |
    select(.carried_by == null or ($carried | contains(" \($id) "))) | "\(.id)\t\(.name)"' "$site_file")
  printf 'hostname "%s"\n' "$name"
  printf 'serial_port baud_rate %s\n#\n' "$baud"
  printf 'no system-time dst\n#\n'
  printf '%s\nno service reset-disable\n#\n' "$telnet"
  printf 'spanning-tree\nspanning-tree mode %s\n#\n' "$stp"
  printf '%s\n#\n' "$snmp"
  printf '%s\n#\n' "$http"
  printf '%s\n#\n' "$lldp"
  if [ "$cloud" = "false" ]; then
    printf 'no controller cloud-based\nno controller cloud-based privacy-policy\n#\n'
  fi
  # Every switch's management gateway is the edge node, because the controller is
  # on the tailnet and the edge node is the way there, whether a switch shares
  # the management segment with it or hangs off one of its ports. The Open API
  # writes it with the address; a static route it has no way to write.
  printf 'interface vlan %s\n  ip address %s %s%s\n  ipv6 enable\n#\n' "$vlan" "$address" "$netmask" "${edge_address:+ gateway $edge_address}"

  local prefix unit n description port_stp lag v
  while IFS=$'\x1f' read -r prefix unit n description port_stp lag tagged native; do
    [ -n "$prefix" ] || continue
    printf 'interface %s %s/%s\n' "$prefix" "$unit" "$n"
    [ -n "$description" ] && printf '  description "%s"\n' "$description"
    if [ "$port_stp" = true ]; then printf '  spanning-tree\n'; else printf '  no spanning-tree\n'; fi
    [ -n "$lag" ] && printf '  channel-group %s mode active\n' "$lag"
    for v in ${tagged//,/ }; do printf '  switchport general allowed vlan %s tagged\n' "$v"; done
    if [ -n "$native" ]; then
      printf '  switchport general allowed vlan %s untagged\n  switchport pvid %s\n  no switchport general allowed vlan %s\n' "$native" "$native" "$vlan"
    fi
    printf '#\n'
  done <<<"$settings"

  # A lag is its own interface, carrying its name, spanning tree and VLANs.
  local lag_name
  while IFS=$'\t' read -r lag lag_name tagged; do
    printf 'interface port-channel %s\n  description "%s"\n  spanning-tree\n' "$lag" "$lag_name"
    for v in ${tagged//,/ }; do printf '  switchport general allowed vlan %s tagged\n' "$v"; done
    printf '#\n'
  done < <(jq -r --argjson d "$device" '
    ([.vlans[]? | select(.carried_by == null) | .id]) as $site_vlans |
    ([.vlans[]? | select(.carried_by == "edges") | .id] -
      (if .management.edge.inter_site.status == "live" then [] else [.management.edge.inter_site.vlan // empty] end)) as $edge_vlans |
    ([.nodes[]? | select(.role == "edge") | .links[] |
      select(.purpose == "data" and .switch == $d.name and .port != null) | .port]) as $edge_ports |
    $d.lags[]? |
    ((.ports | any(. as $m | $edge_ports | index($m))) or
      (.ports | any(. as $m | $d.ports[($m | tostring)].purpose == "isl"))) as $edge_facing |
    "\(.id)\t\(.name // "lag\(.id)")\t\(((.vlans // $site_vlans) + (if $edge_facing then $edge_vlans else [] end)) | unique | map(tostring) | join(","))"
  ' "$site_file")

  printf 'end\n'
}

# What to send to move the switch to the render, as "context<TAB>command".
fleet_plan_additions() {
  local desired="$1" actual="$2" want have
  want="$(mktemp)"; have="$(mktemp)"
  fleet_context < "$desired" > "$want"
  fleet_context < "$actual" > "$have"
  grep -Fxv -f "$have" "$want" || true
  rm -f "$want" "$have"
}

# What the switch carries that the render does not describe. Reported, never
# negated: turning an arbitrary line into its `no` form is a guess.
fleet_plan_removals() {
  local desired="$1" actual="$2" want have contexts line context
  want="$(mktemp)"; have="$(mktemp)"; contexts="$(mktemp)"
  fleet_context < "$desired" > "$want"
  fleet_context < "$actual" > "$have"
  cut -f1 "$want" | sort -u > "$contexts"
  while IFS= read -r line; do
    context="${line%%$'\t'*}"
    if grep -Fxq -- "$context" "$contexts"; then printf '%s\n' "$line"; fi
  done < <(grep -Fxv -f "$want" "$have" || true)
  rm -f "$want" "$have" "$contexts"
}

# The apply plan as a flat command sequence, in CLI order.
fleet_plan_commands() {
  awk -F'\t' '
    BEGIN { print "configure"; current = "" }
    {
      if ($1 != current) {
        if (current != "") print "exit"
        current = $1
        if (current != "") print current
      }
      print $2
    }
    END { if (current != "") print "exit"; print "end" }
  '
}

fleet_diff() {
  local desired="$1" actual="$2" label_desired="$3" label_actual="$4" a b
  a="$(mktemp)"; b="$(mktemp)"
  fleet_normalize < "$desired" > "$a"
  fleet_normalize < "$actual" > "$b"
  diff -u --label "$label_desired" --label "$label_actual" "$a" "$b"
  local status=$?
  rm -f "$a" "$b"
  return $status
}

# Whether two configurations read off one switch are the same, every persistent
# line included. fleet_diff leaves out the lines the render does not own, which
# is right against a render and wrong for running against startup: returning to
# startup restores the login and the NTP servers too, so an unsaved change to
# either is lost exactly like a managed one. Only terminal noise is dropped.
fleet_same_config() {
  local first="$1" second="$2" a b status=0
  a="$(mktemp)"; b="$(mktemp)"
  tr -d '\000' < "$first"  | awk -v mode=normalize -v unmanaged= -f "$FLEET_AWK" > "$a"
  tr -d '\000' < "$second" | awk -v mode=normalize -v unmanaged= -f "$FLEET_AWK" > "$b"
  cmp -s "$a" "$b" || status=1
  rm -f "$a" "$b"
  return $status
}

# What the site's controller does to a model it adopts, measured; see the file's
# header. A model with no file has not been measured.
fleet_controller_baseline() { echo "$FLEET_ROOT/controller-baselines/$1.tsv"; }

# (context, command) pairs from stdin, less those a baseline rule of `kind`
# matches.
fleet_without_controller() {
  local kind="$1" baseline="$2"
  awk -F'\t' -v kind="$kind" '
    NR == FNR { if ($1 == kind) { n++; context[n] = $2; command[n] = $3 } next }
    {
      for (i = 1; i <= n; i++)
        if ($1 ~ ("^" context[i] "$") && $2 ~ ("^" command[i] "$")) next
      print
    }
  ' "$baseline" -
}

# fleet_diff for a switch the controller has adopted: the render less what the
# controller owns, against the switch less what it adds. Compared as sorted
# (context, command) pairs, since the controller's lines have no place in the
# render's order.
fleet_diff_adopted() {
  local desired="$1" actual="$2" label_desired="$3" label_actual="$4" baseline="$5" a b
  a="$(mktemp)"; b="$(mktemp)"
  fleet_context < "$desired" | fleet_without_controller owns "$baseline" | sort -u > "$a"
  fleet_context < "$actual" | fleet_without_controller adds "$baseline" | sort -u > "$b"
  diff -u --label "$label_desired" --label "$label_actual" "$a" "$b"
  local status=$?
  rm -f "$a" "$b"
  return $status
}


# The render plus whatever the switch holds that the render does not own. See
# lib/merge.awk: pushing a render that omits the admin login deletes it.
fleet_merge_unmanaged() {
  local current="$1" rendered="$2"
  tr -d '\000' < "$current" > "$current.stripped"
  awk -v unmanaged="$FLEET_UNMANAGED" -f "$FLEET_MERGE_AWK" "$current.stripped" "$rendered"
  rm -f "$current.stripped"
}

# The switch's own configuration-file encoding: CRLF throughout, one NUL after
# the final `end`. Read off a real export rather than guessed.
fleet_device_file() { awk '{ sub(/\r$/, ""); printf "%s\r\n", $0 }'; printf '\000'; }


# Configuration lines the switch holds that a pushed file would not, tagged
# `declared` or `undeclared`.
#
# A removal is declared when the pushed file states the opposite of it: the
# render says `no lldp` and the device says `lldp`. That is a change somebody
# asked for, and the diff above already showed it. A removal is undeclared when
# the pushed file says nothing about the subject at all, which is the unmeasured
# case: configuration this device has that the render does not model.
#
# They are separated because merging them makes the dangerous one quieter the
# more the fleet uses deliberate removals. Three intended removals and one
# unmodelled line read as a routine four-item list, which is the shape that
# trains people to skip the prompt.
fleet_removed_lines() {
  local current="$1" merged="$2" have want line context command opposite
  have="$(mktemp)"; want="$(mktemp)"
  # Compared as (context, command) pairs, not as bare commands. Flattening them
  # made `spanning-tree` under one interface indistinguishable from the same
  # line under another, so dropping it from a single port reported nothing.
  fleet_context < "$current" | sort -u > "$have"
  fleet_context < "$merged"  | sort -u > "$want"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    context="${line%%$'\t'*}"
    command="${line#*$'\t'}"
    if [ "${command#no }" != "$command" ]; then opposite="${command#no }"; else opposite="no $command"; fi
    if grep -Fxq -- "$context$(printf '\t')$opposite" "$want"; then
      printf 'declared\t%s\t%s\n' "$context" "$command"
    else
      printf 'undeclared\t%s\t%s\n' "$context" "$command"
    fi
  done < <(comm -23 "$have" "$want")
  rm -f "$have" "$want"
}



# A configuration file with no login in it locks everyone out of the switch it
# is pushed to. Its own function so the guard is testable without the macOS-only
# TFTP plumbing around it.
fleet_has_login() { grep -q '^user name ' "$1"; }


# Fields RackHost owns. A node that references one must not restate them: two
# records of a serial or an outlet is two chances to disagree, and the one in
# the cluster is the one the controller acts on.
FLEET_RACKHOST_OWNED="serial address rack position_u power outlet"

# A node may name a RackHost, and if it does that host has to exist and the node
# has to leave the host's own fields to it.
fleet_check_rack_hosts() {
  local site_file="$1" values="${2:-}" declared hosts bad
  [ -n "$values" ] || values="$(fleet_rack_values "$site_file")" || return 1
  declared="$(jq -r '[.nodes[]? | select(.rack_host != null)] | length' "$site_file")"
  [ "$declared" = "0" ] && return 0

  if [ ! -f "$values" ]; then
    echo "error: $declared node(s) reference a RackHost but $values is not there" >&2
    return 1
  fi
  # The RackHosts the values declare, and the PDU each one's outlet is on,
  # from one read of the values file.
  hosts="$(yq -o=json '{"names": [.rackFleet.hosts[]?.name], "outlets": ([.rackFleet.hosts[]? | {"key": .name, "value": (.power.pdu // "")}] | from_entries)}' "$values" 2>/dev/null)" || hosts=''
  [ -n "$hosts" ] || hosts='{"names": [], "outlets": {}}'

  # A mini's outlet is its RackHost's and its ToR port is this file's, so this
  # is the one place both halves meet. Its ToR has to resolve to its own chain's
  # transfer switch or to the critical layer, one that feeds no PDU: on another
  # chain's, any one ATS failure takes the whole fleet, half the minis losing
  # power and the other half their ToR. The critical layer carries the WAN and
  # management for every mini already, so a ToR on it adds no new way to lose
  # them all.
  bad="$(jq -r --argjson hosts "$hosts" --arg values "$(basename "$values")" --arg owned "$FLEET_RACKHOST_OWNED" '
    $hosts.outlets as $outlets |
    (.nodes[]? | select(.rack_host != null) | . as $node |
      (select($hosts.names | index($node.rack_host) | not) |
        "\($node.name) references RackHost \($node.rack_host), which is not in \($values)"),
      ($owned | split(" ")[] | select(. as $field | $node | has($field)) |
        "\($node.name) sets \(.), which belongs to RackHost \($node.rack_host)")),
    (([.nodes[]? | select(.hardware == "evmafc20a") | {key: .name, value: .ats}] | from_entries) as $pdus |
    ([$pdus[]] | unique) as $chains |
    ([.nodes[]?, .devices[]] | map({key: .name, value: (if .ats != null then .ats elif .pdu != null then $pdus[.pdu] else null end)}) | from_entries) as $feeder |
    .nodes[]? | select(.rack_host != null) | . as $node |
    ($outlets[$node.rack_host] // "") as $pdu | select($pdu != "") |
    if ($pdus | has($pdu) | not) then
      "\($node.name): RackHost \($node.rack_host) is on \($pdu), which is not a PDU in this site"
    else
      $pdus[$pdu] as $ats |
      $node.links[]? | select(.purpose == "data" and .switch != null) |
      .switch as $tor | $feeder[$tor] as $tor_ats |
      select($tor_ats != null and $tor_ats != $ats and ($chains | index($tor_ats))) |
        "\($node.name): its outlet on \($pdu) resolves to \($ats) but its ToR \($tor) to \($tor_ats), another chain; a mini and its ToR must lose power together"
    end)
  ' "$site_file")"

  if [ -n "$bad" ]; then
    echo "error: node references into the cluster inventory are wrong:" >&2
    printf '%s\n' "$bad" | sed '/^$/d;s/^/  /' >&2
    return 1
  fi
}


# The digest a status is reported against, so an observation can never be read
# as applying to a revision it did not see.
fleet_config_revision() {
  local site_file="$1" name="$2"
  fleet_render "$site_file" "$name" | shasum -a 256 | cut -c1-16
}

# A switch as a RackSwitch object, rendered from the site definition rather than
# maintained beside it. Spec only: status belongs to whoever observed the
# switch, and nothing here has. A third argument names a file already holding
# the switch's fleet_render output, which its configRevision is the digest of.
fleet_render_k8s() {
  local site_file="$1" name="$2" rendered="${3:-}" device revision
  device="$(fleet_device "$site_file" "$name")" || return 1
  # A PicOS switch has no configuration text; its revision is set below.
  if [ "$(fleet_model_os "$(jq -r '.model' <<<"$device")")" != picos ]; then
    if [ -n "$rendered" ]; then
      revision="$(shasum -a 256 < "$rendered" | cut -c1-16)"
    else
      revision="$(fleet_config_revision "$site_file" "$name")"
    fi
  fi
  # The desired configuration, for the reconciler that writes it through the
  # controller: the same site data the configuration text is rendered from, so
  # the two cannot say different things.
  local spec config
  spec="$(fleet_model "$(jq -r '.model' <<<"$device")")" || return 1
  config="$(fleet_port_settings "$site_file" "$device" "$spec" | jq -R -s \
      --slurpfile site "$site_file" --argjson d "$device" '
    $site[0] as $s |
    (split("\n") | map(select(length > 0) | split("\u001f")) | map({
      port: (.[2] | tonumber),
      description: .[3],
      spanningTree: (.[4] == "true"),
      nativeVlan: ((.[7] // "") | if . == "" then $s.management.vlan else tonumber end),
      taggedVlans: (.[6] | if . == "" then [] else split(",") | map(tonumber) end)
    })) as $ports |
    ([$ports[] | .taggedVlans[], .nativeVlan] | unique) as $carried |
    {
      hostname: $d.name,
      managementVlan: $s.management.vlan,
      managementPrefixLength: ($s.management.prefix | split("/")[1] | tonumber),
      gateway: ($s.management.edge.address // ""),
      spanningTree: $s.services.spanning_tree,
      lldp: $s.services.lldp,
      snmp: $s.services.snmp,
      frameSize: $d.frame_size,
      vlans: [$s.vlans[]? | select(.carried_by == null or (.id as $i | $carried | index($i))) | {id, name}],
      lags: [$d.lags[]? | {id, name: (.name // "lag\(.id)"), ports}],
      ports: $ports
    } | if .frameSize == null then del(.frameSize) else . end')"
  # A PicOS switch has no configuration text: the rack switch controller writes
  # it from this object alone, so its revision is the digest of what it asks.
  local os
  os="$(jq -r '.os // "omada"' <<<"$spec")"
  if [ "$os" = picos ]; then
    revision="$(jq -cS . <<<"$config" | shasum -a 256 | cut -c1-16)"
  fi
  jq -n --argjson d "$device" \
        --arg site "$(jq -r '.site' "$site_file")" \
        --arg revision "$revision" \
        --arg os "$os" \
        --argjson config "$config" \
        --argjson ports "$(fleet_port_map "$site_file" "$name" | jq -R -s '
            split("\n") | map(select(length > 0) | split("\t")) |
            map({port: (.[0] | tonumber), purpose: .[1], peer: .[2], detail: .[3]})')" '
    {
      apiVersion: "tuist.dev/v1alpha1",
      kind: "RackSwitch",
      metadata: { name: $d.name, labels: { "tuist.dev/site": $site, "tuist.dev/role": $d.role } },
      spec: ({
        site: $site,
        role: $d.role,
        model: $d.model,
        mac: $d.mac,
        managedBy: (if $d.adopted then "controller" else "standalone" end),
        managementAddress: $d.mgmt_address,
        applyOrder: $d.apply_order,
        applyNote: $d.apply_note,
        credentialItem: $d.credential_item,
        configRevision: $revision,
        config: $config
      } + (if ($ports | length) > 0 then { ports: $ports } else {} end)
        + (if $os == "picos" then { driver: "picos" } else {} end))
    } | if .spec.mac == null then del(.spec.mac) else . end' | yq -P -
}

# The site's switched PDUs that have a management address, one name per line.
fleet_pdus() {
  jq -r '.nodes[]? | select(.hardware == "evmafc20a" and (.mgmt_address // "") != "") | .name' "$1"
}

# The site's transfer switches that have a management address, one name per
# line.
fleet_atses() {
  jq -r '.nodes[]? | select(.hardware == "eats16n" and (.mgmt_address // "") != "") | .name' "$1"
}

# A PDU as a RackPDU object, which the CAPI provider's RackPDU controller
# adopts once it is installed (managedBy: controller). Spec only, like the
# RackSwitch objects.
fleet_render_pdu() {
  fleet_render_power "$1" "$2" RackPDU
}

# A transfer switch as a RackATS object, which the CAPI provider's RackATS
# controller adopts, keeps on its preferred source and observes once it is
# installed.
fleet_render_ats() {
  fleet_render_power "$1" "$2" RackATS
}

fleet_render_power() {
  local site_file="$1" name="$2" kind="$3"
  jq -r --arg n "$name" --arg kind "$kind" '
    .site as $site |
    .nodes[] | select(.name == $n) |
    (.status == "installed") as $managed |
    {
      apiVersion: "infrastructure.cluster.x-k8s.io/v1alpha1",
      kind: $kind,
      metadata: { name: .name, labels: { "tuist.dev/site": $site, "tuist.dev/role": "power" } },
      spec: ({ site: $site, model: .hardware }
        + (if .mac then { mac: .mac } else {} end)
        + { address: .mgmt_address }
        + (if $kind == "RackPDU" and .ats then { chain: .ats } else {} end)
        + { managedBy: (if $managed then "controller" else "standalone" end) }
        + (if $kind == "RackPDU" then { outletStateOnStartup: "on" } else { preferredSource: .preferred_source } end))
    }
  ' "$site_file" | yq -P -p=json '(select(.kind == "RackPDU") | .spec.outletStateOnStartup) style="double"' -
}

# The site as a RackSite object, whose controller exports the contracted power
# in effect as capt_racksite_contracted_power_watts and holds the site's minis
# to its power budget.
fleet_render_site() {
  local site_file="$1"
  fleet_check_contracted_power "$site_file" || return 1
  fleet_check_power_budget "$site_file" || return 1
  jq -r '
    {
      apiVersion: "infrastructure.cluster.x-k8s.io/v1alpha1",
      kind: "RackSite",
      metadata: { name: .site, labels: { "tuist.dev/site": .site } },
      spec: ((if .contracted_power then { contractedPower: [.contracted_power[] | { from, watts }] } else {} end)
        + (if .power_budget then { powerBudget: ({ chainAmps: (.power_budget.chain_amps | tostring) }
            + (if (.power_budget.other_watts // 0) > 0 then { otherWatts: .power_budget.other_watts } else {} end)) } else {} end))
    }
  ' "$site_file" | yq -P -p=json '(select(.spec | has("contractedPower")) | .spec.contractedPower[].from) style="double" |
    (select(.spec | has("powerBudget")) | .spec.powerBudget.chainAmps) style="double"' -
}

# Which terminal line is this connection, from `show users` output. The firmware
# names each connection's task tSshNN with N only ever increasing, so the newest
# task is this one. Reading the first match instead reported "connection 1" on a
# switch where two earlier connections were still listed.
fleet_current_connection() {
  tr -d '\000\r' | grep -oE 'tSsh[0-9]+' | sed 's/tSsh//' | sort -n | tail -1
}

# This connection's own line, as "tid name", from `show users` output: the
# newest task, for the reason above.
fleet_own_line() {
  tr -d '\000\r' | awk '
    $3 ~ /^tSsh[0-9]+$/ { n = substr($3, 5) + 0; if (!seen || n > newest) { newest = n; own = $1 " " $3 }; seen = 1 }
    END { if (seen) print own }'
}

# The tid to clear for a line an earlier connection recorded as its own, if
# exactly that tid and name are still listed.
#
# `recover` changes a switch's address from inside a session, which kills that
# session's TCP connection before any logout can reach the switch, and this
# firmware never reclaims a line it was not told to close. So recover's first
# session leaks its line every time. It is identified by what that session saw
# as its own while it was open, never by position: anyone who connects between
# the two sessions sits directly below the second one, and a task number guess
# would clear them. The name is part of the match because a tid is reused once
# its line is freed and a task name never is, and the connection asking is
# never matched, so a switch that restarted its numbering cannot make a session
# clear itself.
fleet_leaked_line() {
  local tid="$1" name="$2"
  [ -n "$tid" ] && [ -n "$name" ] || return 0
  tr -d '\000\r' | awk -v tid="$tid" -v name="$name" '
    $3 ~ /^tSsh[0-9]+$/ {
      n = substr($3, 5) + 0
      if (!seen || n > newest) newest = n
      seen = 1
      if ($1 == tid && $3 == name) { found = 1; found_n = n }
    }
    END { if (found && found_n != newest) print tid }'
}

# A switch behind the edge node is reached through it (management.edge). Fills
# SWITCH_JUMPS, which lib/session.sh reads when it opens a session.
fleet_load_jumps() {
  local site_file="$1" address jump
  while read -r address jump; do
    # shellcheck disable=SC2034,SC2004  # lib/session.sh's associative array
    SWITCH_JUMPS[$address]="$jump"
  done < <(jq -r '.management.edge.ssh as $j | .devices[] | select(.behind_edge and $j) | "\(.mgmt_address) \($j)"' "$site_file")
}

# Switches the site's controller has adopted log in with its device account,
# since adoption replaced their own login; the rest with the fleet key.
fleet_load_logins() {
  local site_file="$1" address item
  # shellcheck disable=SC2034  # read by lib/session.sh
  SWITCH_VAULT="$(jq -r '.management.controller.vault // .credentials.vault' "$site_file")"
  item="$(jq -r '.management.controller.device_account_item // empty' "$site_file")"
  [ -n "$item" ] || return 0
  while read -r address; do
    # shellcheck disable=SC2034,SC2004  # lib/session.sh's associative array
    SWITCH_LOGIN_ITEMS[$address]="$item"
  done < <(jq -r '.devices[] | select(.adopted) | .mgmt_address' "$site_file")
}

# The site's cables, one row each, from the same data the switch configurations
# are rendered from: the node links, the switch ports that face something which
# is not a node, and the transfer switch each node's power comes from. A cable
# moved in the site definition shows up here as a changed row. A link carries a
# status of its own while it is planned on a node that is already installed.
# A Mac mini is listed once it is a node here, which it is from the moment it
# is racked; the rest of its record is its RackHost's.
fleet_cable_schedule() {
  local site_file="$1"
  printf '# %s cable schedule\n\n' "$(jq -r '.site' "$site_file")"
  cat <<HEADER
Rendered by \`mise run rack:fleet render\` from \`sites/$(basename "$site_file")\`. Edit the site
definition, not this file. A Mac mini's serial, address and outlet are its
RackHost's, in the tuist chart's \`rackFleet.hosts\`.

HEADER
  printf '| From | Port | To | NIC | Media | Purpose | Status |\n'
  printf '|---|---|---|---|---|---|---|\n'
  jq -r '
    (reduce .nodes[]? as $n ({}; .[$n.name] = ($n.status // ""))) as $status |
    [
      (.devices[] as $d | ($d.ports // {}) | to_entries[] |
        {from: $d.name, port: (.key | tonumber), to: .value.peer, nic: "", media: .value.media,
         purpose: .value.purpose, status: (.value.status // "installed")}),
      (.nodes[]? as $n | $n.links[] |
        {from: .switch, port, to: $n.name, nic: (.nic // ""), media: (.media // ""),
         purpose: (.purpose // "data"), status: (.status // $n.status // "")}),
      ((.nodes[]?, (.devices[] | .status = "installed")) | select((.ats // .pdu) != null) |
        (.ats // .pdu) as $from |
        {from: $from, port: null, to: .name, nic: (if .role == "power" then "inlet" else "psu" end),
         media: "power", purpose: "power",
         status: (if $status[$from] == "planned" or .status == "planned" then "planned" else .status end)}),
      ((.feeds // []) as $feeds | .nodes[]? | select(.hardware == "eats16n") | . as $ats | $feeds[] |
        {from: .name, port: null, to: $ats.name, nic: "source-\(.source)", media: "power", purpose: "feed",
         status: ($ats.status // "")}),
      ((.nodes[]?, (.devices[] | .status = "installed")) | select(.feeds != null) | . as $d | .feeds | to_entries[] |
        {from: .value, port: null, to: $d.name, nic: "psu-\(.key + 1)", media: "power", purpose: "feed",
         status: ($d.status // "")})
    ] |
    sort_by(.from, (.port == null), .port, .to) | .[] |
    "| \(.from) | \(.port // "") | \(.to) | \(.nic) | \(.media) | \(.purpose) | \(.status) |"
  ' "$site_file"
}
