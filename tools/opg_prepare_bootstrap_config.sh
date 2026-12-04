#!/usr/bin/env bash
# Render a candidate from approved site settings. BOOTSTRAP remains the installer.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  printf 'Gebruik: bash %s ABSOLUTE_OPG_ROOT GOEDGEKEURDE_SITECONFIG\n' "${0##*/}" >&2
  exit 70
fi
root=$1 template=$2
[[ "$root" =~ ^/[A-Za-z0-9_./-]+$ && "$root" != */ && "$root" != *'//'* &&
   "$root" != */../* && "$root" != */./* && "$root" != */.. && "$root" != */. ]] || exit 70
[[ -f "$template" && ! -L "$template" && -r "$template" ]] || exit 70

awk -v root="$root" '
  /^[[:space:]]*#/ { print; next }
  /^[[:space:]]*OPG_ROOT[[:space:]]*=/ {
    if (++roots > 1) exit 70
    print "OPG_ROOT=" root; next
  }
  /^[[:space:]]*LOCAL_STAGE_ROOT[[:space:]]*=/ {
    value = substr($0, index($0, "=") + 1)
    sub(/[[:space:]]+$/, "", value)
    if (++stages > 1 || (value != "/u01/stage/oracle-patch-guard" && value != "/var/lib/oracle-patch-guard/stage")) exit 70
    print "LOCAL_STAGE_ROOT=/var/lib/oracle-patch-guard/stage"; next
  }
  /^[[:space:]]*(BACKUP_CHECK_COMMAND|ORACLE_HOME_RECOVERY_CHECK_COMMAND|MAINTENANCE_WINDOW_CHECK_COMMAND|DATAGUARD_CHECK_COMMAND)=/ {
    separator = index($0, "=")
    key = substr($0, 1, separator - 1)
    sub(/^[[:space:]]+/, "", key)
    value = substr($0, separator + 1)
    sub(/[[:space:]]+$/, "", value)
    if (value ~ /^".*"$/ || value ~ /^\047.*\047$/) value = substr(value, 2, length(value) - 2)
    if (value ~ /^\/[A-Za-z0-9_.\/-]*(\/current|\/releases\/[A-Za-z0-9_.-]+)\/project\/checks\/[A-Za-z0-9_.-]+$/) {
      sub(/^.*\/project\/checks\//, "", value)
      print key "=" root "/current/project/checks/" value; next
    }
  }
  { print }
  END {
    if (!roots) print "OPG_ROOT=" root
    if (!stages) print "LOCAL_STAGE_ROOT=/var/lib/oracle-patch-guard/stage"
  }
' "$template"
