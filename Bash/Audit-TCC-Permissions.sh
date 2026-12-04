#!/bin/bash

################################################
# Author: Luis Ramirez                         #
# Created: 1-25-2026                           #
# Updated: 12-4-2026                           #
################################################
#
# NAME
#   Audit-TCC-Permissions.sh
#
# DESCRIPTION
#   Audit Transparency, Consent, and Control (TCC) permissions
#   Report apps with Full Disk Access, Screen Recording, and other sensitive permissions
#
# USAGE
#   Deploy via JAMF Pro as compliance audit
#   Run monthly to identify unauthorized privacy permissions
#
# REQUIREMENTS
#   - macOS Monterey 12.x or later
#   - Runs as root
#   - The process running the script (e.g. the Jamf binary) needs Full Disk Access
#     (grant via a PPPC profile). Without it the TCC databases are unreadable and the
#     script exits with code 3 instead of silently reporting "no apps".
#
# NOTES
#   - Device-wide grants (Full Disk Access, Screen Recording, Accessibility, Input
#     Monitoring) live in the system TCC.db.
#   - Camera and Microphone grants are per user, stored in each user's
#     ~/Library/Application Support/com.apple.TCC/TCC.db - those are audited per user.
#   - Direct TCC database modification is blocked; use PPPC configuration profiles.
#
# EXIT CODES
#   0 - Audit complete
#   1 - Not running as root
#   2 - System TCC database not found
#   3 - TCC database not readable (Full Disk Access missing)
#

LOG_FILE="/var/log/tcc-audit.log"
SYSTEM_TCC_DB="/Library/Application Support/com.apple.TCC/TCC.db"
REPORT_FILE="/var/log/tcc-audit-report.txt"

log_message() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

log_message "=== TCC Permissions Audit ==="

if [ "$EUID" -ne 0 ]; then
    log_message "ERROR: This script must run as root"
    exit 1
fi

os_full_version=$(sw_vers -productVersion)
log_message "macOS version: $os_full_version"

if [ ! -f "$SYSTEM_TCC_DB" ]; then
    log_message "ERROR: TCC database not found at $SYSTEM_TCC_DB"
    exit 2
fi

# Fail loudly if we cannot read TCC (otherwise every query would look like "no apps")
if ! sqlite3 "$SYSTEM_TCC_DB" "SELECT COUNT(*) FROM access;" >/dev/null 2>&1; then
    log_message "ERROR: Cannot read $SYSTEM_TCC_DB - grant Full Disk Access to the process running this script"
    echo "<result>ERROR: TCC unreadable (Full Disk Access required)</result>"
    exit 3
fi

cat > "$REPORT_FILE" << EOF
===============================================
TCC PERMISSIONS AUDIT REPORT
===============================================
Generated: $(date '+%Y-%m-%d %H:%M:%S')
macOS Version: $os_full_version
Hostname: $(hostname)
===============================================
EOF

# audit_service <label> <service> <db> [owner]
# Appends allowed clients to the report and prints the count.
audit_service() {
    local label="$1" service="$2" db="$3" owner="$4" clients count
    clients=$(sqlite3 "$db" "SELECT client FROM access WHERE service='$service' AND auth_value=2;" 2>/dev/null)
    if [ -z "$clients" ]; then
        echo 0
        return
    fi
    count=$(printf '%s\n' "$clients" | wc -l | tr -d ' ')
    {
        echo ""
        if [ -n "$owner" ]; then echo "$label - user: $owner"; else echo "$label"; fi
        echo "======================================"
        printf '%s\n' "$clients" | sed 's/^/  App: /'
    } >> "$REPORT_FILE"
    echo "$count"
}

# ---- Device-wide grants (system TCC.db) ----
log_message "Auditing device-wide grants..."
fda_count=$(audit_service "FULL DISK ACCESS (High Risk)" kTCCServiceSystemPolicyAllFiles "$SYSTEM_TCC_DB")
screen_count=$(audit_service "SCREEN RECORDING (Medium Risk)" kTCCServiceScreenCapture "$SYSTEM_TCC_DB")
accessibility_count=$(audit_service "ACCESSIBILITY (High Risk)" kTCCServiceAccessibility "$SYSTEM_TCC_DB")
input_count=$(audit_service "INPUT MONITORING (High Risk)" kTCCServiceListenEvent "$SYSTEM_TCC_DB")

# ---- Per-user grants (each user's TCC.db) ----
log_message "Auditing per-user camera/microphone grants..."
camera_count=0
mic_count=0
for user_dir in /Users/*; do
    user=$(basename "$user_dir")
    user_db="$user_dir/Library/Application Support/com.apple.TCC/TCC.db"
    [ -f "$user_db" ] || continue
    c=$(audit_service "CAMERA ACCESS" kTCCServiceCamera "$user_db" "$user")
    m=$(audit_service "MICROPHONE ACCESS" kTCCServiceMicrophone "$user_db" "$user")
    camera_count=$((camera_count + c))
    mic_count=$((mic_count + m))
done

log_message "Full Disk Access: $fda_count | Screen Recording: $screen_count | Accessibility: $accessibility_count | Input Monitoring: $input_count"
log_message "Camera (all users): $camera_count | Microphone (all users): $mic_count"

# ---- Privacy (PPPC) profiles ----
pppc_profiles=$(profiles show -type configuration -output stdout-xml 2>/dev/null | grep -c "com.apple.TCC.configuration-profile-policy")
{
    echo ""
    echo "PPPC (Privacy Preferences) payloads installed: ${pppc_profiles:-0}"
    echo ""
    echo "==============================================="
    echo "SUMMARY"
    echo "==============================================="
    echo "Full Disk Access: $fda_count app(s)"
    echo "Screen Recording: $screen_count app(s)"
    echo "Accessibility: $accessibility_count app(s)"
    echo "Input Monitoring: $input_count app(s)"
    echo "Camera (all users): $camera_count grant(s)"
    echo "Microphone (all users): $mic_count grant(s)"
    echo "==============================================="
} >> "$REPORT_FILE"

log_message "=== TCC Audit Complete - report: $REPORT_FILE ==="
cat "$REPORT_FILE"

# Jamf extension-attribute style output
echo "<result>FDA:${fda_count}|Screen:${screen_count}|Accessibility:${accessibility_count}|Camera:${camera_count}|Mic:${mic_count}</result>"
exit 0
