#!/usr/bin/env bash
# Orange Pi 4 Pro (Allwinner A733 + PowerVR BXM-4-64) launcher for macOS 27.2.1 via iDroid.
set -euo pipefail

# GPU_MODE:
#   auto     (default) - Probes Imagination PowerVR BXM-4-64 Vulkan ICD for metal2vulkan
#                        compatibility; falls back cleanly to Mesa llvmpipe Vulkan 1.4.
#   pvr                - Force Imagination PowerVR BXM-4-64 Vulkan ICD (experimental).
#   llvmpipe           - Force Mesa llvmpipe CPU Vulkan 1.4 (safest & most stable).
GPU_MODE="${GPU_MODE:-auto}"
PANEL_RES="${PANEL_RES:-1024x640}"
PANEL_REFRESH="${PANEL_REFRESH:-30}"
GPU_SURFACE_RAM="${GPU_SURFACE_RAM:-512}"

case "$GPU_MODE" in
  auto|pvr|llvmpipe) ;;
  *)
    echo "ERROR: Invalid GPU_MODE='$GPU_MODE'. Expected one of: auto, pvr, llvmpipe." >&2
    exit 1
    ;;
esac

find_icd() {
  local cand
  for cand in "$@"; do
    if [ -f "$cand" ]; then
      echo "$cand"
      return 0
    fi
  done
  return 1
}

find_pvr_icd() {
  find_icd \
    /usr/share/vulkan/icd.d/powervr_mesa_icd.aarch64.json \
    /usr/share/vulkan/icd.d/powervr_icd.aarch64.json \
    /usr/share/vulkan/icd.d/powervr_icd.json \
    /usr/share/vulkan/icd.d/pvr_icd.json \
    /etc/vulkan/icd.d/powervr_icd.json \
    /etc/vulkan/icd.d/pvr_icd.json \
    /usr/local/share/vulkan/icd.d/pvr_icd.json
}

find_lvp_icd() {
  find_icd \
    /usr/share/vulkan/icd.d/lvp_icd.aarch64.json \
    /usr/share/vulkan/icd.d/lvp_icd.json \
    /etc/vulkan/icd.d/lvp_icd.json
}

# Stop any previous iDroid processes
for p in /proc/[0-9]*; do
  exe=$(readlink -f "$p/exe" 2>/dev/null || true)
  case "$exe" in
    /usr/local/bin/ikernel*|/opt/idroid/gpu/bin/gpu-host*)
      kill -9 "${p#/proc/}" 2>/dev/null || true
      ;;
  esac
done
if [ -f /opt/idroid/web-panel.pid ]; then
  kill -9 "$(cat /opt/idroid/web-panel.pid)" 2>/dev/null || true
  rm -f /opt/idroid/web-panel.pid
fi
rm -f /tmp/idroid-gpu.sock
sleep 1

mkdir -p "/opt/idroid/root/System/Library/Desktop Pictures/Solid Colors"
python3 - << "PYEOF"
from PIL import Image
p = "/opt/idroid/root/System/Library/Desktop Pictures/Solid Colors/Solid Gray Dark.png"
Image.new("RGB", (64, 64), (30, 40, 60)).save(p)
PYEOF

# Resolve Vulkan ICD for Orange Pi 4 Pro (PowerVR BXM-4-64 vs Mesa llvmpipe)
SELECTED_MODE="$GPU_MODE"
VK_ICD=""
EXTRA_GPU_ENV=()

if [ "$GPU_MODE" = "auto" ]; then
  if [ -x /opt/idroid/check-pvr-vulkan.sh ] && /opt/idroid/check-pvr-vulkan.sh --quiet; then
    SELECTED_MODE="pvr"
  else
    SELECTED_MODE="llvmpipe"
  fi
fi

if [ "$SELECTED_MODE" = "pvr" ]; then
  VK_ICD="$(find_pvr_icd || true)"
  if [ -z "$VK_ICD" ]; then
    echo "WARNING: GPU_MODE=pvr requested but no PowerVR Vulkan ICD found; falling back to llvmpipe." >&2
    SELECTED_MODE="llvmpipe"
  else
    # Enable Mesa PowerVR Rogue experimental driver if using Mesa's pvr ICD
    EXTRA_GPU_ENV+=("PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1")
  fi
fi

if [ "$SELECTED_MODE" = "llvmpipe" ]; then
  VK_ICD="$(find_lvp_icd || true)"
  if [ -z "$VK_ICD" ]; then
    echo "ERROR: Mesa llvmpipe Vulkan ICD (lvp_icd*.json) not found. Install mesa-vulkan-drivers." >&2
    exit 1
  fi
fi

env VK_ICD_FILENAMES="$VK_ICD" ${EXTRA_GPU_ENV[@]+"${EXTRA_GPU_ENV[@]}"} \
  setsid /opt/idroid/gpu/bin/gpu-host --surface-ram "$GPU_SURFACE_RAM" /tmp/idroid-gpu.sock \
  </dev/null >/opt/idroid/gpu-host.log 2>&1 &
echo $! > /opt/idroid/gpu-host.pid

for i in $(seq 1 30); do
  [ -S /tmp/idroid-gpu.sock ] && break
  sleep 0.5
done
if [ ! -S /tmp/idroid-gpu.sock ]; then
  echo "ERROR: gpu-host failed to create /tmp/idroid-gpu.sock (check /opt/idroid/gpu-host.log)." >&2
  exit 1
fi

setsid python3 /opt/idroid/mac-web-panel.py \
  --panel-host 127.0.0.1 --panel-port 27042 \
  --listen-host 0.0.0.0 --listen-port 8081 \
  </dev/null >/opt/idroid/web-panel.log 2>&1 &
echo $! > /opt/idroid/web-panel.pid

setsid /usr/local/bin/ikernel \
  --root /opt/idroid/root \
  --gpu /tmp/idroid-gpu.sock \
  --gpu-not Terminal \
  --panel "$PANEL_RES" \
  --panel-port 27042 \
  --refresh "$PANEL_REFRESH" \
  /sbin/launchd \
  </dev/null >/opt/idroid/ikernel.log 2>&1 &
echo $! > /opt/idroid/ikernel.pid

echo "Started Orange Pi 4 Pro macOS 27.2.1 (GPU_MODE=$SELECTED_MODE, ICD=$VK_ICD, panel=${PANEL_RES}@${PANEL_REFRESH}Hz)"
