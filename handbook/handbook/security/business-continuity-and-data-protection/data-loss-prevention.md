---
{
  "title": "Data-loss prevention",
  "titleTemplate": ":title | Business continuity and data protection | Security | Tuist Handbook",
  "description": "This page outlines the strategies and mechanisms Tuist employs to prevent data loss, ensuring the security and continuity of company operations."
}
---
# Data-loss prevention

- **Policy owner:** Pedro Piñera Buendía
- **Effective Date:** December 23rd, 2024

## Purpose
This policy describes how Tuist prevents company and customer data from leaving the systems it controls, whether by accident, through a lost device, or on purpose.

## Scope
This policy applies to all Tuist employees, contractors, and anyone else with access to Tuist's systems, devices, or data.

## Approach
Tuist does not run mobile device management (MDM) on laptops, so it cannot technically block cloud storage or removable drives on them. Instead, data is kept off laptops in the first place, and access to where it lives is controlled centrally. (The self-hosted MDM in the infrastructure repository manages the Mac runner fleet, not people's laptops.)

### 1. Data stays in managed systems
- Customer data lives in the production databases and object storage, reached only through the access paths in the [Access control policy](/security/access-and-risk-management/access-control-policy).
- Company documents live in Atlas and Google Workspace, code in GitHub, and secrets in 1Password.
- Production secrets are synchronized from 1Password into the clusters by the External Secrets Operator. Human read-only cluster access excludes Secrets.

### 2. Access is central and revocable
- Google Workspace single sign-on with multi-factor authentication fronts Tailscale, Pomerium, Atlas, and the other company systems, so suspending one account ends a person's access everywhere.
- Access to customer data is limited to the people whose role needs it, and recorded as described in the [Logging and monitoring policy](/security/secure-development-and-operations/logging-and-monitoring-policy).

### 3. Rules for people
- Do not copy customer data or Confidential information to personal cloud storage, removable drives, or personal accounts.
- Do not export customer data unless a task requires it, and delete the export when the task is done.
- Report suspected data loss immediately to [incidents@tuist.dev](mailto:incidents@tuist.dev).

## Roles and Responsibilities
- **Policy Owner:** Responsible for overseeing this policy and its review.
- **CTO:** Configures and maintains the access controls described above.
- **Employees and Contractors:** Must comply with this policy and report any attempts to bypass these measures.

## Monitoring and Enforcement
- Access reviews under the Access control policy confirm that only current personnel can reach company and customer data.
- Any violations of this policy will be subject to investigation and may result in disciplinary actions, up to and including termination of employment.

## Version history
The version history of this document can be found in Tuist's [repository](https://github.com/tuist/tuist/commits/main/handbook).
