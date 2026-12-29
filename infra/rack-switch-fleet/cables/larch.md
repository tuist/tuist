# larch cable schedule

Rendered by `mise run rack:fleet render` from `sites/larch.json`. Edit the site
definition, not this file. A Mac mini's serial, address and outlet are its
RackHost's, in the tuist chart's `rackFleet.hosts`.

| From | Port | To | NIC | Media | Purpose | Status |
|---|---|---|---|---|---|---|
| feed-a |  | larch-ats-a | source-1 | power | feed | installed |
| feed-a |  | larch-ats-b | source-1 | power | feed | installed |
| feed-a |  | larch-edge-a | psu-1 | power | feed | planned |
| feed-a |  | larch-edge-b | psu-1 | power | feed | planned |
| feed-a |  | larch-store-a | psu-1 | power | feed | installed |
| feed-a |  | larch-tor-a | psu-1 | power | feed | installed |
| feed-a |  | larch-tor-b | psu-1 | power | feed | installed |
| feed-b |  | larch-ats-a | source-2 | power | feed | installed |
| feed-b |  | larch-ats-b | source-2 | power | feed | installed |
| feed-b |  | larch-edge-a | psu-2 | power | feed | planned |
| feed-b |  | larch-edge-b | psu-2 | power | feed | planned |
| feed-b |  | larch-store-a | psu-2 | power | feed | installed |
| feed-b |  | larch-tor-a | psu-2 | power | feed | installed |
| feed-b |  | larch-tor-b | psu-2 | power | feed | installed |
| larch-ats-a |  | larch-pdu-a | inlet | power | power | installed |
| larch-ats-b |  | larch-pdu-b | inlet | power | power | installed |
| larch-tor-a | 1 | larch-runner-a01 | en0 | copper | data | installed |
| larch-tor-a | 2 | larch-runner-a02 | en0 | copper | data | installed |
| larch-tor-a | 3 | larch-runner-a03 | en0 | copper | data | installed |
| larch-tor-a | 4 | larch-runner-a04 | en0 | copper | data | installed |
| larch-tor-a | 5 | larch-runner-a05 | en0 | copper | data | installed |
| larch-tor-a | 6 | larch-runner-a06 | en0 | copper | data | installed |
| larch-tor-a | 7 | larch-runner-a07 | en0 | copper | data | installed |
| larch-tor-a | 8 | larch-runner-a08 | en0 | copper | data | installed |
| larch-tor-a | 9 | larch-runner-a09 | en0 | copper | data | installed |
| larch-tor-a | 10 | larch-runner-a10 | en0 | copper | data | installed |
| larch-tor-a | 23 | larch-pdu-b | netpack | copper | management | installed |
| larch-tor-a | 24 | larch-ats-b | netpack | copper | management | installed |
| larch-tor-a | 25 | larch-tor-b |  | dac | isl | installed |
| larch-tor-a | 26 | larch-tor-b |  | dac | isl | installed |
| larch-tor-a | 27 | Cogent |  | fibre | wan | installed |
| larch-tor-a | 28 | larch-edge-b | bmc | copper | management | planned |
| larch-tor-a | 29 | larch-edge-a | n225p-1 | dac | data | planned |
| larch-tor-a | 30 | larch-edge-b | n225p-1 | dac | data | planned |
| larch-tor-a | 31 | larch-store-a | n225p-1 | dac | data | installed |
| larch-tor-b | 1 | larch-runner-b01 | en0 | copper | data | installed |
| larch-tor-b | 2 | larch-runner-b02 | en0 | copper | data | installed |
| larch-tor-b | 3 | larch-runner-b03 | en0 | copper | data | installed |
| larch-tor-b | 4 | larch-runner-b04 | en0 | copper | data | installed |
| larch-tor-b | 5 | larch-runner-b05 | en0 | copper | data | installed |
| larch-tor-b | 6 | larch-runner-b06 | en0 | copper | data | installed |
| larch-tor-b | 7 | larch-runner-b07 | en0 | copper | data | installed |
| larch-tor-b | 8 | larch-runner-b08 | en0 | copper | data | installed |
| larch-tor-b | 9 | larch-runner-b09 | en0 | copper | data | installed |
| larch-tor-b | 10 | larch-runner-b10 | en0 | copper | data | installed |
| larch-tor-b | 21 | larch-edge-a | bmc | copper | management | planned |
| larch-tor-b | 22 | larch-store-a | bmc | copper | management | installed |
| larch-tor-b | 23 | larch-pdu-a | netpack | copper | management | installed |
| larch-tor-b | 24 | larch-ats-a | netpack | copper | management | installed |
| larch-tor-b | 25 | larch-tor-a |  | dac | isl | installed |
| larch-tor-b | 26 | larch-tor-a |  | dac | isl | installed |
| larch-tor-b | 27 | spare |  | fibre | wan | planned |
| larch-tor-b | 28 | cogent alder |  | fibre | inter_site | installed |
| larch-tor-b | 29 | larch-edge-a | n225p-2 | dac | data | planned |
| larch-tor-b | 30 | larch-edge-b | n225p-2 | dac | data | planned |
