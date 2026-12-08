# shellcheck shell=bash
# Relay grants: named secrets copied into a second keychain that unattended jobs can open
# while the main keychain is locked. Sourced by bin/secret and bin/secret-grant.
#
#   relay.keychain   holds only the granted items, each with "expires=<epoch>" in its comment.
#                    It has no autolock; a locked one (after a restart) is unlocked on demand.
#   login keychain   holds its random password (service secret-keychain-relay), readable by
#                    /usr/bin/security without a dialog while you are logged in.
#
# The main keychain's password is never stored. Nothing here can widen a grant: only
# secret-grant, run by a person who can open the main keychain, puts a value in relay.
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

# relay_expiry NAME: prints the grant's expiry epoch; 1 if there is no grant.
relay_expiry() {
  security find-generic-password -a "$account" -s "$1" "$relay_kc" 2>/dev/null \
    | sed -n 's/^ *"icmt"<blob>="expires=\([0-9]*\).*/\1/p' | grep . || return 1
}

relay_delete() { security delete-generic-password -a "$account" -s "$1" "$relay_kc" >/dev/null 2>&1; }

# relay_sweep: delete every expired grant; prints each name it removed. Relay must be open.
relay_sweep() {
  local now n e
  now="$(date +%s)"
  while read -r n e; do
    [ -n "$n" ] && [ "${e:-0}" -le "$now" ] && relay_delete "$n" && printf '%s\n' "$n"
  done <<< "$(relay_names || true)"
  return 0
}

# relay_get NAME: the value on stdout when a live grant exists. Every read first deletes all
# expired grants, so an expired copy does not outlive the next job that opens relay.
relay_get() {
  local exp
  relay_unlock || return 1
  relay_sweep >/dev/null
  exp="$(relay_expiry "$1")" || return 1
  [ "$exp" -gt "$(date +%s)" ] || return 1
  security find-generic-password -a "$account" -s "$1" -w "$relay_kc" 2>/dev/null
}

# relay_names: "NAME EXPIRY_EPOCH" per granted item.
relay_names() {
  security dump-keychain "$relay_kc" 2>/dev/null | awk '
    /^keychain:/ { if (s != "") print s, e; s = ""; e = 0 }
    /"svce"<blob>="/ { s = $0; sub(/.*"svce"<blob>="/, "", s); sub(/"$/, "", s) }
    /"icmt"<blob>="expires=/ { e = $0; sub(/.*expires=/, "", e); sub(/[^0-9].*/, "", e) }
    END { if (s != "") print s, e }' | grep -v "^$relay_pw_service "
}
