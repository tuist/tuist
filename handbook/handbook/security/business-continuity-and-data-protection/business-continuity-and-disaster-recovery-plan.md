---
{
  "title": "Business continuity and disaster recovery plan",
  "titleTemplate": ":title | Business continuity and data protection | Security | Tuist Handbook",
  "description": "The purpose of this business continuity plan is to prepare Tuist GmbH in the event of service outages caused by factors beyond our control (e.g., natural disasters, man-made events), and to restore services to the widest extent possible in a minimum time frame."
}
---
# Business continuity and disaster recovery plan

- **Policy owner:** Pedro Piñera Buendía
- **Effective date:** Oct 16, 2024

## Purpose

The purpose of this plan is to prepare Tuist GmbH for service outages caused by factors beyond our control (e.g., provider failures, natural disasters, man-made events), and to restore services to the widest extent possible in a minimum time frame.

## Scope

All Tuist GmbH systems that are business critical. This plan applies to all employees of Tuist GmbH and to relevant external parties, including consultants and contractors.

## General requirements

Tuist is a remote company without an office, so there is no site whose loss stops the company: people keep working from wherever they are. Business continuity is therefore about the services we run and the providers we depend on.

When a disaster affects production, the CTO decides on mitigation, and the CEO decides on anything that needs a business decision, such as taking the platform offline.

A disaster recovery test, including a restore from backup, shall be performed at least annually and recorded in Atlas.

## Communications and escalation

- Incidents are opened and paged through Grafana IRM, and coordinated in Slack.
- Customers are informed through [the status page](https://status.tuist.dev) and, where needed, by email.
- If Slack or Google Workspace is unavailable, the team coordinates by phone or a messenger agreed in advance.
- Every major incident gets a postmortem in Atlas.

Reporting and the incident process are described in [Incident response management](/security/human-and-incident-management/incident-response-management).

## Roles and responsibilities

| Role | Responsibility |
| --- | --- |
| Chief Technology Officer (CTO) | Leads recovery of infrastructure and services, decides on technical mitigation, and runs the annual disaster recovery test. |
| Chief Executive Officer (CEO) | Communicates with customers, partners, and authorities, and with the team about anything beyond the technical response. Makes business decisions during a disaster. |
| Engineers | Respond to pages through Grafana IRM, carry out recovery procedures, and keep the status page current. |

## Continuity of critical services

Procedures by scenario are in Appendix A. Recovery Time Objectives (RTO) and Recovery Point Objectives (RPO) are in Appendix B.

Our main protections are:

- PostgreSQL runs on CloudNativePG with replicas and backups to Tigris; ClickHouse is replicated and backed up to Tigris; the management cluster's etcd is snapshotted to Tigris hourly.
- Clusters, platform components, and applications are defined as code in the repository, so they can be recreated from Git and 1Password.
- macOS runner jobs fall back from the owned racks at NTT Berlin to rented hosts when the racks are unavailable.

## Plan activation

This plan is activated when a disaster makes a critical service unavailable beyond what normal incident response can handle, such as the loss of a provider region, a cluster, or a primary database.

## Version history

The version history of this document can be found in Tuist's [repository](https://github.com/tuist/tuist/commits/main/handbook).

## Appendix A - Business continuity procedures by scenario

### Hetzner region or cluster unavailable

1. Page through Grafana IRM and post on the status page.
2. If the cluster cannot be recovered in place, recreate it from the cluster definitions in the repository.
3. Restore PostgreSQL and ClickHouse from their Tigris backups and redeploy the applications.

### Tigris unavailable

1. Post on the status page. Customer artifacts and backups are unavailable until Tigris recovers.
2. Pause any job that would delete or rewrite data until it does.

### NTT Berlin rack unavailable

1. Jobs routed to the rack move to rented macOS hosts automatically.
2. Fix the rack remotely through its out-of-band management, or on site.

### SaaS tools down

- **Slack:** coordinate by the fallback agreed in advance.
- **Google Workspace:** existing sessions keep working; new logins to SSO-backed systems wait for recovery. Break-glass credentials are in 1Password.
- **GitHub:** deploys pause; urgent fixes wait or are applied with break-glass access by the CTO.
- **1Password:** running services keep their synchronized secrets; rotation waits for recovery.

## Appendix B - RTOs/RPOs

| Rank | Asset | Business Impact | Owner | Recovery Time Objective (RTO) | Recovery Point Objective (RPO) | Comments / Gaps |
| ---- | ----- | --------------- | ----- | ----------------------------- | ------------------------------ | --------------- |
| 1 | Kubernetes clusters | Core services | CTO | 1 hour | | The recovery might depend on the vendor. |
| 2 | PostgreSQL (CloudNativePG) | Core services | CTO | 1 hour | | |
| 3 | Tigris storage | Core services | CTO | 1 hour | | The recovery depends on the vendor. |
| 4 | ClickHouse | Analytics | CTO | 4 hours | | |
| 5 | GitHub | Inability to deploy fixes | CTO | 30 min | | The recovery depends on the vendor. |
| 6 | 1Password | Inability to rotate or add secrets | CTO | 30 min | | The recovery depends on the vendor. |
| 7 | Google Workspace | Inability to sign in to SSO-backed systems | CTO | 30 min | | The recovery depends on the vendor. |
| 8 | Slack | Inability to communicate with the team | CTO | 30 min | | The recovery depends on the vendor. |
| 9 | Owned racks at NTT Berlin | Rack-routed runner jobs move to rented hosts | CTO | 1 hour | | |
| 10 | Laptops | One person unable to work | The person | 1 business day | | |
