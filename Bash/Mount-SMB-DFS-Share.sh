#!/bin/bash

################################################
# Author: Luis Ramirez                         #
# Created: 1-25-2026                           #
# Updated: 12-4-2026                           #
################################################
#
# NAME
#   Mount-SMB-DFS-Share.sh
#
# DESCRIPTION
#   Auto-mount Windows DFS shares on macOS with Kerberos/Platform SSO support
#   Handles both AD-bound Macs and Platform SSO (Entra ID) authentication
#
# USAGE
#   Deploy via JAMF Pro as login policy
#   Automatically mounts corporate file shares at user login
#
# REQUIREMENTS
#   - macOS Ventura 13.x or later (SMB3 support)
#   - Active Directory binding OR Platform SSO / Kerberos SSO extension configured
#   - Network connectivity to Windows file servers
#
# JAMF PARAMETERS
#   $4 - DFS path (e.g., //domain.local/dfs/shares)
#   $5 - Desktop shortcut name (e.g., CompanyShares)
#   $6 - AD domain (e.g., CORP) - used to pre-fill the login prompt
#
# NOTES
#   - Jamf runs scripts as root, but root has no Kerberos ticket and a root-owned
#     mount is unusable by the user. The mount is therefore performed IN THE
#     CONSOLE USER'S SESSION ("mount volume"), exactly as Finder would do it.
#   - With a valid Kerberos ticket the mount is silent. Without one, macOS shows its
#     own credential dialog (with Keychain support) - this script never handles the
#     user's password, so it is never exposed in the process list or logs.
#   - SMB3-only, signing required (/etc/nsmb.conf)
#

# Variables
DFS_PATH="${4:-//domain.local/dfs/shares}"
SHORTCUT_NAME="${5:-CompanyShares}"
AD_DOMAIN="${6:-DOMAIN}"
LOG_FILE="/var/log/smb-mount.log"
SHARE_FRAGMENT="${DFS_PATH#//}"          # domain.local/dfs/shares

current_user=$(stat -f "%Su" /dev/console)
if [ -z "$current_user" ] || [ "$current_user" = "root" ] || [ "$current_user" = "loginwindow" ]; then
    echo "No user logged in - nothing to mount"
    exit 0
fi
user_uid=$(id -u "$current_user")
user_home=$(dscl . -read "/Users/$current_user" NFSHomeDirectory | awk '{print $2}')

log_message() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# Run a command in the console user's GUI session
as_user() {
    launchctl asuser "$user_uid" sudo -u "$current_user" "$@"
}

# Print the local mount point of the share, if mounted
find_mount_point() {
    mount -t smbfs | grep -Fi "${SHARE_FRAGMENT} on " | sed -E 's/^.* on (.*) \(smbfs.*$/\1/' | head -1
}

log_message "=== Starting SMB DFS Share Mount ==="
log_message "User: $current_user"
log_message "DFS Path: $DFS_PATH"

# Enforce SMB3 + signing (does not overwrite an existing, admin-managed file)
if [ ! -f "/etc/nsmb.conf" ]; then
    log_message "Creating /etc/nsmb.conf for SMB3 enforcement"
    cat > /etc/nsmb.conf << EOF
[default]
smb_neg=smb3_only
signing_required=yes
EOF
else
    log_message "/etc/nsmb.conf already exists - leaving it unchanged"
fi

existing=$(find_mount_point)
if [ -n "$existing" ]; then
    log_message "Share already mounted at $existing"
    exit 0
fi

# Kerberos: AD-bound Macs and the Kerberos SSO extension (Platform SSO) both put
# tickets in the user's credential cache; "klist -s" succeeds if one is valid.
if as_user klist -s 2>/dev/null; then
    log_message "Valid Kerberos ticket found - mounting with Kerberos"
    mount_url="smb:${DFS_PATH}"
else
    log_message "No Kerberos ticket - macOS will prompt the user for credentials"
    mount_url="smb://${AD_DOMAIN};${current_user}@${SHARE_FRAGMENT}"
fi

# Exit status of osascript itself (no pipe, so $? is not tee's status)
as_user osascript -e "mount volume \"${mount_url}\"" >> "$LOG_FILE" 2>&1
mount_status=$?

mount_point=$(find_mount_point)
if [ "$mount_status" -ne 0 ] || [ -z "$mount_point" ]; then
    log_message "ERROR: Mount failed (osascript exit $mount_status)"
    as_user osascript -e "display dialog \"Failed to connect to:\\n$DFS_PATH\\n\\nPlease verify:\\n- Username and password are correct\\n- VPN is connected (if required)\\n- File server is accessible\" buttons {\"OK\"} default button 1 with icon stop with title \"SMB Mount Failed\"" >/dev/null 2>&1
    exit 2
fi

log_message "SUCCESS: Share mounted at $mount_point"

desktop_alias="$user_home/Desktop/$SHORTCUT_NAME"
if [ ! -e "$desktop_alias" ]; then
    log_message "Creating Desktop shortcut: $desktop_alias"
    as_user ln -s "$mount_point" "$desktop_alias" 2>/dev/null
fi

log_message "=== SMB Mount Complete ==="
exit 0
