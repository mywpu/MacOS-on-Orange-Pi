#!/usr/bin/env bash
# End-to-end Orange Pi 4 Pro (Allwinner A733: 2x Cortex-A76 + 6x Cortex-A55,
# Imagination PowerVR BXM-4-64 GPU, Debian/Ubuntu/Armbian arm64 with 16 KB pages)
# installer for macOS 27.2.1 (26B131, MacBookAir10,1) via tiann/iDroid HLE.
#
# Run directly on the Orange Pi 4 Pro as root:
#   sudo ./install-on-opi4pro.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
IDROID_SRC="/opt/idroid-src"
IDROID_COMMIT="${IDROID_COMMIT:-e74136f4065b5eaa88d6437d71b150d7ffc94325}"
IDROID_ROOT="/opt/idroid/root"
IDROID_BUILD="/opt/idroid-build"

if [ "$(id -u)" -ne 0 ]; then
  echo "Please run as root (sudo $0)" >&2
  exit 1
fi

echo "=== [1/6] Checking Orange Pi 4 Pro (Allwinner A733) environment ==="
PAGESIZE="$(getconf PAGESIZE)"
CORES="$(nproc)"
echo "Arch: $(uname -m) | Kernel: $(uname -r) | Cores: ${CORES} | Page size: ${PAGESIZE} bytes"
if [ "$PAGESIZE" != "16384" ]; then
  cat >&2 << 'WARN'
WARNING: Current kernel page size is NOT 16384 bytes (16 KB)!
Apple Silicon macOS arm64e binaries require 16 KB host pages.
Official Orange Pi 4 Pro Linux images default to 4 KB pages (CONFIG_ARM64_4K_PAGES=y).
You must boot a Linux arm64 kernel compiled with CONFIG_ARM64_16K_PAGES=y
(e.g. Allwinner A733 mainline/BSP kernel recompiled with 16 KB pages) before booting macOS.
WARN
fi

echo "=== [2/6] Installing build & runtime dependencies ==="
apt-get update
apt-get install -y --no-install-recommends \
  git patch curl ca-certificates build-essential cmake ninja-build \
  zlib1g-dev python3 python3-pil libsdl2-dev \
  mesa-vulkan-drivers vulkan-tools zram-tools

echo "=== [2.5/6] Probing PowerVR BXM-4-64 GPU & Vulkan drivers ==="
bash "$SCRIPT_DIR/gpu/check-pvr-vulkan.sh" || true

echo "=== [3/6] Installing Go 1.26 (for fwprep) ==="
if ! command -v go >/dev/null 2>&1; then
  curl -fsSL "https://go.dev/dl/go1.26.0.linux-arm64.tar.gz" -o /tmp/go.tar.gz
  rm -rf /usr/local/go && tar -C /usr/local -xzf /tmp/go.tar.gz
  rm -f /tmp/go.tar.gz
fi
export PATH="/usr/local/go/bin:$PATH"

echo "=== [4/6] Cloning tiann/iDroid (${IDROID_COMMIT}), applying Allwinner A733 (A76+A55) patch, and building ikernel + fwprep ==="
if [ ! -d "$IDROID_SRC/.git" ]; then
  mkdir -p "$IDROID_SRC"
  git -C "$IDROID_SRC" init -q
  git -C "$IDROID_SRC" remote add origin https://github.com/tiann/iDroid.git
  git -C "$IDROID_SRC" fetch --depth 1 origin "$IDROID_COMMIT"
  git -C "$IDROID_SRC" checkout -q FETCH_HEAD
fi
cd "$IDROID_SRC"
PATCH_FILE="$SCRIPT_DIR/patches/idroid-opi4pro-a733-macos27.patch"
if git apply --check "$PATCH_FILE" 2>/dev/null; then
  git apply "$PATCH_FILE"
  echo "Applied idroid-opi4pro-a733-macos27.patch"
elif git apply --reverse --check "$PATCH_FILE" 2>/dev/null; then
  echo "Patch idroid-opi4pro-a733-macos27.patch already applied — continuing."
else
  echo "ERROR: Failed to apply $PATCH_FILE against upstream tiann/iDroid ($(git rev-parse --short HEAD))." >&2
  git apply --check "$PATCH_FILE" >&2 || true
  exit 1
fi

cmake -S "$IDROID_SRC" -B "$IDROID_BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release
ninja -C "$IDROID_BUILD" ikernel
install -m 755 "$IDROID_BUILD/ikernel" /usr/local/bin/ikernel
rm -rf "$IDROID_BUILD"

cd "$IDROID_SRC/tools/fwprep"
CGO_ENABLED=1 ./with-apfs.sh build -trimpath -ldflags="-s -w" -o /usr/local/bin/fwprep .
chmod 755 /usr/local/bin/fwprep

echo "=== [5/6] Building direct HDMI KMS/DRM viewer + installing web panel & services ==="
mkdir -p /opt/idroid /opt/idroid/gpu/bin /opt/idroid/gpu/lib
install -m 755 "$SCRIPT_DIR/mac-web-panel.py" /opt/idroid/mac-web-panel.py
install -m 755 "$SCRIPT_DIR/start-macos.sh" /opt/idroid/start-macos.sh
install -m 755 "$SCRIPT_DIR/gpu/check-pvr-vulkan.sh" /opt/idroid/check-pvr-vulkan.sh
install -m 644 "$SCRIPT_DIR/hdmi-panel.c" /opt/idroid/hdmi-panel.c
gcc -O2 -Wall /opt/idroid/hdmi-panel.c -o /opt/idroid/hdmi-panel $(sdl2-config --cflags --libs) -lpthread

install -m 644 "$SCRIPT_DIR/systemd/idroid-macos.service" /etc/systemd/system/idroid-macos.service
install -m 644 "$SCRIPT_DIR/systemd/idroid-hdmi.service" /etc/systemd/system/idroid-hdmi.service
systemctl daemon-reload

echo "=== [6/6] Next Steps ==="
cat << 'EOF'
Core binaries (/usr/local/bin/ikernel, /usr/local/bin/fwprep, /opt/idroid/hdmi-panel) are installed!

Remaining steps (see README.md for full details):
  1. Ensure your Orange Pi 4 Pro kernel uses 16 KB pages (getconf PAGESIZE == 16384).

  2. Prepare the macOS 27.2.1 (MacBookAir10,1) rootfs (on Orange Pi 4 Pro or an x86_64/WSL2 build host):
       python3 /opt/idroid-src/docker/fetch-firmware.py --device MacBookAir10,1 --out /opt/idroid/firmware
       fwprep install -device MacBookAir10,1 -firmware /opt/idroid/firmware -root /opt/idroid/root -ldar -nopauth
     (NOTE: Do NOT run 'fwprep cache' a second time after 'fwprep install' — rebases are not idempotent.)

  3. Build & deploy the Linux arm64 Metal-over-Vulkan host (reims-vgpu + gpu-host):
       Run idroid-opi4pro/gpu/build-reims-and-gpuhost.sh on an x86_64 Linux/WSL2 host,
       copy out/{bin,lib} to /opt/idroid/gpu/, and extract assets/gpu-mac/reims-graphics.bundle
       from the iDroid v0.6 APK into /opt/idroid/root/System/Library/Extensions/.

  4. Apply Orange Pi 4 Pro macOS tweaks:
       sudo ./configure-macos-root.sh /opt/idroid/root

  5. Boot macOS 27.2.1:
       sudo /opt/idroid/start-macos.sh
       # Optional GPU mode override:
       #   sudo GPU_MODE=pvr /opt/idroid/start-macos.sh       # Experimental PowerVR BXM-4-64 Vulkan
       #   sudo GPU_MODE=llvmpipe /opt/idroid/start-macos.sh  # Safe CPU llvmpipe Vulkan 1.4
       # Optional auto-boot on power-on:
       sudo systemctl enable --now idroid-macos.service idroid-hdmi.service
EOF
