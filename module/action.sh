#!/system/bin/sh
D=${0%/*}
echo "请通过本模块的 WebUI 选择刷新率。操作按钮只显示状态。"
sh "$D/control.sh" status
if [ -f "$D/boot.log" ]; then tail -n 22 "$D/boot.log"; fi
echo "===== 驱动与显示偏好 ====="
cat /sys/module/rmx6688_165_mode/parameters/status
cmd display get-user-preferred-display-mode 0
echo "peak=$(settings get system peak_refresh_rate) min=$(settings get system min_refresh_rate)"
if [ -f "$D/previous.log" ]; then echo "===== 升级前 ====="; tail -n 8 "$D/previous.log"; fi

echo "===== 链路失败摘要 ====="
dmesg | grep 'rmx6688_165_mode: PHY' | sed -nE 's/.*(expected_rate=[0-9]+ actual_rate=[0-9]+ hopping=[0-9]+ ret=-?[0-9]+).*/\1/p' | tail -n 8
