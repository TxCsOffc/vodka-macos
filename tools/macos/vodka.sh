#!/bin/sh
# Build the Windows CLI and forward arguments to it under Wine.
set -eu
. "$(dirname "$0")/env.sh"
if [ "${VODKA_SKIP_BUILD:-0}" != 1 ]; then
    "$ROOT/tools/macos/build.sh"
fi
bin="$ROOT/target/$TARGET/${VODKA_PROFILE:-release}"
windows() { printf 'Z:%s' "$1" | tr / '\134'; }
mkdir -p "$LARP_MACOS_HOME/cache/d3dmetal-$metal_version/pipelines" "$LARP_MACOS_HOME/data"
export LARP_CACHE_DIR="${LARP_CACHE_DIR:-$(windows "$LARP_MACOS_HOME/cache/d3dmetal-$metal_version")}"
export LARP_DATA_DIR="${LARP_DATA_DIR:-$(windows "$LARP_MACOS_HOME/data")}"
if [ -n "${LARP_PHOTO_DIR:-}" ]; then
    case "$LARP_PHOTO_DIR" in
        /*)
            mkdir -p "$LARP_PHOTO_DIR"
            export LARP_PHOTO_DIR="$(windows "$LARP_PHOTO_DIR")"
            ;;
    esac
fi
export LARP_SHADER_REPLACE="${LARP_SHADER_REPLACE:-$(windows "$ROOT/target/shader-replace")}"

if [ "${1:-}" = run ]; then
    # Insert the default before any title arguments following "--".
    console=series-s
    for arg do
        case "$arg" in
            --console|--console=*) console=; break ;;
            --) break ;;
        esac
    done
    if [ -n "$console" ]; then
        shift
        set -- run --console "$console" "$@"
    fi
fi
if [ "${1:-}" = prewarm ]; then
    # Include containers captured in previous runs. The scanner deduplicates
    # these against the unpacked game and any packed SGD5 records.
    set -- prepare-shaders --pipelines "$2" "$LARP_CACHE_DIR\pipelines\created-shaders.bin"
fi
if [ "${1:-}" = run ] || [ "${1:-}" = prepare-shaders ]; then
    # CrossOver resolves the stock server relative to its signed loader.
    # Opt in to the indexed server for the VODKA prefix only.
    server="$ROOT/target/macos/wine-view-tree/build/server/wineserver"
    if [ "${VODKA_VIEW_TREE:-0}" = 1 ] && [ -x "$server" ] &&
        [ "$WINEPREFIX" = "$LARP_MACOS_HOME/wineprefix" ] &&
        [ "$("$WINE" --version)" = wine-11.0-8726-g2e2f5fca349 ]; then
        if "$server" -p10; then
            echo "VODKA started the indexed Wine server for this prefix" >&2
        elif [ "$?" = 2 ]; then
            echo "VODKA reusing the active Wine server for this prefix" >&2
        else
            echo "Indexed Wine server could not start" >&2
            exit 1
        fi
    fi
    # On the M5 Pro with GPTK 4.0b3, Metal 4 queue faults stopped
    # presentation in the world. Metal 3 retains DXR and MetalFX.
    export D3DM_MTL4="${D3DM_MTL4:-0}"
    # A successful resource creation alone doesn't prove the SRV reads
    # the right bits. Test in a separate process before entering the title.
    case "${1:-}/${LARP_MACOS_LIGHTING_VIEWS:-auto}/$D3DM_MTL4" in
        # The verified result includes the selected D3DM_MTL4 value.
        run/auto/0|run/auto/1)
            if /usr/bin/python3 -B "$ROOT/tools/macos/lighting.py" "$WINE_LIB"; then
                export LARP_MACOS_LIGHTING_VIEWS=extended
            else
                echo "Packed lighting unverified. Keeping the regular texture copies." >&2
                export LARP_MACOS_LIGHTING_VIEWS=0
            fi
            ;;
        run/1/*|run/extended/*)
            if ! sh "$ROOT/tools/macos/probe.sh" --lighting; then
                echo "Packed lighting check failed. Keeping the regular texture copies." >&2
                export LARP_MACOS_LIGHTING_VIEWS=0
            fi
            ;;
    esac
    # A frozen relay can be followed by a title exception at 20 s.
    # Leave room for the bounded suspend callbacks before that point.
    export LARP_CARD_WAIT_BOUND_S="${LARP_CARD_WAIT_BOUND_S:-15}"
    echo "VODKA requested D3DM_MTL4=$D3DM_MTL4, GPU wait bound ${LARP_CARD_WAIT_BOUND_S}s" >&2
    if [ "${VODKA_CROSSARCH:-0}" = 1 ]; then
        echo "VODKA CrossArch active (ARM64 Wine + ${CX_X86_EMULATOR:-crossarch}, prefix $WINEPREFIX)" >&2
    fi
    # Keep 3072 MB of returned streaming arena blocks in the LIFO hot cache
    # (LRU-evicted outside pager locks) to avoid Wine VirtualAlloc/VirtualFree
    # thrash during long highway/city drives without memory compression.
    # Keep up to 4096 MB of streamed mip textures hot in VRAM to avoid early
    # cache eviction and D3D12MA heap fragmentation during city/highway loops.
    export LARP_ARENA_KEEP="${LARP_ARENA_KEEP:-3072}"
    export LARP_KEPT_MIPS_MB="${LARP_KEPT_MIPS_MB:-4096}"
    export LARP_STREAMED_DISCARD="${LARP_STREAMED_DISCARD:-0}"
    export LARP_ASYNC_RESIDENT="${LARP_ASYNC_RESIDENT:-0}"
    export LARP_MACOS_INLINE_FG="${LARP_MACOS_INLINE_FG:-1}"
    # Verified stable on GPTK 4.0b4 + CrossArch: faster libdeflate decompression,
    # 512 MB inflate cache, and 8 DirectStorage worker threads (keeps ds_q=0
    # during high-speed highway bursts without streaming pauses).
    export LARP_INFLATE="${LARP_INFLATE:-libdeflate}"
    export LARP_INFLATE_CACHE_MB="${LARP_INFLATE_CACHE_MB:-512}"
    # Keep streaming concurrent. Let depth-tested world geometry pipelines
    # compile asynchronously so first-use materials never stall frames or
    # starve audio (critical compute, culling and lasting pipelines still wait).
    export LARP_DSTORAGE_WORKERS="${LARP_DSTORAGE_WORKERS:-8}"
    export LARP_DSTORAGE_STAGING_MB="${LARP_DSTORAGE_STAGING_MB:-256}"
    # 5 subrender workers fits the title's 12 context track slots (1 + 5*2 = 11),
    # keeping true async compute (LARP_ASYNC_COMPUTE=1) active on Apple Silicon.
    export LARP_SUBRENDER_WORKERS="${LARP_SUBRENDER_WORKERS:-5}"
    export LARP_THIN_EARLY_PRIORITY="${LARP_THIN_EARLY_PRIORITY:-1}"
    export LARP_THIN_LARGEST_FIRST="${LARP_THIN_LARGEST_FIRST:-1}"
    # Double in-world PSO compilation concurrency (default 4 -> 8 on 15C/48GB):
    # 0% CPU when cache is warm, 2x faster new-district material catch-up so
    # fast driving avoids #1896 pipeline/streaming catch-up stalls without
    # disabling deferred lists (`LARP_DEFER_LISTS=0`).
    export LARP_IN_WORLD_PIPELINE_WORKERS="${LARP_IN_WORLD_PIPELINE_WORKERS:-8}"
    export LARP_WAIT_PIPELINES="${LARP_WAIT_PIPELINES:-0}"
    export LARP_COALESCE_SENDS="${LARP_COALESCE_SENDS:-0}"
    export LARP_LAZY_PIPELINES="${LARP_LAZY_PIPELINES:-1}"
    # Apple Silicon unified-memory and submission-thread optimizations.
    # LARP_SUBMIT_AHEAD=1 offloads ExecuteCommandLists prep/submit onto the
    # THREAD_PRIORITY_HIGHEST larp-submit-ahead worker so the title render
    # thread returns immediately after detaching lists, eliminating 4-6 ms
    # CPU-to-GPU idle gaps (qemp) in dense city areas.
    export LARP_SUBMIT_AHEAD="${LARP_SUBMIT_AHEAD:-1}"
    export LARP_HEAP_DIRECT="${LARP_HEAP_DIRECT:-1}"
    export LARP_OBJECT_DIRECT="${LARP_OBJECT_DIRECT:-1}"
    export LARP_OPT_RELEASE_HELD="${LARP_OPT_RELEASE_HELD:-1}"
    export LARP_OPT_VIEW_MIRROR="${LARP_OPT_VIEW_MIRROR:-1}"
    export LARP_MACOS_FRAME_PRIORITY="${LARP_MACOS_FRAME_PRIORITY:-1}"
    # Keep title worker threads at ABOVE_NORMAL (+1) so GPU submit/pacer
    # (HIGHEST, +2) and real-time audio/Opus/DSP/XMA (TIME_CRITICAL, 15)
    # strictly outrank the 14 game workers on 15-core Apple Silicon.
    export LARP_TITLE_PRIORITY_MAX="${LARP_TITLE_PRIORITY_MAX:-1}"
    # Keep LARP_MACOS_STEREO off by default (matching upstream vodka-macos):
    # forcing the title's stereo byte on 44.1 kHz Bluetooth headphones (e.g.
    # Bose QC 45) triggers a SpatialAudioInit re-init storm (6-138x/s) that
    # kills audio and stalls loading. Users can still opt in with LARP_MACOS_STEREO=1.
    export LARP_MACOS_STEREO="${LARP_MACOS_STEREO:-0}"
    # PR #1264 shared-mode WASAPI bridge (with macOS polled 60 ms CoreAudio
    # buffer): bypasses Wine's flaky ISpatialAudioClient that causes repeated
    # SpatialAudioInit storms, loading-screen audio loss, and periodic ticks.
    export LARP_SPATIAL_AUDIO="${LARP_SPATIAL_AUDIO:-1}"
    export LARP_SPATIAL_LATENCY_MS="${LARP_SPATIAL_LATENCY_MS:-45}"
    export LARP_SPATIAL_LOG="${LARP_SPATIAL_LOG:-1}"
    export LARP_AUDIO_BUFFER_MS="${LARP_AUDIO_BUFFER_MS:-120}"
    export LARP_AUDIO_TIMING="${LARP_AUDIO_TIMING:-1}"
    # Dynamic Weather Fix + Rain Fix (PR #1652; live-configurable in F10 > Weather).
    export LARP_WEATHER_FIX="${LARP_WEATHER_FIX:-1}"
    export LARP_RAIN_FIX="${LARP_RAIN_FIX:-1}"
    export LARP_RT="${LARP_RT:-hardware}"
    # Upstream RT guards. Avoid walking structures before their first build
    # and bound indirect lighting arguments on the GPU before dispatch.
    export LARP_DROP_UNBUILT_RT="${LARP_DROP_UNBUILT_RT:-1}"
    export LARP_GUARD_RT_DISPATCH="${LARP_GUARD_RT_DISPATCH:-1}"
    export LARP_RESOLUTION="${LARP_RESOLUTION:-1920x1080}"
    export LARP_DISPLAY_MODE="${LARP_DISPLAY_MODE:-windowed}"
    export LARP_FRAME_RATE="${LARP_FRAME_RATE:-30}"
    # Keep VSync enabled on macOS windowed mode: without sync_interval=1,
    # WindowServer coalesces un-vsynced Present(0, 0) calls on 120 Hz ProMotion
    # displays so 2x MetalFX Frame Generation does not display smoothly.
    export LARP_VSYNC="${LARP_VSYNC:-1}"
    export D3DM_ENABLE_METALFX="${D3DM_ENABLE_METALFX:-1}"
    if [ "$D3DM_ENABLE_METALFX" = 1 ]; then
        export LARP_UPSCALER="${LARP_UPSCALER:-dlss}"
        export LARP_UPSCALER_SCALE="${LARP_UPSCALER_SCALE:-0.66666667}"
        export LARP_FRAME_GENERATOR="${LARP_FRAME_GENERATOR:-dlss}"
        export LARP_FRAME_GENERATION="${LARP_FRAME_GENERATION:-2x}"
        # Fuse the scene copy and HUD blend on eligible 2x SDR frames.
        # The presenter falls back if the format, layout or pipeline differs.
        # Sample the 4K HUD once for both pictures. The presenter keeps
        # full precision for the four-texel blends at 1080p.
        if [ "$LARP_RESOLUTION" = 1280x720 ] || [ "$LARP_RESOLUTION" = 1920x1080 ]; then
            export LARP_MACOS_COMPOSITE="${LARP_MACOS_COMPOSITE:-compact}"
        else
            export LARP_MACOS_COMPOSITE="${LARP_MACOS_COMPOSITE:-1}"
        fi
        # D3DMetal looks for these filenames at device creation. Starting with
        # 4.0b4, SuperSampling.Available also requires nvngx_dlss.dll alongside
        # the executable; without it, dlss::prepare() aborts before enabling
        # MetalFX frame generation. The NGX implementation itself comes from
        # GPTK, never from these zero-byte markers.
        for marker in nvngx_dlss.dll nvngx_dlssg.dll; do
            if [ ! -e "$bin/$marker" ]; then
                (set -C; : > "$bin/$marker")
            fi
        done
        export WINEDLLOVERRIDES="nvngx=b;$WINEDLLOVERRIDES"
    fi
    if [ "${1:-}" = run ] && [ -n "${VODKA_FSR4:-}" ] && [ "$VODKA_FSR4" != off ]; then
        if [ "$D3DM_ENABLE_METALFX" != 1 ]; then
            echo "VODKA --fsr4 requires D3DM_ENABLE_METALFX=1." >&2
            exit 1
        fi
        fsr4_env="$(
            /usr/bin/python3 -B "$ROOT/tools/macos/fsr4.py" \
                --mode "$VODKA_FSR4" \
                --gptk "$WINE_LIB" \
                --home "$LARP_MACOS_HOME" \
                --resolution "$LARP_RESOLUTION" \
                --cx-root "${CX_ROOT:-}" \
                --source "${VODKA_FSR4_SRC:-}"
        )"
        eval "$fsr4_env"
    fi
    # Reuse only a known x64 compiler. Wine's built-in FXC rejects the
    # indirect clamp and the packed-index shader for ray tracing.
    compiler="${VODKA_FXC:-$LARP_MACOS_HOME/bin/d3dcompiler_47.dll}"
    if [ -z "${VODKA_FXC:-}" ] && [ ! -f "$compiler" ]; then
        compiler="$ROOT/../zzoko-larp-macos/macos/preload/d3dcompiler_47.dll"
    fi
    command_fxc() {
        shasum -a 256 "$1" | cut -d' ' -f1
    }
    trusted_fxc() {
        [ -f "$1" ] || return 1
        case "$(command_fxc "$1")" in
            33e3aa69151c9094153924c1e9b4b44faeb221d185947f92e4910cc1c4e6f801|4432bbd1a390874f3f0a503d45cc48d346abc3a8c0213c289f4b615bf0ee84f3) return 0 ;;
            *) return 1 ;;
        esac
    }
    if [ ! -e "$bin/d3dcompiler_47.dll" ] && trusted_fxc "$compiler"; then
        cp -n "$compiler" "$bin/d3dcompiler_47.dll"
    fi
    if trusted_fxc "$bin/d3dcompiler_47.dll"; then
        export WINEDLLOVERRIDES="d3dcompiler_47=n,b;$WINEDLLOVERRIDES"
    else
        echo 'Missing or unrecognized d3dcompiler_47.dll. Run ./start-macos.sh --setup.' >&2
        exit 1
    fi
fi
if [ "${1:-}" = run ]; then
    # Keep Apple's optional HUD separate from F9 and the interval log.
    if [ "${MTL_HUD_ENABLED:-0}" = 1 ] && [ -z "${MTL_HUD_CONFIG_FILE:-}" ]; then
        export MTL_HUD_SCALE="${MTL_HUD_SCALE:-0.13}"
        export MTL_HUD_OPACITY="${MTL_HUD_OPACITY:-0.7}"
        export MTL_HUD_ELEMENTS="${MTL_HUD_ELEMENTS:-fps,gputime,frameinterval}"
        export MTL_HUD_ALIGNMENT="${MTL_HUD_ALIGNMENT:-topright}"
    fi
    . "$ROOT/tools/macos/pad.sh"
    vodka_start_pad || echo 'Switch Pro helper unavailable. Continuing with Wine input.' >&2
fi
for arg do
    shift
    case "$arg" in
        /*) arg="$(windows "$arg")" ;;
    esac
    set -- "$@" "$arg"
done
vodka_exec_wine "$bin/vodka.exe" "$@"
