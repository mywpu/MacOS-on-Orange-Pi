#!/usr/bin/env bash
# Configures a prepared macOS 27.2.1 (26B131) iDroid rootfs for Orange Pi 4 Pro (Allwinner A733):
#   1. Enables AutoLogin for user 'darwin' (password: 'darwin')
#   2. Disables leaking QuickLook daemons & crash-looping audiomxd
#   3. Enables Reduce Transparency + Reduce Motion (faster on llvmpipe / PowerVR)
#   4. Fixes Apple's built-in TahoeLight.heic wallpaper via native macOS /usr/bin/sips
#
# Usage:
#   sudo ./configure-macos-root.sh /opt/idroid/root
set -euo pipefail

ROOT="${1:-/opt/idroid/root}"
if [ ! -d "$ROOT/System" ]; then
  echo "ERROR: macOS rootfs not found at $ROOT" >&2
  exit 1
fi

echo "=== [1/4] Configuring AutoLogin for user 'darwin' ==="
python3 - "$ROOT" << 'PYEOF'
import plistlib, os, sys
root = sys.argv[1]

# Apple standard XOR key for /etc/kcpassword ("darwin")
key = [0x7D, 0x89, 0x52, 0x23, 0xD2, 0xBC, 0xDD, 0xEA, 0xA3, 0xB9, 0x1F]
pw = b"darwin"
buf = bytearray(pw + b"\x00" * (12 - len(pw)))
for i in range(len(buf)):
    buf[i] ^= key[i % len(key)]
kc = os.path.join(root, "private/etc/kcpassword")
with open(kc, "wb") as f:
    f.write(buf)
os.chmod(kc, 0o600)

lw = os.path.join(root, "Library/Preferences/com.apple.loginwindow.plist")
os.makedirs(os.path.dirname(lw), exist_ok=True)
d = plistlib.load(open(lw, "rb")) if os.path.exists(lw) else {}
d["autoLoginUser"] = "darwin"
with open(lw, "wb") as f:
    plistlib.dump(d, f, fmt=plistlib.FMT_BINARY)
os.chmod(lw, 0o644)
print("AutoLogin enabled for 'darwin'")
PYEOF

echo "=== [2/4] Disabling leaking QuickLook & crash-looping audiomxd daemons ==="
for rel in \
  "System/Library/Frameworks/QuickLookThumbnailing.framework/Support/com.apple.quicklook.ThumbnailsAgent" \
  "System/Library/Frameworks/QuickLookUI.framework/Versions/A/XPCServices/QuickLookUIService.xpc/Contents/MacOS/QuickLookUIService" \
  "System/Library/Frameworks/QuickLook.framework/Versions/A/Resources/quicklookd.app/Contents/MacOS/quicklookd" \
  "System/Library/PrivateFrameworks/DoNotDisturbServer.framework/Support/donotdisturbd" \
  "System/Library/Frameworks/FileProvider.framework/Support/fileproviderd" \
  "System/Library/PrivateFrameworks/MediaRemote.framework/Support/mediaremoted" \
  "System/Library/PrivateFrameworks/CalendarDaemon.framework/Support/calaccessd" \
  "System/Library/CoreServices/WiFiAgent.app/Contents/MacOS/WiFiAgent" \
  "usr/libexec/duetexpertd" \
  "usr/libexec/studentd" \
  "usr/libexec/wifip2pd" \
  "usr/libexec/audiomxd"
do
  if [ -f "$ROOT/$rel" ]; then
    chmod 000 "$ROOT/$rel"
    echo "  Disabled /$rel"
  fi
done

echo "=== [3/4] Enabling Reduce Transparency + Reduce Motion ==="
python3 - "$ROOT" << 'PYEOF'
import plistlib, os, sys
root = sys.argv[1]
for rel in [
    "Users/darwin/Library/Preferences/com.apple.universalaccess.plist",
    "Library/Preferences/com.apple.universalaccess.plist",
]:
    p = os.path.join(root, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    d = plistlib.load(open(p, "rb")) if os.path.exists(p) else {}
    d["reduceTransparency"] = True
    d["reduceMotion"] = True
    with open(p, "wb") as f:
        plistlib.dump(d, f, fmt=plistlib.FMT_BINARY)
    os.chmod(p, 0o644)

dock = os.path.join(root, "Users/darwin/Library/Preferences/com.apple.dock.plist")
dd = plistlib.load(open(dock, "rb")) if os.path.exists(dock) else {}
dd["launchanim"] = False
dd["mineffect"] = "scale"
with open(dock, "wb") as f:
    plistlib.dump(dd, f, fmt=plistlib.FMT_BINARY)
os.chmod(dock, 0o644)
print("Reduce Transparency, Reduce Motion, and fast Dock enabled")
PYEOF

echo "=== [4/4] Fixing Apple's built-in TahoeLight.heic wallpaper ==="
TAHOE_SRC="System/Library/ExtensionKit/Extensions/NeptuneOneWallpaper.appex/Contents/Resources/TahoeLight.heic"
if [ -f "$ROOT/$TAHOE_SRC" ] && [ -x /usr/local/bin/ikernel ]; then
  mkdir -p "$ROOT/System/Library/Wallpapers/.default"
  /usr/local/bin/ikernel --root "$ROOT" /usr/bin/sips -s format jpeg -Z 1280 \
    "/$TAHOE_SRC" --out /tmp/DefaultAerial.jpg
  rm -f "$ROOT/System/Library/Wallpapers/.default/DefaultAerial.heic"
  cp "$ROOT/private/tmp/DefaultAerial.jpg" "$ROOT/System/Library/Wallpapers/.default/DefaultAerial.heic"
  chmod 644 "$ROOT/System/Library/Wallpapers/.default/DefaultAerial.heic"
  rm -rf "$ROOT/Users/darwin/Library/Containers/com.apple.wallpaper.agent/Data/Library/Caches/"*
  echo "Installed native TahoeLight wallpaper at /System/Library/Wallpapers/.default/DefaultAerial.heic"
fi

echo "Done! Start macOS with: sudo /opt/idroid/start-macos.sh"
