#!/usr/bin/env bash
# Signs an app that was built without signing, so that it carries its entitlements. The export step
# reads them from here when it signs again with Apple's distribution certificate.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 path/to/App.app TEAM_ID" >&2
  exit 2
fi
app="$1"
team="$2"
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"

sign() {
  local bundle="$1" source="$2" id expanded
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Info.plist")"
  expanded="$work/$id.entitlements"
  sed -e "s/\$(AppIdentifierPrefix)/$team./g" \
      -e "s/\$(TeamIdentifierPrefix)/$team./g" \
      -e "s/\$(CFBundleIdentifier)/$id/g" "$source" > "$expanded"
  if grep -qF '$(' "$expanded"; then
    echo "Unknown variable in $source" >&2
    exit 1
  fi
  /usr/libexec/PlistBuddy -c "Add :application-identifier string $team.$id" "$expanded"
  /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $team" "$expanded"
  codesign --force --sign - --entitlements "$expanded" --generate-entitlement-der "$bundle"
}

# Inner code is signed before the code that contains it.
if [[ -d "$app/Frameworks" ]]; then
  find "$app/Frameworks" -mindepth 1 -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) \
    -exec codesign --force --sign - {} \;
fi
sign "$app/PlugIns/PassGenCredentialProvider.appex" "$root/ios/App/PassGenCredentialProvider/PassGenCredentialProvider.entitlements"
sign "$app" "$root/ios/App/App/App.entitlements"
codesign --verify --strict --deep "$app"
