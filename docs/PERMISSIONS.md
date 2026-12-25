# Permissions

The deployment script lists these and asks for confirmation before granting them; `"acceptPermissions": true` in the config file counts as that confirmation. Broader fallbacks need their own approval.

## Engine identity (Automation managed identity)

| Permission | Why |
|------------|-----|
| Graph `User.Read.All` | Read sync status, usage location and license assignments. |
| Graph `GroupMember.Read.All` | List managed group members. |
| Graph `Organization.Read.All` | Read SKUs and free seats. |
| Graph `Application.Read.All` | Confirm from the web app's role assignments that whoever requested an approval, rejection, settings change or breaker reset is an Admin. |
| `Groups Administrator` scoped to an administrative unit containing only the managed group | Add and remove members of that group only. Fallback: `GroupMember.ReadWrite.All` if the scoped assignment is not possible, only with approval (`allowBroadGroupPermission`); it is removed again once the scoped role works. Changing the managed group moves the administrative unit to the new group. |
| `Exchange.ManageAsApp` | App-only Exchange Online PowerShell. |
| Exchange `View-Only Recipients` | Recipient, mailbox, folder statistics, migration and delicensing reads. |
| Exchange `View-Only Configuration` | Organization holds and delicensing setting. |
| Custom role from `Mail Recipients` | Only `Set-User -PermanentlyClearPreviousMailboxInfo` and `Expedite-Delicensing`, verified and corrected on every deployment; deployment fails if it cannot be restricted. Fallback: Exchange Recipient Administrator, only with approval (`allowBroadExchangeRole`). |
| Storage Table Data Contributor | State, audit and locks. The engine could change audit rows; the copy in Log Analytics is outside its reach. |

## Web identity (App Service managed identity)

| Permission | Why |
|------------|-----|
| Graph `User.Read.All`, `GroupMember.Read.All` | Search users and source groups for rollout (read only). |
| Storage Table Data Reader | Show state and audit. |
| Storage Table Data Contributor on `requests` only | Write requests. |
| Automation Job Operator (account) and Runbook Operator (engine runbook) | Start the engine and read job status. Job Operator can start any published runbook in the account, so deployment leaves only the engine published. |

No Exchange permissions and no ability to change groups.

## Web app roles

| Role | Can |
|------|-----|
| Reader | View everything. |
| Operator | Also: preflight, queue, dequeue, recheck, clear blocks, run now. |
| Admin | Also: complete First Setup, approve or reject deletions, return a kept mailbox to review, change settings, reset the circuit breaker. |

The app registration requires assignment; only assigned users can sign in. The first Admin is chosen during deployment.
Sign-in consent is granted for `openid profile offline_access` only.
