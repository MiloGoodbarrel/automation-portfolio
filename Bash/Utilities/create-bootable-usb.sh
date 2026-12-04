#!/bin/bash

################################################
# Author: Luis Ramirez                         #
# Created: 4-23-2021                           #
# Updated: 12-4-2026                           #
################################################
#
# NAME
#   create-bootable-usb.sh
#
# DESCRIPTION
#   Interactive macOS bootable USB creator for JAMF Self Service.
#   Lets the technician pick any macOS installer Apple currently offers (or one
#   already in /Applications), downloads it if needed, and writes it to a USB drive.
#
# USAGE
#   Deploy via JAMF Pro Self Service policy (runs as root)
#
# NOTES
#   - Uses only built-in tools: "softwareupdate --list-full-installers" /
#     "--fetch-full-installer" (no third-party download scripts)
#   - Only EXTERNAL, PHYSICAL volumes of 16 GB or more are offered as targets
#   - The technician must type the exact volume name to confirm, because
#     createinstallmedia ERASES the target volume
#
# EXIT CODES
#   0 - Media created, or user cancelled
#   1 - No suitable installer / download failed
#   2 - No suitable USB volume
#   3 - createinstallmedia failed
#

TITLE="Bootable Media Creator"
MIN_BYTES=$((16 * 1000 * 1000 * 1000))

user=$(stat -f "%Su" /dev/console)
uid=$(id -u "$user")
as_user() { launchctl asuser "$uid" sudo -u "$user" "$@"; }

dialog() {   # dialog <message> [icon]
    as_user osascript -e "display dialog \"$1\" buttons {\"OK\"} default button 1 with title \"$TITLE\" with icon ${2:-note}" >/dev/null 2>&1
}

choose() {   # choose <prompt> <items...>  -> prints the choice, empty if cancelled
    local prompt="$1"; shift
    local list="" item
    for item in "$@"; do list="$list\"${item//\"/}\","; done
    list="{${list%,}}"
    local result
    result=$(as_user osascript -e "choose from list $list with prompt \"$prompt\" with title \"$TITLE\"" 2>/dev/null)
    [ "$result" = "false" ] && result=""
    echo "$result"
}

# ---------- 1. Pick an installer ----------
options=()
while IFS= read -r app; do
    [ -n "$app" ] && options+=("Installed: $(basename "$app" .app)")
done < <(ls -d /Applications/Install\ macOS*.app 2>/dev/null)

while IFS= read -r line; do
    options+=("Download: $line")
done < <(softwareupdate --list-full-installers 2>/dev/null |
         awk -F', ' '/Title:/ { sub(/.*Title: /, "", $1); sub(/Version: /, "", $2); print $1 " " $2 }')

if [ ${#options[@]} -eq 0 ]; then
    dialog "No macOS installers are available. Check the network connection and try again." stop
    exit 1
fi

choice=$(choose "Select the macOS version to write to USB:" "${options[@]}")
[ -z "$choice" ] && { echo "User cancelled"; exit 0; }

if [[ "$choice" == Installed:* ]]; then
    installer_app="/Applications/${choice#Installed: }.app"
else
    version="${choice##* }"
    echo "Downloading macOS $version installer..."
    dialog "Downloading the macOS $version installer. This can take a while - you will be notified when it is ready."
    if ! softwareupdate --fetch-full-installer --full-installer-version "$version"; then
        dialog "Download of macOS $version failed." stop
        exit 1
    fi
    installer_app=$(ls -dt /Applications/Install\ macOS*.app 2>/dev/null | head -1)
fi

createinstallmedia="$installer_app/Contents/Resources/createinstallmedia"
if [ ! -x "$createinstallmedia" ]; then
    dialog "The installer at $installer_app is incomplete (createinstallmedia missing)." stop
    exit 1
fi

# ---------- 2. Pick the target volume (external, physical, >= 16 GB only) ----------
volumes=()
for vol in /Volumes/*; do
    [ -d "$vol" ] || continue
    info=$(diskutil info "$vol" 2>/dev/null) || continue
    echo "$info" | grep -Eq "Device Location:[[:space:]]+External|Removable Media:[[:space:]]+(Removable|Yes)" || continue
    echo "$info" | grep -q "Virtual:[[:space:]]*Yes" && continue
    size=$(echo "$info" | awk -F'[()]' '/Disk Size|Volume Total Space|Container Total Space/ {print $2; exit}' | awk '{print $1}')
    [ -n "$size" ] && [ "$size" -ge "$MIN_BYTES" ] 2>/dev/null || continue
    volumes+=("$(basename "$vol")")
done

if [ ${#volumes[@]} -eq 0 ]; then
    dialog "No external USB drive of 16 GB or larger was found. Insert a drive and run this again." caution
    exit 2
fi

target=$(choose "Select the USB drive to ERASE and make bootable:" "${volumes[@]}")
[ -z "$target" ] && { echo "User cancelled"; exit 0; }

# ---------- 3. Typed confirmation ----------
typed=$(as_user osascript -e "text returned of (display dialog \"ALL DATA on '$target' will be ERASED.\\n\\nType the volume name exactly to confirm:\" default answer \"\" buttons {\"Cancel\", \"Erase\"} default button 2 with title \"$TITLE\" with icon caution)" 2>/dev/null)
if [ "$typed" != "$target" ]; then
    dialog "Confirmation did not match - nothing was erased."
    exit 0
fi

# ---------- 4. Create media ----------
echo "Creating bootable media from $installer_app on /Volumes/$target"
dialog "Creating bootable media on '$target'. This takes 10-30 minutes; do not remove the drive."
if "$createinstallmedia" --volume "/Volumes/$target" --nointeraction; then
    dialog "Bootable installer created successfully."
    exit 0
else
    dialog "createinstallmedia failed - see the policy log for details." stop
    exit 3
fi
