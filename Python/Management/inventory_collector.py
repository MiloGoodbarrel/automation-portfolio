#!/usr/bin/env python3

################################################
# Author: Luis Ramirez                         #
# Created: 7-22-2021                           #
# Updated: 1-23-2026                           #
################################################
"""
NAME
    inventory_collector.py

DESCRIPTION
    Cross-platform system inventory collector for Windows and macOS.
    Gathers hardware, OS, and software information for asset management.

USAGE
    python inventory_collector.py --output json
    python inventory_collector.py --output csv --file inventory.csv
    python inventory_collector.py --upload https://cmdb.company.com/api/inventory

NOTES
    - Full inventory on Windows and macOS; basic OS info only on Linux
    - Windows data comes from CIM (via PowerShell) and the registry - WMIC was
      removed from current Windows 11 builds and is not used
    - Outputs JSON or CSV format
    - Can POST to CMDB API
    - Gathers: hostname, OS, CPU, RAM, disk, serial, installed apps
    - JAMF/SCCM compatible output format
"""

__author__ = "Luis Ramirez"

import platform
import subprocess
try:
    import winreg  # Windows only
except ImportError:
    winreg = None
import socket
import json
import csv
import argparse
import sys
from datetime import datetime

try:
    import requests
except ImportError:
    requests = None


class InventoryCollector:
    """Cross-platform system inventory collector"""

    def __init__(self):
        self.system = platform.system()
        self.inventory = {}

    def collect_basic_info(self):
        """Collect basic system information"""
        self.inventory['timestamp'] = datetime.now().isoformat()
        self.inventory['hostname'] = socket.gethostname()
        self.inventory['fqdn'] = socket.getfqdn()
        self.inventory['os_type'] = self.system
        self.inventory['os_version'] = platform.version()
        self.inventory['os_release'] = platform.release()
        self.inventory['architecture'] = platform.machine()
        self.inventory['processor'] = platform.processor()

    def collect_mac_info(self):
        """Collect macOS-specific information"""
        try:
            # Get serial number
            result = subprocess.run(
                ['system_profiler', 'SPHardwareDataType'],
                capture_output=True,
                text=True
            )

            for line in result.stdout.split('\n'):
                if 'Serial Number' in line:
                    self.inventory['serial_number'] = line.split(':')[1].strip()
                elif 'Model Identifier' in line:
                    self.inventory['model'] = line.split(':')[1].strip()
                elif 'Total Number of Cores' in line:
                    self.inventory['cpu_cores'] = line.split(':')[1].strip()
                elif 'Memory' in line:
                    self.inventory['memory'] = line.split(':')[1].strip()

            # Get disk info
            result = subprocess.run(
                ['diskutil', 'info', '/'],
                capture_output=True,
                text=True
            )

            for line in result.stdout.split('\n'):
                if 'Disk Size' in line:
                    self.inventory['disk_size'] = line.split(':')[1].strip()
                elif 'Volume Free Space' in line:
                    self.inventory['disk_free'] = line.split(':')[1].strip()

        except Exception as e:
            print(f"Error collecting macOS info: {e}", file=sys.stderr)

    @staticmethod
    def _powershell_json(command, timeout=60):
        """Run a PowerShell command and return its output parsed from JSON."""
        result = subprocess.run(
            ['powershell', '-NoProfile', '-NonInteractive', '-Command',
             f'{command} | ConvertTo-Json -Depth 3 -Compress'],
            capture_output=True, text=True, timeout=timeout
        )
        if result.returncode != 0 or not result.stdout.strip():
            raise RuntimeError(result.stderr.strip() or 'no output from PowerShell')
        return json.loads(result.stdout)

    def collect_windows_info(self):
        """Collect Windows-specific information via CIM (WMIC is deprecated/removed)"""
        try:
            data = self._powershell_json(
                "$cs = Get-CimInstance Win32_ComputerSystem; "
                "$bios = Get-CimInstance Win32_BIOS; "
                "$cpu = @(Get-CimInstance Win32_Processor); "
                "$disk = Get-CimInstance Win32_LogicalDisk -Filter \"DeviceID='$env:SystemDrive'\"; "
                "[pscustomobject]@{ Serial = $bios.SerialNumber; Model = $cs.Model; "
                "Manufacturer = $cs.Manufacturer; "
                "Cores = ($cpu | Measure-Object NumberOfCores -Sum).Sum; "
                "Memory = $cs.TotalPhysicalMemory; DiskSize = $disk.Size; DiskFree = $disk.FreeSpace }"
            )
            self.inventory['serial_number'] = (data.get('Serial') or '').strip()
            self.inventory['model'] = (data.get('Model') or '').strip()
            self.inventory['manufacturer'] = (data.get('Manufacturer') or '').strip()
            self.inventory['cpu_cores'] = data.get('Cores')
            if data.get('Memory'):
                self.inventory['memory'] = f"{round(int(data['Memory']) / (1024**3), 2)} GB"
            if data.get('DiskSize'):
                self.inventory['disk_size'] = f"{round(int(data['DiskSize']) / (1024**3), 2)} GB"
                self.inventory['disk_free'] = f"{round(int(data['DiskFree']) / (1024**3), 2)} GB"

        except Exception as e:
            print(f"Error collecting Windows info: {e}", file=sys.stderr)

    @staticmethod
    def _windows_registry_apps():
        """Installed apps from the Uninstall keys (64-bit, 32-bit and per-user).

        Avoids Win32_Product / 'wmic product', which triggers MSI consistency
        checks (and repairs) on every installed package.
        """
        apps = {}
        locations = [
            (winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall", winreg.KEY_WOW64_64KEY),
            (winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall", winreg.KEY_WOW64_32KEY),
            (winreg.HKEY_CURRENT_USER, r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall", 0),
        ]
        for hive, path, view in locations:
            try:
                root = winreg.OpenKey(hive, path, 0, winreg.KEY_READ | view)
            except OSError:
                continue
            with root:
                for i in range(winreg.QueryInfoKey(root)[0]):
                    try:
                        with winreg.OpenKey(root, winreg.EnumKey(root, i)) as sub:
                            def value(name):
                                try:
                                    return winreg.QueryValueEx(sub, name)[0]
                                except OSError:
                                    return None
                            name = value('DisplayName')
                            if not name or value('SystemComponent') == 1:
                                continue
                            apps[name] = {
                                'name': name,
                                'version': value('DisplayVersion') or '',
                                'vendor': value('Publisher') or '',
                            }
                    except OSError:
                        continue
        return sorted(apps.values(), key=lambda a: a['name'].lower())

    def collect_installed_apps(self):
        """Collect list of installed applications"""
        apps = []

        if self.system == 'Darwin':  # macOS
            try:
                result = subprocess.run(
                    ['system_profiler', 'SPApplicationsDataType', '-json'],
                    capture_output=True,
                    text=True
                )
                data = json.loads(result.stdout)

                for app in data.get('SPApplicationsDataType', []):
                    apps.append({
                        'name': app.get('_name'),
                        'version': app.get('version'),
                        'vendor': app.get('obtained_from')
                    })
            except Exception as e:
                print(f"Error collecting macOS apps: {e}", file=sys.stderr)

        elif self.system == 'Windows' and winreg is not None:
            try:
                apps = self._windows_registry_apps()
            except Exception as e:
                print(f"Error collecting Windows apps: {e}", file=sys.stderr)

        self.inventory['installed_apps_count'] = len(apps)
        self.inventory['installed_apps'] = apps[:50]  # Limit to first 50

    def collect_all(self, include_apps=True):
        """Collect all inventory information"""
        print(f"Collecting inventory for {self.system} system...")

        self.collect_basic_info()

        if self.system == 'Darwin':
            self.collect_mac_info()
        elif self.system == 'Windows':
            self.collect_windows_info()

        if include_apps:
            self.collect_installed_apps()

        return self.inventory


def export_json(inventory, filename=None):
    """Export inventory to JSON format"""
    json_data = json.dumps(inventory, indent=2)

    if filename:
        with open(filename, 'w') as f:
            f.write(json_data)
        print(f"Inventory exported to {filename}")
    else:
        print(json_data)


def export_csv(inventory, filename='inventory.csv'):
    """Export inventory to CSV format"""
    # Flatten inventory for CSV (exclude apps list)
    flat_inventory = {k: v for k, v in inventory.items() if k != 'installed_apps'}

    with open(filename, 'w', newline='') as f:
        writer = csv.DictWriter(f, fieldnames=flat_inventory.keys())
        writer.writeheader()
        writer.writerow(flat_inventory)

    print(f"Inventory exported to {filename}")


def upload_to_api(inventory, url, api_key=None):
    """Upload inventory to CMDB API"""
    if requests is None:
        print("Error: requests module required for API upload. Install: pip install requests")
        return False

    headers = {'Content-Type': 'application/json'}
    if api_key:
        headers['Authorization'] = f'Bearer {api_key}'

    try:
        response = requests.post(url, json=inventory, headers=headers, timeout=10)
        response.raise_for_status()
        print(f"Inventory uploaded successfully to {url}")
        return True
    except requests.RequestException as e:
        print(f"Error uploading inventory: {e}", file=sys.stderr)
        return False


def main():
    parser = argparse.ArgumentParser(description='Cross-platform system inventory collector')
    parser.add_argument('--output', choices=['json', 'csv'], default='json',
                        help='Output format (default: json)')
    parser.add_argument('--file', help='Output filename')
    parser.add_argument('--upload', help='Upload to API endpoint URL')
    parser.add_argument('--api-key', help='API key for authentication')
    parser.add_argument('--no-apps', action='store_true',
                        help='Skip installed applications (faster)')

    args = parser.parse_args()

    # Collect inventory
    collector = InventoryCollector()
    # --no-apps now actually skips the (slow) application scan
    inventory = collector.collect_all(include_apps=not args.no_apps)

    # Output inventory
    if args.upload:
        upload_to_api(inventory, args.upload, args.api_key)
    elif args.output == 'json':
        export_json(inventory, args.file)
    elif args.output == 'csv':
        filename = args.file or 'inventory.csv'
        export_csv(inventory, filename)

    return 0


if __name__ == '__main__':
    sys.exit(main())
