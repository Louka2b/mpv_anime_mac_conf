#!/usr/bin/env bash
# ==============================================================================
# mpv-macos-anime — Automated Build & Configuration Installer
# VapourSynth R72 LTS + MVTools + libplacebo (Vulkan/Metal) + Anime4K + Material-OSC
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
printf "  mpv macOS Anime Setup (VapourSynth R72 + MVTools + Anime4K + Material-OSC)\n"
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
# Step 5: Material-OSC (Material You UI + Fonts + Motion) & Thumbfast
# ------------------------------------------------------------------------------
printf "[5/7] Installing Material-OSC UI, fonts, and Thumbfast thumbnail engine...\n"

install_ui() {
    curl -fsSL --retry 3 -o /tmp/material-osc.zip "https://github.com/Kaktusmann/material-osc/releases/download/0.2.1/material-osc.zip"
    mkdir -p /tmp/mosc_extract
    unzip -qo /tmp/material-osc.zip -d /tmp/mosc_extract
    find /tmp/mosc_extract -name "material-osc.lua" -exec cp -f {} "$SCRIPT_DIR/" \;
    find /tmp/mosc_extract \( -name "*.ttf" -o -name "*.otf" \) -exec cp -f {} "$FONT_DIR/" \;
    mkdir -p "$HOME/Library/Fonts"
    cp -f "$FONT_DIR"/* "$HOME/Library/Fonts/" 2>/dev/null || true
    rm -rf /tmp/material-osc.zip /tmp/mosc_extract

    $PY_BIN - "$SCRIPT_DIR/material-osc.lua" << 'PYEOF'
import sys
from pathlib import Path

p = Path(sys.argv[1])
code = p.read_text(encoding="utf-8")

old_ending = (
    'node.fullscreen=IconButton({name="fullscreen-button",icon="open_in_full",horizontal_padding=6,'
    'tooltip="Fullscreen",shortcut="fullscreen",on_click=function()mp.commandv("cycle","fullscreen")end})'
    'node.ending=Pill({gap=0,children={node.subtitles_visibility,node.screenshot_visibility,node.pip_visibility,node.settings,node.fullscreen},modifier=Modifier()})'
)
new_ending = (
    'node.framegen=IconButton({name="framegen-button",icon="bolt_boost",horizontal_padding=6,'
    'tooltip="FrameGen & Anime4K",on_click=function()set_settings_dialog_open(false)set_chapter_dialog_open(false)mp.commandv("script-message","toggle-shader-menu")end})'
    'node.night_audio=IconButton({name="night-audio-button",icon="record_voice_over",horizontal_padding=6,'
    'tooltip="Night Audio Mode",on_click=function()mp.commandv("script-message","toggle-night-mode")end})'
    'node.fullscreen=IconButton({name="fullscreen-button",icon="open_in_full",horizontal_padding=6,'
    'tooltip="Fullscreen",shortcut="fullscreen",on_click=function()mp.commandv("cycle","fullscreen")end})'
    'node.ending=Pill({gap=0,children={node.subtitles_visibility,node.framegen,node.night_audio,node.screenshot_visibility,node.pip_visibility,node.settings,node.fullscreen},modifier=Modifier()})'
)
if old_ending in code:
    code = code.replace(old_ending, new_ending, 1)

old_ctrl_upd = 'function node:update(snapshot,static_changed)self.sponsorblock:update()'
new_ctrl_upd = (
    'function node:update(snapshot,static_changed)'
    'local _vf=mp.get_property("vf","")or"" '
    'local _sh=mp.get_property("glsl-shaders","")or"" '
    'local _af=mp.get_property("af","")or"" '
    'local _fg_on=_vf:find("vapoursynth")~=nil '
    'local _sh_on=_sh~="" '
    'local _na_on=_af:find("dynaudnorm")~=nil '
    'local function _light_accent(h)local r,g,b=tostring(h or""):match("#?(%x%x)(%x%x)(%x%x)")if not r then return"#8D80FF"end '
    'return string.format("#%02X%02X%02X",math.floor(tonumber(r,16)+(255-tonumber(r,16))*0.52+0.5),math.floor(tonumber(g,16)+(255-tonumber(g,16))*0.52+0.5),math.floor(tonumber(b,16)+(255-tonumber(b,16))*0.52+0.5))end '
    'local _ac_light=_light_accent(config.opts.accent_color) '
    'self.framegen.icon_color=(_fg_on or _sh_on)and _ac_light or"#FFFFFF" '
    'self.framegen:update({tooltip=_fg_on and"FrameGen + Anime4K: ON"or(_sh_on and"Anime4K: ON"or"FrameGen & Anime4K")}) '
    'self.night_audio.icon_color=_na_on and _ac_light or"#FFFFFF" '
    'self.night_audio:update({tooltip=_na_on and"Night Audio: ON"or"Night Audio Mode"}) '
    'self.sponsorblock:update()'
)
if old_ctrl_upd in code:
    code = code.replace(old_ctrl_upd, new_ctrl_upd, 1)

old_set_open = 'set_settings_dialog_open(not settings_state.open)'
new_set_open = 'mp.commandv("script-message","close-other-menus","material-osc")set_settings_dialog_open(not settings_state.open)'
if old_set_open in code:
    code = code.replace(old_set_open, new_set_open, 1)

old_ch_open = 'set_chapter_dialog_open(open)'
new_ch_open = 'if open then mp.commandv("script-message","close-other-menus","material-osc")end set_chapter_dialog_open(open)'
if old_ch_open in code:
    code = code.replace(old_ch_open, new_ch_open, 1)

code = code.replace('runtime.controller.opacity:set_target(target,mp.get_time(),0.18)', 'runtime.controller.opacity:set_target(target,mp.get_time(),0.22)', 1)
code = code.replace('local interval=1/math.max(30,math.min(240,fps))', 'local interval=1/math.max(60,math.min(240,fps*1.5))', 1)
code = code.replace('math.max(base,1/45)', 'base ')
code = code.replace('math.max(base,1/30)', 'base ')
code = code.replace('render=function(refresh_snapshot,layer)if refresh_snapshot~=false then snapshot_reader:invalidate()end renderer:request_render(layer)runtime_host:update_frame_timer()end', 'render=function(refresh_snapshot,layer,immediate)if refresh_snapshot~=false then snapshot_reader:invalidate()end if immediate then renderer:render(layer)else renderer:request_render(layer)end runtime_host:update_frame_timer()end', 1)
code = code.replace('render_continuous=function()render(false,animation_coordinator:render_mode())end', 'render_continuous=function()render(false,animation_coordinator:render_mode(),true)end', 1)
code = code.replace('runtime.tooltip.opacity:is_running())then return"dynamic"end', 'runtime.tooltip.opacity:is_running())then return"interaction"end', 1)
code = code.replace('node.button=IconButton({name="volume-button",icon="volume_up",render_pass="dynamic",tooltip="Mute",shortcut_before={"volume-down","volume-up"},shortcut="mute",', 'node.button=IconButton({name="volume-button",icon="volume_up",render_pass="dynamic",', 1)
code = code.replace('local tooltip=nil if mp.get_time()>=volume_state.tooltip_suppressed_until then tooltip=""end self.button:update({icon=snapshot.muted and"volume_off"or"volume_up",tooltip=tooltip,clear_tooltip=tooltip==nil})', 'self.button:update({icon=snapshot.muted and"volume_off"or"volume_up",clear_tooltip=true})', 1)
code = code.replace('local TOOLTIP_FADE_DURATION=0.14 local TOOLTIP_SPRING_STIFFNESS=420 local TOOLTIP_SPRING_DAMPING=20', 'local TOOLTIP_FADE_DURATION=0.09 local TOOLTIP_SPRING_STIFFNESS=900 local TOOLTIP_SPRING_DAMPING=50', 1)
code = code.replace('pointer_interval=function()return math.max(runtime.timers.frame_interval,1/120)end', 'pointer_interval=function()return 1/120 end', 1)
code = code.replace('local elapsed=args.now()-runtime.frame.last_render local delay=runtime.timers.frame_interval-elapsed', 'local elapsed=args.now()-runtime.frame.last_render local cap=(kind=="interaction")and(1/120)or runtime.timers.frame_interval local delay=cap-elapsed', 1)
code = code.replace('self.tooltip:set_suppressed(self.playlist_empty or state.controller.opacity.value<=0 or modal)', 'self.tooltip:set_suppressed(self.playlist_empty or state.controller.opacity.value<=0 or modal or state.controller.external_menu_open)', 1)
code = code.replace('elseif state.controller.opacity.value>0 then state.controller.bounds=ui.draw_node(self.controller,ass,root)', 'elseif state.controller.opacity.value>0 then local _sy=math.floor(ui.dp(28)*(1-ui.smooth_step(ui.clamp(state.controller.opacity.value,0,1)))+0.5)local _croot=ui.Rect({x=root.x,y=root.y+_sy,w=root.w,h=root.h})state.controller.bounds=ui.draw_node(self.controller,ass,_croot)', 1)
code = code.replace('if not state.pip.active and state.controller.opacity.value>0 then if not self.playlist_empty then ui.draw_node(self.controller,ass,root)end', 'if not state.pip.active and state.controller.opacity.value>0 then if not self.playlist_empty then local _sy=math.floor(ui.dp(28)*(1-ui.smooth_step(ui.clamp(state.controller.opacity.value,0,1)))+0.5)ui.draw_node(self.controller,ass,ui.Rect({x=root.x,y=root.y+_sy,w=root.w,h=root.h}))end', 1)
code = code.replace('local function morph_size(anchor_size,target_size,progress,fallback)local origin=anchor_size or fallback return origin+(target_size-origin)*progress end', 'local function morph_size(anchor_size,target_size,progress,fallback)local origin=target_size*0.84 return origin+(target_size-origin)*progress end', 1)
code = code.replace('return PopupHost({name="settings-dialog",state=settings_state,anchor_name="settings-button",opacity_animation=settings_state.fade,morph=true,', 'return PopupHost({name="settings-dialog",state=settings_state,anchor_name="settings-button",opacity_animation=settings_state.fade,morph=false,', 1)
code = code.replace('function service:interaction_requires_visibility()if runtime.update.open then return true end', 'function service:interaction_requires_visibility()if runtime.controller.external_menu_open then return true end if runtime.update.open then return true end', 1)
code = code.replace('mp.register_script_message("material-osc-toggle",function()controller():animate_visibility(not state.controller.visible)end)', 'mp.register_script_message("material-osc-toggle",function()controller():animate_visibility(not state.controller.visible)end)mp.register_script_message("material-osc-menu-state",function(v)state.controller.external_menu_open=(v=="true")if state.controller.external_menu_open then controller():show()else controller():arm_hide_timer()end if args.render then args.render()end end)', 1)
code = code.replace('local POPUP_FADE_DURATION=0.18 local POPUP_MORPH_STIFFNESS=560 local POPUP_MORPH_DAMPING=38', 'local POPUP_FADE_DURATION=0.22 local POPUP_MORPH_STIFFNESS=340 local POPUP_MORPH_DAMPING=30')
if code.rstrip().endswith('updater:start()'):
    code = code.rstrip()[:-len('updater:start()')] + '-- updater disabled to preserve custom FrameGen toolbar integration\n'

p.write_text(code, encoding="utf-8")
PYEOF

    cat << 'EOF' > "$OPTS_DIR/material-osc.conf"
# material-osc configuration
# Changes are applied to running mpv instances.

dpi_scale=2.5
accent_color="#1e00ff"
context_menu=yes
context_menu_right_click=no
tooltip=yes
show_mini_seekbar=no
pause_indicator=yes
volume_slider_orientation=horizontal
show_empty_screen=no
screenshot_button=yes
pip_button=yes
window_controls=auto
mouse_timeout=2
show_on_mouse_move=yes
single_click_pause_enabled=no
single_click_seek_enabled=no
seeking_zone_percentage=15
seek_step_seconds=5
live_edge_offset_seconds=2
temporary_speed=2
show_remaining_time=no
adjust_time_with_speed=yes
adjust_subtitle_position=no
max_volume_percentage=150
skip_intro_outro_chapters=no
skip_intro_detection_texts=intro,introduction,opening,op,opening theme
skip_outro_detection_texts=outro,ending,end credits,credits,closing,ed
force_hwdec=no
force_display_resample=no
force_force_window=auto
force_geometry=auto
directory_playlist=yes
directory_playlist_sort=name
history_enabled=yes
history_max_entries=50
youtube_quality=auto
sponsorblock_should_use=yes
# SponsorBlock categories: sponsor,selfpromo,exclusive_access,interaction,intro,outro,preview,hook,music_offtopic,poi_highlight,filler
sponsorblock_auto_skip_categories=sponsor
sponsorblock_ignore_categories=interaction,preview,hook,exclusive_access
sponsorblock_multicolored_segments=yes
sponsorblock_show_submit=yes
sponsorblock_show_voting=yes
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
run_task "Material-OSC UI, custom buttons & Thumbfast" install_ui
printf "\n"

# ------------------------------------------------------------------------------
# Step 6: Lua Controllers & Configuration Files
# ------------------------------------------------------------------------------
printf "[6/7] Generating Lua controllers and mpv configuration...\n"

install_configs() {
    cat << 'EOF' > "$SCRIPT_DIR/framegen_menu.lua"
local mp = require 'mp'
local utils = require 'mp.utils'
local assdraw = require 'mp.assdraw'

-- =============================================================================
-- Material You FrameGen & Anime4K Controller + 60 FPS Spring Motion Popover
-- =============================================================================

local TEXT_FONT = "Google Sans Flex"
local ICON_FONT = "Material Symbols Rounded"
local SURFACE_HEX = "#050708"

local fg_mult = 2.0
local current_profile = "off"
local fps_active = false
local fps_timer = nil
local pip_active = false
local max_win_active = false
local night_mode = false

-- -----------------------------------------------------------------------------
-- macOS Foreground Activation on Open ("premier plan")
-- -----------------------------------------------------------------------------
local mpv_pid = utils.getpid and utils.getpid() or nil
local fronted_once = false

local function bring_mpv_to_front()
    if not mpv_pid then return end
    local script = string.format(
        'tell application "System Events" to set frontmost of first process whose unix id is %d to true',
        mpv_pid
    )
    mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        capture_stdout = true,
        capture_stderr = true,
        args = { "osascript", "-e", script }
    }, function() end)
end

mp.add_timeout(0.08, bring_mpv_to_front)
mp.register_event("file-loaded", function()
    if not fronted_once then
        fronted_once = true
        bring_mpv_to_front()
    end
end)

-- -----------------------------------------------------------------------------
-- Live Sync with material-osc.conf (accent_color & dpi_scale)
-- -----------------------------------------------------------------------------
local theme = {
    accent = "#1e00ff",
    dpi_cfg = "2.5",
}

local function reload_material_theme()
    local p = mp.find_config_file("script-opts/material-osc.conf")
        or mp.command_native({"expand-path", "~~/script-opts/material-osc.conf"})
    if not p then return end
    local f = io.open(p, "r")
    if not f then return end
    for line in f:lines() do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k and v then
            v = v:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
            if k == "accent_color" and v:match("^#%x%x%x%x%x%x$") then
                theme.accent = v
            elseif k == "dpi_scale" then
                theme.dpi_cfg = v
            end
        end
    end
    f:close()
end
reload_material_theme()

-- -----------------------------------------------------------------------------
-- Spring & Smooth-Step Tween Physics Engine (matching material-osc)
-- -----------------------------------------------------------------------------
local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function smooth_step(t)
    t = clamp(t, 0, 1)
    return t * t * (3 - 2 * t)
end

local function new_spring(initial, stiffness, damping)
    local s = {
        value = initial or 0,
        target = initial or 0,
        vel = 0,
        stiffness = stiffness or 520,
        damping = damping or 35,
        last_t = mp.get_time(),
    }
    function s:set(target)
        if math.abs(self.target - target) > 0.0001 and not self:running() then
            self.last_t = mp.get_time()
        end
        self.target = target
    end
    function s:snap(target)
        self.value = target
        self.target = target
        self.vel = 0
        self.last_t = mp.get_time()
    end
    function s:update(now)
        local dt = clamp(now - self.last_t, 0, 1 / 30)
        self.last_t = now
        local steps = math.max(1, math.ceil(dt * 240))
        local h = dt / steps
        for _ = 1, steps do
            local acc = self.stiffness * (self.target - self.value) - self.damping * self.vel
            self.vel = self.vel + acc * h
            self.value = self.value + self.vel * h
        end
        if math.abs(self.target - self.value) < 0.0015 and math.abs(self.vel) < 0.015 then
            self.value = self.target
            self.vel = 0
        end
        return self.value
    end
    function s:running()
        return math.abs(self.target - self.value) >= 0.0015 or math.abs(self.vel) >= 0.015
    end
    return s
end

local function new_tween(initial, duration)
    local tw = {
        value = initial or 0,
        from = initial or 0,
        target = initial or 0,
        start_t = mp.get_time(),
        dur = duration or 0.18,
        active = false,
    }
    function tw:set(target, dur)
        local now = mp.get_time()
        if self.active and math.abs(self.target - target) < 0.0001 then return end
        if not self.active and math.abs(self.value - target) < 0.0001 then
            self.target = target
            return
        end
        self.from = self.value
        self.target = target
        self.start_t = now
        self.dur = dur or self.dur
        self.active = true
    end
    function tw:snap(target)
        self.value, self.from, self.target = target, target, target
        self.active = false
    end
    function tw:update(now)
        if not self.active then return self.value end
        local p = clamp((now - self.start_t) / math.max(0.001, self.dur), 0, 1)
        self.value = self.from + (self.target - self.from) * smooth_step(p)
        if p >= 1 then
            self.value = self.target
            self.active = false
        end
        return self.value
    end
    function tw:running()
        return self.active
    end
    return tw
end

-- -----------------------------------------------------------------------------
-- ASS Material Drawing Helpers (Bezier smooth corners like material-osc)
-- -----------------------------------------------------------------------------
local color_cache = {}
local function ass_color(hex)
    local c = color_cache[hex]
    if c then return c end
    local r, g, b = tostring(hex or ""):match("#?(%x%x)(%x%x)(%x%x)")
    if not r then return "FFFFFF" end
    c = b .. g .. r
    color_cache[hex] = c
    return c
end

local function ass_alpha(opacity)
    return string.format("%02X", math.floor(255 - 255 * clamp(opacity, 0, 1) + 0.5))
end

local function esc_ass(str)
    if not str then return "" end
    local s = tostring(str):gsub("\r", ""):gsub("\n", " ")
    s = s:gsub("\\", "\\\226\129\160"):gsub("{", "\\{"):gsub("}", "\\}")
    return s
end

local function truncate_utf8(s, max_chars)
    if not s then return "" end
    local count, pos, len = 0, 1, #s
    while pos <= len do
        count = count + 1
        if count > max_chars then
            return s:sub(1, pos - 1) .. "…"
        end
        local b = s:byte(pos)
        pos = pos + ((b >= 0xF0 and 4) or (b >= 0xE0 and 3) or (b >= 0xC0 and 2) or 1)
    end
    return s
end

local function format_timestamp(sec)
    if not sec or sec < 0 then return "0:00" end
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = math.floor(sec % 60)
    return (h > 0) and string.format("%d:%02d:%02d", h, m, s) or string.format("%d:%02d", m, s)
end

local function draw_smooth_box(ass, x1, y1, x2, y2, radius, hex_col, opacity, clip)
    if x2 <= x1 or y2 <= y1 or opacity <= 0.002 then return end
    local w, h = x2 - x1, y2 - y1
    local r = clamp(radius or 0, 0, math.min(w / 2, h / 2))
    local k = 0.5522847498
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%.1f,%.1f)\\bord0\\shad0\\1c&H%s&\\1a&H%s&}", x1, y1, ass_color(hex_col), ass_alpha(opacity)))
    if clip then
        ass:append(string.format("{\\clip(%d,%d,%d,%d)}", math.floor(clip.x1), math.floor(clip.y1), math.ceil(clip.x2), math.ceil(clip.y2)))
    end
    ass:draw_start()
    if r <= 0.5 then
        ass:rect_cw(0, 0, w, h)
    else
        ass:round_rect_cw(0, 0, w, h, r)
    end
    ass:draw_stop()
end

local function draw_mat_text(ass, x, y, text, px_size, hex_col, opacity, align, bold, clip)
    if opacity <= 0.002 then return end
    ass:new_event()
    ass:append(string.format(
        "{\\an%d\\pos(%.1f,%.1f)\\bord0\\shad0\\fn%s\\fs%d%s\\1c&H%s&\\1a&H%s&\\q2}",
        align or 5, x, y, TEXT_FONT, math.max(1, math.floor(px_size + 0.5)),
        bold and "\\b600" or "", ass_color(hex_col or "#FFFFFF"), ass_alpha(opacity)
    ))
    if clip then
        ass:append(string.format("{\\clip(%d,%d,%d,%d)}", math.floor(clip.x1), math.floor(clip.y1), math.ceil(clip.x2), math.ceil(clip.y2)))
    end
    ass:append(esc_ass(text))
end

local function draw_mat_icon(ass, x, y, ligature, px_size, hex_col, opacity, clip)
    if opacity <= 0.002 then return end
    ass:new_event()
    ass:append(string.format(
        "{\\an5\\pos(%.1f,%.1f)\\bord0\\shad0\\fn%s\\fs%d\\1c&H%s&\\1a&H%s&}",
        x, y, ICON_FONT, math.max(1, math.floor(px_size + 0.5)),
        ass_color(hex_col or "#FFFFFF"), ass_alpha(opacity)
    ))
    if clip then
        ass:append(string.format("{\\clip(%d,%d,%d,%d)}", math.floor(clip.x1), math.floor(clip.y1), math.ceil(clip.x2), math.ceil(clip.y2)))
    end
    ass:append(ligature)
end

-- -----------------------------------------------------------------------------
-- Animated Material Floating Toast Pill (for profile / audio / PiP feedback)
-- -----------------------------------------------------------------------------
local toast_ov = mp.create_osd_overlay("ass-events")
local toast = {
    text = "",
    icon = "bolt_boost",
    visible = false,
    opacity = new_tween(0, 0.16),
    slide = new_spring(0, 480, 32),
    hide_timer = nil,
    anim_timer = nil,
}

local function get_ui_scale(real_w, real_h)
    local raw = (theme.dpi_cfg ~= "auto" and tonumber(theme.dpi_cfg))
        or (mp.get_property_number("display-hidpi-scale", 2.0) or 2.0)
    raw = clamp(raw, 0.75, 4.0)
    -- Responsive safety cap so popups never clip even in small windows
    local max_s = math.max(0.85, math.min(real_h / 610, real_w / 520))
    return math.min(raw, max_s)
end

local render_toast
local function tick_toast()
    local now = mp.get_time()
    toast.opacity:update(now)
    toast.slide:update(now)
    render_toast()
    if not toast.opacity:running() and not toast.slide:running() then
        if toast.anim_timer then
            toast.anim_timer:stop()
        end
        if toast.opacity.value <= 0.002 then
            toast.visible = false
            toast_ov:remove()
        end
    end
end

render_toast = function()
    local op = toast.opacity.value
    if op <= 0.002 then
        toast_ov:remove()
        return
    end
    local rw, rh = mp.get_osd_size()
    if not rw or rw <= 0 then rw, rh = 1920, 1080 end
    local s = get_ui_scale(rw, rh)
    local function dp(v) return v * s end

    local ass = assdraw.ass_new()
    local pill_h = dp(42)
    local char_w = dp(8.8)
    local pill_w = clamp(dp(64) + (#toast.text * char_w), dp(190), math.min(rw - dp(32), dp(540)))
    local x1 = (rw - pill_w) / 2
    local y1 = dp(22) - dp(18) * (1 - toast.slide.value)

    draw_smooth_box(ass, x1, y1, x1 + pill_w, y1 + pill_h, pill_h / 2, SURFACE_HEX, 0.92 * op)
    draw_smooth_box(ass, x1 + dp(6), y1 + dp(6), x1 + dp(36), y1 + pill_h - dp(6), dp(15), theme.accent, 0.35 * op)
    draw_mat_icon(ass, x1 + dp(21), y1 + pill_h / 2, toast.icon, dp(19), "#FFFFFF", op)
    draw_mat_text(ass, x1 + dp(46), y1 + pill_h / 2, toast.text, dp(15.5), "#FFFFFF", op, 4, true)

    toast_ov.res_x = rw
    toast_ov.res_y = rh
    toast_ov.data = ass.text
    toast_ov:update()
end

local function show_material_toast(text, icon, dur)
    reload_material_theme()
    toast.text = text
    toast.icon = icon or "bolt_boost"
    toast.visible = true
    if toast.opacity.value <= 0.01 then
        toast.slide:snap(0)
    end
    toast.opacity:set(1, 0.16)
    toast.slide:set(1)
    if not toast.anim_timer then
        toast.anim_timer = mp.add_periodic_timer(1 / 100, tick_toast)
    else
        toast.anim_timer:resume()
    end
    if toast.hide_timer then toast.hide_timer:kill() end
    toast.hide_timer = mp.add_timeout(dur or 1.85, function()
        toast.opacity:set(0, 0.18)
        toast.slide:set(0)
        if toast.anim_timer then toast.anim_timer:resume() end
    end)
    tick_toast()
end

-- -----------------------------------------------------------------------------
-- Video & Audio Pipeline Switching (Preserving User's Current Config)
-- -----------------------------------------------------------------------------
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

local request_menu_refresh
local ensure_ambient_shader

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
    if ensure_ambient_shader then ensure_ambient_shader() end

    mp.add_timeout(0.05, function()
        mp.commandv("seek", "0", "relative+exact")
    end)

    local src_fps = mp.get_property_number("container-fps", 23.976) or 23.976
    show_material_toast(string.format("FrameGen ×%.1f + Anime4K M (%.0f FPS)", mult, src_fps * mult), "bolt_boost", 2.0)
    if request_menu_refresh then request_menu_refresh() end
end

local function apply_shader_only(id, shaders, label)
    local had_vf = (mp.get_property("vf", "") or ""):find("vapoursynth") ~= nil
    current_profile = id
    mp.set_property("vf", "")
    local mirror_on = (mp.get_property("border-background", "color") == "blur") and ((mp.get_property_number("panscan", 0) or 0) < 0.5)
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
    if ensure_ambient_shader then ensure_ambient_shader() end

    if had_vf then
        mp.add_timeout(0.05, function()
            mp.commandv("seek", "0", "relative+exact")
        end)
    end

    show_material_toast(label, id == "off" and "close" or "tune", 1.8)
    if request_menu_refresh then request_menu_refresh() end
end

local function toggle_night_mode()
    sync_active_state()
    night_mode = not night_mode
    if night_mode then
        mp.set_property("af", "lavfi=[dynaudnorm=f=150:g=13:p=0.90:m=5]")
        show_material_toast("Night Audio Mode: ON", "record_voice_over", 1.8)
    else
        mp.set_property("af", "")
        show_material_toast("Night Audio Mode: OFF", "record_voice_over", 1.6)
    end
    if request_menu_refresh then request_menu_refresh() end
end

mp.register_script_message("toggle-night-mode", toggle_night_mode)

local function get_letterbox_mode()
    local ps = mp.get_property_number("panscan", 0) or 0
    if ps >= 0.5 then return "fill" end
    local bg = mp.get_property("border-background", "color") or "color"
    return (bg == "blur") and "blur" or "black"
end

local function cycle_letterbox_mode()
    if get_letterbox_mode() == "fill" then
        mp.set_property("border-background", "color")
        mp.set_property_number("panscan", 0.0)
        show_material_toast("Borders: Black Bars", "aspect_ratio", 1.6)
    else
        mp.set_property("border-background", "color")
        mp.set_property_number("panscan", 1.0)
        show_material_toast("Borders: Fill 16:10", "aspect_ratio", 1.6)
    end
    if request_menu_refresh then request_menu_refresh() end
end

mp.register_script_message("cycle-letterbox", cycle_letterbox_mode)

ensure_ambient_shader = function() end

mp.register_script_message("quick-toggle-fg", function()
    sync_active_state()
    if current_profile == "fg_2" or current_profile == "fg_2.5" or current_profile == "fg_3" then
        apply_shader_only("off", "", "Shaders & FrameGen: OFF")
    else
        apply_fg(2.5)
    end
end)

local profile_actions = {
    ["fg_2"]   = function() apply_fg(2.0) end,
    ["fg_2.5"] = function() apply_fg(2.5) end,
    ["fg_3"]   = function() apply_fg(3.0) end,
    ["high"]   = function() apply_shader_only("high", SHADER_HIGH, "Anime4K: High (CNN Large)") end,
    ["mid"]    = function() apply_shader_only("mid",  SHADER_MID,  "Anime4K: Balanced (CNN Medium)") end,
    ["low"]    = function() apply_shader_only("low",  SHADER_LOW,  "Anime4K: Fast (CNN Small)") end,
    ["den"]    = function() apply_shader_only("den",  SHADER_DEN,  "Anime4K: Denoise & Restore") end,
    ["off"]    = function() apply_shader_only("off",  "",          "Shaders & FrameGen: OFF") end,
}

mp.register_script_message("set-profile", function(prof)
    local fn = profile_actions[prof]
    if fn then fn() end
end)

-- -----------------------------------------------------------------------------
-- Menu Data Builders
-- -----------------------------------------------------------------------------
local function build_shader_rows()
    sync_active_state()
    return "FrameGen & Anime4K", "bolt_boost", "right", {
        { kind = "section", label = "Motion Interpolation" },
        { kind = "item", id = "fg_2",   label = "FrameGen ×2.0 (48 FPS) + Anime4K", badge = "Ctrl+1", active = (current_profile == "fg_2"),   action = profile_actions["fg_2"] },
        { kind = "item", id = "fg_2.5", label = "FrameGen ×2.5 (60 FPS) + Anime4K", badge = "Ctrl+6", active = (current_profile == "fg_2.5"), action = profile_actions["fg_2.5"] },
        { kind = "item", id = "fg_3",   label = "FrameGen ×3.0 (72 FPS) + Anime4K", badge = "Ctrl+7", active = (current_profile == "fg_3"),   action = profile_actions["fg_3"] },

        { kind = "section", label = "Anime4K Upscaling (Native FPS)" },
        { kind = "item", id = "high",   label = "Anime4K High (CNN Large)",         badge = "Ctrl+2", active = (current_profile == "high"),   action = profile_actions["high"] },
        { kind = "item", id = "mid",    label = "Anime4K Balanced (CNN Medium)",    badge = "Ctrl+3", active = (current_profile == "mid"),    action = profile_actions["mid"] },
        { kind = "item", id = "low",    label = "Anime4K Fast (CNN Small)",         badge = "Ctrl+4", active = (current_profile == "low"),    action = profile_actions["low"] },
        { kind = "item", id = "den",    label = "Anime4K Denoise & Restore",        badge = "Ctrl+5", active = (current_profile == "den"),    action = profile_actions["den"] },
        { kind = "item", id = "off",    label = "Disable Shaders & FrameGen",       badge = "Ctrl+0", active = (current_profile == "off"),    action = profile_actions["off"] },

        { kind = "section", label = "Audio & Telemetry" },
        { kind = "item", id = "night",  label = "Night Audio Mode",                 badge = night_mode and "ON" or "D",          active = night_mode, keep_open = true, action = toggle_night_mode },
        { kind = "item", id = "borders",label = "16:10 Borders",                    badge = (get_letterbox_mode() == "blur" and "Ambient Blur" or (get_letterbox_mode() == "fill" and "Fill Screen" or "Black")), active = (get_letterbox_mode() ~= "black"), keep_open = true, action = cycle_letterbox_mode },
        { kind = "item", id = "fps",    label = "FPS, Drops & GPU Telemetry",       badge = fps_active and "ON" or "Ctrl+9",     active = fps_active, keep_open = true, action = function() mp.commandv("script-message", "toggle-fps") end },
    }
end

local function build_sub_rows()
    local tracks = mp.get_property_native("track-list") or {}
    local cur_sid = mp.get_property_native("sid")
    local rows = {
        {
            kind = "item",
            label = "Off",
            badge = "Disable",
            active = (cur_sid == false or cur_sid == nil),
            action = function()
                mp.set_property("sid", "no")
                show_material_toast("Subtitles: Off", "subtitles", 1.5)
            end
        }
    }
    for _, tr in ipairs(tracks) do
        if tr.type == "sub" then
            local id = tr.id
            local lang = (tr.lang and tr.lang ~= "") and tr.lang:upper() or nil
            local codec = (tr.codec and tr.codec ~= "") and tr.codec:upper():gsub("SUBRIP", "SRT"):gsub("HDMV_PGS_SUBTITLE", "PGS") or nil
            local title = (tr.title and tr.title ~= "") and tr.title or ("Track #" .. tostring(id))
            if tr.forced and not title:lower():find("forc") then title = title .. " (Forced)" end
            local parts = {}
            if lang then parts[#parts + 1] = lang end
            if codec then parts[#parts + 1] = codec end
            rows[#rows + 1] = {
                kind = "item",
                label = truncate_utf8(title, 34),
                badge = #parts > 0 and table.concat(parts, " · ") or ("#" .. tostring(id)),
                active = (cur_sid == id),
                action = function()
                    mp.set_property_number("sid", id)
                    mp.set_property_native("sub-visibility", true)
                    show_material_toast("Subtitles: " .. title, "subtitles", 1.5)
                end
            }
        end
    end
    return "Subtitles", "subtitles", "left", rows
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
            local title = (tr.title and tr.title ~= "") and tr.title or ("Audio #" .. tostring(id))
            local parts = {}
            if lang then parts[#parts + 1] = lang end
            if ch_str then parts[#parts + 1] = ch_str end
            rows[#rows + 1] = {
                kind = "item",
                label = truncate_utf8(title, 34),
                badge = #parts > 0 and table.concat(parts, " · ") or ("#" .. tostring(id)),
                active = (cur_aid == id),
                action = function()
                    mp.set_property_number("aid", id)
                    show_material_toast("Audio: " .. title, "volume_up", 1.5)
                end
            }
        end
    end
    rows[#rows + 1] = { kind = "section", label = "Enhancement" }
    rows[#rows + 1] = {
        kind = "item",
        label = "Night Audio Mode (Voice Norm)",
        badge = night_mode and "ON" or "OFF",
        active = night_mode,
        keep_open = true,
        action = toggle_night_mode
    }
    return "Audio", "record_voice_over", "left", rows
end

local function build_chapter_rows()
    local chapters = mp.get_property_native("chapter-list") or {}
    local cur_ch = (mp.get_property_number("chapter", -1) or -1) + 1
    local rows = {}
    if #chapters == 0 then
        rows[#rows + 1] = { kind = "section", label = "No chapters in current media" }
    else
        for i, ch in ipairs(chapters) do
            local idx = i - 1
            local title = (ch.title and ch.title ~= "") and ch.title or string.format("Chapter %d", i)
            rows[#rows + 1] = {
                kind = "item",
                label = truncate_utf8(string.format("%d. %s", i, title), 36),
                badge = format_timestamp(ch.time or 0),
                active = (i == cur_ch),
                action = function() mp.set_property_number("chapter", idx) end
            }
        end
    end
    return "Chapters", "bookmark", "left", rows
end

local function build_playlist_rows()
    local pl = mp.get_property_native("playlist") or {}
    local cur_pos = (mp.get_property_number("playlist-pos", 0) or 0) + 1
    local rows = {}
    if #pl == 0 then
        rows[#rows + 1] = { kind = "section", label = "Playlist empty" }
    else
        for i, entry in ipairs(pl) do
            local idx = i - 1
            local name = entry.title
            if not name or name == "" then
                name = (entry.filename or ""):match("([^/\\]+)$") or ("Item #" .. tostring(i))
            end
            rows[#rows + 1] = {
                kind = "item",
                label = truncate_utf8(name, 38),
                badge = string.format("%d/%d", i, #pl),
                active = (i == cur_pos) or (entry.current == true),
                action = function() mp.set_property_number("playlist-pos", idx) end
            }
        end
    end
    return "Playlist", "playlist_play", "left", rows
end

local builders = {
    shader   = build_shader_rows,
    sub      = build_sub_rows,
    audio    = build_audio_rows,
    chapter  = build_chapter_rows,
    playlist = build_playlist_rows,
}

-- -----------------------------------------------------------------------------
-- 60 FPS Animated Material Popover State & Renderer
-- -----------------------------------------------------------------------------
local ov = mp.create_osd_overlay("ass-events")
local hover_ov = mp.create_osd_overlay("ass-events")
local menu = {
    open = false,
    closing = false,
    kind = nil,
    title = "",
    icon = "bolt_boost",
    anchor = "right",
    rows = {},
    selected = 1,
    scroll_top = 1,
    close_hov = false,
    fade = new_tween(0, 0.18),
    morph = new_spring(0, 480, 34),
    hover_y = new_spring(0, 1200, 65),
    hover_op = new_tween(0, 0.08),
    hover_ready = false,
    anim_timer = nil,
    idle_timer = nil,
    last_interact = 0,
    last_outside_close = 0,
    last_closed_kind = nil,
}

local MAX_VISIBLE_ROWS = 13

local function row_dp_h(r)
    return (r.kind == "section") and 28 or 38
end

local function compute_slice()
    local total = #menu.rows
    if total <= MAX_VISIBLE_ROWS then
        menu.scroll_top = 1
        return 1, total
    end
    if menu.selected < menu.scroll_top then
        menu.scroll_top = menu.selected
    elseif menu.selected > menu.scroll_top + MAX_VISIBLE_ROWS - 1 then
        menu.scroll_top = menu.selected - MAX_VISIBLE_ROWS + 1
    end
    menu.scroll_top = clamp(menu.scroll_top, 1, total - MAX_VISIBLE_ROWS + 1)
    return menu.scroll_top, math.min(total, menu.scroll_top + MAX_VISIBLE_ROWS - 1)
end

local function get_layout()
    local rw, rh = mp.get_osd_size()
    if not rw or rw <= 0 or not rh or rh <= 0 then rw, rh = 1920, 1080 end
    local s = get_ui_scale(rw, rh)
    local function dp(v) return v * s end

    local r_start, r_end = compute_slice()
    local header_h = dp(52)
    local pad_b = dp(10)
    local content_h = 0
    for i = r_start, r_end do
        content_h = content_h + dp(row_dp_h(menu.rows[i]))
    end

    local bw = dp(menu.kind == "shader" and 392 or 370)
    local full_bh = header_h + content_h + pad_b
    local margin = dp(16)
    local bottom_clearance = dp(92)

    local bx = (menu.anchor == "left")
        and clamp(dp(20), margin, math.max(margin, rw - bw - margin))
        or math.max(margin, rw - bw - dp(20))
    local target_by = math.max(margin, rh - full_bh - bottom_clearance)

    return rw, rh, s, dp, bx, target_by, bw, full_bh, header_h, pad_b, r_start, r_end
end

local function update_hover_target()
    local _, _, _, dp, _, target_by, _, _, header_h, _, r_start, r_end = get_layout()
    local y_acc = target_by + header_h
    for i = r_start, r_end do
        local rh = dp(row_dp_h(menu.rows[i]))
        if i == menu.selected and menu.rows[i].kind == "item" then
            if not menu.hover_ready then
                menu.hover_y:snap(y_acc)
                menu.hover_ready = true
            else
                menu.hover_y:snap(y_acc)
            end
            menu.hover_op:snap(1)
            return
        end
        y_acc = y_acc + rh
    end
    menu.hover_op:snap(0)
end

local function render_menu()
    local op = clamp(menu.fade.value, 0, 1)
    if op <= 0.003 and not menu.open then
        ov:remove()
        hover_ov:remove()
        return
    end

    local rw, rh, _, dp, bx, target_by, bw, full_bh, header_h, pad_b, r_start, r_end = get_layout()
    local m = clamp(menu.morph.value, 0, 1.0)

    -- Animate only the card shell height/opacity while keeping text glyphs stationary
    -- so libass hits 100% of its glyph cache at 60+ FPS!
    local bh = math.max(dp(56), full_bh * (0.88 + 0.12 * m))
    local by = target_by + full_bh - bh
    local clip = nil

    local ass = assdraw.ass_new()

    -- 1. Material Surface (#050708, dp(28) rounded corners)
    draw_smooth_box(ass, bx, by, bx + bw, by + bh, dp(28), SURFACE_HEX, 0.94 * op)

    local base_y = target_by
    local content_op = op * clamp((m - 0.15) / 0.85, 0, 1)

    -- 2. Header (Material Icon + Title + Circular Close Button)
    local h_cy = base_y + header_h / 2
    draw_mat_icon(ass, bx + dp(26), h_cy, menu.icon, dp(21), theme.accent, content_op, clip)
    draw_mat_text(ass, bx + dp(44), h_cy, menu.title, dp(17), "#FFFFFF", content_op * 0.92, 4, true, clip)

    local close_cx = bx + bw - dp(28)
    if menu.close_hov then
        draw_smooth_box(ass, close_cx - dp(17), h_cy - dp(17), close_cx + dp(17), h_cy + dp(17), dp(17), "#FFFFFF", 0.14 * content_op, clip)
    end
    draw_mat_icon(ass, close_cx, h_cy, "close", dp(20), "#FFFFFF", content_op * (menu.close_hov and 1.0 or 0.72), clip)

    local right_inset = (#menu.rows > MAX_VISIBLE_ROWS) and dp(16) or dp(10)
    -- Render instant 1-shape hover pill on separate overlay (0ms text re-rasterization!)
    local hov_op = menu.hover_op.value * content_op
    local sel_row = menu.rows[menu.selected]
    if hov_op > 0.01 and menu.hover_ready and sel_row and sel_row.kind == "item" and not sel_row.active then
        local hy = math.floor(menu.hover_y.value + 0.5)
        local item_h = dp(38)
        local hass = assdraw.ass_new()
        draw_smooth_box(hass, bx + dp(10), hy + dp(2), bx + bw - right_inset, hy + item_h - dp(2), dp(17), "#FFFFFF", 0.13 * hov_op, clip)
        hover_ov.res_x = rw
        hover_ov.res_y = rh
        hover_ov.data = hass.text
        hover_ov:update()
    else
        hover_ov:remove()
    end

    -- 4. Rows
    local cur_y = base_y + header_h
    for i = r_start, r_end do
        local row = menu.rows[i]
        local rh_px = dp(row_dp_h(row))

        if row.kind == "section" then
            draw_mat_text(ass, bx + dp(20), cur_y + rh_px * 0.60, row.label, dp(12), "#FFFFFF", content_op * 0.50, 4, true, clip)
        else
            local is_act = (row.active == true)
            local is_sel = (i == menu.selected)
            local cy = cur_y + rh_px / 2

            -- Active Material Accent Capsule (same 0.34 alpha tint as material-osc TrackPopup!)
            if is_act then
                draw_smooth_box(
                    ass, bx + dp(10), cur_y + dp(2), bx + bw - right_inset, cur_y + rh_px - dp(2),
                    dp(17), theme.accent, (is_sel and 0.46 or 0.34) * content_op, clip
                )
                draw_mat_icon(ass, bx + dp(27), cy, "check", dp(19), "#FFFFFF", content_op, clip)
            end

            local text_x = is_act and (bx + dp(44)) or (bx + dp(22))
            local text_op = content_op * ((is_act or is_sel) and 1.0 or 0.84)
            draw_mat_text(ass, text_x, cy, row.label, dp(14.5), "#FFFFFF", text_op, 4, is_act, clip)

            -- Keycap / Metadata Pill on right
            if row.badge and row.badge ~= "" then
                local b_txt = tostring(row.badge)
                local bw_pill = math.max(dp(34), dp(14) + #b_txt * dp(7.2))
                local bx2 = bx + bw - right_inset - dp(10)
                local bx1 = bx2 - bw_pill
                local bh_pill = dp(22)
                draw_smooth_box(
                    ass, bx1, cy - bh_pill / 2, bx2, cy + bh_pill / 2, dp(8),
                    "#FFFFFF", (is_act and 0.20 or 0.09) * content_op, clip
                )
                draw_mat_text(ass, (bx1 + bx2) / 2, cy, b_txt, dp(11.5), "#FFFFFF", content_op * (is_act and 0.98 or 0.68), 5, is_act, clip)
            end
        end

        cur_y = cur_y + rh_px
    end

    -- 5. Minimal Material Scrollbar Thumb
    if #menu.rows > MAX_VISIBLE_ROWS then
        local track_y = base_y + header_h + dp(4)
        local track_h = full_bh - header_h - pad_b - dp(8)
        local thumb_h = math.max(dp(24), track_h * (MAX_VISIBLE_ROWS / #menu.rows))
        local frac = (menu.scroll_top - 1) / math.max(1, #menu.rows - MAX_VISIBLE_ROWS)
        local ty = track_y + (track_h - thumb_h) * frac
        draw_smooth_box(ass, bx + bw - dp(9), ty, bx + bw - dp(5), ty + thumb_h, dp(2), "#FFFFFF", 0.32 * content_op, clip)
    end

    ov.res_x = rw
    ov.res_y = rh
    ov.data = ass.text
    ov:update()
end

local function remove_menu_bindings()
    mp.remove_key_binding("pop-click")
    mp.remove_key_binding("pop-move")
    mp.remove_key_binding("pop-wup")
    mp.remove_key_binding("pop-wdown")
    mp.remove_key_binding("pop-up")
    mp.remove_key_binding("pop-down")
    mp.remove_key_binding("pop-enter")
    mp.remove_key_binding("pop-esc")
end

local function tick_menu()
    local now = mp.get_time()
    menu.fade:update(now)
    menu.morph:update(now)
    menu.hover_y:update(now)
    menu.hover_op:update(now)
    render_menu()

    local animating = menu.fade:running() or menu.morph:running() or menu.hover_y:running() or menu.hover_op:running()
    if not animating then
        if menu.anim_timer then menu.anim_timer:stop() end
        if not menu.open and menu.fade.value <= 0.003 then
            menu.closing = false
            ov:remove()
            hover_ov:remove()
        end
    end
end

local function start_menu_anim()
    if not menu.anim_timer then
        menu.anim_timer = mp.add_periodic_timer(1 / 100, tick_menu)
    else
        menu.anim_timer:resume()
    end
    tick_menu()
end

request_menu_refresh = function()
    if not menu.open or not menu.kind or not builders[menu.kind] then return end
    menu.title, menu.icon, menu.anchor, menu.rows = builders[menu.kind]()
    update_hover_target()
    start_menu_anim()
end

local function is_mouse_near_menu()
    local mx, my = mp.get_mouse_pos()
    if not mx or not my then return false end
    local _, rh, _, dp, bx, target_by, bw, _ = get_layout()
    local pad = dp(52)
    return (mx >= bx - pad and mx <= bx + bw + pad and my >= target_by - dp(30) and my <= rh)
end

local function hit_close_btn(mx, my)
    local _, _, _, dp, bx, target_by, bw, _, header_h = get_layout()
    local cx, cy = bx + bw - dp(28), target_by + header_h / 2
    return (math.abs(mx - cx) <= dp(20) and math.abs(my - cy) <= dp(20))
end

local function hit_row_at(mx, my)
    local _, _, _, dp, bx, target_by, bw, _, header_h, _, r_start, r_end = get_layout()
    if mx < bx + dp(6) or mx > bx + bw - dp(6) then return nil end
    local cur_y = target_by + header_h
    for i = r_start, r_end do
        local rh_px = dp(row_dp_h(menu.rows[i]))
        if my >= cur_y and my < cur_y + rh_px then
            return (menu.rows[i].kind == "item") and i or nil
        end
        cur_y = cur_y + rh_px
    end
    return nil
end

local function step_selection(dir)
    local n = #menu.rows
    if n == 0 then return end
    local idx = menu.selected
    for _ = 1, n do
        idx = ((idx - 1 + dir) % n) + 1
        if menu.rows[idx].kind == "item" then
            menu.selected = idx
            break
        end
    end
    update_hover_target()
    start_menu_anim()
end

local function scroll_wheel(dir)
    if #menu.rows <= MAX_VISIBLE_ROWS then
        step_selection(dir)
    else
        menu.scroll_top = clamp(menu.scroll_top + dir * 2, 1, #menu.rows - MAX_VISIBLE_ROWS + 1)
        if menu.selected < menu.scroll_top then
            menu.selected = menu.scroll_top
            if menu.rows[menu.selected] and menu.rows[menu.selected].kind ~= "item" then step_selection(1) end
        elseif menu.selected > menu.scroll_top + MAX_VISIBLE_ROWS - 1 then
            menu.selected = menu.scroll_top + MAX_VISIBLE_ROWS - 1
            if menu.rows[menu.selected] and menu.rows[menu.selected].kind ~= "item" then step_selection(-1) end
        end
        update_hover_target()
        start_menu_anim()
    end
    menu.last_interact = mp.get_time()
end

local close_menu
close_menu = function(from_outside)
    if not menu.open then return end
    if from_outside then
        menu.last_outside_close = mp.get_time()
        menu.last_closed_kind = menu.kind
    end
    menu.open = false
    menu.closing = true
    menu.close_hov = false
    mp.commandv("script-message", "material-osc-menu-state", "false")
    if menu.idle_timer then menu.idle_timer:kill(); menu.idle_timer = nil end
    remove_menu_bindings()

    -- Smooth downward glide & fade-out motion instead of abrupt snap
    menu.fade:set(0, 0.14)
    menu.morph:set(0)
    start_menu_anim()
end

local function open_menu_by_kind(kind)
    local now = mp.get_time()
    if not menu.open and menu.last_closed_kind == kind and (now - menu.last_outside_close) < 0.22 then
        return
    end
    if menu.open and menu.kind == kind then
        close_menu(false)
        return
    end

    reload_material_theme()
    mp.commandv("script-message", "close-other-menus", "popover")

    local builder = builders[kind]
    if not builder then return end

    local was_visible = menu.fade.value > 0.05
    menu.kind = kind
    menu.title, menu.icon, menu.anchor, menu.rows = builder()
    menu.close_hov = false
    menu.scroll_top = 1
    menu.selected = 1
    menu.hover_ready = false

    local found = false
    for i, r in ipairs(menu.rows) do
        if r.kind == "item" and r.active then
            menu.selected = i
            found = true
            break
        end
    end
    if not found then
        for i, r in ipairs(menu.rows) do
            if r.kind == "item" then menu.selected = i; break end
        end
    end

    menu.open = true
    menu.closing = false
    menu.last_interact = now
    mp.commandv("script-message", "material-osc-menu-state", "true")

    if not was_visible then
        menu.morph:snap(0)
    end
    menu.fade:set(1, 0.18)
    menu.morph:set(1)
    update_hover_target()
    start_menu_anim()

    if menu.idle_timer then menu.idle_timer:kill() end
    menu.idle_timer = mp.add_periodic_timer(0.25, function()
        if not menu.open then return end
        if is_mouse_near_menu() then
            menu.last_interact = mp.get_time()
        elseif (mp.get_time() - menu.last_interact) >= 4.5 then
            close_menu(false)
        end
    end)

    mp.add_timeout(0.04, function()
        if not menu.open then return end

        mp.add_forced_key_binding("MBTN_LEFT", "pop-click", function(ev)
            if ev.event == "down" or ev.event == "press" then
                local mx, my = mp.get_mouse_pos()
                local _, _, _, _, bx, target_by, bw, full_bh = get_layout()
                if mx and my and mx >= bx and mx <= bx + bw and my >= target_by and my <= target_by + full_bh then
                    menu.last_interact = mp.get_time()
                    if hit_close_btn(mx, my) then
                        close_menu(false)
                        return
                    end
                    local hit_idx = hit_row_at(mx, my)
                    if hit_idx and menu.rows[hit_idx] and menu.rows[hit_idx].action then
                        menu.selected = hit_idx
                        update_hover_target()
                        local chosen = menu.rows[hit_idx]
                        if chosen.keep_open then
                            chosen.action()
                            request_menu_refresh()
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
            local mx, my = mp.get_mouse_pos()
            if not mx or not my then return end
            if is_mouse_near_menu() then
                menu.last_interact = mp.get_time()
            end
            local c_hov = hit_close_btn(mx, my)
            local hit_idx = hit_row_at(mx, my)
            local changed = false
            if c_hov ~= menu.close_hov then
                menu.close_hov = c_hov
                changed = true
            end
            if hit_idx and hit_idx ~= menu.selected then
                menu.selected = hit_idx
                update_hover_target()
                changed = true
            end
            if changed then if not menu.anim_timer then menu.anim_timer = mp.add_periodic_timer(1 / 100, tick_menu) else menu.anim_timer:resume() end end
        end)

        mp.add_forced_key_binding("WHEEL_UP", "pop-wup", function() scroll_wheel(-1) end)
        mp.add_forced_key_binding("WHEEL_DOWN", "pop-wdown", function() scroll_wheel(1) end)
    end)

    mp.add_forced_key_binding("UP", "pop-up", function()
        menu.last_interact = mp.get_time() + 1.5
        step_selection(-1)
    end, { repeatable = true })

    mp.add_forced_key_binding("DOWN", "pop-down", function()
        menu.last_interact = mp.get_time() + 1.5
        step_selection(1)
    end, { repeatable = true })

    mp.add_forced_key_binding("ENTER", "pop-enter", function()
        local chosen = menu.rows[menu.selected]
        if chosen and chosen.kind == "item" and chosen.action then
            if chosen.keep_open then
                menu.last_interact = mp.get_time() + 1.5
                chosen.action()
                request_menu_refresh()
            else
                close_menu(false)
                chosen.action()
            end
        end
    end)

    mp.add_forced_key_binding("ESC", "pop-esc", function() close_menu(false) end)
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
    if menu.open and menu.kind == "shader" then request_menu_refresh() end
end)

mp.observe_property("osd-dimensions", "native", function()
    if menu.open or menu.closing then
        menu.hover_ready = false
        update_hover_target()
        start_menu_anim()
    end
end)

-- -----------------------------------------------------------------------------
-- Window Management & Material Telemetry Pill Overlay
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

local tele_ov = mp.create_osd_overlay("ass-events")

local function get_gpu_shader_ms()
    local passes = mp.get_property_native("vo-passes")
    if not passes then return 0.0, 0 end
    local total_ns, pass_count = 0, 0
    if passes.fresh then
        for _, p in ipairs(passes.fresh) do
            total_ns = total_ns + (p.avg or p.last or 0)
            pass_count = pass_count + 1
        end
    end
    return (total_ns / 1000000.0), pass_count
end

local function update_fps_osd()
    if not fps_active then
        tele_ov:remove()
        hover_ov:remove()
        return
    end
    sync_active_state()

    local rw, rh = mp.get_osd_size()
    if not rw or rw <= 0 then rw, rh = 1920, 1080 end
    local s = get_ui_scale(rw, rh)
    local function dp(v) return v * s end

    local paused = mp.get_property_bool("pause", false)
    local spd = mp.get_property_number("speed", 1.0) or 1.0
    local vo_drops = mp.get_property_number("frame-drop-count", 0) or 0
    local dec_drops = mp.get_property_number("decoder-frame-drop-count", 0) or 0
    local drops = vo_drops + dec_drops
    local gpu_ms, pass_cnt = get_gpu_shader_ms()
    local prof_lbl = PROFILE_LABELS[current_profile] or "Native"

    local line1
    if paused then
        line1 = string.format("0.00 FPS (PAUSED)  ·  FPS Drops: %d  ·  %.2f×", drops, spd)
    else
        local vf_fps = mp.get_property_number("estimated-vf-fps", 0) or 0
        local src_fps = mp.get_property_number("container-fps", 23.976) or 23.976
        line1 = string.format("%.2f / %.2f FPS  ·  FPS Drops: %d  ·  %.2f×", vf_fps * spd, src_fps, drops, spd)
    end
    local line2 = string.format("GPU: %.2f ms (%d passes)  ·  %s", gpu_ms, pass_cnt, prof_lbl)

    local ass = assdraw.ass_new()
    local bx, by = dp(18), dp(18)
    local bw, bh = dp(395), dp(62)
    draw_smooth_box(ass, bx, by, bx + bw, by + bh, dp(20), SURFACE_HEX, 0.88)
    draw_smooth_box(ass, bx + dp(10), by + dp(14), bx + dp(14), by + bh - dp(14), dp(2), theme.accent, 0.95)
    draw_mat_text(ass, bx + dp(24), by + dp(22), line1, dp(13.5), "#FFFFFF", 0.96, 4, true)
    draw_mat_text(ass, bx + dp(24), by + dp(43), line2, dp(12.0), "#FFFFFF", 0.68, 4, false)

    tele_ov.res_x = rw
    tele_ov.res_y = rh
    tele_ov.data = ass.text
    tele_ov:update()
end

mp.observe_property("pause", "bool", function()
    if fps_active then update_fps_osd() end
end)

mp.observe_property("speed", "number", function()
    if fps_active then update_fps_osd() end
end)

mp.register_script_message("toggle-fps", function()
    reload_material_theme()
    fps_active = not fps_active
    if fps_active then
        update_fps_osd()
        fps_timer = mp.add_periodic_timer(0.35, update_fps_osd)
    else
        if fps_timer then fps_timer:kill(); fps_timer = nil end
        tele_ov:remove()
    end
    if menu.open and menu.kind == "shader" then request_menu_refresh() end
end)

mp.register_script_message("toggle-pip", function()
    pip_active = not pip_active
    if pip_active then
        mp.set_property_bool("fullscreen", false)
        mp.set_property_bool("ontop", true)
        mp.set_property_bool("border", false)
        mp.set_property("geometry", "30%-24-24")
        show_material_toast("Picture in Picture: ON", "picture_in_picture_alt", 1.5)
    else
        mp.set_property_bool("ontop", false)
        mp.set_property_bool("border", true)
        mp.set_property("geometry", "50%:50%")
        show_material_toast("Picture in Picture: OFF", "pip_exit", 1.5)
    end
end)
EOF

    cat << 'EOF' > "$SCRIPT_DIR/speed_slider.lua"
local mp = require 'mp'
local assdraw = require 'mp.assdraw'

-- =============================================================================
-- Material You Playback Speed Popover (60 FPS Spring Slider + Pill Presets)
-- =============================================================================

local TEXT_FONT = "Google Sans Flex"
local ICON_FONT = "Material Symbols Rounded"
local SURFACE_HEX = "#050708"
local SECONDARY_HEX = "#CAC4D0"

local MIN_SPEED = 0.25
local MAX_SPEED = 4.0
local RATIO = MAX_SPEED / MIN_SPEED
local PRESETS = { 0.5, 0.75, 1.0, 1.25, 1.5, 2.0 }

local theme = {
    accent = "#1e00ff",
    dpi_cfg = "2.5",
}

local function reload_material_theme()
    local p = mp.find_config_file("script-opts/material-osc.conf")
        or mp.command_native({"expand-path", "~~/script-opts/material-osc.conf"})
    if not p then return end
    local f = io.open(p, "r")
    if not f then return end
    for line in f:lines() do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k and v then
            v = v:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
            if k == "accent_color" and v:match("^#%x%x%x%x%x%x$") then
                theme.accent = v
            elseif k == "dpi_scale" then
                theme.dpi_cfg = v
            end
        end
    end
    f:close()
end
reload_material_theme()

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function smooth_step(t)
    t = clamp(t, 0, 1)
    return t * t * (3 - 2 * t)
end

local function new_spring(initial, stiffness, damping)
    local s = { value = initial or 0, target = initial or 0, vel = 0, stiffness = stiffness or 540, damping = damping or 36, last_t = mp.get_time() }
    function s:set(t)
        if math.abs(self.target - t) > 0.0001 and not self:running() then self.last_t = mp.get_time() end
        self.target = t
    end
    function s:snap(t) self.value, self.target, self.vel, self.last_t = t, t, 0, mp.get_time() end
    function s:update(now)
        local dt = clamp(now - self.last_t, 0, 1 / 30)
        self.last_t = now
        local steps = math.max(1, math.ceil(dt * 240))
        local h = dt / steps
        for _ = 1, steps do
            local acc = self.stiffness * (self.target - self.value) - self.damping * self.vel
            self.vel = self.vel + acc * h
            self.value = self.value + self.vel * h
        end
        if math.abs(self.target - self.value) < 0.004 and math.abs(self.vel) < 0.03 then
            self.value, self.vel = self.target, 0
        end
        return self.value
    end
    function s:running() return math.abs(self.target - self.value) >= 0.004 or math.abs(self.vel) >= 0.03 end
    return s
end

local function new_tween(initial, duration)
    local tw = { value = initial or 0, from = initial or 0, target = initial or 0, start_t = mp.get_time(), dur = duration or 0.16, active = false }
    function tw:set(target, dur)
        local now = mp.get_time()
        if self.active and math.abs(self.target - target) < 0.0001 then return end
        if not self.active and math.abs(self.value - target) < 0.0001 then self.target = target; return end
        self.from, self.target, self.start_t, self.dur, self.active = self.value, target, now, dur or self.dur, true
    end
    function tw:snap(t) self.value, self.from, self.target, self.active = t, t, t, false end
    function tw:update(now)
        if not self.active then return self.value end
        local p = clamp((now - self.start_t) / math.max(0.001, self.dur), 0, 1)
        self.value = self.from + (self.target - self.from) * smooth_step(p)
        if p >= 1 then self.value, self.active = self.target, false end
        return self.value
    end
    function tw:running() return self.active end
    return tw
end

local color_cache = {}
local function ass_color(hex)
    local c = color_cache[hex]
    if c then return c end
    local r, g, b = tostring(hex or ""):match("#?(%x%x)(%x%x)(%x%x)")
    if not r then return "FFFFFF" end
    c = b .. g .. r
    color_cache[hex] = c
    return c
end

local function ass_alpha(opacity)
    return string.format("%02X", math.floor(255 - 255 * clamp(opacity, 0, 1) + 0.5))
end

local function draw_smooth_box(ass, x1, y1, x2, y2, radius, hex_col, opacity)
    if x2 <= x1 or y2 <= y1 or opacity <= 0.002 then return end
    local w, h = x2 - x1, y2 - y1
    local r = clamp(radius or 0, 0, math.min(w / 2, h / 2))
    local k = 0.5522847498
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%.1f,%.1f)\\bord0\\shad0\\1c&H%s&\\1a&H%s&}", x1, y1, ass_color(hex_col), ass_alpha(opacity)))
    ass:draw_start()
    if r <= 0.5 then
        ass:rect_cw(0, 0, w, h)
    else
        ass:round_rect_cw(0, 0, w, h, r)
    end
    ass:draw_stop()
end

local function draw_mat_text(ass, x, y, text, px_size, hex_col, opacity, align, bold)
    if opacity <= 0.002 then return end
    ass:new_event()
    ass:append(string.format(
        "{\\an%d\\pos(%.1f,%.1f)\\bord0\\shad0\\fn%s\\fs%d%s\\1c&H%s&\\1a&H%s&\\q2}%s",
        align or 5, x, y, TEXT_FONT, math.max(1, math.floor(px_size + 0.5)),
        bold and "\\b600" or "", ass_color(hex_col or "#FFFFFF"), ass_alpha(opacity), tostring(text)
    ))
end

local function draw_mat_icon(ass, x, y, ligature, px_size, hex_col, opacity)
    if opacity <= 0.002 then return end
    ass:new_event()
    ass:append(string.format(
        "{\\an5\\pos(%.1f,%.1f)\\bord0\\shad0\\fn%s\\fs%d\\1c&H%s&\\1a&H%s&}%s",
        x, y, ICON_FONT, math.max(1, math.floor(px_size + 0.5)),
        ass_color(hex_col or "#FFFFFF"), ass_alpha(opacity), ligature
    ))
end

local function speed_to_t(spd)
    spd = clamp(spd, MIN_SPEED, MAX_SPEED)
    return math.log(spd / MIN_SPEED) / math.log(RATIO)
end

local function t_to_speed(t)
    t = clamp(t, 0.0, 1.0)
    local raw = MIN_SPEED * (RATIO ^ t)
    if math.abs(raw - 1.0) < 0.03 then return 1.0 end
    return math.floor(raw * 20 + 0.5) / 20
end

local ov = mp.create_osd_overlay("ass-events")
local ui = {
    open = false,
    closing = false,
    dragging = false,
    hovered_chip = nil,
    close_hov = false,
    reset_hov = false,
    slider_hov = false,
    fade = new_tween(0, 0.13),
    morph = new_spring(0, 680, 42),
    t_spring = new_spring(speed_to_t(1.0), 620, 38),
    knob_spring = new_spring(0, 520, 30),
    anim_timer = nil,
    idle_timer = nil,
    last_interact = 0,
    last_outside_close = 0,
}

local function get_box()
    local rw, rh = mp.get_osd_size()
    if not rw or rw <= 0 or not rh or rh <= 0 then rw, rh = 1920, 1080 end
    local raw = (theme.dpi_cfg ~= "auto" and tonumber(theme.dpi_cfg))
        or (mp.get_property_number("display-hidpi-scale", 2.0) or 2.0)
    local s = math.min(clamp(raw, 0.75, 4.0), math.max(0.75, math.min((rh - 110) / 146, (rw - 40) / 348)))
    local function dp(v) return v * s end

    local bw, bh = dp(348), dp(146)
    local bx = math.max(dp(12), rw - bw - dp(16))
    local by = math.max(dp(12), rh - bh - dp(86))
    return rw, rh, dp, bx, by, bw, bh
end

local function get_chip_rect(dp, bx, by, bw, idx)
    local pad_x = dp(16)
    local gap = dp(6)
    local cw = (bw - pad_x * 2 - gap * (#PRESETS - 1)) / #PRESETS
    local cx = bx + pad_x + (idx - 1) * (cw + gap)
    local cy = by + dp(98)
    local ch = dp(32)
    return cx, cy, cw, ch
end

local function render()
    local op = clamp(ui.fade.value, 0, 1)
    if op <= 0.003 and not ui.open then
        ov:remove()
        return
    end

    local rw, rh, dp, bx, target_by, bw, bh = get_box()
    local m = clamp(ui.morph.value, 0, 1.04)
    local by = target_by
    local cur_w = bw * (0.90 + 0.10 * m)
    local cur_h = bh * (0.86 + 0.14 * m)
    local card_bx = bx + bw - cur_w
    local card_by = target_by + bh - cur_h
    local shell_op = ui.open and (0.53 + op * 0.43) or (op * 0.96)
    local content_op = op * smooth_step(clamp((m - 0.20) / 0.80, 0, 1))

    local spd = mp.get_property_number("speed", 1.0) or 1.0
    local t = clamp(ui.t_spring.value, 0, 1)
    local t_one = speed_to_t(1.0)
    local knob_act = clamp(ui.knob_spring.value, 0, 1)

    local ass = assdraw.ass_new()

    -- 1. Material Surface (exact SettingsDialogHost button-to-card morph)
    draw_smooth_box(ass, card_bx, card_by, card_bx + cur_w, card_by + cur_h, dp(28), SURFACE_HEX, shell_op)
    op = content_op
    if op <= 0.01 then
        ov.res_x = rw
        ov.res_y = rh
        ov.data = ass.text
        ov:update()
        return
    end

    -- 2. Header (matching material-osc ChapterHeader)
    local h_cy = by + dp(27)
    draw_mat_text(ass, bx + dp(22), h_cy, "Playback Speed", dp(18.5), "#FFFFFF", op * 0.78, 4, true)

    local badge_str = string.format("%.2f×", spd)
    local reset_cx = bx + bw - dp(60)
    local close_cx = bx + bw - dp(26)
    draw_mat_text(ass, reset_cx - dp(22), h_cy, badge_str, dp(14.5), "#FFFFFF", op * 0.95, 6, true)

    if ui.reset_hov then
        draw_smooth_box(ass, reset_cx - dp(16), h_cy - dp(16), reset_cx + dp(16), h_cy + dp(16), dp(16), "#FFFFFF", 0.15 * op)
    end
    draw_mat_icon(ass, reset_cx, h_cy, "restart_alt", dp(19), "#FFFFFF", op * (ui.reset_hov and 1.0 or 0.74))

    if ui.close_hov then
        draw_smooth_box(ass, close_cx - dp(16), h_cy - dp(16), close_cx + dp(16), h_cy + dp(16), dp(16), "#FFFFFF", 0.15 * op)
    end
    draw_mat_icon(ass, close_cx, h_cy, "close", dp(19), "#FFFFFF", op * (ui.close_hov and 1.0 or 0.74))

    -- 3. Material You Gapped Slider Track
    local sx = bx + dp(20)
    local sw = bw - dp(40)
    local sy = by + dp(70)
    local track_h = dp(5) + dp(2) * knob_act
    local kx = sx + t * sw
    local one_x = sx + t_one * sw
    local gap = dp(6)

    if kx - gap > sx + dp(2) then
        draw_smooth_box(ass, sx, sy - track_h / 2, kx - gap, sy + track_h / 2, track_h / 2, theme.accent, 0.96 * op)
    end
    if sx + sw > kx + gap + dp(2) then
        draw_smooth_box(ass, kx + gap, sy - track_h / 2, sx + sw, sy + track_h / 2, track_h / 2, "#FFFFFF", 0.18 * op)
    end

    if math.abs(kx - one_x) > dp(8) then
        draw_smooth_box(ass, one_x - dp(2), sy - dp(2), one_x + dp(2), sy + dp(2), dp(2), "#FFFFFF", 0.55 * op)
    end

    local thumb_w = dp(4) - dp(1) * knob_act
    local thumb_h = dp(18) + dp(4) * knob_act
    draw_smooth_box(ass, kx - thumb_w / 2, sy - thumb_h / 2, kx + thumb_w / 2, sy + thumb_h / 2, thumb_w / 2, "#FFFFFF", op)

    -- 4. Clickable Preset Capsules
    for i, pval in ipairs(PRESETS) do
        local cx, cy, cw, ch = get_chip_rect(dp, bx, by, bw, i)
        local is_act = (math.abs(spd - pval) < 0.02)
        local is_hov = (ui.hovered_chip == i)

        if is_act then
            draw_smooth_box(ass, cx, cy, cx + cw, cy + ch, ch / 2, theme.accent, (is_hov and 0.55 or 0.42) * op)
        elseif is_hov then
            draw_smooth_box(ass, cx, cy, cx + cw, cy + ch, ch / 2, "#FFFFFF", 0.16 * op)
        else
            draw_smooth_box(ass, cx, cy, cx + cw, cy + ch, ch / 2, "#FFFFFF", 0.08 * op)
        end

        local lbl = (pval % 1 == 0) and string.format("%.1f×", pval) or string.format("%g×", pval)
        draw_mat_text(ass, cx + cw / 2, cy + ch / 2, lbl, dp(12.5), is_act and "#FFFFFF" or SECONDARY_HEX, op * ((is_act or is_hov) and 1.0 or 0.80), 5, is_act)
    end

    ov.res_x = rw
    ov.res_y = rh
    ov.data = ass.text
    ov:update()
end

local function tick_anim()
    local now = mp.get_time()
    ui.fade:update(now)
    ui.morph:update(now)
    ui.t_spring:update(now)
    ui.knob_spring:update(now)
    render()

    local running = ui.fade:running() or ui.morph:running() or ui.t_spring:running() or ui.knob_spring:running()
    if not running then
        if ui.anim_timer then ui.anim_timer:stop() end
        if not ui.open and ui.fade.value <= 0.003 then
            ui.closing = false
            ov:remove()
        end
    end
end

local function start_anim()
    if not ui.anim_timer then
        ui.anim_timer = mp.add_periodic_timer(1 / 100, tick_anim)
    else
        ui.anim_timer:resume()
    end
    tick_anim()
end

local function set_from_mouse()
    local mx = mp.get_mouse_pos()
    if not mx then return end
    local _, _, dp, bx, _, bw = get_box()
    local sx = bx + dp(20)
    local sw = bw - dp(40)
    local t = clamp((mx - sx) / sw, 0.0, 1.0)
    local new_spd = t_to_speed(t)
    mp.set_property_number("speed", new_spd)
    ui.t_spring:snap(speed_to_t(new_spd))
    ui.last_interact = mp.get_time()
    start_anim()
end

local function is_mouse_near()
    local mx, my = mp.get_mouse_pos()
    if not mx or not my then return false end
    local _, rh, dp, bx, by, bw = get_box()
    local pad = dp(48)
    return (mx >= bx - pad and mx <= bx + bw + pad and my >= by - dp(28) and my <= rh)
end

local close_menu
close_menu = function(from_outside)
    if not ui.open then return end
    if from_outside then ui.last_outside_close = mp.get_time() end
    ui.open = false
    ui.closing = true
    ui.dragging = false
    mp.commandv("script-message", "material-osc-menu-state", "false")
    ui.hovered_chip = nil
    ui.close_hov = false
    ui.reset_hov = false
    ui.slider_hov = false
    ui.knob_spring:set(0)
    if ui.idle_timer then ui.idle_timer:kill(); ui.idle_timer = nil end
    mp.remove_key_binding("spd-click")
    mp.remove_key_binding("spd-wup")
    mp.remove_key_binding("spd-wdown")
    mp.remove_key_binding("spd-reset")
    mp.remove_key_binding("spd-right")
    mp.remove_key_binding("spd-left")
    mp.remove_key_binding("spd-esc")

    ui.fade:set(0, 0.16)
    ui.morph:set(0)
    start_anim()
end

mp.observe_property("mouse-pos", "native", function(_, pos)
    if not ui.open or type(pos) ~= "table" or not pos.x or not pos.y then return end
    local mx, my = pos.x, pos.y
    if is_mouse_near() then ui.last_interact = mp.get_time() end
    if ui.dragging then
        set_from_mouse()
        return
    end
    local _, _, dp, bx, by, bw = get_box()
    local h_cy = by + dp(27)
    local c_hov = (math.abs(mx - (bx + bw - dp(26))) <= dp(18) and math.abs(my - h_cy) <= dp(18))
    local r_hov = (math.abs(mx - (bx + bw - dp(60))) <= dp(18) and math.abs(my - h_cy) <= dp(18))
    local s_hov = (mx >= bx + dp(12) and mx <= bx + bw - dp(12) and my >= by + dp(50) and my <= by + dp(90))
    local ch_idx = nil
    for i = 1, #PRESETS do
        local cx, cy, cw, ch = get_chip_rect(dp, bx, by, bw, i)
        if mx >= cx and mx <= cx + cw and my >= cy and my <= cy + ch then ch_idx = i; break end
    end
    if c_hov ~= ui.close_hov or r_hov ~= ui.reset_hov or ch_idx ~= ui.hovered_chip or s_hov ~= ui.slider_hov then
        ui.close_hov, ui.reset_hov, ui.hovered_chip, ui.slider_hov = c_hov, r_hov, ch_idx, s_hov
        ui.knob_spring:set(s_hov and 0.6 or 0)
        if not ui.anim_timer then ui.anim_timer = mp.add_periodic_timer(1 / 100, tick_anim) else ui.anim_timer:resume() end
    end
end)

local function open_menu()
    local now = mp.get_time()
    if not ui.open and (now - ui.last_outside_close) < 0.22 then return end
    if ui.open then close_menu(false); return end

    reload_material_theme()
    mp.commandv("script-message", "close-other-menus", "speed")
    local was_vis = ui.fade.value > 0.05
    ui.open = true
    ui.closing = false
    ui.dragging = false
    mp.commandv("script-message", "material-osc-menu-state", "true")
    ui.hovered_chip = nil
    ui.close_hov = false
    ui.reset_hov = false
    ui.last_interact = now
    ui.t_spring:snap(speed_to_t(mp.get_property_number("speed", 1.0) or 1.0))
    if not was_vis then ui.morph:snap(0) end
    ui.fade:set(1, 0.22)
    ui.morph:set(1)
    start_anim()

    if ui.idle_timer then ui.idle_timer:kill() end
    ui.idle_timer = mp.add_periodic_timer(0.25, function()
        if not ui.open then return end
        if ui.dragging or is_mouse_near() then
            ui.last_interact = mp.get_time()
        elseif (mp.get_time() - ui.last_interact) >= 4.5 then
            close_menu(false)
        end
    end)

    mp.add_timeout(0.04, function()
        if not ui.open then return end
        mp.add_forced_key_binding("MBTN_LEFT", "spd-click", function(ev)
            if ev.event == "down" or ev.event == "press" then
                local mx, my = mp.get_mouse_pos()
                local _, _, dp, bx, by, bw, bh = get_box()
                if mx and my and mx >= bx and mx <= bx + bw and my >= by and my <= by + bh then
                    ui.last_interact = mp.get_time()
                    local h_cy = by + dp(27)
                    if math.abs(mx - (bx + bw - dp(26))) <= dp(18) and math.abs(my - h_cy) <= dp(18) then
                        close_menu(false)
                        return
                    end
                    if math.abs(mx - (bx + bw - dp(60))) <= dp(18) and math.abs(my - h_cy) <= dp(18) then
                        mp.set_property_number("speed", 1.0)
                        return
                    end
                    for i = 1, #PRESETS do
                        local cx, cy, cw, ch = get_chip_rect(dp, bx, by, bw, i)
                        if mx >= cx and mx <= cx + cw and my >= cy and my <= cy + ch then
                            mp.set_property_number("speed", PRESETS[i])
                            return
                        end
                    end
                    if my >= by + dp(48) and my <= by + dp(92) then
                        ui.dragging = true
                        ui.knob_spring:set(1)
                        set_from_mouse()
                    end
                else
                    close_menu(true)
                end
            elseif ev.event == "up" then
                ui.dragging = false
                ui.knob_spring:set(ui.slider_hov and 0.6 or 0)
                start_anim()
            end
        end, { complex = true })

        mp.add_forced_key_binding("WHEEL_UP", "spd-wup", function()
            ui.last_interact = mp.get_time()
            local cur = mp.get_property_number("speed", 1.0) or 1.0
            mp.set_property_number("speed", math.min(MAX_SPEED, math.floor((cur + 0.05) * 20 + 0.5) / 20))
        end)

        mp.add_forced_key_binding("WHEEL_DOWN", "spd-wdown", function()
            ui.last_interact = mp.get_time()
            local cur = mp.get_property_number("speed", 1.0) or 1.0
            mp.set_property_number("speed", math.max(MIN_SPEED, math.floor((cur - 0.05) * 20 + 0.5) / 20))
        end)
    end)

    mp.add_forced_key_binding("MBTN_RIGHT", "spd-reset", function()
        ui.last_interact = mp.get_time() + 1.0
        mp.set_property_number("speed", 1.0)
    end)

    mp.add_forced_key_binding("RIGHT", "spd-right", function()
        ui.last_interact = mp.get_time() + 1.0
        local cur = mp.get_property_number("speed", 1.0) or 1.0
        mp.set_property_number("speed", math.min(MAX_SPEED, math.floor((cur + 0.05) * 20 + 0.5) / 20))
    end, { repeatable = true })

    mp.add_forced_key_binding("LEFT", "spd-left", function()
        ui.last_interact = mp.get_time() + 1.0
        local cur = mp.get_property_number("speed", 1.0) or 1.0
        mp.set_property_number("speed", math.max(MIN_SPEED, math.floor((cur - 0.05) * 20 + 0.5) / 20))
    end, { repeatable = true })

    mp.add_forced_key_binding("ESC", "spd-esc", function() close_menu(false) end)
end

mp.observe_property("speed", "number", function(_, val)
    if (ui.open or ui.closing) and not ui.dragging then
        ui.t_spring:set(speed_to_t(val or 1.0))
        if not ui.anim_timer then ui.anim_timer = mp.add_periodic_timer(1 / 100, tick_anim) else ui.anim_timer:resume() end
    end
end)

mp.observe_property("osd-dimensions", "native", function()
    if ui.open or ui.closing then start_anim() end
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
vulkan-swap-mode=auto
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
focus-on=all
macos-app-activation-policy=regular
window-dragging=no
input-vo-keyboard=yes
autofit=75%
autofit-larger=85%x85%
geometry=50%:50%
keepaspect-window=yes
border-background=color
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