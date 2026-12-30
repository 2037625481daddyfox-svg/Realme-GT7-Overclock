#!/system/bin/sh
D=${0%/*}
[ "$D" != "$0" ] || exit 1
umask 077
[ ! -f "$D/disable" ] && [ ! -f "$D/remove" ] || exit 0
hold() {
    echo "$1" > "$D/paused"
    echo "$1" >> "$D/boot.log"
    sync
    exit 1
}
[ ! -f "$D/paused" ] || exit 0
[ ! -f "$D/booting" ] || hold "上次启动未确认，已暂停自动加载"
. "$D/check.sh" || hold "检查脚本缺失"
why="$(check_target "$D" 2>&1)" || hold "$why"
boot="$(cat /proc/sys/kernel/random/boot_id)" || exit 1
[ -n "$boot" ] || exit 1
printf '%s\n' "$boot" > "$D/booting" || exit 1
sync || exit 1
echo "1280x2800-120" > "$D/session" || hold "无法初始化开机档位"
: > "$D/result"
echo "GT7 Adaptive 2.8.000 自动加载，开机目标 120 Hz" > "$D/boot.log" || exit 1
echo "model=$(getprop ro.product.model) firmware=$(getprop ro.build.display.id) ota=$(getprop ro.build.version.ota) kernel=$(uname -r)" >> "$D/boot.log"
/system/bin/insmod "$D/gt7_trial.ko" boot_mode=1 verbose=0 >> "$D/boot.log" 2>&1
rc=$?
echo "insmod rc=$rc" >> "$D/boot.log"
[ "$rc" = 0 ] || hold "驱动加载失败，已暂停自动加载"
grep -q 'installed=1' /sys/module/rmx6688_165_mode/parameters/status || hold "驱动未完成初始化，已暂停自动加载"
