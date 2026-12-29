{{- /*
The edge's workload as a kubelet static pod, which the installer DaemonSet
writes into the node's static pod path. The kubelet runs a static pod from its
manifest alone, so the path, keepalived and DHCP come back after a cold boot
with no API server in reach, and the WAN that the API server is reached
through comes back with them. Everything it reads is on the node: the
configuration under /etc/rack-edge/<hash> and the VRRP password in
/etc/rack-edge-vrrp, which the installer copies there first. The hash
names that copy, so a change to the configuration or the image is a new
manifest, which the kubelet answers by replacing the pod.

Called with a dict: root (the chart's top-level context) and hash.
*/}}
{{- define "rack-edge.staticPod" -}}
{{- $root := .root }}
{{- $site := include "rack-edge.site" $root }}
{{- $image := printf "%s:%s" $root.Values.image.repository $root.Values.image.tag }}
{{- $config := printf "/etc/rack-edge/%s" .hash }}
apiVersion: v1
kind: Pod
metadata:
  name: rack-edge-{{ $site }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    app.kubernetes.io/name: rack-edge-static
    app.kubernetes.io/instance: {{ $root.Release.Name }}
    tuist.dev/rack-edge-static: {{ $site }}
  annotations:
    tuist.dev/rack-edge-hash: {{ .hash | quote }}
spec:
  # The switches' port, the uplinks and tailscale0 are the node's own. No
  # cluster DNS: nothing here resolves a name, and a cold boot has none.
  hostNetwork: true
  dnsPolicy: Default
  priorityClassName: system-node-critical
  automountServiceAccountToken: false
  enableServiceLinks: false
  securityContext:
    seccompProfile:
      type: RuntimeDefault
  terminationGracePeriodSeconds: 10
  # The path first, so keepalived starts with the VRRP bond it talks over
  # already up. What the path installs stays in the node's kernel when the
  # pod goes. The floating addresses go with keepalived, to the other edge,
  # and come back when this one is master again. Once the path is applied it
  # records the hash it ran, which is how the installer knows this
  # configuration took.
  initContainers:
    - name: path
      image: {{ $image | quote }}
      imagePullPolicy: {{ $root.Values.image.pullPolicy }}
      command: [sh, -ec, 'sh /etc/rack-edge/mgmt-path.sh; echo "$RACK_EDGE_HASH" > /run/rack-edge/started']
      env:
        - name: NODE_NAME
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName
        - name: RACK_EDGE_HASH
          value: {{ .hash | quote }}
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: [ALL]
          add: [NET_ADMIN]
      volumeMounts:
        - name: config
          mountPath: /etc/rack-edge
          readOnly: true
        - name: state
          mountPath: /run/rack-edge
  containers:
    - name: path-reapply
      image: {{ $image | quote }}
      imagePullPolicy: {{ $root.Values.image.pullPolicy }}
      command: [sh, -ec, 'while sleep {{ $root.Values.reapplySeconds }}; do sh /etc/rack-edge/mgmt-path.sh; done']
      env:
        - name: NODE_NAME
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: [ALL]
          add: [NET_ADMIN]
      resources:
        {{- toYaml $root.Values.resources | nindent 8 }}
      volumeMounts:
        - name: config
          mountPath: /etc/rack-edge
          readOnly: true
    # The site's floating addresses, on whichever edge is master. dnsmasq on
    # every edge has the same configuration and answers only for the ranges
    # whose address this node holds.
    - name: vrrp
      image: {{ $image | quote }}
      imagePullPolicy: {{ $root.Values.image.pullPolicy }}
      command: [sh, -ec, 'exec keepalived --dont-fork --log-console --log-detail --no-syslog --vrrp --use-file "/etc/rack-edge/keepalived-$NODE_NAME.conf"']
      env:
        - name: NODE_NAME
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: [ALL]
          # Addresses and routes, and the raw sockets VRRP and gratuitous ARP
          # go out on.
          add: [NET_ADMIN, NET_RAW]
      resources:
        {{- toYaml $root.Values.resources | nindent 8 }}
      volumeMounts:
        - name: config
          mountPath: /etc/rack-edge
          readOnly: true
        - name: vrrp
          mountPath: /etc/rack-edge-vrrp
          readOnly: true
    {{- if $root.Files.Get (printf "sites/%s/conntrackd.sh" $site) }}
    # The connection tracking table, mirrored to the other edge over the VRRP
    # link, and committed into this node's kernel when it becomes master, so
    # a failover keeps the connections the old master translated (see
    # fleet_edge_conntrackd in lib/edge.sh).
    - name: conntrackd
      image: {{ $image | quote }}
      imagePullPolicy: {{ $root.Values.image.pullPolicy }}
      command: [sh, /etc/rack-edge/conntrackd.sh]
      env:
        - name: NODE_NAME
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: [ALL]
          # The kernel's conntrack table over netlink, and socket buffers
          # beyond the default maximum.
          add: [NET_ADMIN]
      resources:
        requests:
          cpu: 10m
          memory: 32Mi
        limits:
          # Two caches of up to 131072 flows each.
          memory: 256Mi
      volumeMounts:
        - name: config
          mountPath: /etc/rack-edge
          readOnly: true
    {{- end }}
    - name: dhcp
      image: {{ $image | quote }}
      imagePullPolicy: {{ $root.Values.image.pullPolicy }}
      # dhcp.sh runs dnsmasq only while this edge holds the edge address on
      # the switch port (see lib/edge.sh). --no-daemon rather than
      # --keep-in-foreground there: it also keeps dnsmasq from changing to a
      # user and group of its own, which it has no capability for.
      command: [sh, /etc/rack-edge/dhcp.sh]
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: [ALL]
          # Port 67, the ARP entry a unicast reply needs, and the ping that
          # checks an address is free before offering it.
          add: [NET_BIND_SERVICE, NET_ADMIN, NET_RAW]
      resources:
        {{- toYaml $root.Values.resources | nindent 8 }}
      volumeMounts:
        - name: config
          mountPath: /etc/rack-edge
          readOnly: true
        - name: leases
          mountPath: /var/lib/misc
    # The machines segment's DHCP, a dnsmasq of its own because it must not
    # be authoritative: both edges answer there.
    - name: dhcp-machines
      image: {{ $image | quote }}
      imagePullPolicy: {{ $root.Values.image.pullPolicy }}
      command: [dnsmasq, --no-daemon, --conf-file=/etc/rack-edge/dnsmasq-machines.conf]
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: [ALL]
          add: [NET_BIND_SERVICE, NET_ADMIN, NET_RAW]
      resources:
        {{- toYaml $root.Values.resources | nindent 8 }}
      volumeMounts:
        - name: config
          mountPath: /etc/rack-edge
          readOnly: true
    {{- if $root.Files.Get (printf "sites/%s/ztp.sh" $site) }}
    # A PicOS ToR's zero-touch provisioning, on this edge's link to its
    # management port: DHCP and the bootstrap over TFTP (see lib/edge.sh).
    - name: ztp
      image: {{ $image | quote }}
      imagePullPolicy: {{ $root.Values.image.pullPolicy }}
      command: [sh, /etc/rack-edge/ztp.sh]
      env:
        - name: NODE_NAME
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: [ALL]
          # Ports 67 and 69, and the link's address and forwarding.
          add: [NET_BIND_SERVICE, NET_ADMIN, NET_RAW]
      resources:
        {{- toYaml $root.Values.resources | nindent 8 }}
      volumeMounts:
        - name: config
          mountPath: /etc/rack-edge
          readOnly: true
        - name: leases
          mountPath: /var/lib/misc
    # Reboots the ToR over its serial console when ZTP missed it, which only a
    # switch still on its factory login can be (rack-tor-console). Privileged
    # for the USB serial device.
    - name: tor-console
      image: {{ $image | quote }}
      imagePullPolicy: {{ $root.Values.image.pullPolicy }}
      command: [sh, /etc/rack-edge/ztp.sh, console]
      env:
        - name: NODE_NAME
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName
      securityContext:
        privileged: true
      resources:
        {{- toYaml $root.Values.resources | nindent 8 }}
      volumeMounts:
        - name: config
          mountPath: /etc/rack-edge
          readOnly: true
    {{- end }}
    {{- if $root.Files.Get (printf "sites/%s/bird.conf" $site) }}
    # The site's own prefixes, announced to the WAN's upstream over BGP. Both
    # edges run it, and only the one holding the WAN address has a session
    # (see fleet_edge_bgp in lib/edge.sh). It installs no routes into the
    # node: the default route through the WAN is keepalived's.
    {{- /* Except at a site whose link to another one is live: the other
    site's machines segment and WAN address, learned over the link, which
    takes NET_ADMIN and BFD's port 3784. A template comment, so the static
    pod of a site without a live link renders as it did and keeps its hash. */}}
    {{- $linked := contains "protocol kernel" ($root.Files.Get (printf "sites/%s/bird.conf" $site)) }}
    - name: bgp
      image: {{ $image | quote }}
      imagePullPolicy: {{ $root.Values.image.pullPolicy }}
      {{- if $root.Files.Get (printf "sites/%s/bgp.sh" $site) }}
      # BIRD, with BFD restarted when this edge takes the link address (see
      # fleet_edge_bgp_run in lib/edge.sh).
      command: [sh, /etc/rack-edge/bgp.sh]
      {{- else }}
      command: [bird, -f, -c, /etc/rack-edge/bird.conf, -s, /run/bird/bird.ctl]
      {{- end }}
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: [ALL]
          # Port 179.
          add: [NET_BIND_SERVICE{{ if $linked }}, NET_ADMIN{{ end }}]
      resources:
        {{- toYaml $root.Values.resources | nindent 8 }}
      volumeMounts:
        - name: config
          mountPath: /etc/rack-edge
          readOnly: true
        - name: bird
          mountPath: /run/bird
    {{- end }}
    # The machines' addresses, advertised to the tailnet by both edges
    # through the node's own tailscaled, so the tailnet fails over between
    # them. tailscaled trusts its socket's caller by uid, and this runs as
    # root, so it needs no capability.
    - name: routes
      image: {{ $image | quote }}
      imagePullPolicy: {{ $root.Values.image.pullPolicy }}
      command: [sh, -ec, 'while :; do sh /etc/rack-edge/tailnet-routes.sh; sleep {{ $root.Values.routesReapplySeconds }}; done']
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: [ALL]
      resources:
        {{- toYaml $root.Values.resources | nindent 8 }}
      volumeMounts:
        - name: config
          mountPath: /etc/rack-edge
          readOnly: true
        - name: tailscale
          mountPath: /run/tailscale
          readOnly: true
  volumes:
    - name: config
      hostPath:
        path: {{ $config }}
        type: Directory
    - name: vrrp
      hostPath:
        path: /etc/rack-edge-vrrp
        type: Directory
    # On the node, so a restarted pod hands a switch the lease it had.
    - name: leases
      hostPath:
        path: /var/lib/misc
        type: DirectoryOrCreate
    - name: state
      hostPath:
        path: /run/rack-edge
        type: DirectoryOrCreate
    - name: tailscale
      hostPath:
        path: /run/tailscale
        type: Directory
    {{- if $root.Files.Get (printf "sites/%s/bird.conf" $site) }}
    # birdc's control socket, for looking at the sessions from the node.
    - name: bird
      emptyDir: {}
    {{- end }}
{{- end }}
