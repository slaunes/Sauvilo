#!/bin/bash
set -euo pipefail

package_dir="$(cd "$(dirname "$0")/.." && pwd)"
app_path="${1:-$package_dir/.build/Sauvilo.app}"
signing_identity="${SAUVILO_SIGNING_IDENTITY:--}"
cd "$package_dir"

if [[ "$app_path" != /* ]]; then
    app_path="$package_dir/$app_path"
fi
if [[ -e "$app_path" ]]; then
    echo "Choose an output path that does not exist: $app_path" >&2
    exit 1
fi

build_args=(-c release)
if [[ "${SAUVILO_NATIVE_ONLY:-0}" != 1 ]]; then
    build_args+=(--arch arm64 --arch x86_64)
fi

export MACOSX_DEPLOYMENT_TARGET=15.0
swift build "${build_args[@]}"
bin_dir="$(swift build "${build_args[@]}" --show-bin-path)"
mkdir -p "$(dirname "$app_path")"
scratch="$(mktemp -d "$package_dir/.build/sauvilo-package.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
bundle="$scratch/Sauvilo.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$bin_dir/Sauvilo" "$bundle/Contents/MacOS/Sauvilo"
install -m 644 Packaging/Info.plist "$bundle/Contents/Info.plist"
cp -R Packaging/en.lproj Packaging/fr.lproj "$bundle/Contents/Resources/"
swift Packaging/MakeIcon.swift "$scratch/AppIcon.iconset"
iconutil -c icns "$scratch/AppIcon.iconset" -o "$bundle/Contents/Resources/AppIcon.icns"

if [[ "$signing_identity" == "-" ]]; then
    codesign --force --sign - --entitlements Packaging/Entitlements.plist "$bundle"
else
    codesign --force --options runtime --timestamp --sign "$signing_identity" \
        --entitlements Packaging/Entitlements.plist "$bundle"
fi
codesign --verify --strict --verbose=2 "$bundle"
mv "$bundle" "$app_path"
printf '%s\n' "$app_path"
