# Sync for Scout: work done while you were away

Written 2026-12-25. Continues from your last commit, `6f81d49` (N4). `SCOUT.md` stays the full specification; this file says what changed since and what is left.

## Status on 2026-12-26

- **The owner stopped you on 2026-12-26 and the work was finished here.** Every item in `SCOUT.md` is implemented, with the limits listed below. Do not build N3 or any other item again.
- Your last commit, `a23419d` (N5), is merged. Both of us had built the guide; the version described below stayed, because it is also checked against the engine limits and shows current values. From yours it took the saved First Setup draft, the guide link for people who wait for First Setup, two "never" entries, the lock question and a clearer Hebrew sentence.
- CI is green on Windows and Linux: 135 PowerShell tests, 41 web tests, ScriptAnalyzer, `webapp/dist` and Bicep drift. **Nothing has been tested against a live tenant.**
- The 1.2.0 package is built and with the owner. It is **not published**. `main` has only the notice in `SCOUT.md`.

**Your next task: publish release 1.2.0**, as described under "Release". The owner approved publishing it before the lab test. After that, build nothing new: wait for the owner's lab results (`LAB-TEST.md`) and fix only what they find.

## Get the changes first

The work is on `claude/zealous-hawking-eb3mq9`, which contains all of your commits, including `a23419d`.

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
| `5f6d19a` | Test a whole installation against a simulated tenant; ask only for the region after a quota problem |
| `c062c76` | Prepare 1.2.0: lab checklist, current screenshots and honest test status |
| next | Finish the cleanup of users who return to the type `User` (no on-premises Exchange attributes); they were stuck in `Remediating` until the timeout |

The "Temporary" commit only printed test pictures; the next commit removed it.

| Item | What it does now | Where |
|---|---|---|
| N5 | Guide page for every role in English and Hebrew, with search, anchors (`/guide#batchSize`) and the current value of each setting. An information button next to every field shows the same text. First Setup keeps the choices made so far while someone reads the guide | `client/src/guide.ts`, `pages/Guide.tsx`, `components/SettingGuide.tsx`, `guide` section of `en.json` / `he.json` |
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

The owner tests the 1.2.0 package (`LAB-TEST.md`, in Hebrew). Fix what the test finds, in small commits, and ask the owner before you change anything in a tenant.

1. **Review the commits above** as you would any other change. The window (`ExLic.Window.psm1`) and `Approve-ExLicDeployment` deserve the most attention.
2. **Not verified live so far:**
   - A complete installation through the window, including all three sign-ins, with PowerShell from MSI and from the Microsoft Store. A whole installation is tested only against simulated Azure and Graph.
   - Trying again after a failure, and closing the window in the middle of an installation.
   - Empty, full and faulty config files; an upgrade of a v1.0.5 deployment; `-ResetSettings`.
   - The rest of "Verify in a lab" in `SCOUT.md`, especially E1 with a real rename and E6 after license removal.
   - Seconds per user (E14). The budgets are estimates; document the supported group size once measured.
3. **Window accessibility by hand:** 200% scaling, high contrast, keyboard only, a screen reader. Only labels, focus and system colors were built in.
4. **`docs/TEST-RESULTS.md` and the README status** say that 1.2.0 has only automated tests. Add the lab results.
5. **O5, partly done:** pages are still cut in memory after the filtered read (at most 20,000 rows). Cursor paging was not built because the page shows a total.
6. **Hebrew text:** ask the owner to read the guide once.

## Release

**Owner decisions:** skip 1.1.0 (2026-12-26), and publish 1.2.0 before the lab test. Do not publish, tag or continue `release/1.1.0`; leave the branch in place.

1. Use the four files the owner downloaded. Both ZIP files must have the SHA-256 `ea13ad4dc9f61c329561f0dc2d40c469aab62b5910f2d26a9acbffac6f6db69b`. Older files with the same names exist; do not use them.
2. If they are missing, build them on this branch with `scripts/New-ExLicRelease.ps1` (needs Node 24 and Pester 5.7.1). Do not use `-SkipChecks`. A rebuilt ZIP has a different hash because it contains file times; that is expected.
3. Create the release: tag `v1.2.0`, target `claude/zealous-hawking-eb3mq9`, all four files attached, marked as latest. The notes must say that it was tested automatically only.
4. Download `releases/latest/download/ExchangeHybridLicenseEnabler.zip` and its `.sha256` without signing in, and compare them.
5. **Do not merge to `main`.** The new installer in the README needs this release, so the merge comes after it, and the owner asks for it separately.
