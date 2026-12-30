#!/system/bin/sh
D=${0%/*}
[ "$D" != "$0" ] || exit 1
umask 077
PATH=/system/bin:/system/xbin:$PATH
export PATH
S=/sys/module/rmx6688_165_mode/parameters/status
fail(){ echo "$1"; exit 1; }
live(){ [ -r "$S" ] && grep -q 'installed=1' "$S"; }
ltpo_status(){
    if [ -f "$D/config/ltpo_enabled" ]; then
        echo "ltpo=enabled"
    else
        echo "ltpo=disabled"
    fi
    if [ -r "$D/config/state" ]; then
        echo "ltpo_detail=$(sed -n '1p' "$D/config/state")"
    fi
}
ltpo_enable(){
    mkdir -p "$D/config" || fail "无法创建LTPO配置目录"
    [ -x "$D/bin/ltpo_control.sh" ] || fail "LTPO控制脚本缺失"
    : > "$D/config/ltpo_enabled" || fail "无法启用LTPO管理"
    sh "$D/bin/ltpo_control.sh" apply >> "$D/config/runtime.log" 2>&1 || true
    if [ ! -s "$D/config/watch.pid" ] || ! kill -0 "$(sed -n '1p' "$D/config/watch.pid")" 2>/dev/null; then
        (sh "$D/bin/ltpo_control.sh" watch >/dev/null 2>&1) &
    fi
    echo "LTPO管理已启用；$(sed -n '1p' "$D/config/state" 2>/dev/null)"
}
ltpo_disable(){
    rm -f "$D/config/ltpo_enabled"
    [ -x "$D/bin/ltpo_control.sh" ] && sh "$D/bin/ltpo_control.sh" restore >> "$D/config/runtime.log" 2>&1 || true
    echo "LTPO管理已关闭，已尝试恢复启用前保存的设置"
}
case "${1:-}" in
    ltpo-status) ltpo_status; exit 0;;
    ltpo-enable) ltpo_enable; exit 0;;
    ltpo-disable) ltpo_disable; exit 0;;
esac
allowed(){
    case "$1" in
        1280x2800-*) ;;
        *) return 1;;
    esac
    case "${1#*-}" in 60|90|120|144|165) return 0;; *) return 1;; esac
}
scan(){
    DISPLAY_FILE="$D/.display_dump.$$"
    SF_MAP=""
    ACTIVE_LINE=""
    ACTIVE_MODE=""
    SNAP=""

    dumpsys display > "$DISPLAY_FILE" 2>/dev/null
    if [ ! -s "$DISPLAY_FILE" ]; then
        rm -f "$DISPLAY_FILE"
        return 1
    fi

    SF_MAP="$(sed -nE 's/.*DisplayMode\{id=([0-9]+), width=([0-9]+), height=([0-9]+),.*peakRefreshRate=([0-9.]+),.*/\1|\2x\3|\4/p' "$DISPLAY_FILE" | awk -F'|' '{hz=int($3+0.5); if (($2=="1280x2800") && (hz==60 || hz==90 || hz==120 || hz==144 || hz==165)) print $1 "|" $2 "-" hz}' | sort -u)"

    ACTIVE_LINE="$(sed -nE 's/.*mActiveSfDisplayMode=DisplayMode\{id=([0-9]+), width=([0-9]+), height=([0-9]+),.*peakRefreshRate=([0-9.]+),.*/\1|\2x\3|\4/p' "$DISPLAY_FILE" | head -n 1)"

    rm -f "$DISPLAY_FILE"

    if [ -n "$ACTIVE_LINE" ]; then
        active_hz="$(printf '%s' "$ACTIVE_LINE" | awk -F'|' '{printf "%d", $3+0.5}')"
        ACTIVE_MODE="$(printf '%s' "$ACTIVE_LINE" | awk -F'|' -v hz="$active_hz" '{print $2 "-" hz}')"
    fi

    [ -n "$ACTIVE_MODE" ] && SNAP="activeMode=$ACTIVE_MODE"

    while IFS='|' read -r sfid mode; do
        if [ -n "$mode" ]; then
            if [ -n "$SNAP" ]; then
                SNAP="$(printf '%s\n%s' "$SNAP" "$mode")"
            else
                SNAP="$mode"
            fi
        fi
    done <<EOF
$SF_MAP
EOF

    [ -n "$SF_MAP" ]
}

has(){ printf '%s\n' "$SNAP" | grep -Fxq "$1"; }
BOOT_MODE=1280x2800-120
selected(){
    if [ -s "$D/session" ]; then cat "$D/session"; else echo "$BOOT_MODE"; fi
}
status(){
    scan
    if [ -f "$D/paused" ]; then echo "state=paused"; echo "detail=$(head -n 1 "$D/paused")"
    elif live; then
        if [ -f "$D/booting" ]; then echo "state=starting"; else echo "state=ready"; fi
    else echo "state=offline"; fi
    echo "bootTarget=$BOOT_MODE"
    echo "target=$(selected)"
    if [ -r "$S" ]; then
        tr ' ' '\n' < "$S" | grep -E '^(phy_switches|phy_failures|link_boosted|dsi_rate|dsi_hopping|last_error)=-?[0-9]+$'
    fi
    echo "peak=$(read_value peak_refresh_rate)"
    echo "min=$(read_value min_refresh_rate)"
    if [ -s "$D/result" ]; then echo "result=$(head -n 1 "$D/result")"; fi
    ltpo_status
    printf '%s\n' "$SNAP" | sed -nE '/^activeMode=/p; /^[0-9]/s/^/mode=/p'
}
valid_number(){ printf '%s\n' "$1" | grep -Eq '^-?[0-9]+([.][0-9]+)?$'; }
read_value(){
    for method in primary alternate; do
        if [ "$method" = primary ]; then
            got="$(settings get system "$1" 2>/dev/null)"
        else
            got="$(cmd settings get system "$1" 2>/dev/null)"
        fi
        if [ "$got" = null ] || valid_number "$got"; then printf '%s\n' "$got"; return 0; fi
    done
    return 1
}
setting(){
    if [ "$2" = null ]; then
        settings delete system "$1" >/dev/null || cmd settings delete system "$1" >/dev/null
    else
        valid_number "$2" || return 1
        settings put system "$1" "$2" >/dev/null || cmd settings put system "$1" "$2" >/dev/null
    fi
    check="$(read_value "$1")" || return 1
    [ "$check" = "$2" ] && return 0
    case "$check" in "$2".0|"$2".00|"$2".000) return 0;; esac
    return 1
}
pref_read(){
    pref="$(cmd display get-user-preferred-display-mode 0 2>/dev/null | sed -nE 's/^User preferred display mode: (null|[0-9]+ [0-9]+ [0-9]+([.][0-9]+)?)$/\1/p')"
    [ -n "$pref" ] || pref=unknown
}
# Repair any inverted Android refresh-rate limits (min > peak).
# Keep the peak untouched; dropping the floor to 0 lets the display policy choose safely.
repair_limits(){
    # Scene's SurfaceFlinger mode selector is authoritative on this device.
    # Do not rewrite Android min/peak settings as part of mode switching.
    scan
    [ -n "$SF_MAP" ]
}

backup(){
    [ ! -s "$D/baseline" ] || return 0
    hi="$(read_value peak_refresh_rate)" || return 1
    lo="$(read_value min_refresh_rate)" || return 1
    [ "$hi" = null ] || valid_number "$hi" || return 1
    [ "$lo" = null ] || valid_number "$lo" || return 1
    pref_read
    printf '%s\n' "$hi" "$lo" "$pref" > "$D/base.tmp" && mv -f "$D/base.tmp" "$D/baseline" && sync
}
restore_values(){
    setting min_refresh_rate 0 || :
    setting peak_refresh_rate "$hi" || return 1
    setting min_refresh_rate "$lo"
}
restore(){
    [ -s "$D/baseline" ] || return 0
    hi="$(sed -n '1p' "$D/baseline")"
    lo="$(sed -n '2p' "$D/baseline")"
    old="$(sed -n '3p' "$D/baseline")"
    failed=0
    restore_values || failed=1
    if [ -f "$D/preferred" ]; then
        case "$old" in
          null) cmd display clear-user-preferred-display-mode 0 >/dev/null || return 1;;
          unknown) ;;
          *) printf '%s\n' "$old" | grep -Eq '^[0-9]+ [0-9]+ [0-9]+([.][0-9]+)?$' || return 1
             set -- $old
             cmd display set-user-preferred-display-mode "$1" "$2" "$3" 0 >/dev/null || return 1;;
        esac
        mv -f "$D/preferred" "$D/old.pref" || return 1
    fi
    [ "$failed" = 0 ] || return 1
    mv -f "$D/baseline" "$D/previous.base"
}
apply_mode(){
    why="恢复显示偏好失败"
    if [ "$1" = system ]; then restore; return $?; fi
    why="驱动未就绪"
    live || return 1
    scan
    why="SurfaceFlinger 尚未公布所选档位"
    sfid="$(printf '%s\n' "$SF_MAP" | awk -F'|' -v wanted="$1" '$2==wanted {print $1; exit}')"
    [ -n "$sfid" ] || return 1
    res=${1%-*}
    freq=${1#*-}
    why="SurfaceFlinger Binder 请求失败"
    service call SurfaceFlinger 1035 i32 "$sfid" >/dev/null 2>&1 || return 1
    # Binder commonly returns Parcel(NULL); verify the active mode separately.
    return 0
}
case "$1" in
 status) status; exit 0;;
 available) live || exit 1; scan; has "$BOOT_MODE"; exit $?;;
 repair) repair_limits; exit $?;;
 restore) restore; exit $?;;
 resume)
    [ -f "$D/paused" ] || fail "无需恢复"
    [ ! -f "$D/disable" ] && [ ! -f "$D/remove" ] || fail "请先检查模块启用状态"
    if [ -f "$D/booting" ]; then mv -f "$D/booting" "$D/prior.boot" || exit 1; fi
    mv -f "$D/paused" "$D/prior.pause" && sync || exit 1
    echo "已允许下次开机加载"; exit 0;;
 pause)
    echo "已手动暂停，下次开机不加载" > "$D/paused" && sync || exit 1
    restore || fail "已暂停，显示设置恢复失败"
    echo "已恢复系统设置，重启后不再加载"; exit 0;;
 boot) target="$BOOT_MODE";;
 set) target="$2";;
 *) fail "不支持的操作";;
esac
[ ! -e "$D/paused" ] && [ ! -e "$D/disable" ] && [ ! -e "$D/remove" ] || fail "模块已暂停"
if [ "$1" = set ] && [ -e "$D/booting" ]; then fail "启动保护中，请稍后刷新"; fi
[ "$target" = system ] || allowed "$target" || fail "无效档位"
warning=""
repair_limits || fail "无法读取 SurfaceFlinger 显示模式列表"
save_session(){
    printf '%s\n' "$1" > "$D/session.tmp" && mv -f "$D/session.tmp" "$D/session"
}
link_error(){
    grep -Eq 'phy_failures=[1-9]|last_error=-[1-9]' "$S"
}
wait_active(){
    wanted="$1"
    tries="${2:-10}"
    n=0
    while [ "$n" -lt "$tries" ]; do
        scan
        has "activeMode=$wanted" && return 0
        n=$((n+1))
        sleep 1
    done
    scan
    has "activeMode=$wanted"
}
fallback(){
    reason="$1"
    warning=""
    if apply_mode "$BOOT_MODE" && wait_active "$BOOT_MODE" 10; then
        save_session "$BOOT_MODE" || :
        response="已确认回到 120 Hz"
        rc=0
    else
        if restore; then
            save_session system || :
            response="未能确认 120 Hz，已恢复原系统显示偏好"
            rc=0
        else
            response="未能确认回退，也未能完整恢复原设置；请暂停开机加载并检查日志"
            rc=1
        fi
    fi
    echo "$reason。$response" > "$D/result"
    cat "$D/result"
    exit "$rc"
}
extra=0
case "$target" in 1280x2800-165) extra=1;; esac
if [ "$extra" = 1 ] && link_error; then
    fallback "驱动已有链路错误，已停止超频请求"
fi
# First-use workaround based on device observations: direct 120->165 can
# produce a transient panel artifact, while 144->165 was observed stable.
# Prime the high-rate path through 144 Hz only for a direct 120->165 request.
if [ "$target" = "1280x2800-165" ]; then
    scan
    if [ "$ACTIVE_MODE" = "1280x2800-120" ] && has "1280x2800-144"; then
        echo "$(date '+%F %T') first165_prime=144" >> "$D/transition.log"
        if ! apply_mode "1280x2800-144" || ! wait_active "1280x2800-144" 8; then
            fallback "首次165Hz预切换144Hz未确认"
        fi
        sleep 1
        scan
        [ "$ACTIVE_MODE" = "1280x2800-144" ] || fallback "预切换144Hz状态不稳定"
    fi
fi
if ! apply_mode "$target"; then
    [ "$extra" = 0 ] || fallback "$why"
    restore || why="$why，恢复设置失败"
    echo "$why" > "$D/result"
    fail "$why"
fi
if [ "$target" != system ]; then
    # Display mode changes are asynchronous on this device. Poll SurfaceFlinger
    # instead of declaring failure after a fixed 2-second delay.
    if [ "$extra" = 1 ]; then
        live && ! link_error || fallback "显示链路切换失败"
        wait_active "$target" 10 || fallback "系统在 10 秒内未确认目标档位"
        live && ! link_error || fallback "显示链路切换失败"
        if ! grep -q 'dsi_hopping=1' "$S" || ! grep -Eq 'phy_failures=0([[:space:]]|$)' "$S"; then
            fallback "未确认驱动链路状态"
        fi
        rate="$(sed -nE 's/.*dsi_rate=([0-9]+).*/\1/p' "$S" | head -n 1)"
        [ -n "$rate" ] && [ "$rate" -gt 1168 ] || fallback "未确认主机链路提速"
    else
        wait_active "$target" 8 || :
    fi
    if [ "$freq" -gt 120 ] && [ -z "$warning" ]; then
        limit="$(read_value peak_refresh_rate)"
        case "$limit" in
            120.00001|120|120.0)
                setting min_refresh_rate 0 || echo "恢复最低值失败" >&2
                warning="系统将峰值重设为 120，已尝试解除最低值限制";;
        esac
    fi
    if ! has "activeMode=$target"; then
        echo "请求 $target，系统尚未确认。$warning" > "$D/result"
        cat "$D/result"
        [ "$1" != boot ] || exit 2
        save_session "$target" || fail "记录本次选择失败"
        exit 0
    fi
fi
save_session "$target" || fail "记录本次选择失败"
echo "$(date '+%F %T') requested=$target active=$(printf '%s' "$ACTIVE_MODE")" >> "$D/transition.log"
echo "$warning" > "$D/result"
echo "已请求 $target $warning"
exit 0
