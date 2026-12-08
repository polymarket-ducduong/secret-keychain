#!/usr/bin/env bats
# The reader on a locked keychain: never wait on an unlock dialog when no person is there.
# Relay storage itself needs real keychains: test/integration/relay-live.sh (RUN_LIVE=1).
load '../helpers/setup'

setup() { setup_secret_env; unset CLAUDE_CODE_ENTRYPOINT SECRET_PROMPT; printf 'API_KEY\ts3cr3t\n' > "$SECRET_STORE"; }
teardown() { teardown_secret_env; }

@test "unlocked keychain: read as before" {
  run secret API_KEY < /dev/null
  [ "$status" -eq 0 ]
  [ "$output" = "s3cr3t" ]
}

@test "locked keychain, no grant, no terminal: exit 75 at once with the grant hint" {
  KCCTL_MAIN=locked run secret API_KEY < /dev/null
  [ "$status" -eq 75 ]
  [[ "$output" == *"has no relay grant"* ]] || false
  [[ "$output" == *"secret-grant API_KEY"* ]] || false
  [[ "$output" != *"s3cr3t"* ]] || false
}

@test "locked keychain with SECRET_PROMPT=1: falls through to the keychain read" {
  KCCTL_MAIN=locked SECRET_PROMPT=1 run secret API_KEY < /dev/null
  [ "$status" -eq 0 ]
  [ "$output" = "s3cr3t" ]
}

@test "no lock status available: read as before" {
  SECRET_KCCTL=/nonexistent run secret API_KEY < /dev/null
  [ "$status" -eq 0 ]
  [ "$output" = "s3cr3t" ]
}

@test "locked keychain in an interactive Claude Code session: the dialog stays" {
  KCCTL_MAIN=locked CLAUDE_CODE_ENTRYPOINT=cli run secret API_KEY < /dev/null
  [ "$status" -eq 0 ]
  [ "$output" = "s3cr3t" ]
}

@test "locked keychain in headless claude -p: exit 75" {
  KCCTL_MAIN=locked CLAUDE_CODE_ENTRYPOINT=sdk-cli run secret API_KEY < /dev/null
  [ "$status" -eq 75 ]
}

@test "SECRET_PROMPT=0 never prompts, even in an interactive session" {
  KCCTL_MAIN=locked CLAUDE_CODE_ENTRYPOINT=cli SECRET_PROMPT=0 run secret API_KEY < /dev/null
  [ "$status" -eq 75 ]
}

@test "granting without python3 says so instead of blaming a locked keychain" {
  printf '#!/bin/bash\nexit 127\n' > "$BATS_TEST_TMPDIR/nopy"; chmod +x "$BATS_TEST_TMPDIR/nopy"
  SECRET_KCCTL="$BATS_TEST_TMPDIR/nopy" run "$REPO/bin/secret-grant" --list
  [ "$status" -eq 69 ]
  [[ "$output" == *"needs python3"* ]] || false
  [[ "$output" != *"is locked"* ]] || false
}

@test "locked keychain in a Claude desktop session: the dialog stays" {
  KCCTL_MAIN=locked CLAUDE_CODE_ENTRYPOINT=claude-desktop run secret API_KEY < /dev/null
  [ "$status" -eq 0 ]
  [ "$output" = "s3cr3t" ]
}

@test "secret-grant --for parses before or after the names, and refuses a missing value" {
  run "$REPO/bin/secret-grant" --for 7d API_KEY
  [[ "$output" != *"unknown option"* ]] || false
  run "$REPO/bin/secret-grant" API_KEY --for
  [ "$status" -eq 64 ]
  [[ "$output" == *"--for needs a duration"* ]] || false
  run "$REPO/bin/secret-grant" --for 7d
  [ "$status" -eq 64 ]
  [[ "$output" == *"name at least one secret"* ]] || false
  run "$REPO/bin/secret-grant" --bogus
  [ "$status" -eq 64 ]
}

@test "a relay that exists but cannot be opened is never reported as having no grants" {
  for cmd in --list "--revoke API_KEY" "--revoke --all" --sweep; do
    # shellcheck disable=SC2086
    KCCTL_RELAY=locked KCCTL_PWSTORE=locked run "$REPO/bin/secret-grant" $cmd
    [ "$status" -eq 75 ] || { echo "$cmd -> $status: $output"; false; }
    [[ "$output" == *"is locked - unlock it and retry"* ]] || false
    [[ "$output" != *"no grants"* ]] || false
  done
  KCCTL_RELAY=locked KCCTL_PWSTORE=unlocked run "$REPO/bin/secret-grant" --revoke API_KEY
  [ "$status" -eq 75 ]
  [[ "$output" == *"cannot be opened from its item"* ]] || false
}

@test "no relay at all: list, revoke and sweep report nothing to do and succeed" {
  run "$REPO/bin/secret-grant" --list;           [ "$status" -eq 0 ]; [[ "$output" == *"no grants"* ]] || false
  run "$REPO/bin/secret-grant" --revoke --all;   [ "$status" -eq 0 ]; [[ "$output" == *"no grants to revoke"* ]] || false
  run "$REPO/bin/secret-grant" --sweep;          [ "$status" -eq 0 ]
}

@test "--help prints the header comment and no code" {
  run "$REPO/bin/secret-grant" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"secret-grant --sweep"* ]] || false
  [[ "$output" != *"set -euo"* ]] || false
}

@test "a grant must name the one dagu job it is for" {
  run "$REPO/bin/secret-grant" API_KEY --for 7d
  [ "$status" -eq 64 ]
  [[ "$output" == *"--to <dag-name>"* ]] || false
  run "$REPO/bin/secret-grant" API_KEY --to 'bad name;x'
  [ "$status" -eq 64 ]
  SECRET_GRANT_DAGS_DIR="$BATS_TEST_TMPDIR" run "$REPO/bin/secret-grant" API_KEY --to job-none
  [ "$status" -eq 64 ]
  [[ "$output" == *"no DAG job-none"* ]] || false
  run "$REPO/bin/secret-grant" --revoke --all FOO
  [ "$status" -eq 64 ]
  run "$REPO/bin/secret-grant" --revoke
  [ "$status" -eq 64 ]
}

@test "--to accepts a DAG by its name: field, not only its file name" {
  printf 'name: parent\nsteps: []\n---\nname: "child-job"\nsteps: []\n' > "$BATS_TEST_TMPDIR/parent.yaml"
  SECRET_GRANT_DAGS_DIR="$BATS_TEST_TMPDIR" run "$REPO/bin/secret-grant" API_KEY --to child-job --for 1h
  [[ "$output" != *"no DAG"* ]] || false
  SECRET_GRANT_DAGS_DIR="$BATS_TEST_TMPDIR" run "$REPO/bin/secret-grant" API_KEY --to child --for 1h
  [ "$status" -eq 64 ]
  [[ "$output" == *"no DAG child"* ]] || false
}

@test "each source keychain has its own relay and unlock item" {
  run bash -c '. "$1/lib/relay.sh"; echo "$relay_kc $relay_pw_service"' _ "$REPO"
  [ "$output" = "relay-test.keychain secret-keychain-relay:relay-test.keychain" ] || false
  run env SECRET_KEYCHAIN=ai.keychain bash -c '. "$1/lib/relay.sh"; echo "$relay_kc $relay_pw_service"' _ "$REPO"
  [ "$output" = "relay.keychain secret-keychain-relay" ] || false
  run env SECRET_KEYCHAIN=work.keychain bash -c '. "$1/lib/relay.sh"; echo "$relay_kc"' _ "$REPO"
  [ "$output" = "relay-work.keychain" ] || false
  run env SECRET_KEYCHAIN=/work/ai.keychain bash -c '. "$1/lib/relay.sh"; echo "$relay_kc"' _ "$REPO"
  a="$output"
  run env SECRET_KEYCHAIN=/home/ai.keychain bash -c '. "$1/lib/relay.sh"; echo "$relay_kc"' _ "$REPO"
  [ "$a" != "$output" ] && [ "$a" != relay.keychain ] || { echo "same relay: $a $output"; false; }
  run env SECRET_KEYCHAIN=/work/ai.keychain-db bash -c '. "$1/lib/relay.sh"; echo "$relay_kc"' _ "$REPO"
  [ "$a" = "$output" ] || { echo "-db spelling got another relay: $a $output"; false; }
  mkdir -p "$BATS_TEST_TMPDIR/d1" "$BATS_TEST_TMPDIR/d2"
  run env SECRET_KEYCHAIN=./ai.keychain bash -c 'cd "$2" && . "$1/lib/relay.sh"; echo "$relay_kc"' _ "$REPO" "$BATS_TEST_TMPDIR/d1"
  a="$output"
  run env SECRET_KEYCHAIN=./ai.keychain bash -c 'cd "$2" && . "$1/lib/relay.sh"; echo "$relay_kc"' _ "$REPO" "$BATS_TEST_TMPDIR/d2"
  [ "$a" != "$output" ] || { echo "relative path shared a relay: $a"; false; }
  run env SECRET_RELAY_KEYCHAIN=x/relay-y.keychain bash -c 'cd "$2" && . "$1/lib/relay.sh"; echo "$relay_pw_service"' _ "$REPO" "$BATS_TEST_TMPDIR/d1"
  [ "$output" = "secret-keychain-relay:$BATS_TEST_TMPDIR/d1/x/relay-y.keychain" ] || false
  run env SECRET_KEYCHAIN="$HOME/Library/Keychains/team/work.keychain" bash -c 'cd "$2" && . "$1/lib/relay.sh"; echo "$relay_kc"' _ "$REPO" "$BATS_TEST_TMPDIR/d1"
  a="$output"
  mkdir -p "$BATS_TEST_TMPDIR/d1/team"
  run env SECRET_KEYCHAIN=./team/work.keychain bash -c 'cd "$2" && . "$1/lib/relay.sh"; echo "$relay_kc"' _ "$REPO" "$BATS_TEST_TMPDIR/d1"
  [ "$a" != "$output" ] || { echo "nested Keychains path shared a relay with a relative one: $a"; false; }
  run env SECRET_KEYCHAIN="$HOME/Library/Keychains/ai.keychain-db" bash -c '. "$1/lib/relay.sh"; echo "$relay_kc"' _ "$REPO"
  [ "$output" = relay.keychain ] || false
  run env SECRET_RELAY_KEYCHAIN=/a/relay-x.keychain bash -c '. "$1/lib/relay.sh"; echo "$relay_pw_service"' _ "$REPO"
  [ "$output" = "secret-keychain-relay:/a/relay-x.keychain" ] || false
}

@test "the relay may not be the source, login or password-store keychain" {
  for kc in test.keychain login.keychain-db /Users/x/Library/Keychains/login.keychain-db LOGIN.KEYCHAIN-DB Test.Keychain work.keychain; do
    SECRET_RELAY_KEYCHAIN="$kc" run "$REPO/bin/secret-grant" --list
    [ "$status" -eq 64 ] || { echo "accepted $kc"; return 1; }
  done
}

@test "a granted name is letters, digits and . _ - only; a DAG name may start with _" {
  touch "$BATS_TEST_TMPDIR/_nightly.yaml"
  for n in "TEAM TOKEN" 'API*' '-x'; do
    SECRET_GRANT_DAGS_DIR="$BATS_TEST_TMPDIR" run "$REPO/bin/secret-grant" "$n" --to _nightly --for 1h
    [ "$status" -eq 64 ] || { echo "accepted $n"; return 1; }
  done
  SECRET_GRANT_DAGS_DIR="$BATS_TEST_TMPDIR" run "$REPO/bin/secret-grant" API_KEY --to _nightly --for 1h
  [[ "$output" != *"--to takes"* ]] || false
}

@test "sourcing the relay library turns tracing off" {
  run bash -xc '. "$1/lib/relay.sh"; x=TRACE_ME_NOT' _ "$REPO"
  [[ "$output" != *TRACE_ME_NOT* ]] || false
}

@test "--to refuses a DAG file whose name: field names another job" {
  printf 'name: linear-sync\nsteps: []\n' > "$BATS_TEST_TMPDIR/nightly.yaml"
  SECRET_GRANT_DAGS_DIR="$BATS_TEST_TMPDIR" run "$REPO/bin/secret-grant" API_KEY --to nightly --for 1h
  [ "$status" -eq 64 ] || false
  [[ "$output" == *"--to linear-sync"* ]] || false
  printf -- '---\nname: linear-sync\nsteps: []\n---\nname: child\n' > "$BATS_TEST_TMPDIR/opener.yaml"
  SECRET_GRANT_DAGS_DIR="$BATS_TEST_TMPDIR" run "$REPO/bin/secret-grant" API_KEY --to opener --for 1h
  [ "$status" -eq 64 ] || false
  [[ "$output" == *"--to linear-sync"* ]] || false
  SECRET_GRANT_DAGS_DIR="$BATS_TEST_TMPDIR" run "$REPO/bin/secret-grant" API_KEY --to linear-sync --for 1h
  [[ "$output" != *"no DAG"* ]] || false
}

@test "--for reads digits as base 10, never octal" {
  touch "$BATS_TEST_TMPDIR/job-a.yaml"
  SECRET_GRANT_DAGS_DIR="$BATS_TEST_TMPDIR" SECRET_GRANT_MAX_HOURS=200 run "$REPO/bin/secret-grant" API_KEY --to job-a --for 010d
  [ "$status" -eq 64 ]
  [[ "$output" == *"over the 200h limit"* ]] || false
  SECRET_GRANT_DAGS_DIR="$BATS_TEST_TMPDIR" run "$REPO/bin/secret-grant" API_KEY --to job-a --for 08h
  [[ "$output" != *"--for takes"* ]] || false
}

@test "--revoke --to JOB with a relay that cannot be opened is never a blind 'none'" {
  KCCTL_RELAY=locked KCCTL_PWSTORE=locked run "$REPO/bin/secret-grant" --revoke --to job-a
  [ "$status" -eq 75 ]
  [[ "$output" != *"no grants"* ]] || false
}

@test "a grant lookup that fails is an error, never 'no grant'" {
  run bash -c 'code=$2; . "$1/lib/relay.sh"; security() { return "$code"; }; relay_delete API_KEY job-a; echo "rc=$?"' _ "$REPO" 51
  [[ "$output" == *"rc=2"* ]] || false
  run bash -c 'code=$2; . "$1/lib/relay.sh"; security() { return "$code"; }; relay_delete API_KEY job-a; echo "rc=$?"' _ "$REPO" 44
  [[ "$output" == *"rc=1"* ]] || false
}

@test "a namespaced name can be granted; a job inside a dagu project is never served" {
  run bash -c '. "$1/lib/relay.sh"; relay_name_ok shared/app-key && echo ok' _ "$REPO"
  [ "$output" = ok ] || false
  run bash -c '. "$1/lib/relay.sh"; relay_name_ok "/lead" || echo refused' _ "$REPO"
  [ "$output" = refused ] || false
  run env DAG_NAME=job-a DAGU_PROJECT=team bash -c '. "$1/lib/relay.sh"; ps() { echo dagu; }; relay_caller; echo "rc=$?"' _ "$REPO"
  [[ "$output" == *"rc=1"* ]] || false
  run env DAG_NAME=job-a bash -c '. "$1/lib/relay.sh"; ps() { echo dagu; }; relay_caller; echo " rc=$?"' _ "$REPO"
  [[ "$output" == "job-a rc=0" ]] || false
}

@test "a failed automatic sweep warns on stderr and leaves stdout alone" {
  run bash -c '. "$1/lib/relay.sh"; relay_job_ok() { :; }; relay_unlock() { :; }; relay_sweep() { return 1; }; relay_expiry() { echo 9999999999; }; security() { echo VALUE; }; relay_get API_KEY job-a 2>/dev/null' _ "$REPO"
  [ "$output" = VALUE ] || false
  run bash -c '. "$1/lib/relay.sh"; relay_job_ok() { :; }; relay_unlock() { :; }; relay_sweep() { return 1; }; relay_expiry() { echo 9999999999; }; security() { echo VALUE; }; relay_get API_KEY job-a 2>&1 >/dev/null' _ "$REPO"
  [[ "$output" == *"could not be removed"* ]] || false
}

@test "a sweep that loses a race for an expired grant is not a failure" {
  run bash -c 'd=$2; . "$1/lib/relay.sh"; relay_names() { echo "API_KEY job-a 1"; }; relay_expiry() { if [ -e "$d/$2.gone" ]; then return 1; fi; echo 1; }; relay_delete() { : > "$d/job-a.gone"; return 3; }; relay_sweep; echo "rc=$?"' _ "$REPO" "$BATS_TEST_TMPDIR"
  [[ "$output" == *"rc=0"* ]] || false
  run bash -c '. "$1/lib/relay.sh"; relay_names() { echo "API_KEY job-a 1"; }; relay_expiry() { echo 1; }; relay_delete() { return 3; }; relay_sweep; echo "rc=$?"' _ "$REPO"
  [[ "$output" == *"rc=1"* ]] || false
  run bash -c '. "$1/lib/relay.sh"; relay_names() { echo "API_KEY job-a 1"; }; relay_expiry() { echo 1; }; relay_delete() { return 1; }; relay_sweep; echo "rc=$?"' _ "$REPO"
  [[ "$output" == *"rc=0"* ]] || false
}

@test "a dagu step with a terminal or interactive entrypoint still takes the relay path" {
  KCCTL_MAIN=locked DAG_NAME=job-a CLAUDE_CODE_ENTRYPOINT=cli run secret API_KEY < /dev/null
  [ "$status" -eq 75 ] || false
  [[ "$output" != *"s3cr3t"* ]] || false
}

@test "--reset keeps the unlock item when the relay cannot be deleted" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/bash\ncase "$1" in delete-keychain) exit 1 ;; delete-generic-password) echo deleted-item >> "%s/calls"; exit 0 ;; *) exit 0 ;; esac\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/bin/security"
  chmod +x "$BATS_TEST_TMPDIR/bin/security"
  KCCTL_RELAY=unlocked PATH="$BATS_TEST_TMPDIR/bin:$PATH" run "$REPO/bin/secret-grant" --reset
  [ "$status" -eq 1 ] || false
  [[ "$output" == *"could not delete"* ]] || false
  [ ! -e "$BATS_TEST_TMPDIR/calls" ] || false
}

