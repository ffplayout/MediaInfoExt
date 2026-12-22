#!/bin/bash
set -euo pipefail

signed=true
case "${1:-}" in
    "") ;;
    --unsigned) signed=false ;;
    *) echo "Usage: bash Scripts/package-macos.sh [--unsigned]" >&2; exit 2 ;;
esac
if (( $# > 1 )); then
    echo "Usage: bash Scripts/package-macos.sh [--unsigned]" >&2
    exit 2
fi

cd "$(dirname "$0")/.."
project_dir="$PWD"
version=$(awk '$1 == "MARKETING_VERSION" && $2 == "=" { print $3 }' Config/Build.xcconfig)
if [[ "${GITHUB_EVENT_NAME:-}" == push &&
      "${GITHUB_REF_NAME:-}" != "v$version" && "${GITHUB_REF_NAME:-}" != "v$version-"* ]]; then
    echo "error: The Git tag must match MARKETING_VERSION ($version)." >&2
    exit 1
fi

if [[ "$signed" == true ]]; then
    for setting in APPLE_CERTIFICATE APPLE_CERTIFICATE_PASSWORD APPLE_SIGNING_IDENTITY \
        APPLE_INSTALLER_CERTIFICATE APPLE_API_KEY_ID APPLE_API_PRIVATE_KEY APPLE_ISSUER_ID APPLE_TEAM_ID; do
        if [[ -z "${!setting:-}" ]]; then
            echo "error: Missing signing setting $setting." >&2
            exit 1
        fi
    done
    if [[ ! "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
        echo "error: APPLE_TEAM_ID must be a 10-character Apple Developer Team ID." >&2
        exit 1
    fi
fi

work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/mediainfoext-pkg.XXXXXX")
keychain="$work/signing.keychain-db"
keychain_search=()
restore_keychain_search=false

finish_build() {
    local result=$1
    if "$restore_keychain_search"; then
        security list-keychains -d user -s ${keychain_search[@]+"${keychain_search[@]}"} || result=1
    fi
    if [[ -e "$keychain" ]]; then
        security delete-keychain "$keychain" || result=1
    fi
    rm -rf -- "$work" || result=1
    exit "$result"
}
trap 'finish_build "$?"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
umask 022

arch=$(uname -m)
app_group=""
suffix="-unsigned"
if [[ "$signed" == true ]]; then
    app_group="$APPLE_TEAM_ID.dev.mediainfoext"
    suffix=""
fi

# Build locally signed code first. The distribution signatures are applied to a staged copy.
brew_prefix="${MEDIAINFO_HOMEBREW_PREFIX:-$(brew --prefix)}"
xcodebuild -project MediaInfoExt.xcodeproj -scheme MediaInfoExt -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$project_dir/build" \
    ARCHS="$arch" ONLY_ACTIVE_ARCH=NO MEDIAINFO_HOMEBREW_PREFIX="$brew_prefix" \
    CODE_SIGN_IDENTITY=- MEDIAINFO_SIGNING_MODE=Local MEDIAINFO_APP_GROUP="$app_group" build

root="$work/payload"
mkdir -p "$root"
app="$root/MediaInfoExt.app"
ditto build/Build/Products/Release/MediaInfoExt.app "$app"
extension="$app/Contents/PlugIns/MediaInfoFinder.appex"
mkdir -p "$work/components"

import_identity() {
    local certificate="$work/$1.p12"
    (umask 077; base64 --decode <<< "$2" > "$certificate")
    security import "$certificate" -f pkcs12 -P "$3" -k "$keychain" \
        -T /usr/bin/productsign -T /usr/bin/codesign -T /usr/bin/security >/dev/null
    rm -f -- "$certificate"
}

if [[ "$signed" == true ]]; then
    keychain_password=$(openssl rand -hex 32)
    [[ "${GITHUB_ACTIONS:-}" != true ]] || echo "::add-mask::$keychain_password"

    while IFS= read -r entry; do
        if [[ "$entry" =~ ^[[:space:]]*\"(.*)\"[[:space:]]*$ ]]; then
            keychain_search+=("${BASH_REMATCH[1]}")
        fi
    done <<< "$(security list-keychains -d user)"

    security create-keychain -p "$keychain_password" "$keychain"
    security unlock-keychain -p "$keychain_password" "$keychain"
    security set-keychain-settings -lut 3600 "$keychain"
    restore_keychain_search=true
    security list-keychains -d user -s "$keychain" ${keychain_search[@]+"${keychain_search[@]}"}

    import_identity application "$APPLE_CERTIFICATE" "$APPLE_CERTIFICATE_PASSWORD"
    import_identity installer "$APPLE_INSTALLER_CERTIFICATE" "${APPLE_INSTALLER_CERTIFICATE_PASSWORD:-$APPLE_CERTIFICATE_PASSWORD}"
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" >/dev/null
    installer_identity=$(security find-identity -v "$keychain" |
        awk -v team="$APPLE_TEAM_ID" '/"Developer ID Installer:/ && index($0, "(" team ")") {print $2; exit}')
    if [[ -z "$installer_identity" ]]; then
        echo "error: No Developer ID Installer identity for the configured team." >&2
        exit 1
    fi

    /usr/bin/python3 - "$work" "$app_group" <<'PY'
import plistlib
import sys
from pathlib import Path

directory = Path(sys.argv[1])
for target in ("App", "FinderExtension"):
    with Path("Config", f"{target}-Team.entitlements").open("rb") as file:
        entitlements = plistlib.load(file)
    entitlements["com.apple.security.application-groups"] = [sys.argv[2]]
    with (directory / f"{target}.entitlements").open("wb") as file:
        plistlib.dump(entitlements, file)
PY

    signing=(--force --options runtime --timestamp --keychain "$keychain" --sign "$APPLE_SIGNING_IDENTITY")
    for library in "$app"/Contents/Frameworks/*.dylib; do
        codesign "${signing[@]}" "$library"
    done
    codesign "${signing[@]}" --entitlements "$work/FinderExtension.entitlements" "$extension"
    codesign "${signing[@]}" --entitlements "$work/App.entitlements" "$app"
    identity=$(codesign --display --verbose=4 "$app" 2>&1)
    if ! grep -Fxq "TeamIdentifier=$APPLE_TEAM_ID" <<< "$identity" ||
       ! grep -q '^Authority=Developer ID Application:' <<< "$identity"; then
        echo "error: The app must be signed with a Developer ID Application identity for the configured team." >&2
        exit 1
    fi
fi

codesign --verify --deep --strict "$app"
minimum_os=$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")

# Keep the install location fixed even when another copy of the app is registered with Finder.
pkgbuild --analyze --root "$root" "$work/components.plist"
/usr/bin/python3 - "$work" "$arch" "$minimum_os" <<'PY'
import plistlib
import sys
from pathlib import Path

directory = Path(sys.argv[1])
components_path = directory / "components.plist"
with components_path.open("rb") as file:
    components = plistlib.load(file)
for bundle in components:
    bundle["BundleIsRelocatable"] = False
with components_path.open("wb") as file:
    plistlib.dump(components, file)
with (directory / "requirements.plist").open("wb") as file:
    plistlib.dump({"arch": [sys.argv[2]], "os": [sys.argv[3]]}, file)
PY
component="$work/components/MediaInfoExt.pkg"
pkgbuild --root "$root" --component-plist "$work/components.plist" \
    --identifier dev.mediainfoext.pkg --version "$version" --install-location /Applications "$component"
productbuild --synthesize --product "$work/requirements.plist" --package "$component" "$work/distribution.xml"
package="$work/MediaInfoExt-$version-$arch$suffix.pkg"
productbuild --distribution "$work/distribution.xml" --package-path "$work/components" "$package"

# Inspect the actual installer payload without installing it on the build machine.
pkgutil --expand-full "$package" "$work/expanded"
installed_app="$work/expanded/MediaInfoExt.pkg/Payload/MediaInfoExt.app"
test -d "$installed_app/Contents/PlugIns/MediaInfoFinder.appex"
test -f "$installed_app/Contents/Frameworks/libmediainfo.0.dylib"
test -f "$installed_app/Contents/Frameworks/libzen.0.dylib"
notices="$installed_app/Contents/Resources/Licenses"
for notice in MediaInfoExt libmediainfo libmediainfo-third-party libzen; do
    cmp "$app/Contents/Resources/Licenses/$notice.txt" "$notices/$notice.txt"
done
if [[ -f "$app/Contents/Frameworks/libbrotlidec.1.dylib" ]]; then
    test -f "$installed_app/Contents/Frameworks/libbrotlidec.1.dylib"
    test -f "$installed_app/Contents/Frameworks/libbrotlicommon.1.dylib"
    cmp "$app/Contents/Resources/Licenses/brotli.txt" "$notices/brotli.txt"
fi
codesign --verify --deep --strict "$installed_app"
frameworks="$installed_app/Contents/Frameworks"
xcrun swiftc -module-cache-path "$work/swift-cache" \
    -import-objc-header Shared/MediaInfoBridge.h -Xcc "-I$brew_prefix/opt/libmediainfo/include" \
    -L"$frameworks" -lmediainfo.0 -Xlinker -rpath -Xlinker "$frameworks" \
    Shared/MediaReader.swift Shared/MenuSettings.swift Scripts/verify-runtime.swift \
    -o "$work/verify-runtime"
"$work/verify-runtime" "$frameworks/libmediainfo.0.dylib" "$work/Test – Audio.wav"

if [[ "$signed" == true ]]; then
    signed_package="$work/signed.pkg"
    productsign --keychain "$keychain" --timestamp --sign "$installer_identity" "$package" "$signed_package"
    mv "$signed_package" "$package"
    pkgutil --check-signature "$package"

    key="$work/AuthKey.p8"
    case "$APPLE_API_PRIVATE_KEY" in
        *'-----BEGIN PRIVATE KEY-----'*) (umask 077; printf '%s\n' "$APPLE_API_PRIVATE_KEY" > "$key") ;;
        *) (umask 077; printf '%s' "$APPLE_API_PRIVATE_KEY" | base64 --decode > "$key") ;;
    esac
    auth=(--key "$key" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_ISSUER_ID")
    report="$work/notarization.json"
    submit_status=0
    xcrun notarytool submit "$package" "${auth[@]}" --wait --timeout 45m --output-format json > "$report" || submit_status=$?
    status=$(plutil -extract status raw "$report" 2>/dev/null || true)
    if [[ "$submit_status" != 0 || "$status" != Accepted ]]; then
        submission=$(plutil -extract id raw "$report" 2>/dev/null || true)
        echo "error: Notarization failed (${status:-no status})." >&2
        if [[ -n "$submission" ]]; then
            xcrun notarytool log "$submission" "${auth[@]}" || true
        fi
        exit 1
    fi
    xcrun stapler staple "$package"
    xcrun stapler validate "$package"
    spctl --assess --type install --verbose "$package"
fi

mkdir -p build/installer
output="build/installer/${package##*/}"
mv "$package" "$output"
printf 'Created %s\n' "$output"
