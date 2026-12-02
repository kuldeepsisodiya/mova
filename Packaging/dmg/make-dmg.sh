#!/bin/zsh
# Builds Mova for Mac (Release) and packs it into build/Mova.dmg with a drag-to-Applications
# window. Needs Xcode and Google Chrome (to draw the background).
# Finder lays out the window, so the first run asks to let the terminal control Finder.
set -euo pipefail
HERE="${0:A:h}"
ROOT="${HERE:h:h}"
cd "$ROOT"

VOLUME="Mova"
WIDTH=660 HEIGHT=420          # the background picture, in points
TITLEBAR=28                   # Finder's window bounds include the title bar

if [[ "${1:-}" != "--no-build" ]]; then
  xcodebuild -project Mova.xcodeproj -scheme MovaMac -configuration Release -derivedDataPath build/mac build | grep -E "error:|BUILD"
fi
APP="build/mac/Build/Products/Release/Mova.app"
WORK="$ROOT/build/dmg"
rm -rf "$WORK"; mkdir -p "$WORK/source/.background"

# Background, sharp on Retina: a 1x and a 2x picture in one TIFF.
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
for scale in 1 2; do
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=$scale \
    --window-size=$WIDTH,$HEIGHT --screenshot="$WORK/bg@${scale}x.png" "file://$HERE/background.html" >/dev/null 2>&1
done
tiffutil -cathidpicheck "$WORK/bg@1x.png" "$WORK/bg@2x.png" -out "$WORK/source/.background/background.tiff" >/dev/null

ditto "$APP" "$WORK/source/Mova.app"
ln -s /Applications "$WORK/source/Applications"
cp "$APP/Contents/Resources/AppIcon.icns" "$WORK/source/.VolumeIcon.icns"

# A writable image Finder can see, so it can save the window layout into it.
for volume in /Volumes/$VOLUME*(N); do hdiutil detach "$volume" -force -quiet || true; done
hdiutil create -quiet -srcfolder "$WORK/source" -volname "$VOLUME" -fs HFS+ -format UDRW -size 60m "$WORK/rw.dmg"
MOUNT=$(hdiutil attach -readwrite -noverify -noautoopen "$WORK/rw.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}')
SetFile -a C "$MOUNT"                  # use .VolumeIcon.icns
SetFile -a E "$MOUNT/Mova.app"          # hide ".app"
SetFile -a V "$MOUNT/.background" "$MOUNT/.VolumeIcon.icns"
rm -f "$MOUNT/.DS_Store"

# Two passes: Finder only keeps the background picture when it's set after the window
# has been laid out and closed once.
osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$VOLUME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 160, $((200 + WIDTH)), $((160 + HEIGHT + TITLEBAR))}
    set options to the icon view options of container window
    set arrangement of options to not arranged
    set icon size of options to 112
    set text size of options to 13
    set shows item info of options to false
    set position of item "Mova.app" of container window to {180, 150}
    set position of item "Applications" of container window to {480, 150}
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT
osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$VOLUME"
    open
    set options to the icon view options of container window
    set background picture of options to file ".background:background.tiff"
    set icon size of options to 112
    set text size of options to 13
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT

# Finder writes .DS_Store a little later, and the file keeps its size when it changes, so wait
# until it really holds the icon size and the background.
saved=""
for _ in {1..30}; do
  saved=$(python3 "$HERE/layout.py" "$MOUNT/.DS_Store" 2>/dev/null || true)
  [[ "$saved" == "112 background" ]] && break
  sleep 1
done
[[ "$saved" == "112 background" ]] || { echo "Finder didn't save the window layout (got: $saved)"; exit 1; }

chmod -Rf go-w "$MOUNT" || true
sync
hdiutil detach "$MOUNT" -quiet || hdiutil detach "$MOUNT" -force -quiet
rm -f build/Mova.dmg
hdiutil convert "$WORK/rw.dmg" -quiet -format UDZO -imagekey zlib-level=9 -o build/Mova.dmg
rm -f "$WORK/rw.dmg"
echo "Made build/Mova.dmg ($(du -h build/Mova.dmg | cut -f1))"
