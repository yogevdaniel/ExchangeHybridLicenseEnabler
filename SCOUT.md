# Work order for Scout: ExchangeHybridLicenseEnabler

Updated 2026-12-25 for `main` at `6fb0d5e` (release v1.0.5).

> **Stop: this work is finished on another branch. Do not start N3 or any other item.**
>
> Everything in this file is implemented on `claude/zealous-hawking-eb3mq9`, including your `a23419d`. Run the following, then read `SCOUT-SYNC.md`, which says what is left:
>
> ```bash
> git fetch origin
> git checkout fix/scout-work-order
> git merge origin/claude/zealous-hawking-eb3mq9
> ```

- **Part A** - fix the bugs found in the code review.
- **Part B** - new feature: short setup, config file, setup GUI, First Setup in the web app, and a Guide tab.

The review was done on `2ed4720` (v1.0.4). Since then only `README.md`, `LICENSE` and `scripts/New-ExLicRelease.ps1` changed, so **every bug in Part A is still open except the missing license file**, and the line numbers for the engine, deployment and web code are still correct. Nothing in this file has been implemented yet.

## Summary

The design is sound: state machine, preflight re-checked before each add, least-privilege intent, good web input validation.
However, several paths break the README guarantees "a migrated mailbox is never deleted" and "a failed safety check always means do not delete".

**Do not run `Auto` mode in production until all P0 items are fixed.** `ApprovalRequired` reduces the risk but does not remove it: E1, E2, E5 and E6 also affect approved deletions.

| Priority | Items | Meaning |
|---|---|---|
| P0 | E1-E6, D1 | Can delete the wrong data, bypass a safety control, or create the duplicates the tool should prevent |
| P1 | E7-E14, S1-S3, D2-D3, O1 | Rollout stalls, users go unmonitored, or permissions are wider than documented |
| P2 | E15-E18, D4-D6, O2-O5 | Correctness, operations and maintenance |
| Feature | N1-N5 | Part B |

**Evidence labels**

- **Reproduced**: a Pester test asserting the safe behaviour failed. It ran the real engine with the mocks from `tests/Engine.Tests.ps1`, not a live tenant.
- **Read**: found by reading the code; not executed.
- **Docs**: the code was read and the platform behaviour comes from Microsoft documentation.

## Rules for working on this

1. Never run `Deploy-ExLicEnabler.ps1` or `Remove-ExLicEnabler.ps1`, or call Graph, Exchange or Azure against a real tenant, without the owner's explicit approval. `-WhatIf` also signs in, so it needs approval too.
2. Work on a branch, one item (or one tightly related group) per commit. Do not merge or publish a release.
3. Write the failing test first, then the fix. Do not weaken or skip an existing test. If an item changes documented behaviour, update the document in the same commit.
4. When uncertain, fail closed: keep the mailbox, keep the state, ask for review.
5. Existing `users` rows must still load after your change (no destructive state migration).
6. Where an owner decision is still open, use the default in "Owner decisions" below and say so in your report. Do not stop the work for it.

## Owner decisions

| Topic | Default if the owner has not answered |
|---|---|
| E4: breaker window and deletion caps | Rolling 24 hours; at most 5 automatic deletions per run and 20 per day |
| E5: approval lifetime | 24 hours |
| S2: engine needs Graph `Application.Read.All` to verify the requester's role | Add it, and list it in the permission summary and `docs/PERMISSIONS.md` |
| O1: where alerts go | Optional `alertEmail` in setup; without it, create no email action and show "alerts not configured" in the web app |
| N3: GUI language | English, with all text in one resource file so Hebrew can be added |

## Order of work

1. **CI (O2, O3)**, so every later step is checked.
2. **Safety:** E1, E2, E5, E6, E7, E12. They share the identity, evidence and classification code.
3. **Breaker:** E3, E4.
4. **Flow:** E8, E9, E10, E11, E13.
5. **Permissions and deployment:** D1, D2, D3, S1, S2, S3, O1. Suggested release: **1.1.0**.
6. **Part B:** N1 and N2, then N4, N5, and N3 last. Suggested release: **1.2.0**.
7. E14 and the remaining P2 items.

Part B rewrites the same setup code as D1 and D3. Fix those first and keep their protections in the new flow. Prepare releases, but let the owner publish them.

---

# Part A: bug fixes

## P0: fix first

### E1. Remediation uses a stored UPN, so a rename can hit another person
**Reproduced.** `runbooks/ExLic.Engine.psm1:976-1016`, `:671`

Remediation steps after group removal use `$Record.upn`, which is saved when the record is created and never refreshed. Two outcomes were reproduced:

- The user is renamed and someone else receives the old address: `Set-User -PermanentlyClearPreviousMailboxInfo` runs against **the other person**.
- The user is renamed: Exchange finds nothing under the old name, and the user is marked `Remediated` while the mailbox still exists.

**Fix:** use the immutable object ID (`$Record.id`) as the Exchange identity everywhere. Refresh `upn` from Graph on each check. Before clearing, confirm that the returned object's `ExternalDirectoryObjectId` equals `$Record.id`.
**Done when:** both rename cases are tested, and no Exchange call takes its identity from `$Record.upn`.

### E2. The baseline GUID is erased, so a migrated mailbox can be deleted
**Reproduced.** `:803-829`, `:1102`

If a `Migrated` user leaves the group and is re-added outside the app, `baselineExchangeGuid` is set to `''`. The GUID match no longer protects the mailbox; the user becomes `NeedsReview`, and an approval deletes the migrated mailbox (when no migration or move request remains in Exchange).
A delayed Graph membership read could trigger the same sequence with no real change by anyone.

**Fix:** never discard a known baseline. Keep it, or its history, across `Removed`, outside additions and re-queue, and treat a match with any historical baseline as `Migrated`. Require two consecutive "missing" reads before setting `Removed`.
**Done when:** Migrated → removed → re-added outside → Approve is refused.

### E3. A circuit breaker trip is lost if the job is killed
**Reproduced** (5 duplicates deleted with threshold 3). `:886-891`, `:1237`

`paused` is held in memory and saved only at the end of the run, while each user's classification is saved immediately. If the job dies in between, the next run does not count those duplicates as new, does not trip the breaker, and deletes all of them. `addedToday` has the same weakness, so the daily maximum can be exceeded.

**Fix:** save status immediately when the breaker trips and after every add. Preferably derive the breaker from persisted data (see E4).

### E4. The circuit breaker misses the situations it exists for
**Reproduced.** `:866-890`

- Only `Duplicate` is counted. Five new mailboxes that already received mail are `Uncertain` and do not trip it.
- Only one run is counted. Three duplicates per run, for three runs, were all deleted (9 mailboxes) with threshold 3.
- Switching from `ReportOnly` to `Auto` deletes the whole backlog with no breaker check (5 of 5 deleted).

**Fix:** count every unexpected new cloud mailbox, whatever its content, over a rolling window (for example 24 hours) using a persisted `detectedUtc`. Add a separate cap on deletions per run and per day. Check the backlog when the mode changes to `Auto`.

### E5. An approval is not tied to what the Admin saw
**Reproduced.** `:924-934`, `:1134-1157`

An Admin reviewed an empty mailbox; 5,000 items arrived before the request was processed; the mailbox was still deleted. After approval, content and GUID changes are ignored. Pending approvals also never expire.

**Fix:** send the evidence timestamp, mailbox GUID and item count with the approval. Refuse if the GUID changed or the content grew, and return the user to review with new evidence. Re-check this before `RemoveFromGroup`. Expire approvals (for example after 24 hours).

### E6. Data can be purged without being checked or shown
**Reproduced.** `:989-1007`, `:894-909`

- **Mail that arrives during license removal.** Content is last checked before group removal, but the mailbox can stay live for hours. New mail did not stop the final clear in `Auto` mode.
- **An older soft-deleted mailbox.** The clear is per user, not per mailbox. A pre-existing soft-deleted mailbox was purged with the approved one, and the evidence never mentions it.
- **Holds added while waiting** are not checked while the mailbox is live. Lab finding F5 says the disconnected mailbox may not appear in the soft-deleted lookup, so such a hold can be missed. (**Read**)

**Fix:** while waiting, re-run the content, hold, migration and GUID checks on every run as long as the mailbox exists. Record soft-deleted mailboxes (GUID, holds) in the evidence. Clear only if the GUID matches the one in evidence and no other previous mailbox exists; otherwise go to review.

### D1. Deployment can license an existing group's members with no preflight
**Read.** `scripts/ExLic.Deploy.psm1:340-350`, `:448-457`, `:869-881`

If the owner chooses an existing group, the license is assigned to it without checking or showing its member count. Every member is licensed immediately, which creates the very duplicates this tool prevents. A group whose *name* matches `managedGroupName` is also adopted, without the cloud-only/assigned/security checks applied to a group chosen by ID.

**Fix:** apply the same validation on both paths. If the group has members and does not already carry this license, stop; in interactive mode show the count and require a typed confirmation, and in unattended mode require an explicit parameter. Show the count in the summary and in `-WhatIf`.

---

## P1: fix next

### E7. A failed Exchange read is treated as "no mailbox"
**Reproduced.** `:168`, `:572-580`, `:846-856`

- When the mailbox read throws, a `NeedsReview` user returns to `Added` and the audit says `MailboxNoLongerPresent`, which is false.
- `Invoke-ExLicExo` matches the broad text `not found`, so `The remote server returned an error: (404) Not Found.` becomes "object does not exist". This also affects `Get-MoveRequest`, where it means "no migration".
- A user that Exchange cannot find at all becomes `Protected` after the observation window.

**Fix:** add an `Unknown` classification that never changes state. Match specific Exchange error types or IDs. Require a positively identified `MailUser` with the expected GUID before `Protected`, and for the final `Verify` step.

### E8. One outage or a lack of seats empties the whole queue
**Reproduced.** `:752-764`

Blocked users do not count toward the batch, so the loop continues. With Exchange throttled, all 20 queued users became `Blocked` (batch size 2). With 3 free seats, the other 17 became `Blocked`. Each must then be queued again by hand.

**Fix:** treat `CheckFailed` and `NoSeat` as temporary: keep the user `Queued` with a reason and retry time. Stop the batch when seats run out or after several consecutive check failures.

### E9. One bad user stops the run for everyone
**Reproduced.** `:770`, `:813-884`, `:748`

An exception for one user aborts the monitor or the batch; remediation and additions for others never run. In the batch case the same user is first again next time, and `lastBatchDate` is already saved, so that day's batch is lost.

**Fix:** handle errors per user, record them on the user, and continue. Stop only on global failures such as a lost lock or no token. Set `lastBatchDate` after the batch, and report `PartialSuccess`.

### E10. Users re-added after an approved cleanup are never monitored again
**Reproduced.** `:831`, `:1011-1014`, `:1101-1102`, `:1124`

`approvedBy` is not cleared after `Remediated`, `ClearBlock` or `Queue`, and the monitor skips any user that has it. The user stays `Added` forever, even with a new duplicate.

**Fix:** clear `approvedBy` when remediation completes and again on `Queue`. Skip monitoring only while remediation is active. Repair existing rows when they are loaded.

### E11. A request that cannot be saved blocks the engine
**Reproduced** with a simulated storage error. `:1204-1208`

The result is saved outside the `try`. If the save fails, the run fails and the request stays `Pending`, so every later run repeats it and fails. This is reachable: a 500-user preflight result measured about 927,000 bytes with short names, close to the Table storage entity limit of 1 MiB. A job killed partway also repeats the request from the start.

**Fix:** store preflight results per user or in chunks, and save a small summary row. Add an attempt counter and mark the request `Failed` after 3 attempts.

### E12. Migration detection misses users whose UPN differs from their SMTP address
**Reproduced.** `:657-667`

Migration users are matched by UPN only. The list is also cached for the whole run, so the "re-check before every destructive step" can use old data; organization holds are cached too.

**Fix:** match on object ID or mailbox GUID and all proxy addresses. Bypass the cache immediately before a destructive step.

### E13. A license from another source is found only after group removal
**Reproduced.** `:951-973`

The user loses the group license, and only then does the engine discover that cleanup cannot proceed.
**Fix:** check other Exchange sources in the `Evidence` step and in `Approve`, before any change. Keep the later check as well.

### E14. Large tenants may never reach additions or remediation
**Docs + Read; not measured.** `:1264-1268`

Users are processed one at a time, monitoring always runs first, and Azure Automation stops cloud jobs after about 3 hours. Beyond some group size, monitoring could use every run.

**Fix:** measure seconds per user in a lab, set a time budget per phase, process the longest-unchecked users first, and document the supported size.

### S1. The web identity can start the deployment runbook
**Docs + Read; confirm live.** `infra/main.bicep:281-289`

`Automation Job Operator` is granted on the whole Automation account. Microsoft documents that this allows starting any published runbook. `docs/DECISIONS.md` and the runbook header say the web identity has no rights on `Initialize-ExLicDeployment`, which accepts arbitrary settings and a reset flag. A compromised web app could change the mode, target group or safety thresholds.

**Fix:** move the setup runbook to a separate Automation account, or remove it after deployment. A custom role alone does not limit jobs to one runbook. Correct the documents.

### S2. The engine trusts the role written by the web app
**Reproduced** (a row claiming `Admin` for an unknown user was accepted). `:1061-1062`

`docs/ARCHITECTURE.md` says the engine re-checks the requester's role. It only reads `requestedByRole` from the row, and the web identity can write any row in `requests`.

**Fix:** for `Approve`, `Reject`, `Settings` and `Resume`, look up `requestedById` in the app role assignments through Graph.
This needs Graph `Application.Read.All`, the least-privileged permission documented for that lookup. If the owner declines it, correct the document instead.

### S3. The audit trail can be altered by the identity it audits
**Read.** `infra/main.bicep:250-258`, `runbooks/ExLic.Engine.psm1:471-472`

The engine has write and delete access to the `audit` table. The copy sent to `Write-Verbose` is dropped because `logVerbose` is `false`.
**Fix:** also send audit events to Log Analytics or immutable storage. Consider granting the engine table rights individually, with add-only access for `audit`.

### D2. The custom Exchange role can end up broader than documented
**Read.** `scripts/Set-ExLicExchange.ps1:38-42`

If the role is created but restricting `Set-User` fails, the retry sees that the role exists and skips the restriction. The engine then keeps the wider `Set-User` parameters while deployment reports success.
**Fix:** on every run, verify the role's cmdlets and parameters, correct any difference, and fail if they still do not match.

### D3. Group permission can widen silently and is never narrowed
**Read.** `scripts/ExLic.Deploy.psm1:516-549`

Any scoped-role failure falls back to tenant-wide `GroupMember.ReadWrite.All`. Choosing a different managed group on upgrade causes this, because the administrative unit still holds the old group. When the scoped role later succeeds, the broad permission is not removed (the Exchange fallback is removed). The confirmation summary does not mention either fallback.

**Fix:** require explicit consent for each fallback (a parameter in unattended mode), remove the broad permission after the scoped role works, and handle a group change.

### O1. The default mode is `Auto`, and nobody is notified of problems
**Read.** `runbooks/ExLic.Engine.psm1:43`, `deploy.parameters.sample.json`, `scripts/ExLic.Deploy.psm1:391`, `infra/main.bicep`

The README recommends starting in `ReportOnly` or `ApprovalRequired`, but every default is `Auto`. Alerts appear only inside the web app; there is no Azure Monitor rule for a tripped breaker, failed job or missing run.

**Fix:** default to `ApprovalRequired`. Add an action group with alerts for failed jobs, no successful run in N intervals, a tripped breaker and waiting reviews. Show a stale-engine warning on the dashboard.

---

## P2: improvements

| ID | Issue | Location | Suggested fix |
|---|---|---|---|
| E15 | **Reproduced.** `Kept` has no exit, even after the user leaves the group | `:805`, `:831`, `:1094`, `:1122` | Move to `Removed` when the user leaves; add "return to review" |
| E16 | **Reproduced.** In `ReportOnly`, a duplicate cannot be approved and raises no alert, although `DECISIONS.md` says approval works in every mode | `:872`, `:1136`, `:1225` | Allow approval from `Duplicate`; add an alert |
| E17 | **Read.** Setup and health check rewrite `status` without the lock and can overwrite a breaker trip | `:1315`, `:1323` | Use the lock or ETag; make the health check write to its own row |
| E18 | **Read.** Audit insert retried after a lost response returns 409 and aborts the step; `Retry-After` is ignored; token lifetime is assumed to be 45 minutes | `:285-299`, `:281` | Treat 409 on the same key as success; honour `Retry-After` and `expires_on` |
| D4 | **Read.** Removal counts only the first page of group members (100 by default) in its warning | `ExLic.Deploy.psm1:971` | Use `$count` or paging |
| D5 | **Read.** Mailbox plan names are duplicated in two modules, and a SKU missing from `subscribedSkus` is silently ignored | engine `:18-22`, `:110`; deploy `:20-24` | Test that the lists match; report an unknown SKU as a failed check |
| D6 | **Read.** The one-command installer downloads and runs the ZIP with no integrity check, and nothing checks that tests ran or `webapp/dist` is current | `README.md`, `scripts/New-ExLicRelease.ps1` | Run tests and build before packaging; publish SHA-256 with the release and verify it in the installer. This detects a damaged or swapped file, not a compromised GitHub account; code signing would be the stronger step |
| O2 | No CI in the repository | - | Pester, ScriptAnalyzer, `npm ci`/test/typecheck/build, dist drift, Bicep/JSON drift |
| O3 | Two deployment tests fail when the Az modules are not installed | `tests/Deploy.Tests.ps1` | Declare the requirement or add stubs |
| O4 | Web app reports version `1.0.0` while the release is 1.0.5 (the `LICENSE` part is **done** in v1.0.5) | `webapp/package.json` | One version source, set by the release script |
| O5 | **Read.** Activity and reports load up to 20,000 rows per month partition, then filter in memory; the UI covers 12 months without saying so | `webapp/server/src/repo.ts:104-117` | Filter by date in the query, use cursor paging, show the limit |

---

# Part B: short setup, First Setup and in-app guide

## Goal

Today `Read-ExLicAnswers` (`scripts/ExLic.Deploy.psm1:307-398`) asks up to about 18 questions, and many are about daily operation, not installation. The new flow:

```mermaid
flowchart LR
    C[ExLic.config.json] --> V{Validate}
    V -- complete and valid --> D[Deploy automatically]
    V -- missing or invalid values --> Q[Ask only for those: GUI, or console with -Console]
    Q --> V
    D --> W[Web app: First Setup by an Admin]
    W --> R[Rollout can start]
```

**Principle:** setup asks only what is needed to create resources or needs a privileged sign-in. Everything else is set in the web app.

| Where | Values |
|---|---|
| Setup: always asked if there is no value and no single obvious choice | Subscription (only if more than one), region, license SKU (only if more than one fits), permission approval |
| Setup: **Advanced**, has a default, never asked | Name prefix `exlic`, resource group `rg-<prefix>`, new managed group `ExLic-<prefix>-Exchange`, mailbox service plans of the SKU, App Service `B1`, engine interval 30 minutes, first web Admin = signed-in user, alert email = empty |
| Web app: First Setup | Remediation mode, add schedule (on/off, days, time, time zone), batch size, daily maximum, observation window, protected check interval, circuit breaker threshold, remediation timeout, organization retention as hold, default theme and language |

The license, group and engine interval stay in setup on purpose: changing them needs permissions the web app must not have.
An app-only sign-in has no user name, so the first web Admin becomes a required value in that case.

---

## N1. Config file in the ZIP

Add `ExLic.config.json` to the root of the repository and the release ZIP. All values are empty, and each has a short comment (what it is, allowed values, default). PowerShell 7.4 `ConvertFrom-Json` accepts `//` comments; this was checked on 7.4.6.

```jsonc
{
  // Fill in what you know and run Deploy-ExLicEnabler.ps1. Setup asks only for what is missing or invalid.
  // Do not put passwords or secrets in this file.

  "console": false,             // true = text setup instead of the window
  "acceptPermissions": false,   // true = you read docs/PERMISSIONS.md and approve granting those permissions

  // Sign-in (empty = interactive). For certificate sign-in fill in all three.
  "tenantId": "",
  "applicationId": "",
  "certificateThumbprint": "",

  // Main values
  "subscriptionId": "",         // ID or name
  "location": "",               // for example westeurope
  "skuPartNumber": "",          // for example SPE_E5

  // Advanced: empty = default
  "namePrefix": "",
  "resourceGroup": "",
  "managedGroupName": "",       // use the name OR the ID, not both
  "managedGroupId": "",
  "servicePlans": [],
  "appServiceSku": "",
  "monitorIntervalMinutes": null,
  "webAdminUpn": "",
  "alertEmail": "",

  // Risk approvals: leave false unless setup told you why it is needed
  "allowGroupWithMembers": false,
  "allowBroadGroupPermission": false,
  "allowBroadExchangeRole": false,

  // Optional: prefills First Setup in the web app. An Admin still confirms it there.
  "firstSetup": {
    "mode": "", "scheduleEnabled": null, "scheduleDays": [], "scheduleTime": "", "timeZone": "",
    "batchSize": null, "maxPerDay": null, "observationHours": null, "protectedIntervalHours": null,
    "circuitBreakerThreshold": null, "remediationTimeoutHours": null, "treatOrgRetentionAsHold": null,
    "theme": "", "language": ""
  }
}
```

**Loading**

1. Use `-ConfigFile <path>`, otherwise `ExLic.config.json` next to the script. Keep `-ParameterFile` as an alias and accept the old flat file; map its operational keys to `firstSetup`.
2. Priority: command line, then config file, then saved answers of an existing deployment, then default.
3. Empty string, `null` and empty array mean "not filled in". `0` and `false` are real values.
4. An unknown key gives a warning with the closest known name. Broken JSON shows the line number and offers: fix and retry, continue without the file, or cancel.

**Validation: all of it before the first change in the tenant or Azure**

| Stage | Checks |
|---|---|
| Before sign-in | Types, formats, ranges, contradictions (group name and ID both set, partial certificate details), `firstSetup` using the same limits as `Test-ExLicSettings` |
| After sign-in | Directory and Azure roles; subscription enabled and in this tenant; region valid and with capacity; resource group usable; name prefix not used by another deployment; SKU has a mailbox plan and free seats; service plans belong to the SKU and include a mailbox plan; group exists, is of the right type, and its member count; the Admin user exists |

**Behaviour**

- Everything valid and `acceptPermissions` is `true`: no questions at all. Only the Microsoft sign-in (MFA) may appear; with certificate details there is none. The permission summary is still shown and logged.
- Something missing or invalid: list **all** problems together, then ask again only for those values. Show the rejected value and a plain reason. Re-validate and repeat until valid or cancelled. Never silently replace an invalid value with a default.
- A value that turns out to be unusable later, such as a region without quota, is asked for again in the same way and does not end the run.
- `-Force` means unattended: never prompt. If anything is missing or invalid, print every problem and exit with a non-zero code before any change. `-Force` does not imply `acceptPermissions` or the three risk approvals.
- After success, offer to save the answers to a config file. Never write `acceptPermissions` or the risk approvals as `true` in it.

## N2. Fewer questions

Rewrite `Read-ExLicAnswers` as three separate parts, with no console or GUI code inside the first two:

1. `Get-ExLicSetupSchema`: one table with name, type, default, validator, label, help text and whether it is Basic or Advanced.
2. `Test-ExLicSetupAnswers`: returns all problems as `name`, `code`, `message`.
3. A front end (console or GUI) that asks for a given list of names.

The console and GUI must use the same schema and validator, so they cannot drift apart.

- Choose automatically when only one subscription or suitable SKU exists. Show the choice in the summary.
- Console mode asks at most four things on a fresh install: subscription, region, SKU, permission approval. One extra prompt, "Change advanced options? [y/N]", is allowed.
- An upgrade uses the saved answers and asks only for permission approval, unless a saved value is no longer valid.
- Remove the operational questions (schedule days, time, time zone, batch size, daily maximum, mode, observation, breaker).

## N3. Setup window (GUI) by default

`Deploy-ExLicEnabler.ps1` opens a window by default. Use the console when **any** of these is true:

- `-Console` was used, or `"console": true` is in the config file
- `-Force` was used
- No desktop is available (Linux, macOS, Server Core, remote session) or the window cannot be created. Say so in one line and continue in the console; this is not an error.

**Technology:** WPF from PowerShell 7 on Windows, with no extra downloads. Check that the thread is STA before loading XAML and restart `pwsh` with `-STA` if needed. Keep the script parseable by Windows PowerShell 5.1 so the version message still works.

**Screens**

1. **Welcome:** what will be installed, "Load config file", Sign in.
2. **Basics:** subscription, region, license. Pre-filled. An **Advanced** section is collapsed. Invalid values from the config file are marked on the field with the reason; Advanced opens by itself if a problem is inside it.
3. **Permissions and summary:** the list from `Show-ExLicSummary`, a checkbox to approve, and buttons **Preview** (`-WhatIf`) and **Install**.
4. **Progress:** the real steps with status, current message, elapsed time and "Open log".
5. **Finish:** health results and **Open web app to complete First Setup**. On failure: the reason, what to do, Retry, Open log.

With a complete valid config, go straight from sign-in to Progress.

**Rules**

- Run the deployment in a separate runspace and pass messages through a thread-safe queue. The window must stay responsive. `Write-ExLicLog` and prompts must go through a replaceable front end, not directly to `Write-Host` and `Read-Host`.
- **Sign-in is the main risk.** Azure, Graph and Exchange sign in separately, and Windows account sign-in (WAM) needs a parent window handle; without one it fails with "A window handle must be configured". Prototype all three first. If WAM fails, use browser sign-in for this process only. `Connect-ExchangeOnline -DisableWAM` needs module 3.7.2 or later, while setup currently accepts 3.5.0. Offer device code as a last resort. Check the equivalent Az and Graph options against the installed module versions.
- Closing during deployment asks for confirmation and explains that a rerun continues from completed steps.
- Keyboard use, visible focus, screen reader names, 100-200% scaling and high contrast must work.
- Add the new files to `$items` in `scripts/New-ExLicRelease.ps1`; it packages only the files listed there.
- `Remove-ExLicEnabler.ps1` stays a console script.

## N4. First Setup in the web app

**Stored state:** add `setupCompletedUtc` and `setupCompletedBy` to the settings row, both read-only through `/api/settings`. `Initialize-ExLicSettings` must handle:

| Case | Result |
|---|---|
| New deployment | Not completed. Seed defaults plus valid `firstSetup` values, and record which came from the file in `setupPrefilled` |
| Upgrade from 1.0.x (settings exist, field missing) | Mark completed; keep every setting. No interruption for existing customers |
| `-ResetSettings` | Not completed again. Setup must warn that additions and cleanup pause until an Admin confirms |

**The engine enforces it, not only the UI.** Until setup is completed, the engine may process `CompleteSetup` and settings changes, run read-only preflight and detection, and update status. It must **not** add members, start or continue remediation, or accept `Queue` or `Approve`. A missing field counts as not completed.

**API and engine**

- `POST /api/setup/complete` (Admin only) with the full settings object. Use the same validation as `PUT /api/settings`, then submit a new `CompleteSetup` request.
- The engine checks the role (S2), validates again, saves settings and completion **in one write**, and writes an audit entry. If setup is already completed, refuse; do not overwrite.
- `/rollout/queue`, `/review/*/approve`, and `/run` with `AddBatch` or `Remediate` return `409 setupRequired` before completion.
- Return the completion state from `/api/me` or `/api/dashboard` so the client can route.

**Experience**

- An Admin opening the app before completion lands on `/setup`. The Guide stays reachable. Operators and Readers see "An Admin needs to complete First Setup" and can read the Guide.
- Steps: 1. What this app does, language and theme. 2. What to do with duplicates (mode). 3. When and how many users to add. 4. Monitoring and safety, with recommended values and details collapsed. 5. Review and finish.
- Every field shows a one-sentence explanation and a link to its Guide entry. Use the same field components as the Settings page, not a copy.
- Recommended values are pre-selected, so accepting them takes only Next and Finish. The mode defaults to **ApprovalRequired**. Choosing `Auto` shows a clear warning that mailboxes will be deleted without a person approving.
- Suggest the browser's time zone unless the config file supplied one. Remove `Asia/Jerusalem` as the silent default for new installs.
- After Finish, show progress: the engine must start before the settings are saved, which can take a few minutes. Handle "job did not start", failure with retry, a page refresh, and two Admins finishing at the same time.
- Then go to the Dashboard with a "Next: choose users" link to Rollout.

## N5. Guide tab

Add a **Guide** page (`/guide`, Hebrew: "מדריך") to the navigation for **every role**. A person who never read the README must be able to understand from it what the app is for, what it will do to users and mailboxes, and what each setting changes.

**Content, in this order**

1. **In one minute:** the problem (a user with an on-premises mailbox gets an Exchange Online license and receives a second, empty cloud mailbox), why it hurts (split mail, broken migration), and what the app does.
2. **How it works:** a simple diagram: Queue → Preflight → Add to group → Monitor → Protected / Migrated / Cleanup / Review.
3. **What the app will never do:** the safety guarantees. Publish each one only after the related Part A fix is in; the text must be true of the code.
4. **First steps:** choose users, run preflight, queue, watch the Dashboard, handle reviews.
5. **Pages, roles and user states:** one or two sentences each, for all 11 states in `STATES` and all three roles.
6. **Settings reference:** the table below.
7. **Alerts and common problems:** from `docs/OPERATIONS.md`, plus every reason code with its suggested fix (reuse the existing `reasons` texts).
8. **Glossary:** hybrid, MailUser, ExchangeGuid, baseline, hold, soft-deleted mailbox, SKU, circuit breaker.

**Settings reference.** For each setting show: what it does, default and allowed range, what happens if you raise or lower it, a recommendation, and an example. These are the facts to write from. They describe the current code, except where a Part A or Part B change is named:

| Setting | Default, range | What it does | Effect and advice |
|---|---|---|---|
| Remediation mode | `ApprovalRequired` (new default) | What happens when an empty duplicate mailbox is found. `ReportOnly`: only reports. `ApprovalRequired`: an Admin approves each deletion. `Auto`: deletes empty duplicates that pass every safety check | **All three modes still add users.** The mode controls deletion only. Start with `ApprovalRequired` |
| Add queued users automatically | On | Turns the scheduled batch on or off | Off: users wait in the queue until someone uses Run now |
| Days, time, time zone | Sunday-Thursday, 09:00, browser time zone | The batch starts on the first engine run at or after this time | **One batch per scheduled day.** Choose hours when someone can respond |
| Batch size | 10, 1-1000 | Most users added in one batch | Since there is one scheduled batch per day, this is also the normal daily pace. Raise it after the first batches succeed |
| Maximum users per day | 50, 1-10000 | Upper limit for the day, including extra batches started with Run now | Matters only when batches are also started manually. Example: batch 10 and maximum 50 means 10 a day by schedule, up to 50 with Run now |
| Observation window | 72 hours, 1-720 | How long a new user is checked on every engine run before becoming Protected | Longer is safer but slower to finish. Protected users are still checked |
| Protected users check interval | 6 hours, 1-168 | How often settled users are checked again | Lower finds late problems sooner but makes runs longer |
| Circuit breaker threshold | 3, 0-1000 | Pauses additions and automatic deletions when **more than** this number of new cloud mailboxes appears. Now counted per run; per 24 hours after E4 | Low is safer. 0 pauses at the first one. After a pause, find the cause before choosing Resume |
| Remediation timeout | 48 hours, 1-720 | How long a cleanup may take before it goes to review | License removal can take hours. Too low creates unnecessary reviews |
| Treat organization retention as a hold | On | Mailboxes covered by an organization-wide retention policy are never deleted | Keep it on unless compliance has approved otherwise. Litigation and mailbox holds always block deletion |
| Default theme, default language | System, English | Defaults for people who have not chosen their own | Cosmetic only |
| Managed group, license, engine interval | From setup | Shown, not editable. The group gives its members the license; the interval is how often the engine runs | Change by running setup again. Never add users to the group by hand |

**Implementation**

- Keep the text in the existing `en.json` and `he.json` so the current key-parity test covers it. Write natural Hebrew using the terms already in `he.json`, not a literal translation. Test RTL.
- Take ranges from `RANGES` and defaults from `DEFAULT_SETTINGS`; do not type the numbers into the text.
- On Settings and First Setup, add an info button per field that opens its Guide entry (`/guide#batchSize`). The current router ignores the hash and scrolls to the top when the section changes (`router.tsx:17-25`, `Layout.tsx:123-130`), so add hash support with focus on the target.
- Add a search box and a table of contents. Everything is in the app itself: no external links are needed to understand it, and the current CSP stays unchanged.
- Correct the existing Settings hint for the circuit breaker: it also pauses automatic deletions, not only additions.

## Done when

**Automated tests**

| Area | Must prove |
|---|---|
| Config | Empty template, full file, comments, broken JSON, unknown key, wrong types, `0`/`false` not treated as empty, old flat file, priority order |
| Validation | Several errors reported together; only failing values are asked again; no change is made before validation passes; `-Force` exits non-zero with every problem |
| Front end choice | GUI by default; console for `-Console`, config, `-Force` and no desktop; both use the same schema |
| Questions | Fresh console install asks at most the four listed questions; a full config asks none |
| First Setup | Fresh, upgrade and reset cases; engine refuses add, queue, approve and remediation before completion even if the web app is bypassed; second completion refused; Operator gets 403 |
| Guide | Every key in `EDITABLE_KEYS`, every state, role and reason code has text in both languages; anchors resolve; Reader can open it |
| Package | Release ZIP contains the config template with empty values and all GUI files |

**Manual checks:** GUI at 100% and 200% scaling, keyboard only, screen reader names. First Setup and Guide in light/dark, English/Hebrew, desktop and 375 px.

**Documents to update:** `README.md` (one command opens the window; to use the config file, download the ZIP, fill it in, then run), `docs/ARCHITECTURE.md`, `docs/OPERATIONS.md`, `docs/PERMISSIONS.md` (`acceptPermissions` counts as the confirmation), `docs/DECISIONS.md` and the screenshots. Replace `deploy.parameters.sample.json` with the new config file.

---

# Verification and reporting

## Test baseline

| Check | Result on `2ed4720` (the code it covers is identical in `6fb0d5e`) |
|---|---|
| Engine tests (Pester 5.7.1, PowerShell 7.4.6, Linux) | 26 of 26 passed |
| Deployment tests | 1 of 3 passed; the other 2 need the Az modules, which were not installed |
| Web tests and typecheck | 28 of 28 passed; typecheck clean |
| Web build compared with `webapp/dist` | Same, except line endings in two HTML files |
| `npm audit` | 0 known vulnerabilities |
| ScriptAnalyzer, Bicep build, live tenant | **Not run** |

```powershell
Invoke-Pester tests
Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./PSScriptAnalyzerSettings.psd1
```

```bash
cd webapp && npm ci && npm test && npm run typecheck && npm run build
```

Existing mocks hide some of these defects. For example, the fake Exchange lookup takes the user ID from the part of the UPN before `@`, so it cannot detect E1. Make the fakes look users up by their *current* UPN and by object ID.

## Verify in a lab (owner approval required)

1. S1: with the web identity, try to start `Initialize-ExLicDeployment`.
2. E1: Exchange cmdlets accept the object ID as identity for synced users in every step.
3. E6: what `Get-Mailbox -SoftDeletedMailbox` returns after license removal, and whether archive mailbox and Teams chat data are visible to the content check. The engine reads only the primary mailbox.
4. Scenario 1 (healthy synced hybrid user), which the project has never verified live.
5. E14: seconds per user, to set the supported group size.

6. N3: all three sign-ins (Azure, Graph, Exchange) complete from the GUI, on Windows 10/11, with PowerShell installed both by `winget`/MSI and from the Microsoft Store.
7. N1-N4 end to end: empty config, full config, config with errors, and an upgrade of a v1.0.5 deployment.

## Report back

For each item give: ID, status (fixed / not reproduced / needs decision), commit, the test that failed before and passes now, and anything not verified. Do not mark an item fixed without such a test, or a stated reason why one is not possible.

## References

- [Azure Automation role-based access control](https://learn.microsoft.com/en-us/azure/automation/automation-role-based-access-control)
- [List app role assignments (least-privileged permission)](https://learn.microsoft.com/en-us/graph/api/serviceprincipal-list-approleassignedto?view=graph-rest-1.0)
- [Connect-ExchangeOnline, including `-DisableWAM`](https://learn.microsoft.com/en-us/powershell/module/exchangepowershell/connect-exchangeonline?view=exchange-ps)
- [Runbook execution and fair share](https://learn.microsoft.com/en-us/azure/automation/automation-runbook-execution)
