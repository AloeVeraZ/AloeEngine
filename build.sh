#!/bin/zsh
# Builds Aloe Engine.app into ~/Applications: the library (AloeEngine.swift) with the wallpaper
# helper inside it (Helper.swift, Contents/Library/LoginItems), both drawing the eye natively
# (Eye.swift, EyeShaders.swift: Metal, no web page), then restarts the wallpaper in the
# background. It never opens the library or brings anything to the front.
#
#   ./build.sh           build, install to ~/Applications and restart the wallpaper
#   ./build.sh release   build a universal (Apple Silicon + Intel) app into dist/ and wrap it
#                        in dist/AloeEngine-<version>-macOS.dmg; touches nothing installed
set -e
here=${0:A:h}
version=1.0.0
release=0
[[ "$1" == release ]] && release=1
if (( release )); then
    app="$here/dist/Aloe Engine.app"
else
    app="$HOME/Applications/Aloe Engine.app"
fi
helper="$app/Contents/Library/LoginItems/Aloe Engine Wallpaper.app"
paper="$app/Contents/Resources/Wallpapers/aloe-eye"
work=$(mktemp -d)

# Only the wallpaper is restarted; the library, if you have it open, is left alone (it picks
# up the new build next time you open it).
# Started at login it runs under launchd, under its bundle's name: stopped by its path.
if (( ! release )); then
    pkill -f "Aloe Engine Wallpaper.app/Contents/MacOS/" 2>/dev/null || true
    # The bundle is replaced, so an open library is asked to quit (politely, without coming forward).
    pgrep -x AloeEngine >/dev/null && osascript -e 'tell application id "io.github.aloeveraz.engine" to quit' 2>/dev/null || true
fi
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$helper/Contents/MacOS" "$paper"

# For a release, each is built for both kinds of Mac and joined into one binary.
compile() { # output, then swiftc's other arguments
    local out=$1; shift
    if (( release )); then
        for arch in arm64 x86_64; do
            xcrun swiftc -O -parse-as-library -target $arch-apple-macos14 -o "$work/$arch" "$@"
        done
        lipo -create "$work/arm64" "$work/x86_64" -output "$out"
    else
        xcrun swiftc -O -parse-as-library -o "$out" "$@"
    fi
}

# The helper links nothing it does not use: no SwiftUI, no WebKit. Both optimised for size.
compile "$helper/Contents/MacOS/AloeEngineWallpaper" \
    "$here/Shared.swift" "$here/EyeShaders.swift" "$here/Eye.swift" "$here/Surfaces.swift" "$here/Helper.swift" \
    -framework Cocoa -framework Metal -framework AVFoundation -framework QuartzCore -framework CoreText -framework IOKit
compile "$app/Contents/MacOS/AloeEngine" \
    "$here/Shared.swift" "$here/EyeShaders.swift" "$here/Eye.swift" "$here/Surfaces.swift" "$here/AloeEngine.swift" \
    -framework Cocoa -framework SwiftUI -framework AVFoundation -framework UniformTypeIdentifiers -framework Metal -framework QuartzCore -framework CoreText -framework ServiceManagement

cat > "$paper/wallpaper.json" <<JSON
{
  "id": "aloe-eye",
  "title": "Aloe Eye",
  "author": "Aloe",
  "description": "The High FX eye from aloeveraz.github.io, drawn in characters. It sleeps as a thin slit of light until you click the desktop, then builds itself from the bones out, wakes and looks about, and shuts again when nobody has clicked for a while.",
  "entry": "native"
}
JSON

# The preview and the icon, from the eye's recording (art/eye.mov, made by RecordEye).
if [[ -f "$here/art/eye.mov" && ! -f "$here/art/icon-1024.png" ]]; then
    xcrun swiftc -O -o "$work/MakeArt" "$here/art/MakeArt.swift" 2>/dev/null
    "$work/MakeArt" "$here/art/eye.mov" 22 "$here/art" 24
fi
cp "$here/art/preview.png" "$paper/preview.png"
# The guide to making your own, opened from the library's Add menu.
cp "$here/WALLPAPERS.md" "$app/Contents/Resources/WALLPAPERS.md"
iconset="$work/AppIcon.iconset"
mkdir -p "$iconset"
for s in 16 32 128 256 512; do
    sips -z $s $s "$here/art/icon-1024.png" --out "$iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$here/art/icon-1024.png" --out "$iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
mkdir -p "$helper/Contents/Resources"
cp "$app/Contents/Resources/AppIcon.icns" "$helper/Contents/Resources/AppIcon.icns"

plist() { # id name executable ui-element
cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>$1</string>
    <key>CFBundleName</key><string>$2</string>
    <key>CFBundleDisplayName</key><string>$2</string>
    <key>CFBundleExecutable</key><string>$3</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.entertainment</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSUIElement</key><$4/>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSSupportsSuddenTermination</key><true/>
</dict></plist>
PLIST
}
plist io.github.aloeveraz.engine.wallpaper "Aloe Engine Wallpaper" AloeEngineWallpaper true > "$helper/Contents/Info.plist"
plist io.github.aloeveraz.engine "Aloe Engine" AloeEngine false > "$app/Contents/Info.plist"

codesign --force -s - "$helper" >/dev/null
codesign --force -s - "$app" >/dev/null
rm -rf "$work"

if (( release )); then
    # The disk image: the app beside a shortcut to Applications, to drag it onto.
    dmg="$here/dist/AloeEngine-$version-macOS.dmg"
    stage=$(mktemp -d)
    cp -R "$app" "$stage/"
    ln -s /Applications "$stage/Applications"
    rm -f "$dmg"
    hdiutil create -quiet -volname "Aloe Engine" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$dmg"
    rm -rf "$stage"
    echo "Built $dmg"
    exit 0
fi
# The wallpaper starts at login (unless turned off in the library's Settings). macOS ties the
# login item to this build's signature, so it is registered afresh, and given a moment to take
# it in before launchd starts the new one, in the background; once more if it did not take.
job="gui/$(id -u)/io.github.aloeveraz.engine.wallpaper"
for attempt in 1 2; do
    "$app/Contents/MacOS/AloeEngine" --login || true
    sleep 3
    launchctl kickstart -k "$job" 2>/dev/null || open -g "$helper"
    sleep 3
    launchctl list | awk '/aloeveraz.engine.wallpaper/{print $1}' | grep -q '^[0-9]' && break
done
echo "Built; wallpaper restarted: $app"
