---
{
  "title": "Physical security policy",
  "titleTemplate": ":title | Physical and asset security | Security | Tuist Handbook",
  "description": "To prevent unauthorized physical access or damage to the organization's information and information processing facilities."
}
---
# Physical security policy

- **Policy owner:** Pedro Piñera Buendía
- **Effective date:** Oct 16, 2024

## Purpose

To prevent unauthorized physical access to, or damage to, Tuist GmbH's information and information processing facilities.

## Scope

Tuist is a remote company without an office. This policy covers the places where Tuist GmbH information is processed:

- Provider data centres that host rented infrastructure (Hetzner, Scaleway, OVHcloud) and managed services (Tigris, Cloudflare, Grafana Cloud, Google Workspace, GitHub, 1Password).
- Servers Tuist GmbH owns, in its racks at the NTT Berlin data centres.
- The places where employees and contractors work, and the laptops they use.

It applies to all employees, contractors, and third parties with physical access to any of these.

## Provider data centres

Physical security of rented and managed infrastructure is the provider's responsibility, as described in the [Shared responsibility model](/security/shared-responsibility-model). Tuist GmbH assesses each provider's physical and environmental controls, through its SOC 2 or ISO 27001 reports or equivalent, as part of the [Third-party risk management policy](/security/access-and-risk-management/third-party-risk-management-policy).

## Owned servers in colocation

Tuist GmbH owns the servers, switches, and power equipment in its racks at NTT Berlin. NTT operates the buildings and is responsible for the perimeter, entry controls, visitor management, video surveillance, fire suppression, climate control, and backup power. Tuist GmbH is responsible for:

- **Who may enter.** Only personnel registered with NTT may access the racks. The CTO maintains that list, removes people when they no longer need access, and reviews it at least annually.
- **Visits.** Visits are for installing, replacing, or repairing equipment. Anyone a Tuist GmbH person brings along stays with them, and the Tuist GmbH person is accountable for what they do.
- **Remote management.** Machines are managed remotely over the tailnet. Management interfaces (AMT, BMCs, switch management) are not reachable from the internet.
- **Disks.** Drives that leave the rack are wiped or destroyed according to the [Asset management policy](/security/physical-and-asset-security/asset-management-policy).

## Working locations and laptops

People choose where they work. Wherever that is, they shall:

- Lock their screen when leaving the laptop, and never leave it unattended in public.
- Avoid working on Confidential information where others can read the screen.
- Keep printed Confidential information to a minimum and shred it when no longer needed.
- Report a lost or stolen device immediately to [incidents@tuist.dev](mailto:incidents@tuist.dev).

The rules for devices are in the [Information security policy](/security/information-security-framework/information-security-policy).

## Exceptions

Requests for an exception to this policy must be submitted to the CTO for approval.

## Violations & enforcement

Any known violations of this policy should be reported to the CTO. Violations of this policy can result in immediate withdrawal or suspension of system and network privileges and/or disciplinary action in accordance with company procedures up to and including termination of employment.

## Version history

The version history of this document can be found in Tuist's [repository](https://github.com/tuist/tuist/commits/main/handbook).
