# Active Directory Naming Standards

The lifecycle automation in this folder (`HRIS-Sync/Sync-HRIStoActiveDirectory.ps1`,
`Find-StaleADObjects.ps1`, `Test-ADNamingCompliance.ps1`) decides which accounts it may
touch from the account name, its OU and its attributes. These standards must be in
place **before** running any of them against production.

Run `Test-ADNamingCompliance.ps1` first - it reports every account that breaks these rules.

## Account prefixes

Prefixes always end in a delimiter (`-` or `_`). Matching on bare letters (`SA*`, `DA*`)
would also match ordinary people such as *Sarah*, *Daniel*, *Paul* or *Gary*.

| Account type        | Prefix examples                     | EmployeeID | OU                  |
|---------------------|-------------------------------------|------------|---------------------|
| Employee            | none (`jsmith`)                     | **Required** | `OU=Users`        |
| Server admin        | `SA-jsmith`                         | Must be empty | `OU=Admin Accounts` |
| Domain admin        | `DA-jsmith`                         | Must be empty | `OU=Admin Accounts` |
| Global/cloud admin  | `GA-jsmith`                         | Must be empty | `OU=Admin Accounts` |
| Privileged (other)  | `PA-`, `EA-`, `ADMIN-`              | Must be empty | `OU=Admin Accounts` |
| Service account     | `svc-`, `svc_`, `app-`, `service-`  | Must be empty | `OU=Service Accounts` |
| Template account    | `template_`, `tmpl_` (disabled)     | Must be empty | `OU=Templates`    |

## Rules

1. **EmployeeID only on employees.** HRIS sync matches people on EmployeeID; an admin or
   service account carrying one could be updated or disabled with its owner.
2. **Privileged and service accounts live in dedicated OUs** outside `-ManagedUserOUs`.
3. **Service accounts** should have a `ServicePrincipalName` where applicable, or be
   replaced by group Managed Service Accounts (gMSA).
4. **Template accounts stay disabled**; they exist only to copy group memberships.
5. **Break-glass and other exceptions** go in `HRIS-Sync/exclusion-list.csv`.
