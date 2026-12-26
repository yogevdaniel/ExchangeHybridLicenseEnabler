# ExchangeHybridLicenseEnabler

> License Exchange hybrid users gradually, **without creating duplicate cloud mailboxes**.

## Disclaimer

> [!WARNING]
> **For lab and demonstration use only. Unofficial, and without any warranty.**
>
> - This is **not** a Microsoft product. It is not endorsed, supported or serviced by Microsoft.
> - It is provided **"as is"**, with no warranty of any kind, express or implied.
> - The authors accept **no liability** for damage, data loss (including deleted mailboxes), service disruption or cost.
> - It grants permissions in your tenant and can **permanently delete cloud mailboxes**. Review the code and test in a non-production lab. **Use at your own risk.**
>
> <p dir="rtl">לשימוש במעבדה בלבד. פרויקט לא רשמי, שאינו מוצר של Microsoft ואינו נתמך על ידה. ניתן "כמות שהוא", ללא כל אחריות. השימוש על אחריות המשתמש בלבד.</p>

![Dashboard](docs/images/dashboard.png)

## The problem

In Exchange hybrid, a synced user whose mailbox is still on-premises can receive an **Exchange Online license and also get a new cloud mailbox**. This happens when the cloud object has no `ExchangeGuid` (the on-premises mailbox GUID), or has a previous cloud mailbox. The user then has two mailboxes, which breaks mail flow and migration.

## The solution

```mermaid
flowchart LR
    Q[Queued users] --> P{Preflight}
    P -- unsafe --> B[Blocked, with reason and suggested fix]
    P -- safe --> G[Add to licensed group] --> M{Monitor}
    M -- no cloud mailbox --> OK[Protected]
    M -- migrated --> MG[Never deleted]
    M -- empty duplicate --> R[Remove safely and record evidence]
    M -- anything uncertain --> RV[Admin review]
```

- **Preflight** adds a user to the licensed group only if it is synced, has a usage location, is a `MailUser` with a non-empty `ExchangeGuid`, has no current or previous cloud mailbox, and has no Exchange plan from elsewhere.
- **Gradual rollout** with batch size, schedule, daily maximum and a **circuit breaker**.
- **Monitoring** records the `ExchangeGuid` baseline and checks members, more often while they are new.
- **Remediation** deletes only empty duplicates with a different GUID, no migration, no hold and no user content. Everything uncertain waits for an Admin.
- **Web app** (English/Hebrew with RTL, light/dark) for rollout, review, activity log, reports and settings.

### Safety guarantees

- A migrated mailbox (same GUID, or a migration or move request exists) is **never** deleted.
- A legal hold is **never** bypassed, even with Admin approval.
- Users added to the group outside the app are never deleted automatically.
- Deletion needs an empty mailbox, or an Admin who types the user's address to approve.
- A failed safety check always means "do not delete".

## Screenshots

_Shown with fictitious demo data._

| Review queue with evidence (dark) | Hebrew, right-to-left |
|---|---|
| ![Review queue](docs/images/review.png) | ![Users in Hebrew](docs/images/users.png) |

![Rollout wizard](docs/images/rollout.png)

| Setup window | Guide inside the app (Hebrew) |
|---|---|
| ![Setup window](docs/images/setup.png) | ![Guide](docs/images/guide.png) |

## Built with

PowerShell 7.4 on Azure Automation, Azure App Service (React, Fluent UI v9, Node), Azure Storage tables, Bicep, Microsoft Graph and Exchange Online PowerShell. Managed identities only, with no stored secrets or shared keys. See [Architecture](docs/ARCHITECTURE.md).

## Verification status

**Version 1.2.0 changed the engine, the setup and the permissions, and has only been tested automatically so far.** The lab results below are from version 1.0.

11 of the 12 required scenarios were verified live in a lab. A healthy synced hybrid user could not be produced there (no Exchange schema), so that scenario is covered by automated tests only. Details and other untested paths are in [Test results](docs/TEST-RESULTS.md).

The default mode is `ApprovalRequired`: nothing is deleted without an Admin's approval. Read the [disclaimer](#disclaimer).

## Requirements

- PowerShell 7.4 or later on the admin machine. No Node, build tools or GitHub access needed.
- Entra ID: Global Administrator, or Privileged Role Administrator + Exchange Administrator + (Cloud) Application Administrator + Groups Administrator + License Administrator.
- Azure: Owner on the subscription (or resource group), or Contributor + User Access Administrator.
- A license with a mailbox plan and free seats. Entra ID P1 for the scoped group permission (a broader fallback exists, and needs your approval).
- Exchange hybrid with `msExchMailboxGuid` synced to Entra ID.

## Deploy

### One command: download, extract and deploy

Paste into PowerShell on Windows. It installs PowerShell 7 with `winget` if it is missing, downloads the latest release, checks its SHA-256 and opens the setup window. No GitHub account is needed.

```powershell
& {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  if (-not (Get-Command pwsh -ErrorAction SilentlyContinue)) {
    winget install --id Microsoft.PowerShell --exact --source winget --accept-source-agreements --accept-package-agreements
    $env:Path += ";$env:ProgramFiles\PowerShell\7"
  }
  $dir = "$HOME\ExLicEnabler\$(Get-Date -Format yyyyMMdd-HHmmss)"
  $null = New-Item -ItemType Directory -Force $dir
  $url = 'https://github.com/yogevdaniel/ExchangeHybridLicenseEnabler/releases/latest/download/ExchangeHybridLicenseEnabler.zip'
  Invoke-WebRequest $url -OutFile "$dir\ExLic.zip" -UseBasicParsing
  Invoke-WebRequest "$url.sha256" -OutFile "$dir\ExLic.zip.sha256" -UseBasicParsing
  $expected = ((Get-Content "$dir\ExLic.zip.sha256" -Raw).Trim() -split '\s+')[0]
  if ((Get-FileHash "$dir\ExLic.zip" -Algorithm SHA256).Hash -ne $expected) { throw 'The downloaded file is damaged or was changed. Try again.' }
  Expand-Archive -LiteralPath "$dir\ExLic.zip" -DestinationPath $dir
  Set-Location (Get-ChildItem $dir -Directory | Select-Object -First 1).FullName
  Get-ChildItem -Recurse -File | Unblock-File
  pwsh -NoProfile -ExecutionPolicy Bypass -File .\Deploy-ExLicEnabler.ps1
}
```

The checksum finds a damaged or replaced file; it does not protect against a compromised GitHub account. The files and the deployment log stay in `%USERPROFILE%\ExLicEnabler\<timestamp>\`.

### From a downloaded ZIP

Extract the release ZIP and run in `pwsh`:

```powershell
Get-ChildItem -Recurse | Unblock-File
./Deploy-ExLicEnabler.ps1 -WhatIf   # preview, changes nothing
./Deploy-ExLicEnabler.ps1
```

Setup opens a window. Add `-Console` (or `"console": true` in the config file) to answer in the console instead; that is also used with `-Force` and when no desktop is available. Keep the PowerShell window open while the setup window works.

It signs you in (MFA supported), then asks only for what it cannot choose itself: the subscription (if you have several), the region, the license (if several fit) and approval of the permissions it lists. **Advanced options** (name prefix, group, service plans, App Service size, engine interval, first web Admin, alert email) have defaults. Mode, schedule, batch sizes and safety limits are set in the web app. It is safe to rerun after a failure or as an upgrade; an upgrade reuses the saved choices.

### Config file

To install without questions, download the ZIP instead of using the one command, and fill in `ExLic.config.json` next to the script (every key is explained inside it) before you run it. You can also pass another file with `-ConfigFile`, or load one in the setup window. Setup asks only for values that are missing or invalid, and reports all problems together. With every value and `"acceptPermissions": true` there are no questions, only the sign-in.

Unattended: add `-Force`. Nothing is asked; if anything is missing or invalid, every problem is printed and nothing is changed. `-Force` does not imply the approvals `acceptPermissions`, `allowGroupWithMembers`, `allowBroadGroupPermission` or `allowBroadExchangeRole`. Certificate app-only sign-in: `tenantId`, `applicationId` and `certificateThumbprint` (in the file or as parameters). The parameter files of earlier versions still work (`-ParameterFile`).

The license is applied to the whole managed group at once. If an existing group (chosen by ID or name) has members that would get a new mailbox plan, the script shows how many and asks you to type the number; unattended runs stop unless the config file has `"allowGroupWithMembers": true`.

## Remove

```powershell
./Remove-ExLicEnabler.ps1 -ResourceGroup rg-exlic -NamePrefix exlic
```

It removes only what the deployment created. Removing the group license or deleting the group removes members' licenses, so both are asked separately (`-RemoveGroupLicense`, `-RemoveGroup` for unattended runs).

## Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Permissions](docs/PERMISSIONS.md)
- [Operations and troubleshooting](docs/OPERATIONS.md)
- [Decisions and lab findings](docs/DECISIONS.md)
- [Test results](docs/TEST-RESULTS.md)

## Develop

```powershell
Invoke-Pester tests                                  # Pester 5+
Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./PSScriptAnalyzerSettings.psd1
cd webapp; npm install; npm test; npm run build      # commit webapp/dist
az bicep build --file infra/main.bicep --outfile infra/main.json
cd webapp; npm version 1.2.0 --no-git-tag-version    # the only place the version is kept
./scripts/New-ExLicRelease.ps1                       # runs every check, then packages; attach all four files in release\ to the GitHub release
```

`cd webapp; npm run dev` starts the UI with fake data (`?role=Reader|Operator|Admin`).

## License

[MIT](LICENSE). Read the [disclaimer](#disclaimer) before use.
