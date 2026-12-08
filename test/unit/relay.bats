#!/usr/bin/env bats
# The reader on a locked keychain: never wait on an unlock dialog when no person is there.
# Relay storage itself needs real keychains: test/integration/relay-live.sh (RUN_LIVE=1).
load '../helpers/setup'

setup() { setup_secret_env; printf 'API_KEY\ts3cr3t\n' > "$SECRET_STORE"; }
teardown() { teardown_secret_env; }

@test "unlocked keychain: read as before" {
  run secret API_KEY < /dev/null
  [ "$status" -eq 0 ]
  [ "$output" = "s3cr3t" ]
}

@test "locked keychain, no grant, no terminal: exit 75 at once with the grant hint" {
  KCCTL_MAIN=locked run secret API_KEY < /dev/null
  [ "$status" -eq 75 ]
  [[ "$output" == *"has no relay grant"* ]]
  [[ "$output" == *"secret-grant API_KEY"* ]]
  [[ "$output" != *"s3cr3t"* ]]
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
