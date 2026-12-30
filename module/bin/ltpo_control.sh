#!/system/bin/sh

set -u

BIN_DIR=${0%/*}
MODDIR=${BIN_DIR%/bin}
CONFIG_DIR="$MODDIR/config"
LOG_FILE="$CONFIG_DIR/runtime.log"
STATE_FILE="$CONFIG_DIR/state"
PROP_DIR="$CONFIG_DIR/props"
PROP_BOOT_FILE="$CONFIG_DIR/prop_boot_id"
NODE_BOOT_FILE="$CONFIG_DIR/node_boot_id"
UNSET=__UNIVERSAL_LTPO_UNSET__
RESETPROP=
TARGET_RATE=
FLOOR_RATE=
ADFR_NODE=
MIN_FPS_NODE=
BRIDGE_DIR=
APPLIED_PARTS=
FAILED_PARTS=
WATCH_PID_FILE="$CONFIG_DIR/watch.pid"
POLL_INTERVAL=1
STABLE_SAMPLES=3
REASSERT_EVERY=30
STABLE_MAX_WAIT=20

log_line()
{
	printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$LOG_FILE"
}

write_state()
{
	printf '%s\n' "$1" > "$STATE_FILE"
	log_line "state=$1"
}

boot_id()
{
	cat /proc/sys/kernel/random/boot_id 2>/dev/null
}

find_resetprop()
{
	RESETPROP=$(command -v resetprop 2>/dev/null || true)
	for CANDIDATE in \
		/data/adb/ksu/bin/resetprop \
		/data/adb/magisk/resetprop \
		/data/adb/ap/bin/resetprop; do
		if [ -x "$CANDIDATE" ]; then
			RESETPROP=$CANDIDATE
			break
		fi
	done
	[ -n "$RESETPROP" ] && [ -x "$RESETPROP" ]
}

prop_file()
{
	printf '%s\n' "$1" | tr '.' '_'
}

save_prop_backups()
{
	BOOT=$(boot_id)
	SAVED_BOOT=$(sed -n '1p' "$PROP_BOOT_FILE" 2>/dev/null || true)
	[ -n "$BOOT" ] || return 1
	[ "$SAVED_BOOT" != "$BOOT" ] || return 0
	mkdir -p "$PROP_DIR"
	for PROP in \
		ro.surface_flinger.use_content_detection_for_refresh_rate \
		debug.oplus.display.dynamic_fps_switch \
		vendor.display.enable_idle_content_fps_hint \
		vendor.display.enable_optimal_refresh_rate \
		vendor.display.disable_content_fps_hint; do
		VALUE=$(getprop "$PROP" 2>/dev/null || true)
		[ -n "$VALUE" ] || VALUE=$UNSET
		printf '%s\n' "$VALUE" > "$PROP_DIR/$(prop_file "$PROP")"
	done
	printf '%s\n' "$BOOT" > "$PROP_BOOT_FILE"
}

set_prop()
{
	PROP=$1
	VALUE=$2
	"$RESETPROP" -n "$PROP" "$VALUE" >/dev/null 2>&1 || {
		log_line "prop=write_failed name=$PROP value=$VALUE"
		FAILED_PARTS="${FAILED_PARTS} prop"
		return 1
	}
	NOW=$(getprop "$PROP" 2>/dev/null || true)
	if [ "$NOW" != "$VALUE" ]; then
		log_line "prop=verify_failed name=$PROP expected=$VALUE actual=$NOW"
		FAILED_PARTS="${FAILED_PARTS} prop"
		return 1
	fi
	log_line "prop=applied name=$PROP value=$NOW"
}

is_oplus_family()
{
	VENDOR="$({
		getprop ro.product.manufacturer
		getprop ro.product.brand
		getprop ro.product.vendor.manufacturer
	} 2>/dev/null | tr '[:upper:]' '[:lower:]')"
	case "$VENDOR" in
		*oneplus*|*oppo*|*oplus*|*realme*) return 0 ;;
	esac
	for NODE in \
		/sys/kernel/oplus_display/adfr_config \
		/sys/devices/virtual/oplus_display_class/oplus_display/adfr_config \
		/sys/class/oplus_display_class/oplus_display/adfr_config; do
		[ -e "$NODE" ] && return 0
	done
	return 1
}

apply_policy_props()
{
	find_resetprop || {
		log_line "prop=resetprop_not_found"
		FAILED_PARTS="${FAILED_PARTS} resetprop"
		return 1
	}
	save_prop_backups || true
	set_prop ro.surface_flinger.use_content_detection_for_refresh_rate false || true
	if is_oplus_family; then
		set_prop debug.oplus.display.dynamic_fps_switch 0 || true
		set_prop vendor.display.enable_idle_content_fps_hint 0 || true
		set_prop vendor.display.enable_optimal_refresh_rate 0 || true
		set_prop vendor.display.disable_content_fps_hint 1 || true
	fi
	APPLIED_PARTS="${APPLIED_PARTS} policy"
}

valid_rate()
{
	case "$1" in
		''|*[!0-9]*) return 1 ;;
	esac
	[ "$1" -ge 30 ] && [ "$1" -le 360 ]
}

integer_rate()
{
	printf '%s\n' "$1" | sed -n 's/^\([0-9][0-9]*\)\(\.[0-9][0-9]*\)\{0,1\}$/\1/p'
}

current_rate()
{
	RAW=$(/system/bin/dumpsys SurfaceFlinger 2>/dev/null | sed -n -E \
		's/.*activeMode=\{id=[0-9]+,.*vsyncRate=([0-9]+)\.[0-9]+ Hz.*/\1/p' | head -n 1)
	integer_rate "$RAW"
}

floor_for_rate()
{
	if [ "$1" -lt 120 ]; then
		printf '%s\n' "$1"
	else
		printf '120\n'
	fi
}

read_target_rate()
{
	LAST_RATE=
	STABLE_COUNT=0
	WAITED=0
	while [ "$WAITED" -lt "$STABLE_MAX_WAIT" ]; do
		RATE=$(current_rate)
		if valid_rate "$RATE"; then
			if [ "$RATE" = "$LAST_RATE" ]; then
				STABLE_COUNT=$((STABLE_COUNT + 1))
			else
				LAST_RATE=$RATE
				STABLE_COUNT=0
			fi
			if [ "$STABLE_COUNT" -ge "$STABLE_SAMPLES" ]; then
				TARGET_RATE=$LAST_RATE
				log_line "target=surfaceflinger_stable hz=$LAST_RATE"
				return 0
			fi
		fi
		WAITED=$((WAITED + 1))
		sleep 1
	done
	if valid_rate "$LAST_RATE"; then
		TARGET_RATE=$LAST_RATE
		log_line "target=surfaceflinger_fallback hz=$LAST_RATE"
		return 0
	fi
	for KEY in peak_refresh_rate user_preferred_refresh_rate user_refresh_rate; do
		RAW=$(/system/bin/settings get system "$KEY" 2>/dev/null || true)
		RATE=$(integer_rate "$RAW")
		if valid_rate "$RATE"; then
			TARGET_RATE=$RATE
			log_line "target=setting key=$KEY raw=$RAW hz=$RATE"
			return 0
		fi
	done
	log_line "target=not_detected"
	return 1
}

setting_file()
{
	printf '%s/setting_%s_%s\n' "$CONFIG_DIR" "$1" "$2"
}

save_setting_once()
{
	NAMESPACE=$1
	KEY=$2
	FILE=$(setting_file "$NAMESPACE" "$KEY")
	[ ! -e "$FILE" ] || return 0
	VALUE=$(/system/bin/settings get "$NAMESPACE" "$KEY" 2>/dev/null || true)
	case "$VALUE" in
		''|null) VALUE=$UNSET ;;
	esac
	printf '%s\n' "$VALUE" > "$FILE"
}

apply_framework_lock()
{
	if [ -z "$TARGET_RATE" ]; then
		read_target_rate || {
			FAILED_PARTS="${FAILED_PARTS} target"
			return 1
		}
	fi
	if [ "$TARGET_RATE" -lt 120 ]; then
		FLOOR_RATE=$TARGET_RATE
	else
		FLOOR_RATE=120
	fi
	printf '%s\n' "$TARGET_RATE" > "$CONFIG_DIR/target_rate"
	printf '%s\n' "$FLOOR_RATE" > "$CONFIG_DIR/floor_rate"
	save_setting_once system min_refresh_rate
	/system/bin/settings put system min_refresh_rate "${TARGET_RATE}.0" >/dev/null 2>&1 || {
		log_line "framework=min_refresh_write_failed target=$TARGET_RATE"
		FAILED_PARTS="${FAILED_PARTS} framework"
		return 1
	}
	NOW=$(/system/bin/settings get system min_refresh_rate 2>/dev/null || true)
	[ "$(integer_rate "$NOW")" = "$TARGET_RATE" ] || {
		log_line "framework=min_refresh_verify_failed expected=$TARGET_RATE actual=$NOW"
		FAILED_PARTS="${FAILED_PARTS} framework"
		return 1
	}
	log_line "framework=min_refresh_locked hz=$TARGET_RATE"
	APPLIED_PARTS="${APPLIED_PARTS} framework"
}

apply_oplus_runtime_off()
{
	is_oplus_family || return 0
	save_setting_once secure settings_shutdown_adfr_oti
	/system/bin/settings put secure settings_shutdown_adfr_oti 3 >/dev/null 2>&1 || {
		log_line "oplus=shutdown_adfr_oti_write_failed"
		FAILED_PARTS="${FAILED_PARTS} oplus_setting"
		return 1
	}
	NOW=$(/system/bin/settings get secure settings_shutdown_adfr_oti 2>/dev/null || true)
	if [ "$NOW" = 3 ]; then
		log_line "oplus=oti_adfr_runtime_off capabilities_untouched"
		APPLIED_PARTS="${APPLIED_PARTS} oplus_setting"
	else
		log_line "oplus=shutdown_adfr_oti_verify_failed actual=$NOW"
		FAILED_PARTS="${FAILED_PARTS} oplus_setting"
		return 1
	fi
}

find_nodes()
{
	ADFR_NODE=
	MIN_FPS_NODE=
	for NODE in \
		/sys/kernel/oplus_display/adfr_config \
		/sys/devices/virtual/oplus_display_class/oplus_display/adfr_config \
		/sys/class/oplus_display_class/oplus_display/adfr_config; do
		if [ -r "$NODE" ] && [ -w "$NODE" ]; then
			ADFR_NODE=$NODE
			break
		fi
	done
	for NODE in \
		/sys/kernel/oplus_display/min_fps \
		/sys/devices/virtual/oplus_display_class/oplus_display/min_fps \
		/sys/class/oplus_display_class/oplus_display/min_fps; do
		if [ -r "$NODE" ] && [ -w "$NODE" ]; then
			MIN_FPS_NODE=$NODE
			break
		fi
	done
}

uint_value()
{
	case "$1" in
		0x*|0X*) printf '%u' "$1" 2>/dev/null ;;
		*[!0-9]*) return 1 ;;
		*) printf '%u' "$1" 2>/dev/null ;;
	esac
}

save_node_backups()
{
	BOOT=$(boot_id)
	SAVED_BOOT=$(sed -n '1p' "$NODE_BOOT_FILE" 2>/dev/null || true)
	[ -n "$BOOT" ] || return 1
	[ "$SAVED_BOOT" != "$BOOT" ] || return 0
	printf '%s\n' "$ADFR_NODE" > "$CONFIG_DIR/adfr_node_path"
	printf '%s\n' "$MIN_FPS_NODE" > "$CONFIG_DIR/min_fps_node_path"
	[ -z "$ADFR_NODE" ] || cat "$ADFR_NODE" > "$CONFIG_DIR/adfr_node_original" 2>/dev/null
	[ -z "$MIN_FPS_NODE" ] || cat "$MIN_FPS_NODE" > "$CONFIG_DIR/min_fps_node_original" 2>/dev/null
	printf '%s\n' "$BOOT" > "$NODE_BOOT_FILE"
}

apply_vendor_nodes()
{
	find_nodes
	save_node_backups || true
	if [ -n "$ADFR_NODE" ]; then
		RAW=$(cat "$ADFR_NODE" 2>/dev/null || true)
		NUM=$(uint_value "$RAW" || true)
		if [ -n "$NUM" ]; then
			TARGET=$(printf '0x%x' "$((NUM | 1))")
			if printf '%s\n' "$TARGET" > "$ADFR_NODE" 2>>"$LOG_FILE"; then
				AFTER=$(cat "$ADFR_NODE" 2>/dev/null || true)
				AFTER_NUM=$(uint_value "$AFTER" || true)
				if [ -n "$AFTER_NUM" ] && [ "$((AFTER_NUM & 1))" -eq 1 ]; then
					log_line "vendor=adfr_capability_preserved path=$ADFR_NODE value=$AFTER"
					APPLIED_PARTS="${APPLIED_PARTS} adfr"
				else
					FAILED_PARTS="${FAILED_PARTS} adfr"
				fi
			else
				FAILED_PARTS="${FAILED_PARTS} adfr"
			fi
		fi
	fi
	if [ -n "$MIN_FPS_NODE" ] && [ -n "$FLOOR_RATE" ]; then
		if printf '%s\n' "$FLOOR_RATE" > "$MIN_FPS_NODE" 2>>"$LOG_FILE" &&
			[ "$(cat "$MIN_FPS_NODE" 2>/dev/null)" = "$FLOOR_RATE" ]; then
			log_line "vendor=min_fps_locked path=$MIN_FPS_NODE hz=$FLOOR_RATE"
			APPLIED_PARTS="${APPLIED_PARTS} min_fps"
		else
			FAILED_PARTS="${FAILED_PARTS} min_fps"
		fi
	fi
}

find_bridge()
{
	BRIDGE_DIR=
	for ENABLE in /sys/module/*/parameters/adfr_lock_enable; do
		[ -e "$ENABLE" ] || continue
		DIR=${ENABLE%/*}
		[ -w "$DIR/adfr_fixed_min_fps" ] || continue
		[ -r "$DIR/adfr_lock_active" ] || continue
		BRIDGE_DIR=$DIR
		return 0
	done
	return 1
}

bridge_is_active()
{
	find_bridge || return 1
	ACTIVE=$(cat "$BRIDGE_DIR/adfr_lock_active" 2>/dev/null || true)
	case "$ACTIVE" in
		Y|1) return 0 ;;
		*) return 1 ;;
	esac
}

save_bridge_backup()
{
	BOOT=$(boot_id)
	SAVED_BOOT=$(sed -n '1p' "$CONFIG_DIR/bridge_boot_id" 2>/dev/null || true)
	[ -n "$BOOT" ] || return 1
	[ "$SAVED_BOOT" != "$BOOT" ] || return 0
	printf '%s\n' "$BRIDGE_DIR" > "$CONFIG_DIR/bridge_path"
	cat "$BRIDGE_DIR/adfr_lock_enable" > "$CONFIG_DIR/bridge_enable_original" 2>/dev/null
	cat "$BRIDGE_DIR/adfr_fixed_min_fps" > "$CONFIG_DIR/bridge_floor_original" 2>/dev/null
	printf '%s\n' "$BOOT" > "$CONFIG_DIR/bridge_boot_id"
}

apply_bridge()
{
	find_bridge || {
		log_line "bridge=not_detected"
		return 0
	}
	save_bridge_backup || true
	printf '%s\n' "$FLOOR_RATE" > "$BRIDGE_DIR/adfr_fixed_min_fps" 2>>"$LOG_FILE" || {
		FAILED_PARTS="${FAILED_PARTS} bridge_floor"
		return 1
	}
	printf '1\n' > "$BRIDGE_DIR/adfr_lock_enable" 2>>"$LOG_FILE" || {
		FAILED_PARTS="${FAILED_PARTS} bridge_enable"
		return 1
	}
	ACTIVE=$(cat "$BRIDGE_DIR/adfr_lock_active" 2>/dev/null || true)
	case "$ACTIVE" in
		Y|1) ;;
		*)
			log_line "bridge=verify_failed path=$BRIDGE_DIR active=$ACTIVE"
			FAILED_PARTS="${FAILED_PARTS} bridge"
			return 1
			;;
	esac
	log_line "bridge=active path=$BRIDGE_DIR floor=$FLOOR_RATE"
	APPLIED_PARTS="${APPLIED_PARTS} bridge"
}

restore_setting()
{
	NAMESPACE=$1
	KEY=$2
	FILE=$(setting_file "$NAMESPACE" "$KEY")
	[ -e "$FILE" ] || return 0
	VALUE=$(sed -n '1p' "$FILE" 2>/dev/null || true)
	if [ "$VALUE" = "$UNSET" ]; then
		/system/bin/settings delete "$NAMESPACE" "$KEY" >/dev/null 2>&1 || true
	elif [ -n "$VALUE" ]; then
		/system/bin/settings put "$NAMESPACE" "$KEY" "$VALUE" >/dev/null 2>&1 || true
	fi
}

restore_props()
{
	find_resetprop || return 0
	for PROP in \
		ro.surface_flinger.use_content_detection_for_refresh_rate \
		debug.oplus.display.dynamic_fps_switch \
		vendor.display.enable_idle_content_fps_hint \
		vendor.display.enable_optimal_refresh_rate \
		vendor.display.disable_content_fps_hint; do
		FILE="$PROP_DIR/$(prop_file "$PROP")"
		[ -e "$FILE" ] || continue
		VALUE=$(sed -n '1p' "$FILE" 2>/dev/null || true)
		if [ "$VALUE" = "$UNSET" ]; then
			"$RESETPROP" --delete "$PROP" >/dev/null 2>&1 || true
		elif [ -n "$VALUE" ]; then
			"$RESETPROP" -n "$PROP" "$VALUE" >/dev/null 2>&1 || true
		fi
	done
}

restore_nodes()
{
	ADFR_PATH=$(sed -n '1p' "$CONFIG_DIR/adfr_node_path" 2>/dev/null || true)
	MIN_PATH=$(sed -n '1p' "$CONFIG_DIR/min_fps_node_path" 2>/dev/null || true)
	ADFR_ORIGINAL=$(sed -n '1p' "$CONFIG_DIR/adfr_node_original" 2>/dev/null || true)
	MIN_ORIGINAL=$(sed -n '1p' "$CONFIG_DIR/min_fps_node_original" 2>/dev/null || true)
	[ -z "$ADFR_PATH" ] || [ ! -w "$ADFR_PATH" ] || [ -z "$ADFR_ORIGINAL" ] ||
		printf '%s\n' "$ADFR_ORIGINAL" > "$ADFR_PATH" 2>/dev/null || true
	[ -z "$MIN_PATH" ] || [ ! -w "$MIN_PATH" ] || [ -z "$MIN_ORIGINAL" ] ||
		printf '%s\n' "$MIN_ORIGINAL" > "$MIN_PATH" 2>/dev/null || true
}

restore_bridge()
{
	DIR=$(sed -n '1p' "$CONFIG_DIR/bridge_path" 2>/dev/null || true)
	[ -n "$DIR" ] && [ -d "$DIR" ] || return 0
	FLOOR=$(sed -n '1p' "$CONFIG_DIR/bridge_floor_original" 2>/dev/null || true)
	ENABLE=$(sed -n '1p' "$CONFIG_DIR/bridge_enable_original" 2>/dev/null || true)
	[ -z "$FLOOR" ] || [ ! -w "$DIR/adfr_fixed_min_fps" ] ||
		printf '%s\n' "$FLOOR" > "$DIR/adfr_fixed_min_fps" 2>/dev/null || true
	[ -z "$ENABLE" ] || [ ! -w "$DIR/adfr_lock_enable" ] ||
		printf '%s\n' "$ENABLE" > "$DIR/adfr_lock_enable" 2>/dev/null || true
}

sync_floor()
{
	RATE=$1
	[ -n "$RATE" ] || return 0
	FLOOR=$(floor_for_rate "$RATE")
	find_nodes
	save_node_backups || true
	find_bridge || true
	save_bridge_backup || true
	for NODE in \
		/sys/kernel/oplus_display/min_fps \
		/sys/devices/virtual/oplus_display_class/oplus_display/min_fps \
		/sys/class/oplus_display_class/oplus_display/min_fps; do
		[ -w "$NODE" ] || continue
		NOW=$(cat "$NODE" 2>/dev/null | tr -d '[:space:]')
		[ "$NOW" = "$FLOOR" ] && continue
		printf '%s\n' "$FLOOR" > "$NODE" 2>>"$LOG_FILE" &&
			log_line "floor=node_updated path=$NODE hz=$FLOOR"
	done
	if find_bridge; then
		NOW=$(cat "$BRIDGE_DIR/adfr_fixed_min_fps" 2>/dev/null | tr -d '[:space:]')
		if [ "$NOW" != "$FLOOR" ]; then
			printf '%s\n' "$FLOOR" > "$BRIDGE_DIR/adfr_fixed_min_fps" 2>>"$LOG_FILE" &&
				log_line "floor=bridge_updated path=$BRIDGE_DIR hz=$FLOOR"
		fi
	fi
	LAST_RATE=$(sed -n '1p' "$CONFIG_DIR/target_rate" 2>/dev/null || true)
	LAST_FLOOR=$(sed -n '1p' "$CONFIG_DIR/floor_rate" 2>/dev/null || true)
	if [ "$LAST_RATE" != "$RATE" ] || [ "$LAST_FLOOR" != "$FLOOR" ]; then
		printf '%s\n' "$RATE" > "$CONFIG_DIR/target_rate"
		printf '%s\n' "$FLOOR" > "$CONFIG_DIR/floor_rate"
		log_line "floor=synced rate=$RATE floor=$FLOOR"
	fi
	return 0
}

sync_framework_rate()
{
	RATE=$1
	[ -n "$RATE" ] || return 0
	NOW=$(/system/bin/settings get system min_refresh_rate 2>/dev/null || true)
	[ "$(integer_rate "$NOW")" = "$RATE" ] && return 0
	if /system/bin/settings put system min_refresh_rate "${RATE}.0" >/dev/null 2>&1; then
		log_line "framework=min_refresh_synced hz=$RATE"
	else
		log_line "framework=min_refresh_write_failed hz=$RATE"
		return 1
	fi
	return 0
}

ensure_prop()
{
	PROP=$1
	VALUE=$2
	NOW=$(getprop "$PROP" 2>/dev/null || true)
	[ "$NOW" = "$VALUE" ] && return 0
	set_prop "$PROP" "$VALUE"
}

reassert_policy()
{
	find_resetprop || true
	if is_oplus_family; then
		ensure_prop debug.oplus.display.dynamic_fps_switch 0 || true
		ensure_prop vendor.display.enable_idle_content_fps_hint 0 || true
		ensure_prop vendor.display.enable_optimal_refresh_rate 0 || true
		ensure_prop vendor.display.disable_content_fps_hint 1 || true
	fi
	NOW=$(/system/bin/settings get secure settings_shutdown_adfr_oti 2>/dev/null || true)
	if [ "$NOW" != 3 ]; then
		/system/bin/settings put secure settings_shutdown_adfr_oti 3 >/dev/null 2>&1 &&
			log_line "oplus=shutdown_adfr_oti_reasserted"
	fi
	for NODE in \
		/sys/kernel/oplus_display/adfr_config \
		/sys/devices/virtual/oplus_display_class/oplus_display/adfr_config \
		/sys/class/oplus_display_class/oplus_display/adfr_config; do
		[ -r "$NODE" ] && [ -w "$NODE" ] || continue
		RAW=$(cat "$NODE" 2>/dev/null || true)
		NUM=$(uint_value "$RAW" || true)
		[ -n "$NUM" ] || continue
		if [ "$((NUM & 1))" -eq 0 ]; then
			TARGET=$(printf '0x%x' "$((NUM | 1))")
			printf '%s\n' "$TARGET" > "$NODE" 2>>"$LOG_FILE" &&
				log_line "vendor=adfr_capability_reasserted path=$NODE value=$TARGET"
		fi
	done
	if find_bridge; then
		ACTIVE=$(cat "$BRIDGE_DIR/adfr_lock_active" 2>/dev/null || true)
		case "$ACTIVE" in
			Y|1) ;;
			*)
				printf '1\n' > "$BRIDGE_DIR/adfr_lock_enable" 2>>"$LOG_FILE" &&
					log_line "bridge=reasserted path=$BRIDGE_DIR"
				;;
		esac
	fi
	return 0
}

stop_watch()
{
	PID=$(sed -n '1p' "$WATCH_PID_FILE" 2>/dev/null || true)
	rm -f "$WATCH_PID_FILE"
	case "$PID" in
		''|*[!0-9]*) return 0 ;;
	esac
	[ "$PID" = "$$" ] && return 0
	kill -TERM "$PID" 2>/dev/null || return 0
	WAIT=0
	while [ "$WAIT" -lt 30 ] && kill -0 "$PID" 2>/dev/null; do
		sleep 0.1
		WAIT=$((WAIT + 1))
	done
	return 0
}

bridge_tag()
{
	if find_bridge; then
		ACTIVE=$(cat "$BRIDGE_DIR/adfr_lock_active" 2>/dev/null | tr -d '[:space:]')
		case "$ACTIVE" in
			Y|y|1) printf '%s\n' '内核拦截已激活' ;;
			*) printf '%s\n' '内核拦截未激活' ;;
		esac
	else
		printf '%s\n' '无内核桥接'
	fi
}

refresh_follow_state()
{
	RATE=$1
	[ -n "$RATE" ] || return 0
	TAG=$(bridge_tag)
	SIG="$RATE|$TAG"
	[ "$SIG" != "$STATE_SIG" ] || return 0
	STATE_SIG=$SIG
	write_state "已生效:跟随档位:目标${RATE}Hz:下限$(floor_for_rate "$RATE")Hz:$TAG"
}

watch()
{
	printf '%s\n' "$$" > "$WATCH_PID_FILE" 2>/dev/null || true
	trap 'rm -f "$WATCH_PID_FILE"; exit 0' TERM INT HUP
	LAST_SEEN=
	STABLE_COUNT=0
	ITERATION=0
	STATE_SIG="$(sed -n '1p' "$CONFIG_DIR/target_rate" 2>/dev/null || true)|$(bridge_tag)"
	log_line "watch=started poll=${POLL_INTERVAL}s"
	while [ -d "$MODDIR" ] && [ ! -e "$MODDIR/remove" ]; do
		RATE=$(current_rate)
		if valid_rate "$RATE"; then
			if [ "$RATE" = "$LAST_SEEN" ]; then
				STABLE_COUNT=$((STABLE_COUNT + 1))
			else
				LAST_SEEN=$RATE
				STABLE_COUNT=0
			fi
			sync_floor "$RATE"
			if [ "$STABLE_COUNT" -ge "$STABLE_SAMPLES" ]; then
				sync_framework_rate "$RATE" || true
				refresh_follow_state "$RATE"
			fi
		fi
		ITERATION=$((ITERATION + 1))
		if [ "$((ITERATION % REASSERT_EVERY))" -eq 0 ]; then
			reassert_policy || true
			refresh_follow_state "$LAST_SEEN"
		fi
		sleep "$POLL_INTERVAL"
	done
	rm -f "$WATCH_PID_FILE"
	log_line "watch=stopped"
}

apply_all()
{
	APPLIED_PARTS=
	FAILED_PARTS=
	apply_policy_props || true
	apply_oplus_runtime_off || true
	read_target_rate || true
	if [ -n "$TARGET_RATE" ]; then
		FLOOR_RATE=$(floor_for_rate "$TARGET_RATE")
		printf '%s\n' "$TARGET_RATE" > "$CONFIG_DIR/target_rate"
		printf '%s\n' "$FLOOR_RATE" > "$CONFIG_DIR/floor_rate"
		sync_floor "$TARGET_RATE" || true
	fi
	if bridge_is_active; then
		FLOOR_RATE=$(cat "$BRIDGE_DIR/adfr_fixed_min_fps" 2>/dev/null || true)
		log_line "bridge=already_active path=$BRIDGE_DIR state=floor_synced"
		write_state "已由现有内核桥接接管:下限${FLOOR_RATE:-未知}Hz:当前${TARGET_RATE:-未知}Hz"
		return 0
	fi
	apply_framework_lock || true
	if [ -n "$TARGET_RATE" ]; then
		apply_vendor_nodes || true
		apply_bridge || true
	fi
	if [ -n "$FAILED_PARTS" ]; then
		write_state "部分生效:${APPLIED_PARTS# }:失败:${FAILED_PARTS# }"
	elif [ -n "$APPLIED_PARTS" ]; then
		write_state "已生效:${APPLIED_PARTS# }:目标${TARGET_RATE:-未知}Hz:下限${FLOOR_RATE:-未知}Hz"
	else
		write_state "未检测到可用控制接口"
	fi
}

case "${1:-}" in
	early)
		APPLIED_PARTS=
		FAILED_PARTS=
		apply_policy_props || true
		;;
	apply)
		apply_all
		;;
	sync)
		TARGET_RATE=$(current_rate)
		if valid_rate "$TARGET_RATE"; then
			sync_floor "$TARGET_RATE"
			sync_framework_rate "$TARGET_RATE" || true
		fi
		;;
	watch)
		watch
		;;
	restore)
		stop_watch
		restore_bridge
		restore_nodes
		restore_setting secure settings_shutdown_adfr_oti
		restore_setting system min_refresh_rate
		restore_props
		write_state restored
		;;
	*)
		printf 'usage: %s early|apply|sync|watch|restore\n' "$0" >&2
		exit 2
		;;
esac
