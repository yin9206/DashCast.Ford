#!/bin/bash
# Build unsigned IPA for physical iOS devices: no code signing, but with the
# intentionally bundled MFi identity from App/Identity included as a resource.
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"

# Reject .local/Identity credentials so local keys never leak into a public IPA;
# the release identity comes only from the bundled App/Identity folder.
mkdir -p .local/Identity build
if [[ -n "$(find .local/Identity -mindepth 1 -print -quit)" ]]; then
  echo "Unsigned public builds require an empty .local/Identity directory." >&2
  exit 1
fi
if [[ -e build/Payload || -e build/Unsigned.xcresult ]]; then
  echo "Use a clean build directory (Payload or Unsigned.xcresult already exists)." >&2
  exit 1
fi

xcodebuild -project TDSCarKit.xcodeproj -scheme TDSCarKit \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$project_root/build/DerivedData" \
  -resultBundlePath "$project_root/build/Unsigned.xcresult" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
  CODE_SIGN_ENTITLEMENTS= DEVELOPMENT_TEAM= TDS_WIFI_NAME_DETECTION=NO \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build 2>&1 | tee build/xcodebuild.log

app_path="$project_root/build/DerivedData/Build/Products/Release-iphoneos/TDSCarKit.app"
test -d "$app_path"
plutil -lint "$app_path/Info.plist"
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app_path/Info.plist")
lipo "$app_path/$executable" -verify_arch arm64
file "$app_path/$executable" | tee build/binary.txt
xcrun vtool -show-build "$app_path/$executable" | tee -a build/binary.txt
if codesign -d "$app_path" >/dev/null 2>&1; then
  echo "Expected an unsigned application." >&2
  exit 1
fi

mkdir build/Payload
ditto "$app_path" build/Payload/TDSCarKit.app
python3 - <<'PY'
from pathlib import Path
import plistlib

app = Path('build/Payload/TDSCarKit.app')
extension = app / 'PlugIns/TDSCarKitActivity.appex'
if not extension.is_dir():
    raise SystemExit('Live Activity extension is missing from the application')
app_info = plistlib.loads((app / 'Info.plist').read_bytes())
ext_info = plistlib.loads((extension / 'Info.plist').read_bytes())
if ext_info['CFBundleVersion'] != app_info['CFBundleVersion']:
    raise SystemExit('Live Activity extension version must match the application')
if ext_info['CFBundleIdentifier'] != app_info['CFBundleIdentifier'] + '.Activity':
    raise SystemExit('Unexpected Live Activity extension bundle identifier')
identity = app / 'Identity'
bundled = {'certificate.p7b', 'leaf.cer', 'private.x963'}
if not identity.is_dir() or {p.name for p in identity.iterdir()} != bundled:
    raise SystemExit('Bundled MFi identity (certificate.p7b, leaf.cer, private.x963) must be included in the app')
for path in app.rglob('*'):
    # Allow only the three intentionally bundled identity files, no other credential material.
    if path.parent == identity and path.name in bundled:
        continue
    if path.name in {'embedded.mobileprovision', '_CodeSignature'} or path.suffix.lower() in {
        '.p12', '.p8', '.p7b', '.cer', '.pem', '.key', '.x963', '.mobileprovision'
    }:
        raise SystemExit(f'Unexpected signing or authentication material: {path}')
PY
(cd build && /usr/bin/zip -qry DashCast-Haojue.ipa Payload)
unzip -t build/DashCast-Haojue.ipa
(cd build && shasum -a 256 DashCast-Haojue.ipa > DashCast-Haojue.ipa.sha256)
echo 'Built build/DashCast-Haojue.ipa (requires local re-signing before installation).'
