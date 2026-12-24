# Work order for Scout: ExchangeHybridLicenseEnabler review

Code review of commit `2ed4720` (v1.0.4), 2026-12-24. All line numbers refer to that commit.
No product code was changed. This file lists what to fix, why, and how to know it is done.

## Summary

The design is sound: state machine, preflight re-checked before each add, least-privilege intent, good web input validation.
However, several paths break the README guarantees "a migrated mailbox is never deleted" and "a failed safety check always means do not delete".

**Do not run `Auto` mode in production until all P0 items are fixed.** `ApprovalRequired` reduces the risk but does not remove it: E1, E2, E5 and E6 also affect approved deletions.

| Priority | Items | Meaning |
|---|---|---|
| P0 | E1-E6, D1 | Can delete the wrong data, bypass a safety control, or create the duplicates the tool should prevent |
| P1 | E7-E14, S1-S3, D2-D3, O1 | Rollout stalls, users go unmonitored, or permissions are wider than documented |
| P2 | E15-E18, D4-D6, O2-O5 | Correctness, operations and maintenance |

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
6. Items marked **Owner decision** need an answer before you implement them.

---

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
**Owner decision:** window length and deletion caps.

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
**Owner decision:** this needs an extra Graph read permission. The alternative is to accept the risk and correct the document.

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
**Owner decision:** notification address or channel.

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
| D6 | **Read.** Release ZIP has no checksum, and nothing checks that tests ran or `webapp/dist` is current | `scripts/New-ExLicRelease.ps1` | Run tests and build first; publish SHA-256; verify it in the README installer |
| O2 | No CI in the repository | - | Pester, ScriptAnalyzer, `npm ci`/test/typecheck/build, dist drift, Bicep/JSON drift |
| O3 | Two deployment tests fail when the Az modules are not installed | `tests/Deploy.Tests.ps1` | Declare the requirement or add stubs |
| O4 | Web app reports version `1.0.0` while the release is 1.0.4; no `LICENSE` file | `webapp/package.json` | One version source; owner chooses a license |
| O5 | **Read.** Activity and reports load up to 20,000 rows per month partition, then filter in memory; the UI covers 12 months without saying so | `webapp/server/src/repo.ts:104-117` | Filter by date in the query, use cursor paging, show the limit |

## Suggested order

1. **Safety:** E1, E2, E5, E6, E7, E12. They share the identity, evidence and classification code.
2. **Breaker:** E3, E4.
3. **Flow:** E8, E9, E10, E11, E13.
4. **Deployment and permissions:** D1, D2, D3, S1, S2, S3, O1.
5. **CI (O2)** can start at any time and helps every later step. Then E14 and the rest of P2.

## Test baseline

| Check | Result on `2ed4720` |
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

## Report back

For each item give: ID, status (fixed / not reproduced / needs decision), commit, the test that failed before and passes now, and anything not verified. Do not mark an item fixed without such a test, or a stated reason why one is not possible.

## References

- [Azure Automation role-based access control](https://learn.microsoft.com/en-us/azure/automation/automation-role-based-access-control)
- [Runbook execution and fair share](https://learn.microsoft.com/en-us/azure/automation/automation-runbook-execution)
