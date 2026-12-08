#!/bin/bash
# Live test of relay grants on throwaway keychains and the real macOS `security`: a main keychain,
# a relay keychain, and a stand-in for the login keychain that holds relay's password. Never touches
# ai.keychain or login.keychain. Gated by RUN_LIVE=1 (see test/run.sh).
# shellcheck disable=SC2015  # `cmd && ok || bad`: ok never fails
set -uo pipefail

REPO="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MAIN="sk_relay_main_$$.keychain" STORE="sk_relay_store_$$.keychain" RELAY="relay_sk_$$.keychain"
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
# Grants name a dagu job; the reader checks DAG_NAME and a dagu ancestor. A symlink to bash named
# dagu stands in for the scheduler (a copied binary is SIGKILLed on macOS).
DAGS="$SECRET_STATE_DIR/dags"; mkdir -p "$DAGS"; touch "$DAGS/job-a.yaml" "$DAGS/job-b.yaml"
export SECRET_GRANT_DAGS_DIR="$DAGS"
ln -s /bin/bash "$SECRET_STATE_DIR/dagu"
# A read as a job makes it: under dagu as JOB, stdin not a terminal, never longer than 10 s (a
# dialog would hang). The trailing `exit` stops bash exec-ing secret in place of the dagu process.
job_read_as() { DAG_NAME="$1" perl -e 'alarm 10; exec @ARGV' "$SECRET_STATE_DIR/dagu" -c 'secret "$0"; exit $?' "$2" < /dev/null 2>/dev/null; }
job_read() { job_read_as job-a "$1"; }

security create-keychain -p main-pw "$MAIN" && security create-keychain -p store-pw "$STORE" || { echo "ABORT: create"; exit 1; }
printf 'add-generic-password -a "%s" -s DEMO -w "%s" "%s"\n' "$(id -un)" "$(printf '%s' "$VALUE" | sed 's/\\/\\\\/g; s/"/\\"/g')" "$MAIN" | security -i >/dev/null
security add-generic-password -a "$(id -un)" -s OTHER -w other "$MAIN"

echo "== grant =="
secret-grant DEMO --for 1h >/dev/null 2>&1; [ $? -eq 64 ] && ok "a grant without --to is refused" || bad "grant without --to"
secret-grant DEMO --to job-nope --for 1h >/dev/null 2>&1; [ $? -eq 64 ] && ok "a grant to a DAG that does not exist is refused" || bad "grant to unknown DAG"
out="$(secret-grant DEMO --to job-a --for 1h 2>&1)" && echo "$out" | grep "granted DEMO to job-a" >/dev/null && ok "granted DEMO to job-a" || bad "grant ($out)"
[ "$(kcctl status "$RELAY")" = unlocked ] && ok "relay created and open" || bad "relay status"
secret-grant --list 2>&1 | grep "^DEMO	to job-a	until" >/dev/null && ok "--list shows DEMO for job-a" || bad "--list"
secret-grant --list 2>&1 | grep "secret-keychain-relay" >/dev/null && bad "--list leaks the unlock item" || ok "--list hides the unlock item"

echo "== main locked, relay locked: a job still reads a granted name =="
security lock-keychain "$MAIN"; security lock-keychain "$RELAY"
[ "$(kcctl status "$MAIN")" = locked ] && ok "main is locked" || bad "main not locked"
v="$(job_read DEMO)"; [ "$v" = "$VALUE" ] && ok "DEMO read via relay, value intact" || bad "relay read got '$v'"
grep -E -q "secret=DEMO ppid=[0-9]+ pcomm=.* via=relay to=job-a" "$SECRET_STATE_DIR/secret-fetch.log" && ok "audit log says via=relay to=job-a" || bad "audit"

echo "== only the named job gets it =="
job_read_as job-b DEMO; rc=$?; [ "$rc" -eq 75 ] && ok "another dagu job is refused (75)" || bad "job-b rc=$rc"
err="$(DAG_NAME=job-b perl -e 'alarm 10; exec @ARGV' "$SECRET_STATE_DIR/dagu" -c 'secret DEMO; exit $?' < /dev/null 2>&1 >/dev/null)"
case "$err" in *"granted to job-a, not to job-b"*) ok "the refusal names the holder and the caller" ;; *) bad "refusal text: $err" ;; esac
grep -q "secret=DEMO .*refused=relay caller=job-b" "$SECRET_STATE_DIR/secret-fetch.log" && ok "the refusal is in the audit log" || bad "refusal not logged"
v="$(DAG_NAME=job-a perl -e 'alarm 10; exec @ARGV' secret DEMO < /dev/null 2>/dev/null)"; rc=$?
[ "$rc" -eq 75 ] && [ -z "$v" ] && ok "DAG_NAME without a dagu ancestor is refused" || bad "env-only caller rc=$rc"
v="$(perl -e 'alarm 10; exec @ARGV' "$SECRET_STATE_DIR/dagu" -c 'secret DEMO; exit $?' < /dev/null 2>/dev/null)"; rc=$?
[ "$rc" -eq 75 ] && [ -z "$v" ] && ok "a dagu ancestor without DAG_NAME is refused" || bad "no DAG_NAME rc=$rc"

echo "== no grant: fails at once instead of waiting on a dialog =="
start=$(date +%s); job_read OTHER; rc=$?; took=$(( $(date +%s) - start ))
[ "$rc" -eq 75 ] && [ "$took" -lt 5 ] && ok "OTHER exits 75 in ${took}s (bound: under 5 s)" || bad "OTHER rc=$rc in ${took}s"
grep -q "secret=OTHER .*refused=relay caller=job-a why=no-grant" "$SECRET_STATE_DIR/secret-fetch.log" && ok "a no-grant refusal is logged with its reason" || bad "no-grant refusal not logged"

echo "== login stand-in locked: relay cannot open, still no dialog =="
security lock-keychain "$RELAY"; security lock-keychain "$STORE"
job_read DEMO; rc=$?; [ "$rc" -eq 75 ] && ok "DEMO exits 75 when relay cannot be opened" || bad "rc=$rc"
grep -q "secret=DEMO .*refused=relay caller=job-a why=relay-unopenable" "$SECRET_STATE_DIR/secret-fetch.log" && ok "an unopenable relay is logged as the reason" || bad "unopenable refusal not logged"
err="$(DAG_NAME=job-a perl -e 'alarm 10; exec @ARGV' "$SECRET_STATE_DIR/dagu" -c 'secret DEMO; exit $?' < /dev/null 2>&1 >/dev/null)"
case "$err" in *"cannot be opened because"*"is locked"*) case "$err" in *"no relay grant"*) bad "says no grant while relay is unreadable" ;; *) ok "a locked store is named, not reported as no grant" ;; esac ;; *) bad "locked-store message: $err" ;; esac
out="$(secret-grant DEMO --to job-a --for 1h < /dev/null 2>&1)"
case "$out" in *"is locked - unlock it"*) case "$out" in *--reset*) bad "grant suggests --reset for a locked store" ;; *) ok "grant says unlock the store, not --reset" ;; esac ;; *) bad "grant on a locked store: $out" ;; esac
security unlock-keychain -p store-pw "$STORE"

echo "== expiry and revoke =="
security unlock-keychain -p main-pw "$MAIN"
secret-grant OTHER --to job-a --for 0m >/dev/null 2>&1
security lock-keychain "$MAIN"
job_read OTHER; rc=$?; [ "$rc" -eq 75 ] && ok "an expired grant is refused" || bad "expired rc=$rc"
secret-grant --list 2>&1 | grep "^OTHER" >/dev/null && bad "expired grant not deleted on read" || ok "expired grant deleted on read"
security unlock-keychain -p main-pw "$MAIN"; secret-grant OTHER --to job-b --for 0m >/dev/null 2>&1; secret-grant DEMO --to job-b --for 1h >/dev/null 2>&1; security lock-keychain "$MAIN"
job_read DEMO >/dev/null
security find-generic-password -a job:job-b -s OTHER "$RELAY" >/dev/null 2>&1 && bad "reading DEMO left expired OTHER in relay" || ok "reading one grant deletes every expired one"
secret-grant --revoke DEMO --to job-a >/dev/null 2>&1
job_read_as job-a DEMO; rc=$?; [ "$rc" -eq 75 ] && ok "DEMO revoked from job-a is refused to job-a" || bad "revoked rc=$rc"
[ "$(job_read_as job-b DEMO)" = "$VALUE" ] && ok "job-b keeps its own grant of DEMO" || bad "job-b lost DEMO"
security unlock-keychain -p main-pw "$MAIN"; secret-grant OTHER --to job-b --for 1h >/dev/null 2>&1; security lock-keychain "$MAIN"
out="$(secret-grant --revoke --to job-b 2>&1)"
case "$out" in *"revoked DEMO from job-b"*"revoked OTHER from job-b"*) ok "--revoke --to JOB removes every grant to that job" ;; *) bad "--revoke --to: $out" ;; esac
job_read_as job-b OTHER >/dev/null; rc=$?; [ "$rc" -eq 75 ] && ok "after --revoke --to job-b, job-b reads nothing" || bad "job-b still reads rc=$rc"
out="$(secret-grant --revoke --to job-b 2>&1)"; case "$out" in *"no grants to revoke to job-b"*) ok "a second --revoke --to finds none, from relay" ;; *) bad "second revoke: $out" ;; esac
security unlock-keychain -p main-pw "$MAIN"; secret-grant DEMO --to job-b --for 1h >/dev/null 2>&1; security lock-keychain "$MAIN"
secret-grant --revoke DEMO >/dev/null 2>&1
job_read_as job-b DEMO; rc=$?; [ "$rc" -eq 75 ] && ok "--revoke NAME removes every job's grant" || bad "revoke all jobs rc=$rc"

echo "== an item from before grants named a job is never served and is swept =="
printf 'add-generic-password -a "%s" -s LEGACY -j "expires=%s" -w legacy "%s"\n' "$(id -un)" "$(( $(date +%s) + 3600 ))" "$RELAY" | security -i >/dev/null
v="$(job_read LEGACY)"; [ -z "$v" ] && ok "a job-less item is not served" || bad "legacy served"
secret-grant --sweep >/dev/null 2>&1
security find-generic-password -a "$(id -un)" -s LEGACY "$RELAY" >/dev/null 2>&1 && bad "legacy item survived --sweep" || ok "--sweep deletes a job-less item"
printf 'add-generic-password -a "%s" -s UNTAGGED -w keep "%s"\n' "$(id -un)" "$RELAY" | security -i >/dev/null
secret-grant --sweep >/dev/null 2>&1
security find-generic-password -a "$(id -un)" -s UNTAGGED "$RELAY" >/dev/null 2>&1 && ok "--sweep leaves an item that is not a grant" || bad "--sweep deleted an untagged item"
grep -q UNTAGGED <<<"$(secret-grant --list 2>&1)" && bad "--list shows an untagged item" || ok "--list shows grants only"
printf 'add-generic-password -a "job:job-a" -s NOTAGRANT -w keep "%s"\n' "$RELAY" | security -i >/dev/null
secret-grant --revoke NOTAGRANT --to job-a >/dev/null 2>&1
security find-generic-password -a "job:job-a" -s NOTAGRANT "$RELAY" >/dev/null 2>&1 && ok "--revoke --to leaves an item that is not a grant" || bad "--revoke --to deleted a non-grant item"
st="$(kcctl status "$HOME/Library/Keychains/$MAIN" 2>/dev/null)"; [ -n "$st" ] && ok "kcctl finds a keychain by path through its -db file" || bad "kcctl missed $MAIN by path"

echo "== main unlocked: the normal path is unchanged =="
security unlock-keychain -p main-pw "$MAIN"
[ "$(job_read DEMO)" = "$VALUE" ] && ok "DEMO from the main keychain" || bad "main read"

echo "== reset =="
secret-grant --reset >/dev/null 2>&1
kcctl status "$RELAY" >/dev/null 2>&1; [ $? -eq 2 ] && ok "relay removed" || bad "relay still there"

echo "relay live: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
