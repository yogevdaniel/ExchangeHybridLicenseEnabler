# Decisions and lab findings

## Lab findings (reproduction)

| # | Finding | Consequence |
|---|---------|-------------|
| F1 | A `MailUser` with a non-empty `ExchangeGuid` that is assigned an E5 license stays a `MailUser`; no mailbox is created (verified with a cloud `MailUser`). | Confirms fact 1: the `ExchangeGuid` is what prevents provisioning. |
| F2 | **Duplicate reproduced:** a synced user with no `ExchangeGuid`, added to a licensed group, received a new `UserMailbox` with a new GUID within about 2.5 minutes. | Root cause: the on-premises mailbox GUID (`msExchMailboxGuid`) is not present on the cloud object when the Exchange plan is provisioned. |
| F3 | Without the Exchange AD schema, synced users appear in Exchange Online as `User` (not `MailUser`), and `Enable-MailUser` / `Set-MailUser` cannot add a GUID to a synced object. | A healthy synced hybrid user cannot be produced in this lab. Covered by unit tests; see TEST-RESULTS. |
| F4 | A new, unused mailbox already contains one **hidden** item in Calendar (`ItemsInFolder=1`, `VisibleItemsInFolder=0`). | "User content" is measured with `VisibleItemsInFolder` on non-system folders, plus `Deletions`. Mail and calendar events were verified to count. |
| F5 | About one minute after removing the group license, the object is no longer a mailbox and `PreviousRecipientTypeDetails=UserMailbox`. No entry appears in `Get-Mailbox -SoftDeletedMailbox` (the mailbox is disconnected). | Remediation and preflight rely on `PreviousRecipientTypeDetails` as well as soft-deleted lookup. |
| F6 | `Set-User -PermanentlyClearPreviousMailboxInfo` succeeds on a synced object and sets the marker to `None`. | Manual cleanup sequence proven before automating it. |
| F7 | Delicensing Resiliency is available only to tenants with more than 1000 non-trial licenses (Microsoft Learn). | `Expedite-Delicensing` path is implemented but not verified live. |
| F8 | `Get-MoveRequest` reports "No such request exists in the specified index" when there is no move. | Treated as "no migration"; other errors still make the user uncertain. |
| F9 | A governance policy (SFI) set storage public network access to Disabled after deployment. | State storage uses a network security perimeter (see below). |

## Design decisions

- **ExchangeOnlineManagement pinned to 3.9.2.** Versions 3.10+ require PowerShell 7.6, while the runtime environment is 7.4.
- **No Graph or Az modules in the engine.** Graph and Table storage are called with managed identity tokens over REST, which avoids assembly conflicts with ExchangeOnlineManagement.
- **Mailbox plans are an explicit list** (Standard, Enterprise, Deskless/Kiosk, Essentials and Government/Education variants). `EXCHANGE_S_FOUNDATION`, `EXCHANGE_ANALYTICS` and archive plans do not create mailboxes and are ignored.
- **Org-wide retention policies count as a hold** by default (Admin setting `treatOrgRetentionAsHold`). The safe default means no automatic deletion in tenants with mailbox retention policies.
- **The web app never changes state directly.** It writes request rows and starts the runbook; the engine validates roles again, performs the change and writes the audit entry.
- **Users added outside the app are never deleted automatically**, even when the mailbox looks empty.
- **Remediation modes apply to deletions.** `ReportOnly` and `ApprovalRequired` still allow controlled additions. An Admin approval is honoured in every mode, but never overrides a hold, a migration or a baseline GUID match.
- **Network security perimeter for state storage.** Governance policies commonly force storage public network access off, and Automation cloud jobs cannot use private endpoints. An NSP admits identities from the subscription only, without policy exemptions.
- **A second runbook for deployment actions, removed after deployment.** The web identity's `Automation Job Operator` role covers the whole account, so it could start any published runbook; only the engine is left published.
- **Ownership markers** (resource group tag, group description, app tag, administrative unit description) let rerun and removal work after a partially failed deployment.
- **Regions** may have Automation or App Service quota limits; pick another region if deployment reports a quota error.
- **Azure resources use the prefix**; one deployment per prefix and tenant, because the app name, administrative unit and Exchange role group are tenant wide.
- **The setup window is WPF from PowerShell 7**, so nothing extra is downloaded. Closing it during the installation stops at the next request, so the setup runbook is still removed. Sign-in tries the Windows account window, then the browser, then a device code: the Graph module no longer allows turning the Windows window off.
- **A duplicate can be decided by an Admin in every mode**, also in `ReportOnly`, where it additionally raises an alert.
- **Setup asks only what creates resources or needs a privileged sign-in.** Operational settings are set in the web app; the license, group and engine interval stay in setup because changing them needs permissions the web app must not have.
