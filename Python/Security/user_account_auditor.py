#!/usr/bin/env python3

################################################
# Author: Luis Ramirez                         #
# Created: 9-14-2020                           #
# Updated: 1-23-2026                           #
################################################
"""
NAME
    user_account_auditor.py

DESCRIPTION
    Cross-platform user account auditing tool for Windows AD and macOS local accounts.
    Identifies inactive, disabled, and non-compliant accounts across the enterprise.

USAGE
    python user_account_auditor.py --platform windows --domain contoso.com --user "CONTOSO\\auditor"
    python user_account_auditor.py --platform macos --local
    python user_account_auditor.py --inactive-days 90 --export report.html

NOTES
    - Windows AD: queries LDAP with ldap3 (pip install ldap3). Password is read from
      the AUDIT_LDAP_PASSWORD environment variable or prompted for - never a CLI argument.
      lastLogonTimestamp replicates every 9-14 days, so inactivity is approximate.
    - macOS: Queries local accounts via dscl
    - Identifies: inactive accounts, password expiry, admin accounts
    - Exports HTML compliance reports
    - Supports CSV export for downstream processing
"""

__author__ = "Luis Ramirez"

import getpass
import os
import subprocess
import sys
import json
import argparse
import platform
from datetime import datetime, timedelta, timezone

try:
    import ldap3
    HAS_LDAP = True
except ImportError:
    HAS_LDAP = False


class UserAccountAuditor:
    """Cross-platform user account auditor"""

    def __init__(self, inactive_days=90):
        self.inactive_days = inactive_days
        self.system = platform.system()
        self.users = []
        self.findings = {
            'inactive_accounts': [],
            'disabled_accounts': [],
            'admin_accounts': [],
            'password_expired': [],
            'never_logged_in': []
        }

    def audit_macos_local(self):
        """Audit macOS local user accounts"""
        print("Auditing macOS local accounts...")

        try:
            # Get list of all users
            result = subprocess.run(
                ['dscl', '.', 'list', '/Users'],
                capture_output=True,
                text=True,
                check=True
            )

            usernames = result.stdout.strip().split('\n')

            # Filter system accounts (UID < 500)
            for username in usernames:
                if username.startswith('_'):  # System accounts
                    continue

                user_info = self.get_macos_user_info(username)
                if user_info and user_info.get('uid', 0) >= 500:
                    self.users.append(user_info)
                    self.analyze_macos_user(user_info)

        except subprocess.CalledProcessError as e:
            print(f"Error querying macOS accounts: {e}", file=sys.stderr)
            return False

        return True

    def get_macos_user_info(self, username):
        """Get detailed info for macOS user"""
        try:
            result = subprocess.run(
                ['dscl', '.', 'read', f'/Users/{username}', 'UniqueID'],
                capture_output=True,
                text=True
            )
            uid = 0
            if result.returncode == 0:
                uid = int(result.stdout.split(':')[1].strip())

            result = subprocess.run(
                ['dscl', '.', 'read', f'/Users/{username}', 'RealName'],
                capture_output=True,
                text=True
            )
            real_name = username
            if result.returncode == 0:
                lines = result.stdout.strip().split('\n')
                if len(lines) > 1:
                    real_name = lines[1].strip()

            # Exact membership test (substring matching made "bob" match "bobby")
            result = subprocess.run(
                ['dsmemberutil', 'checkmembership', '-U', username, '-G', 'admin'],
                capture_output=True,
                text=True
            )
            is_admin = 'is a member' in result.stdout

            # "last" always appends a "wtmp begins ..." footer, so look for the
            # user's own record instead of rejecting the whole output.
            result = subprocess.run(
                ['last', '-1', username],
                capture_output=True,
                text=True
            )
            last_login = None
            for line in result.stdout.splitlines():
                if line.split()[:1] == [username]:
                    last_login = self._parse_last_line(line)
                    break

            return {
                'username': username,
                'real_name': real_name,
                'uid': uid,
                'is_admin': is_admin,
                'last_login': last_login,
                'platform': 'macOS'
            }

        except Exception as e:
            print(f"Error getting info for {username}: {e}", file=sys.stderr)
            return None

    @staticmethod
    def _parse_last_line(line):
        """Parse 'user  console  Mon Dec  1 09:12 ...' (no year) into a datetime."""
        parts = line.split()
        try:
            stamp = ' '.join(parts[2:6])           # e.g. "Mon Dec 1 09:12"
            parsed = datetime.strptime(stamp, '%a %b %d %H:%M')
        except (ValueError, IndexError):
            return datetime.now()                  # record exists but unparsable: treat as recent
        now = datetime.now()
        parsed = parsed.replace(year=now.year)
        if parsed > now:                           # e.g. a December login read in January
            parsed = parsed.replace(year=now.year - 1)
        return parsed

    def analyze_macos_user(self, user):
        """Analyze macOS user for compliance issues"""

        if user['is_admin']:
            self.findings['admin_accounts'].append({
                'username': user['username'],
                'real_name': user['real_name'],
                'reason': 'Local administrator'
            })

        if not user['last_login']:
            self.findings['never_logged_in'].append({
                'username': user['username'],
                'real_name': user['real_name']
            })
        elif datetime.now() - user['last_login'] > timedelta(days=self.inactive_days):
            self.findings['inactive_accounts'].append({
                'username': user['username'],
                'real_name': user['real_name'],
                'reason': f"Last login {user['last_login']:%Y-%m-%d}"
            })

    @staticmethod
    def _filetime_to_datetime(value):
        """AD FILETIME (100ns since 1601) -> aware datetime, None for never/unset."""
        if isinstance(value, datetime):
            return None if value.year <= 1601 else value
        try:
            value = int(value)
        except (TypeError, ValueError):
            return None
        if value <= 0 or value >= 0x7FFFFFFFFFFFFFFF:
            return None
        return datetime(1601, 1, 1, tzinfo=timezone.utc) + timedelta(microseconds=value // 10)

    def audit_windows_ad(self, domain, server=None, user=None, password=None, use_ssl=True):
        """Audit Active Directory accounts over LDAP(S)"""
        if not HAS_LDAP:
            print("Error: ldap3 module required for AD queries. Install: pip install ldap3")
            return False

        print(f"Auditing Active Directory domain: {domain}...")

        try:
            ldap_server = ldap3.Server(server or domain, use_ssl=use_ssl, get_info=ldap3.ALL)  # schema needed so single-valued attrs come back as scalars
            if user:
                auth = ldap3.NTLM if '\\' in user else ldap3.SIMPLE
                conn = ldap3.Connection(ldap_server, user=user, password=password,
                                        authentication=auth, auto_bind=True)
            else:
                # Current Kerberos ticket (needs the 'gssapi' package)
                conn = ldap3.Connection(ldap_server, authentication=ldap3.SASL,
                                        sasl_mechanism=ldap3.KERBEROS, auto_bind=True)

            base_dn = ldap_server.info.other['defaultNamingContext'][0]
            now = datetime.now(timezone.utc)
            cutoff = now - timedelta(days=self.inactive_days)

            # Privileged accounts: recursive membership (LDAP_MATCHING_RULE_IN_CHAIN)
            privileged = {}
            for group in ('Domain Admins', 'Enterprise Admins', 'Administrators'):
                conn.search(base_dn, f'(&(objectClass=group)(sAMAccountName={group}))',
                            attributes=['distinguishedName'])
                for entry in conn.entries:
                    group_dn = entry.entry_dn
                    for member in conn.extend.standard.paged_search(
                            base_dn,
                            '(&(objectCategory=person)(objectClass=user)'
                            f'(memberOf:1.2.840.113556.1.4.1941:={group_dn}))',
                            attributes=['sAMAccountName'], paged_size=500, generator=True):
                        if member.get('type') == 'searchResEntry':
                            name = member['attributes']['sAMAccountName']
                            privileged.setdefault(name, []).append(group)

            attributes = ['sAMAccountName', 'displayName', 'userAccountControl',
                          'lastLogonTimestamp', 'whenCreated',
                          'msDS-UserPasswordExpiryTimeComputed']
            for entry in conn.extend.standard.paged_search(
                    base_dn, '(&(objectCategory=person)(objectClass=user))',
                    attributes=attributes, paged_size=500, generator=True):
                if entry.get('type') != 'searchResEntry':
                    continue
                a = entry['attributes']
                sam = a.get('sAMAccountName')
                display = a.get('displayName') or ''
                uac = int(a.get('userAccountControl') or 0)
                disabled = bool(uac & 0x2)
                last_logon = self._filetime_to_datetime(a.get('lastLogonTimestamp'))
                pwd_expiry = self._filetime_to_datetime(a.get('msDS-UserPasswordExpiryTimeComputed'))

                info = {'username': sam, 'real_name': display, 'platform': 'AD',
                        'active': not disabled, 'is_admin': sam in privileged,
                        'last_login': last_logon.isoformat() if last_logon else None}
                self.users.append(info)

                if disabled:
                    self.findings['disabled_accounts'].append(
                        {'username': sam, 'real_name': display, 'reason': 'Account disabled'})
                    continue
                if sam in privileged:
                    self.findings['admin_accounts'].append(
                        {'username': sam, 'real_name': display, 'reason': ', '.join(privileged[sam])})
                if last_logon is None:
                    self.findings['never_logged_in'].append({'username': sam, 'real_name': display})
                elif last_logon < cutoff:
                    self.findings['inactive_accounts'].append(
                        {'username': sam, 'real_name': display,
                         'reason': f'Last logon ~{last_logon:%Y-%m-%d}'})
                if pwd_expiry and pwd_expiry < now:
                    self.findings['password_expired'].append(
                        {'username': sam, 'real_name': display,
                         'reason': f'Expired {pwd_expiry:%Y-%m-%d}'})

            conn.unbind()

        except Exception as e:
            print(f"Error querying AD: {e}", file=sys.stderr)
            return False

        return True

    def audit_windows_local(self):
        """Audit Windows local accounts via net user"""
        if self.system != 'Windows':
            print("Error: Windows local audit only works on Windows", file=sys.stderr)
            return False

        print("Auditing Windows local accounts...")

        try:
            # Get list of local users
            result = subprocess.run(
                ['net', 'user'],
                capture_output=True,
                text=True,
                check=True
            )

            # Parse user list (net user output is formatted in columns)
            lines = result.stdout.split('\n')
            parsing = False
            usernames = []

            for line in lines:
                if line.startswith('---'):
                    parsing = True
                    continue
                if parsing and line.strip():
                    if 'The command completed' in line:
                        break
                    # Extract usernames from columnar format
                    usernames.extend([u.strip() for u in line.split() if u.strip()])

            # Get detailed info for each user
            for username in usernames:
                user_info = self.get_windows_user_info(username)
                if user_info:
                    self.users.append(user_info)
                    self.analyze_windows_user(user_info)

        except subprocess.CalledProcessError as e:
            print(f"Error querying Windows accounts: {e}", file=sys.stderr)
            return False

        return True

    def get_windows_user_info(self, username):
        """Get detailed info for Windows local user"""
        try:
            result = subprocess.run(
                ['net', 'user', username],
                capture_output=True,
                text=True,
                check=True
            )

            user_info = {
                'username': username,
                'platform': 'Windows',
                'active': True,
                'is_admin': False,
                'last_login': None
            }

            for line in result.stdout.split('\n'):
                if 'Account active' in line:
                    user_info['active'] = 'Yes' in line
                elif 'Last logon' in line:
                    user_info['last_login'] = line.split('Last logon')[1].strip()
                elif 'Full Name' in line:
                    user_info['real_name'] = line.split('Full Name')[1].strip()
                elif 'Local Group Memberships' in line:
                    if '*Administrators' in line:
                        user_info['is_admin'] = True

            return user_info

        except subprocess.CalledProcessError:
            return None

    @staticmethod
    def _parse_windows_date(text):
        """'net user' dates are locale-formatted; try the common layouts."""
        for fmt in ('%m/%d/%Y %I:%M:%S %p', '%d/%m/%Y %H:%M:%S', '%m/%d/%Y %H:%M:%S',
                    '%Y-%m-%d %H:%M:%S', '%d.%m.%Y %H:%M:%S'):
            try:
                return datetime.strptime(text.strip(), fmt)
            except ValueError:
                continue
        return None

    def analyze_windows_user(self, user):
        """Analyze Windows user for compliance issues"""

        if not user.get('active', True):
            self.findings['disabled_accounts'].append({
                'username': user['username'],
                'real_name': user.get('real_name', ''),
                'reason': 'Account disabled'
            })
            return

        if user.get('is_admin'):
            self.findings['admin_accounts'].append({
                'username': user['username'],
                'real_name': user.get('real_name', ''),
                'reason': 'Local administrator'
            })

        last = user.get('last_login')
        if not last or last == 'Never':
            self.findings['never_logged_in'].append({
                'username': user['username'],
                'real_name': user.get('real_name', '')
            })
            return

        parsed = self._parse_windows_date(last)
        if parsed and datetime.now() - parsed > timedelta(days=self.inactive_days):
            self.findings['inactive_accounts'].append({
                'username': user['username'],
                'real_name': user.get('real_name', ''),
                'reason': f'Last logon {parsed:%Y-%m-%d}'
            })

    def generate_report(self):
        """Generate summary report"""
        report = {
            'audit_date': datetime.now().isoformat(),
            'platform': self.system,
            'total_users': len(self.users),
            'findings': {
                'inactive_accounts': len(self.findings['inactive_accounts']),
                'disabled_accounts': len(self.findings['disabled_accounts']),
                'admin_accounts': len(self.findings['admin_accounts']),
                'password_expired': len(self.findings['password_expired']),
                'never_logged_in': len(self.findings['never_logged_in'])
            },
            'details': self.findings
        }

        return report

    def export_html(self, filename='audit_report.html'):
        """Export findings to HTML report"""
        report = self.generate_report()

        html = f"""<!DOCTYPE html>
<html>
<head>
    <title>User Account Audit Report</title>
    <style>
        body {{ font-family: Arial, sans-serif; margin: 20px; }}
        h1 {{ color: #333; }}
        h2 {{ color: #666; margin-top: 30px; }}
        table {{ border-collapse: collapse; width: 100%; margin-top: 10px; }}
        th, td {{ border: 1px solid #ddd; padding: 8px; text-align: left; }}
        th {{ background-color: #4CAF50; color: white; }}
        .summary {{ background-color: #f0f0f0; padding: 15px; border-radius: 5px; }}
        .warning {{ color: #ff9800; }}
        .critical {{ color: #f44336; }}
    </style>
</head>
<body>
    <h1>User Account Audit Report</h1>
    <div class="summary">
        <p><strong>Audit Date:</strong> {report['audit_date']}</p>
        <p><strong>Platform:</strong> {report['platform']}</p>
        <p><strong>Total Users Audited:</strong> {report['total_users']}</p>
    </div>

    <h2>Summary of Findings</h2>
    <table>
        <tr>
            <th>Finding Type</th>
            <th>Count</th>
        </tr>
        <tr>
            <td>Inactive Accounts</td>
            <td>{report['findings']['inactive_accounts']}</td>
        </tr>
        <tr>
            <td>Disabled Accounts</td>
            <td>{report['findings']['disabled_accounts']}</td>
        </tr>
        <tr>
            <td class="warning">Administrator Accounts</td>
            <td class="warning">{report['findings']['admin_accounts']}</td>
        </tr>
        <tr>
            <td>Password Expired</td>
            <td>{report['findings']['password_expired']}</td>
        </tr>
        <tr>
            <td>Never Logged In</td>
            <td>{report['findings']['never_logged_in']}</td>
        </tr>
    </table>

    <h2>Administrator Accounts</h2>
    <table>
        <tr>
            <th>Username</th>
            <th>Real Name</th>
            <th>Reason</th>
        </tr>
"""

        for account in report['details']['admin_accounts']:
            html += f"""        <tr>
            <td>{account['username']}</td>
            <td>{account.get('real_name', 'N/A')}</td>
            <td>{account.get('reason', 'N/A')}</td>
        </tr>
"""

        html += """    </table>

    <h2>Never Logged In Accounts</h2>
    <table>
        <tr>
            <th>Username</th>
            <th>Real Name</th>
        </tr>
"""

        for account in report['details']['never_logged_in']:
            html += f"""        <tr>
            <td>{account['username']}</td>
            <td>{account.get('real_name', 'N/A')}</td>
        </tr>
"""

        html += """    </table>
"""
        for key, title in (('inactive_accounts', f'Inactive Accounts (>{self.inactive_days} days)'),
                           ('password_expired', 'Expired Passwords'),
                           ('disabled_accounts', 'Disabled Accounts')):
            html += f"""
    <h2>{title}</h2>
    <table>
        <tr><th>Username</th><th>Real Name</th><th>Detail</th></tr>
"""
            for account in report['details'][key]:
                html += (f"        <tr><td>{account['username']}</td>"
                         f"<td>{account.get('real_name', 'N/A')}</td>"
                         f"<td>{account.get('reason', '')}</td></tr>\n")
            html += "    </table>\n"

        html += """</body>
</html>
"""

        with open(filename, 'w', encoding='utf-8') as f:
            f.write(html)

        print(f"HTML report exported to {filename}")


def main():
    parser = argparse.ArgumentParser(description='Cross-platform user account auditor')
    parser.add_argument('--platform', choices=['windows', 'macos', 'auto'], default='auto',
                        help='Platform to audit (default: auto-detect)')
    parser.add_argument('--local', action='store_true',
                        help='Audit local accounts only')
    parser.add_argument('--domain', help='Active Directory domain (Windows only)')
    parser.add_argument('--server', help='AD server address (optional)')
    parser.add_argument('--user', help='Bind account for AD, e.g. CONTOSO\\auditor or auditor@contoso.com '
                                       '(omit to use the current Kerberos ticket)')
    parser.add_argument('--no-ssl', action='store_true', help='Use plain LDAP (389) instead of LDAPS (636)')
    parser.add_argument('--inactive-days', type=int, default=90,
                        help='Days to consider account inactive (default: 90)')
    parser.add_argument('--export', help='Export HTML report to file')
    parser.add_argument('--json', help='Export JSON report to file')

    args = parser.parse_args()

    # Determine platform
    if args.platform == 'auto':
        current_platform = platform.system()
        if current_platform == 'Darwin':
            args.platform = 'macos'
        elif current_platform == 'Windows':
            args.platform = 'windows'
        else:
            print(f"Unsupported platform: {current_platform}")
            return 1

    # Create auditor
    auditor = UserAccountAuditor(inactive_days=args.inactive_days)

    # Run audit
    success = False
    if args.platform == 'macos':
        success = auditor.audit_macos_local()
    elif args.platform == 'windows':
        if args.domain and not args.local:
            password = None
            if args.user:
                password = os.environ.get('AUDIT_LDAP_PASSWORD') or getpass.getpass(f'Password for {args.user}: ')
            success = auditor.audit_windows_ad(args.domain, args.server, args.user, password,
                                               use_ssl=not args.no_ssl)
        else:
            success = auditor.audit_windows_local()

    if not success:
        return 1

    # Generate and display report
    report = auditor.generate_report()
    print("\n=== Audit Summary ===")
    print(f"Total Users: {report['total_users']}")
    print(f"Admin Accounts: {report['findings']['admin_accounts']}")
    print(f"Never Logged In: {report['findings']['never_logged_in']}")
    print(f"Disabled Accounts: {report['findings']['disabled_accounts']}")
    print(f"Inactive (>{args.inactive_days}d): {report['findings']['inactive_accounts']}")
    print(f"Password Expired: {report['findings']['password_expired']}")

    # Export reports
    if args.export:
        auditor.export_html(args.export)

    if args.json:
        with open(args.json, 'w') as f:
            json.dump(report, f, indent=2)
        print(f"JSON report exported to {args.json}")

    return 0


if __name__ == '__main__':
    sys.exit(main())
