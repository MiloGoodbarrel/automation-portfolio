#!/bin/bash

################################################
# Author: Luis Ramirez                         #
# Created: 2-20-2020                           #
# Updated: 12-4-2026                           #
################################################
#
# NAME
#   grant-admin-access.sh
#
# DESCRIPTION
#   Service Desk counterpart to request-temp-admin-access.sh (macOS) and
#   Request-AdminAccessVerification.ps1 (Windows). Given the computer name and the
#   code shown on the user's screen, prints the response code that grants access.
#
# USAGE
#   ./grant-admin-access.sh                       # prompts for computer + code
#   ./grant-admin-access.sh --device-key HOST     # print HOST's device key for MDM deployment
#
# SECRETS
#   The master secret is read from the login keychain (generic password, service
#   "TempAdminMaster"), or prompted for with hidden input. It is never a CLI argument.
#     security add-generic-password -s TempAdminMaster -a tempadmin -w   # one-time setup
#
#   device_key = HMAC-SHA256(master, lowercase(computer name))   (hex)
#   response   = first 8 digits of HMAC-SHA256(device_key, "<code>|<UTC yyyymmdd>")
#

LOG_DIR="$HOME/Library/Logs/TempAdmin"
mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/grantAccess.log"

master=$(security find-generic-password -s TempAdminMaster -w 2>/dev/null)
if [ -z "$master" ]; then
    read -r -s -p "Master secret: " master
    echo
fi
[ -z "$master" ] && { echo "No master secret available"; exit 1; }

hmac_hex() {   # hmac_hex <key> <message>  (via environment, not argv)
    HMAC_KEY="$1" HMAC_MSG="$2" perl -MDigest::SHA=hmac_sha256_hex -e 'print hmac_sha256_hex($ENV{HMAC_MSG}, $ENV{HMAC_KEY});'
}

device_key_for() {
    hmac_hex "$master" "$(echo "$1" | tr '[:upper:]' '[:lower:]')"
}

if [ "$1" = "--device-key" ] && [ -n "$2" ]; then
    device_key_for "$2"
    echo
    exit 0
fi

read -r -p "Computer name shown on the user's screen: " host
read -r -p "Verification code: " code
code=$(echo "$code" | tr -cd '0-9')
if [ -z "$host" ] || [ -z "$code" ]; then
    echo "Computer name and code are required"
    exit 1
fi

device_key=$(device_key_for "$host")
h=$(hmac_hex "$device_key" "$code|$(date -u +%Y%m%d)")
response=$(printf '%08d' $(( 16#${h:0:12} % 100000000 )))

echo
echo "Response code for $host: $response"
echo "$(date '+%Y-%m-%d %H:%M:%S') Response issued for $host (code $code) by $(whoami)" >> "$LOG_FILE"
exit 0
