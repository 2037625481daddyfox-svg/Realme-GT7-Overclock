#!/system/bin/sh
LEGACY_ID='gt7_ae031_lotus_trial'
OLD_CONFIG="/data/adb/modules/$LEGACY_ID/config"
NEW_CONFIG="$MODPATH/config"

if [ -d "$OLD_CONFIG" ]; then
    mkdir -p "$NEW_CONFIG" || abort "无法创建新版配置目录"
    cp -a "$OLD_CONFIG/." "$NEW_CONFIG/" || abort "旧版配置迁移失败，停止安装"
    ui_print "- 已迁移旧版配置及原始值备份"
else
    ui_print "- 未发现旧版配置，按全新安装处理"
fi

if [ -f "$MODPATH/control.sh" ]; then
    chmod 755 "$MODPATH/control.sh" || abort "无法设置 control.sh 执行权限"
    [ -x "$MODPATH/control.sh" ] || abort "control.sh 执行权限检查失败"
else
    abort "缺少 control.sh，停止安装"
fi
