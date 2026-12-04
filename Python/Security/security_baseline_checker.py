#!/usr/bin/env python3

################################################
# Author: Luis Ramirez                         #
# Created: 11-3-2022                           #
# Updated: 1-23-2026                           #
################################################
"""
NAME
    security_baseline_checker.py

DESCRIPTION
    Cross-platform security baseline validation for Windows and macOS.
    Checks system configuration against CIS benchmarks and security best practices.

USAGE
    python security_baseline_checker.py --platform auto
    python security_baseline_checker.py --platform windows --export report.html
    python security_baseline_checker.py --platform macos --verbose

NOTES
    - Validates: Firewall, encryption, password policy, auto-updates, admin accounts
    - Based on CIS benchmarks and industry standards
    - Generates compliance reports with remediation guidance
    - Color-coded output: Green (Pass), Yellow (Warning), Red (Fail)
"""

__author__ = "Luis Ramirez"

import json
import os
import subprocess
import platform
import sys
import argparse
from datetime import datetime


class SecurityBaselineChecker:
    """Cross-platform security baseline validation"""

    def __init__(self, verbose=False):
        self.system = platform.system()
        self.verbose = verbose
        self.checks = []
        self.passed = 0
        self.failed = 0
        self.warnings = 0

    @staticmethod
    def _ps_json(command):
        """Run PowerShell and parse JSON output (locale-independent, unlike netsh text)."""
        result = subprocess.run(
            ['powershell', '-NoProfile', '-NonInteractive', '-Command',
             f'{command} | ConvertTo-Json -Compress'],
            capture_output=True, text=True, timeout=60
        )
        if result.returncode != 0 or not result.stdout.strip():
            raise RuntimeError(result.stderr.strip() or 'no output')
        data = json.loads(result.stdout)
        return data if isinstance(data, list) else [data]

    @staticmethod
    def _console_user():
        """macOS: (username, uid) of the logged-in GUI user."""
        user = subprocess.run(['stat', '-f', '%Su', '/dev/console'],
                              capture_output=True, text=True).stdout.strip()
        uid = subprocess.run(['id', '-u', user], capture_output=True, text=True).stdout.strip()
        return user, uid

    def add_check(self, name, status, message, remediation=''):
        """Add a check result"""
        self.checks.append({
            'name': name,
            'status': status,  # 'pass', 'fail', 'warning'
            'message': message,
            'remediation': remediation
        })

        if status == 'pass':
            self.passed += 1
        elif status == 'fail':
            self.failed += 1
        elif status == 'warning':
            self.warnings += 1

    def check_macos_firewall(self):
        """Check macOS application firewall (socketfilterfw works on all supported releases;
        the com.apple.alf plist is no longer used on macOS 15)"""
        try:
            result = subprocess.run(
                ['/usr/libexec/ApplicationFirewall/socketfilterfw', '--getglobalstate'],
                capture_output=True,
                text=True
            )
            output = result.stdout.lower()
            if 'enabled' in output:
                self.add_check('Firewall Enabled', 'pass', 'macOS firewall is enabled')
            elif 'disabled' in output:
                self.add_check(
                    'Firewall Disabled',
                    'fail',
                    'macOS firewall is disabled',
                    'Enable via System Settings > Network > Firewall'
                )
            else:
                self.add_check('Firewall Check', 'warning', 'Unable to determine firewall status')

        except Exception as e:
            self.add_check('Firewall Check', 'warning', f'Error checking firewall: {e}')

    def check_macos_filevault(self):
        """Check FileVault encryption status"""
        try:
            result = subprocess.run(
                ['fdesetup', 'status'],
                capture_output=True,
                text=True
            )

            if 'FileVault is On' in result.stdout:
                self.add_check(
                    'FileVault Encryption',
                    'pass',
                    'FileVault disk encryption is enabled'
                )
            else:
                self.add_check(
                    'FileVault Encryption',
                    'fail',
                    'FileVault is not enabled',
                    'Enable via System Preferences > Security & Privacy > FileVault'
                )

        except Exception as e:
            self.add_check('FileVault Check', 'warning', f'Error checking FileVault: {e}')

    def check_macos_gatekeeper(self):
        """Check Gatekeeper status"""
        try:
            result = subprocess.run(
                ['spctl', '--status'],
                capture_output=True,
                text=True
            )

            if 'assessments enabled' in result.stdout:
                self.add_check(
                    'Gatekeeper',
                    'pass',
                    'Gatekeeper is enabled (app verification active)'
                )
            else:
                self.add_check(
                    'Gatekeeper',
                    'fail',
                    'Gatekeeper is disabled',
                    'Enable via: sudo spctl --master-enable'
                )

        except Exception as e:
            self.add_check('Gatekeeper Check', 'warning', f'Error checking Gatekeeper: {e}')

    def check_macos_screen_lock(self):
        """Check screen lock delay.

        com.apple.screensaver askForPassword has been ignored since macOS 10.13;
        'sysadminctl -screenLock status' reports the real setting for the user.
        """
        try:
            cmd = ['sysadminctl', '-screenLock', 'status']
            if os.geteuid() == 0:
                user, uid = self._console_user()
                cmd = ['launchctl', 'asuser', uid, 'sudo', '-u', user] + cmd
            result = subprocess.run(cmd, capture_output=True, text=True)
            output = (result.stdout + result.stderr).lower()   # sysadminctl logs to stderr

            if 'screenlock is off' in output:
                self.add_check(
                    'Screen Lock',
                    'fail',
                    'Screen lock password is not required',
                    'Enable via System Settings > Lock Screen (or a configuration profile)'
                )
            elif 'immediate' in output:
                self.add_check('Screen Lock', 'pass', 'Screen lock requires password immediately')
            elif 'delay is' in output:
                digits = ''.join(ch for ch in output.split('delay is', 1)[1] if ch.isdigit() or ch == ' ').split()
                delay = int(digits[0]) if digits else 0
                if delay <= 5:
                    self.add_check('Screen Lock', 'pass', f'Screen lock requires password after {delay}s')
                else:
                    self.add_check(
                        'Screen Lock Delay',
                        'warning',
                        f'Screen lock delay is {delay}s (recommend <=5s)',
                        'Set "Require password" to "Immediately" in System Settings > Lock Screen'
                    )
            else:
                self.add_check('Screen Lock Check', 'warning', 'Unable to determine screen lock setting')

        except Exception as e:
            self.add_check('Screen Lock Check', 'warning', f'Error checking screen lock: {e}')

    def check_macos_software_updates(self):
        """Check automatic update settings"""
        try:
            result = subprocess.run(
                ['defaults', 'read', '/Library/Preferences/com.apple.SoftwareUpdate', 'AutomaticCheckEnabled'],
                capture_output=True,
                text=True
            )

            if result.returncode == 0 and result.stdout.strip() == '1':
                self.add_check(
                    'Automatic Updates',
                    'pass',
                    'Automatic update checking is enabled'
                )
            else:
                self.add_check(
                    'Automatic Updates',
                    'fail',
                    'Automatic updates are disabled',
                    'Enable via System Preferences > Software Update'
                )

        except Exception as e:
            self.add_check('Software Update Check', 'warning', f'Error checking updates: {e}')

    def check_windows_firewall(self):
        """Check Windows Firewall - every profile (Domain/Private/Public) must be on"""
        try:
            profiles = self._ps_json('Get-NetFirewallProfile | Select-Object Name, Enabled')
            off = [p['Name'] for p in profiles if not p.get('Enabled')]
            if profiles and not off:
                self.add_check('Windows Firewall', 'pass', 'Windows Firewall is enabled for all profiles')
            else:
                self.add_check(
                    'Windows Firewall',
                    'fail',
                    f"Windows Firewall is disabled for: {', '.join(off) or 'unknown'}",
                    'Enable via: Set-NetFirewallProfile -All -Enabled True'
                )

        except Exception as e:
            self.add_check('Firewall Check', 'warning', f'Error checking firewall: {e}')

    def check_windows_bitlocker(self):
        """Check BitLocker on the OS drive specifically (not 'any volume')"""
        system_drive = os.environ.get('SystemDrive', 'C:')
        try:
            result = subprocess.run(
                ['manage-bde', '-status', system_drive],
                capture_output=True,
                text=True
            )

            if result.returncode != 0:
                self.add_check(
                    'BitLocker Check',
                    'warning',
                    'Unable to query BitLocker (run elevated)'
                )
            elif 'Protection On' in result.stdout:
                self.add_check(
                    'BitLocker Encryption',
                    'pass',
                    f'BitLocker protection is on for {system_drive}'
                )
            elif 'Protection Off' in result.stdout:
                self.add_check(
                    'BitLocker Encryption',
                    'fail',
                    f'BitLocker protection is off for {system_drive}',
                    f'Enable via: manage-bde -on {system_drive} -RecoveryPassword'
                )
            else:
                self.add_check(
                    'BitLocker Encryption',
                    'fail',
                    'BitLocker is not available or not configured',
                    'Check Windows edition (Pro/Enterprise required)'
                )

        except Exception as e:
            self.add_check('BitLocker Check', 'warning', f'Error checking BitLocker: {e}')

    def check_windows_defender(self):
        """Check Microsoft Defender - antivirus AND real-time protection must both be on"""
        try:
            status = self._ps_json(
                'Get-MpComputerStatus | Select-Object AntivirusEnabled, RealTimeProtectionEnabled'
            )[0]
            av = bool(status.get('AntivirusEnabled'))
            rtp = bool(status.get('RealTimeProtectionEnabled'))

            if av and rtp:
                self.add_check(
                    'Windows Defender',
                    'pass',
                    'Defender antivirus is active and real-time protection is enabled'
                )
            else:
                self.add_check(
                    'Windows Defender',
                    'fail',
                    f'Defender not fully enabled (antivirus={av}, real-time={rtp})',
                    'Enable via Windows Security settings'
                )

        except Exception as e:
            self.add_check('Defender Check', 'warning', f'Error checking Defender: {e}')

    def check_windows_updates(self):
        """Check Windows Update configuration"""
        try:
            result = subprocess.run(
                ['powershell', '-Command', '(Get-ItemProperty "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\WindowsUpdate\\AU" -ErrorAction SilentlyContinue).NoAutoUpdate'],
                capture_output=True,
                text=True
            )

            # NoAutoUpdate = 0 or missing means auto updates are ON
            if not result.stdout.strip() or result.stdout.strip() == '0':
                self.add_check(
                    'Windows Updates',
                    'pass',
                    'Automatic Windows Updates are enabled'
                )
            else:
                self.add_check(
                    'Windows Updates',
                    'fail',
                    'Automatic Windows Updates are disabled',
                    'Enable via Group Policy or Windows Update settings'
                )

        except Exception as e:
            self.add_check('Windows Update Check', 'warning', f'Error checking updates: {e}')

    def check_windows_uac(self):
        """Check UAC (User Account Control) status"""
        try:
            result = subprocess.run(
                ['powershell', '-Command', '(Get-ItemProperty "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System").EnableLUA'],
                capture_output=True,
                text=True
            )

            if result.stdout.strip() == '1':
                self.add_check(
                    'User Account Control',
                    'pass',
                    'UAC is enabled'
                )
            else:
                self.add_check(
                    'User Account Control',
                    'fail',
                    'UAC is disabled',
                    'Enable via Control Panel > User Accounts > Change User Account Control settings'
                )

        except Exception as e:
            self.add_check('UAC Check', 'warning', f'Error checking UAC: {e}')

    def run_checks(self):
        """Run all security checks for current platform"""
        print(f"Running security baseline checks for {self.system}...\n")

        if self.system == 'Darwin':  # macOS
            self.check_macos_firewall()
            self.check_macos_filevault()
            self.check_macos_gatekeeper()
            self.check_macos_screen_lock()
            self.check_macos_software_updates()

        elif self.system == 'Windows':
            self.check_windows_firewall()
            self.check_windows_bitlocker()
            self.check_windows_defender()
            self.check_windows_updates()
            self.check_windows_uac()

        else:
            print(f"Unsupported platform: {self.system}")
            return False

        return True

    def print_results(self):
        """Print check results to console"""
        # Color codes
        GREEN = '\033[92m'
        YELLOW = '\033[93m'
        RED = '\033[91m'
        RESET = '\033[0m'

        print("\n" + "="*70)
        print("SECURITY BASELINE CHECK RESULTS")
        print("="*70 + "\n")

        for check in self.checks:
            if check['status'] == 'pass':
                status_str = f"{GREEN}✓ PASS{RESET}"
            elif check['status'] == 'warning':
                status_str = f"{YELLOW}⚠ WARNING{RESET}"
            else:
                status_str = f"{RED}✗ FAIL{RESET}"

            print(f"{status_str} - {check['name']}")
            print(f"   {check['message']}")

            if check['remediation'] and self.verbose:
                print(f"   Remediation: {check['remediation']}")

            print()

        print("="*70)
        print(f"Summary: {self.passed} passed, {self.warnings} warnings, {self.failed} failed")
        print("="*70 + "\n")

    def export_html(self, filename='security_baseline_report.html'):
        """Export results to HTML report"""
        html = f"""<!DOCTYPE html>
<html>
<head>
    <title>Security Baseline Report</title>
    <style>
        body {{ font-family: Arial, sans-serif; margin: 20px; }}
        h1 {{ color: #333; }}
        .summary {{ background-color: #f0f0f0; padding: 15px; border-radius: 5px; margin-bottom: 20px; }}
        .check {{ margin-bottom: 15px; padding: 10px; border-left: 4px solid #ddd; }}
        .pass {{ border-left-color: #4CAF50; background-color: #f1f8f4; }}
        .warning {{ border-left-color: #ff9800; background-color: #fff8e1; }}
        .fail {{ border-left-color: #f44336; background-color: #ffebee; }}
        .status {{ font-weight: bold; }}
        .remediation {{ margin-top: 5px; padding: 5px; background-color: #e3f2fd; border-left: 3px solid #2196F3; }}
    </style>
</head>
<body>
    <h1>Security Baseline Report - {self.system}</h1>
    <div class="summary">
        <p><strong>Report Date:</strong> {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}</p>
        <p><strong>Platform:</strong> {self.system}</p>
        <p><strong>Passed:</strong> {self.passed} | <strong>Warnings:</strong> {self.warnings} | <strong>Failed:</strong> {self.failed}</p>
    </div>
"""

        for check in self.checks:
            status_text = check['status'].upper()
            html += f"""    <div class="check {check['status']}">
        <div class="status">{status_text}: {check['name']}</div>
        <div>{check['message']}</div>
"""
            if check['remediation']:
                html += f"""        <div class="remediation"><strong>Remediation:</strong> {check['remediation']}</div>
"""
            html += """    </div>
"""

        html += """</body>
</html>
"""

        with open(filename, 'w', encoding='utf-8') as f:
            f.write(html)

        print(f"HTML report exported to {filename}")


def main():
    # Redirected output on Windows uses cp1252, which cannot encode the status symbols
    if hasattr(sys.stdout, 'reconfigure'):
        sys.stdout.reconfigure(errors='replace')

    parser = argparse.ArgumentParser(description='Cross-platform security baseline checker')
    parser.add_argument('--platform', choices=['windows', 'macos', 'auto'], default='auto',
                        help='Platform to check (default: auto-detect)')
    parser.add_argument('--export', help='Export HTML report to file')
    parser.add_argument('--verbose', '-v', action='store_true',
                        help='Show remediation guidance in console output')

    args = parser.parse_args()

    # Create checker
    detected = {'Darwin': 'macos', 'Windows': 'windows'}.get(platform.system())
    if args.platform != 'auto' and args.platform != detected:
        # Checks run local commands, so they can only target the current OS
        print(f"--platform {args.platform} requested but this system is {platform.system()}")
        return 1

    checker = SecurityBaselineChecker(verbose=args.verbose)

    # Run checks
    if not checker.run_checks():
        return 1

    # Print results
    checker.print_results()

    # Export if requested
    if args.export:
        checker.export_html(args.export)

    # Return error code if any checks failed
    return 0 if checker.failed == 0 else 1


if __name__ == '__main__':
    sys.exit(main())
