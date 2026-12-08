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
# /usr/bin/security - so it keeps every other job, hook and headless session off a grant. It stops
# accidental cross-job reads; it cannot isolate a job that lies, since any dagu step can set
# DAG_NAME to another job's name, and any process can be named dagu.
#
# Env: SECRET_RELAY_KEYCHAIN (default relay.keychain), SECRET_RELAY_PWSTORE (default
#      login.keychain-db), SECRET_KCCTL (a stand-in for lib/kcctl.py, for tests).

# Tracing would print the relay password and granted values: keep it off whatever the caller set
# (bash -x, or an exported SHELLOPTS).
{ set +x; } 2>/dev/null

account="${account:-$(id -un)}"
# One relay per source keychain, each with its own unlock item: a grant from work.keychain is never
# served to a reader of personal.keychain. ai.keychain keeps the plain names.
# Names compare lower-cased: macOS file names are case-insensitive. A source given by a path outside
# ~/Library/Keychains adds a hash of that path, so /work/ai.keychain and /home/ai.keychain differ.
__relay_raw="${keychain:-${SECRET_KEYCHAIN:-ai.keychain}}"
# Only a direct child of ~/Library/Keychains drops that prefix; a nested one stays an absolute path.
case "$__relay_raw" in "$HOME/Library/Keychains/"*/*) ;; "$HOME/Library/Keychains/"*) __relay_raw="${__relay_raw#"$HOME/Library/Keychains/"}" ;; esac
__relay_raw="${__relay_raw%-db}"
# A relative path names a different file in each working directory, so it is made absolute first.
case "$__relay_raw" in /*) ;; */*) __relay_raw="$PWD/${__relay_raw#./}" ;; esac
__relay_src="${__relay_raw##*/}"; __relay_src="$(printf '%s' "$__relay_src" | tr '[:upper:]' '[:lower:]')"
__relay_src="${__relay_src%-db}"; __relay_src="${__relay_src%.keychain}"
__relay_id="$__relay_src"
case "$__relay_raw" in */*) __relay_id="$__relay_src-$(printf '%s' "$__relay_raw" | cksum | cut -d' ' -f1)" ;; esac
if [ "$__relay_id" = ai ]; then __relay_default=relay.keychain; else __relay_default="relay-$__relay_id.keychain"; fi
relay_kc="${SECRET_RELAY_KEYCHAIN:-$__relay_default}"
case "$relay_kc" in /*) ;; */*) relay_kc="$PWD/${relay_kc#./}" ;; esac
relay_pwstore="${SECRET_RELAY_PWSTORE:-login.keychain-db}"
# The unlock item is keyed by the relay exactly as named, so two relays never share one.
if [ "$relay_kc" = relay.keychain ]; then relay_pw_service="secret-keychain-relay"
else relay_pw_service="secret-keychain-relay:$relay_kc"; fi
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

# relay_kc_ok: the relay is a keychain of its own, named relay* - never the source, login or
# password-store keychain or any other - because --reset deletes it and a sweep deletes items from it.
relay_kc_ok() {
  local b p
  b="$(printf '%s' "${relay_kc##*/}" | tr '[:upper:]' '[:lower:]')"; p="$(printf '%s' "${relay_pwstore##*/}" | tr '[:upper:]' '[:lower:]')"
  b="${b%-db}"; b="${b%.keychain}"; p="${p%-db}"; p="${p%.keychain}"
  [[ "$b" == relay* ]] && [ "$b" != "$__relay_src" ] && [ "$b" != login ] && [ "$b" != "$p" ] && [ "$b" != system ]
}

# relay_unlock: 0 when relay is open (unlocking it if needed), 1 when it cannot be opened
# without a person - missing, or the login keychain is locked. Never shows a dialog.
relay_unlock() {
  local st pw
  relay_kc_ok || return 1
  st="$(kcctl status "$relay_kc" 2>/dev/null)" || return 1
  [ "$st" = unlocked ] && return 0
  [ "$(kcctl status "$relay_pwstore" 2>/dev/null)" = unlocked ] || return 1
  pw="$(security find-generic-password -a "$account" -s "$relay_pw_service" -w "$relay_pwstore" 2>/dev/null)" || return 1
  printf '%s' "$pw" | kcctl unlock "$relay_kc" 2>/dev/null
}

# The item account for a job's grant. "-" is an item from before grants named a job: it is never
# served, and the next sweep deletes it.
relay_acct() { if [ "$1" = - ]; then printf '%s' "$account"; else printf 'job:%s' "$1"; fi; }

# relay_job_ok JOB: a dagu DAG name - letters, digits, dot, dash, underscore (a leading _ too).
relay_job_ok() { [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; }

# relay_name_ok NAME: a secret name that a space-separated listing can carry and no glob expands.
relay_name_ok() { [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ ]]; }

# relay_expiry NAME JOB: prints the grant's expiry epoch. Returns 1 when there is no such grant (not
# found, exit 44, or an item with no expiry) and 2 when the lookup itself failed, so a caller never
# reads an unreadable relay as "no grant".
relay_expiry() {
  local out rc=0
  out="$(security find-generic-password -a "$(relay_acct "$2")" -s "$1" "$relay_kc" 2>/dev/null)" || rc=$?
  [ "$rc" -eq 44 ] && return 1
  [ "$rc" -eq 0 ] || return 2
  printf '%s\n' "$out" | sed -n 's/^ *"icmt"<blob>="expires=\([0-9]*\).*/\1/p' | grep . || return 1
}

# relay_delete NAME [JOB]: delete that job's grant of NAME, or without JOB every grant of NAME. Only
# an item carrying a grant's expires= comment is a grant. Returns 0 when every matching grant was
# deleted, 1 when there was none, 2 when relay could not be listed, 3 when a matching delete failed.
relay_delete() {
  local n j e hit=1 failed=0 names
  if [ $# -ge 2 ]; then
    local rc=0
    relay_expiry "$1" "$2" >/dev/null || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
    security delete-generic-password -a "$(relay_acct "$2")" -s "$1" "$relay_kc" >/dev/null 2>&1 || return 3
    return 0
  fi
  names="$(relay_names)" || return 2
  while read -r n j e; do
    [ "$n" = "$1" ] || continue
    if security delete-generic-password -a "$(relay_acct "$j")" -s "$n" "$relay_kc" >/dev/null 2>&1; then hit=0; else failed=1; fi
  done <<< "$names"
  [ "$failed" -eq 0 ] || return 3
  return "$hit"
}

# relay_sweep: delete every expired grant; prints "NAME JOB" for each it removed, and returns 1 if
# any expired grant could not be deleted. Relay must be open.
relay_sweep() {
  local now n j e rc failed=0 names
  now="$(date +%s)"
  names="$(relay_names)" || return 1
  while read -r n j e; do
    [ -n "$n" ] && [ "${e:-0}" -le "$now" ] || continue
    # The listing is a snapshot: a grant renewed since then is live again and stays.
    if [ "$j" != - ]; then
      rc=0; e="$(relay_expiry "$n" "$j")" || rc=$?
      # Gone since the listing (another sweep or a revoke) is fine; an unreadable item is a failure.
      if [ "$rc" -ne 0 ]; then [ "$rc" -eq 1 ] || failed=1; continue; fi
      [ "$e" -le "$now" ] || continue
    fi
    rc=0; relay_delete "$n" "$j" || rc=$?
    case "$rc" in
      0) printf '%s %s\n' "$n" "$j" ;;
      1) ;;   # another sweep or a revoke removed it first
      *) # a failed delete is fine only if the item is gone now
         rc=0; relay_expiry "$n" "$j" >/dev/null || rc=$?
         [ "$rc" -eq 1 ] || failed=1 ;;
    esac
  done <<< "$names"
  return "$failed"
}

# relay_get NAME JOB: the value on stdout when JOB holds a live grant of NAME. Every read first
# deletes all expired grants, so an expired copy does not outlive the next job that opens relay.
relay_get() {
  local exp
  relay_job_ok "$2" || return 1
  relay_unlock || return 1
  relay_sweep >/dev/null || printf 'secret: some expired grants in %s could not be removed - run %s --sweep\n' "$relay_kc" "secret-grant" >&2
  exp="$(relay_expiry "$1" "$2")" || return 1
  [ "$exp" -gt "$(date +%s)" ] || return 1
  security find-generic-password -a "$(relay_acct "$2")" -s "$1" -w "$relay_kc" 2>/dev/null
}

# relay_names: "NAME JOB EXPIRY_EPOCH" per granted item (JOB "-" for an item that names none).
# Only items carrying a grant's expires= comment are listed, so list, revoke and sweep never touch
# anything else a keychain holds.
# A dump that fails returns 1 - never an empty list, which would read as "no grants".
relay_names() {
  local dump
  dump="$(security dump-keychain "$relay_kc" 2>/dev/null)" || return 1
  printf '%s\n' "$dump" | awk '
    function out() { if (s != "" && g) print s, (j == "" ? "-" : j), (j == "" ? 0 : e) }   # no job: expired now
    /^keychain:/ { out(); s = ""; j = ""; e = 0; g = 0 }
    /"svce"<blob>="/ { s = $0; sub(/.*"svce"<blob>="/, "", s); sub(/"$/, "", s) }
    /"acct"<blob>="job:/ { j = $0; sub(/.*"acct"<blob>="job:/, "", j); sub(/"$/, "", j) }
    /"icmt"<blob>="expires=[0-9]/ { g = 1; e = $0; sub(/.*expires=/, "", e); sub(/[^0-9].*/, "", e) }
    END { out() }'
}

# relay_caller: the dagu job this process runs in, or 1. DAG_NAME alone is not enough - it is only
# an env var - so a dagu process must also be an ancestor of the reader.
relay_caller() {
  local pid="$PPID" n=0 c
  [ -n "${DAG_NAME:-}" ] && relay_job_ok "$DAG_NAME" || return 1
  # Same-named DAGs in two dagu projects share DAG_NAME; a grant names no project, so it serves neither.
  [ -z "${DAGU_PROJECT:-}" ] || return 1
  while [ -n "$pid" ] && [ "$pid" -gt 1 ] && [ "$n" -lt 32 ]; do
    c="$(ps -o comm= -p "$pid" 2>/dev/null)" || return 1
    [ "${c##*/}" = dagu ] && { printf '%s' "$DAG_NAME"; return 0; }
    pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"; n=$((n + 1))
  done
  return 1
}
