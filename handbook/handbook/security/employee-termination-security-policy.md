---
{
  "title": "Employee termination security policy",
  "titleTemplate": ":title | Security | Tuist Handbook",
  "description": "To ensure the secure handling of company assets and information upon employee termination, safeguarding both company and customer data. This policy establishes requirements for revoking access, returning assets, and protecting confidential information after an employee’s departure."
}
---
# Employee termination security policy

- **Policy owner:** Pedro Piñera Buendía
- **Effective Date:** 03.01.2025

## Purpose

This policy ensures the secure handling of company assets and information when an employee departs from Tuist GmbH. The policy defines procedures to mitigate any security risks associated with terminated employees, including the revocation of access, return of assets, and preservation of confidentiality.

## Scope

This policy applies to all employees, contractors, and temporary workers who have been granted access to Tuist GmbH’s systems, data, and physical assets.

## General Requirements

Upon termination of employment, Tuist GmbH shall:

1. **Revoke Access**: All access to company systems, networks, applications, and data shall be revoked immediately upon the termination of an employee’s contract. This includes the deactivation of all user accounts and credentials.
   
2. **Return of Company Assets**: All company-owned equipment, including but not limited to laptops, mobile devices, and documents, shall be returned to the company in a timely manner.

3. **Data Security**: Any sensitive data in the possession of the terminated employee, whether stored physically or digitally, must be returned, deleted, or encrypted in accordance with company data protection procedures.

4. **Non-Disclosure and Confidentiality**: The terminated employee shall continue to be bound by any non-disclosure agreements (NDAs) and confidentiality commitments made during their employment. They must not disclose, distribute, or use confidential company or customer data.

## Procedures

1. **Revocation of Access**:
   - The CTO shall revoke system access. Suspending the person's Google Workspace account ends single sign-on to every system behind it, including Tailscale and Pomerium. The CTO also removes the person from GitHub, 1Password, Slack, and any system not behind Google Workspace SSO, and records each step in the offboarding issue.
   - Tuist has no office, so there are no keys or badges to return. If the person was registered for access to the NTT Berlin data centres, the CTO removes them from NTT's access list.

2. **Exit Interviews**:
   - An exit interview should be conducted to remind the employee of their ongoing obligations regarding confidentiality and intellectual property protection.
   - Documentation of the termination process, including the return of assets and revocation of access, should be kept for auditing purposes.

3. **Documentation**:
   - All actions taken during the termination process should be documented in the employee’s termination file.
   - A signed acknowledgment of the return of assets and completion of security procedures should be obtained from the employee.

## Violations & Enforcement

Any failure to comply with this policy may result in the following actions:
- Immediate revocation of access to company systems.
- Disciplinary action in accordance with Tuist GmbH's procedures, up to and including legal action for the breach of confidentiality or misuse of company data.

## Exceptions

Requests for exceptions to this policy must be submitted in writing to the CEO and the CTO for review and approval.

## Version History

The version history of this document can be found in Tuist's [handbook](https://github.com/tuist/handbook) repository.
