#!/bin/bash
# Live test of relay grants on throwaway keychains and the real macOS `security`: a main keychain,
# a relay keychain, and a stand-in for the login keychain that holds relay's password. Never touches
# ai.keychain or login.keychain. Gated by RUN_LIVE=1 (see test/run.sh).
# shellcheck disable=SC2015  # `cmd && ok || bad`: ok never fails
set -uo pipefail

REPO="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MAIN="sk_relay_main_$$.keychain" STORE="sk_relay_store_$$.keychain" RELAY="sk_relay_$$.keychain"
export SECRET_KEYCHAIN="$MAIN" SECRET_RELAY_KEYCHAIN="$RELAY" SECRET_RELAY_PWSTORE="$STORE"
SECRET_STATE_DIR="$(mktemp -d)"; export SECRET_STATE_DIR
PATH="$REPO/bin:$PATH"
unset CLAUDE_CODE_ENTRYPOINT SECRET_PROMPT   # run as a job would, even from an agent session
# shellcheck disable=SC2016  # a literal $ in the value, on purpose
VALUE='va l"ue\x$y'

pass=0; fail=0
ok()  { echo "  ok   - $1"; pass=$((pass+1)); }
bad() { echo "  FAIL - $1"; fail=$((fail+1)); }
cleanup() { for k in "$MAIN" "$STORE" "$RELAY"; do security delete-keychain "$k" >/dev/null 2>&1; done; rm -rf "$SECRET_STATE_DIR"; }
trap cleanup EXIT
kcctl() { python3 -I "$REPO/lib/kcctl.py" "$@"; }
# A read as a job makes it: stdin not a terminal, and never longer than 10 s (a dialog would hang).
job_read() { perl -e 'alarm 10; exec @ARGV' secret "$1" < /dev/null 2>/dev/null; }

security create-keychain -p main-pw "$MAIN" && security create-keychain -p store-pw "$STORE" || { echo "ABORT: create"; exit 1; }
printf 'add-generic-password -a "%s" -s DEMO -w "%s" "%s"\n' "$(id -un)" "$(printf '%s' "$VALUE" | sed 's/\\/\\\\/g; s/"/\\"/g')" "$MAIN" | security -i >/dev/null
security add-generic-password -a "$(id -un)" -s OTHER -w other "$MAIN"

echo "== grant =="
out="$(secret-grant DEMO --for 1h 2>&1)" && echo "$out" | grep "granted DEMO" >/dev/null && ok "granted DEMO" || bad "grant ($out)"
[ "$(kcctl status "$RELAY")" = unlocked ] && ok "relay created and open" || bad "relay status"
secret-grant --list 2>&1 | grep "^DEMO	until" >/dev/null && ok "--list shows DEMO" || bad "--list"
secret-grant --list 2>&1 | grep "secret-keychain-relay" >/dev/null && bad "--list leaks the unlock item" || ok "--list hides the unlock item"

echo "== main locked, relay locked: a job still reads a granted name =="
security lock-keychain "$MAIN"; security lock-keychain "$RELAY"
[ "$(kcctl status "$MAIN")" = locked ] && ok "main is locked" || bad "main not locked"
v="$(job_read DEMO)"; [ "$v" = "$VALUE" ] && ok "DEMO read via relay, value intact" || bad "relay read got '$v'"
grep -E -q "secret=DEMO ppid=[0-9]+ pcomm=.* via=relay" "$SECRET_STATE_DIR/secret-fetch.log" && ok "audit log says via=relay" || bad "audit"

echo "== no grant: fails at once instead of waiting on a dialog =="
start=$(date +%s); job_read OTHER; rc=$?; took=$(( $(date +%s) - start ))
[ "$rc" -eq 75 ] && [ "$took" -lt 5 ] && ok "OTHER exits 75 in ${took}s (bound: under 5 s)" || bad "OTHER rc=$rc in ${took}s"

echo "== login stand-in locked: relay cannot open, still no dialog =="
security lock-keychain "$RELAY"; security lock-keychain "$STORE"
job_read DEMO; rc=$?; [ "$rc" -eq 75 ] && ok "DEMO exits 75 when relay cannot be opened" || bad "rc=$rc"
out="$(secret-grant DEMO --for 1h < /dev/null 2>&1)"
case "$out" in *"is locked - unlock it"*) case "$out" in *--reset*) bad "grant suggests --reset for a locked store" ;; *) ok "grant says unlock the store, not --reset" ;; esac ;; *) bad "grant on a locked store: $out" ;; esac
security unlock-keychain -p store-pw "$STORE"

echo "== expiry and revoke =="
security unlock-keychain -p main-pw "$MAIN"
secret-grant OTHER --for 0m >/dev/null 2>&1
security lock-keychain "$MAIN"
job_read OTHER; rc=$?; [ "$rc" -eq 75 ] && ok "an expired grant is refused" || bad "expired rc=$rc"
secret-grant --list 2>&1 | grep "^OTHER" >/dev/null && bad "expired grant not deleted on read" || ok "expired grant deleted on read"
security unlock-keychain -p main-pw "$MAIN"; secret-grant OTHER --for 0m >/dev/null 2>&1; security lock-keychain "$MAIN"
job_read DEMO >/dev/null
security find-generic-password -a "$(id -un)" -s OTHER "$RELAY" >/dev/null 2>&1 && bad "reading DEMO left expired OTHER in relay" || ok "reading one grant deletes every expired one"
secret-grant --revoke DEMO >/dev/null 2>&1
job_read DEMO; rc=$?; [ "$rc" -eq 75 ] && ok "revoked DEMO is refused" || bad "revoked rc=$rc"

echo "== main unlocked: the normal path is unchanged =="
security unlock-keychain -p main-pw "$MAIN"
[ "$(job_read DEMO)" = "$VALUE" ] && ok "DEMO from the main keychain" || bad "main read"

echo "== reset =="
secret-grant --reset >/dev/null 2>&1
kcctl status "$RELAY" >/dev/null 2>&1; [ $? -eq 2 ] && ok "relay removed" || bad "relay still there"

echo "relay live: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
