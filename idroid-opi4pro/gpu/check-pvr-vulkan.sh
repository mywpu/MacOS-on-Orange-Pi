#!/usr/bin/env bash
# Probes Orange Pi 4 Pro (Allwinner A733 + Imagination PowerVR BXM-4-64) GPU
# kernel modules, DRM render nodes, and Vulkan ICD capabilities for metal2vulkan.
#
# Exit code:
#   0 -> PowerVR Vulkan ICD detected AND meets metal2vulkan minimum requirements
#   1 -> PowerVR missing or lacks required Vulkan features (use llvmpipe fallback)
set -euo pipefail

QUIET=0
if [ "${1:-}" = "--quiet" ]; then
  QUIET=1
fi

log() {
  if [ "$QUIET" -eq 0 ]; then
    echo "$@"
  fi
}

find_pvr_icd() {
  local cand
  for cand in \
    /usr/share/vulkan/icd.d/powervr_mesa_icd.aarch64.json \
    /usr/share/vulkan/icd.d/powervr_icd.aarch64.json \
    /usr/share/vulkan/icd.d/powervr_icd.json \
    /usr/share/vulkan/icd.d/pvr_icd.json \
    /etc/vulkan/icd.d/powervr_icd.json \
    /etc/vulkan/icd.d/pvr_icd.json \
    /usr/local/share/vulkan/icd.d/pvr_icd.json; do
    if [ -f "$cand" ]; then
      echo "$cand"
      return 0
    fi
  done
  return 1
}

log "=== Orange Pi 4 Pro (Allwinner A733 / PowerVR BXM-4-64) GPU Probe ==="

if lsmod 2>/dev/null | grep -Eq '^(powervr|pvrsrvkm)\b'; then
  log "[OK] PowerVR kernel module loaded: $(lsmod | awk '/^(powervr|pvrsrvkm)\b/{print $1}' | paste -sd, -)"
else
  log "[WARN] Neither 'powervr' (mainline DRM) nor 'pvrsrvkm' (IMG BSP DDK) kernel module is loaded."
fi

if ls /dev/dri/renderD* >/dev/null 2>&1; then
  log "[OK] DRM render nodes: $(ls /dev/dri/renderD* | paste -sd' ' -)"
else
  log "[WARN] No /dev/dri/renderD* node found."
fi

PVR_ICD="$(find_pvr_icd || true)"
if [ -z "$PVR_ICD" ]; then
  log "[INFO] No PowerVR Vulkan ICD JSON found under /usr/share/vulkan/icd.d or /etc/vulkan/icd.d."
  log "       Recommendation: use GPU_MODE=llvmpipe (Mesa llvmpipe Vulkan 1.4)."
  exit 1
fi
log "[OK] Found PowerVR Vulkan ICD: $PVR_ICD"

if ! command -v vulkaninfo >/dev/null 2>&1; then
  log "[WARN] vulkaninfo not installed (apt install vulkan-tools). Cannot verify Vulkan limits."
  exit 1
fi

VINFO="$(VK_ICD_FILENAMES="$PVR_ICD" PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 vulkaninfo 2>/dev/null || true)"
if [ -z "$VINFO" ]; then
  log "[FAIL] vulkaninfo failed to initialize PowerVR ICD ($PVR_ICD)."
  exit 1
fi

DEV_NAME="$(printf '%s\n' "$VINFO" | awk -F= '/deviceName/{gsub(/^[ \t]+/, "", $2); print $2; exit}')"
API_VER="$(printf '%s\n' "$VINFO" | awk -F= '/apiVersion/{gsub(/^[ \t]+/, "", $2); print $2; exit}')"
SHADER_INT64="$(printf '%s\n' "$VINFO" | awk -F= '/shaderInt64[ \t]*=/{gsub(/[ \t]/, "", $2); print $2; exit}')"
MAX_WG="$(printf '%s\n' "$VINFO" | awk -F= '/maxComputeWorkGroupInvocations[ \t]*=/{gsub(/[ \t]/, "", $2); print $2; exit}')"

log "  Device: ${DEV_NAME:-unknown}"
log "  Vulkan API: ${API_VER:-unknown}"
log "  shaderInt64: ${SHADER_INT64:-unknown}"
log "  maxComputeWorkGroupInvocations: ${MAX_WG:-unknown}"

# metal2vulkan requires Vulkan 1.3+, shaderInt64=true, and >=1024 compute workgroup invocations.
COMPAT=1

API_XY="$(printf '%s\n' "${API_VER:-}" | grep -oE '[0-9]+\.[0-9]+' | head -n 1 || true)"
if [ -n "$API_XY" ]; then
  API_MAJ="${API_XY%%.*}"
  API_MIN="${API_XY#*.}"
  if [ "$API_MAJ" -lt 1 ] || { [ "$API_MAJ" -eq 1 ] && [ "$API_MIN" -lt 3 ]; }; then
    log "[WARN] Vulkan API $API_XY < 1.3 (required by metal2vulkan)."
    COMPAT=0
  fi
else
  log "[WARN] Could not parse Vulkan API version ('${API_VER:-unknown}'); assuming incompatible."
  COMPAT=0
fi

if [ "${SHADER_INT64:-false}" != "true" ] && [ "${SHADER_INT64:-0}" != "1" ]; then
  log "[WARN] shaderInt64 is not enabled on PowerVR BXM-4-64 (required by metal2vulkan)."
  COMPAT=0
fi

if [[ ! "${MAX_WG:-}" =~ ^[0-9]+$ ]] || [ "$MAX_WG" -lt 1024 ]; then
  log "[WARN] maxComputeWorkGroupInvocations='${MAX_WG:-unknown}' < 1024 (required by metal2vulkan)."
  COMPAT=0
fi

if [ "$COMPAT" -eq 1 ]; then
  log "[PASS] PowerVR Vulkan ICD looks compatible with metal2vulkan."
  exit 0
else
  log "[INFO] PowerVR BXM-4-64 lacks features required by metal2vulkan; GPU_MODE=auto will fall back to llvmpipe."
  exit 1
fi
