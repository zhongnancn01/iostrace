#!/usr/bin/env bash
# Generate the iOS Flutter host for the unchanged Flutter UI and build an
# unsigned Runner.app. Usage: build_flutter_ios.sh <upstream-dir> <build-number>
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
src="$(cd "${1:?upstream dir}" && pwd)"
build_number="${2:-1}"
# shellcheck disable=SC1091
eval "$(sed 's/#.*//' "$here/upstream.env")"
app="$src/apps/usque_gui"
cd "$app"
if [[ ! -d ios ]]; then
  flutter create --platforms=ios --org io.github.georgexie2333 --project-name usque .
fi
# Our iOS host overlay (Swift sources, plists) wins over generated files.
if [[ -d "$here/ios" ]]; then cp -R "$here/ios/." ios/; fi
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Usque" ios/Runner/Info.plist || true
sed -i '' "s/IPHONEOS_DEPLOYMENT_TARGET = [0-9.]*;/IPHONEOS_DEPLOYMENT_TARGET = $IOS_DEPLOYMENT_TARGET;/g" ios/Runner.xcodeproj/project.pbxproj
flutter pub get
flutter build ios --release --no-codesign --build-number "$build_number"
ls -la build/ios/iphoneos
