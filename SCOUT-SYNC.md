# Sync for Scout: work done while you were away

Written 2026-12-25. Continues from your last commit, `6f81d49` (N4). `SCOUT.md` stays the full specification; this file says what changed since and what is left.

## Status

**Every item in `SCOUT.md` is now implemented**, with the limits listed below. CI is green on Windows and Linux: 130 PowerShell tests, 41 web tests, ScriptAnalyzer, `webapp/dist` and Bicep drift. **Nothing has been tested against a live tenant**, and nothing was merged to `main` or released.

## Get the changes first

The work is on `claude/zealous-hawking-eb3mq9`, which contains all of your commits unchanged.

```bash
git fetch origin
git checkout fix/scout-work-order
git merge --ff-only origin/claude/zealous-hawking-eb3mq9
```

If `--ff-only` is refused, you have local commits that were never pushed: use a normal merge, keep both sides, and run all tests. Do not reset or force-push.

## What was added

| Commit | Content |
|---|---|
| `0383751` | N5: in-app guide for every role, with help next to each setting |
| `9878f27` | E14-E18, D5, O4, O5: finish the engine and web app items of the review |
| `641579a` | N3, D4, D6: setup window, full member count on removal, checked and hashed releases |
| `60edc99` | N3: fall back to a device code when no sign-in window works; update the documentation |
| `188ece1` | Temporary: print the window pictures in the CI log |
| `955491e` | N3: refusing is the default answer when setup asks for broader rights; test the real module behind the window |
| `91304e4` | N3: report the result of a real deployment to the window |

The "Temporary" commit only printed test pictures; the next commit removed it.

| Item | What it does now | Where |
|---|---|---|
| N5 | Guide page for every role in English and Hebrew, with search, anchors (`/guide#batchSize`) and the current value of each setting. An information button next to every field shows the same text. In First Setup it has no link out, so choices are not lost | `client/src/guide.ts`, `pages/Guide.tsx`, `components/SettingGuide.tsx`, `guide` section of `en.json` / `he.json` |
| N3 | WPF setup window by default. Console with `-Console`, `"console": true`, `-Force`, or no desktop | `scripts/ExLic.Window.*`, `Select-ExLicFrontEnd` |
| E14 | Time budget per phase (60/45/45 minutes); longest-unchecked members first; alert when members were not reached | `Test-ExLicBudgetSpent`, `Invoke-ExLicMonitor` |
| E15 | A kept mailbox can return to review (Admin, new `Reopen` request) and becomes `Removed` when the user leaves the group | `Invoke-ExLicRequest`, `POST /api/review/:id/reopen` |
| E16 | A duplicate can be approved or kept in every mode; outside `Auto` it raises an alert, also by email | `Test-ExLicReviewable`, `isReviewable` |
| E17 | Setup takes the engine lock and no longer rewrites an existing status; the health check writes its own row | `Initialize-ExLicSettings`, `Test-ExLicHealth` |
| E18 | `Retry-After` and `expires_on` are honoured; a 409 on an audit row and a 412 on our own lock renewal count as stored | `Get-ExLicRetryDelay`, `Write-ExLicAudit`, `Update-ExLicLock` |
| D4 | The removal warning counts all members | `Invoke-ExLicRemoval` |
| D5 | An unknown SKU is a failed check; a test keeps the two plan lists equal | `Get-ExLicUnknownSkus` |
| D6 | The release script runs all checks first and writes SHA-256 files; the README installer verifies them | `scripts/New-ExLicRelease.ps1`, `README.md` |
| O4 | `webapp/package.json` is the only version, now 1.2.0; the release script refuses anything else | - |
| O5 | Activity filters by date, action and result in storage, starts with 30 days and says so | `repo.ts`, `Activity.tsx` |

## Know this before you change anything

- **Window and deployment talk only through the bridge** (`New-ExLicBridge`, `Send-ExLicMessage`, `Request-ExLicReply` in `ExLic.Setup.psm1`). The deployment runs in a background runspace without a console, so a direct `Read-Host` there fails. Every new question needs a window branch and a test.
- **Closing the window** sets `Bridge.Stop`. The next Graph or Azure call throws, and the setup runbook is still deleted (S1). Code in `finally` that must call Azure needs `$script:Run.CleaningUp`.
- **`Get-ExLicDeploymentSteps` must match the `Step` log lines** of `Invoke-ExLicDeployment`, in order. A test checks it.
- **Sign-in tries** the Windows account window, then the browser, then a device code. Microsoft now documents that `Set-MgGraphOption -DisableLoginByWAM` has no effect, so for Graph the browser step may be skipped.
- **The guide is checked against the engine**: a new setting, state, role, page or reason code, or a changed limit, fails the tests until the guide text exists in both languages.
- The minimum ExchangeOnlineManagement version on the admin computer is now 3.7.2 (for `-DisableWAM`).
- Set `EXLIC_SHOTS` to a folder to save a picture of every window screen from the tests. CI stores them as the `setup-window` artifact.

## Left to do

1. **Review the commits above** as you would any other change. The window (`ExLic.Window.psm1`) and `Approve-ExLicDeployment` deserve the most attention.
2. **Lab test, only with the owner's approval.** Not verified so far:
   - A complete installation through the window, including all three sign-ins, with PowerShell from MSI and from the Microsoft Store. The tests use a stand-in for everything after sign-in.
   - Trying again after a failure, and closing the window in the middle of an installation.
   - Empty, full and faulty config files; an upgrade of a v1.0.5 deployment; `-ResetSettings`.
   - The rest of "Verify in a lab" in `SCOUT.md`, especially E1 with a real rename and E6 after license removal.
   - Seconds per user (E14). The budgets are estimates; document the supported group size once measured.
3. **Window accessibility by hand:** 200% scaling, high contrast, keyboard only, a screen reader. Only labels, focus and system colors were built in.
4. **Screenshots:** `dashboard.png`, `review.png`, `rollout.png` and `users.png` still show the old menu without Guide.
5. **`docs/TEST-RESULTS.md`** still describes the 1.0 lab run. Add the new results.
6. **O5, partly done:** pages are still cut in memory after the filtered read (at most 20,000 rows). Cursor paging was not built because the page shows a total.
7. **Hebrew text:** ask the owner to read the guide once.

## Release

**Owner decision, 2026-12-26: skip 1.1.0. The next release is 1.2.0, after the lab test.**

- Do not publish, tag or continue `release/1.1.0`. It has only the first fixes, and its web app reports version 1.0.0. Leave the branch in place unless the owner asks to delete it.
- Order: review the commits, lab test with the owner's approval, fix what it finds, then ask the owner to approve the merge and the release.
- **Merge to `main` and publish the 1.2.0 release together.** The new one-command installer in the README needs `ExchangeHybridLicenseEnabler.zip.sha256`, which release 1.0.5 does not have. If the README reaches `main` first, the command fails.
- Attach all four files from `release\` to the GitHub release. The owner publishes it.
