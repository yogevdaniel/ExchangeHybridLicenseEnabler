# Architecture

```mermaid
flowchart LR
    Admin((Users)) -->|Entra sign-in, app roles| Web[App Service: React + API]
    Web -->|reads state, writes requests| T[(Storage tables)]
    Web -->|starts jobs| AA[Automation: Invoke-ExLicEngine]
    Sched[Hourly schedules] --> AA
    AA -->|state, audit| T
    AA -->|group members, users, SKUs| Graph[Microsoft Graph]
    AA -->|recipients, mailbox facts, cleanup| EXO[Exchange Online]
    AA --> LA[Log Analytics]
    Web --> AI[Application Insights]
    subgraph Perimeter[Network security perimeter]
      T
    end
```

## Components

| Component | Purpose |
|-----------|---------|
| `Invoke-ExLicEngine` runbook (PowerShell 7.4) | All state changes: preflight, additions, monitoring, remediation, web requests. |
| `Initialize-ExLicDeployment` runbook | Deployment only: seeds settings and runs health checks. Deployment deletes it when it finishes, because the web identity can start any published runbook in the account. |
| Setup window (`scripts/ExLic.Window.*`) | Shows questions and progress on Windows. The deployment runs in a background runspace and exchanges messages with the window through a bridge; the console uses the same schema and checks (`ExLic.Setup.psm1`). |
| Web app | Reads tables, writes request rows, starts the engine. Never calls Exchange or changes groups. |
| Storage tables | `config`, `users`, `requests`, `audit`, `metrics`, `locks`. Entra authentication only, shared keys disabled. |
| Network security perimeter | Lets only identities from this subscription reach storage, while public network access stays closed. |

## Engine run

Until an Admin completes **First Setup** (`setupCompletedUtc` in the settings row), runs only detect, preview and update status, and `Queue` and `Approve` requests are refused. `CompleteSetup` saves the settings and the completion in one write; a second one is refused.

1. Take a lease in `locks` (15 minutes, renewed during work), so jobs never overlap.
2. Process pending web requests. The engine re-checks the requester's role; for Admin actions it looks the requester up in the web app's role assignments rather than trusting the request row. A request is tried at most 3 times; preflight results are stored 50 users per row (`requests` table, partition `res`).
3. **Detect**: list members, record outside additions and removals, classify due members. No deletions here.
4. Trip the **circuit breaker** if more than the threshold of new cloud mailboxes (any content) appeared within 24 hours. It pauses additions and automatic deletions until an Admin resumes; switching to `Auto` with a larger backlog also pauses.
5. **Remediate** (`Auto` mode or Admin-approved): a resumable state machine. Automatic deletions are capped at 5 per run and 20 per 24 hours.
6. **Add** the next batch when the schedule is due. A user that fails preflight is `Blocked`; a temporary failure (a check that could not run, or no free seat) keeps the user `Queued` and retries later, and the batch stops when seats run out or after three consecutive check failures.
7. Update status, alerts and daily metrics.

Azure Automation stops a cloud job after three hours, so monitoring, cleanup and additions each have a time budget (60, 45 and 45 minutes). Members are checked longest-unchecked first, and a run that ends early reports how many are left; the next run starts with them.

## User states

```mermaid
stateDiagram-v2
    [*] --> Queued
    Queued --> Blocked: preflight failed
    Queued --> Added: preflight passed
    Added --> Protected: observation window passed
    Added --> Migrated: GUID = baseline or migration
    Added --> Duplicate: new GUID, empty, no hold
    Added --> NeedsReview: uncertain
    Duplicate --> Remediating
    NeedsReview --> Duplicate: Admin approves
    Duplicate --> Kept: Admin keeps mailbox
    NeedsReview --> Kept: Admin keeps mailbox
    Kept --> NeedsReview: Admin returns it to review
    Kept --> Removed: left the group
    Remediating --> Remediated
    Remediating --> NeedsReview: hold, other plan, timeout
    Remediated --> Removed: Operator clears block
```

## Remediation steps

`Evidence` → `RemoveFromGroup` → `VerifyNoOtherPlan` → `Delicensing` → `WaitForMailUser` → `ClearPreviousInfo` → `Verify`.
Each step is idempotent and saved before the next one. Safety checks (migration, baseline, hold, content, a second Exchange license source) are repeated before destructive steps, and on every run while the mailbox is still live during license removal. A duplicate whose Exchange plan also comes from a direct assignment or another group goes to review before anything changes, and cannot be approved until that source is removed. Approval never overrides a hold or migration. The previous mailbox is cleared only when no other soft-deleted mailbox exists, because clearing purges them all.

An approval covers only what the Admin reviewed: if the mailbox GUID changed or it holds more user items, the deletion is refused and the user returns to review with new evidence. An approval expires if the deletion has not started within 24 hours. It is cleared when the cleanup ends, so a user added again is monitored like any other.

## Duplicate classification

| Condition | Result |
|-----------|--------|
| GUID equals any baseline ever recorded for the user, or a migration user / move request exists | Migrated, never deleted |
| New GUID, no migration, no hold, no visible items | Duplicate |
| No baseline, added outside, hold, content, another previous mailbox, or a check failed | NeedsReview |
| Exchange cannot be read, or cannot find the user | Unknown: nothing changes, the next run checks again |

A user becomes `Protected`, and a cleanup is reported as done, only when Exchange positively returns a `MailUser` with the baseline GUID. A user who never had a baseline is done once Exchange returns a `MailUser` or `User` without a mailbox.

Baselines are never discarded, including when a user leaves the group and returns. A member is marked `Removed` only after two consecutive engine runs no longer find it in the group.

"Content" means visible items in any non-system folder, including deleted items. New mailboxes contain hidden system items, which are ignored.
