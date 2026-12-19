# shellcheck shell=bash
# What the rack's edge node runs for the switches, rendered from the site
# definition into infra/helm/rack-edge/sites/<site>/, where the rack-edge
# DaemonSet picks it up on the site's edge node.
#
# The switches reach the Omada controller, which lives in a cluster on the
# tailnet, by a static route to the tailnet's range via the edge node's address;
# the edge node forwards that traffic into tailscale0, translated to its own
# tailnet address. A switch marked `behind_edge` hangs off the edge node's
# switch port, so it also gets a host route there; the others share the
# management segment with the edge node.
#
# Translation rather than an advertised route, and the edge address on the
# switch side without its prefix route: the management prefix must not become a
# route every device on the tailnet can use, nor one the edge node reaches
# through this port. The only routes the edges advertise are the
# machines' own addresses on the machines segment and the installed power
# devices' management addresses, one /32 each.
#
# The switches advertise a TCP MSS for a 1500-byte link, tailscale0 carries
# 1280, and full-size segments coming back from the controller vanish inside
# the tailnet rather than asking for a smaller size. Measured on ber1-mgmt: its
# management connection to the controller received only the last segment of
# every reply, and adoption failed. So the edge node clamps the MSS of the
# connections it forwards to the route's MTU.
#
# Sourced by fleet.sh and by the bats tests. Pure text, like lib/config.sh.

FLEET_EDGE_CHART="${FLEET_EDGE_CHART:-$FLEET_ROOT/../helm/rack-edge}"
# Where the tuist chart reads what an edge's install needs from the site
# (fleet_edge_install).
FLEET_RACK_SITES="${FLEET_RACK_SITES:-$FLEET_ROOT/../helm/tuist/rack-sites}"

# The site's rendered files, or nothing when its edge node names no switch port.
fleet_edge_dir() {
  local site_file="$1"
  [ -n "$(jq -r '.management.edge.interface // empty' "$site_file")" ] || return 0
  echo "$FLEET_EDGE_CHART/sites/$(basename "$site_file" .json)"
}

# Skipped when FLEET_EDGE_CHECKED names this site file, which a caller rendering
# several of the edge's files sets once this has passed.
fleet_edge_check() {
  local site_file="$1" interface address netboot provisioning
  [ "${FLEET_EDGE_CHECKED:-}" = "$site_file" ] && return 0
  IFS=$'\x1f' read -r interface address netboot provisioning < <(jq -r '[
      (.management.edge.interface // ""), (.management.edge.address // ""),
      (.management.edge.netboot // false), (.management.edge.provisioning // "")
    ] | map(tostring) | join("\u001f")' "$site_file")
  if ! [[ "$interface" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "error: management.edge.interface '$interface' is not an interface name" >&2
    return 1
  fi
  if [ -z "$address" ]; then
    echo "error: management.edge has an interface but no address" >&2
    return 1
  fi
  if [ "$netboot" = true ] && [ -z "$provisioning" ]; then
    echo "error: management.edge.netboot serves the provisioning range, and the site has none" >&2
    return 1
  fi
  if fleet_edge_management_on_uplinks "$site_file" && [ "$interface" != mgmt0 ]; then
    echo "error: the management VLAN rides the edges' uplinks, so management.edge.interface is mgmt0, the bond the edge builds for it, not '$interface'" >&2
    return 1
  fi
  fleet_edge_check_vrrp "$site_file" || return 1
  fleet_edge_check_machines "$site_file" || return 1
  fleet_edge_check_rack_caches "$site_file" || return 1
  fleet_edge_check_wan "$site_file" || return 1
  fleet_edge_check_tor_management "$site_file" || return 1
  fleet_edge_check_sites "$site_file" || return 1
  fleet_edge_check_inter_site "$site_file" || return 1
  fleet_edge_check_power "$site_file"
}

# --- the link between two sites' racks ---------------------------------------
#
# management.edge.inter_site is this site's end of a carrier's layer 2 link to
# another site's rack: a VLAN of the edges (`vlan`), carried untagged on the
# ToR port the link lands on (`purpose: inter_site`), a prefix both sites share
# (`prefix`), the address the site's master edge holds on it (`address`,
# floated by keepalived), and each edge's own (`members`). The far end is the
# one other site whose inter_site has the same prefix. Over it the two masters
# run iBGP with BFD and announce each other their machines segment and their
# WAN address, and nothing else: the machines segments reach each other over
# the link only, and the storage nodes, Cilium nodes at their WAN addresses,
# reach each other over it and over the internet when it is down.

# The other site at the far end of the link, as its file: every real site
# under sites/ (not a copy the tests make) whose inter_site has this one's
# prefix, space separated, which the check wants to be exactly one.
fleet_edge_inter_site_peer() {
  local site_file="$1" site prefix other other_site found=""
  prefix="$(jq -r '.management.edge.inter_site.prefix // ""' "$site_file")"
  [ -n "$prefix" ] || return 0
  site="$(jq -r '.site' "$site_file")"
  for other in "$FLEET_ROOT"/sites/*.json; do
    other_site="$(jq -r '.site // ""' "$other" 2>/dev/null)"
    if [ "$other_site" != "$(basename "$other" .json)" ] || [ "$other_site" = "$site" ]; then continue; fi
    [ "$(jq -r '.management.edge.inter_site.prefix // ""' "$other")" = "$prefix" ] || continue
    found="${found:+$found }$other"
  done
  echo "$found"
}

# The machines addresses of the site's storage nodes, comma separated: what the
# far site's machines may reach over the link, and what may reach the far
# site's WAN address over it.
fleet_edge_storage() {
  local site_file="$1" names
  names=" $(jq -r '[.nodes[]? | select(.role == "storage") | .name] | join(" ")' "$site_file") "
  fleet_edge_machines "$site_file" | awk -F'\037' -v want="$names" '$3 != "" && index(want, " " $1 " ") {print $3}' |
    paste -sd, - | sed 's/,/, /g'
}

# What the edge files need of the link, split by the unit separator: its VLAN,
# its prefix, this site's floating address on it, the far site's, the far
# site's machines network and WAN address, this site's machines network and
# WAN address, and this site's storage nodes (fleet_edge_storage). Nothing for
# a site without a link, or whose link is still planned (`status: planned`):
# the switches carry its VLAN, but its edges run as if it were not there, so
# each site's edges change, and roll, only when that site's end goes live.
fleet_edge_inter_site_live() {
  jq -e '.management.edge.inter_site != null and .management.edge.inter_site.status != "planned"' "$1" >/dev/null
}

fleet_edge_inter_site() {
  local site_file="$1" peer vlan prefix address peer_address machines wan peer_machines peer_wan
  fleet_edge_inter_site_live "$site_file" || return 0
  peer="$(fleet_edge_inter_site_peer "$site_file")"
  IFS=$'\x1f' read -r vlan prefix address machines wan < <(jq -r '.management.edge as $e | [
      $e.inter_site.vlan, $e.inter_site.prefix, $e.inter_site.address, $e.machines.gateway, $e.wan.address
    ] | map(tostring) | join("\u001f")' "$site_file")
  IFS=$'\x1f' read -r peer_address peer_machines peer_wan < <(jq -r '.management.edge as $e | [
      $e.inter_site.address, $e.machines.gateway, $e.wan.address
    ] | map(tostring) | join("\u001f")' "$peer")
  printf '%s\037' "$vlan" "$(fleet_network "$prefix")" "$address" "$peer_address" \
    "$(fleet_network "$peer_machines")" "${peer_wan%/*}" "$(fleet_network "$machines")" "${wan%/*}"
  fleet_edge_storage "$site_file"
}

# The link needs what it carries: the site's machines segment, its WAN address
# and its BGP, a VLAN the switches carry to the edges, every edge as a member,
# addresses inside the prefix that no one else on the link uses, and exactly
# one far site, in the same AS. Its status is `planned` until the circuit is
# patched in and the site's edges should run it, and `live` (or none) after.
fleet_edge_check_inter_site() {
  local site_file="$1" bad peer prefix address node asn
  jq -e '.management.edge.inter_site' "$site_file" >/dev/null || return 0
  bad="$(jq -r '
    .management.edge as $e | $e.inter_site as $l |
    ([.nodes[]? | select(.role == "edge") | .name] | sort) as $edges |
    ([$l.members[]?.node] | sort) as $members |
    (if ([.vlans[]? | select(.id == $l.vlan and .carried_by == "edges")] | length) == 0
     then "management.edge.inter_site.vlan \($l.vlan | tojson) is not a site VLAN carried_by the edges" else empty end),
    (if ($l.status // "live") as $s | ["planned", "live"] | index($s) | not
     then "management.edge.inter_site.status \($l.status | tojson) is neither planned nor live" else empty end),
    (if $members != $edges
     then "management.edge.inter_site.members are \($members | join(", ")), but the site'"'"'s edges are \($edges | join(", "))" else empty end),
    (if $e.machines.gateway == null then "the link carries the machines segment, and the site has none" else empty end),
    (if $e.wan.address == null or $e.wan.bgp == null
     then "the link carries the WAN address, announced over BGP, and the site has no WAN address or no management.edge.wan.bgp" else empty end)
  ' "$site_file")"
  prefix="$(jq -r '.management.edge.inter_site.prefix // ""' "$site_file")"
  if ! [[ "$prefix" =~ ^[0-9.]+/([0-9]|[12][0-9]|3[0-2])$ ]] || ! fleet_is_ipv4 "${prefix%/*}"; then
    bad="${bad:+$bad$'\n'}management.edge.inter_site.prefix '$prefix' is not a prefix"
  else
    peer="$(fleet_edge_inter_site_peer "$site_file")"
    if [ -z "$peer" ]; then
      bad="${bad:+$bad$'\n'}no other site has a link on $prefix"
    elif [ "$peer" != "${peer%% *}" ]; then
      bad="${bad:+$bad$'\n'}more than one other site has a link on $prefix: $(for f in $peer; do basename "$f" .json; done | paste -sd' ' -)"
    else
      asn="$(jq -r '.management.edge.wan.bgp.asn // ""' "$site_file")"
      if [ "$(jq -r '.management.edge.wan.bgp.asn // ""' "$peer")" != "$asn" ]; then
        bad="${bad:+$bad$'\n'}$(basename "$peer" .json), at the far end, is not in AS$asn, and the link runs iBGP"
      fi
    fi
    local -a used=()
    [ -n "$peer" ] && [ "$peer" = "${peer%% *}" ] &&
      mapfile -t used < <(jq -r '.management.edge.inter_site | .address, .members[]?.address' "$peer")
    while IFS=$'\t' read -r node address; do
      if ! fleet_is_ipv4 "$address" || ! fleet_in_network "$address" "$prefix"; then
        bad="${bad:+$bad$'\n'}link address $address of $node is not in $prefix"
      elif [ "$address" = "$(fleet_network "$prefix" | cut -d/ -f1)" ]; then
        bad="${bad:+$bad$'\n'}link address $address of $node is the network address of $prefix"
      elif [[ " ${used[*]} " == *" $address "* ]]; then
        bad="${bad:+$bad$'\n'}link address $address of $node is already used on the link"
      fi
      used+=("$address")
    done < <(jq -r '.management.edge.inter_site | "the master edge\t\(.address)", (.members[]? | "\(.node)\t\(.address)")' "$site_file")
  fi
  if [ -n "$bad" ]; then
    echo "error: the link to the other site is wrong:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

# A site's IPv4 networks, one "<kind> <name> <network>" per line. `internal`
# ones (machines, management, provisioning and each ToR's management link) are
# routed from the tailnet or reached from it through the edges, so two sites
# never share one; the VRRP link is the same on every site and never leaves
# it. `own` ones (site prefixes and the egress block) are the site's alone on
# the internet. `shared` ones are the aggregates it announces.
fleet_site_networks() {
  local site_file="$1" kind name address
  while IFS=$'\x1f' read -r kind name address; do
    [ -n "$address" ] || continue
    echo "$kind $name $(fleet_network "$address")"
  done < <(jq -r '
    .management as $m |
    [
      ["internal", "machines", ($m.edge.machines.gateway // "")],
      ["internal", "management", ($m.prefix // "")],
      ["internal", "provisioning", ($m.edge.provisioning // "")],
      (.nodes[]? | select(.tor_management) | ["internal", "\(.name)-tor-management", .tor_management.address]),
      ($m.edge.wan.bgp.site_prefixes // [] | .[] | ["own", "site-prefix", .]),
      ["own", "egress", ($m.edge.wan.egress.prefix // "")],
      ($m.edge.wan.bgp.prefixes // [] | .[] | select(contains(":") | not) | ["shared", "prefix", .])
    ] | .[] | map(tostring) | join("\u001f")' "$site_file")
}

# The site against every other site defined beside it: no internal network or
# block of its own may overlap another site's, and a site that announces an
# aggregate another site announces too has to name its egress as a site
# prefix, or the upstream may deliver its replies to the other site, whose
# edge drops them. Copies of a site made by the tests (a file whose name is
# not its `site`) are not sites, on either side of the comparison.
fleet_edge_check_sites() {
  local site_file="$1" site other other_site bad="" kind name network okind oname onetwork has_site_prefixes
  site="$(jq -r '.site' "$site_file")"
  [ "$site" = "$(basename "$site_file" .json)" ] || return 0
  has_site_prefixes="$(jq -r '.management.edge.wan.bgp.site_prefixes // [] | length' "$site_file")"
  for other in "$(dirname "$site_file")"/*.json; do
    other_site="$(jq -r '.site // ""' "$other" 2>/dev/null)"
    if [ "$other_site" != "$(basename "$other" .json)" ] || [ "$other_site" = "$site" ]; then continue; fi
    while read -r kind name network; do
      while read -r okind oname onetwork; do
        fleet_prefixes_overlap "$network" "$onetwork" || continue
        if [ "$kind" = internal ] && [ "$okind" = internal ]; then
          bad="${bad:+$bad$'\n'}$site's $name network $network overlaps $other_site's $oname network $onetwork"
        elif [ "$kind" = own ] && [ "$okind" = own ]; then
          bad="${bad:+$bad$'\n'}$site's $name $network overlaps $other_site's $oname $onetwork; each site's egress is its own"
        elif [ "$kind" = shared ] && [ "$okind" = shared ] && [ "$has_site_prefixes" = 0 ] && jq -e '.management.edge.wan.egress' "$site_file" >/dev/null; then
          bad="${bad:+$bad$'\n'}$site and $other_site both announce $network, so $site needs management.edge.wan.bgp.site_prefixes covering its egress"
        fi
      done < <(fleet_site_networks "$other")
    done < <(fleet_site_networks "$site_file")
  done
  if [ -n "$bad" ]; then
    echo "error: the site collides with another site:" >&2
    printf '  %s\n' "$bad" | sort -u >&2
    return 1
  fi
}

# Whether the management VLAN rides the edges' uplinks rather than a port of
# their own on a management switch: a site with no management switch, whose
# management ports are on its ToRs, carries it to the edges with their other
# VLANs, and they reach it as mgmt0, a bond like machines0.
fleet_edge_management_on_uplinks() {
  jq -e '.management.vlan as $v | any(.vlans[]?; .id == $v and .carried_by == "edges")' "$1" >/dev/null
}

# The site's own way to the internet, when it has one: an address with its
# prefix and the upstream's gateway inside it, and optionally the same for
# IPv6. The VLAN it rides is checked with the edges' other VLANs.
fleet_edge_check_wan() {
  local site_file="$1" address gateway address6 gateway6 bad=""
  IFS=$'\x1f' read -r address gateway address6 gateway6 < <(jq -r '.management.edge.wan as $w | [
      ($w.address // ""), ($w.gateway // ""), ($w.address6 // ""), ($w.gateway6 // "")
    ] | map(tostring) | join("\u001f")' "$site_file")
  if [ -n "$address" ]; then
    if ! [[ "$address" =~ ^[0-9.]+/([0-9]|[12][0-9]|3[0-2])$ ]] || ! fleet_is_ipv4 "${address%/*}"; then
      bad="management.edge.wan.address '$address' is not an address with its prefix length"
    elif ! fleet_is_ipv4 "$gateway" || ! fleet_in_network "$gateway" "$address" || [ "$gateway" = "${address%/*}" ]; then
      bad="management.edge.wan.gateway '$gateway' is not another address in $address"
    fi
  elif [ -n "$gateway$address6$gateway6" ]; then
    bad="management.edge.wan has a gateway or an IPv6 address but no address"
  fi
  if [ -z "$bad" ] && [ -n "$address6$gateway6" ]; then
    if ! [[ "$address6" =~ ^[0-9a-f:]+/([0-9]|[1-9][0-9]|1[01][0-9]|12[0-8])$ ]] || ! [[ "$gateway6" =~ ^[0-9a-f:]+$ ]]; then
      bad="management.edge.wan.address6 and gateway6 are an IPv6 address with its prefix length and an IPv6 address, in lower case"
    fi
  fi
  [ -z "$bad" ] && bad="$(fleet_edge_check_bgp "$site_file" "$address" "$address6")"
  [ -z "$bad" ] && bad="$(fleet_edge_check_egress "$site_file")"
  if [ -n "$bad" ]; then
    echo "error: $bad" >&2
    return 1
  fi
}
# The site's own prefixes and the AS that announces them over the WAN, when it
# has them: the site's ASN and the upstream's, and each prefix as a network
# with no host bits. An IPv4 prefix needs the WAN's IPv4 address and an IPv6
# one its IPv6 address, which the sessions run from. A site prefix is an IPv4
# block inside one of them that only this site serves (its egress), announced
# to the upstream tagged with `site_prefix_community`, the upstream's own
# community for keeping a route inside its AS: with two sites announcing the
# same aggregate, it is what makes the upstream deliver the replies to the
# site that sent them. Cogent drops an announcement carrying a community off
# its published list, which does not include NO_EXPORT, so the community is
# the upstream's to name (174:990 at Cogent). An IPv6 block the size of a site
# is routable on its own, so it is one of the prefixes instead. Prints what is
# wrong.
fleet_edge_check_bgp() {
  local site_file="$1" address="$2" address6="$3" asn peer_asn prefix community
  local -a prefixes site_prefixes
  jq -e '.management.edge.wan.bgp' "$site_file" >/dev/null 2>&1 || return 0
  IFS=$'\x1f' read -r asn peer_asn community < <(jq -r '.management.edge.wan.bgp as $b | [($b.asn // ""), ($b.peer_asn // ""), ($b.site_prefix_community // "")] | map(tostring) | join("\u001f")' "$site_file")
  mapfile -t prefixes < <(jq -r '.management.edge.wan.bgp.prefixes // [] | .[] | tostring' "$site_file")
  mapfile -t site_prefixes < <(jq -r '.management.edge.wan.bgp.site_prefixes // [] | .[] | tostring' "$site_file")
  if [ -z "$address" ]; then
    echo "management.edge.wan.bgp needs the WAN's address, which its sessions run from"
    return 0
  fi
  for prefix in "$asn" "$peer_asn"; do
    if ! [[ "$prefix" =~ ^[1-9][0-9]{0,9}$ ]] || (( prefix > 4294967295 )); then
      echo "management.edge.wan.bgp.asn and peer_asn are AS numbers, not '$asn' and '$peer_asn'"
      return 0
    fi
  done
  if [ "${#prefixes[@]}" -eq 0 ]; then
    echo "management.edge.wan.bgp announces no prefixes"
    return 0
  fi
  for prefix in "${prefixes[@]}"; do
    if [[ "$prefix" == *:* ]]; then
      if ! [[ "$prefix" =~ ^[0-9a-f:]+::/([0-9]|[1-9][0-9]|1[01][0-9]|12[0-8])$ ]]; then
        echo "management.edge.wan.bgp.prefixes '$prefix' is not an IPv6 network ending in :: with its prefix length, in lower case"
        return 0
      elif [ -z "$address6" ]; then
        echo "management.edge.wan.bgp.prefixes '$prefix' is IPv6, and the WAN has no IPv6 address to announce it from"
        return 0
      fi
    elif ! [[ "$prefix" =~ ^[0-9.]+/([0-9]|[12][0-9]|3[0-2])$ ]] || ! fleet_is_ipv4 "${prefix%/*}" || [ "$(fleet_network "$prefix")" != "$prefix" ]; then
      echo "management.edge.wan.bgp.prefixes '$prefix' is not an IPv4 network with its prefix length"
      return 0
    fi
  done
  for prefix in "${site_prefixes[@]}"; do
    if [[ "$prefix" == *:* ]]; then
      echo "management.edge.wan.bgp.site_prefixes '$prefix' is IPv6; an IPv6 block one site serves is routable on its own, so it goes in prefixes"
      return 0
    elif ! [[ "$prefix" =~ ^[0-9.]+/([0-9]|[12][0-9]|3[0-2])$ ]] || ! fleet_is_ipv4 "${prefix%/*}" || [ "$(fleet_network "$prefix")" != "$prefix" ]; then
      echo "management.edge.wan.bgp.site_prefixes '$prefix' is not an IPv4 network with its prefix length"
      return 0
    elif ! fleet_prefix_inside_any "$prefix" "${prefixes[@]}"; then
      echo "management.edge.wan.bgp.site_prefixes '$prefix' is not inside an IPv4 prefix management.edge.wan.bgp announces"
      return 0
    fi
  done
  if [ "${#site_prefixes[@]}" -gt 0 ] && { ! [[ "$community" =~ ^(0|[1-9][0-9]{0,4}):(0|[1-9][0-9]{0,4})$ ]] || (( ${community%:*} > 65535 || ${community#*:} > 65535 )); }; then
    echo "management.edge.wan.bgp.site_prefix_community '$community' is not a community 'asn:value' of two 16-bit numbers; site_prefixes need the one the upstream documents for keeping a route inside its AS"
    return 0
  fi
}

# Where the site's Mac minis go out from, when not the WAN address: a block of
# an IPv4 prefix the site announces, and, while they move onto it one at a
# time, the minis that do. Without nodes, every Mac mini does. Prints what is
# wrong.
fleet_edge_check_egress() {
  local site_file="$1" prefix node
  local -a nodes minis announced
  jq -e '.management.edge.wan.egress' "$site_file" >/dev/null 2>&1 || return 0
  prefix="$(jq -r '.management.edge.wan.egress.prefix // ""' "$site_file")"
  if ! [[ "$prefix" =~ ^[0-9.]+/([0-9]|[12][0-9]|3[0-2])$ ]] || ! fleet_is_ipv4 "${prefix%/*}" || [ "$(fleet_network "$prefix")" != "$prefix" ]; then
    echo "management.edge.wan.egress.prefix '$prefix' is not an IPv4 network with its prefix length"
    return 0
  fi
  mapfile -t announced < <(jq -r '.management.edge.wan.bgp.site_prefixes // [] | .[]' "$site_file")
  if [ "${#announced[@]}" -gt 0 ]; then
    if ! fleet_prefix_inside_any "$prefix" "${announced[@]}"; then
      echo "management.edge.wan.egress.prefix '$prefix' is not inside one of management.edge.wan.bgp.site_prefixes, so its replies could be delivered to another site announcing the same prefix"
      return 0
    fi
  else
    mapfile -t announced < <(jq -r '.management.edge.wan.bgp.prefixes // [] | .[] | select(contains(":") | not)' "$site_file")
    if ! fleet_prefix_inside_any "$prefix" "${announced[@]}"; then
      echo "management.edge.wan.egress.prefix '$prefix' is not inside an IPv4 prefix management.edge.wan.bgp announces"
      return 0
    fi
  fi
  mapfile -t nodes < <(jq -r '.management.edge.wan.egress.nodes // [] | .[] | tostring' "$site_file")
  [ "${#nodes[@]}" -gt 0 ] || return 0
  mapfile -t minis < <(fleet_edge_machines "$site_file" | awk -F'\037' '$4 == "RackHost" {print $1}')
  for node in "${nodes[@]}"; do
    if [[ " ${minis[*]} " != *" $node "* ]]; then
      echo "management.edge.wan.egress.nodes '$node' is not a Mac mini on the machines segment"
      return 0
    fi
  done
}

# The first and last address of an IPv4 network, as nft's range: 95.130.119.16/28
# is 95.130.119.16-95.130.119.31.
fleet_prefix_range() {
  local prefix="$1" bits octets value i first last
  bits="$(fleet_prefix_length "$prefix")"
  IFS=. read -r -a octets <<<"${prefix%/*}"
  value=0
  for i in 0 1 2 3; do value=$(( (value << 8) | octets[i] )); done
  first="$value" last=$(( value | ((1 << (32 - bits)) - 1) ))
  printf '%d.%d.%d.%d-%d.%d.%d.%d\n' \
    $(( first >> 24 & 255 )) $(( first >> 16 & 255 )) $(( first >> 8 & 255 )) $(( first & 255 )) \
    $(( last >> 24 & 255 )) $(( last >> 16 & 255 )) $(( last >> 8 & 255 )) $(( last & 255 ))
}

# The first and last address of an IPv4 network as integers, space separated:
# 95.130.119.16/28 is 1602385680 1602385695.
fleet_prefix_bounds() {
  local prefix="$1" bits octets value i
  bits="$(fleet_prefix_length "$prefix")"
  IFS=. read -r -a octets <<<"${prefix%/*}"
  value=0
  for i in 0 1 2 3; do value=$(( (value << 8) | octets[i] )); done
  value=$(( value & ~((1 << (32 - bits)) - 1) & 0xffffffff ))
  echo "$value $(( value | ((1 << (32 - bits)) - 1) ))"
}

# Whether two IPv4 networks share an address.
fleet_prefixes_overlap() {
  local a_first a_last b_first b_last
  read -r a_first a_last <<<"$(fleet_prefix_bounds "$1")"
  read -r b_first b_last <<<"$(fleet_prefix_bounds "$2")"
  (( a_first <= b_last && b_first <= a_last ))
}

# Whether an IPv4 network lies inside any of the others (IPv6 ones are skipped).
fleet_prefix_inside_any() {
  local prefix="$1" outer first last outer_first outer_last
  shift
  read -r first last <<<"$(fleet_prefix_bounds "$prefix")"
  for outer in "$@"; do
    [[ -n "$outer" && "$outer" != *:* ]] || continue
    read -r outer_first outer_last <<<"$(fleet_prefix_bounds "$outer")"
    (( outer_first <= first && last <= outer_last )) && return 0
  done
  return 1
}

# The site's BIRD configuration, when it announces prefixes of its own: one
# session per address family to the WAN's upstream, from the WAN address. Both
# edges run it, and only the master holds that address, so only the master's
# session comes up: a session is direct, which it is only on an edge with an
# address in the upstream's network, and it binds to the WAN address, so the
# standby cannot open one through the master's translation either. When the
# master changes, the upstream's session to the old one is reset by the new
# master, which holds the address but not the session, and the new master's
# BIRD connects within seconds. Graceful restart asks the upstream to keep the
# routes meanwhile.
# Each prefix is a blackhole route in BIRD's own table, announced and installed
# nowhere else: what the rack sends out from the prefix is translated by the
# edge, so the replies come back as the translation's, and anything else the
# upstream delivers to it is dropped by tuist_rack_wan. Of what the upstream
# sends, the default route is kept and nothing goes into the node's routes:
# the node's default through the WAN is keepalived's.
# A site's own blocks inside the shared aggregate (`site_prefixes`) are
# announced beside it tagged `site_prefix_community`, so the upstream routes
# them to this site while the rest of the internet sees only the aggregate,
# from every site that is up.
fleet_edge_bgp() {
  local site_file="$1" address gateway address6 gateway6 asn peer_asn community prefix family
  local -a prefixes site_prefixes
  fleet_edge_check "$site_file" || return 1
  IFS=$'\x1f' read -r address gateway address6 gateway6 asn peer_asn community < <(jq -r '.management.edge.wan as $w | [
      $w.address, $w.gateway, ($w.address6 // ""), ($w.gateway6 // ""), $w.bgp.asn, $w.bgp.peer_asn, ($w.bgp.site_prefix_community // "")
    ] | map(tostring) | join("\u001f")' "$site_file")
  mapfile -t prefixes < <(jq -r '.management.edge.wan.bgp.prefixes[]' "$site_file")
  mapfile -t site_prefixes < <(jq -r '.management.edge.wan.bgp.site_prefixes // [] | .[]' "$site_file")
  cat <<CONF
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
log stderr all;
router id ${address%/*};

protocol device {
}
CONF
  for family in 4 6; do
    local routes="" peer local_address export="    export where proto = \"originate$family\";"
    for prefix in "${prefixes[@]}"; do
      if { [ "$family" = 6 ] && [[ "$prefix" == *:* ]]; } || { [ "$family" = 4 ] && [[ "$prefix" != *:* ]]; }; then
        routes+="  route $prefix blackhole;"$'\n'
      fi
    done
    [ -n "$routes" ] || continue
    if [ "$family" = 4 ] && [ "${#site_prefixes[@]}" -gt 0 ]; then
      for prefix in "${site_prefixes[@]}"; do routes+="  route $prefix blackhole;"$'\n'; done
      local set
      set="$(IFS=,; echo "${site_prefixes[*]}")"
      export="    export filter {
      if proto != \"originate4\" then reject;
      if net ~ [ ${set//,/, } ] then bgp_community.add((${community%:*}, ${community#*:}));
      accept;
    };"
    fi
    if [ "$family" = 4 ]; then
      peer="$gateway" local_address="${address%/*}"
    else
      peer="$gateway6" local_address="${address6%/*}"
    fi
    cat <<CONF

protocol static originate$family {
  ipv$family;
${routes}}

protocol bgp upstream$family {
  local $local_address as $asn;
  neighbor $peer as $peer_asn;
  direct;
  connect retry time 5;
  graceful restart on;
  ipv$family {
    import filter {
      if net.len = 0 then accept;
      reject;
    };
    import limit 10 action block;
${export}
  };
}
CONF
  done
  fleet_edge_bgp_inter_site "$site_file" "$asn"
}

# The link to the other site, appended to bird.conf: an iBGP session between
# the two masters' floating addresses on it, so only the masters have one and
# it moves with keepalived, like the upstream's. BFD takes it down within half
# a second of the link going dark. Each side announces its machines segment
# and its WAN address, accepts exactly the other's two, and those are the only
# routes BIRD puts into the node's table. Gone with the session, the WAN
# address falls back to the default route, the internet, and the machines
# segment to the unreachable route mgmt-path.sh holds under it, so the
# machines segments never reach each other over the internet.
fleet_edge_bgp_inter_site() {
  local site_file="$1" asn="$2" link
  link="$(fleet_edge_inter_site "$site_file")"
  [ -n "$link" ] || return 0
  local address peer_address peer_machines peer_wan machines wan
  IFS=$'\x1f' read -r _ _ address peer_address peer_machines peer_wan machines wan _ <<<"$link"
  cat <<CONF

protocol bfd link_bfd {
  interface "sites0" {
    min rx interval 100 ms;
    min tx interval 100 ms;
    multiplier 5;
  };
}

protocol static link_originate4 {
  ipv4;
  route $machines blackhole;
  route $wan/32 blackhole;
}

protocol bgp link4 {
  local $address as $asn;
  neighbor $peer_address as $asn;
  direct;
  bfd on;
  connect retry time 5;
  error wait time 1, 10;
  ipv4 {
    import filter {
      if net ~ [ $peer_machines, $peer_wan/32 ] then accept;
      reject;
    };
    import limit 10 action block;
    export where proto = "link_originate4";
    next hop self;
  };
}

protocol kernel {
  ipv4 {
    import none;
    export where proto = "link4";
  };
}
CONF
}

# The power devices the tailnet reaches through the edge, one management
# address per line: each installed power node with a management address whose
# management link is on a switch behind the edge.
fleet_edge_power() {
  fleet_edge_power_devices "$1" | cut -d'|' -f3
}

# The same devices, one per line, separated by "|": name, the MAC of its
# management card (empty until someone has read it off the unit) and its
# management address.
fleet_edge_power_devices() {
  local site_file="$1"
  jq -r '
    (.management.vlan as $v | any(.vlans[]?; .id == $v and .carried_by == "edges")) as $on_uplinks |
    [.devices[]? | select(.behind_edge or $on_uplinks) | .name] as $behind |
    .nodes[]? | select(.role == "power" and .status == "installed" and (.mgmt_address // "") != "") |
    select(any(.links[]?; .purpose == "management" and (.switch as $s | $behind | index($s)))) |
    [.name, (.mac // ""), .mgmt_address] | join("|")
  ' "$site_file"
}

fleet_edge_check_power() {
  local site_file="$1" prefix name mac address bad=""
  prefix="$(jq -r '.management.prefix' "$site_file")"
  while IFS='|' read -r name mac address; do
    [ -n "$name" ] || continue
    if ! fleet_is_ipv4 "$address" || ! fleet_in_network "$address" "$prefix"; then
      bad="${bad:+$bad$'\n'}power device address $address is not in the management prefix $prefix"
    fi
    if [ -n "$mac" ] && ! [[ "$mac" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]]; then
      bad="${bad:+$bad$'\n'}$name's mac '$mac' is not a MAC in lower case"
    fi
  done < <(fleet_edge_power_devices "$site_file")
  if [ -n "$bad" ]; then
    echo "error: the power devices behind the edge are wrong:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

fleet_is_ipv4() { [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] && (( BASH_REMATCH[1] < 256 && BASH_REMATCH[2] < 256 && BASH_REMATCH[3] < 256 && BASH_REMATCH[4] < 256 )); }

# Whether an address is inside a prefix: 10.10.0.101 is in 10.10.0.1/24.
fleet_in_network() { [ "$(fleet_network "$1/${2#*/}")" = "$(fleet_network "$2")" ]; }

# The machines on the site's machines segment, one per line, fields split by
# the unit separator so an empty one keeps its place: node, the MAC of its data
# link, its address, and what declares it. A Mac mini is its RackHost
# (rackFleet.hosts, by the node's rack_host) and a rack Linux node its
# RackLinuxHost (rackLinuxFleet.hosts, by hostname), and the address is theirs.
# A machine is a node whose role is on the segment; one still planned is left
# out until it is racked.
fleet_edge_machines() {
  local site_file="$1" values="${2:-}" addresses
  [ -n "$values" ] || values="$(fleet_rack_values "$site_file")" || return 1
  # Both inventories' addresses, from one read of the values file.
  addresses="$(yq -o=json '{
      "hosts": ([.rackFleet.hosts[]? | {"key": .name, "value": (.address // "")}] | from_entries),
      "linux": ([.rackLinuxFleet.hosts[]? | {"key": .hostname, "value": (.address // "")}] | from_entries)
    }' "$values" 2>/dev/null)" || addresses=''
  [ -n "$addresses" ] || addresses='{"hosts": {}, "linux": {}}'
  jq -r --argjson addresses "$addresses" '
    $addresses.hosts as $hosts | $addresses.linux as $linux |
    ([(.node_roles // {}) | to_entries[] | select(.value.segment == "machines") | .key]) as $roles |
    .nodes[]? | select((.role as $r | $roles | index($r)) and .status != "planned") |
    [.name, ([.links[] | select(.purpose == "data") | .mac // empty] | first // ""),
     (if .rack_host != null then ($hosts[.rack_host] // "") else ($linux[.name] // "") end),
     (if .rack_host != null then "RackHost" elif (.name as $n | $linux | has($n)) then "RackLinuxHost" else "" end)] | join("\u001f")
  ' "$site_file"
}

# The segment the site's runners sit on, behind the edges. Each edge has an
# address of its own on it, and the master also holds the gateway. Every
# machine on it has a RackHost, a MAC to reserve its address against, and an
# address inside the segment that no edge uses.
fleet_edge_check_machines() {
  local site_file="$1" values="${2:-}" vlan gateway dns bad="" node address mac
  [ -n "$values" ] || values="$(fleet_rack_values "$site_file")" || return 1
  IFS=$'\x1f' read -r vlan gateway dns < <(jq -r '.management.edge.machines as $m | [
      ($m.vlan // ""), ($m.gateway // ""), ([$m.dns[]? | tostring] | join(" "))
    ] | map(tostring) | join("\u001f")' "$site_file")
  [ -n "$vlan" ] || return 0
  if ! [[ "$gateway" =~ ^[0-9.]+/([0-9]|[12][0-9]|3[0-2])$ ]] || ! fleet_is_ipv4 "${gateway%/*}"; then
    echo "error: management.edge.machines.gateway '$gateway' is not an address with its prefix length" >&2
    return 1
  fi
  local -a used=("${gateway%/*}")
  bad="$(jq -r '
    ([(.node_roles // {}) | to_entries[] | select(.value.segment == "machines") | .key]) as $roles |
    ([.nodes[]? | select(.role == "edge") | .name] | sort) as $edges |
    ([.management.edge.machines.members[]?.node] | sort) as $members |
    (if $members != $edges
     then "management.edge.machines.members are \($members | join(", ")), but the site'"'"'s edges are \($edges | join(", "))" else empty end),
    (.nodes[]? | select(.rack_host == null and .status != "planned" and (.role as $r | $roles | index($r)) and (.name as $n | $linux | any(. == $n) | not)) |
      "\(.name) is on the machines segment and is neither a RackHost nor a RackLinuxHost")
  ' --argjson linux "$(yq -o=json '[.rackLinuxFleet.hosts[]?.hostname]' "$values" 2>/dev/null || echo '[]')" "$site_file")"
  while IFS=$'\t' read -r node address; do
    [ -n "$node" ] || continue
    if ! fleet_is_ipv4 "$address" || ! fleet_in_network "$address" "$gateway"; then
      bad="${bad:+$bad$'\n'}$node's machines address $address is not in $gateway"
    elif [[ " ${used[*]} " == *" $address "* ]]; then
      bad="${bad:+$bad$'\n'}$node's machines address $address is already the gateway's or another edge's"
    fi
    used+=("$address")
  done < <(jq -r '.management.edge.machines.members[]? | "\(.node)\t\(.address)"' "$site_file")
  for address in $dns; do
    fleet_is_ipv4 "$address" || bad="${bad:+$bad$'\n'}machines DNS server $address is not an address"
  done
  local -a macs=()
  while IFS=$'\x1f' read -r node mac address kind; do
    [ -n "$node" ] || continue
    [ -n "$kind" ] || continue
    if ! [[ "$mac" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]]; then
      bad="${bad:+$bad$'\n'}$node has no MAC on its data link, in lower case, to reserve its address against"
    fi
    if [ -z "$address" ]; then
      bad="${bad:+$bad$'\n'}$node's $kind has no address in $(basename "$values")"
    elif ! fleet_is_ipv4 "$address" || ! fleet_in_network "$address" "$gateway"; then
      bad="${bad:+$bad$'\n'}$node's address $address is not in the machines segment $gateway"
    elif [[ " ${used[*]} " == *" $address "* ]]; then
      bad="${bad:+$bad$'\n'}$node's address $address is already the gateway's, an edge's or another machine's"
    fi
    [[ " ${macs[*]} " == *" $mac "* ]] && bad="${bad:+$bad$'\n'}$node shares its MAC with another machine"
    used+=("$address")
    macs+=("$mac")
  done < <(fleet_edge_machines "$site_file" "$values")
  if [ -n "$bad" ]; then
    echo "error: the machines segment is wrong:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

# What the minis reach beside the edges: the rack's cache gateways
# (rackFleet.vmCacheGatewayCIDRs, which their VMs may reach) and its VM image
# caches (rackFleet.imageCache.nodes, which their hosts pull from). Both lists
# are one for every rack host, so each entry has to be a storage node of a
# rack site (this one or one of rackFleet.sites) that is in the rack, at the
# address its RackLinuxHost reserves, or the minis would be pointed at an
# address nothing answers on. An image cache may instead be at its node's
# tailnet address (100.64.0.0/10), which every site's hosts reach before the
# sites' segments are routed to each other; the repo does not record that
# address, so only its range is checked.
fleet_edge_check_rack_caches() {
  local site_file="$1" values="${2:-}" storage linux bad="" node address cidr other_site other
  [ -n "$values" ] || values="$(fleet_rack_values "$site_file")" || return 1
  [ -f "$values" ] || return 0
  # The caches are rackFleet's, which the site it names checks: another
  # site's run would check the same lists again.
  [ "$(yq -r '.rackFleet.site // ""' "$values" 2>/dev/null)" = "$(jq -r '.site' "$site_file")" ] || return 0
  storage="$(jq -c '[.nodes[]? | select(.role == "storage" and .status != "planned") | .name]' "$site_file")"
  for other_site in $(yq -r '.rackFleet.sites // {} | keys | .[]' "$values" 2>/dev/null); do
    for other in "$FLEET_ROOT"/sites/*.json; do
      [ "$(jq -r '.site' "$other")" = "$other_site" ] || continue
      storage="$(jq -c --argjson a "$storage" '$a + [.nodes[]? | select(.role == "storage" and .status != "planned") | .name] | unique' "$other")"
    done
  done
  linux="$(yq -o=json '[.rackLinuxFleet.hosts[]? | {"key": .hostname, "value": (.address // "")}] | from_entries' "$values" 2>/dev/null)" || linux=''
  [ -n "$linux" ] || linux='{}'
  while IFS=$'\t' read -r node address; do
    [ -n "$node" ] || continue
    if [ "$(jq -r --arg n "$node" 'index($n) != null' <<<"$storage")" != true ]; then
      bad="${bad:+$bad$'\n'}the image cache on $node is not on a storage node of a rack site that is in the rack"
    elif [[ "$address" =~ ^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]+\.[0-9]+$ ]]; then
      :
    elif [ "$(jq -r --arg n "$node" '.[$n] // ""' <<<"$linux")" != "$address" ]; then
      bad="${bad:+$bad$'\n'}the image cache on $node is at $address, but its RackLinuxHost is at $(jq -r --arg n "$node" '.[$n] // "no address"' <<<"$linux")"
    fi
  done < <(yq -r '.rackFleet.imageCache.nodes[]? | [.name, (.address // "")] | @tsv' "$values" 2>/dev/null)
  for cidr in $(yq -r '.rackFleet.vmCacheGatewayCIDRs[]?' "$values" 2>/dev/null); do
    if [ "${cidr#*/}" != 32 ] || [ -z "$(jq -r --argjson storage "$storage" --arg a "${cidr%/*}" 'to_entries[] | select(.value == $a and (.key as $k | $storage | index($k) != null)) | .key' <<<"$linux")" ]; then
      bad="${bad:+$bad$'\n'}cache gateway $cidr is not the address of a storage node of a rack site that is in the rack"
    fi
  done
  if [ -n "$bad" ]; then
    echo "error: the rack's caches are wrong:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

# The edges share the site's floating addresses through keepalived, which
# talks to its peers on a VLAN of its own. Every edge node is a member, each
# with an address in the VRRP prefix and at least one data link to carry it; a
# VLAN the floating networks name has to be one the switches carry to the
# edges.
fleet_edge_check_vrrp() {
  local site_file="$1" bad prefix vlan
  IFS=$'\x1f' read -r prefix vlan < <(jq -r '[(.management.edge.vrrp.prefix // ""), (.management.edge.vrrp.vlan // "")] | map(tostring) | join("\u001f")' "$site_file")
  if [ -z "$prefix" ] || [ -z "$vlan" ]; then
    echo "error: management.edge.vrrp needs a vlan and a prefix: the edges share their addresses through it" >&2
    return 1
  fi
  bad="$(jq -r --slurpfile hardware "$FLEET_NODE_MODELS" '
    $hardware[0] as $hw |
    .management.edge as $e |
    ([.vlans[]? | select(.carried_by == "edges") | .id]) as $edge_vlans |
    ([.nodes[]? | select(.role == "edge") | .name] | sort) as $edges |
    ([$e.vrrp.members[]?.node] | sort) as $members |
    (.vlans[]? | select(.carried_by != null and .carried_by != "edges") |
      "VLAN \(.id) is carried_by \(.carried_by), which is not a thing the switches know"),
    (if ($edge_vlans | index($e.vrrp.vlan)) == null
     then "management.edge.vrrp.vlan \($e.vrrp.vlan) is not a VLAN carried_by the edges" else empty end),
    (if $members != $edges
     then "management.edge.vrrp.members are \($members | join(", ")), but the site'"'"'s edges are \($edges | join(", "))" else empty end),
    (if ($members | unique | length) != ($members | length) then "an edge is a VRRP member twice" else empty end),
    (if ([$e.vrrp.members[]?.address] | unique | length) != ([$e.vrrp.members[]?.address] | length)
     then "two edges share a VRRP address" else empty end),
    ($e.vrrp.members[]? as $m | .nodes[]? | select(.name == $m.node) | . as $n |
      if ([.links[] | select(.purpose == "data")] | length) == 0 then "\(.name) has no data link to carry VRRP"
      elif ([.links[] | select(.purpose == "data") | $hw[$n.hardware // ""].interfaces[.nic].os_name // empty] | length) == 0
      then "\(.name): its hardware names no interface for its data links" else empty end),
    (($e.machines // {}), ($e.wan // {}) | select(.vlan != null) |
      .vlan as $v | if ($edge_vlans | index($v)) == null then "VLAN \($v) floats an edge address but is not carried_by the edges" else empty end),
    (if ($e.machines.gateway // null) != null and ($e.machines.vlan // null) == null
     then "management.edge.machines has a gateway but no vlan" else empty end),
    (if ($e.wan.address // null) != null and ($e.wan.vlan // null) == null
     then "management.edge.wan has an address but no vlan" else empty end)
  ' "$site_file")"
  local node address
  while IFS=$'\t' read -r node address; do
    [ -n "$node" ] || continue
    if ! [[ "$node" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
      bad="${bad:+$bad$'\n'}VRRP member '$node' is not a node name"
      continue
    fi
    if ! [[ "$address" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || [ "$(fleet_network "$address/${prefix#*/}")" != "$(fleet_network "$prefix")" ]; then
      bad="${bad:+$bad$'\n'}$node's VRRP address $address is not in $prefix"
    fi
  done < <(jq -r '.management.edge.vrrp.members[]? | "\(.node)\t\(.address)"' "$site_file")
  if [ -n "$bad" ]; then
    echo "error: the edges' shared addresses are wrong:" >&2
    printf '  %s\n' "$bad" >&2
    return 1
  fi
}

# The site's edges in order of preference, one per line: node, VRRP address,
# priority, and the OS names of the interfaces its data links leave from.
fleet_edge_members() {
  local site_file="$1"
  jq -r --slurpfile hardware "$FLEET_NODE_MODELS" '
    $hardware[0] as $hw |
    . as $site |
    .management.edge.vrrp.members | to_entries[] |
    .key as $i | .value as $m |
    ($site.nodes[] | select(.name == $m.node)) as $n |
    [$m.node, $m.address, (150 - 50 * $i | tostring),
     ([$n.links[] | select(.purpose == "data") | $hw[$n.hardware].interfaces[.nic].os_name] | join(" "))] | join("\t")
  ' "$site_file"
}

# The management path, as a POSIX sh script run at pod start and again every
# few minutes. Idempotent: each nft table is replaced whole in one transaction,
# so re-running it keeps the connections it translated.
fleet_edge_path() {
  local site_file="$1" interface edge_address prefix length provisioning sources netboot
  local vrrp_prefix vrrp_vlan machines_vlan machines_gateway wan_vlan
  local -a switches known members
  fleet_edge_check "$site_file" || return 1
  IFS=$'\x1f' read -r interface edge_address prefix provisioning netboot vrrp_prefix vrrp_vlan machines_vlan machines_gateway wan_vlan < <(jq -r '.management as $m | [
      $m.edge.interface, $m.edge.address, $m.prefix, ($m.edge.provisioning // ""), ($m.edge.netboot // false),
      $m.edge.vrrp.prefix, $m.edge.vrrp.vlan,
      ($m.edge.machines.vlan // ""), ($m.edge.machines.gateway // ""), ($m.edge.wan.vlan // "")
    ] | map(tostring) | join("\u001f")' "$site_file")
  length="$(fleet_prefix_length "$prefix")"
  mapfile -t switches < <(jq -r '.devices[] | .mgmt_address' "$site_file")
  mapfile -t known < <(jq -r '.devices[] | select(.behind_edge and .mac) | .mac' "$site_file")
  # The provisioning segment is where a factory switch gets its first address,
  # with the edge node as its gateway, so it is translated too.
  sources="$(IFS=,; echo "${switches[*]}")${provisioning:+,$(fleet_network "$provisioning")}"

  cat <<SCRIPT
#!/bin/sh
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
set -e
if ip route show default | awk '{for (i = 1; i < NF; i++) if (\$i == "dev") print \$(i + 1)}' | grep -qx '$interface'; then
  echo "$interface carries this node's default route; the switches' port is a different one" >&2
  exit 1
fi
if [ "\$(cat /proc/sys/net/ipv4/ip_forward)" != 1 ]; then
  echo "net.ipv4.ip_forward is off; the node's converge turns it on" >&2
  exit 1
fi
SCRIPT
  # On a site with no management switch the management VLAN rides the
  # uplinks, and mgmt0 is built below with the other edge VLANs.
  local on_uplinks=""
  fleet_edge_management_on_uplinks "$site_file" && on_uplinks=1
  [ -n "$on_uplinks" ] || echo "ip link set $interface up"
  # This node's own end of VRRP. Each edge VLAN rides an active-backup bond
  # over one VLAN interface per uplink, so it survives losing either ToR, and
  # the edges never both believe the other is gone while both are up.
  # The uplinks' rings are 4096 descriptors rather than i40e's 512, which
  # overflow on the WAN's line-rate bursts and drop packets the NIC counts as
  # rx_missed_errors. Setting the counts a ring already has changes nothing.
  # A NIC whose rings hold fewer gets its most (`ring_max` in node_models.json):
  # ethtool refuses a count above it, which would stop this script.
  local node address uplink_names vrrp_length machines peer member link link_address
  local link_vlan link_prefix link_peer_machines link_peer_wan link_wan link_storage
  vrrp_length="$(fleet_prefix_length "$vrrp_prefix")"
  link="$(fleet_edge_inter_site "$site_file")"
  [ -n "$link" ] && IFS=$'\x1f' read -r link_vlan link_prefix _ _ link_peer_machines link_peer_wan _ link_wan link_storage <<<"$link"
  mapfile -t members < <(fleet_edge_members "$site_file")
  local limited ring=""
  limited="$(jq -r --slurpfile hw "$FLEET_NODE_MODELS" '[.nodes[]? | select(.role == "edge") | . as $n | .links[] |
    select(.purpose == "data") | $hw[0][$n.hardware // ""].interfaces[.nic].ring_max // empty] | length' "$site_file")"
  cat <<'SCRIPT'
case "${NODE_NAME:?the pod passes the name of the node it runs on}" in
SCRIPT
  for member in "${members[@]}"; do
    IFS=$'\t' read -r node address _ uplink_names <<<"$member"
    machines=""
    if [ -n "$machines_vlan" ]; then
      machines=" machines_address=$(jq -r --arg n "$node" '.management.edge.machines.members[] | select(.node == $n) | .address' "$site_file")/${machines_gateway#*/}"
    fi
    peer=""
    if [ -n "$wan_vlan" ]; then
      peer=" peer_address=$(printf '%s\n' "${members[@]}" | awk -F'\t' -v n="$node" '$1 != n {print $2; exit}')"
    fi
    if (( limited > 0 )); then
      ring=" ring=$(jq -r --slurpfile hw "$FLEET_NODE_MODELS" --arg n "$node" '.nodes[] | select(.name == $n) | . as $n |
        [4096, (.links[] | select(.purpose == "data") | $hw[0][$n.hardware // ""].interfaces[.nic].ring_max // empty)] | min' "$site_file")"
    fi
    link_address=""
    if [ -n "$link" ]; then
      link_address=" link_address=$(jq -r --arg n "$node" '.management.edge.inter_site.members[] | select(.node == $n) | .address' "$site_file")/$(fleet_prefix_length "$link_prefix")"
    fi
    printf '  %s) vrrp_address=%s%s%s%s%s uplinks="%s" ;;\n' "$node" "$address/$vrrp_length" "$machines" "$link_address" "$peer" "$ring" "$uplink_names"
  done
  cat <<'SCRIPT'
  *) echo "$NODE_NAME is not one of the site's edges" >&2; exit 1 ;;
esac
SCRIPT
  if (( limited > 0 )); then
    cat <<'SCRIPT'
for uplink in $uplinks; do
  ethtool -G "$uplink" rx "$ring" tx "$ring"
done
SCRIPT
  else
    cat <<'SCRIPT'
for uplink in $uplinks; do
  ethtool -G "$uplink" rx 4096 tx 4096
done
SCRIPT
  fi
  # The storage nodes' WireGuard between the sites is one UDP flow per pair
  # of nodes, so RSS hands all of it to one receive queue and one core, and
  # the kernel forwards it a packet at a time. ber1-edge-a's core 12 (an
  # efficiency core) sat at 98% softirq while 8 TCP streams between
  # alder-store-a and larch-store-a reached 2.3 Gbit/s (2026-12-19). UDP GRO
  # for forwarded traffic batches that flow's packets through routing, NAT
  # and the firewall, and the NIC segments them again on the way out. It is a
  # software feature, so every NIC has it.
  cat <<'SCRIPT'
for uplink in $uplinks; do
  ethtool -K "$uplink" rx-udp-gro-forwarding on rx-gro-list off
done
edge_vlan_bond() {
  bond=$1 vlan=$2 i=0
  ip link show "$bond" >/dev/null 2>&1 || ip link add "$bond" type bond mode active-backup miimon 100
  for uplink in $uplinks; do
    i=$((i + 1))
    member="$bond-$i"
    ip link set "$uplink" up
    ip link show "$member" >/dev/null 2>&1 || ip link add link "$uplink" name "$member" type vlan id "$vlan"
    if [ ! -e "/sys/class/net/$member/master" ]; then
      ip link set "$member" down
      ip link set "$member" master "$bond"
    fi
  done
  ip link set "$bond" up
}
SCRIPT
  echo "edge_vlan_bond vrrp0 $vrrp_vlan"
  [ -n "$on_uplinks" ] && echo "edge_vlan_bond $interface $(jq -r '.management.vlan' "$site_file")"
  cat <<'SCRIPT'
ip addr replace "$vrrp_address" dev vrrp0
SCRIPT
  # An edge's own address on the machines segment is the source of every
  # tailnet connection it routes to a machine: it is the first address there
  # whose prefix holds the machine's, so either edge can route to the machines
  # whichever of them is master. The gateway beside it is keepalived's, a /32,
  # so giving the gateway up never takes this address with it.
  if [ -n "$machines_vlan" ]; then
    echo "edge_vlan_bond machines0 $machines_vlan"
    # shellcheck disable=SC2016  # expanded by the rendered script, per edge
    echo 'ip addr replace "$machines_address" dev machines0'
  fi
  # The link to the other site: this edge's own address on it, and under the
  # route BIRD learns from the far master (fleet_edge_bgp_inter_site), an
  # unreachable one for the far site's machines segment, so that segment is
  # reached over the link or not at all, never translated onto the WAN.
  if [ -n "$link" ]; then
    echo "edge_vlan_bond sites0 $link_vlan"
    # shellcheck disable=SC2016  # expanded by the rendered script, per edge
    echo 'ip addr replace "$link_address" dev sites0'
    echo "ip route replace unreachable $link_peer_machines metric 4000 proto static"
  fi
  if [ -n "$wan_vlan" ]; then
    echo "edge_vlan_bond wan0 $wan_vlan"
    # What the edge's install took on its own while no pod ran here (its
    # first-boot WAN, rackinstall.EdgeFirstWANPath), given up before keepalived
    # starts, so the WAN is keepalived's alone from here on: an address on
    # wan0, or a macvlan of an uplink, which goes with its address.
    local first_wan_address first_wan_gateway
    IFS=$'\x1f' read -r first_wan_address first_wan_gateway < <(jq -r '.management.edge.wan |
      [(.address // ""), (.gateway // "")] | join("\u001f")' "$site_file")
    if [ -n "$first_wan_address" ]; then
      cat <<SCRIPT
if [ -s /run/rack-edge/first-wan ]; then
  read -r first_wan </run/rack-edge/first-wan
  case "\$first_wan" in
    wan0) ip route del default via $first_wan_gateway dev wan0 metric 50 2>/dev/null || true
      ip addr del $first_wan_address dev wan0 2>/dev/null || true ;;
    *) ip link del "\$first_wan" 2>/dev/null || true ;;
  esac
  rm -f /run/rack-edge/first-wan
fi
SCRIPT
    fi
    # The WAN address and the default route through it are keepalived's, on
    # the master. Every edge also routes out through the other one, at a
    # higher metric: that is the standby's only way out, and the master's
    # while keepalived is giving the WAN up. Nothing here comes from DHCP, so
    # the edges' uplinks carry no address on the management VLAN, and the
    # switches on it are reached through whichever uplink has link (the node
    # skips a nexthop whose link is down). The master answers them for the
    # edge address, which is the switches' gateway. The route is the one a
    # freshly installed edge's netplan gives it (fleet_edge_install), protocol
    # included: with another protocol, networkd would add its own beside it
    # whenever it restarts.
    # shellcheck disable=SC2016  # expanded by the rendered script, per edge
    echo 'ip route replace default via "$peer_address" dev vrrp0 metric 200 proto static'
    # shellcheck disable=SC2016  # expanded by the rendered script, per edge
    echo 'nexthops=""; for uplink in $uplinks; do nexthops="$nexthops nexthop dev $uplink"; done'
    # Not a PicOS ToR: its management port is out of band, cabled to an edge.
    jq -r --slurpfile models "$FLEET_MODELS" '.devices[] | select((.behind_edge | not) and ($models[0][.model].os // "omada") != "picos") | "ip route replace \(.mgmt_address)/32 $nexthops"' "$site_file"
  fi
  # The floating addresses, and the routes that use them as their source, are
  # keepalived's, on whichever edge holds them. On the switch port they are
  # the only addresses: a port the site moved away from gives them up, or its
  # connected route, kept while the cable is gone, would still claim the
  # provisioning range.
  local owned="\$4 == \"$edge_address/$length\""
  [ -n "$provisioning" ] && owned="$owned || \$4 == \"$provisioning\""
  cat <<SCRIPT
ip -o -4 addr show | awk -v port='$interface' '\$2 != port && ($owned) {print \$2, \$4}' |
  while read -r dev address; do ip addr del "\$address" dev "\$dev"; done
SCRIPT
  # A netbooting installer can take its default route from either of its DHCP
  # leases, the provisioning one through this node or its uplinks' one, so
  # the provisioning range is translated onto the uplinks too.
  local uplinks=""
  if [ "$netboot" = true ]; then
    uplinks="    oifname != { \"tailscale0\", \"$interface\" } ip saddr $(fleet_network "$provisioning") masquerade"
  fi
  # The machines reach the internet through their gateway, translated onto the
  # uplinks the same way. The Mac minis the site's egress names go out from
  # its block of the site's own prefix instead, each mini keeping one address
  # of it, which BGP routes back to the WAN address. Everything else keeps the
  # WAN address: the edges, the switches, and the storage node, which is in
  # the cluster under it.
  if [ -n "$machines_vlan" ]; then
    local egress_prefix egress_sources=""
    local -a egress_nodes
    egress_prefix="$(jq -r '.management.edge.wan.egress.prefix // ""' "$site_file")"
    if [ -n "$egress_prefix" ]; then
      mapfile -t egress_nodes < <(jq -r '.management.edge.wan.egress.nodes // [] | .[]' "$site_file")
      egress_sources="$(fleet_edge_machines "$site_file" |
        awk -F'\037' -v want=" ${egress_nodes[*]} " '$4 == "RackHost" && $3 != "" && (want == "  " || index(want, " " $1 " ")) {print $3}' |
        paste -sd, - | sed 's/,/, /g')"
    fi
    [ -n "$uplinks" ] && uplinks+=$'\n'
    # Over the link, a machine keeps its own address to the far segment, which
    # routes it back the same way, and a storage node takes the WAN address
    # to the far site's, the address that site's edges forward the cluster's
    # ports from (tuist_cluster_forwards), as it does over the internet.
    if [ -n "$link" ] && [ -n "$link_storage" ]; then
      uplinks+="    oifname \"sites0\" ip saddr { $link_storage } ip daddr $link_peer_wan snat ip to $link_wan"$'\n'
    fi
    if [ -n "$egress_sources" ]; then
      uplinks+="    oifname \"wan0\" ip saddr { $egress_sources } snat ip to $(fleet_prefix_range "$egress_prefix") persistent"$'\n'
    fi
    uplinks+="    oifname != { \"tailscale0\", \"machines0\", \"$interface\"${link:+, \"sites0\"} } ip saddr $(fleet_network "$machines_gateway") masquerade"
  fi
  # The standby edge goes out through the master from its address on the
  # edges' link, and the switches and power devices reach their time and
  # firmware servers through it too.
  if [ -n "$wan_vlan" ]; then
    [ -n "$uplinks" ] && uplinks+=$'\n'
    uplinks+="    oifname \"wan0\" ip saddr { $(fleet_network "$vrrp_prefix"), $(fleet_network "$prefix") } masquerade"
    # And over the link to the far site's WAN address, where an untranslated
    # VRRP address would be the far site's own.
    [ -n "$link" ] && uplinks+=$'\n'"    oifname \"sites0\" ip saddr { $(fleet_network "$vrrp_prefix"), $(fleet_network "$prefix") } masquerade"
  fi
  # The tailnet reaches the power devices through the master's switch port,
  # translated to the edge address there: their gateway is not an edge, so a
  # reply to a tailnet address would not come back. Their replies into the
  # tailnet are clamped like the switches'.
  local power_nat="" power_clamp="" power
  power="$(fleet_edge_power "$site_file" | paste -sd, -)"
  if [ -n "$power" ]; then
    power_nat="    iifname \"tailscale0\" oifname \"$interface\" ip daddr { $power } masquerade"
    power_clamp="    oifname \"tailscale0\" ip saddr { $power } tcp flags & (syn | rst) == syn tcp option maxseg size set rt mtu"
  fi
  # A preinstalled installer asks the boot server at the address its image was
  # written with, the env's (rackLinuxFleet.boot.address), before the
  # internet's. At a site whose provisioning address is another one,
  # management.edge.boot_alias names that address, and the edge translates it
  # to its own, where the site's boot server listens.
  local boot_alias boot_dnat=""
  boot_alias="$(jq -r '.management.edge.boot_alias // ""' "$site_file")"
  if [ -n "$boot_alias" ]; then
    boot_dnat="  chain prerouting {
    type nat hook prerouting priority dstnat;
    iifname \"$interface\" ip saddr $(fleet_network "$provisioning") ip daddr $boot_alias dnat to ${provisioning%/*}
  }"
  fi
  # The SG3452's DHCP client (firmware 1.30) sets the broadcast flag and then
  # ignores broadcast replies, so the netdev table addresses each known
  # switch's replies to its MAC, matched on the client hardware address in the
  # reply (36 bytes into the UDP header).
  cat <<SCRIPT
nft -f - <<'NFT'
table ip tuist_mgmt_path
delete table ip tuist_mgmt_path
table ip tuist_mgmt_path {
${boot_dnat:+$boot_dnat
}  chain postrouting {
    type nat hook postrouting priority srcnat;
    oifname "tailscale0" ip saddr { $sources } masquerade
${power_nat:+$power_nat
}${uplinks:+$uplinks
}  }
  chain forward {
    type filter hook forward priority mangle;
    oifname "tailscale0" ip saddr { $sources } tcp flags & (syn | rst) == syn tcp option maxseg size set rt mtu
${power_clamp:+$power_clamp
}  }
}
table netdev tuist_rack_dhcp
delete table netdev tuist_rack_dhcp
table netdev tuist_rack_dhcp {
  chain replies {
    type filter hook egress device "$interface" priority 0;
SCRIPT
  local mac
  for mac in "${known[@]}"; do echo "    udp sport 67 udp dport 68 @th,288,48 0x${mac//:/} ether daddr set $mac"; done
  cat <<'SCRIPT'
  }
}
SCRIPT
  [ -n "$machines_vlan" ] && fleet_edge_machines_filter "$site_file" "$link"
  [ -n "$link" ] && fleet_edge_link_filter "$link"
  [ -n "$wan_vlan" ] && fleet_edge_wan_filter "$site_file"
  echo NFT
}

# What a machine may reach through an edge: the internet, and its own replies.
# A runner executes customer build code, so the management segment, the
# provisioning range, the edges' VRRP link, the switches' port and the tailnet
# are all closed to it, and of the edge itself only DHCP and ping are open. A
# machine on the tailnet reaches it through its own client, not through an
# edge. Over the link to the other site (a second argument, fleet_edge_inter_site),
# a machine reaches the far site's machines segment, whose edges decide what
# of it, and only a storage node reaches the far site's WAN address: that
# leaves translated to this site's WAN address, which the far site's edges
# forward the cluster's ports from.
fleet_edge_machines_filter() {
  local site_file="$1" link="${2:-}" interface closed link_rules="" peer_machines peer_wan storage
  interface="$(jq -r '.management.edge.interface' "$site_file")"
  # Each as its network: nft refuses a prefix with host bits set.
  closed="$(jq -r '.management.prefix, (.management.edge.provisioning // empty), .management.edge.vrrp.prefix, (.management.edge.inter_site | select(. != null and .status != "planned") | .prefix)' "$site_file" |
    while read -r prefix; do fleet_network "$prefix"; done | paste -sd, - | sed 's/,/, /g')"
  if [ -n "$link" ]; then
    IFS=$'\x1f' read -r _ _ _ _ peer_machines peer_wan _ _ storage <<<"$link"
    link_rules="    iifname \"machines0\" oifname \"sites0\" ip daddr $peer_machines accept"$'\n'
    [ -n "$storage" ] && link_rules+="    iifname \"machines0\" oifname \"sites0\" ip saddr { $storage } ip daddr $peer_wan accept"$'\n'
    link_rules+="    iifname \"machines0\" oifname \"sites0\" drop"$'\n'
  fi
  cat <<SCRIPT
table inet tuist_rack_machines
delete table inet tuist_rack_machines
table inet tuist_rack_machines {
  chain forward {
    type filter hook forward priority filter;
    iifname "machines0" ct state established,related accept
    iifname "machines0" oifname { "tailscale0", "vrrp0", "$interface" } drop
    iifname "machines0" ip daddr { $closed } drop
${link_rules}  }
  chain input {
    type filter hook input priority filter;
    iifname "machines0" ct state established,related accept
    iifname "machines0" udp dport 67 accept
    iifname "machines0" icmp type echo-request accept
    iifname "machines0" drop
  }
}
SCRIPT
}

# What the other site may reach over the link (fleet_edge_inter_site): of the
# edge, the BGP session and its BFD from the link's addresses, ping, and
# tailscaled's port; through it, replies, the cluster ports the edge forwards
# itself (tuist_cluster_forwards, from the cluster's nodes only, as on the
# WAN), and this site's storage nodes from the far site's machines segment,
# which is what the far site's runners read their cache from.
fleet_edge_link_filter() {
  local link="$1" link_prefix peer_machines storage forward=""
  IFS=$'\x1f' read -r _ link_prefix _ _ peer_machines _ _ _ storage <<<"$link"
  [ -n "$storage" ] && forward="    iifname \"sites0\" oifname \"machines0\" ip saddr $peer_machines ip daddr { $storage } accept"$'\n'
  cat <<SCRIPT
table inet tuist_rack_sites
delete table inet tuist_rack_sites
table inet tuist_rack_sites {
  chain input {
    type filter hook input priority filter;
    iifname "sites0" ct state established,related accept
    iifname "sites0" meta l4proto { icmp, ipv6-icmp } accept
    iifname "sites0" ip saddr $link_prefix tcp dport 179 accept
    iifname "sites0" ip saddr $link_prefix udp dport 3784 accept
    iifname "sites0" udp dport 41641 accept
    iifname "sites0" drop
  }
  chain forward {
    type filter hook forward priority filter;
    iifname "sites0" ct state established,related accept
    iifname "sites0" ct status dnat accept
${forward}    iifname "sites0" drop
  }
}
SCRIPT
}

# What the internet may reach through the WAN: replies to what the rack
# started, ping and neighbour discovery, and tailscaled's port for direct
# tailnet paths. The edge's SSH, kubelet and boot server are reached over the
# tailnet, never on the public address. The only connections forwarded inwards
# are the ones the edge translated itself: the cluster ports of the site's
# cluster-network hosts, from the cluster's nodes only, which the CAPI
# operator renders into the edge's node configuration (tuist_cluster_forwards).
#
# A BGP segment from the upstream that this edge has no connection for is
# answered with a reset rather than dropped. After a failover the upstream
# still holds the session the other edge had from the same WAN address, and
# its next keepalive reaches this edge. Dropped, the upstream kept that
# session until its hold timer ran out, and this edge's own came up only then
# (larch, 2026-11-20 and 2026-11-21: about three minutes without IPv4 BGP).
# Reset, the upstream closes it at its next keepalive.
fleet_edge_wan_filter() {
  local site_file="$1" gateway gateway6 bgp=""
  IFS=$'\x1f' read -r gateway gateway6 < <(jq -r '.management.edge.wan | select(.bgp != null) |
    [(.gateway // ""), (.gateway6 // "")] | join("\u001f")' "$site_file")
  [ -n "$gateway" ] && bgp+="    iifname \"wan0\" ip saddr $gateway tcp sport 179 reject with tcp reset"$'\n'
  [ -n "$gateway" ] && bgp+="    iifname \"wan0\" ip saddr $gateway tcp dport 179 reject with tcp reset"$'\n'
  [ -n "$gateway6" ] && bgp+="    iifname \"wan0\" ip6 saddr $gateway6 tcp sport 179 reject with tcp reset"$'\n'
  [ -n "$gateway6" ] && bgp+="    iifname \"wan0\" ip6 saddr $gateway6 tcp dport 179 reject with tcp reset"$'\n'
  cat <<SCRIPT
table inet tuist_rack_wan
delete table inet tuist_rack_wan
table inet tuist_rack_wan {
  chain input {
    type filter hook input priority filter;
    iifname "wan0" ct state established,related accept
    iifname "wan0" meta l4proto { icmp, ipv6-icmp } accept
    iifname "wan0" udp dport 41641 accept
${bgp}    iifname "wan0" drop
  }
  chain forward {
    type filter hook forward priority filter;
    iifname "wan0" ct state established,related accept
    iifname "wan0" ct status dnat accept
    iifname "wan0" drop
  }
}
SCRIPT
}

# What runs dnsmasq on the switch port: it starts it only while this node
# holds the edge address there, stops it when keepalived takes the address
# away, and starts it again when dnsmasq exits by itself. A dnsmasq started
# before keepalived gave the node the address served nothing at all once the
# address arrived (ber1-edge-a, 2026-10-10: from the edge's boot until the pod
# restarted an hour later), and an edge's rack-edge starts before keepalived
# holds anything, at every boot and on the standby.
fleet_edge_dhcp_run() {
  local site_file="$1" interface edge_address
  fleet_edge_check "$site_file" || return 1
  IFS=$'\x1f' read -r interface edge_address < <(jq -r '[.management.edge.interface, .management.edge.address] | map(tostring) | join("\u001f")' "$site_file")
  cat <<SCRIPT
#!/bin/sh
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
holds() { ip -4 -o addr show dev $interface 2>/dev/null | grep -qF ' $edge_address/'; }
pid=""
trap '[ -n "\$pid" ] && kill "\$pid" 2>/dev/null; exit 0' TERM INT
while :; do
  until holds; do sleep 2; done
  dnsmasq --no-daemon --conf-file=/etc/rack-edge/dnsmasq.conf &
  pid=\$!
  while holds && kill -0 "\$pid" 2>/dev/null; do sleep 2; done
  kill "\$pid" 2>/dev/null || true
  wait "\$pid" 2>/dev/null || true
  pid=""
done
SCRIPT
}

# The edges' connection tracking, mirrored to the other edge by conntrackd, so
# a failover keeps the connections the old master translated: the new master
# holds the same floating addresses, and with the old master's entries
# committed into its kernel it maps their replies the same way. Without it,
# every NAT'd connection through the rack breaks at each failover, which a
# deploy of the edges causes twice. The two edges sync over the VRRP link,
# unicast between their own VRRP addresses, in FTFW mode (acknowledged and
# resent). Flows on the VRRP link itself and loopback are not synced.
fleet_edge_conntrackd() {
  local site_file="$1" node="$2" self address peer line member member_address
  local -a members
  fleet_edge_check "$site_file" || return 1
  mapfile -t members < <(fleet_edge_members "$site_file")
  self="$(printf '%s\n' "${members[@]}" | awk -F'\t' -v n="$node" '$1 == n')"
  if [ -z "$self" ]; then
    echo "error: $node is not one of $(basename "$site_file")'s edges" >&2
    return 1
  fi
  IFS=$'\t' read -r _ address _ <<<"$self"
  for line in "${members[@]}"; do
    IFS=$'\t' read -r member member_address _ <<<"$line"
    [ "$member" = "$node" ] || peer="$member_address"
  done
  if [ -z "$peer" ]; then
    echo "error: $(basename "$site_file") has no other edge for $node to sync with" >&2
    return 1
  fi
  cat <<CONF
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
Sync {
  Mode FTFW {
    DisableExternalCache Off
  }
  UDP {
    IPv4_address $address
    IPv4_Destination_Address $peer
    Port 3780
    Interface vrrp0
    SndSocketBuffer 1249280
    RcvSocketBuffer 1249280
    Checksum on
  }
}
General {
  HashSize 32768
  HashLimit 131072
  LogFile off
  Syslog off
  LockFile /run/conntrackd/lock
  UNIX {
    Path /run/conntrackd/ctl
  }
  NetlinkBufferSize 2097152
  NetlinkBufferSizeMaxGrowth 8388608
  Filter From Userspace {
    Protocol Accept {
      TCP
      UDP
    }
    Address Ignore {
      IPv4_address 127.0.0.1
      IPv4_address $(jq -r '.management.edge.vrrp.prefix' "$site_file")
    }
  }
}
CONF
}

# conntrackd beside keepalived, as dhcp.sh is: it follows whether this edge
# holds the edge address, which moves with every floating address. Becoming
# master, it commits what the other edge synced into the kernel before
# anything else, then resyncs its own cache from the kernel and sends it all
# to the new backup; becoming backup, it asks the master for its table. It
# polls once a second, so a failover's first second of replies can still miss.
fleet_edge_conntrackd_run() {
  local site_file="$1" interface edge_address
  fleet_edge_check "$site_file" || return 1
  IFS=$'\x1f' read -r interface edge_address < <(jq -r '[.management.edge.interface, .management.edge.address] | map(tostring) | join("\u001f")' "$site_file")
  cat <<SCRIPT
#!/bin/sh
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
conf="/etc/rack-edge/conntrackd-\${NODE_NAME:?the pod passes the name of the node it runs on}.conf"
holds() { ip -4 -o addr show dev $interface 2>/dev/null | grep -qF ' $edge_address/'; }
ctl() { conntrackd -C "\$conf" "\$@" || echo "conntrackd \$* failed" >&2; }
mkdir -p /run/conntrackd
rm -f /run/conntrackd/lock /run/conntrackd/ctl
conntrackd -C "\$conf" &
pid=\$!
trap 'kill "\$pid" 2>/dev/null; wait "\$pid" 2>/dev/null; exit 0' TERM INT
i=0
until [ -S /run/conntrackd/ctl ]; do
  kill -0 "\$pid" 2>/dev/null || { wait "\$pid"; exit 1; }
  i=\$((i + 1)); [ "\$i" -le 30 ] || { echo "conntrackd made no control socket" >&2; kill "\$pid"; exit 1; }
  sleep 1
done
state=""
while kill -0 "\$pid" 2>/dev/null; do
  if holds; then now=master; else now=backup; fi
  if [ "\$now" != "\$state" ]; then
    if [ "\$now" = master ]; then
      # A fresh conntrackd has nothing of the other edge's to commit.
      [ -n "\$state" ] && { ctl -c; ctl -f internal; ctl -R; }
      ctl -B
    else
      ctl -n
    fi
    echo "conntrackd: \$now"
    state=\$now
  fi
  sleep 1
done
wait "\$pid"
exit 1
SCRIPT
}

# BIRD at a site whose link is live. BFD opens its socket on the link address
# once, when the protocol starts, and never retries: on an edge that starts as
# the backup, which holds no link address, it fails ("bind: Address not
# available") and the session stays down after the edge takes over, while BGP,
# which retries, comes up without it (19 Dec, both a-edges). So this follows
# the link address, as conntrackd.sh follows the edge address, and restarts
# BFD alone each time this edge takes it. BGP over the link can't be up on an
# edge that didn't hold its source address, so the restart drops nothing.
fleet_edge_bgp_run() {
  local site_file="$1" link address
  link="$(fleet_edge_inter_site "$site_file")"
  [ -n "$link" ] || return 0
  IFS=$'\x1f' read -r _ _ address _ <<<"$link"
  cat <<SCRIPT
#!/bin/sh
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
holds() { ip -4 -o addr show dev sites0 2>/dev/null | grep -qF ' $address/'; }
if holds; then state=master; else state=backup; fi
bird -f -c /etc/rack-edge/bird.conf -s /run/bird/bird.ctl &
pid=\$!
trap 'kill "\$pid" 2>/dev/null; wait "\$pid" 2>/dev/null; exit 0' TERM INT
echo "bgp: \$state"
while kill -0 "\$pid" 2>/dev/null; do
  sleep 1
  if holds; then now=master; else now=backup; fi
  [ "\$now" != "\$state" ] || continue
  if [ "\$now" = master ]; then
    birdc -s /run/bird/bird.ctl restart link_bfd >/dev/null || echo "bgp: restarting link_bfd failed" >&2
  fi
  echo "bgp: \$now"
  state=\$now
done
wait "\$pid"
exit 1
SCRIPT
}

# DHCP for the switches behind the edge node, naming the controller in option
# 138: a factory switch told where its controller is shows up there as pending,
# and the rack switch controller adopts it. A known switch gets its site address
# and the edge node as its router; anything else gets the provisioning range.
# The edge address carries the management prefix without its route, so dnsmasq
# sees the management subnet on this port while the node keeps reaching that
# subnet through its uplinks. bind-dynamic rather than bind-interfaces: the
# standby edge holds none of the port's addresses, and with bind-interfaces
# dnsmasq exits with "unknown interface" there (measured on ber1-edge-b).
fleet_edge_dhcp() {
  local site_file="$1" interface edge_address prefix length provisioning provisioning_net controller domain netboot
  local -a known
  fleet_edge_check "$site_file" || return 1
  IFS=$'\x1f' read -r interface edge_address prefix provisioning controller domain netboot < <(jq -r '.management as $m | [
      $m.edge.interface, $m.edge.address, $m.prefix, ($m.edge.provisioning // ""),
      ($m.controller.address // ""), ($m.edge.domain // ""), ($m.edge.netboot // false)
    ] | map(tostring) | join("\u001f")' "$site_file")
  length="$(fleet_prefix_length "$prefix")"
  if [ -n "$domain" ] && ! [[ "$domain" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]; then
    echo "error: management.edge.domain '$domain' is not a domain name" >&2
    return 1
  fi
  mapfile -t known < <(jq -r '.devices[] | select(.behind_edge and .mac) | "\(.mac),\(.mgmt_address),\(.name)"' "$site_file")

  cat <<CONF
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
port=0
interface=$interface
bind-dynamic
no-hosts
no-resolv
dhcp-authoritative
dhcp-leasefile=/var/lib/misc/tuist-rack-dhcp.leases
log-facility=-
log-dhcp
dhcp-range=set:known,$(fleet_network "$edge_address/$length" | cut -d/ -f1),static,$(fleet_prefix_mask "$length"),infinite
dhcp-option=tag:known,option:router,$edge_address
CONF
  local k
  for k in "${known[@]}"; do echo "dhcp-host=$k,infinite"; done
  # A power device behind the edge takes its address against the MAC of its
  # management card, so a factory card, which asks for DHCP, lands there with
  # nobody at it. One whose MAC is not recorded yet gets no reservation.
  local name mac address
  while IFS='|' read -r name mac address; do
    if [ -n "$mac" ]; then echo "dhcp-host=$mac,$address,$name,infinite"; fi
  done < <(fleet_edge_power_devices "$site_file")
  if [ -n "$provisioning" ]; then
    provisioning_net="$(fleet_network "$provisioning")"
    echo "dhcp-range=set:provisioning,${provisioning_net%.*/*}.100,${provisioning_net%.*/*}.150,$(fleet_prefix_mask "${provisioning#*/}"),1h"
    echo "dhcp-option=tag:provisioning,option:router,${provisioning%/*}"
  fi
  [ -n "$controller" ] && echo "dhcp-option=138,$controller"
  # Option 15 for every machine on the segment: AMT activates in admin control
  # mode only when it is a suffix of its provisioning certificate's name.
  [ -n "$domain" ] && echo "dhcp-option=option:domain-name,$domain"
  if [ "$netboot" = true ]; then
    # x86-64 UEFI firmware (client architectures 7 and 9) netboots iPXE from
    # the rack's boot server on the provisioning address, through the shim of
    # iPXE's Secure Boot build, and iPXE, which says so in its user class, the
    # script that asks the server for the host's install; a host with none
    # published gets nothing. The offers carry no vendor class: with PXEClient
    # in it the firmware asks a PXE boot server on port 4011 for the file
    # instead of reading the one the offer names. The file name stays in the
    # packet's file field, not only in option 67, which the firmware asks for:
    # the shim reads the field to find the iPXE named after it.
    echo "dhcp-match=set:netboot,option:client-arch,7"
    echo "dhcp-match=set:netboot,option:client-arch,9"
    echo "dhcp-userclass=set:ipxe,iPXE"
    echo "dhcp-no-override"
    echo "dhcp-boot=tag:netboot,tag:!ipxe,snponly-shim.efi,,${provisioning%/*}"
    echo "dhcp-boot=tag:ipxe,boot.ipxe,,${provisioning%/*}"
  fi
  return 0
}

# DHCP for the machines segment, a dnsmasq of its own beside the switches' one:
# each machine gets its RackHost's address against the MAC of its link, the
# floating gateway as its router, and public resolvers. Both edges answer, since
# each holds an address of its own on the segment, and with reservations and no
# pool the two answers are the same answer. So neither may be authoritative: an
# authoritative server NAKs a request the machine addressed to the other edge
# ("wrong server-ID", measured on ber1-proto-01's first lease), and whichever
# reply lands first decides whether the machine keeps its address or starts
# over. dhcp-authoritative is global, hence a second process, which can share
# port 67 with the first because each serves one interface. A site without the
# segment renders a dnsmasq that serves nothing.
#
# It keeps no lease file. Every lease is a reservation of infinite length, so a
# kept lease only ever records an address against a MAC the site no longer
# reserves it for, and dnsmasq then refuses the address to the MAC that now
# has it ("not using configured address ... because it is leased to"): a mini
# replaced on its predecessor's address would get none. Measured on 2026-10-05
# when ber1-runner-b01 took the retired M1's address. In memory, the leases go
# with the pod, which every change to the reservations restarts.
fleet_edge_machines_dhcp() {
  local site_file="$1" vlan gateway dns node mac address
  fleet_edge_check "$site_file" || return 1
  IFS=$'\x1f' read -r vlan gateway dns < <(jq -r '.management.edge.machines as $m | [
      ($m.vlan // ""), $m.gateway, ([$m.dns[]?] | join(","))
    ] | map(tostring) | join("\u001f")' "$site_file")
  cat <<CONF
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
port=0
no-hosts
no-resolv
log-facility=-
log-dhcp
CONF
  [ -n "$vlan" ] || return 0
  cat <<CONF
interface=machines0
bind-dynamic
leasefile-ro
dhcp-range=set:machines,$(fleet_network "$gateway" | cut -d/ -f1),static,$(fleet_prefix_mask "${gateway#*/}"),infinite
dhcp-option=tag:machines,option:router,${gateway%/*}
CONF
  [ -n "$dns" ] && echo "dhcp-option=tag:machines,option:dns-server,$dns"
  while IFS=$'\x1f' read -r node mac address _kind; do
    [ -n "$node" ] && echo "dhcp-host=$mac,$address,$node,infinite"
  done < <(fleet_edge_machines "$site_file")
  return 0
}

# keepalived's configuration for one edge node. The edges run one VRRP
# instance, unicast between their addresses on the VRRP bond, and whichever is
# master holds every floating address: the switches' gateway and the
# provisioning address on the switch port, and the machines' gateway, the WAN
# addresses and the default routes through them once the site has them. The
# standby holds none, so it has no WAN address until it takes over. The first
# member is preferred and takes the addresses back a minute after it returns.
# An edge whose switch port or WAN bond has no link never becomes master. An
# advert counts only when it comes from the other edge's address and carries
# the site's password, which the rack-edge chart generates and mounts; only the
# edges are on the VRRP VLAN, so a device that could reach an edge's address
# cannot read it.
fleet_edge_keepalived() {
  local site_file="$1" node="$2" interface edge_address length provisioning machines_gateway
  local wan_address wan_gateway wan_address6 wan_gateway6
  local self address priority peers=() member member_address prefix line
  local -a members
  fleet_edge_check "$site_file" || return 1
  mapfile -t members < <(fleet_edge_members "$site_file")
  self="$(printf '%s\n' "${members[@]}" | awk -F'\t' -v n="$node" '$1 == n')"
  if [ -z "$self" ]; then
    echo "error: $node is not one of $(basename "$site_file")'s edges" >&2
    return 1
  fi
  IFS=$'\t' read -r _ address priority _ <<<"$self"
  for line in "${members[@]}"; do
    IFS=$'\t' read -r member member_address _ <<<"$line"
    [ "$member" = "$node" ] || peers+=("$member_address")
  done
  IFS=$'\x1f' read -r interface edge_address prefix provisioning machines_gateway wan_address wan_gateway wan_address6 wan_gateway6 < <(jq -r '.management as $m | [
      $m.edge.interface, $m.edge.address, $m.prefix, ($m.edge.provisioning // ""), ($m.edge.machines.gateway // ""),
      ($m.edge.wan.address // ""), ($m.edge.wan.gateway // ""), ($m.edge.wan.address6 // ""), ($m.edge.wan.gateway6 // "")
    ] | map(tostring) | join("\u001f")' "$site_file")
  length="$(fleet_prefix_length "$prefix")"

  cat <<CONF
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
global_defs {
  router_id $node
  vrrp_garp_master_refresh 60
  vrrp_check_unicast_src
}

vrrp_instance $(basename "$site_file" .json)_edge {
  state BACKUP
  interface vrrp0
  virtual_router_id 1
  priority $priority
  preempt_delay 60
  advert_int 1
  unicast_src_ip $address
  include /etc/rack-edge-vrrp/authentication.conf
CONF
  if [ "${#peers[@]}" -gt 0 ]; then
    printf '  unicast_peer {\n'
    printf '    %s\n' "${peers[@]}"
    printf '  }\n'
  fi
  printf '  track_interface {\n    %s\n' "$interface"
  [ -n "$wan_address" ] && printf '    wan0\n'
  cat <<CONF
  }
  virtual_ipaddress {
    $edge_address/$length dev $interface noprefixroute
CONF
  [ -n "$provisioning" ] && printf '    %s dev %s\n' "$provisioning" "$interface"
  [ -n "$machines_gateway" ] && printf '    %s/32 dev machines0\n' "${machines_gateway%/*}"
  [ -n "$wan_address" ] && printf '    %s dev wan0\n' "$wan_address"
  # The link to the other site: its iBGP session runs from this address, so
  # only the master has one. The link is not tracked: losing it sends the
  # storage nodes over the internet and cuts the machines segments apart, and
  # moving the master to the other edge would change neither.
  local link_address link_prefix
  IFS=$'\x1f' read -r link_address link_prefix < <(jq -r '.management.edge.inter_site | select(. != null and .status != "planned") // {} | [(.address // ""), (.prefix // "")] | join("\u001f")' "$site_file")
  [ -n "$link_address" ] && printf '    %s/%s dev sites0\n' "$link_address" "$(fleet_prefix_length "$link_prefix")"
  printf '  }\n'
  # An IPv4 instance's adverts carry IPv4 addresses only, so the IPv6 WAN
  # address moves with the instance without being advertised.
  [ -n "$wan_address6" ] && printf '  virtual_ipaddress_excluded {\n    %s dev wan0\n  }\n' "$wan_address6"
  local -a behind
  mapfile -t behind < <(jq -r '.devices[] | select(.behind_edge) | .mgmt_address' "$site_file"; fleet_edge_power "$site_file")
  if [ "${#behind[@]}" -gt 0 ] || [ -n "$wan_address" ]; then
    printf '  virtual_routes {\n'
    local s
    for s in "${behind[@]}"; do printf '    %s/32 dev %s src %s\n' "$s" "$interface" "$edge_address"; done
    [ -n "$wan_address" ] && printf '    0.0.0.0/0 via %s dev wan0\n' "$wan_gateway"
    [ -n "$wan_address6" ] && printf '    ::/0 via %s dev wan0\n' "$wan_gateway6"
    printf '  }\n'
  fi
  printf '}\n'
}

# The tailnet routes the edges advertise, through the node's own tailscaled.
# Both edges advertise the Mac minis' addresses, so the tailnet fails over
# between the edges the way the gateway does. A rack Linux node on the segment
# is on the tailnet itself and gets no route. A /32 per machine rather than
# the segment's prefix, so the tailnet reaches the machines the site has and
# nothing else on the segment: not the edges' own addresses, not one nothing is
# reserved at. Each power device behind the edge is a /32 too, advertised only
# by the edge holding the edge address on the switch port, the one edge with a
# route to it, so after a failover its route moves on the script's next run. A
# site with no machines and no power devices advertises nothing, which also
# withdraws what an edge advertised before.
fleet_edge_routes() {
  local site_file="$1" routes="" power machines_vlan interface edge_address
  fleet_edge_check "$site_file" || return 1
  IFS=$'\x1f' read -r machines_vlan interface edge_address < <(jq -r '.management.edge as $e | [
      ($e.machines.vlan // ""), $e.interface, $e.address
    ] | map(tostring) | join("\u001f")' "$site_file")
  if [ -n "$machines_vlan" ]; then
    routes="$(fleet_edge_machines "$site_file" | awk -F'\037' '$3 != "" && $4 == "RackHost" {print $3 "/32"}' | paste -sd, -)"
  fi
  power="$(fleet_edge_power "$site_file" | awk '{print $1 "/32"}' | paste -sd, -)"
  cat <<SCRIPT
#!/bin/sh
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
routes=$routes
SCRIPT
  if [ -n "$power" ]; then
    cat <<SCRIPT
if ip -4 -o addr show dev $interface 2>/dev/null | grep -qF ' $edge_address/'; then
  routes="\${routes:+\$routes,}$power"
fi
SCRIPT
  fi
  # A PicOS ToR's management address, from the edge whose link reaches it:
  # the one holding its end of that link.
  local node link_interface link_address tor_address
  while IFS=$'\t' read -r node link_interface link_address _ _ tor_address; do
    cat <<SCRIPT
if ip -4 -o addr show dev $link_interface 2>/dev/null | grep -qF ' $link_address'; then
  routes="\${routes:+\$routes,}$tor_address/32"
fi
SCRIPT
  done < <(fleet_edge_tor_links "$site_file")
  cat <<'SCRIPT'
exec tailscale --socket=/run/tailscale/tailscaled.sock set --advertise-routes="$routes"
SCRIPT
}

# What a freshly installed edge goes out through on its first boot, before
# the operator has converged it and its rack-edge pod runs, for the tuist
# chart's RackLinuxHosts (spec.edge, read by templates/rack-linux-fleet.yaml):
# its end of the VRRP VLAN, built as the pod's edge_vlan_bond builds it, with
# the uplinks in the same order, and a default route through the other edge.
# At a site whose only internet is the WAN, nothing serves DHCP on the
# management VLAN, so without it a reinstalled edge reaches nothing, the
# tailnet included. A site with no WAN lists no edges, and its edges' installs
# keep DHCP on their uplinks.
# With the WAN's address known, each edge also carries the site's static WAN
# (its VLAN, address and gateway), which an edge takes on its own while no
# rack-edge pod runs on it and nobody else holds the address: the first edge
# of a site has no other edge to go out through.
fleet_edge_install() {
  local site_file="$1" vrrp_prefix vrrp_vlan wan_vlan wan_address wan_gateway vrrp_length node address uplink_names peer member wan=""
  local -a members
  fleet_edge_check "$site_file" || return 1
  IFS=$'\x1f' read -r vrrp_prefix vrrp_vlan wan_vlan wan_address wan_gateway < <(jq -r '.management.edge as $e | [
      $e.vrrp.prefix, $e.vrrp.vlan, ($e.wan.vlan // ""), ($e.wan.address // ""), ($e.wan.gateway // "")
    ] | map(tostring) | join("\u001f")' "$site_file")
  vrrp_length="$(fleet_prefix_length "$vrrp_prefix")"
  echo "# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")"
  if [ -z "$wan_vlan" ]; then
    echo "edges: {}"
    return 0
  fi
  if [ -n "$wan_address" ]; then
    wan="$(printf '    wan:\n      vlan: %s\n      address: %s\n      gateway: %s\n' "$wan_vlan" "$wan_address" "$wan_gateway")"$'\n'
  fi
  echo "edges:"
  mapfile -t members < <(fleet_edge_members "$site_file")
  for member in "${members[@]}"; do
    IFS=$'\t' read -r node address _ uplink_names <<<"$member"
    peer="$(printf '%s\n' "${members[@]}" | awk -F'\t' -v n="$node" '$1 != n {print $2; exit}')"
    printf '  %s:\n    uplinks: [%s]\n    vrrp:\n      vlan: %s\n      address: %s/%s\n      peer: %s\n%s' \
      "$node" "${uplink_names// /, }" "$vrrp_vlan" "$address" "$vrrp_length" "$peer" "$wan"
  done
}

# --- a PicOS ToR's zero-touch provisioning -----------------------------------
#
# A PicOS ToR's management port (eth0) is cabled straight to an edge, which
# provisions it: `tor_management` on the edge node names the ToR, the edge's
# NIC on the link and the edge's address on it (a /30, the ToR's mgmt_address
# being the other host). The edge answers DHCP there for the ToR's MAC alone,
# with options 66 and 67 naming the bootstrap and 7 itself for ZTP's syslog,
# serves the bootstrap over TFTP, and forwards the ToR's NTP and nothing else
# it starts. See AGENTS.md, "PicOS switches".

# One line per edge that provisions a ToR: node, OS interface, the edge's
# address with its prefix, and the ToR's name, MAC and address.
fleet_edge_tor_links() {
  jq -r --slurpfile hw "$FLEET_NODE_MODELS" '
    . as $s | .nodes[]? | select(.role == "edge" and .tor_management != null) |
    . as $n | .tor_management as $t |
    ([$s.devices[] | select(.name == $t.switch)] | first // {}) as $tor |
    [$n.name, ($hw[0][$n.hardware // ""].interfaces[$t.nic].os_name // ""),
     $t.address, $t.switch, ($tor.mac // ""), ($tor.mgmt_address // "")] | join("\t")' "$1"
}

fleet_edge_check_tor_management() {
  local site_file="$1" bad node interface address tor mac tor_address
  bad="$(jq -r --slurpfile hw "$FLEET_NODE_MODELS" --slurpfile models "$FLEET_MODELS" '
    . as $s | [.nodes[]? | select(.role == "edge" and .tor_management != null)] as $edges |
    (
      ($edges[] | . as $n | .tor_management as $t |
        ([$s.devices[] | select(.name == $t.switch)] | first) as $tor |
        if $tor == null then "\($n.name): tor_management names \($t.switch), which is not one of the site'\''s switches"
        elif ($models[0][$tor.model].os // "omada") != "picos" then "\($n.name): \($tor.name) is not a PicOS switch, and only those are provisioned from an edge"
        elif ($tor.mac // "") == "" then "\($tor.name) has no mac, and its edge answers DHCP for that MAC alone"
        elif ($tor.mgmt_address // "") == "" then "\($tor.name) has no mgmt_address"
        elif ($hw[0][$n.hardware // ""].interfaces[$t.nic // ""].os_name // "") == "" then "\($n.name): \($t.nic) is not an interface of a \($n.hardware // "node of no hardware") that has an OS name"
        elif ($t.address | test("^[0-9]+([.][0-9]+){3}/30$") | not) then "\($n.name): tor_management.address \($t.address) is not an address on a /30"
        else empty end),
      ($edges | group_by(.tor_management.switch)[] | select(length > 1) |
        "\(.[0].tor_management.switch) is provisioned from \(length) edges; one link, one edge")
    )' "$site_file" | head -1)"
  if [ -n "$bad" ]; then
    echo "error: $bad" >&2
    return 1
  fi
  while IFS=$'\t' read -r node interface address tor mac tor_address; do
    if [ "$tor_address" = "${address%/*}" ] || ! fleet_in_network "$tor_address" "$address"; then
      echo "error: $tor's mgmt_address $tor_address is not the other host on $node's link $address" >&2
      return 1
    fi
  done < <(fleet_edge_tor_links "$site_file")
}

# ztp.sh: the edge's address on its ToR's link, the forwarding the ToR gets,
# then dnsmasq with that edge's configuration; `ztp.sh console` instead
# watches the ToR and reboots it over its console when ZTP missed it
# (edge/tor-console). An edge that provisions no ToR sleeps, so neither
# container restarts.
fleet_edge_ztp_run() {
  local site_file="$1" node interface address tor_address
  fleet_edge_check_tor_management "$site_file" || return 1
  cat <<SCRIPT
#!/bin/sh
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
SCRIPT
  cat <<'SCRIPT'
case "${NODE_NAME:?the pod passes the name of the node it runs on}" in
SCRIPT
  while IFS=$'\t' read -r node interface address _ _ tor_address; do
    printf '  %s) interface=%s address=%s tor_address=%s ;;\n' "$node" "$interface" "$address" "$tor_address"
  done < <(fleet_edge_tor_links "$site_file")
  cat <<'SCRIPT'
  *) echo "$NODE_NAME provisions no ToR"; exec sleep infinity ;;
esac
if [ "${1:-}" = console ]; then
  # The container's /dev has the console's tty but not udev's
  # /dev/serial/by-id links, so the default glob never matched. The console
  # cable is the edge's only USB serial device.
  exec rack-tor-console -address "$tor_address" -device '/dev/ttyUSB*'
fi
ip link set "$interface" up
ip addr replace "$address" dev "$interface"
network=$(ip -4 -o route show dev "$interface" proto kernel scope link | awk '{print $1; exit}')
# The ToR reaches NTP through the edge and nothing else it starts; the
# controller's connections to it, from the tailnet, come back as replies.
nft -f - <<NFT
table inet tuist_rack_ztp
delete table inet tuist_rack_ztp
table inet tuist_rack_ztp {
  chain forward {
    type filter hook forward priority filter;
    iifname "$interface" ct state established,related accept
    iifname "$interface" udp dport 123 accept
    iifname "$interface" drop
  }
  chain clamp {
    type filter hook forward priority mangle;
    oifname "tailscale0" ip saddr $network tcp flags & (syn | rst) == syn tcp option maxseg size set rt mtu
  }
  chain postrouting {
    type nat hook postrouting priority srcnat;
    ip saddr $network udp dport 123 masquerade
  }
}
NFT
exec dnsmasq --no-daemon --conf-file="/etc/rack-edge/ztp-$NODE_NAME.conf"
SCRIPT
}

# ztp-<node>.conf: DHCP for the ToR's MAC alone, and the bootstrap over TFTP,
# on that edge's link only.
fleet_edge_ztp_dhcp() {
  local site_file="$1" want="$2" node interface address tor mac tor_address
  fleet_edge_check_tor_management "$site_file" || return 1
  while IFS=$'\t' read -r node interface address tor mac tor_address; do
    [ "$node" = "$want" ] || continue
    cat <<CONF
# generated by rack:fleet render from infra/rack-switch-fleet/sites/$(basename "$site_file")
# $tor's zero-touch provisioning, on $node's link to its management port.
port=0
interface=$interface
bind-interfaces
no-hosts
no-resolv
dhcp-authoritative
dhcp-leasefile=/var/lib/misc/tuist-rack-ztp.leases
log-facility=-
log-dhcp
dhcp-range=$(fleet_network "$address" | cut -d/ -f1),static,255.255.255.252,1h
dhcp-host=$mac,$tor_address,$tor
dhcp-ignore=tag:!known
dhcp-option=option:router,${address%/*}
dhcp-option=66,${address%/*}
dhcp-option=67,"picos-bootstrap.sh"
dhcp-option=7,${address%/*}
enable-tftp
tftp-root=/etc/rack-edge
CONF
    return 0
  done < <(fleet_edge_tor_links "$site_file")
  echo "error: $want provisions no ToR" >&2
  return 1
}

# picos-bootstrap.sh: what a factory PicOS ToR runs from ZTP, from the
# template in picos/ with the site's parameters. Public data only.
fleet_picos_bootstrap() {
  local site_file="$1" user keys ntp template
  user="$(jq -r '.credentials.username' "$site_file")"
  keys="$(jq -r '.management.picos.authorized_keys // [] | join("\n")' "$site_file")"
  ntp="$(jq -r '.management.picos.ntp // [] | join(" ")' "$site_file")"
  if [ -z "$keys" ] || [ -z "$ntp" ]; then
    echo "error: management.picos needs authorized_keys (the rack switch controller's public key) and ntp servers" >&2
    return 1
  fi
  if grep -q "'" <<<"$keys$ntp$user"; then
    echo "error: management.picos and credentials.username cannot hold a single quote" >&2
    return 1
  fi
  template="$(cat "$FLEET_ROOT/picos/bootstrap.sh.tmpl")"
  template="${template//@USER@/$user}"
  template="${template//@NTP_SERVERS@/$ntp}"
  template="${template//@WAN_VLAN@/$(fleet_picos_wan_vlan "$site_file")}"
  template="${template//@WAN_PATHS@/$(fleet_picos_wan_paths "$site_file")}"
  printf '%s\n' "${template//@AUTHORIZED_KEYS@/$keys}"
}

# The site's WAN VLAN as the bootstrap names it, "<id> <name>", or nothing at a
# site whose edges carry no WAN.
fleet_picos_wan_vlan() {
  jq -r '.management.edge.wan.vlan as $v | select($v) |
    (.vlans[]? | select(.id == $v) | "\(.id) \(.name)") // empty' "$1" | head -n 1
}

# The WAN path each PicOS ToR sets up for itself from zero-touch provisioning,
# one "<mac> <wan port> <edge ports, comma separated>" per ToR with a recorded
# MAC and a live WAN port: the carrier's port untagged on the WAN VLAN and every
# port an edge's data link lands on tagged with it. A factory ToR passes the
# carrier untagged, and only the controller, reached over that same WAN, would
# otherwise configure the VLAN, so the first edge at a WAN-only site would lose
# its way out the moment its rack-edge pod moved the WAN onto the VLAN.
fleet_picos_wan_paths() {
  [ -n "$(fleet_picos_wan_vlan "$1")" ] || return 0
  jq -r --slurpfile models "$FLEET_MODELS" '
    .nodes as $nodes |
    .devices[]? | select($models[0][.model].os == "picos" and (.mac // "") != "") | .name as $s | .mac as $mac |
    ([(.ports // {}) | to_entries[] | select(.value.purpose == "wan" and (.value.status // "") != "planned") | .key] | first) as $wan |
    select($wan) |
    ([$nodes[]? | select(.role == "edge") | .links[] | select(.switch == $s and .purpose == "data") | .port] | sort | map(tostring) | join(",")) as $legs |
    select($legs != "") |
    "\($mac | gsub("[:-]"; "") | ascii_downcase) \($wan) \($legs)"
  ' "$1"
}
