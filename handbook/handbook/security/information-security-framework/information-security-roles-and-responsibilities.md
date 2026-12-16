---
{
  "title": "Information Security Roles and Responsibilities",
  "titleTemplate": ":title | Information security framework | Security | Tuist Handbook",
  "description": "This document outlines the roles and responsibilities within Tuist GmbH, which is critical for effective communication of information security policies and standards."
}
---
# Information Security Roles and Responsibilities

- **Policy owner:** Pedro Piñera Buendía
- **Effective date:** Oct 16, 2024

## Statement of policy

Tuist GmbH is committed to conducting business in compliance with all applicable laws, regulations, and company policies. This policy states who is responsible for protecting Tuist GmbH's information systems and data.

## Objective

Define clear responsibilities for information security, so that everyone knows who decides, who implements, and who to tell when something goes wrong.

## Applicability

This policy applies to all Tuist GmbH infrastructure, systems, employees, and contractors.

## Audience

All Tuist GmbH employees and contractors, and anyone else with access to Tuist GmbH information or infrastructure.

## Roles and responsibilities

Tuist is a small remote company. It has no board of directors, HR department, or IT department; their duties are held by the roles below. Who holds each role is listed in [Leadership](/company/leadership).

| **Role** | **Responsibilities** |
| --- | --- |
| **Chief Executive Officer (CEO) and Compliance Officer** (Pedro Piñera) | - Approves spending on security and privacy. <br> - Accepts risks on behalf of the company. <br> - Owns the security policies and their annual review. <br> - Responsible for compliance with contractual commitments and with data protection and security laws and frameworks (GDPR, SOC 2). <br> - Hiring, onboarding, offboarding, and people matters, including security awareness training. <br> - Communication with customers, authorities, and other external parties during incidents. |
| **Chief Technology Officer (CTO)**, holding the CIO, CISO, and IT Manager duties (Marek Fořt) | - Designs, implements, operates, and monitors security controls for infrastructure and software development. <br> - Conducts risk assessments and maintains the risk register. <br> - Owns identity and access management: Google Workspace SSO, Tailscale, Pomerium, GitHub, and 1Password. <br> - Owns vulnerability management and approves exceptions to technical policies. <br> - Leads incident response and disaster recovery. <br> - Reports security risks to the CEO at least annually. |
| **Engineers** | - Build and operate systems following the [Secure development policy](/security/secure-development-and-operations/secure-development-policy) and [Operations security policy](/security/secure-development-and-operations/operations-security-policy). <br> - Review each other's changes. <br> - Respond to alerts routed through Grafana IRM. |
| **System owners** | - Maintain the confidentiality, integrity, and availability of the systems they own. <br> - Approve access requests for those systems. |
| **Everyone** (employees and contractors) | - Follow company policies. <br> - Protect the information and devices they use. <br> - Report incidents, anomalies, and weaknesses to [incidents@tuist.dev](mailto:incidents@tuist.dev). |

## Policy compliance

The CTO measures compliance with this policy through reviews, internal and external audits, and feedback to the policy owner. Exceptions must be approved by the CEO in advance. Non-compliance can result in disciplinary action up to and including termination of employment or contract.

## Version history

The version history of this document can be found in Tuist's [repository](https://github.com/tuist/tuist/commits/main/handbook).
