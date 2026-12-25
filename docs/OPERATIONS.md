# Operations and troubleshooting

## First Setup

On a new installation (or after `-ResetSettings`) the web app opens on **First Setup** for Admins: mode, schedule, batch sizes and safety limits, with recommended values pre-selected (the mode is `ApprovalRequired`). Until an Admin finishes it, the engine only detects and previews: no additions, queueing, approvals or deletions, even if the web app is bypassed. Upgrades of existing deployments are not interrupted.

## Guide in the app

The **Guide** page explains the purpose of the app, every page, role, user state and reason, and each setting with its default, limits and effect. The information button next to a setting shows the same text.

## Daily use

1. **Rollout**: choose users (search, CSV with a `upn` column, or a source group), run preflight, queue the passing users.
2. The engine adds them by schedule, up to the batch size and daily maximum.
3. Watch the **Dashboard** and clear the **Review queue**.
4. The default mode is `ApprovalRequired`: every deletion waits in the review queue. Choose `Auto` once you trust the results, or `ReportOnly` to only observe. The dashboard warns when the engine misses several runs.

## Alerts

With an `alertEmail` in setup, Azure Monitor emails when an engine job fails, no run completes (within 1-3 hours, depending on the interval), the circuit breaker is tripped or users wait for review. Without it the dashboard shows "Alerts are not configured". Rerun setup with `'none'` (interactive) to turn them off.

| Alert | Action |
|-------|--------|
| Additions paused (circuit breaker) | Find the common cause (usually `ExchangeGuid` sync), then **Resume** (Admin). |
| Users waiting for review | Open the review queue. Check evidence before approving: deletion is irreversible. |
| Added outside the app | Add users through the app; outside users are never deleted automatically. |
| Duplicate mailboxes were found (`ReportOnly`) | Decide in the review queue: approve the deletion or keep the mailbox. |
| Group members were not checked | The last run used its time. The next run continues; if it repeats, raise the protected users check interval. |
| Run failed | Open the Automation job output, or query `AzureDiagnostics` in Log Analytics. |

## Troubleshooting

| Symptom | Cause and fix |
|---------|---------------|
| Preflight: `NoExchangeGuid` / `NotMailUser` | `msExchMailboxGuid` is not synced. Enable Exchange hybrid in Entra Connect, or set the GUID on-premises with `Set-RemoteMailbox -ExchangeGuid`. |
| Deployment: no quota in the region | The script checks App Service capacity before creating anything and asks for another region (unattended runs stop; change `location`). Automation account quota errors stop the run: rerun and choose another region. |
| Deployment health check fails on Exchange | Role group changes can take up to an hour. Rerun the script. |
| Deployment warns it fell back to **Exchange Recipient Administrator** | Creating the least-privilege role group failed; the warning gives the reason. Rerun once fixed: when the role group succeeds, the broader role is removed. |
| `Access to the path ...\WindowsApps\...\Scripts is denied` (before 1.0.2) | PowerShell from the Microsoft Store run as administrator, with an old PowerShellGet in the user's modules. Fixed in 1.0.2; rerun. |
| Web **Settings** cannot be saved: invalid time zone (before 1.0.2) | A Windows time zone ID was stored. Rerun the deployment with 1.0.2; it is converted to an IANA name such as `Asia/Jerusalem`. |
| Runbook 403 on storage | RBAC propagation (retried automatically). Check the perimeter association if it persists. |
| Exchange module errors in the runbook | The module is pinned to 3.9.2 because 3.10+ needs PowerShell 7.6. |
| "Another run holds the lock" | A job is running or was killed; its lease expires after 15 minutes. |
| Setup window does not open | Windows with a desktop is needed. Setup continues in the console; `-Console` chooses it directly. |
| Sign-in window does not appear | It can be behind the setup window. After a failed sign-in choose **Use a code instead**, or start setup with `-UseDeviceAuthentication`. |
| User stuck in `Remediating` | License removal can take hours; runs resume automatically. After `remediationTimeoutHours` it goes to review. |

## Upgrade

Extract the new release and rerun `Deploy-ExLicEnabler.ps1`. The existing deployment is found by its resource tags and its choices are reused; only permission approval (or a value that is no longer valid) is asked. Settings changed in the web app are kept unless you add `-ResetSettings`.

## Logs and data

- Deployment log: `exlic-deploy-*.log` (no tokens).
- Manifest: Automation variable `ExLicManifest` and `exlic-manifest-<prefix>.json`.
- Audit: `audit` table (read-only in the app), retained until the deployment is removed. Export CSV from Reports before removal.
- Audit copy: each event is also written to the job's verbose stream and reaches Log Analytics (90 days), which the engine identity cannot change. Query: `AzureDiagnostics | where Category == "JobStreams" and ResultDescription startswith "AUDIT "`.

## Cost

Approximately a B1 App Service plan plus small Automation, storage and log usage. Longer engine intervals reduce job minutes.
