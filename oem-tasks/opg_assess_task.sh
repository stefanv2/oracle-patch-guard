#!/usr/bin/env bash
set -u
set -o pipefail

TASK_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 30
CORE="$TASK_DIR/../project/oem_assess.sh"
if [[ -L "$TASK_DIR/../project" || ! -f "$CORE" || ! -r "$CORE" || -L "$CORE" ]]; then
  echo 'OPG_OEM_ASSESS_RESULT|status=FAILED|patch_guard_exit_code=20|oem_exit_code=20|reason=RELEASE_CORE_UNAVAILABLE'
  exit 20
fi

/bin/bash "$CORE" "$@"
rc=$?

case "$rc" in
  0)
    echo "OPG_OEM_ASSESS_RESULT|status=READY|patch_guard_exit_code=0|oem_exit_code=0"
    exit 0
    ;;
  10)
    echo "OPG_OEM_ASSESS_RESULT|status=CONDITIONAL|patch_guard_exit_code=10|oem_exit_code=0"
    exit 0
    ;;
  *)
    echo "OPG_OEM_ASSESS_RESULT|status=FAILED|patch_guard_exit_code=$rc|oem_exit_code=$rc"
    exit "$rc"
    ;;
esac
