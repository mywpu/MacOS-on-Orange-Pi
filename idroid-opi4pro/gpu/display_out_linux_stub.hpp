#pragma once
#include <chrono>
#include <cstdint>
#include <string>

#include "display_link.h"
#include "gpu_link.h"

// Non-Android Linux stub for iDroid/gpu/host/display_out.hpp.
// Without --display, gpu-host copies rendered Metal IOSurfaces back into shared
// IOSurface memory, which ikernel serves directly over --panel-port to
// mac-web-panel.py and hdmi-panel (no Android AHardwareBuffer/AImageReader needed).
class DisplayOut {
 public:
  using Shown = idroid::gpulink::Shown;

  explicit DisplayOut(void (*)(const char*, ...)) {}
  bool start(uint32_t, uint32_t, const std::string&) { return false; }
  void* window() const { return nullptr; }
  uint32_t width() const { return 0; }
  uint32_t height() const { return 0; }
  int64_t display_period_ns() const { return 0; }
  bool showing() const { return false; }
  bool wait_until_showing(std::chrono::milliseconds) { return false; }
  void note_presented(uint32_t = 0, uint64_t = 0) {}
  void forget_presented(uint32_t) {}
  void note_drawn(uint32_t) {}
  int take_shown(Shown*, int, uint64_t, unsigned) { return 0; }
  void hide() {}
};
