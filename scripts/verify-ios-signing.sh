#!/usr/bin/env bash
# Checks that the app and the AutoFill extension can share the vault and the Face ID item.
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 path/to/App.app" >&2
  exit 2
fi
work="$(mktemp -d)"

check() {
  local bundle="$1" plist="$work/entitlements.plist" group
  codesign -d --entitlements - --xml "$bundle" > "$plist" 2>/dev/null
  group="$(/usr/libexec/PlistBuddy -c 'Print :PassGenKeychainAccessGroup' "$bundle/Info.plist")"
  [[ "$group" =~ ^[A-Z0-9]{10}\.com\.mdeploy\.passgen$ ]] || { echo "Wrong keychain group in $bundle: $group" >&2; exit 1; }
  require "$bundle" "$plist" keychain-access-groups "$group"
  require "$bundle" "$plist" com.apple.security.application-groups group.com.mdeploy.passgen
  require "$bundle" "$plist" com.apple.developer.authentication-services.autofill-credential-provider true
}

require() {
  local bundle="$1" plist="$2" key="$3" value="$4"
  if ! /usr/libexec/PlistBuddy -c "Print :$key" "$plist" | sed 's/^ *//' | grep -qxF "$value"; then
    echo "Missing $key = $value in $bundle" >&2
    exit 1
  fi
}

check "$1"
check "$1/PlugIns/PassGenCredentialProvider.appex"
echo "Signing verified."
