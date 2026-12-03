#!/usr/bin/env bash
set -u
set -o pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
OEM_SOURCE="$ROOT/oem-tasks"
WRAPPER="$OEM_SOURCE/opg_oem.sh"
BOOTSTRAP="$OEM_SOURCE/opg_bootstrap_host.sh"

passed=0
failed=0

record() {
  local name=$1 rc=$2
  if [[ $rc -eq 0 ]]; then
    printf 'PASS: %s\n' "$name"
    passed=$((passed + 1))
  else
    printf 'FAIL: %s\n' "$name"
    failed=$((failed + 1))
  fi
}

rc=0
for helper in \
  opg_oem.sh \
  opg_prepare_host.sh \
  opg_create_window.sh \
  opg_assess_task.sh \
  opg_stage_approval.sh \
  opg_blackout.py
do
  [[ -f "$OEM_SOURCE/$helper" && ! -L "$OEM_SOURCE/$helper" ]] || rc=1
done
record 'releasebron bevat alle vereiste OEM-runtimebestanden' "$rc"

rc=0
grep -Fqx '  pin_release "${BASH_SOURCE[0]}"' "$WRAPPER" || rc=1
grep -Fqx '  TASK_ROOT=${OPG_TEST_TASK_ROOT:-${OPG_ROOT}/current/oem-tasks}' "$WRAPPER" || rc=1
record 'wrapper pint productiecode aan één release en behoudt de testdefault' "$rc"

exercise_release_routing() (
  set -e
  # shellcheck disable=SC2034
  local EXIT_BLOCKED=20 EXIT_UNKNOWN=30 OPG_ROOT="$WORK"
  fail() { exit "$1"; }
  # shellcheck source=/dev/null
  source <(sed -n '/^pin_release() {$/,/^}$/p' "$WRAPPER")
  local candidate="$WORK/releases/candidate" old="$WORK/releases/old" rejected=0
  mkdir -p "$candidate"/{project,oem-tasks} "$old"/{project,oem-tasks}
  cp "$WRAPPER" "$candidate/oem-tasks/"
  cp "$WRAPPER" "$old/oem-tasks/"
  cp "$OEM_SOURCE/opg_assess_task.sh" "$candidate/oem-tasks/"
  cp "$ROOT/project/oem_approval_check.sh" "$candidate/project/"
  printf '#!/bin/bash\nexit 99\n' >"$old/project/oem_assess.sh"
  cp "$old/project/oem_assess.sh" "$old/project/patchGD_guard.sh"
  printf '#!/bin/bash\nprintf "candidate %%s\\n" "$*"\n' >"$candidate/project/oem_assess.sh"
  cp "$candidate/project/oem_assess.sh" "$candidate/project/patchGD_guard.sh"
  ln -s "$candidate" "$WORK/current"
  pin_release "$WORK/current/oem-tasks/opg_oem.sh"
  [[ "$TASK_ROOT" == "$candidate/oem-tasks" && "$PROJECT_ROOT" == "$candidate/project" ]]
  ln -sfn "$old" "$WORK/current"
  local output
  output=$(bash "$TASK_ROOT/opg_assess_task.sh" expected)
  grep -Fxq 'candidate expected' <<<"$output"
  output=$(OPG_ROOT="$WORK" OPG_APPROVAL_ROOT="$WORK/approvals" \
    bash "$PROJECT_ROOT/oem_approval_check.sh" FIXTURE DB1 "$WORK")
  grep -Fq 'candidate apply --dry-run' <<<"$output"
  ( pin_release "$candidate/oem-tasks/opg_oem.sh" ) || rejected=$?
  [[ "$rejected" == 20 ]]
)
WORK=$(mktemp -d /tmp/opg-release-layout.XXXXXX) || exit 1
trap 'rm -rf -- "$WORK"' EXIT
exercise_release_routing
record 'ASSESS en approval-check blijven op kandidaat bij gewijzigde current; mismatch blokkeert' "$?"

rc=0
if grep -R -n -E '\$\{OPG_ROOT\}/oem-tasks|/oracle-patch-guard/oem-tasks/' \
  --exclude-dir=tests --exclude-dir=__pycache__ \
  "$ROOT/oem-tasks" "$ROOT/project" "$ROOT/signer" \
  >/dev/null; then
  rc=1
fi
record 'actieve runtimecode bevat geen oude OPG_ROOT/oem-tasks-route' "$rc"

rc=0
grep -Fqx 'SRC_CONFIG="$OPG_ROOT/config/patchGD_guard.conf"' "$BOOTSTRAP" || rc=1
grep -Fqx '    CONFIG_DST=/etc/oracle-patch-guard/patchGD_guard.conf' "$BOOTSTRAP" || rc=1
record 'bootstrap installeert centrale config als lokale hostconfig' "$rc"

rc=0
for script in "$OEM_SOURCE"/*.sh; do
  bash -n "$script" || rc=1
done
for helper in "$OEM_SOURCE/opg_blackout.py" "$OEM_SOURCE/opg_active_home_inspect.py" "$ROOT/project/lib/opg_active_home.py"; do
  [[ -f "$helper" && ! -L "$helper" ]] &&
    python3 -c 'import ast, pathlib, sys; ast.parse(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))' "$helper" || rc=1
done
record 'releasebron bevat Python-helpers en slaagt voor shell- en Python-syntax' "$rc"

printf '\nRelease-layout results: %d passed, %d failed\n' "$passed" "$failed"
[[ $failed -eq 0 ]]
