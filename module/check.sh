#!/system/bin/sh
# DaddyFox - GT7 OTA Adaptive safe checks
match_note() {
    note="/sys/module/$1/notes/.note.gnu.build-id"
    [ -r "$note" ] || return 1
    note_hash="$(sha256sum "$note")" || return 1
    [ "${note_hash%% *}" = "$2" ]
}
check_target() {
    MODDIR="$1"
    [ "$(getprop ro.product.model)" = RMX6688 ] || { echo "机型不匹配：仅支持 RMX6688"; return 1; }
    [ -d /sys/firmware/devicetree/base/soc/dsi@32490000/oplus,panel_ae031_p_3_a0026_dsi_vdo ] || { echo "AE031 面板节点缺失"; return 1; }

    echo "固件：$(getprop ro.build.display.id)"
    echo "OTA：$(getprop ro.build.version.ota)"

    # The prebuilt KO has no source; retain the exact known kernel ABI gate.
    [ "$(uname -r)" = '6.6.118-android15-8-g149700ce2142-abogki498046332-lotus-4k' ] || { echo "内核 ABI 未验证，安全暂停"; return 1; }

    # Only the known, verified display stack is currently allow-listed.
    match_note mediatek_drm 75ead95c2957ea0921109d0def23cb9ba95e04c098b9a52a5f5e142b671c5ee2 || { echo "DRM Build ID 未验证或不可读"; return 1; }
    match_note oplus_display_dsi_primary 83bcedd6ec42af8424680b7a418b57c73be879d82173d7562764ee3f6162a233 || { echo "DSI Build ID 未验证或不可读"; return 1; }
    match_note mtk_panel_ext 4fa9a44fcf4db3ffde455d38a77e50080dc02f6103df8d01c58c0032456b4f2e || { echo "Panel 扩展 Build ID 未验证或不可读"; return 1; }

    LEGACY_ID='gt7_ae031_lotus_trial'
    for root in /data/adb/modules /data/adb/modules_update; do
        if [ -d "$root/$LEGACY_ID" ] && [ ! -f "$root/$LEGACY_ID/disable" ]; then
            echo "旧版模块仍处于启用状态；请先停用旧版并重启"
            return 1
        fi
    done

    for old in gt7_disp_165 rmx6688_165_mode rmx6688_150_mode gt7_mtk_display_probe; do
        for root in /data/adb/modules /data/adb/modules_update; do
            if [ -d "$root/$old" ] && [ ! -f "$root/$old/disable" ]; then
                echo "发现未禁用的冲突模块 $old"
                return 1
            fi
        done
    done

    for old in /data/adb/post-fs-data.d/gt7disp.sh /data/adb/service.d/gt7watch.sh /sys/module/gt7_disp* /sys/module/rmx6688_* /sys/module/mtk_display_oc /sys/module/disp_oc; do
        if [ -e "$old" ]; then
            echo "发现冲突组件：$old"
            return 1
        fi
    done

    digest="$(sha256sum "$MODDIR/gt7_trial.ko")" || return 1
    [ "${digest%% *}" = '83425c9899ce48e712a5d11f52524da54005412f6efaff916eb0b6d19e341d0f' ] || { echo "KO 校验失败"; return 1; }
    return 0
}
