#!/bin/bash

################################################
# Author: Luis Ramirez                         #
# Created: 4-27-2020                           #
# Updated: 12-4-2026                           #
################################################
#
# NAME
#   update-zoom-client.sh
#
# DESCRIPTION
#   Automatically downloads and installs the latest Zoom client.
#   Skips the install when the installed version is already current.
#
# USAGE
#   Deploy via JAMF policy or Self Service
#
# NOTES
#   - Never interrupts an active meeting (CptHost process running = in a meeting);
#     the script exits 0 and the policy can retry at next check-in
#   - Verifies the package signature before installing
#   - Preserves user settings
#

LOGFILE="/var/log/zoom-update.log"
DOWNLOAD_URL="https://zoom.us/client/latest/ZoomInstallerIT.pkg"   # IT (mass-deployment) installer

log_message() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') - $1" | tee -a "$LOGFILE"
}

# "6.2.11 (43613)" and "6.2.11.43613" both become "6.2.11.43613"
normalize_version() {
    echo "$1" | tr -cs '0-9' '.' | sed 's/^\.//; s/\.$//'
}

log_message "Starting Zoom update process"

if pgrep -x "CptHost" >/dev/null; then
    log_message "User is in a Zoom meeting - deferring update"
    exit 0
fi

TEMP_DIR=$(mktemp -d /private/tmp/zoom-installer.XXXXXX)
trap 'rm -rf "$TEMP_DIR"' EXIT

log_message "Downloading latest Zoom installer"
if ! curl -fsSL --retry 3 -o "$TEMP_DIR/Zoom.pkg" "$DOWNLOAD_URL"; then
    log_message "ERROR: Failed to download Zoom installer"
    exit 1
fi

if ! pkgutil --check-signature "$TEMP_DIR/Zoom.pkg" | grep -q "Status: signed"; then
    log_message "ERROR: Downloaded package is not properly signed"
    exit 1
fi

# PackageInfo is XML (not a plist): read the version attribute of <pkg-info>
pkgutil --expand "$TEMP_DIR/Zoom.pkg" "$TEMP_DIR/expanded" >/dev/null 2>&1
package_info=$(find "$TEMP_DIR/expanded" -name PackageInfo -maxdepth 2 | head -1)
downloadedVersion=""
if [ -n "$package_info" ]; then
    downloadedVersion=$(xmllint --xpath 'string(/pkg-info/@version)' "$package_info" 2>/dev/null)
fi
log_message "Available version: ${downloadedVersion:-unknown}"

if [ -d "/Applications/zoom.us.app" ]; then
    installedVersion=$(defaults read "/Applications/zoom.us.app/Contents/Info" CFBundleVersion 2>/dev/null)
    log_message "Installed version: $installedVersion"
    if [ -n "$downloadedVersion" ] && [ "$(normalize_version "$installedVersion")" = "$(normalize_version "$downloadedVersion")" ]; then
        log_message "Zoom is already up to date"
        exit 0
    fi
else
    log_message "Zoom not currently installed"
fi

if pgrep -x "zoom.us" >/dev/null; then
    log_message "Zoom is open (no active meeting) - quitting before update"
    pkill -x "zoom.us"
    sleep 2
fi

log_message "Installing Zoom ${downloadedVersion}"
if installer -pkg "$TEMP_DIR/Zoom.pkg" -target /; then
    newVersion=$(defaults read "/Applications/zoom.us.app/Contents/Info" CFBundleVersion 2>/dev/null)
    log_message "Zoom successfully installed/updated - version $newVersion"
    exit 0
else
    log_message "ERROR: Zoom installation failed"
    exit 1
fi
