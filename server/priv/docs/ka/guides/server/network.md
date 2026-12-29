---
{
  "title": "ქსელი",
  "titleTemplate": ":title | სერვერი | სახელმძღვანელოები | Tuist",
  "description": "Tuist-ის ქსელის კონფიგურაცია, გამავალი IP მისამართების ჩათვლით."
}
---
# ქსელი {#network}

ეს გვერდი მოიცავს ქსელთან დაკავშირებულ კონფიგურაციას, რომელიც შეიძლება დაგჭირდეთ თქვენს ინფრასტრუქტურასთან Tuist-ის ინტეგრაციისას.

## გამავალი IP მისამართები {#outbound-ip-addresses}

თუ თქვენი ინფრასტრუქტურა ზღუდავს შემავალ ტრაფიკს IP მისამართით, შეიძლება დაგჭირდეთ Tuist-ის მიერ გამოყენებული IP დიაპაზონების დაშვების სიაში დამატება. ეს ხშირად ხდება მაშინ, როდესაც Tuist-ს სჭირდება კომუნიკაცია firewall-ის ან VPN-ის უკან მდებარე სერვისებთან, როგორიცაა საკუთარი Git პროვაიდერები ან არტეფაქტების საცავი, ან როდესაც თქვენი GitHub ორგანიზაცია იყენებს [IP დაშვების სიები](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization).

დაამატეთ დაშვების სიაში Tuist-ის ინტეგრაციების სერვერის მისამართები და თქვენი სამუშაო ნაკადების მიერ გამოყენებული თითოეული პლატფორმის runner-ების მისამართები.

### სერვერის IP მისამართები {#server-ip-addresses}

დაამატეთ ორივე მისამართი დაშვების სიაში Tuist-ის სერვისებიდან და ინტეგრაციებიდან კავშირებისთვის:

| IP მისამართი | CIDR ნოტაცია |
|---|---|
| 116.202.0.10 | `116.202.0.10/32` |
| 116.202.4.195 | `116.202.4.195/32` |

Tuist თქვენს ინფრასტრუქტურასთან მხოლოდ HTTPS-ით კავშირდება, ამიტომ ამ მისამართებიდან საჭიროა მხოლოდ HTTPS ტრაფიკის (TCP პორტი 443, ან პორტი, რომელზეც თქვენი HTTPS ბოლო წერტილი უსმენს) დაშვება. Tuist-ს არ სჭირდება SSH წვდომა.

### Tuist Runners {#tuist-runners}

<.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>-ზე გაშვებული სამუშაოები იყენებს ქვემოთ მოცემულ გამავალ მისამართებს. თუ სამუშაოს სჭირდება ისეთ ინფრასტრუქტურასთან წვდომა, რომელიც ზღუდავს ტრაფიკს IP მისამართით, მაგალითად, GitHub ორგანიზაციიდან რეპოზიტორიის checkout-ისთვის, რომელსაც აქვს IP დაშვების სია, დაამატეთ დაშვების სიაში მისამართები ან დიაპაზონები თითოეული პლატფორმისთვის, რომელზეც თქვენი სამუშაო ნაკადები გადის.

#### macOS {#tuist-runners-macos}

დაამატეთ დაშვების სიაში შემდეგი დიაპაზონები macOS runner-ების სამუშაოებისთვის:

| IP ვერსია | CIDR ნოტაცია |
|---|---|
| IPv4 | `95.130.119.0/24` |
| IPv6 | `2a11:83c0::/29` |

#### Linux {#tuist-runners-linux}

დაამატეთ დაშვების სიაში მთლიანი დიაპაზონი Linux runner-ების სამუშაოებისთვის:

| IP ვერსია | CIDR ნოტაცია |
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
