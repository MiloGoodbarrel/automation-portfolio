#!/bin/bash

################################################
# Author: Luis Ramirez                         #
# Created: 2-20-2020                           #
# Updated: 12-4-2026                           #
################################################
#
# NAME
#   request-temp-admin-access.sh
#
# DESCRIPTION
#   User self-service script to request temporary admin access.
#   Two-party verification: the Mac shows a random code, the user reads it (and the
#   computer name) to the Service Desk, and the Service Desk returns a response code
#   generated with grant-admin-access.sh. Access is revoked automatically.
#
# USAGE
#   Deploy via JAMF Self Service (runs as root)
#   Parameter 4: access duration in minutes (default 15)
#   Parameter 5: Service Desk contact text (e.g. "x5555")
#
# HOW THE RESPONSE IS VERIFIED
#   response = first 8 decimal digits of HMAC-SHA256(device_key, "<code>|<UTC yyyymmdd>")
#   device_key is unique per Mac (HMAC of a master secret and the computer name, derived
#   by the Service Desk tooling) and is read from a root-only file deployed by MDM:
#       /Library/Application Support/TempAdmin/device.key   (root:wheel 0600)
#   Nothing secret is stored in this script or passed on the command line, and a
#   leaked device key only affects that one Mac.
#
# REVOCATION
#   A LaunchDaemon checks the expiry every minute and at boot, so access is removed
#   even if this policy is killed or the Mac restarts.
#

DURATION_MIN="${4:-15}"
DESK_CONTACT="${5:-the Service Desk}"
MAX_ATTEMPTS=3

STATE_DIR="/Library/Application Support/TempAdmin"
KEY_FILE="$STATE_DIR/device.key"
LOG_DIR="/var/log/tempAdmin"
LOG_FILE="$LOG_DIR/tempAdmin.log"
DAEMON_LABEL="com.company.tempadmin.revoke"
DAEMON_PLIST="/Library/LaunchDaemons/$DAEMON_LABEL.plist"
REVOKE_SCRIPT="$STATE_DIR/revoke.sh"

mkdir -p "$LOG_DIR"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG_FILE"; }

user=$(stat -f "%Su" /dev/console)
uid=$(id -u "$user")
host=$(scutil --get LocalHostName | tr '[:upper:]' '[:lower:]')
as_user() { launchctl asuser "$uid" sudo -u "$user" "$@"; }
dialog() { as_user osascript -e "display dialog \"$1\" buttons {\"OK\"} default button 1 with title \"Admin Access\" with icon ${2:-note}" >/dev/null 2>&1; }

if [ ! -f "$KEY_FILE" ]; then
    log "ERROR: device key missing ($KEY_FILE) - request from $user refused"
    dialog "Temporary admin access is not configured on this Mac. Please contact $DESK_CONTACT." stop
    exit 1
fi

if dseditgroup -o checkmember -m "$user" admin >/dev/null 2>&1; then
    dialog "You already have administrator rights."
    exit 0
fi

# HMAC computed with perl (ships with macOS); key and message go via the environment,
# never argv, so they cannot be read from the process list.
response_for() {   # response_for <code> <yyyymmdd>
    HMAC_KEY="$(tr -d '[:space:]' < "$KEY_FILE")" HMAC_MSG="$1|$2" perl -MDigest::SHA=hmac_sha256_hex \
        -e 'my $h = hmac_sha256_hex($ENV{HMAC_MSG}, $ENV{HMAC_KEY}); printf "%08d", hex(substr($h, 0, 12)) % 100000000;'
}

code=$(( $(od -An -N4 -tu4 /dev/urandom | tr -d ' ') % 900000 + 100000 ))
today=$(date -u +%Y%m%d)
yesterday=$(date -u -v-1d +%Y%m%d)
log "Request from $user on $host - code $code"

choice=$(as_user osascript -e "button returned of (display dialog \"Verification is required.\\n\\nContact $DESK_CONTACT and give them:\\n\\n   Computer: $host\\n   Code: $code\" buttons {\"Not Now\", \"I have a response\"} default button 2 with title \"Admin Access\")" 2>/dev/null)
if [ "$choice" != "I have a response" ]; then
    log "Request cancelled by $user"
    exit 0
fi

granted=false
for attempt in $(seq 1 $MAX_ATTEMPTS); do
    entered=$(as_user osascript -e 'text returned of (display dialog "Enter the response code from the Service Desk:" default answer "" with hidden answer with title "Admin Access")' 2>/dev/null | tr -cd '0-9')
    [ -z "$entered" ] && break
    if [ "$entered" = "$(response_for "$code" "$today")" ] || [ "$entered" = "$(response_for "$code" "$yesterday")" ]; then
        granted=true
        break
    fi
    log "Wrong response from $user (attempt $attempt)"
done

if [ "$granted" != true ]; then
    dialog "The response code was not accepted. Please run the request again." stop
    exit 1
fi

# ---- Install the revocation daemon BEFORE granting, so revocation can never be skipped ----
expiry=$(( $(date +%s) + DURATION_MIN * 60 ))
mkdir -p "$STATE_DIR"
echo "$user $expiry" > "$STATE_DIR/active"
chmod 600 "$STATE_DIR/active"

cat > "$REVOKE_SCRIPT" <<'EOF'
#!/bin/bash
STATE="/Library/Application Support/TempAdmin/active"
[ -f "$STATE" ] || exit 0
read -r user expiry < "$STATE"
if [ "$(date +%s)" -ge "$expiry" ]; then
    dseditgroup -o edit -d "$user" -t user admin
    echo "$(date '+%Y-%m-%d %H:%M:%S') Revoked admin from $user" >> /var/log/tempAdmin/tempAdmin.log
    rm -f "$STATE"
    rm -f /Library/LaunchDaemons/com.company.tempadmin.revoke.plist
    launchctl bootout system/com.company.tempadmin.revoke 2>/dev/null
fi
EOF
chmod 755 "$REVOKE_SCRIPT"
chown root:wheel "$REVOKE_SCRIPT"

cat > "$DAEMON_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$DAEMON_LABEL</string>
    <key>ProgramArguments</key><array><string>$REVOKE_SCRIPT</string></array>
    <key>StartInterval</key><integer>60</integer>
    <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
chown root:wheel "$DAEMON_PLIST"
chmod 644 "$DAEMON_PLIST"
launchctl bootout system/"$DAEMON_LABEL" 2>/dev/null
launchctl bootstrap system "$DAEMON_PLIST"

dseditgroup -o edit -a "$user" -t user admin
log "Admin granted to $user on $host until $(date -r "$expiry" '+%Y-%m-%d %H:%M:%S')"

dialog "Administrator access granted for $DURATION_MIN minutes.\\n\\nPlease use it responsibly - all activity is logged."
exit 0
