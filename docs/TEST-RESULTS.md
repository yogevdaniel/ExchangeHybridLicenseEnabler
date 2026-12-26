# Test results

## Version 1.2.0: automated tests only

Tested on Windows and Linux without a tenant: the engine against a simulated Exchange, Graph and storage, a whole installation (unattended, through the window, with a region without quota, a failure and a retry) against simulated Azure and Graph, the real setup window with a stand-in installation, and the web app with fake data. Exchange, Graph, Azure and all interactive sign-ins still need a live test.

## Version 1.0: lab run

Lab run on 2026-12-24 (tenant without an on-premises Exchange organization or Exchange AD schema, one free E5 seat).
"Live" means executed against real Entra ID, Exchange Online, Azure Automation and the deployed web app.

### Required scenarios

| # | Scenario | Result | How verified |
|---|----------|--------|--------------|
| 1 | Healthy hybrid user added, no cloud mailbox, `Protected` | Pass (tests) | **Not verified live**: a synced `MailUser` with `ExchangeGuid` cannot be produced without the Exchange schema. Pester scenario 1. Live: a cloud `MailUser` with `ExchangeGuid` received E5 and no mailbox was created (the Exchange behaviour the design relies on). |
| 2 | Empty `ExchangeGuid` | Pass | Live: web preflight blocked synced users (`NoExchangeGuid`, `NotMailUser`). Pester. |
| 3 | Previous cloud mailbox | Pass | Live: web preflight blocked `exlic-test-prev` with `PreviousMailbox (UserMailbox)`. Pester. |
| 4 | Empty duplicate removed, `Remediated`, logged | Pass | Live (baseline seeded, see below): classified duplicate, evidence recorded, removed from group, previous mailbox info cleared, `Remediated`. Pester. |
| 5 | Duplicate containing mail is not deleted | Pass | Live: mailbox with Inbox/Sent items went to `NeedsReview` with folder counts. Pester. |
| 6 | Mailbox on hold | Pass | Live: litigation hold → `NeedsReview`; Admin approval refused ("A hold applies"). Pester. |
| 7 | Migrated user never deleted | Pass | Live (baseline seeded with the mailbox's own GUID): classified `Migrated`, never removed. Pester covers same GUID and migration user. |
| 8 | Exchange plan also assigned elsewhere | Pass | Live: direct E5 plus group E5 → `NeedsReview (OtherExchangeSource)`; direct license untouched. Pester. |
| 9 | Added outside the app | Pass | Live: detected, `NeedsReview`, no automatic deletion. Pester. |
| 10 | Interrupted remediation resumes | Pass | Live: remediation waited for license removal and resumed in later runs without repeating steps. Pester simulates a crash before clearing the mailbox info. Killing a running job was not tested live; its lock expires after 15 minutes. |
| 11 | Circuit breaker | Pass | Live with threshold 0 (one seat available): breaker tripped, nothing deleted, Admin resumed from the web app. Pester covers 5 duplicates with threshold 3. |
| 12 | `Reader` calls Admin API | Pass | Live: `Reader` token got 403 on settings, approve, resume and run; anonymous got 401. API unit tests. |

**Seeded baseline (scenarios 4, 7, 11):** synced users in this lab have no `ExchangeGuid`, so preflight correctly refuses to add them.
To exercise the monitoring path, a temporary lab-only runbook recorded a baseline for a test user, emulating a hybrid user whose
GUID existed at preflight. No safety check was changed. The harness was removed afterwards.

## Other live checks

- Web app in Chromium in all four Light/Dark × English/Hebrew combinations, including a 375 px mobile width; axe-core WCAG 2.2 AA scan found only the known Fluent UI focus-sentinel false positive (`aria-hidden-focus`).
- Deploy: fresh run, rerun as upgrade after a partial failure, `-WhatIf`.
- Approve dialog stays disabled until the exact UPN is typed.
- Scoped `Groups Administrator` (administrative unit) can add and remove members of the managed group.
- The custom Exchange role can run `Set-User -PermanentlyClearPreviousMailboxInfo`.

## Deployment lifecycle (live)

- Deploy from a clean clone → release ZIP → extracted folder: succeeded without manual steps (storage, graph, exchange and web health `ok`).
- A second run changed nothing: snapshots of resources, Azure and directory role assignments, app roles, schedules, app registration and group license were identical.
- `Remove-ExLicEnabler.ps1 -RemoveGroupLicense -RemoveGroup` left no resource group, app registration, service principal, administrative unit, group, role assignment or Exchange role group/role/service principal. Deleted managed identities stay in the Entra recycle bin until Azure purges them.
- Capacity limits hit and handled during testing: Automation account quota and App Service quota in some regions.

## Not verified live

- Scenario 1 end to end through preflight (see above).
- `Expedite-Delicensing` (Delicensing Resiliency needs more than 1000 non-trial licenses).
- The interactive Exchange Online sign-in of the deploy script (lab runs used certificate app-only sign-in; a manual run exercised the interactive Azure and Graph sign-in).
