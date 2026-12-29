---
{
  "title": "網路",
  "titleTemplate": ":title | 伺服器 | 指南 | Tuist",
  "description": "Tuist 的網路設定，包含出站 IP 位址。"
}
---
# 網路 {#network}

本頁涵蓋將 Tuist 與你的基礎架構整合時可能需要的網路相關設定。

## 出站 IP 位址 {#outbound-ip-addresses}

如果你的基礎架構透過 IP 位址限制傳入流量，你可能需要將 Tuist 使用的 IP 範圍加入白名單。當 Tuist 需要與防火牆或 VPN 後方的服務（例如自架 Git 提供者或構件儲存空間）通訊，或是你的 GitHub 組織使用 [IP 白名單](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization).

請將 Tuist 整合的伺服器位址，以及你的工作流程所使用的各平台 Runner 位址加入白名單。

### 伺服器 IP 位址 {#server-ip-addresses}

請將以下兩個位址加入白名單，以允許來自 Tuist 服務與整合的連線：

| IP 位址 | CIDR 表示法 |
|---|---|
| 116.202.0.10 | `116.202.0.10/32` |
| 116.202.4.195 | `116.202.4.195/32` |

Tuist 僅透過 HTTPS 連線到你的基礎架構，因此你只需要允許來自這些位址的 HTTPS 流量（TCP 連接埠 443，或你的 HTTPS 端點監聽的連接埠）。Tuist 不需要 SSH 存取權限。

### Tuist Runners {#tuist-runners}

在 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 上執行的工作會使用以下出站位址。如果工作需要連線到透過 IP 位址限制流量的基礎架構（例如從具有 IP 白名單的 GitHub 組織簽出儲存庫），請將你的工作流程所執行的每個平台的位址或範圍加入白名單。

#### macOS {#tuist-runners-macos}

請將以下 macOS Runner 工作的範圍加入白名單：

| IP 版本 | CIDR 表示法 |
|---|---|
| IPv4 | `95.130.119.0/24` |
| IPv6 | `2a11:83c0::/29` |

#### Linux {#tuist-runners-linux}

請將 Linux Runner 工作的整個範圍加入白名單：

| IP 版本 | CIDR 表示法 |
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
