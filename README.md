# IT Automation & Infrastructure Portfolio

**Luis Ramirez**
*IT Systems Engineer II | Systems & Cloud Engineer*
14+ Years Enterprise IT Experience &middot; [LinkedIn](https://www.linkedin.com/in/luis-ramirez-3a52413a)

---

## 📌 About This Repository

This repository showcases automation scripts and infrastructure-as-code developed throughout my career in enterprise IT operations. The scripts span **Microsoft Azure and Azure Local, Windows Active Directory, Microsoft 365/Entra ID/Intune/SharePoint/Teams, macOS/JAMF Pro, Rubrik, cross-platform Python tools, and AWS and Azure infrastructure-as-code**.

I'm a systems engineer with 14+ years designing, implementing and supporting enterprise
servers, storage, virtualization and networks across Azure, AWS and Google Cloud. My
focus is identity (Active Directory, Entra ID, ADFS, SSO, Conditional Access), endpoint
lifecycle (Intune, Autopilot, JAMF, SCCM), monitoring and backup, and automating the
work that slows teams down - in regulated environments (PCI, GDPR).

### Career at a Glance

| Years | Role | Where the work in this repo comes from |
|-------|------|----------------------------------------|
| 2026 | **Systems & Cloud Engineer** - Prestige Financial | Azure / Microsoft 365 tenant administration, audit remediation, alerting, backup vaults |
| 2026 | **Systems Engineer** - Swire Coca-Cola (via ConsultNet) | Centralized health monitoring for Rubrik, Azure and Azure Local; brownfield Azure migration with Microsoft; ServiceNow rollout |
| 2024-2025 | **Systems Engineer** - Vive Financial | Certificate and M365 app management, patching, RDS/VDI, ADFS, health/capacity/patch-compliance reporting |
| 2017-2023 | **Systems Engineer / Jr. Systems Administrator / IT Specialist** - Young Living Essential Oils | HRIS-to-AD onboarding/offboarding, ADFS-to-Entra ID migration, JAMF and Intune Autopilot rollouts, WSUS/AWS Systems Manager patching for PCI/GDPR, Terraform, Azure DevOps |
| 2014-2017 | **Field Service Specialist** - CHG Healthcare | Windows, macOS and Linux endpoint support and security |
| 2011-2014 | **IT Systems Administrator** - Compusoft Development | Domain controllers, DNS, LDAP, Linux web servers, Oracle/MySQL/SQL Server DBA, Google Workspace |

**Education:** B.S. Information Systems, Western Governors University (2019)
**Certifications (earned 2013-2018):** CompTIA A+, Network+, Linux+ &middot; Cisco CCENT &middot; Microsoft MCSE, MCITP (Windows Server, SQL Server)
**Languages:** English, Spanish, Portuguese

### Timeline & Evolution

These scripts were written between **2018 and 2026** across the roles above, in heterogeneous enterprise environments (500-2,000+ endpoints). They have been:

- ✅ **Generalized** - Removed company-specific details to make them organization-agnostic
- ✅ **Modernized** - Updated syntax, error handling, and logging for current best practices
- ✅ **Documented** - Added comprehensive comments and usage instructions
- ✅ **AI-Enhanced** - Used AI tools (GitHub Copilot, ChatGPT) to improve code quality, add documentation, and standardize formatting

> **Note on AI Usage:** While the core logic, architecture, and business requirements in these scripts are from real-world implementations I designed and deployed, I've used AI assistance in 2026 to clean up formatting, enhance documentation, and modernize syntax. This reflects my commitment to continuous improvement and leveraging modern tools to deliver quality work.

---

## 🗂️ Repository Structure

```
automation-portfolio/
├── PowerShell/              # Windows, AD, Microsoft 365/Entra/Azure automation (49 files)
│   ├── ActiveDirectory/     # User lifecycle, HRIS sync, AD health monitoring
│   ├── Security/            # JIT admin access, lockout investigation, certificate monitoring
│   ├── ComputerManagement/  # Capacity forecasting, file share management, patch orchestration
│   ├── Registry/            # OS upgrade controls, IPv6 management
│   ├── Monitoring/          # Unified Azure / Azure Local / Rubrik health checks
│   ├── Cloud/               # Microsoft 365, Entra ID, Azure AD Connect, Azure backup
│   │   ├── ExchangeOnline/  # Mailbox management, delegation, quotas
│   │   ├── EntraID/         # PIM, licenses, Conditional Access, MFA
│   │   ├── AADConnect/      # Sync status and triggers
│   │   ├── Azure/           # Backup coverage and compliance
│   │   ├── Intune/          # Device compliance reporting
│   │   ├── Teams/           # Ownership and membership audits
│   │   └── SharePoint/      # External sharing audits
│   └── README.md
│
├── Bash/                    # macOS & JAMF Pro automation (23 scripts)
│   ├── Security/            # Temporary admin access, FileVault validation, TCC auditing
│   ├── System-Configuration/# NTP/timezone, 802.1X WiFi, Platform SSO
│   ├── Updates/             # Application update automation (Zoom, Chrome)
│   ├── Utilities/           # Homebrew installation, system utilities
│   └── README.md
│
├── Python/                  # Cross-platform system management (4 scripts)
│   ├── Management/          # Inventory collection, asset management
│   ├── Security/            # User auditing, security baseline validation
│   ├── Reporting/           # Service health monitoring with webhook alerts
│   └── README.md
│
├── Terraform/               # AWS and Azure infrastructure as code
│   ├── modules/             # AWS modules (networking, security, auto-scaling, S3)
│   ├── azure-landing-zone/  # Azure hub-and-spoke, monitoring, backup, Key Vault, policy
│   └── README.md
│
├── tools/                   # Repo tooling (PowerShell 5.1/7 syntax checker used by CI)
└── .github/workflows/       # Lint CI (PowerShell, Bash, Python, Terraform)

```

---

## 🎯 Key Projects & Achievements

### ⭐ **Azure Landing Zone, Monitoring & Backup Assurance** (Terraform + PowerShell)
**Business Impact:** One foundation and one view of health for hybrid Azure, Azure Local and Rubrik estates - built from brownfield migration and monitoring-platform work

- **Landing zone (Terraform/AzureRM 4.x):** hub-and-spoke VNets with peering and NSGs,
  Log Analytics, Service/Resource Health alerts, Recovery Services vault (soft delete,
  immutability, cross-region restore) with an enhanced VM policy, failed-backup log
  alert, RBAC Key Vault, and baseline Azure Policy
- **Unified health check:** Azure (Resource Graph), Azure Local clusters and Rubrik
  Security Cloud in one dashboard with runbook links and Teams/Slack alerts; collector
  failures surface as Critical instead of silently going green
- **Backup coverage audit:** finds unprotected VMs and SQL VMs, failing or stale backups,
  short retention and unsafe vault settings across all subscriptions; CSVs serve as
  audit evidence

**Files:** `Terraform/azure-landing-zone/`, `PowerShell/Monitoring/`, `PowerShell/Cloud/Azure/Get-AzureBackupCoverageReport.ps1`

---

### 1. **HRIS-to-Active Directory Sync** (PowerShell)
**Business Impact:** Automated user lifecycle for large enterprise workforce, significantly reducing manual errors

- Creates new hires, updates title/department/manager, and processes separations
- 5-layer safety system (exclusion list, delimited name prefixes, managed OUs,
  SPN/adminCount checks, approval gate) keeps service and admin accounts untouched
- Separations go to an approval report and are disabled only with `-ApproveSeparations`
- Aborts before any change if an export would separate more than 5% of accounts;
  employees missing from the export are reported, never auto-disabled
- `-WhatIf` support, action/approval CSVs and email reports for audit

**Files:** `PowerShell/ActiveDirectory/HRIS-Sync/Sync-HRIStoActiveDirectory.ps1`

---

### 2. **Zero-Trust JIT Admin Access** (PowerShell)
**Business Impact:** Eliminated standing admin privileges, improved security posture for SOC2 compliance

- Time-limited AD group membership (max 8 hours, auto-revoke)
- Two-approver workflow; approvers must belong to an approver group, the approver
  identity comes from the logged-on account, and requesters cannot approve themselves
- Audit logging and email notifications to requester and approvers

**Files:** `PowerShell/Security/Request-JITAdminAccess.ps1`, `Approve-AdminAccessRequest.ps1`, `Revoke-ExpiredAdminAccess.ps1`

---

### 3. **Black Friday E-Commerce Infrastructure** (Terraform)
**Business Impact:** Handled heavy traffic loads during peak sales periods, maintaining uptime while reducing operational costs

- Auto-scaling web tier (4-50 instances based on load) on Amazon Linux 2023
- Multi-AZ high availability across 3 availability zones
- WAF protection against DDoS attacks (blocked thousands of malicious requests)
- CloudFront CDN + ElastiCache for performance

**Files:** `Terraform/` (complete AWS multi-tier architecture)

---

### 4. **macOS Temporary Admin Access** (Bash/JAMF)
**Business Impact:** Self-service admin access with help desk verification, automatic revocation for security

- User requests via Self Service (JAMF Pro); the Mac shows a random code
- Help desk returns an HMAC-SHA256 response derived from a per-device key
  (master secret never leaves the help desk; no secrets in the scripts)
- Revocation is enforced by a LaunchDaemon, so it survives reboots or a killed policy
- Windows equivalent: `PowerShell/Security/Request-AdminAccessVerification.ps1`

**Files:** `Bash/Security/request-temp-admin-access.sh`, `grant-admin-access.sh`,
`PowerShell/Security/Request-AdminAccessVerification.ps1`, `Grant-AdminAccessCode.ps1`

---

### 5. **File Share Provisioning & Recovery** (PowerShell)
**Business Impact:** Automated file share creation with integrated AD security, simplified file recovery workflows

- Automated DFS namespace and SMB share creation
- Automatic AD security group provisioning (Read, Modify, Full Control)
- Advanced search with deleted file detection via shadow copies
- Move detection and recovery guidance for misplaced files
- Quota management and audit logging

**Files:** `PowerShell/ComputerManagement/New-FileShareWithADGroup.ps1`, `Search-FileShareContent.ps1`

---

### 6. **Patch Tuesday Service Orchestration** (PowerShell)
**Business Impact:** Streamlined production patching workflow, reducing maintenance window duration and manual errors

- Server-specific service dependency management
- Pre-patch validation (connectivity, service states)
- Graceful service shutdown with configurable ordering
- WSUS installs run as a SYSTEM scheduled task on each server (the Windows Update
  API refuses remote sessions), with per-server results and automatic reboots
- Optional WSUS approval for a target group (`-AutoApprove`)
- Automated post-patch service restoration, email notifications and logging

**Files:** `PowerShell/ComputerManagement/Invoke-PatchTuesdayOrchestration.ps1`

---

### 7. **Predictive Capacity Forecasting** (PowerShell)
**Business Impact:** Proactive disk space management, preventing storage-related outages

- Linear regression analysis of disk usage trends
- Predicts capacity exhaustion with advance notice
- Automated alerting when thresholds exceeded
- Historical data visualization

**Files:** `PowerShell/ComputerManagement/Get-DiskCapacityForecast.ps1`

---

### 8. **Microsoft 365 / Entra ID Automation** (PowerShell)
**Business Impact:** Standardized mailbox delegation, shared mailbox management, and Entra ID PIM reporting

- Exchange Online mailbox delegation and quota automation
- Shared mailbox creation/conversion with access provisioning
- PIM role assignment reporting with Microsoft Graph
- Azure AD Connect sync status and delta sync trigger
- Conditional Access policy reporting and MFA readiness metrics
- License utilization and app credential expiry reporting
- Intune device compliance, Teams ownership, SharePoint external sharing audits

**Files:** `PowerShell/Cloud/`

---

## 💻 Technology Stack

| Platform | Languages | Key Technologies |
|----------|-----------|------------------|
| **Windows** | PowerShell 5.1, PowerShell 7+ | Active Directory, Group Policy, CIM, Microsoft Graph, Event Logs |
| **macOS** | Bash | JAMF Pro, system_profiler, dscl, defaults, Homebrew |
| **Cross-Platform** | Python 3.8+ | platform, subprocess, winreg, ldap3, requests |
| **Cloud** | Terraform (HCL), PowerShell (Az) | Azure (VNet, Log Analytics, Azure Monitor, Recovery Services, Key Vault, Policy, Resource Graph, Azure Local), AWS (VPC, EC2, RDS, ALB, CloudFront, WAF, ElastiCache) |
| **Tools** | Git, VS Code, GitHub Actions | PSScriptAnalyzer, ShellCheck, ruff, GraphQL/REST APIs (Rubrik, Microsoft Graph), Teams/Slack webhooks, WinRM |

---

## 📈 Skills Demonstrated

### Identity & Security
- **Identity**: Active Directory, Entra ID, ADFS, SSO, Conditional Access, PIM, HRIS-driven provisioning and deprovisioning, access governance
- **Security & compliance**: Just-in-time admin access, certificate management, baseline validation, audit evidence and control remediation (PCI, GDPR)

### Cloud & Infrastructure
- **Azure**: Tenant administration, landing zones, brownfield migration, Azure Monitor, Recovery Services, Key Vault, Azure Policy, Azure Local
- **AWS / GCP**: VPC, EC2, RDS, CloudFront, WAF, Systems Manager patching; VM provisioning, networking and IAM
- **Infrastructure as code & DevOps**: Terraform modules and remote state, Azure DevOps and GitHub Actions pipelines, Docker, Kubernetes troubleshooting, Ansible
- **Virtualization & storage**: VMware ESXi, Hyper-V, VDI/RDS, Rubrik backup

### Operations
- **Monitoring**: Unified health dashboards (Azure, Azure Local, Rubrik), alerting and runbooks, capacity forecasting
- **Backup & DR**: Backup vault design, coverage auditing, restore validation, recovery readiness testing
- **Patching**: WSUS and AWS Systems Manager orchestration, patch-compliance reporting
- **ITSM**: ServiceNow implementation and testing, Jira Service Management, incident triage and root-cause analysis

### Platforms
- **Windows**: PowerShell 5.1/7, Group Policy, registry, CIM/WMI, SCCM
- **Endpoints**: Intune, Autopilot, compliance policies, JAMF Pro, configuration profiles
- **Linux**: Server administration, DNS/DHCP, web servers
- **Collaboration**: Microsoft 365, Google Workspace, Slack, Zoom, telephony integrations
- **Databases**: SQL Server, Oracle, MySQL

---

## 🚀 Usage & Deployment

Each technology folder contains a detailed README with:
- Script descriptions and use cases
- Installation/configuration requirements
- Usage examples and parameters
- Best practices and lessons learned

### Getting Started

1. **Clone the repository**
   ```bash
   git clone https://github.com/MiloGoodbarrel/automation-portfolio.git
   cd automation-portfolio
   ```

2. **Navigate to your area of interest**
   ```bash
   cd PowerShell/Security    # For Windows security scripts
   cd Bash/Updates           # For macOS application updates
   cd Python/Management      # For cross-platform inventory
   cd Terraform/             # For AWS infrastructure
   ```

3. **Read the README** in each folder for specific instructions

### ✅ Continuous Integration

`.github/workflows/lint.yml` runs on every push and pull request:

- **PowerShell** - every `.ps1` is parsed under both Windows PowerShell 5.1 and
  PowerShell 7 (`tools/Test-PowerShellSyntax.ps1`, which also flags BOM-less files
  with non-ASCII characters), then PSScriptAnalyzer (`PSScriptAnalyzerSettings.psd1`)
- **Bash** - `bash -n` and ShellCheck
- **Python** - ruff and `compileall`
- **Terraform** - `terraform fmt` and `terraform validate`

### 🔧 December 2026 Review

A full review of every script found and fixed problems that kept several from
running or made them report wrong results. Highlights:

- **Compatibility:** 12 PowerShell scripts failed to parse in Windows PowerShell 5.1
  (UTF-8 without BOM); three Cloud scripts used Bash-style line continuation; several
  macOS scripts relied on tools Apple removed (`airport`) or WMIC-era Windows tooling
- **Security:** the temporary-admin "password" was simple public arithmetic - replaced
  with HMAC-SHA256 per-device keys and reboot-proof revocation; hardcoded credentials
  removed; JIT approvals can no longer be self-approved or faked; service-account
  rotation escrows each new password before changing AD
- **Correctness:** prefix matching no longer treats "Sarah"/"Daniel" as admin accounts;
  AD health, license, backup, file-share, lockout and patching scripts fixed;
  HRIS sync and computer rename rewritten
- **Infrastructure:** Amazon Linux 2023, pinned Redis engine, working CloudFront origin,
  provider version pinning, hardened static-assets bucket
- **CI:** lint workflow added so these classes of bug are caught automatically

Scripts that need a live AD domain, Mac fleet, Microsoft 365 tenant or AWS account
were reviewed and syntax-checked but not executed end to end - test before use.

### ⚠️ Production Use

These scripts are **portfolio examples** demonstrating real-world automation patterns. Before deploying in production:

- ✅ Review and customize for your environment
- ✅ Test thoroughly in a non-production environment
- ✅ Update variables, credentials, and organizational specifics
- ✅ Implement proper error handling and logging for your needs
- ✅ Follow your organization's change management processes

---

## 📊 Script Statistics

| Category | Script Count | Date Range | Lines of Code |
|----------|--------------|------------|---------------|
| PowerShell | 49 files | 2018-2026 | ~13,400 lines |
| Bash | 23 scripts | 2019-2026 | ~2,800 lines |
| Python | 4 scripts | 2020-2026 | ~1,700 lines |
| Terraform | 45 files (AWS + Azure) | 2019-2026 | ~3,300 lines |
| **Total** | **121 files** | **2018-2026** | **~21,300 lines** |

---

## 🎓 Lessons Learned

Throughout developing these automation solutions, I've learned:

1. **Safety First**: Always implement dry-run modes, exclusion lists, and approval workflows for destructive operations
2. **Logging is Critical**: Comprehensive logging saved hours of troubleshooting and enabled compliance audits
3. **Modular Design**: Reusable functions and modules reduce technical debt and improve maintainability
4. **Error Handling**: Proper try/catch blocks and validation prevent cascading failures
5. **Documentation**: Well-documented code is future-proof code (for yourself and your team)
6. **Testing**: Automated testing and validation catches issues before production deployment
7. **Business Alignment**: Understanding business requirements is as important as technical implementation

---

## 📝 License & Usage

This portfolio is shared for **educational and demonstration purposes**. The scripts represent real-world automation patterns I've implemented in production environments.

**Usage Terms:**
- ✅ Use as reference for your own automation projects
- ✅ Adapt patterns and approaches to your environment
- ✅ Learn from the architecture and design decisions
- ❌ Do not deploy directly to production without thorough testing
- ❌ Do not claim authorship of the original work

---

## 🙏 Acknowledgments

- **AI Tools Used:** GitHub Copilot, ChatGPT (code cleanup, documentation, modernization);
  Claude (December 2026 code review, fixes and CI)
- **Third-party code:** `Set-ADAccountasLocalAdministrator.ps1` is by Jaap Brasser (credited in the script)
- **Community:** PowerShell Gallery, Terraform Registry, Stack Overflow, Reddit r/sysadmin
- **Inspiration:** Real-world business problems and the amazing IT community

---

*Last Updated: December 2026*
*Portfolio represents work completed between 2018 and 2026*
