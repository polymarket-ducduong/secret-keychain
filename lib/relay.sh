# shellcheck shell=bash
# Relay grants: named secrets copied into a second keychain that unattended jobs can open
# while the main keychain is locked. Sourced by bin/secret and bin/secret-grant.
#
#   relay.keychain   holds only the granted items: one per (secret, job), service NAME, account
#                    "job:<JOB>", comment "expires=<epoch> to=<JOB>". It has no autolock; a
#                    locked one (after a restart) is unlocked on demand.
#   login keychain   holds its random password (service secret-keychain-relay), readable by
#                    /usr/bin/security without a dialog while you are logged in.
#
# The main keychain's password is never stored. Nothing here can widen a grant: only
# secret-grant, run by a person who can open the main keychain, puts a value in relay.
#
# A grant names the one dagu job it is for, and the reader serves it only to that job: DAG_NAME
# must match and a dagu process must be among the reader's ancestors (relay_caller). That is a
# policy check, not an OS boundary - any process running as you can still open relay with
# /usr/bin/security - so it keeps every other job, hook and headless session off a grant.
#
# Env: SECRET_RELAY_KEYCHAIN (default relay.keychain), SECRET_RELAY_PWSTORE (default
#      login.keychain-db), SECRET_KCCTL (a stand-in for lib/kcctl.py, for tests).

account="${account:-$(id -un)}"
relay_kc="${SECRET_RELAY_KEYCHAIN:-relay.keychain}"
relay_pwstore="${SECRET_RELAY_PWSTORE:-login.keychain-db}"
relay_pw_service="secret-keychain-relay"
__relay_lib="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# kcctl status|unlock|create <keychain>: see lib/kcctl.py.
kcctl() {
  if [ -n "${SECRET_KCCTL:-}" ]; then "$SECRET_KCCTL" "$@"; return; fi
  local py
  py="$(command -v python3)" || return 127
  # Without the Command Line Tools, /usr/bin/python3 is a stub that opens an install dialog.
  if [ "$py" = /usr/bin/python3 ] && ! xcode-select -p >/dev/null 2>&1; then return 127; fi
  "$py" -I "$__relay_lib/kcctl.py" "$@"
}

# Quote one argument for `security -i`, which reads commands on stdin - so a value never
# reaches argv, where any process could read it.
sec_q() { local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; printf '"%s"' "$s"; }

# relay_unlock: 0 when relay is open (unlocking it if needed), 1 when it cannot be opened
# without a person - missing, or the login keychain is locked. Never shows a dialog.
relay_unlock() {
  local st pw
  st="$(kcctl status "$relay_kc" 2>/dev/null)" || return 1
  [ "$st" = unlocked ] && return 0
  [ "$(kcctl status "$relay_pwstore" 2>/dev/null)" = unlocked ] || return 1
  pw="$(security find-generic-password -a "$account" -s "$relay_pw_service" -w "$relay_pwstore" 2>/dev/null)" || return 1
  printf '%s' "$pw" | kcctl unlock "$relay_kc" 2>/dev/null
}

# The item account for a job's grant. "-" is an item from before grants named a job: it is never
# served, and the next sweep deletes it.
relay_acct() { if [ "$1" = - ]; then printf '%s' "$account"; else printf 'job:%s' "$1"; fi; }

# relay_job_ok JOB: a dagu DAG name - letters, digits, dot, dash, underscore.
relay_job_ok() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; }

# relay_expiry NAME JOB: prints the grant's expiry epoch; 1 if there is no such grant.
relay_expiry() {
  security find-generic-password -a "$(relay_acct "$2")" -s "$1" "$relay_kc" 2>/dev/null \
    | sed -n 's/^ *"icmt"<blob>="expires=\([0-9]*\).*/\1/p' | grep . || return 1
}

# relay_delete NAME [JOB]: delete that job's grant of NAME, or without JOB every grant of NAME.
relay_delete() {
  local n j e hit=1
  if [ $# -ge 2 ]; then security delete-generic-password -a "$(relay_acct "$2")" -s "$1" "$relay_kc" >/dev/null 2>&1; return; fi
  while read -r n j e; do
    [ "$n" = "$1" ] && security delete-generic-password -a "$(relay_acct "$j")" -s "$n" "$relay_kc" >/dev/null 2>&1 && hit=0
  done <<< "$(relay_names || true)"
  return "$hit"
}

# relay_sweep: delete every expired grant; prints "NAME JOB" for each it removed. Relay must be open.
relay_sweep() {
  local now n j e
  now="$(date +%s)"
  while read -r n j e; do
    [ -n "$n" ] && [ "${e:-0}" -le "$now" ] && relay_delete "$n" "$j" && printf '%s %s\n' "$n" "$j"
  done <<< "$(relay_names || true)"
  return 0
}

# relay_get NAME JOB: the value on stdout when JOB holds a live grant of NAME. Every read first
# deletes all expired grants, so an expired copy does not outlive the next job that opens relay.
relay_get() {
  local exp
  relay_job_ok "$2" || return 1
  relay_unlock || return 1
  relay_sweep >/dev/null
  exp="$(relay_expiry "$1" "$2")" || return 1
  [ "$exp" -gt "$(date +%s)" ] || return 1
  security find-generic-password -a "$(relay_acct "$2")" -s "$1" -w "$relay_kc" 2>/dev/null
}

# relay_names: "NAME JOB EXPIRY_EPOCH" per granted item (JOB "-" for an item that names none).
relay_names() {
  security dump-keychain "$relay_kc" 2>/dev/null | awk '
    function out() { if (s != "") print s, (j == "" ? "-" : j), (j == "" ? 0 : e) }   # no job: expired now
    /^keychain:/ { out(); s = ""; j = ""; e = 0 }
    /"svce"<blob>="/ { s = $0; sub(/.*"svce"<blob>="/, "", s); sub(/"$/, "", s) }
    /"acct"<blob>="job:/ { j = $0; sub(/.*"acct"<blob>="job:/, "", j); sub(/"$/, "", j) }
    /"icmt"<blob>="expires=/ { e = $0; sub(/.*expires=/, "", e); sub(/[^0-9].*/, "", e) }
    END { out() }' | grep -v "^$relay_pw_service "
}

# relay_caller: the dagu job this process runs in, or 1. DAG_NAME alone is not enough - it is only
# an env var - so a dagu process must also be an ancestor of the reader.
relay_caller() {
  local pid="$PPID" n=0 c
  [ -n "${DAG_NAME:-}" ] && relay_job_ok "$DAG_NAME" || return 1
  while [ -n "$pid" ] && [ "$pid" -gt 1 ] && [ "$n" -lt 32 ]; do
    c="$(ps -o comm= -p "$pid" 2>/dev/null)" || return 1
    [ "${c##*/}" = dagu ] && { printf '%s' "$DAG_NAME"; return 0; }
    pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"; n=$((n + 1))
  done
  return 1
}
