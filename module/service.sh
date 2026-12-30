#!/system/bin/sh
D=${0%/*}
[ "$D" != "$0" ] || exit 1
umask 077
stop_boot(){
    echo "$1" > "$D/paused"
    echo "$1" >> "$D/boot.log"
    sh "$D/control.sh" restore >> "$D/boot.log" 2>&1
    sync
    exit 1
}
i=0
while [ "$(getprop sys.boot_completed)" != 1 ]; do
    i=$((i+1))
    [ "$i" -lt 180 ] || stop_boot "系统未在三分钟内启动完成"
    sleep 1
done
echo "boot_completed=$(getprop sys.boot_completed) boot_id=$(cat /proc/sys/kernel/random/boot_id)" >> "$D/boot.log"
echo "driver_status_before=$(cat /sys/module/rmx6688_165_mode/parameters/status 2>/dev/null)" >> "$D/boot.log"
sh "$D/control.sh" repair >> "$D/boot.log" 2>&1 || echo "启动时未能核对刷新率上下限" >> "$D/boot.log"
if [ -f "$D/paused" ]; then
    sh "$D/control.sh" restore >> "$D/boot.log" 2>&1
    exit 0
fi
[ -s "$D/booting" ] && [ "$(cat "$D/booting")" = "$(cat /proc/sys/kernel/random/boot_id)" ] || stop_boot "本次开机未执行驱动加载"
i=0
while ! sh "$D/control.sh" available; do
    i=$((i+1))
    [ "$i" -lt 6 ] || stop_boot "系统没有公布 1280×2800 120 Hz 档位"
    sleep 3
done
[ ! -f "$D/paused" ] || exit 0
n=0
while [ "$n" -lt 3 ]; do
    [ ! -f "$D/paused" ] || exit 0
    n=$((n+1))
    echo "请求档位，第 $n 次" >> "$D/boot.log"
    sh "$D/control.sh" boot >> "$D/boot.log" 2>&1
    rc=$?
    [ "$rc" = 0 ] && break
    grep -Eq 'phy_failures=[1-9]' /sys/module/rmx6688_165_mode/parameters/status && stop_boot "链路错误，已暂停下次加载"
    [ "$n" = 3 ] || sleep 4
done
if [ "$rc" != 0 ]; then
    echo "档位请求未确认，保留手动调节" >> "$D/boot.log"
fi
sleep 15
[ ! -f "$D/paused" ] || exit 0
sh "$D/control.sh" available || stop_boot "显示服务或新档位不可用"
if grep -Eq 'phy_failures=[1-9]' /sys/module/rmx6688_165_mode/parameters/status; then
    stop_boot "检测到链路失败，已暂停下次加载"
fi
mv -f "$D/booting" "$D/verified" || stop_boot "启动确认失败"
echo "driver_status_after=$(cat /sys/module/rmx6688_165_mode/parameters/status 2>/dev/null)" >> "$D/boot.log"
echo "display_active=$(cmd display get-active-mode 0 2>/dev/null | tr '\n' ';')" >> "$D/boot.log"
dmesg | grep -iE 'rmx6688_165_mode|dsi|panel|phy|display' | tail -100 >> "$D/boot.log" 2>&1
echo "驱动启动检查完成，开机目标 120 Hz。165 Hz 仅供手动选择" >> "$D/boot.log"
sync

# Optional integrated LTPO/ADFR policy. Disabled by default; only runs after
# the user explicitly enables it in WebUI.
if [ -f "$D/config/ltpo_enabled" ] && [ -x "$D/bin/ltpo_control.sh" ]; then
    sleep 5
    sh "$D/bin/ltpo_control.sh" apply >> "$D/config/runtime.log" 2>&1 || true
    (sh "$D/bin/ltpo_control.sh" watch >/dev/null 2>&1) &
fi
