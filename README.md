# macOS 27 on Orange Pi 4 Pro (Allwinner A733)

Port of `MacOS-on-Raspberry-Pi` (`tiann/iDroid` HLE + `reims-vgpu` Metal-over-Vulkan) adapted for **Orange Pi 4 Pro** (**Allwinner A733**, 2× Cortex-A76 + 6× Cortex-A55 ARMv8.2-A, **Imagination PowerVR BXM-4-64** GPU).

> **Important Hardware & Driver Differences vs. Raspberry Pi 5:**
> - **GPU Driver (`PowerVR BXM-4-64` vs. Broadcom `V3D 7.1.7`):** Raspberry Pi 5's `idroid-pi5/v3d/` stack (`v3d_bridge`, `malum_gpud`, `RavynV3DMetal.bundle`) targets Broadcom VideoCore VII DRM ioctls and V3D QPU assembly and **cannot run on Orange Pi 4 Pro**. On Orange Pi 4 Pro, Metal runs via **`reims-vgpu` + `gpu-host` (Metal-over-Vulkan)**. Note that PowerVR BXM-4-64 hardware Vulkan support for `metal2vulkan` is unverified on hardware and will likely fall back to CPU `llvmpipe` (no dedicated hardware Metal backend yet):
>   - `GPU_MODE=auto` (default): Probes the Imagination PowerVR BXM-4-64 Vulkan ICD (`pvr_icd.json` / `powervr_mesa_icd.aarch64.json`) for `metal2vulkan` requirements (`shaderInt64`, `maxComputeWorkGroupInvocations >= 1024`) and automatically falls back to Mesa `llvmpipe` Vulkan 1.4 if PowerVR lacks them.
>   - `GPU_MODE=pvr`: Forces the PowerVR BXM-4-64 Vulkan ICD (experimental).
>   - `GPU_MODE=llvmpipe`: Forces Mesa `llvmpipe` CPU Vulkan 1.4 (most stable).
> - **Kernel Page Size (CRITICAL):** Apple Silicon macOS `arm64e` binaries require **16 KB host pages** (`getconf PAGESIZE` must print `16384`). Official Orange Pi 4 Pro Linux images default to 4 KB pages (`CONFIG_ARM64_4K_PAGES=y`), so you must boot an arm64 Linux kernel built with `CONFIG_ARM64_16K_PAGES=y`.
> - **CPU ISA Compatibility:** Allwinner A733's Cortex-A76 + Cortex-A55 cores are ARMv8.2-A. `idroid-opi4pro/patches/idroid-opi4pro-a733-macos27.patch` emulates `CNTPCTSS_EL0`/`CNTVCTSS_EL0`, `SB`, and `MSR/MRS DIT` (upstream `iDroid` already handles `F_SETNOSIGPIPE` and `SHA3`).

## Repository Structure

```text
.
├── idroid-opi4pro/                               # Orange Pi 4 Pro (Allwinner A733 + PowerVR BXM-4-64) port
│   ├── install-on-opi4pro.sh                     # Installer for Orange Pi 4 Pro (ikernel, fwprep, HDMI viewer, systemd)
│   ├── configure-macos-root.sh                   # AutoLogin, disable leaking daemons, Reduce Transparency, wallpaper
│   ├── patches/
│   │   └── idroid-opi4pro-a733-macos27.patch     # Allwinner A733 (A76+A55) ARMv8.2-A ISA compat (SB, DIT, CNTVCTSS)
│   ├── gpu/
│   │   ├── build-reims-and-gpuhost.sh            # Cross-compile reims-vgpu + Linux arm64 gpu-host
│   │   ├── check-pvr-vulkan.sh                   # Probe PowerVR BXM-4-64 kernel module, DRM node & Vulkan ICD limits
│   │   ├── display_out_linux_stub.hpp            # Non-Android DisplayOut stub for iDroid's gpu-host.cpp
│   │   └── sdl3-headless.cmake                   # Headless SDL3 CMake toolchain
│   ├── mac-web-panel.py                          # Browser remote desktop (:8081, Pointer Lock + USB HID keyboard)
│   ├── hdmi-panel.c                              # Native C/SDL2 KMS/DRM fullscreen HDMI viewer (Ctrl+Alt+Q exits)
│   ├── start-macos.sh                            # Launcher (auto PowerVR / llvmpipe selection + gpu-host + ikernel)
│   └── systemd/
│       ├── idroid-macos.service                  # Auto-boot macOS 27.2.1 on power-on
│       └── idroid-hdmi.service                   # Auto-attach fullscreen HDMI viewer
├── idroid-pi5/                                   # Original Raspberry Pi 5 (BCM2712 + V3D 7.1.7) reference files
├── extras/
└── agent-log.md
```

## Quick Start on Orange Pi 4 Pro

### Step 1 — Verify 16 KB Kernel Pages & Install Core Binaries
```bash
cd MacOS-on-Orange-Pi/idroid-opi4pro
sudo ./install-on-opi4pro.sh
```
Check PowerVR BXM-4-64 Vulkan driver readiness at any time with:
```bash
./gpu/check-pvr-vulkan.sh
```

### Step 2 — Fetch & Prepare macOS 27.2.1 (`MacBookAir10,1`) RootFS
```bash
python3 /opt/idroid-src/docker/fetch-firmware.py --device MacBookAir10,1 --out /opt/idroid/firmware
fwprep install -device MacBookAir10,1 -firmware /opt/idroid/firmware -root /opt/idroid/root -ldar -nopauth
```
> **Important:** Do **not** run `fwprep cache` a second time after `fwprep install`.

### Step 3 — Cross-Compile Linux arm64 `reims-vgpu` + `gpu-host`
On an x86_64 Linux / WSL2 host:
```bash
git clone --depth 1 https://github.com/tiann/iDroid.git ~/iDroid
cd MacOS-on-Orange-Pi/idroid-opi4pro/gpu
IDROID_REPO=~/iDroid ./build-reims-and-gpuhost.sh
```
Deploy `out/{bin,lib}` to `/opt/idroid/gpu/` on the Orange Pi 4 Pro and extract `assets/gpu-mac/reims-graphics.bundle` from the [`iDroid` v0.6 release APK](https://github.com/tiann/iDroid/releases/tag/v0.6) into `/opt/idroid/root/System/Library/Extensions/reims-graphics.bundle`.

### Step 4 — Configure RootFS & Boot
```bash
cd MacOS-on-Orange-Pi/idroid-opi4pro
sudo ./configure-macos-root.sh /opt/idroid/root
sudo /opt/idroid/start-macos.sh
```
- **GPU Mode Overrides:**
  - `sudo GPU_MODE=auto /opt/idroid/start-macos.sh` (default: PowerVR if compatible, else `llvmpipe`)
  - `sudo GPU_MODE=pvr /opt/idroid/start-macos.sh` (force PowerVR BXM-4-64 Vulkan ICD)
  - `sudo GPU_MODE=llvmpipe /opt/idroid/start-macos.sh` (force Mesa `llvmpipe` Vulkan 1.4)
- **Browser Desktop:** `http://<OPI4PRO_IP>:8081`
- **Direct HDMI:** `/opt/idroid/hdmi-panel 27042` (`Ctrl+Alt+Q` exits)

## Credits & License

- Built on **[tiann/iDroid](https://github.com/tiann/iDroid)** (GPL-3.0-or-later), **[steelbrain/reims-vgpu](https://github.com/steelbrain/reims-vgpu)**, **[steelbrain/metal2vulkan](https://github.com/steelbrain/metal2vulkan)**, and **[yrlmz14/MacOS-on-Raspberry-Pi](https://github.com/yrlmz14/MacOS-on-Raspberry-Pi)**.
- Licensed under **GPL-3.0-or-later**.
