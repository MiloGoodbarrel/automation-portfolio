#!/bin/bash

################################################
# Author: Luis Ramirez                         #
# Created: 5-8-2019                            #
# Updated: 12-4-2026                           #
################################################
#
# NAME
#   install-homebrew.sh
#
# DESCRIPTION
#   Installs Homebrew package manager on macOS (Apple Silicon and Intel).
#   Includes Xcode Command Line Tools installation if needed.
#
# USAGE
#   Deploy via JAMF policy for developer workstations (runs as root)
#
# NOTES
#   - Uses Homebrew's supported prefixes: /opt/homebrew (Apple Silicon) and
#     /usr/local with the repository in /usr/local/Homebrew (Intel)
#   - Homebrew is installed as a git clone so "brew update" works
#   - Only Homebrew's own directories are given to the console user; the rest of
#     /usr/local keeps its normal ownership
#   - brew itself always runs as the console user, never as root
#   - Caffeinate prevents sleep during install
#

LOG="/private/var/log/homebrew-install.log"

logme() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') - $1" | tee -a "$LOG"
}

logme "=== Homebrew Installation Started ==="

consoleuser=$(stat -f%Su /dev/console)
if [ -z "$consoleuser" ] || [ "$consoleuser" = "root" ] || [ "$consoleuser" = "loginwindow" ]; then
    logme "ERROR: No user logged in - Homebrew must be owned by a real user"
    exit 1
fi
logme "Console user: $consoleuser"

if [ "$(uname -m)" = "arm64" ]; then
    PREFIX="/opt/homebrew"
    REPO="/opt/homebrew"
else
    PREFIX="/usr/local"
    REPO="/usr/local/Homebrew"
fi
BREW="$PREFIX/bin/brew"
logme "Architecture: $(uname -m) - prefix $PREFIX"

caffeinate -dimu &
caffeinatepid=$!
trap 'kill $caffeinatepid 2>/dev/null' EXIT

as_user() { sudo -u "$consoleuser" -H "$@"; }

# ---- Xcode Command Line Tools (provides git) ----
if ! xcode-select -p >/dev/null 2>&1 || [ ! -x /Library/Developer/CommandLineTools/usr/bin/git ]; then
    logme "Installing Xcode Command Line Tools"
    touch /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
    clt=$(softwareupdate -l 2>/dev/null | awk -F': ' '/Label: Command Line Tools/ {print $2}' | sort -V | tail -n1)
    if [ -z "$clt" ]; then
        logme "ERROR: Command Line Tools not offered by softwareupdate"
        rm -f /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
        exit 1
    fi
    logme "Installing: $clt"
    softwareupdate -i "$clt" --verbose >> "$LOG" 2>&1
    rm -f /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
    xcode-select --switch /Library/Developer/CommandLineTools
else
    logme "Xcode Command Line Tools already installed"
fi

# ---- Homebrew ----
if [ -x "$BREW" ]; then
    logme "Homebrew already installed - updating"
    as_user "$BREW" update >> "$LOG" 2>&1
else
    logme "Installing Homebrew into $REPO"
    homebrew_dirs=(bin etc include lib sbin share opt var Cellar Caskroom Frameworks
                   share/zsh share/zsh/site-functions var/homebrew var/homebrew/linked)

    mkdir -p "$REPO"
    for d in "${homebrew_dirs[@]}"; do mkdir -p "$PREFIX/$d"; done

    # Ownership: only Homebrew's directories (never chown all of /usr/local)
    chown -R "$consoleuser":admin "$REPO"
    for d in "${homebrew_dirs[@]}"; do chown "$consoleuser":admin "$PREFIX/$d"; done

    if ! as_user git clone --depth 1 https://github.com/Homebrew/brew "$REPO" >> "$LOG" 2>&1; then
        # git refuses to clone into a non-empty dir; on Apple Silicon REPO == PREFIX
        as_user git -C "$REPO" init -q &&
        as_user git -C "$REPO" remote add origin https://github.com/Homebrew/brew &&
        as_user git -C "$REPO" fetch --depth 1 origin HEAD >> "$LOG" 2>&1 &&
        as_user git -C "$REPO" reset --hard FETCH_HEAD >> "$LOG" 2>&1
    fi

    if [ "$REPO" != "$PREFIX" ]; then
        ln -sf "$REPO/bin/brew" "$BREW"
        chown -h "$consoleuser":admin "$BREW"
    fi

    if [ ! -x "$BREW" ]; then
        logme "ERROR: Homebrew installation failed"
        exit 1
    fi
    as_user "$BREW" update --force --quiet >> "$LOG" 2>&1
fi

version=$(as_user "$BREW" --version 2>/dev/null | head -n1)
logme "Homebrew ready: $version"

# Apple Silicon: make sure brew is on the user's PATH
if [ "$PREFIX" = "/opt/homebrew" ]; then
    zprofile="$(dscl . -read "/Users/$consoleuser" NFSHomeDirectory | awk '{print $2}')/.zprofile"
    if ! grep -qs 'brew shellenv' "$zprofile"; then
        echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> "$zprofile"
        chown "$consoleuser" "$zprofile"
        logme "Added brew shellenv to $zprofile"
    fi
fi

logme "Running brew doctor"
as_user "$BREW" doctor >> "$LOG" 2>&1

logme "=== Homebrew Installation Complete ==="
exit 0
