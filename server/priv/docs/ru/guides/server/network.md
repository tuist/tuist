---
{
  "title": "Сеть",
  "titleTemplate": ":title | Сервер | Руководства | Tuist",
  "description": "Настройки сети для Tuist, включая исходящие IP-адреса."
}
---
# Сеть {#network}

На этой странице описаны настройки сети, которые могут понадобиться при интеграции Tuist с вашей инфраструктурой.

## Исходящие IP-адреса {#outbound-ip-addresses}

Если ваша инфраструктура ограничивает входящий трафик по IP-адресам, вам может потребоваться добавить IP-диапазоны, используемые Tuist, в белый список. Это часто требуется, когда Tuist должен взаимодействовать со службами за брандмауэром или VPN, такими как собственные Git-провайдеры или хранилища артефактов, или когда в вашей организации GitHub используются [белые списки IP-адресов](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization).

Добавьте в белый список адреса сервера для интеграций Tuist и адреса раннеров для каждой платформы, используемой в ваших рабочих процессах.

### IP-адреса сервера {#server-ip-addresses}

Добавьте оба адреса в белый список для подключений от служб и интеграций Tuist:

| IP-адрес | Запись CIDR |
|---|---|
| 116.202.0.10 | `116.202.0.10/32` |
| 116.202.4.195 | `116.202.4.195/32` |

Tuist подключается к вашей инфраструктуре только по протоколу HTTPS, поэтому вам нужно разрешить только HTTPS-трафик (TCP-порт 443 или порт, который прослушивает ваша HTTPS-конечная точка) с этих адресов. Доступ по SSH для Tuist не требуется.

### Раннеры Tuist {#tuist-runners}

Задачи, выполняемые на <.localized_link href="/guides/features/runners">раннерах Tuist</.localized_link>, используют указанные ниже исходящие адреса. Если задаче необходимо обратиться к инфраструктуре, ограничивающей трафик по IP-адресам, например, для клонирования репозитория из организации GitHub с белым списком IP-адресов, добавьте в белый список адреса или диапазоны для каждой платформы, на которой выполняются ваши рабочие процессы.

#### macOS {#tuist-runners-macos}

Добавьте в белый список следующие диапазоны для задач раннеров macOS:

| Версия IP | Запись CIDR |
|---|---|
| IPv4 | `95.130.119.0/24` |
| IPv6 | `2a11:83c0::/29` |

#### Linux {#tuist-runners-linux}

Добавьте в белый список весь диапазон для задач раннеров Linux:

| Версия IP | Запись CIDR |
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
