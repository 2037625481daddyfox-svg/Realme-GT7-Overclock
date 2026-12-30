#!/system/bin/sh
D=${0%/*}
if [ -f "$D/baseline" ]; then
    sh "$D/control.sh" restore
fi

if [ -x "$D/bin/ltpo_control.sh" ]; then sh "$D/bin/ltpo_control.sh" restore >/dev/null 2>&1 || true; fi
