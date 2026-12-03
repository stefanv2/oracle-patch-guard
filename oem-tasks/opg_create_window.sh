#!/usr/bin/env bash
set -euo pipefail
umask 077

RUN_ID=${1:?RUN_ID ontbreekt}
ORACLE_HOME_TARGET=${2:?TARGET_ORACLE_HOME ontbreekt}
CHANGE_ID=${3:-OEM-PATCH-GUARD}

WINDOW=/etc/oracle-patch-guard/maintenance_window.conf
TMP=$(mktemp /tmp/opg-maintenance-window.XXXXXX)
trap 'rm -f -- "$TMP"' EXIT

NOW=$(date +%s)
START=$(date -u -d "@$NOW" '+%Y-%m-%dT%H:%M:%SZ')
END=$(date -u -d "@$((NOW + 6 * 3600))" '+%Y-%m-%dT%H:%M:%SZ')

cat > "$TMP" <<EOW
hostname=$(hostname -f)
change_id=$CHANGE_ID
start=$START
end=$END
allowed_oracle_home=$ORACLE_HOME_TARGET
run_id=$RUN_ID
min_remaining_minutes=60
EOW

sudo -n install -o root -g oinstall -m 0640 \
  "$TMP" "$WINDOW"

echo "OPG_WINDOW|host=$(hostname -f)|run_id=$RUN_ID|start=$START|end=$END"
echo "OPG_WINDOW_RESULT|host=$(hostname -f)|status=READY|exit_code=0"
