#!/bin/sh
# Builds "Simple Disk Usage.app" and its installer in macos/build. Needs only Apple's command line tools: xcode-select --install
set -e
cd "$(dirname "$0")"
app="build/root/Simple Disk Usage.app"
program="$app/Contents/MacOS/SimpleDiskUsage"
rm -rf build
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp AppIcon.icns ../logo.svg "$app/Contents/Resources/"
clang -fobjc-arc -O2 -Wall -Wno-multichar -arch arm64 -mmacosx-version-min=13.0 *.m -o "$program" \
    -framework AppKit -framework CoreServices -framework IOKit -framework UniformTypeIdentifiers -framework UserNotifications
# In /Applications the files belong to the administrator, so everyone must be allowed to read them.
chmod -R u=rwX,go=rX build/root
xattr -cr build/root
# "-" signs for local use. With an Apple Developer ID: SIGN="Developer ID Application: ..." sh build.sh
codesign --force --options runtime --sign "${SIGN:--}" "$app"
"$program" --selftest > build/selftest.txt 2>&1 || { cat build/selftest.txt; exit 1; }
"$program" --dump > build/readings.txt 2>&1
cat build/selftest.txt build/readings.txt

version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
pkgbuild --analyze --root build/root build/component.plist
/usr/libexec/PlistBuddy -c 'Set :0:BundleIsRelocatable false' build/component.plist
chmod +x installer/scripts/*
pkgbuild --root build/root --component-plist build/component.plist --install-location /Applications --scripts installer/scripts \
    --identifier io.github.kubsonit.simple-disk-usage --version "$version" build/app.pkg
productbuild --distribution installer/distribution.xml --package-path build "build/SimpleDiskUsage-$version.pkg"
rm -rf build/root build/app.pkg build/component.plist # a second copy of the program would confuse macOS
echo "Ready: macos/build/SimpleDiskUsage-$version.pkg"
