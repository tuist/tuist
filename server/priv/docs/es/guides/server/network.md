---
{
  "title": "Red",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "Configuración de red para Tuist, incluidas las direcciones IP de salida."
}
---
# Red {#network}

Esta página cubre la configuración de red que puede ser necesaria al integrar Tuist con tu infraestructura.

## Direcciones IP de salida {#outbound-ip-addresses}

Si tu infraestructura restringe el tráfico entrante por dirección IP, es posible que debas añadir a la lista de permitidos los rangos de IP que utiliza Tuist. Esto es habitual cuando Tuist necesita comunicarse con servicios detrás de un firewall o una VPN, como proveedores de Git autoalojados o almacenamiento de artefactos, o cuando tu organización de GitHub utiliza [listas de direcciones IP permitidas](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization).

Añade a la lista de permitidos las direcciones del servidor para las integraciones de Tuist y las direcciones de los runners para cada plataforma que usen tus flujos de trabajo.

### Direcciones IP del servidor {#server-ip-addresses}

Añade a la lista de permitidos ambas direcciones para las conexiones desde los servicios e integraciones de Tuist:

| Dirección IP | Notación CIDR |
|---|---|
| 116.202.0.10 | `116.202.0.10/32` |
| 116.202.4.195 | `116.202.4.195/32` |

Tuist solo se conecta a tu infraestructura a través de HTTPS, por lo que solo necesitas permitir el tráfico HTTPS (puerto TCP 443, o el puerto en el que escuche tu endpoint HTTPS) desde estas direcciones. Tuist no necesita acceso SSH.

### Tuist Runners {#tuist-runners}

Los trabajos que se ejecutan en <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> utilizan las direcciones de salida que se indican a continuación. Si un trabajo necesita acceder a una infraestructura que restringe el tráfico por dirección IP, por ejemplo para clonar un repositorio de una organización de GitHub con una lista de direcciones IP permitidas, añade a la lista de permitidos las direcciones o rangos de cada plataforma en la que se ejecuten tus flujos de trabajo.

#### macOS {#tuist-runners-macos}

Añade a la lista de permitidos los siguientes rangos para los trabajos de runners en macOS:

| Versión IP | Notación CIDR |
|---|---|
| IPv4 | `95.130.119.0/24` |
| IPv6 | `2a11:83c0::/29` |

#### Linux {#tuist-runners-linux}

Añade a la lista de permitidos todo el rango para los trabajos de runners en Linux:

| Versión IP | Notación CIDR |
|---|---|
| IPv4 | `5.135.7.160/27` |

<!--
MAINTAINERS: the server table is the customer-facing contract for the reserved
egress set. It must stay in lockstep with `ciliumEgressGateway.server.failoverController.egressIpAllowlist`
in infra/helm/platform/values-tuist.yaml (the controller fails closed if the
active Floating IP is outside that allowlist). When reserving additional
Floating IPs in the tuist-workloads project, add their /32s to BOTH places
*before* they are ever used as egress.

The macOS IPv4 range is configured in infra/rack-switch-fleet/sites/ber1.json.
The public allowlist excludes Scaleway hosts; reassess it before using them
for runner jobs again.

The Linux range must match `capi.ovhRunnerEgress.cidr` in
infra/helm/tuist/values-managed-production.yaml. Publish this range-only guide
with the production cutover after verifying every runner on the new block.
Rollback to primary IPs requires restoring the old allowlist entries; see the
internal OVH runner egress runbook.
-->
