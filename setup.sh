#!/usr/bin/env bash
# ==============================================================================
# mpv-macos-anime — Automated Build & Configuration Installer
# VapourSynth R72 LTS + MVTools + libplacebo (Vulkan/Metal) + Anime4K + ModernZ
# ==============================================================================

set -euo pipefail

LOG_FILE="/tmp/mpv_install.log"
: > "$LOG_FILE"

if [ -d "/opt/homebrew/bin" ]; then
    BREW_PREFIX="/opt/homebrew"
elif [ -d "/usr/local/bin" ]; then
    BREW_PREFIX="/usr/local"
else
    printf "[ERROR] Homebrew is not installed (https://brew.sh).\n" >&2
    exit 1
fi

export PATH="$BREW_PREFIX/bin:$BREW_PREFIX/sbin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
export PKG_CONFIG_PATH="$BREW_PREFIX/lib/pkgconfig:$BREW_PREFIX/share/pkgconfig:${PKG_CONFIG_PATH:-}"
export CFLAGS="-I$BREW_PREFIX/include -O3"
export CXXFLAGS="-I$BREW_PREFIX/include -O3"
export LDFLAGS="-L$BREW_PREFIX/lib"

MPV_DIR="$HOME/.config/mpv"
SHADER_DIR="$MPV_DIR/shaders"
SCRIPT_DIR="$MPV_DIR/scripts"
OPTS_DIR="$MPV_DIR/script-opts"
FONT_DIR="$MPV_DIR/fonts"
CACHE_DIR="$MPV_DIR/cache"
BUILD_TMP="/tmp/mpv_clean_build"

# ------------------------------------------------------------------------------
# Terminal Progress Bar Helper (hides background task output, logs to $LOG_FILE)
# ------------------------------------------------------------------------------
run_task() {
    local label="$1"
    shift
    local width=28
    local pos=0

    "$@" >>"$LOG_FILE" 2>&1 &
    local pid=$!

    tput civis 2>/dev/null || true
    while kill -0 "$pid" 2>/dev/null; do
        pos=$(( (pos + 1) % (width + 1) ))
        local filled=""
        local empty=""
        for ((i=0; i<pos; i++)); do filled="${filled}#"; done
        for ((i=pos; i<width; i++)); do empty="${empty}-"; done
        printf "\r\033[K  [%-28s]  %s..." "${filled}${empty}" "$label"
        sleep 0.12
    done

    local status=0
    wait "$pid" || status=$?

    local full="############################"
    if [ "$status" -eq 0 ]; then
        printf "\r\033[K  [%s]  %s [OK]\n" "$full" "$label"
        tput cnorm 2>/dev/null || true
    else
        printf "\r\033[K  [FAILED                      ]  %s [ERROR]\n" "$label"
        tput cnorm 2>/dev/null || true
        printf "\n[ERROR] Task failed: %s. Last 20 lines of %s:\n" "$label" "$LOG_FILE" >&2
        tail -n 20 "$LOG_FILE" >&2
        exit "$status"
    fi
}

printf "\n==============================================================================\n"
printf "  mpv macOS Anime Setup (VapourSynth R72 + MVTools + Anime4K + ModernZ)\n"
printf "==============================================================================\n\n"

# ------------------------------------------------------------------------------
# Step 1: Homebrew Dependencies (visible output as requested)
# ------------------------------------------------------------------------------
printf "[1/7] Checking Homebrew dependencies...\n"
DEPS=(
    autoconf automake libtool pkg-config meson ninja cmake
    python3 cython zimg fftw ffmpeg libass little-cms2 luajit mujs
    uchardet molten-vk vulkan-headers vulkan-loader shaderc
)
for dep in "${DEPS[@]}"; do
    if ! brew list "$dep" >/dev/null 2>&1; then
        printf "  -> Installing %s via Homebrew...\n" "$dep"
        brew install "$dep"
    fi
done
printf "  [############################]  Homebrew dependencies verified [OK]\n\n"

PY_BIN="$BREW_PREFIX/bin/python3"
PY_VER=$($PY_BIN -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')
PY_SITE="$BREW_PREFIX/lib/python$PY_VER/site-packages"
mkdir -p "$PY_SITE"
export PYTHONPATH="$PY_SITE:${PYTHONPATH:-}"

# ------------------------------------------------------------------------------
# Step 2: Environment Reset
# ------------------------------------------------------------------------------
printf "[2/7] Preparing directories and cleaning old cache...\n"
clean_env() {
    killall mpv 2>/dev/null || true
    rm -rf "$MPV_DIR" "$BUILD_TMP" "$HOME/Library/Caches/io.mpv" "$HOME/.cache/mpv" 2>/dev/null || true
    mkdir -p "$MPV_DIR" "$SHADER_DIR" "$SCRIPT_DIR" "$OPTS_DIR" "$FONT_DIR" "$CACHE_DIR" "$BREW_PREFIX/lib/vapoursynth"
}
run_task "Resetting ~/.config/mpv and shader cache" clean_env
printf "\n"

# ------------------------------------------------------------------------------
# Step 3: Core Engine Compilation (VapourSynth R72, MVTools, libplacebo, mpv)
# ------------------------------------------------------------------------------
printf "[3/7] Building core video & motion engines...\n"

build_vapoursynth() {
    if ! pkg-config --exists vapoursynth-script 2>/dev/null; then
        rm -rf "$BUILD_TMP/vapoursynth" && mkdir -p "$BUILD_TMP"
        git clone --depth 1 --branch R72 https://github.com/vapoursynth/vapoursynth.git "$BUILD_TMP/vapoursynth"
        cd "$BUILD_TMP/vapoursynth"
        ./autogen.sh
        ./configure --prefix="$BREW_PREFIX" --with-plugindir="$BREW_PREFIX/lib/vapoursynth" --with-python_prefix="$BREW_PREFIX" PYTHON="$PY_BIN"
        make -j"$(sysctl -n hw.ncpu)"
        make install
        $PY_BIN -m pip install --break-system-packages --no-build-isolation --no-deps . 2>/dev/null || cp -Rf build/lib*/* "$PY_SITE/" 2>/dev/null || true
    fi
}
run_task "VapourSynth R72 LTS (libvapoursynth-script)" build_vapoursynth

build_mvtools() {
    if [ ! -f "$BREW_PREFIX/lib/vapoursynth/mvtools.dylib" ]; then
        rm -rf "$BUILD_TMP/mvtools" && mkdir -p "$BUILD_TMP"
        git clone --depth 1 https://github.com/dubhater/vapoursynth-mvtools.git "$BUILD_TMP/mvtools"
        cd "$BUILD_TMP/mvtools"
        $PY_BIN -c 'p="meson.build"; open(p,"w").write(open(p).read().replace("import vapoursynth as vs; print(vs.get_include())", "print(\"'$BREW_PREFIX'/include/vapoursynth\")"))'
        meson setup build --prefix="$BREW_PREFIX" --buildtype=release
        ninja -C build
        cp -f build/mvtools.dylib "$BREW_PREFIX/lib/vapoursynth/"
    fi
}
run_task "MVTools motion vector engine (mvtools.dylib)" build_mvtools

build_libplacebo() {
    if ! pkg-config --exists libplacebo 2>/dev/null; then
        rm -rf "$BUILD_TMP/libplacebo" && mkdir -p "$BUILD_TMP"
        git clone --depth 1 --recursive https://code.videolan.org/videolan/libplacebo.git "$BUILD_TMP/libplacebo"
        cd "$BUILD_TMP/libplacebo"
        meson setup build --prefix="$BREW_PREFIX" --buildtype=release -Dvulkan=enabled -Dshaderc=enabled -Dlcms=enabled -Dxxhash=disabled -Ddemos=false -Dtests=false
        ninja -C build
        ninja -C build install
    fi
}
run_task "libplacebo GPU renderer (Vulkan/Metal + shaderc)" build_libplacebo

build_mpv() {
    if ! "$BREW_PREFIX/bin/mpv" --vf=help 2>/dev/null | grep -qi "vapoursynth" || [ ! -d "/Applications/mpv.app" ]; then
        rm -rf "$BUILD_TMP/mpv" && mkdir -p "$BUILD_TMP"
        git clone --depth 1 https://github.com/mpv-player/mpv.git "$BUILD_TMP/mpv"
        cd "$BUILD_TMP/mpv"
        meson setup build --prefix="$BREW_PREFIX" --buildtype=release -Dlibmpv=true -Dlua=luajit -Dvapoursynth=enabled -Dvulkan=enabled -Dcoreaudio=enabled -Dcocoa=enabled -Dmacos-media-player=enabled -Dmacos-cocoa-cb=enabled
        ninja -C build
        ninja -C build install
        python3 TOOLS/osxbundle.py --skip-deps build/mpv
        rm -rf /Applications/mpv.app
        cp -Rf build/mpv.app /Applications/mpv.app
    fi

    if [ -d "/Applications/mpv.app/Contents/MacOS" ]; then
        if [ ! -f "/Applications/mpv.app/Contents/MacOS/mpv-bin" ] && [ -f "/Applications/mpv.app/Contents/MacOS/mpv" ]; then
            mv /Applications/mpv.app/Contents/MacOS/mpv /Applications/mpv.app/Contents/MacOS/mpv-bin
        fi
        cat << WRAPPER > /Applications/mpv.app/Contents/MacOS/mpv
#!/bin/sh
export PATH="$BREW_PREFIX/bin:$BREW_PREFIX/sbin:/usr/bin:/bin:/usr/sbin:/sbin:\$PATH"
export DYLD_FALLBACK_LIBRARY_PATH="$BREW_PREFIX/lib:\${DYLD_FALLBACK_LIBRARY_PATH:-}"
export PYTHONPATH="$PY_SITE:\${PYTHONPATH:-}"
export VAPOURSYNTH_CONF_PATH="$MPV_DIR/vapoursynth.conf"
exec "/Applications/mpv.app/Contents/MacOS/mpv-bin" "\$@"
WRAPPER
        chmod +x /Applications/mpv.app/Contents/MacOS/mpv
        /usr/libexec/PlistBuddy -c "Add :LSEnvironment dict" /Applications/mpv.app/Contents/Info.plist 2>/dev/null || true
        /usr/libexec/PlistBuddy -c "Add :LSEnvironment:PATH string $BREW_PREFIX/bin:$BREW_PREFIX/sbin:/usr/bin:/bin:/usr/sbin:/sbin" /Applications/mpv.app/Contents/Info.plist 2>/dev/null || \
        /usr/libexec/PlistBuddy -c "Set :LSEnvironment:PATH $BREW_PREFIX/bin:$BREW_PREFIX/sbin:/usr/bin:/bin:/usr/sbin:/sbin" /Applications/mpv.app/Contents/Info.plist
        /usr/libexec/PlistBuddy -c "Add :LSEnvironment:PYTHONPATH string $PY_SITE" /Applications/mpv.app/Contents/Info.plist 2>/dev/null || \
        /usr/libexec/PlistBuddy -c "Set :LSEnvironment:PYTHONPATH $PY_SITE" /Applications/mpv.app/Contents/Info.plist
        /usr/libexec/PlistBuddy -c "Add :LSEnvironment:VAPOURSYNTH_CONF_PATH string $MPV_DIR/vapoursynth.conf" /Applications/mpv.app/Contents/Info.plist 2>/dev/null || \
        /usr/libexec/PlistBuddy -c "Set :LSEnvironment:VAPOURSYNTH_CONF_PATH $MPV_DIR/vapoursynth.conf" /Applications/mpv.app/Contents/Info.plist
        codesign --force --deep --sign - /Applications/mpv.app 2>/dev/null || true
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/mpv.app 2>/dev/null || true
    fi
    cd "$HOME" && rm -rf "$BUILD_TMP"
}
run_task "mpv binary & signed /Applications/mpv.app bundle" build_mpv
printf "\n"

MPV_BIN="$BREW_PREFIX/bin/mpv"

# ------------------------------------------------------------------------------
# Step 4: VapourSynth MVTools Pipelines & Anime4K Shaders
# ------------------------------------------------------------------------------
printf "[4/7] Installing VapourSynth pipelines and Anime4K v4.0.1 shaders...\n"

install_shaders_and_vpy() {
    cat << EOF > "$MPV_DIR/vapoursynth.conf"
SystemPluginDir=$BREW_PREFIX/lib/vapoursynth
EOF

    for mult in 2.0 2.5 3.0; do
        fname=$(echo "$mult" | tr -d '.')
        cat << VPY > "$MPV_DIR/fg_${fname}.vpy"
import ctypes
import os
import vapoursynth as vs


def _optimal_threads():
    try:
        libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        val = ctypes.c_int(0)
        sz = ctypes.c_size_t(ctypes.sizeof(val))
        if libc.sysctlbyname(b"hw.perflevel0.logicalcpu", ctypes.byref(val), ctypes.byref(sz), None, 0) == 0 and val.value > 0:
            return max(4, min(val.value, 6))
    except Exception:
        pass
    return max(4, min(os.cpu_count() or 4, 6))


core = vs.core
core.num_threads = _optimal_threads()
core.max_cache_size = 256

if not hasattr(core, "mv"):
    for _p in ("$BREW_PREFIX/lib/vapoursynth/mvtools.dylib", "/opt/homebrew/lib/vapoursynth/mvtools.dylib", "/usr/local/lib/vapoursynth/mvtools.dylib"):
        if os.path.exists(_p):
            try:
                core.std.LoadPlugin(path=_p)
                break
            except Exception:
                pass

clip = video_in
mult = $mult

try:
    fps = float(container_fps) if container_fps else 23.976
except Exception:
    fps = 23.976
if fps <= 1.0:
    fps = 23.976

src_num = int(round(fps * 1000))
src_den = 1000
dst_num = int(round(src_num * mult))
dst_den = 1000

clip = core.std.AssumeFPS(clip, fpsnum=src_num, fpsden=src_den)

if clip.format.bits_per_sample > 8:
    clip = core.resize.Bilinear(clip, format=vs.YUV420P8)

blk_size = 16 if clip.width <= 1280 else 32
overlap = 4 if clip.width <= 1280 else 8

sup = core.mv.Super(clip, pel=1, sharp=1, rfilter=2, hpad=16, vpad=16)
bvec = core.mv.Analyse(sup, isb=True, blksize=blk_size, overlap=overlap, search=4, searchparam=1, badsad=1000, dct=0, chroma=False)
fvec = core.mv.Analyse(sup, isb=False, blksize=blk_size, overlap=overlap, search=4, searchparam=1, badsad=1000, dct=0, chroma=False)
clip = core.mv.BlockFPS(clip, sup, bvec, fvec, num=dst_num, den=dst_den, mode=3, thscd1=300, thscd2=105)

clip.set_output()
VPY
    done

    curl -fsSL --retry 3 -o /tmp/Anime4K.zip "https://github.com/bloc97/Anime4K/releases/download/v4.0.1/Anime4K_v4.0.zip"
    unzip -qo /tmp/Anime4K.zip -d "$SHADER_DIR"
    rm -f /tmp/Anime4K.zip
}
run_task "MVTools scripts (fg_20/25/30) & Anime4K GLSL" install_shaders_and_vpy
printf "\n"

# ------------------------------------------------------------------------------
# Step 5: ModernZ OSC & Thumbfast
# ------------------------------------------------------------------------------
printf "[5/7] Installing ModernZ UI and Thumbfast thumbnail engine...\n"

install_ui() {
    curl -fsSL --retry 3 -o /tmp/ModernZ.zip "https://github.com/Samillion/ModernZ/archive/refs/heads/main.zip"
    mkdir -p /tmp/modernz_extract
    unzip -qo /tmp/ModernZ.zip -d /tmp/modernz_extract
    find /tmp/modernz_extract -name "modernz.lua" -exec cp -f {} "$SCRIPT_DIR/" \;
    find /tmp/modernz_extract -name "*.ttf" -exec cp -f {} "$FONT_DIR/" \;
    mkdir -p "$HOME/Library/Fonts"
    cp -f "$FONT_DIR"/*.ttf "$HOME/Library/Fonts/" 2>/dev/null || true
    rm -rf /tmp/ModernZ.zip /tmp/modernz_extract

    $PY_BIN - "$SCRIPT_DIR/modernz.lua" << 'PYEOF'
import sys, re

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    code = f.read()

hook_lua = r"""
local _moon_icon = "m 0 0 m 24 24 m 15 3 b 9 3 4 8 4 14 b 4 19 8 22 14 22 b 18 22 21 20 22 17 b 17 18 12 15 12 9 b 12 6 13 4 15 3"
local _last_patched_elements = nil

local function _custom_patch_elements()
    if type(elements) ~= "table" or elements == _last_patched_elements then return end
    _last_patched_elements = elements
    for k, el in pairs(elements) do
        if type(el) == "table" and type(el.eventresponder) == "table" then
            local ename = tostring(el.name or k):lower()
            if ename == "title" or ename == "windowtitle" then
                el.eventresponder = {}
                el.tooltipF = nil
            elseif ename == "audio_track" or ename == "sub_track" or ename == "playlist" then
                el.visible = true
                el.enabled = true
                el.off = false
            elseif ename == "vol_ctrl" or ename == "volumebar" then
                el.visible = true
            elseif ename:find("speed") then
                el.visible = true
                el.eventresponder["mbtn_left_up"] = function()
                    mp.commandv("script-message", "toggle-speed-slider")
                end
                el.eventresponder["mbtn_left_down"] = nil
                el.eventresponder["mbtn_right_up"] = function()
                    mp.set_property_number("speed", 1.0)
                    mp.osd_message("Speed: 1.00×", 1.2)
                end
            elseif ename == "info" or ename == "tog_info" then
                el.visible = true
                el.content = function()
                    local vf = mp.get_property("vf", "")
                    local shd = mp.get_property("glsl-shaders", "")
                    if vf and vf:find("vapoursynth") then
                        return "{\\fnHelvetica Neue\\b1\\fs16\\bord0\\shad0\\1c&H3282FF&}FG{\\r}"
                    elseif shd and shd ~= "" then
                        return "{\\fnHelvetica Neue\\b1\\fs16\\bord0\\shad0\\1c&H3282FF&}4K{\\r}"
                    end
                    return "{\\fnHelvetica Neue\\b1\\fs16\\bord0\\shad0}4K"
                end
                el.tooltipF = function()
                    local vf = mp.get_property("vf", "")
                    local shd = mp.get_property("glsl-shaders", "")
                    if vf and vf:find("vapoursynth") then
                        return "FrameGen + Anime4K: ON  ·  Right-Click: Disable"
                    elseif shd and shd ~= "" then
                        return "Anime4K: ON  ·  Right-Click: Toggle FrameGen"
                    end
                    return "FrameGen & Anime4K  ·  Right-Click: Quick Toggle"
                end
                el.eventresponder["mbtn_left_up"] = function()
                    mp.commandv("script-message", "toggle-shader-menu")
                end
                el.eventresponder["mbtn_right_up"] = function()
                    mp.commandv("script-message", "quick-toggle-fg")
                end
            elseif ename:find("screenshot") or ename == "sh_btn" then
                el.visible = true
                el.content = function()
                    local af = mp.get_property("af", "")
                    if af and af:find("dynaudnorm") then
                        return "{\\p1\\bord0\\shad0\\1c&H99D334&}" .. _moon_icon .. "{\\p0}"
                    end
                    return "{\\p1\\bord0\\shad0}" .. _moon_icon .. "{\\p0}"
                end
                el.tooltipF = function()
                    local af = mp.get_property("af", "")
                    if af and af:find("dynaudnorm") then
                        return "Night Audio Mode: ON  ·  Right-Click: Screenshot"
                    end
                    return "Night Audio Mode: OFF  ·  Right-Click: Screenshot"
                end
                el.eventresponder["mbtn_left_up"] = function()
                    mp.commandv("script-message", "toggle-night-mode")
                end
                el.eventresponder["mbtn_right_up"] = function()
                    mp.commandv("osd-msg", "screenshot", "video")
                end
                el.eventresponder["mbtn_left_down"] = nil
            end
        end
    end
end
"""

m = re.search(r'^(local\s+)?function\s+render_elements\s*\([^\)]*\)', code, re.M)
if m:
    idx = m.start()
    end_line = code.find("\n", idx) + 1
    code = code[:idx] + hook_lua + "\n" + code[idx:end_line] + "    _custom_patch_elements()\n" + code[end_line:]
else:
    code = code + "\n" + hook_lua + "\nmp.add_periodic_timer(0.25, _custom_patch_elements)\n"

mouse_hook_lua = r"""
local _global_last_mx, _global_last_my = nil, nil
mp.observe_property("mouse-pos", "native", function(_, pos)
    if type(pos) ~= "table" or not pos.hover then return end
    if _global_last_mx ~= nil and (pos.x ~= _global_last_mx or pos.y ~= _global_last_my) then
        state.mouse_in_window = true
        if state.enabled and not state.idle_active then
            show_osc()
            if window_controls_enabled() then show_wc() end
            refresh_input_area()
        end
    end
    _global_last_mx, _global_last_my = pos.x, pos.y
end)
"""
code = code + "\n" + mouse_hook_lua

with open(path, "w", encoding="utf-8") as f:
    f.write(code)
PYEOF

    cat << 'EOF' > "$OPTS_DIR/modernz.conf"
window_controls=no
show_window_title=yes
windowcontrols_independent=no
truncate_title=yes
deadzonesize=0
deadzone_hide=timeout
minmousemove=0
hidetimeout=1800
fadeduration=160
fade_blur_strength=35
window_fade_blur_strength=35

hover_effect=color,box
button_hover_size=108
hover_effect_color=#FF8232
seekbarfg_color=#FF8232

title_mbtn_left_command=ignore
title_mbtn_right_command=ignore
title_mbtn_mid_command=ignore

chapter_title_mbtn_left_command=script-message toggle-chapter-menu
chapter_prev_mbtn_right_command=script-message toggle-chapter-menu
chapter_next_mbtn_right_command=script-message toggle-chapter-menu
playlist_mbtn_left_command=script-message toggle-playlist-menu
playlist_mbtn_right_command=script-message toggle-playlist-menu
audio_track_mbtn_left_command=script-message toggle-audio-menu
sub_track_mbtn_left_command=script-message toggle-sub-menu
info_mbtn_left_command=script-message toggle-shader-menu
speed_mbtn_left_command=script-message toggle-speed-slider
speed_mbtn_right_command=no-osd set speed 1.0
screenshot_mbtn_left_command=script-message toggle-night-mode
fullscreen_mbtn_left_command=cycle fullscreen
fullscreen_mbtn_right_command=script-message toggle-max-window

chapter_skip_buttons=yes
track_nextprev_buttons=yes
jump_buttons=yes
subtitles_button=yes
audio_tracks_button=yes
speed_button=yes
screenshot_button=yes
info_button=yes
fullscreen_button=yes
loop_button=no
ontop_button=yes
volume_control=yes
EOF

    curl -fsSL --retry 3 -o /tmp/thumbfast.zip "https://github.com/po5/thumbfast/archive/refs/heads/master.zip"
    mkdir -p /tmp/thumbfast_extract
    unzip -qo /tmp/thumbfast.zip -d /tmp/thumbfast_extract
    find /tmp/thumbfast_extract -name "thumbfast.lua" -exec cp -f {} "$SCRIPT_DIR/" \;
    rm -rf /tmp/thumbfast.zip /tmp/thumbfast_extract

    cat << EOF > "$OPTS_DIR/thumbfast.conf"
mpv_path=$MPV_BIN
network=yes
hwdec=yes
direct_io=yes
max_height=180
max_width=320
EOF
}
run_task "ModernZ UI, custom buttons & Thumbfast" install_ui
printf "\n"

# ------------------------------------------------------------------------------
# Step 6: Lua Controllers & Configuration Files
# ------------------------------------------------------------------------------
printf "[6/7] Generating Lua controllers and mpv configuration...\n"

install_configs() {
    cat << 'EOF' > "$SCRIPT_DIR/framegen_menu.lua"
local mp = require 'mp'
local assdraw = require 'mp.assdraw'

-- =============================================================================
-- MVTools FrameGen + Anime4K Controller & Popover Menu Engine
-- =============================================================================

local fg_mult = 2.0
local current_profile = "off"
local fps_active = false
local fps_timer = nil
local pip_active = false
local max_win_active = false
local night_mode = false

local ov = mp.create_osd_overlay("ass-events")
local menu_open = false
local menu_kind = nil -- "shader" | "sub" | "audio" | "chapter" | "playlist"
local menu_title = ""
local menu_anchor = "right"
local menu_rows = {}
local selected_row = 1
local scroll_top = 1
local close_hovered = false
local idle_timer = nil
local last_interact = 0
local last_outside_close = 0
local last_closed_kind = nil

-- Anime4K Medium (Restore M + Upscale M) calibré pour MacBook Air M5 en FrameGen
local SHADER_FG   = "~~/shaders/Anime4K_Clamp_Highlights.glsl:~~/shaders/Anime4K_Restore_CNN_M.glsl:~~/shaders/Anime4K_Upscale_CNN_x2_M.glsl:~~/shaders/Anime4K_AutoDownscalePre_x2.glsl"
local SHADER_HIGH = "~~/shaders/Anime4K_Clamp_Highlights.glsl:~~/shaders/Anime4K_Restore_CNN_M.glsl:~~/shaders/Anime4K_Upscale_CNN_x2_L.glsl:~~/shaders/Anime4K_AutoDownscalePre_x2.glsl"
local SHADER_MID  = "~~/shaders/Anime4K_Clamp_Highlights.glsl:~~/shaders/Anime4K_Restore_CNN_M.glsl:~~/shaders/Anime4K_Upscale_CNN_x2_M.glsl:~~/shaders/Anime4K_AutoDownscalePre_x2.glsl"
local SHADER_LOW  = "~~/shaders/Anime4K_Clamp_Highlights.glsl:~~/shaders/Anime4K_Restore_CNN_S.glsl:~~/shaders/Anime4K_Upscale_CNN_x2_S.glsl:~~/shaders/Anime4K_AutoDownscalePre_x2.glsl"
local SHADER_DEN  = "~~/shaders/Anime4K_Clamp_Highlights.glsl:~~/shaders/Anime4K_Restore_CNN_M.glsl"

local PROFILE_LABELS = {
    ["fg_2"]   = "MVTools ×2.0 + Anime4K M",
    ["fg_2.5"] = "MVTools ×2.5 + Anime4K M",
    ["fg_3"]   = "MVTools ×3.0 + Anime4K M",
    ["high"]   = "Anime4K High (FrameGen OFF)",
    ["mid"]    = "Anime4K Balanced (FrameGen OFF)",
    ["low"]    = "Anime4K Fast (FrameGen OFF)",
    ["den"]    = "Anime4K Denoise (FrameGen OFF)",
    ["off"]    = "Native (FrameGen & Shaders OFF)",
}

local function esc_ass(str)
    if not str then return "" end
    local s = tostring(str):gsub("\r", ""):gsub("\n", " ")
    s = s:gsub("\\", "\\\\"):gsub("{", "\\{"):gsub("}", "\\}")
    return s
end

local function truncate_utf8(s, max_chars)
    if not s then return "" end
    local count = 0
    local pos = 1
    local len = #s
    while pos <= len do
        count = count + 1
        if count > max_chars then
            return s:sub(1, pos - 1) .. "…"
        end
        local b = s:byte(pos)
        local step = (b >= 0xF0 and 4) or (b >= 0xE0 and 3) or (b >= 0xC0 and 2) or 1
        pos = pos + step
    end
    return s
end

local function format_timestamp(sec)
    if not sec or sec < 0 then return "0:00" end
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = math.floor(sec % 60)
    if h > 0 then
        return string.format("%d:%02d:%02d", h, m, s)
    end
    return string.format("%d:%02d", m, s)
end

-- -----------------------------------------------------------------------------
-- Video & Audio Pipeline Switching
-- -----------------------------------------------------------------------------

local function sync_active_state()
    local s = mp.get_property("glsl-shaders", "") or ""
    local vf = mp.get_property("vf", "") or ""
    local af = mp.get_property("af", "") or ""
    night_mode = (af:find("dynaudnorm") ~= nil)

    if vf:find("vapoursynth") then
        if math.abs(fg_mult - 2.5) < 0.05 then
            current_profile = "fg_2.5"
        elseif math.abs(fg_mult - 3.0) < 0.05 then
            current_profile = "fg_3"
        else
            current_profile = "fg_2"
        end
    elseif s == "" then
        current_profile = "off"
    elseif s:find("Upscale_CNN_x2_L") then
        current_profile = "high"
    elseif s:find("Upscale_CNN_x2_M") then
        current_profile = "mid"
    elseif s:find("Upscale_CNN_x2_S") or s:find("Upscale_Denoise_CNN_x2_S") then
        current_profile = "low"
    elseif s:find("Restore_CNN_M") then
        current_profile = "den"
    end
end

local function apply_fg(mult)
    fg_mult = mult
    local suffix = "20"
    if math.abs(mult - 2.5) < 0.05 then
        current_profile = "fg_2.5"
        suffix = "25"
    elseif math.abs(mult - 3.0) < 0.05 then
        current_profile = "fg_3"
        suffix = "30"
    else
        current_profile = "fg_2"
        suffix = "20"
    end

    mp.set_property("hwdec", "videotoolbox-copy")
    mp.set_property_bool("deband", true)
    mp.set_property("scale", "spline36")
    mp.set_property("cscale", "spline36")
    mp.set_property("dscale", "mitchell")

    local vpy_path = mp.command_native({"expand-path", string.format("~~/fg_%s.vpy", suffix)})
    mp.set_property("vf", string.format("vapoursynth=file=%s:buffered-frames=8:concurrent-frames=4", vpy_path))
    mp.commandv("no-osd", "change-list", "glsl-shaders", "set", SHADER_FG)

    -- Resync automatique audio/vidéo
    mp.add_timeout(0.05, function()
        mp.commandv("seek", "0", "relative+exact")
    end)

    local src_fps = mp.get_property_number("container-fps", 23.976) or 23.976
    local target = src_fps * mult
    mp.osd_message(string.format("MVTools FrameGen ×%.1f + Anime4K M (%.2f FPS)", mult, target), 2.0)
end

local function apply_shader_only(id, shaders, label)
    local had_vf = (mp.get_property("vf", "") or ""):find("vapoursynth") ~= nil
    current_profile = id
    mp.set_property("vf", "")
    mp.set_property("hwdec", "videotoolbox")
    mp.set_property_bool("deband", id ~= "off")
    mp.set_property("scale", "spline36")
    mp.set_property("cscale", "spline36")
    mp.set_property("dscale", "mitchell")

    if shaders == "" then
        mp.commandv("no-osd", "change-list", "glsl-shaders", "clr", "")
    else
        mp.commandv("no-osd", "change-list", "glsl-shaders", "set", shaders)
    end

    if had_vf then
        mp.add_timeout(0.05, function()
            mp.commandv("seek", "0", "relative+exact")
        end)
    end

    mp.osd_message(label, 1.8)
end

local render_menu

local function toggle_night_mode()
    sync_active_state()
    night_mode = not night_mode
    if night_mode then
        mp.set_property("af", "lavfi=[dynaudnorm=f=150:g=13:p=0.90:m=5]")
        mp.osd_message("Night Audio Mode: ON (Dynamic Normalization)", 1.8)
    else
        mp.set_property("af", "")
        mp.osd_message("Night Audio Mode: OFF", 1.8)
    end
    if menu_open then render_menu(true) end
end

mp.register_script_message("toggle-night-mode", toggle_night_mode)

mp.register_script_message("quick-toggle-fg", function()
    sync_active_state()
    if current_profile == "fg_2" or current_profile == "fg_2.5" or current_profile == "fg_3" then
        apply_shader_only("off", "", "Shaders & FrameGen: OFF")
    else
        apply_fg(2.5)
    end
    if menu_open then render_menu(true) end
end)

local profile_actions = {
    ["fg_2"]   = function() apply_fg(2.0) end,
    ["fg_2.5"] = function() apply_fg(2.5) end,
    ["fg_3"]   = function() apply_fg(3.0) end,
    ["high"]   = function() apply_shader_only("high", SHADER_HIGH, "Anime4K: High (CNN_L)") end,
    ["mid"]    = function() apply_shader_only("mid",  SHADER_MID,  "Anime4K: Balanced (CNN_M)") end,
    ["low"]    = function() apply_shader_only("low",  SHADER_LOW,  "Anime4K: Fast (CNN_S)") end,
    ["den"]    = function() apply_shader_only("den",  SHADER_DEN,  "Anime4K: Denoise & Restore") end,
    ["off"]    = function() apply_shader_only("off",  "",          "Shaders & FrameGen: OFF") end,
}

mp.register_script_message("set-profile", function(prof)
    local fn = profile_actions[prof]
    if fn then
        fn()
        if menu_open then render_menu(true) end
    end
end)

-- -----------------------------------------------------------------------------
-- Menu Data Builders (FrameGen/Shaders, Subtitles, Audio, Chapters, Playlist)
-- -----------------------------------------------------------------------------

local function build_shader_rows()
    sync_active_state()
    return "FrameGen & Anime4K", "right", {
        { kind = "section", label = "MOTION INTERPOLATION (MVTOOLS + ANIME4K M)" },
        { kind = "item", id = "fg_2",   label = "FrameGen ×2.0 (48 FPS) + Anime4K M", badge = "Ctrl+1", active = (current_profile == "fg_2"),   action = profile_actions["fg_2"] },
        { kind = "item", id = "fg_2.5", label = "FrameGen ×2.5 (60 FPS) + Anime4K M", badge = "Ctrl+6", active = (current_profile == "fg_2.5"), action = profile_actions["fg_2.5"] },
        { kind = "item", id = "fg_3",   label = "FrameGen ×3.0 (72 FPS) + Anime4K M", badge = "Ctrl+7", active = (current_profile == "fg_3"),   action = profile_actions["fg_3"] },

        { kind = "section", label = "ANIME4K UPSCALING (NATIVE FPS)" },
        { kind = "item", id = "high",   label = "Anime4K: High (CNN Large)",          badge = "Ctrl+2", active = (current_profile == "high"),   action = profile_actions["high"] },
        { kind = "item", id = "mid",    label = "Anime4K: Balanced (CNN Medium)",     badge = "Ctrl+3", active = (current_profile == "mid"),    action = profile_actions["mid"] },
        { kind = "item", id = "low",    label = "Anime4K: Fast (CNN Small)",          badge = "Ctrl+4", active = (current_profile == "low"),    action = profile_actions["low"] },
        { kind = "item", id = "den",    label = "Anime4K: Denoise & Restore",         badge = "Ctrl+5", active = (current_profile == "den"),    action = profile_actions["den"] },
        { kind = "item", id = "off",    label = "Disable Shaders & FrameGen",         badge = "Ctrl+0", active = (current_profile == "off"),    action = profile_actions["off"] },

        { kind = "section", label = "AUDIO & TELEMETRY" },
        { kind = "item", id = "night",  label = "Night Audio Mode (Dynaudnorm)",      badge = night_mode and "ON" or "D",          active = night_mode, toggle_style = true, keep_open = true, action = toggle_night_mode },
        { kind = "item", id = "fps",    label = "FPS, Drops & GPU Telemetry",         badge = fps_active and "ON" or "Ctrl+9",     active = fps_active, toggle_style = true, keep_open = true, action = function() mp.commandv("script-message", "toggle-fps") end },
    }
end

local function build_sub_rows()
    local tracks = mp.get_property_native("track-list") or {}
    local cur_sid = mp.get_property_native("sid")
    local rows = {
        {
            kind = "item",
            label = "Disable Subtitles",
            badge = "OFF",
            active = (cur_sid == false or cur_sid == nil),
            action = function()
                mp.set_property("sid", "no")
                mp.osd_message("Subtitles: Disabled", 1.5)
            end
        }
    }
    local sub_count = 0
    for _, tr in ipairs(tracks) do
        if tr.type == "sub" then
            sub_count = sub_count + 1
            local id = tr.id
            local lang = (tr.lang and tr.lang ~= "") and tr.lang:upper() or nil
            local codec = (tr.codec and tr.codec ~= "") and tr.codec:upper():gsub("SUBRIP", "SRT"):gsub("HDMV_PGS_SUBTITLE", "PGS") or nil
            local title = (tr.title and tr.title ~= "") and tr.title or ("Subtitle Track #" .. tostring(id))
            if tr.forced and not title:lower():find("forc") then
                title = title .. " (Forced)"
            end
            local badge_parts = {}
            if lang then table.insert(badge_parts, lang) end
            if codec then table.insert(badge_parts, codec) end
            local badge = #badge_parts > 0 and table.concat(badge_parts, " · ") or ("#" .. tostring(id))
            table.insert(rows, {
                kind = "item",
                label = truncate_utf8(title, 36),
                badge = badge,
                active = (cur_sid == id),
                action = function()
                    mp.set_property_number("sid", id)
                    mp.osd_message("Subtitles: " .. title, 1.5)
                end
            })
        end
    end
    if sub_count == 0 then
        table.insert(rows, { kind = "section", label = "NO SUBTITLE TRACKS AVAILABLE" })
    end
    return "Subtitles", "left", rows
end

local function build_audio_rows()
    sync_active_state()
    local tracks = mp.get_property_native("track-list") or {}
    local cur_aid = mp.get_property_native("aid")
    local rows = {}
    for _, tr in ipairs(tracks) do
        if tr.type == "audio" then
            local id = tr.id
            local lang = (tr.lang and tr.lang ~= "") and tr.lang:upper() or nil
            local ch = tr["demux-channel-count"]
            local ch_str = ch and (ch == 2 and "2.0" or (ch == 6 and "5.1" or (ch == 8 and "7.1" or (tostring(ch) .. "ch")))) or nil
            local title = (tr.title and tr.title ~= "") and tr.title or ("Audio Track #" .. tostring(id))
            local badge_parts = {}
            if lang then table.insert(badge_parts, lang) end
            if ch_str then table.insert(badge_parts, ch_str) end
            local badge = #badge_parts > 0 and table.concat(badge_parts, " · ") or ("#" .. tostring(id))
            table.insert(rows, {
                kind = "item",
                label = truncate_utf8(title, 36),
                badge = badge,
                active = (cur_aid == id),
                action = function()
                    mp.set_property_number("aid", id)
                    mp.osd_message("Audio: " .. title, 1.5)
                end
            })
        end
    end
    if #rows == 0 then
        table.insert(rows, { kind = "section", label = "NO AUDIO TRACKS AVAILABLE" })
    end
    table.insert(rows, { kind = "section", label = "AUDIO ENHANCEMENT" })
    table.insert(rows, {
        kind = "item",
        label = "Night Audio Mode (Voice / Loudness Norm)",
        badge = night_mode and "ON" or "OFF",
        active = night_mode,
        toggle_style = true,
        keep_open = true,
        action = toggle_night_mode
    })
    return "Audio Tracks", "left", rows
end

local function build_chapter_rows()
    local chapters = mp.get_property_native("chapter-list") or {}
    local cur_ch = (mp.get_property_number("chapter", -1) or -1) + 1
    local rows = {}
    if #chapters == 0 then
        table.insert(rows, { kind = "section", label = "NO CHAPTERS IN CURRENT MEDIA" })
    else
        for i, ch in ipairs(chapters) do
            local idx = i - 1
            local title = (ch.title and ch.title ~= "") and ch.title or string.format("Chapter %d", i)
            table.insert(rows, {
                kind = "item",
                label = truncate_utf8(string.format("%d.  %s", i, title), 38),
                badge = format_timestamp(ch.time or 0),
                active = (i == cur_ch),
                action = function()
                    mp.set_property_number("chapter", idx)
                end
            })
        end
    end
    return "Chapters", "left", rows
end

local function build_playlist_rows()
    local pl = mp.get_property_native("playlist") or {}
    local cur_pos = (mp.get_property_number("playlist-pos", 0) or 0) + 1
    local rows = {}
    if #pl == 0 then
        table.insert(rows, { kind = "section", label = "PLAYLIST EMPTY" })
    else
        for i, entry in ipairs(pl) do
            local idx = i - 1
            local name = entry.title
            if not name or name == "" then
                name = (entry.filename or ""):match("([^/\\]+)$") or ("Item #" .. tostring(i))
            end
            table.insert(rows, {
                kind = "item",
                label = truncate_utf8(name, 40),
                badge = string.format("%d/%d", i, #pl),
                active = (i == cur_pos) or (entry.current == true),
                action = function()
                    mp.set_property_number("playlist-pos", idx)
                end
            })
        end
    end
    return "Playlist", "left", rows
end

local builders = {
    shader   = build_shader_rows,
    sub      = build_sub_rows,
    audio    = build_audio_rows,
    chapter  = build_chapter_rows,
    playlist = build_playlist_rows,
}

-- -----------------------------------------------------------------------------
-- Layout, Geometry & ASS Popover Rendering
-- -----------------------------------------------------------------------------

local MAX_VISIBLE_ROWS = 13
local HEADER_H = 44
local PAD_BOTTOM = 10

local function row_height(r)
    return (r.kind == "section") and 26 or 32
end

local function compute_visible_slice()
    local total = #menu_rows
    if total <= MAX_VISIBLE_ROWS then
        scroll_top = 1
        return 1, total
    end
    if selected_row < scroll_top then
        scroll_top = selected_row
    elseif selected_row > scroll_top + MAX_VISIBLE_ROWS - 1 then
        scroll_top = selected_row - MAX_VISIBLE_ROWS + 1
    end
    scroll_top = math.max(1, math.min(scroll_top, total - MAX_VISIBLE_ROWS + 1))
    return scroll_top, math.min(total, scroll_top + MAX_VISIBLE_ROWS - 1)
end

local function get_menu_geometry()
    local real_w, real_h = mp.get_osd_size()
    if not real_w or real_w == 0 or not real_h or real_h == 0 then
        real_w, real_h = 1280, 800
    end
    local h = 920
    local w = math.floor(real_w * (h / real_h))
    local bw = (menu_kind == "shader") and 430 or 410

    local r_start, r_end = compute_visible_slice()
    local content_h = 0
    for i = r_start, r_end do
        content_h = content_h + row_height(menu_rows[i])
    end
    local bh = HEADER_H + content_h + PAD_BOTTOM

    local bx
    if menu_anchor == "left" then
        bx = math.min(28, math.max(16, w - bw - 16))
    else
        bx = math.max(16, w - bw - 28)
    end
    local by = math.max(18, h - bh - 92)

    return w, h, bx, by, bw, bh, r_start, r_end, real_w, real_h
end

local function get_virtual_mouse()
    local mx, my = mp.get_mouse_pos()
    local w, h, _, _, _, _, _, _, real_w, real_h = get_menu_geometry()
    return mx * (w / real_w), my * (h / real_h)
end

local function is_mouse_near_menu()
    local mx, my = get_virtual_mouse()
    local _, h, bx, by, bw, _ = get_menu_geometry()
    local pad_x = 55
    return (mx >= bx - pad_x and mx <= bx + bw + pad_x and my >= by - 35 and my <= h)
end

local function hit_test_close_btn(mx, my, bx, by, bw)
    local cx1 = bx + bw - 36
    local cy1 = by + 9
    return (mx >= cx1 and mx <= cx1 + 26 and my >= cy1 and my <= cy1 + 26)
end

local function hit_test_row(mx, my, bx, by, bw, r_start, r_end)
    if mx < bx + 6 or mx > bx + bw - 6 then return nil end
    local cur_y = by + HEADER_H
    for i = r_start, r_end do
        local rh = row_height(menu_rows[i])
        if my >= cur_y and my < cur_y + rh then
            if menu_rows[i].kind == "item" then
                return i
            end
            return nil
        end
        cur_y = cur_y + rh
    end
    return nil
end

render_menu = function(rebuild_data)
    if not menu_open or not menu_kind then
        ov:remove()
        return
    end
    if rebuild_data and builders[menu_kind] then
        menu_title, menu_anchor, menu_rows = builders[menu_kind]()
    end

    local w, h, bx, by, bw, bh, r_start, r_end = get_menu_geometry()
    local ass = assdraw.ass_new()

    -- Drop shadow
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\blur7\\1c&H000000&\\1a&H88&}", bx + 2, by + 5))
    ass:draw_start()
    ass:round_rect_cw(0, 0, bw, bh, 12)
    ass:draw_stop()

    -- Card body (#141418, border #32323D)
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\bord1.1\\shad0\\1c&H181414&\\1a&H0A&\\3c&H3D3232&}", bx, by))
    ass:draw_start()
    ass:round_rect_cw(0, 0, bw, bh, 12)
    ass:draw_stop()

    -- Header title
    ass:new_event()
    ass:append(string.format("{\\an4\\pos(%d,%d)\\fnHelvetica Neue\\fs16\\b1\\bord0\\shad0\\1c&HF7F5F5&}%s", bx + 18, by + 22, esc_ass(menu_title)))

    -- Close button [×]
    local cbx, cby = bx + bw - 35, by + 10
    if close_hovered then
        ass:new_event()
        ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H343030&}", cbx, cby))
        ass:draw_start()
        ass:round_rect_cw(0, 0, 24, 24, 6)
        ass:draw_stop()
    end
    ass:new_event()
    ass:append(string.format("{\\an5\\pos(%d,%d)\\fnHelvetica Neue\\fs17\\b1\\bord0\\shad0\\1c%s}×",
        cbx + 12, cby + 11, close_hovered and "&HF7F5F5&" or "&H9A9494&"))

    -- Header divider
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H2E2828&}", bx + 14, by + HEADER_H - 3))
    ass:draw_start()
    ass:rect_cw(0, 0, bw - 28, 1)
    ass:draw_stop()

    -- Rows
    local cur_y = by + HEADER_H
    local right_pad = (#menu_rows > MAX_VISIBLE_ROWS) and 22 or 16

    for i = r_start, r_end do
        local row = menu_rows[i]
        local rh = row_height(row)

        if row.kind == "section" then
            if i > r_start then
                ass:new_event()
                ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H2A2525&}", bx + 14, cur_y + 4))
                ass:draw_start()
                ass:rect_cw(0, 0, bw - 28, 1)
                ass:draw_stop()
            end
            ass:new_event()
            ass:append(string.format("{\\an4\\pos(%d,%d)\\fnHelvetica Neue\\fs11\\b1\\bord0\\shad0\\1c&H8E8282&}%s",
                bx + 18, cur_y + rh - 8, esc_ass(row.label)))
        else
            local is_sel = (i == selected_row)
            local is_act = (row.active == true)
            local accent_col = row.toggle_style and "&H99D334&" or "&H3282FF&"

            if is_sel then
                local hover_fill = is_act and (row.toggle_style and "&H242F1E&" or "&H1D2430&") or "&H2E2828&"
                ass:new_event()
                ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c%s}", bx + 8, cur_y + 2, hover_fill))
                ass:draw_start()
                ass:round_rect_cw(0, 0, bw - 8 - right_pad + 6, rh - 4, 7)
                ass:draw_stop()
            end

            local dot_x = bx + 20
            local dot_y = cur_y + math.floor(rh / 2)
            if is_act then
                ass:new_event()
                ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c%s}", dot_x - 4, dot_y - 4, accent_col))
                ass:draw_start()
                ass:round_rect_cw(0, 0, 8, 8, 4)
                ass:draw_stop()
            else
                ass:new_event()
                ass:append(string.format("{\\an7\\pos(%d,%d)\\bord1.1\\shad0\\1a&HFF&\\3c&H585050&}", dot_x - 4, dot_y - 4))
                ass:draw_start()
                ass:round_rect_cw(0, 0, 8, 8, 4)
                ass:draw_stop()
            end

            local txt_col = is_act and "&HFFFFFF&" or (is_sel and "&HF5F3F3&" or "&HD2CCCC&")
            ass:new_event()
            ass:append(string.format("{\\an4\\pos(%d,%d)\\fnHelvetica Neue\\fs14\\b%d\\bord0\\shad0\\1c%s}%s",
                bx + 36, dot_y, is_act and 1 or 0, txt_col, esc_ass(row.label)))

            if row.badge and row.badge ~= "" then
                local b_str = esc_ass(row.badge)
                local b_col = is_act and accent_col or (is_sel and "&HC8C2C2&" or "&H8E8686&")
                ass:new_event()
                ass:append(string.format("{\\an6\\pos(%d,%d)\\fnHelvetica Neue\\fs12\\b%d\\bord0\\shad0\\1c%s}%s",
                    bx + bw - right_pad, dot_y, is_act and 1 or 0, b_col, b_str))
            end
        end

        cur_y = cur_y + rh
    end

    -- Scrollbar thumb when list overflows
    if #menu_rows > MAX_VISIBLE_ROWS then
        local track_y = by + HEADER_H + 4
        local track_h = bh - HEADER_H - PAD_BOTTOM - 8
        local thumb_h = math.max(24, math.floor(track_h * (MAX_VISIBLE_ROWS / #menu_rows)))
        local max_scroll = #menu_rows - MAX_VISIBLE_ROWS
        local frac = (scroll_top - 1) / math.max(1, max_scroll)
        local thumb_y = track_y + math.floor((track_h - thumb_h) * frac)

        ass:new_event()
        ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H585252&}", bx + bw - 9, thumb_y))
        ass:draw_start()
        ass:round_rect_cw(0, 0, 4, thumb_h, 2)
        ass:draw_stop()
    end

    ov.res_x = w
    ov.res_y = h
    ov.data = ass.text
    ov:update()
end

-- -----------------------------------------------------------------------------
-- Menu Lifecycle & Input Bindings
-- -----------------------------------------------------------------------------

local close_menu

local function step_selection(dir)
    if #menu_rows == 0 then return end
    local n = #menu_rows
    local idx = selected_row
    for _ = 1, n do
        idx = ((idx - 1 + dir) % n) + 1
        if menu_rows[idx].kind == "item" then
            selected_row = idx
            break
        end
    end
end

local function scroll_wheel(dir)
    if #menu_rows <= MAX_VISIBLE_ROWS then
        step_selection(dir)
    else
        scroll_top = math.max(1, math.min(#menu_rows - MAX_VISIBLE_ROWS + 1, scroll_top + dir * 2))
        if selected_row < scroll_top then
            selected_row = scroll_top
            if menu_rows[selected_row] and menu_rows[selected_row].kind ~= "item" then
                step_selection(1)
            end
        elseif selected_row > scroll_top + MAX_VISIBLE_ROWS - 1 then
            selected_row = scroll_top + MAX_VISIBLE_ROWS - 1
            if menu_rows[selected_row] and menu_rows[selected_row].kind ~= "item" then
                step_selection(-1)
            end
        end
    end
    last_interact = mp.get_time()
    render_menu(false)
end

local function open_menu_by_kind(kind)
    local now = mp.get_time()
    if not menu_open and last_closed_kind == kind and (now - last_outside_close) < 0.22 then
        return
    end
    if menu_open and menu_kind == kind then
        close_menu(false)
        return
    end

    mp.commandv("script-message", "close-other-menus", "popover")

    local builder = builders[kind]
    if not builder then return end

    menu_kind = kind
    menu_title, menu_anchor, menu_rows = builder()
    close_hovered = false
    scroll_top = 1
    selected_row = 1

    local found_active = false
    for i, r in ipairs(menu_rows) do
        if r.kind == "item" and r.active then
            selected_row = i
            found_active = true
            break
        end
    end
    if not found_active then
        for i, r in ipairs(menu_rows) do
            if r.kind == "item" then
                selected_row = i
                break
            end
        end
    end

    menu_open = true
    last_interact = now
    render_menu(false)

    if idle_timer then idle_timer:kill() end
    idle_timer = mp.add_periodic_timer(0.25, function()
        if not menu_open then return end
        if is_mouse_near_menu() then
            last_interact = mp.get_time()
        elseif (mp.get_time() - last_interact) >= 4.5 then
            close_menu(false)
        end
    end)

    mp.add_timeout(0.04, function()
        if not menu_open then return end

        mp.add_forced_key_binding("MBTN_LEFT", "pop-click", function(ev)
            if ev.event == "down" or ev.event == "press" then
                local mx, my = get_virtual_mouse()
                local _, _, bx, by, bw, bh, r_start, r_end = get_menu_geometry()
                if mx >= bx and mx <= bx + bw and my >= by and my <= by + bh then
                    last_interact = mp.get_time()
                    if hit_test_close_btn(mx, my, bx, by, bw) then
                        close_menu(false)
                        return
                    end
                    local hit_idx = hit_test_row(mx, my, bx, by, bw, r_start, r_end)
                    if hit_idx and menu_rows[hit_idx] and menu_rows[hit_idx].action then
                        selected_row = hit_idx
                        local chosen = menu_rows[hit_idx]
                        if chosen.keep_open then
                            chosen.action()
                            render_menu(true)
                        else
                            close_menu(false)
                            chosen.action()
                        end
                    end
                else
                    close_menu(true)
                end
            end
        end, { complex = true })

        mp.add_forced_key_binding("MOUSE_MOVE", "pop-move", function()
            local mx, my = get_virtual_mouse()
            local _, _, bx, by, bw, _, r_start, r_end = get_menu_geometry()
            if is_mouse_near_menu() then
                last_interact = mp.get_time()
            end
            local c_hov = hit_test_close_btn(mx, my, bx, by, bw)
            local hit_idx = hit_test_row(mx, my, bx, by, bw, r_start, r_end)
            local dirty = false
            if c_hov ~= close_hovered then
                close_hovered = c_hov
                dirty = true
            end
            if hit_idx and hit_idx ~= selected_row then
                selected_row = hit_idx
                dirty = true
            end
            if dirty then
                render_menu(false)
            end
        end)

        mp.add_forced_key_binding("WHEEL_UP", "pop-wup", function() scroll_wheel(-1) end)
        mp.add_forced_key_binding("WHEEL_DOWN", "pop-wdown", function() scroll_wheel(1) end)
    end)

    mp.add_forced_key_binding("UP", "pop-up", function()
        last_interact = mp.get_time() + 1.5
        step_selection(-1)
        render_menu(false)
    end, { repeatable = true })

    mp.add_forced_key_binding("DOWN", "pop-down", function()
        last_interact = mp.get_time() + 1.5
        step_selection(1)
        render_menu(false)
    end, { repeatable = true })

    mp.add_forced_key_binding("ENTER", "pop-enter", function()
        local chosen = menu_rows[selected_row]
        if chosen and chosen.kind == "item" and chosen.action then
            if chosen.keep_open then
                last_interact = mp.get_time() + 1.5
                chosen.action()
                render_menu(true)
            else
                close_menu(false)
                chosen.action()
            end
        end
    end)

    mp.add_forced_key_binding("ESC", "pop-esc", function()
        close_menu(false)
    end)
end

close_menu = function(from_outside_click)
    if not menu_open then return end
    if from_outside_click then
        last_outside_close = mp.get_time()
        last_closed_kind = menu_kind
    end
    menu_open = false
    close_hovered = false
    if idle_timer then idle_timer:kill(); idle_timer = nil end
    mp.remove_key_binding("pop-click")
    mp.remove_key_binding("pop-move")
    mp.remove_key_binding("pop-wup")
    mp.remove_key_binding("pop-wdown")
    mp.remove_key_binding("pop-up")
    mp.remove_key_binding("pop-down")
    mp.remove_key_binding("pop-enter")
    mp.remove_key_binding("pop-esc")
    ov:remove()
end

mp.register_script_message("close-other-menus", function(sender)
    if sender ~= "popover" then close_menu(false) end
end)

mp.register_script_message("toggle-shader-menu",   function() open_menu_by_kind("shader") end)
mp.register_script_message("toggle-fg-menu",       function() open_menu_by_kind("shader") end)
mp.register_script_message("toggle-sub-menu",      function() open_menu_by_kind("sub") end)
mp.register_script_message("toggle-audio-menu",    function() open_menu_by_kind("audio") end)
mp.register_script_message("toggle-chapter-menu",  function() open_menu_by_kind("chapter") end)
mp.register_script_message("toggle-playlist-menu", function() open_menu_by_kind("playlist") end)

mp.observe_property("glsl-shaders", "string", function()
    sync_active_state()
    if menu_open and menu_kind == "shader" then render_menu(true) end
end)

mp.observe_property("osd-dimensions", "native", function()
    if menu_open then render_menu(false) end
end)

-- -----------------------------------------------------------------------------
-- Window Management (Maximize / PiP) & Live FPS / Drops / GPU Telemetry
-- -----------------------------------------------------------------------------

local function toggle_max_window()
    if mp.get_property_bool("fullscreen", false) then
        mp.set_property_bool("fullscreen", false)
        return
    end
    max_win_active = not max_win_active
    if max_win_active then
        mp.set_property("autofit-larger", "100%x100%")
        mp.set_property("geometry", "100%x100%+50%+50%")
        mp.set_property_bool("window-maximized", true)
    else
        mp.set_property_bool("window-maximized", false)
        mp.set_property("autofit-larger", "85%x85%")
        mp.set_property("geometry", "75%x75%+50%+50%")
    end
end

mp.register_script_message("toggle-max-window", toggle_max_window)

local function get_gpu_shader_ms()
    local passes = mp.get_property_native("vo-passes")
    if not passes then return 0.0, 0 end
    local total_ns = 0
    local pass_count = 0
    if passes.fresh then
        for _, p in ipairs(passes.fresh) do
            total_ns = total_ns + (p.avg or p.last or 0)
            pass_count = pass_count + 1
        end
    end
    return (total_ns / 1000000.0), pass_count
end

local function update_fps_osd()
    if menu_open then return end
    sync_active_state()

    local paused = mp.get_property_bool("pause", false)
    local spd = mp.get_property_number("speed", 1.0) or 1.0
    local vo_drops = mp.get_property_number("frame-drop-count", 0) or 0
    local dec_drops = mp.get_property_number("decoder-frame-drop-count", 0) or 0
    local drops = vo_drops + dec_drops
    local gpu_ms, pass_cnt = get_gpu_shader_ms()
    local prof_lbl = PROFILE_LABELS[current_profile] or "Native"

    if paused then
        mp.osd_message(string.format(
            "FPS: 0.00 (PAUSED)  ·  FPS Drops: %d  ·  Speed: %.2f×\nGPU: %.2f ms/frame (%d passes)  ·  %s",
            drops, spd, gpu_ms, pass_cnt, prof_lbl
        ), 1.5)
        return
    end

    local vf_fps = mp.get_property_number("estimated-vf-fps", 0) or 0
    local src_fps = mp.get_property_number("container-fps", 23.976) or 23.976
    local real_fps = vf_fps * spd

    mp.osd_message(string.format(
        "FPS: %.2f / %.2f  ·  FPS Drops: %d  ·  Speed: %.2f×\nGPU: %.2f ms/frame (%d passes)  ·  %s",
        real_fps, src_fps, drops, spd, gpu_ms, pass_cnt, prof_lbl
    ), 1.5)
end

mp.observe_property("pause", "bool", function()
    if fps_active then update_fps_osd() end
end)

mp.observe_property("speed", "number", function()
    if fps_active then update_fps_osd() end
end)

mp.register_script_message("toggle-fps", function()
    fps_active = not fps_active
    if fps_active then
        update_fps_osd()
        fps_timer = mp.add_periodic_timer(0.35, update_fps_osd)
    else
        if fps_timer then fps_timer:kill(); fps_timer = nil end
        mp.osd_message("", 0)
    end
    if menu_open and menu_kind == "shader" then render_menu(true) end
end)

mp.register_script_message("toggle-pip", function()
    pip_active = not pip_active
    if pip_active then
        mp.set_property_bool("fullscreen", false)
        mp.set_property_bool("ontop", true)
        mp.set_property_bool("border", false)
        mp.set_property("geometry", "28%x28%+98%+95%")
        mp.osd_message("Picture-in-Picture: ON", 1.5)
    else
        mp.set_property_bool("ontop", false)
        mp.set_property_bool("border", true)
        mp.set_property("geometry", "75%x75%+50%+50%")
        mp.osd_message("Picture-in-Picture: OFF", 1.5)
    end
end)
EOF

    cat << 'EOF' > "$SCRIPT_DIR/speed_slider.lua"
local mp = require 'mp'
local assdraw = require 'mp.assdraw'

-- =============================================================================
-- Sleek macOS Speed Popover (Logarithmic Slider + Clickable Preset Chips)
-- =============================================================================

local open = false
local dragging = false
local hovered_chip = nil
local close_hovered = false
local ov = mp.create_osd_overlay("ass-events")
local spd_idle_timer = nil
local last_spd_interact = 0
local last_outside_close = 0

local MIN_SPEED = 0.25
local MAX_SPEED = 4.0
local RATIO = MAX_SPEED / MIN_SPEED
local PRESETS = { 0.5, 0.75, 1.0, 1.25, 1.5, 2.0 }

local function speed_to_t(spd)
    spd = math.max(MIN_SPEED, math.min(MAX_SPEED, spd))
    return math.log(spd / MIN_SPEED) / math.log(RATIO)
end

local function t_to_speed(t)
    t = math.max(0.0, math.min(1.0, t))
    local raw = MIN_SPEED * (RATIO ^ t)
    if math.abs(raw - 1.0) < 0.03 then return 1.0 end
    return math.floor(raw * 20 + 0.5) / 20
end

local function get_box()
    local real_w, real_h = mp.get_osd_size()
    if not real_w or real_w == 0 or not real_h or real_h == 0 then
        real_w, real_h = 1280, 800
    end
    local h = 920
    local w = math.floor(real_w * (h / real_h))
    local bw, bh = 344, 134
    local bx = math.max(16, w - bw - 28)
    local by = math.max(18, h - bh - 92)
    return w, h, bx, by, bw, bh, real_w, real_h
end

local function get_virtual_mouse()
    local mx, my = mp.get_mouse_pos()
    local w, h, _, _, _, _, real_w, real_h = get_box()
    return mx * (w / real_w), my * (h / real_h)
end

local function is_mouse_near_speed_box()
    local mx, my = get_virtual_mouse()
    local _, h, bx, by, bw, _ = get_box()
    local pad_x = 55
    return (mx >= bx - pad_x and mx <= bx + bw + pad_x and my >= by - 35 and my <= h)
end

local function get_chip_rect(bx, by, bw, idx)
    local pad_x = 16
    local gap = 6
    local count = #PRESETS
    local avail = bw - (pad_x * 2) - gap * (count - 1)
    local cw = math.floor(avail / count)
    local cx = bx + pad_x + (idx - 1) * (cw + gap)
    local cy = by + 90
    local ch = 28
    return cx, cy, cw, ch
end

local function hit_test_chip(mx, my, bx, by, bw)
    for i = 1, #PRESETS do
        local cx, cy, cw, ch = get_chip_rect(bx, by, bw, i)
        if mx >= cx and mx <= cx + cw and my >= cy and my <= cy + ch then
            return i
        end
    end
    return nil
end

local function hit_test_close(mx, my, bx, by, bw)
    local cx1, cy1 = bx + bw - 35, by + 9
    return (mx >= cx1 and mx <= cx1 + 24 and my >= cy1 and my <= cy1 + 24)
end

local function hit_test_slider(mx, my, bx, by, bw)
    return (mx >= bx + 10 and mx <= bx + bw - 10 and my >= by + 44 and my <= by + 80)
end

local function render()
    if not open then
        ov:remove()
        return
    end
    local w, h, bx, by, bw, bh = get_box()
    local spd = mp.get_property_number("speed", 1.0) or 1.0
    local t = speed_to_t(spd)
    local t_one = speed_to_t(1.0)

    local sx = bx + 18
    local sw = bw - 36
    local sy = by + 62
    local kx = sx + t * sw
    local one_x = sx + t_one * sw

    local ass = assdraw.ass_new()

    -- 1. Drop shadow
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\blur7\\1c&H000000&\\1a&H88&}", bx + 2, by + 5))
    ass:draw_start()
    ass:round_rect_cw(0, 0, bw, bh, 12)
    ass:draw_stop()

    -- 2. Main card (#141418, border #32323D)
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\bord1.1\\shad0\\1c&H181414&\\1a&H0A&\\3c&H3D3232&}", bx, by))
    ass:draw_start()
    ass:round_rect_cw(0, 0, bw, bh, 12)
    ass:draw_stop()

    -- 3. Header + live speed badge + close [×]
    ass:new_event()
    ass:append(string.format("{\\an4\\pos(%d,%d)\\fnHelvetica Neue\\fs15\\b1\\bord0\\shad0\\1c&HF7F5F5&}Playback Speed", bx + 18, by + 21))

    ass:new_event()
    ass:append(string.format("{\\an6\\pos(%d,%d)\\fnHelvetica Neue\\fs15\\b1\\bord0\\shad0\\1c&H3282FF&}%.2f×", bx + bw - 44, by + 21, spd))

    local cbx, cby = bx + bw - 35, by + 9
    if close_hovered then
        ass:new_event()
        ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H343030&}", cbx, cby))
        ass:draw_start()
        ass:round_rect_cw(0, 0, 24, 24, 6)
        ass:draw_stop()
    end
    ass:new_event()
    ass:append(string.format("{\\an5\\pos(%d,%d)\\fnHelvetica Neue\\fs17\\b1\\bord0\\shad0\\1c%s}×",
        cbx + 12, cby + 11, close_hovered and "&HF7F5F5&" or "&H9A9494&"))

    -- Header divider
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H2E2828&}", bx + 14, by + 39))
    ass:draw_start()
    ass:rect_cw(0, 0, bw - 28, 1)
    ass:draw_stop()

    -- 4. Slider track + 1.0x reference tick + active fill + knob
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H3A3636&}", sx, sy - 3))
    ass:draw_start()
    ass:round_rect_cw(0, 0, sw, 6, 3)
    ass:draw_stop()

    -- 1.0x notch mark
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H787272&}", math.floor(one_x), sy - 6))
    ass:draw_start()
    ass:rect_cw(0, 0, 2, 12)
    ass:draw_stop()

    -- Active orange fill (#FF8232 = &H3282FF&)
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H3282FF&}", sx, sy - 3))
    ass:draw_start()
    ass:round_rect_cw(0, 0, math.max(6, math.floor(t * sw)), 6, 3)
    ass:draw_stop()

    -- Handle knob
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\bord1.5\\shad0\\1c&HFFFFFF&\\3c&H3282FF&}", math.floor(kx) - 7, sy - 7))
    ass:draw_start()
    ass:round_rect_cw(0, 0, 14, 14, 7)
    ass:draw_stop()

    -- 5. Clickable quick-preset chips
    for i, pval in ipairs(PRESETS) do
        local cx, cy, cw, ch = get_chip_rect(bx, by, bw, i)
        local is_act = (math.abs(spd - pval) < 0.02)
        local is_hov = (hovered_chip == i)

        local fill = is_act and "&H1D2738&" or (is_hov and "&H322C2C&" or "&H231F1F&")
        local bord = is_act and "&H3282FF&" or (is_hov and "&H564E4E&" or "&H342E2E&")
        local tcol = is_act and "&H3282FF&" or (is_hov and "&HFFFFFF&" or "&HC8C2C2&")

        ass:new_event()
        ass:append(string.format("{\\an7\\pos(%d,%d)\\bord1\\shad0\\1c%s\\3c%s}", cx, cy, fill, bord))
        ass:draw_start()
        ass:round_rect_cw(0, 0, cw, ch, 6)
        ass:draw_stop()

        local lbl = (pval % 1 == 0) and string.format("%.1f×", pval) or string.format("%g×", pval)
        ass:new_event()
        ass:append(string.format("{\\an5\\pos(%d,%d)\\fnHelvetica Neue\\fs12\\b%d\\bord0\\shad0\\1c%s}%s",
            cx + math.floor(cw / 2), cy + math.floor(ch / 2), is_act and 1 or 0, tcol, lbl))
    end

    ov.res_x = w
    ov.res_y = h
    ov.data = ass.text
    ov:update()
end

local function set_from_mouse()
    local mx, _ = get_virtual_mouse()
    local _, _, bx, _, bw, _ = get_box()
    local sx = bx + 18
    local sw = bw - 36
    local t = (mx - sx) / sw
    t = math.max(0.0, math.min(1.0, t))
    mp.set_property_number("speed", t_to_speed(t))
    last_spd_interact = mp.get_time()
    render()
end

local close_menu

local function open_menu()
    local now = mp.get_time()
    if not open and (now - last_outside_close) < 0.22 then
        return
    end
    if open then close_menu(false) return end

    mp.commandv("script-message", "close-other-menus", "speed")
    open = true
    dragging = false
    hovered_chip = nil
    close_hovered = false
    last_spd_interact = now
    mp.set_property_bool("window-dragging", false)
    render()

    if spd_idle_timer then spd_idle_timer:kill() end
    spd_idle_timer = mp.add_periodic_timer(0.25, function()
        if not open then return end
        if dragging or is_mouse_near_speed_box() then
            last_spd_interact = mp.get_time()
        elseif (mp.get_time() - last_spd_interact) >= 4.5 then
            close_menu(false)
        end
    end)

    mp.add_timeout(0.04, function()
        if not open then return end
        mp.add_forced_key_binding("MBTN_LEFT", "spd-click", function(ev)
            if ev.event == "down" or ev.event == "press" then
                local mx, my = get_virtual_mouse()
                local _, _, bx, by, bw, bh = get_box()
                if mx >= bx and mx <= bx + bw and my >= by and my <= by + bh then
                    last_spd_interact = mp.get_time()
                    if hit_test_close(mx, my, bx, by, bw) then
                        close_menu(false)
                        return
                    end
                    local chip_idx = hit_test_chip(mx, my, bx, by, bw)
                    if chip_idx then
                        mp.set_property_number("speed", PRESETS[chip_idx])
                        render()
                        return
                    end
                    if hit_test_slider(mx, my, bx, by, bw) then
                        dragging = true
                        set_from_mouse()
                    end
                else
                    close_menu(true)
                end
            elseif ev.event == "up" then
                dragging = false
            end
        end, { complex = true })

        mp.add_forced_key_binding("MOUSE_MOVE", "spd-move", function()
            local mx, my = get_virtual_mouse()
            local _, _, bx, by, bw, _ = get_box()
            if is_mouse_near_speed_box() then
                last_spd_interact = mp.get_time()
            end
            if dragging then
                set_from_mouse()
                return
            end
            local c_hov = hit_test_close(mx, my, bx, by, bw)
            local ch_idx = hit_test_chip(mx, my, bx, by, bw)
            if c_hov ~= close_hovered or ch_idx ~= hovered_chip then
                close_hovered = c_hov
                hovered_chip = ch_idx
                render()
            end
        end)

        mp.add_forced_key_binding("WHEEL_UP", "spd-wup", function()
            last_spd_interact = mp.get_time()
            local cur = mp.get_property_number("speed", 1.0) or 1.0
            mp.set_property_number("speed", math.min(MAX_SPEED, math.floor((cur + 0.05) * 20 + 0.5) / 20))
            render()
        end)

        mp.add_forced_key_binding("WHEEL_DOWN", "spd-wdown", function()
            last_spd_interact = mp.get_time()
            local cur = mp.get_property_number("speed", 1.0) or 1.0
            mp.set_property_number("speed", math.max(MIN_SPEED, math.floor((cur - 0.05) * 20 + 0.5) / 20))
            render()
        end)
    end)

    mp.add_forced_key_binding("MBTN_RIGHT", "spd-reset", function()
        last_spd_interact = mp.get_time() + 1.0
        mp.set_property_number("speed", 1.0)
        render()
    end)

    mp.add_forced_key_binding("RIGHT", "spd-right", function()
        last_spd_interact = mp.get_time() + 1.0
        local cur = mp.get_property_number("speed", 1.0) or 1.0
        mp.set_property_number("speed", math.min(MAX_SPEED, math.floor((cur + 0.05) * 20 + 0.5) / 20))
        render()
    end, { repeatable = true })

    mp.add_forced_key_binding("LEFT", "spd-left", function()
        last_spd_interact = mp.get_time() + 1.0
        local cur = mp.get_property_number("speed", 1.0) or 1.0
        mp.set_property_number("speed", math.max(MIN_SPEED, math.floor((cur - 0.05) * 20 + 0.5) / 20))
        render()
    end, { repeatable = true })

    mp.add_forced_key_binding("ESC", "spd-esc", function() close_menu(false) end)
end

close_menu = function(from_outside_click)
    if not open then return end
    if from_outside_click then
        last_outside_close = mp.get_time()
    end
    open = false
    dragging = false
    hovered_chip = nil
    close_hovered = false
    if spd_idle_timer then spd_idle_timer:kill(); spd_idle_timer = nil end
    mp.remove_key_binding("spd-click")
    mp.remove_key_binding("spd-move")
    mp.remove_key_binding("spd-wup")
    mp.remove_key_binding("spd-wdown")
    mp.remove_key_binding("spd-reset")
    mp.remove_key_binding("spd-right")
    mp.remove_key_binding("spd-left")
    mp.remove_key_binding("spd-esc")
    ov:remove()
end

mp.observe_property("speed", "number", function()
    if open then render() end
end)

mp.observe_property("osd-dimensions", "native", function()
    if open then render() end
end)

mp.register_script_message("close-other-menus", function(sender)
    if sender ~= "speed" then close_menu(false) end
end)

mp.register_script_message("toggle-speed-slider", open_menu)
EOF

    cat << 'EOF' > "$MPV_DIR/mpv.conf"
# --- Video & GPU Backend (libplacebo + shaderc + Vulkan/Metal) ---
vo=gpu-next
gpu-api=vulkan
vulkan-swap-mode=fifo
hwdec=videotoolbox
hwdec-codecs=all
vd-lavc-dr=yes
keep-open=yes
gpu-shader-cache-dir="~~/cache"
watch-later-options-remove=sub-pos,vf,glsl-shaders,hwdec,deband

# --- macOS Media Keys / AirPods & IPC Socket (Seanime / AniList) ---
input-media-keys=yes
input-ipc-server=/tmp/mpvsocket

# --- Demuxer & Memory Cache ---
cache=yes
demuxer-max-bytes=400MiB
demuxer-max-back-bytes=150MiB

# --- Window, UI & OSD Alignment ---
window-dragging=no
input-vo-keyboard=yes
autofit=75%
autofit-larger=85%x85%
geometry=50%:50%
keepaspect-window=yes
cursor-autohide=1200
osc=no
osd-bar=no
border=yes
osd-margin-x=28
osd-margin-y=24
osd-font="Helvetica Neue"
osd-font-size=24
osd-color="#F5F5F7"
osd-border-color="#141418"
osd-border-size=1.8

# --- Default Shaders & Sync (Native 24fps at startup) ---
glsl-shaders=""
video-sync=audio
interpolation=no
hr-seek-framedrop=no

# --- Audio (CoreAudio Glitch-Free Bluetooth/AirPods) ---
ao=coreaudio
audio-buffer=0.25
audio-pitch-correction=yes

# --- Subtitles & Languages ---
alang=fr,fre,fra,en,eng,ja,jpn
slang=forced,fr-forced,fra-forced,fre-forced,en-forced,eng-forced,fr,fre,fra,en,eng
sub-auto=fuzzy
sub-font="Helvetica Neue"
sub-font-size=44
sub-border-size=2.2
sub-shadow-offset=1
sub-blur=0.15
blend-subtitles=no

# --- High-Quality Scaling, Debanding & HDR Tone-Mapping ---
deband=yes
deband-iterations=1
deband-threshold=35
scale=spline36
cscale=spline36
dscale=mitchell
dither-depth=auto
target-trc=auto
tone-mapping=bt.2446a
gamut-mapping-mode=clip
EOF

    cat << 'EOF' > "$MPV_DIR/input.conf"
WHEEL_UP ignore
WHEEL_DOWN ignore
WHEEL_LEFT ignore
WHEEL_RIGHT ignore

i ignore
I ignore

1 ignore
2 ignore
3 ignore
4 ignore
5 ignore
6 ignore
7 ignore
8 ignore
9 ignore
0 ignore

PLAY set pause no
PAUSE set pause yes
PLAYPAUSE cycle pause
NEXT seek 10
PREV seek -10
FORWARD seek 60
REWIND seek -60
STOP set fullscreen no

MBTN_LEFT_DBL cycle fullscreen
f cycle fullscreen
p script-message toggle-pip
Ctrl+p script-message toggle-pip

g script-message toggle-shader-menu
Ctrl+f script-message toggle-shader-menu
v script-message toggle-speed-slider
s script-message toggle-sub-menu
a script-message toggle-audio-menu
c script-message toggle-chapter-menu
d script-message toggle-night-mode

n add chapter 1
b add chapter -1
PGDWN add chapter 1
PGUP add chapter -1

Ctrl+1 script-message set-profile fg_2
Ctrl+6 script-message set-profile fg_2.5
Ctrl+7 script-message set-profile fg_3
Ctrl+2 script-message set-profile high
Ctrl+3 script-message set-profile mid
Ctrl+4 script-message set-profile low
Ctrl+5 script-message set-profile den
Ctrl+0 script-message set-profile off
Ctrl+9 script-message toggle-fps
EOF

    if command -v yabai >/dev/null 2>&1; then
        yabai -m rule --add app="^mpv$" manage=off 2>/dev/null || true
    fi
}
run_task "Lua controllers, mpv.conf & input.conf" install_configs
printf "\n"

# ------------------------------------------------------------------------------
# Step 7: Final Verification
# ------------------------------------------------------------------------------
printf "[7/7] Verifying installation...\n"

verify_setup() {
    "$MPV_BIN" --vf=help | grep -qi "vapoursynth"
    "$PY_BIN" -c "
import vapoursynth as vs
core = vs.core
if not hasattr(core, 'mv'):
    core.std.LoadPlugin(path='$BREW_PREFIX/lib/vapoursynth/mvtools.dylib')
assert hasattr(core, 'mv'), 'MVTools plugin missing'
"
}
run_task "Verifying VapourSynth bridge and MVTools plugin" verify_setup

printf "\n==============================================================================\n"
printf "  Installation complete. /Applications/mpv.app is ready.\n"
printf "  Build logs saved to: %s\n" "$LOG_FILE"
printf "==============================================================================\n"