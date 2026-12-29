#!/bin/bash
set -euo pipefail
umask 077

tag="${1:-}"
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf 'Usage: %s vMAJOR.MINOR.PATCH [source-directory]\n' "$0" >&2
  exit 2
fi
for name in MACOS_CERTIFICATE_P12_BASE64 MACOS_CERTIFICATE_PASSWORD APPLE_ID APPLE_TEAM_ID APPLE_APP_SPECIFIC_PASSWORD; do
  if [[ -z "${!name:-}" ]]; then
    printf 'Missing release secret %s. See the signing setup in the README.\n' "$name" >&2
    exit 1
  fi
done
if [[ ! "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
  printf 'APPLE_TEAM_ID must be a 10-character Apple Developer Team ID.\n' >&2
  exit 1
fi

repo="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="${2:-$repo}"
work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/runner-desk-release.XXXXXXXX")"
keychain="$work/signing.keychain-db"
cleanup() {
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

xcodebuild -project "$source_dir/RunnerDesk.xcodeproj" -scheme RunnerDesk -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$work/DerivedData" \
  ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build

app="$work/DerivedData/Build/Products/Release/RunnerDesk.app"
built_version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
if [[ "$built_version" != "${tag#v}" ]]; then
  printf 'Xcode version %s does not match tag %s.\n' "$built_version" "$tag" >&2
  exit 1
fi
architectures=" $(lipo -archs "$app/Contents/MacOS/RunnerDesk") "
if [[ "$architectures" != *" arm64 "* || "$architectures" != *" x86_64 "* ]]; then
  printf 'Expected arm64 and x86_64 in the release build. Found:%s\n' "$architectures" >&2
  exit 1
fi

keychain_password="$(openssl rand -hex 24)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 7200 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"

printf '%s' "$MACOS_CERTIFICATE_P12_BASE64" | base64 -D > "$work/developer-id.p12"
security import "$work/developer-id.p12" -k "$keychain" -P "$MACOS_CERTIFICATE_PASSWORD" \
  -T /usr/bin/codesign >/dev/null
rm -f "$work/developer-id.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" >/dev/null

# codesign uses the user search list for Security framework lookups on CI.
# Deleting the temporary keychain removes it from the search list at exit.
user_keychains="$(security list-keychains -d user)"
search_list=("$keychain")
while IFS= read -r entry; do
  if [[ "$entry" =~ \"(.*)\" ]]; then
    existing_keychain="${BASH_REMATCH[1]}"
    if [[ "$existing_keychain" != "$keychain" ]]; then
      search_list+=("$existing_keychain")
    fi
  fi
done <<< "$user_keychains"
security list-keychains -d user -s "${search_list[@]}"

identity="$(security find-identity -v -p codesigning "$keychain" |
  awk -v team="($APPLE_TEAM_ID)" '/Developer ID Application:/ && index($0, team) { print $2 }')"
if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
  printf 'Expected one valid Developer ID Application identity for the configured Apple Developer team.\n' >&2
  exit 1
fi
printf 'Signing the macOS app with Developer ID.\n'
codesign --force --keychain "$keychain" --sign "$identity" --options runtime --timestamp "$app"
codesign --verify --strict --deep "$app"

archive=RunnerDesk-macos-universal.zip
ditto -c -k --keepParent "$app" "$work/$archive"
printf 'Submitting the signed app to Apple for notarization.\n'
xcrun notarytool submit "$work/$archive" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
  --password "$APPLE_APP_SPECIFIC_PASSWORD" --wait --timeout 40m --output-format json > "$work/notarization.json"
if [[ "$(plutil -extract status raw -o - "$work/notarization.json")" != "Accepted" ]]; then
  printf 'Apple did not accept notarization. Submission ID: %s\n' \
    "$(plutil -extract id raw -o - "$work/notarization.json")" >&2
  exit 1
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --strict --deep "$app"

mkdir -p "$repo/dist"
ditto -c -k --keepParent "$app" "$work/notarized-$archive"
mv -f "$work/notarized-$archive" "$repo/dist/$archive"
(cd "$repo/dist" && shasum -a 256 "$archive" > "$archive.sha256")
