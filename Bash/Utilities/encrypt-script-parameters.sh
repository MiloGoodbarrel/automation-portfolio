#!/bin/bash

################################################
# Author: Luis Ramirez                         #
# Created: 7-22-2019                           #
# Updated: 12-4-2026                           #
################################################
#
# NAME
#   encrypt-script-parameters.sh
#
# DESCRIPTION
#   Obfuscates Jamf Pro script parameters with OpenSSL so secrets are not stored in
#   clear text in the JSS policy. Provides functions to generate and decrypt strings.
#
# USAGE
#   Generate (run locally, never in a deployed script):
#     ./encrypt-script-parameters.sh              # prompts for the secret (hidden input)
#   Decrypt (copy DecryptString into the deployed script):
#     DecryptString "EncryptedValue" "Salt" "Passphrase"
#
# SECURITY NOTES
#   - This is OBFUSCATION, not strong protection: the salt and passphrase live in the
#     deployed script, so anyone who can read the script and the policy can decrypt.
#     Prefer a secrets manager or Jamf's built-in credential features where possible.
#   - Never put real secrets on the command line or in this file (shell history, ps,
#     and git all retain them). Input is read with a hidden prompt instead.
#   - "-md sha256" is set explicitly so LibreSSL (macOS) and OpenSSL derive the same
#     key; both functions must use the same digest.
#

# Run locally only - DO NOT include in deployed scripts
GenerateEncryptedString() {
    local STRING="${1}"
    local SALT K ENCRYPTED
    SALT=$(openssl rand -hex 8)
    K=$(openssl rand -hex 12)
    ENCRYPTED=$(printf '%s' "${STRING}" | openssl enc -aes256 -md sha256 -a -A -S "${SALT}" -k "${K}")
    echo "Encrypted String: ${ENCRYPTED}"
    echo "Salt: ${SALT} | Passphrase: ${K}"
}

# Include in the deployed script to decrypt the value passed by the JSS
DecryptString() {
    # Usage: DecryptString "Encrypted String" "Salt" "Passphrase"
    printf '%s\n' "${1}" | /usr/bin/openssl enc -aes256 -md sha256 -d -a -A -S "${2}" -k "${3}"
}

# When executed directly (not sourced), prompt for the value to encrypt
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    read -r -s -p "Value to encrypt: " secret_value
    echo
    if [ -z "$secret_value" ]; then
        echo "Nothing entered - exiting"
        exit 1
    fi
    GenerateEncryptedString "$secret_value"
    unset secret_value
fi
