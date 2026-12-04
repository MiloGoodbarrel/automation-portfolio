#!/bin/bash

################################################
# Author: Luis Ramirez                         #
# Created: 3-18-2020                           #
# Updated: 12-4-2026                           #
################################################
#
# NAME
#   generate-diagnostic-report.sh
#
# DESCRIPTION
#   Generates macOS system diagnostic report and emails to support
#   Supports both Apple Mail and Microsoft Outlook
#   Runs sysdiagnose and attaches output to email template
#
# USAGE
#   Jamf Self Service policy (runs as root). Parameter 4: support email address.
#
# NOTES
#   - sysdiagnose runs non-interactively (-u) and is copied to the user's Desktop
#     so the user's mail client can read and attach it
#   - Default mail app is read from the LaunchServices "secure" plist (macOS 10.11+);
#     when no mailto handler is set, macOS uses Apple Mail
#   - Falls back to a plain dialog telling the user where the file is
#

SUPPORT_EMAIL="${4:-support@yourcompany.com}"

user=$(stat -f "%Su" /dev/console)
uid=$(id -u "$user")
user_home=$(dscl . -read "/Users/$user" NFSHomeDirectory | awk '{print $2}')
computer=$(scutil --get ComputerName 2>/dev/null || hostname)
archive_name="sysdiagnose_$(date +%Y%m%d_%H%M%S)_${computer// /_}"

as_user() { launchctl asuser "$uid" sudo -u "$user" "$@"; }

# ---- Run sysdiagnose (no UI, fixed output name) ----
echo "Running sysdiagnose (this takes a few minutes)..."
sysdiagnose -u -f /var/tmp -A "$archive_name" >/dev/null 2>&1
diag_file=$(ls -t /var/tmp/"${archive_name}"*.tar.gz 2>/dev/null | head -1)

if [ -z "$diag_file" ]; then
    echo "ERROR: sysdiagnose did not produce an archive"
    as_user osascript -e 'display dialog "The diagnostic report could not be generated. Please contact IT." buttons {"OK"} default button 1 with icon stop'
    exit 1
fi

# Root-owned 0600 archive in /var/tmp is unreadable by the user's mail client
user_copy="$user_home/Desktop/$(basename "$diag_file")"
cp "$diag_file" "$user_copy" && chown "$user" "$user_copy"
echo "Diagnostic saved to $user_copy"

# ---- Default mail client (mailto handler) ----
ls_plist="$user_home/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist"
default_mail=$(plutil -convert xml1 -o - "$ls_plist" 2>/dev/null | awk '
    /<dict>/   { buf = "" }
    { buf = buf $0 "\n" }
    /<\/dict>/ {
        if (buf ~ /<string>mailto<\/string>/) {
            last = ""
            while (match(buf, /LSHandlerRoleAll<\/key>[[:space:]]*<string>[^<]+/)) {
                s = substr(buf, RSTART, RLENGTH); sub(/.*<string>/, "", s); last = s
                buf = substr(buf, RSTART + RLENGTH)
            }
            if (last != "" && last != "-") { print last; exit }
        }
    }')
default_mail=$(echo "${default_mail:-com.apple.mail}" | tr '[:upper:]' '[:lower:]')
echo "Default mail client: $default_mail"

subject="System Diagnostic Logs from ${computer}"

case "$default_mail" in
    com.apple.mail)
        as_user osascript <<EOF
tell application "Mail"
    set theContent to "Included are System Diagnostic logs from the computer ${computer}." & return & return & "Please describe what was happening when the problem occurred." & return & return & "Affected Application:" & return & "Is the problem reproducible:" & return & "Steps to reproduce:" & return & "Expected Results:" & return & "Actual Results:" & return
    set theEmail to make new outgoing message with properties {visible:true, subject:"${subject}", content:theContent}
    tell theEmail
        make new to recipient at end of to recipients with properties {address:"${SUPPORT_EMAIL}"}
        make new attachment with properties {file name:(POSIX file "${user_copy}" as alias)} at after last paragraph
    end tell
    activate
end tell
EOF
        ;;
    com.microsoft.outlook)
        as_user osascript <<EOF
tell application "Microsoft Outlook"
    set theContent to "Included are System Diagnostic logs from the computer ${computer}.<br><br>Please describe what was happening when the problem occurred.<br><br>Affected Application:<br>Is the problem reproducible:<br>Steps to reproduce:<br>Expected Results:<br>Actual Results:<br>"
    set newMessage to make new outgoing message with properties {subject:"${subject}", content:theContent}
    make new recipient at newMessage with properties {email address:{name:"Support", address:"${SUPPORT_EMAIL}"}}
    make new attachment at newMessage with properties {file:(POSIX file "${user_copy}" as alias)}
    open newMessage
    activate
end tell
EOF
        ;;
    *)
        as_user osascript -e "display dialog \"Your diagnostic report was saved to your Desktop:\\n\\n$(basename "$user_copy")\\n\\nPlease email it to ${SUPPORT_EMAIL}.\" buttons {\"OK\"} default button 1 with title \"Diagnostic Report\""
        logger "generate-diagnostic-report: no supported mail client ($default_mail)"
        ;;
esac

exit 0
