---
{
  "title": "ネットワーク",
  "titleTemplate": ":title | サーバー | ガイド | Tuist",
  "description": "送信IPアドレスを含む、Tuistのネットワーク設定。"
}
---
# ネットワーク {#network}

このページでは、Tuistをインフラストラクチャと統合する際に必要となるネットワーク関連の設定について説明します。

## 送信IPアドレス {#outbound-ip-addresses}

インフラストラクチャでIPアドレスに基づいて受信トラフィックを制限している場合、Tuistが使用するIP範囲を許可リストに追加する必要があるかもしれません。これは、TuistがファイアウォールやVPNの背後にあるサービス（セルフホストのGitプロバイダーやアーティファクトストレージなど）と通信する必要がある場合、またはGitHub組織で [IP許可リスト](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization).

Tuist統合用のサーバーアドレスと、ワークフローで使用する各プラットフォームのランナーアドレスを許可リストに追加してください。

### サーバーIPアドレス {#server-ip-addresses}

Tuistサービスおよび統合からの接続に対して、両方のアドレスを許可リストに追加してください。

| IPアドレス | CIDR表記 |
|---|---|
| 116.202.0.10 | `116.202.0.10/32` |
| 116.202.4.195 | `116.202.4.195/32` |

TuistはHTTPS経由でのみインフラストラクチャに接続するため、これらのアドレスからのHTTPSトラフィック（TCPポート443、またはHTTPSエンドポイントがリッスンしているポート）のみを許可すれば十分です。TuistはSSHアクセスを必要としません。

### Tuist Runners {#tuist-runners}

<.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>で実行されるジョブは、以下の送信アドレスを使用します。ジョブがIPアドレスでトラフィックを制限するインフラストラクチャにアクセスする必要がある場合（たとえば、IP許可リストを使用するGitHub組織からリポジトリをチェックアウトする場合など）、ワークフローが実行される各プラットフォームのアドレスまたは範囲を許可リストに追加してください。

#### macOS {#tuist-runners-macos}

macOSランナージョブに対して、以下の範囲を許可リストに追加してください。

| IPバージョン | CIDR表記 |
|---|---|
| IPv4 | `95.130.119.0/24` |
| IPv6 | `2a11:83c0::/29` |

#### Linux {#tuist-runners-linux}

Linuxランナージョブに対して、範囲全体を許可リストに追加してください。

| IPバージョン | CIDR表記 |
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
