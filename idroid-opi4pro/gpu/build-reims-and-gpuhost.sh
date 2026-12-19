#!/usr/bin/env bash
# Reproducible cross-compile script for Linux arm64 (Orange Pi 4 Pro / Allwinner A733)
# reims-vgpu + gpu-host (Metal-over-Vulkan).
#
# Run on an Ubuntu x86_64 host (or WSL2) with rustup, gcc-aarch64-linux-gnu,
# g++-aarch64-linux-gnu, and cmake.
#
# Usage:
#   IDROID_REPO=/path/to/iDroid ./build-reims-and-gpuhost.sh
#
# Output:
#   ./out/bin/gpu-host
#   ./out/bin/reims-vgpu-compile
#   ./out/lib/libreims_vgpu.so
#   Copy ./out/{bin,lib} to /opt/idroid/gpu/ on the Orange Pi 4 Pro.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
IDROID_REPO="${IDROID_REPO:-$HOME/iDroid}"
OUT_DIR="${OUT_DIR:-$SCRIPT_DIR/out}"

if [ ! -d "$IDROID_REPO/gpu" ]; then
  echo "ERROR: Set IDROID_REPO to your tiann/iDroid checkout (not found at $IDROID_REPO)" >&2
  exit 1
fi

# 1. Fetch & apply iDroid patches to reims-vgpu and metal2vulkan (skips Mesa)
cd "$IDROID_REPO"
bash scripts/gpu-sources.sh reims-vgpu metal2vulkan

# 2. Cross-compile libreims_vgpu.so and reims-vgpu-compile for aarch64-unknown-linux-gnu
RVG="$IDROID_REPO/work/src/reims-vgpu"
cd "$RVG"
# Upstream reims-vgpu-window/build.rs rejects headless SDL3 (without X11/Wayland/libdecor),
# which is not used by our Linux gpu-host (display_out_linux_stub.hpp).
if [ -f "$RVG/crates/reims-vgpu-window/build.rs" ]; then
  sed -i 's/Ok("linux") => sdl_has_what_the_window_needs(),/Ok("linux") => Ok(()),/' \
    "$RVG/crates/reims-vgpu-window/build.rs"
fi
rustup target add aarch64-unknown-linux-gnu

export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc
export CC_aarch64_unknown_linux_gnu=aarch64-linux-gnu-gcc
export CXX_aarch64_unknown_linux_gnu=aarch64-linux-gnu-g++
export AR_aarch64_unknown_linux_gnu=aarch64-linux-gnu-ar
export CMAKE_TOOLCHAIN_FILE="$SCRIPT_DIR/sdl3-headless.cmake"
export RVG_COMMITTED_METALLIBS=1

# Clear any cached sdl3-sys CMake state if re-running after a failed X11 probe
rm -rf target/aarch64-unknown-linux-gnu/release/build/sdl3-sys*

cargo rustc --release --target aarch64-unknown-linux-gnu \
  -p reims-vgpu-c --lib --crate-type cdylib -- \
  -C link-arg=-Wl,-soname,libreims_vgpu.so

cargo build --release --target aarch64-unknown-linux-gnu \
  -p reims-vgpu-c -p reims-vgpu-vulkan

# 3. Stage stripped Rust outputs + header
mkdir -p "$OUT_DIR/bin" "$OUT_DIR/lib" "$OUT_DIR/include" "$OUT_DIR/stub-inc"
cp "$RVG/target/aarch64-unknown-linux-gnu/release/libreims_vgpu_c.so" "$OUT_DIR/lib/libreims_vgpu.so"
cp "$RVG/target/aarch64-unknown-linux-gnu/release/reims-vgpu-compile" "$OUT_DIR/bin/reims-vgpu-compile"
cp "$RVG/crates/reims-vgpu-c/include/reims_vgpu.h" "$OUT_DIR/include/"
aarch64-linux-gnu-strip --strip-unneeded "$OUT_DIR/lib/libreims_vgpu.so"
aarch64-linux-gnu-strip "$OUT_DIR/bin/reims-vgpu-compile"

# 4. Compile Linux arm64 gpu-host using the non-Android DisplayOut stub
# Copy gpu-host.cpp alongside stub display_out.hpp so quoted #include "display_out.hpp"
# resolves to our Linux stub first, while all other headers come from $IDROID_REPO/gpu/host.
cp "$SCRIPT_DIR/display_out_linux_stub.hpp" "$OUT_DIR/stub-inc/display_out.hpp"
cp "$IDROID_REPO/gpu/host/gpu-host.cpp" "$OUT_DIR/stub-inc/"

aarch64-linux-gnu-g++ -std=c++17 -O2 -Wall -Wextra -Wno-unused-parameter -Wno-unused-function \
  -I "$OUT_DIR/stub-inc" \
  -I "$IDROID_REPO/gpu/host" \
  -I "$OUT_DIR/include" \
  -I "$RVG/crates/reims-vgpu-graphics/include" \
  -I "$RVG/guest/kext/src" \
  -I "$IDROID_REPO/kernel" \
  "$OUT_DIR/stub-inc/gpu-host.cpp" \
  -o "$OUT_DIR/bin/gpu-host" \
  -L "$OUT_DIR/lib" -lreims_vgpu -lpthread -ldl -lm \
  -Wl,-rpath,'$ORIGIN/../lib:$ORIGIN'

aarch64-linux-gnu-strip "$OUT_DIR/bin/gpu-host"

echo "Built Linux arm64 GPU host artifacts in $OUT_DIR:"
ls -lh "$OUT_DIR/bin/gpu-host" "$OUT_DIR/bin/reims-vgpu-compile" "$OUT_DIR/lib/libreims_vgpu.so"
echo ""
echo "Deploy to Orange Pi 4 Pro:"
echo "  tar -C \"$OUT_DIR\" -cf - bin lib | ssh root@<OPI4PRO_IP> 'mkdir -p /opt/idroid/gpu && tar -C /opt/idroid/gpu -xf -'"
echo ""
echo "Guest Metal bundle (reims-graphics.bundle):"
echo "  Extract assets/gpu-mac/reims-graphics.bundle from the iDroid v0.6 release APK into:"
echo "  /opt/idroid/root/System/Library/Extensions/reims-graphics.bundle"
