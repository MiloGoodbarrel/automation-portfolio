#!/bin/bash

################################################
# Author: Luis Ramirez                         #
# Created: 8-5-2019                            #
# Updated: 12-4-2026                           #
################################################
#
# NAME
#   universal-app-updater.sh
#
# DESCRIPTION
#   Generic application updater framework for JAMF Pro
#   Downloads and installs applications with user notifications
#   Handles running applications and user postponement
#
# USAGE
#   Via JAMF Pro policy with parameters:
#   Parameter 4: Application path (e.g., /Applications/Firefox.app)
#   Parameter 5: Icon name inside Contents/Resources (e.g., firefox) - optional
#   Parameter 6: Download URL (DMG, ZIP or PKG). Optional for the built-in
#                vendor URLs below (Firefox, Microsoft Teams).
#
# NOTES
#   - Prompts user if app is running; allows postponement
#   - Downloads and VERIFIES the new version (code signature / Gatekeeper) BEFORE
#     touching the installed app - a failed download never leaves the user without it
#   - Supports DMG (app or pkg inside), ZIP (app or pkg inside) and PKG
#   - Relaunches the app as the logged-in user if it was running
#
# EXIT CODES
#   0 - Updated, or user postponed
#   1 - Bad parameters / download failed
#   2 - Verification failed (unsigned / rejected by Gatekeeper)
#   3 - Install failed
#

app_path="${4%/}"
icns="${5}"
download_url="${6}"

jamfHelper="/Library/Application Support/JAMF/bin/jamfHelper.app/Contents/MacOS/jamfHelper"
logged_in_user=$(stat -f "%Su" /dev/console)
logged_in_uid=$(id -u "$logged_in_user" 2>/dev/null)

if [ -z "$app_path" ] || [[ "$app_path" != *.app ]]; then
    echo "ERROR: Parameter 4 must be an application path ending in .app"
    exit 1
fi

app_name=$(basename "$app_path" .app)

# Vendor "latest" URLs for apps whose links are not static
if [ -z "$download_url" ]; then
    case "$app_name" in
        "Firefox")         download_url="https://download.mozilla.org/?product=firefox-latest-ssl&os=osx&lang=en-US" ;;
        "Microsoft Teams") download_url="https://go.microsoft.com/fwlink/?linkid=2249065" ;;  # new Teams (pkg)
        *) echo "ERROR: Parameter 6 (download URL) is required for $app_name"; exit 1 ;;
    esac
fi

icon="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericApplicationIcon.icns"
[ -n "$icns" ] && [ -f "$app_path/Contents/Resources/$icns.icns" ] && icon="$app_path/Contents/Resources/$icns.icns"

work_dir=$(mktemp -d /private/tmp/app-updater.XXXXXX)
mount_point="$work_dir/mnt"
cleanup() {
    [ -d "$mount_point" ] && hdiutil detach "$mount_point" -quiet -force 2>/dev/null
    rm -rf "$work_dir"
}
trap cleanup EXIT

# ---------- Is the app running? ----------
was_running=false
if [ -d "$app_path" ]; then
    executable=$(defaults read "$app_path/Contents/Info" CFBundleExecutable 2>/dev/null)
    if [ -n "$executable" ] && pgrep -x "$executable" >/dev/null; then
        was_running=true
        choice=$("$jamfHelper" -windowType utility -icon "$icon" -title "$app_name needs to update" \
            -description "$app_name is open and needs to close before it can be updated." \
            -button1 "Update Now" -button2 "Not Now" -defaultButton 1 -cancelButton 2)
        if [ "$choice" != "0" ]; then
            "$jamfHelper" -windowType utility -icon "$icon" -title "$app_name update postponed" \
                -description "Open Self Service when you are ready to update $app_name." -button1 "OK" -defaultButton 1
            echo "User postponed update"
            exit 0
        fi
    fi
fi

# ---------- Download ----------
echo "Downloading $app_name from $download_url"
download="$work_dir/download"
if ! curl -fsSL --retry 3 --connect-timeout 30 -o "$download" "$download_url"; then
    echo "ERROR: Download failed"
    exit 1
fi

# ---------- Helpers ----------
verify_app() {
    codesign --verify --deep --strict "$1" 2>/dev/null && spctl --assess --type execute "$1" 2>/dev/null
}

verify_pkg() {
    pkgutil --check-signature "$1" 2>/dev/null | grep -q "Status: signed"
}

install_pkg() {
    verify_pkg "$1" || { echo "ERROR: Package signature check failed"; exit 2; }
    installer -pkg "$1" -target / || { echo "ERROR: installer failed"; exit 3; }
}

install_app_from() {
    local src_dir="$1" new_app
    new_app=$(find "$src_dir" -maxdepth 2 -name "*.app" -type d | head -1)
    if [ -z "$new_app" ]; then
        local pkg
        pkg=$(find "$src_dir" -maxdepth 2 -name "*.pkg" | head -1)
        [ -n "$pkg" ] || { echo "ERROR: No .app or .pkg found in download"; exit 3; }
        install_pkg "$pkg"
        return
    fi
    verify_app "$new_app" || { echo "ERROR: $new_app failed code-signature/Gatekeeper check"; exit 2; }

    [ "$was_running" = true ] && pkill -x "$executable" && sleep 3
    # Only now that the new copy is verified do we replace the installed one
    rm -rf "$app_path"
    ditto "$new_app" "$app_path" || { echo "ERROR: Copy to $app_path failed"; exit 3; }
}

# ---------- Install by file type ----------
if hdiutil imageinfo "$download" >/dev/null 2>&1; then
    echo "Download is a disk image"
    mkdir -p "$mount_point"
    hdiutil attach "$download" -nobrowse -noverify -quiet -mountpoint "$mount_point" || { echo "ERROR: Could not mount DMG"; exit 3; }
    install_app_from "$mount_point"
elif unzip -tq "$download" >/dev/null 2>&1; then
    echo "Download is a ZIP archive"
    ditto -x -k "$download" "$work_dir/unzipped" || { echo "ERROR: Could not extract ZIP"; exit 3; }
    install_app_from "$work_dir/unzipped"
elif [ "$(head -c 4 "$download")" = "xar!" ]; then
    echo "Download is a flat package"
    [ "$was_running" = true ] && pkill -x "$executable" && sleep 3
    install_pkg "$download"
else
    echo "ERROR: Unrecognised download type: $(file -b "$download")"
    exit 3
fi

new_version=$(defaults read "$app_path/Contents/Info" CFBundleShortVersionString 2>/dev/null)
echo "$app_name updated to version ${new_version:-unknown}"

# Relaunch in the user's session (never as root)
if [ "$was_running" = true ] && [ -n "$logged_in_uid" ]; then
    launchctl asuser "$logged_in_uid" sudo -u "$logged_in_user" open -a "$app_path"
fi

exit 0
