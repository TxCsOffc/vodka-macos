# Technical Notes — `vodka-macos-expanded`

Detailed record of the macOS / D3DMetal fixes and additions included in this build:

## Rendering & Visuals
- **Falling airborne rain on macOS / D3DMetal:**
  - `WeatherParticles` (`Update`, `EndUpdate`, `Sort`, `Draw`) access typed `DXGI_FORMAT_R32_UINT` (`Format=42`) buffers via untyped raw buffer loads/stores; added `is_r32_uint_buffer_view` reinterpretation and raw SRV/UAV slot handling.
  - Rain prepass pixel shader `64974027a11daa59` executes 64-bit `image_atomic_umax` on a 2D `R64_UINT` texture, which fails on D3DMetal and discards all rain pixels; patched cleanly via a data-only `by_hash::CODE` entry (preserving indoor stencil masking, rain occlusion, and sprite alpha cutout without invalidating the shader cache).
  - Added D3D12-spec `DSVFormat == DXGI_FORMAT_UNKNOWN` depth/stencil disable guard.
- **Native HDR10 on macOS (`D3DM_ENABLE_HDR=1 LARP_HDR=1`):**
  - Fixed HDR10 swap chain presentation and HDR10 UI blending constants so both gameplay and HUD/menus render properly in HDR10.
- **Atmospheric fog fix:**
  - Added `fog_tile_bounds` shader fix + unit tests (`crates/larp-shader/src/emit/by_hash/fog_tile_bounds.rs`) with zero shader-cache invalidation.
- **FSR 4.1.1 Full Reduced Grid hook (`--fsr4 full-rg`):**
  - Swizzles MetalFX temporal scaler descriptors/encoders for FSR 4.1.1 upscaling on macOS Metal 4.

## Input & Quality of Life
- **Full DualSense effects stack:**
  - Adaptive triggers, PS5 rumble curve, light bar, vehicle R2 notch, and PadHaptics routing, plus a 30s Bluetooth CoreAudio endpoint polling backoff to prevent stutter on macOS Bluetooth connections.
- **Pause → Game → Exit Game:**
  - Exposes the native Exit Game option under Pause → Game and exits cleanly without closing the host Terminal.
- **Controller first-person toggle:**
  - Switches first-person view directly from a controller via the game's native prompt.
- **Optional Desktop `.app` builder (`tools/macos/create-app.sh`):**
  - Generates a custom-named macOS `.app` bundle with optional Retina `.icns` conversion, `NSAppSleepDisabled=true`, auto-fullscreen via `AXFullScreen`, and automatic logging to `logs/latest.txt`.

## Stability, Audio & Performance
- **Long-session stability:** Texture-streaming freeze fixes, `LARP_STREAMED_DISCARD` handling, and bounded memory/residency management verified over 3-hour continuous sessions (0 errors, flat VRAM).
- **Spatial audio bridge:** Shared-mode WASAPI spatial audio bridge with async Opus decode and DSP convolution.
- **macOS thread scheduling (`LARP_MACOS_FRAME_PRIORITY=1`):** Promotes `relay` and `pacer` workers to `THREAD_PRIORITY_HIGHEST` so CrossOver Wine places them in a higher Mach latency tier, reducing `queues_empty` GPU idle bubbles.
