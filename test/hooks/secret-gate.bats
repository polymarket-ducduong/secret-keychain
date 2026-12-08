#!/usr/bin/env bats
# Tests for the PreToolUse Bash gate. Feeds a hook JSON payload on stdin and
# asserts block (exit 2) vs allow (exit 0, no output). An ask also exits 0, with JSON on stdout.
load '../helpers/setup'

setup() {
  setup_secret_env
  command -v jq >/dev/null 2>&1 || skip "jq not installed"
  GATE="$REPO/agent/claude/hooks/secret-gate.sh"
}
teardown() { teardown_secret_env; }

# emit a hook payload for a given Bash command into $BATS_TEST_TMPDIR/p.json
payload() {
  jq -n --arg c "$1" '{tool_input: {command: $c}}' > "$BATS_TEST_TMPDIR/p.json"
}

@test "blocks secret-add" {
  payload "secret-add FOO"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *"human-only"* ]] || false
}

@test "blocks secret-rm and secret-paste" {
  payload "secret-rm FOO"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  payload "echo hi && secret-paste BAR"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "blocks secret-upgrade (agent must not self-modify tooling)" {
  payload "secret-upgrade"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *"human-only"* ]] || false
}

@test "blocks secret-rename (agent must not move a secret between names)" {
  payload "secret-rename OLD_NAME NEW_NAME"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *"human-only"* ]] || false
}

@test "blocks secret-rename when chained after another command" {
  payload "echo hi && secret-rename A B"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *"human-only"* ]] || false
}

@test "blocks a human-only command called by path" {
  payload "~/.local/bin/secret-add-file --delete-source NAME FILE"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *"human-only"* ]] || false
  payload "/opt/secret-keychain/bin/secret-rm FOO"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "blocks a human-only command inside a substitution or quotes" {
  payload 'echo "$(secret-add-file NAME FILE)"'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  payload 'x=`secret-paste FOO`'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  payload "bash -c 'secret-rotate FOO'"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "blocks backslash and redirect forms" {
  payload '\secret-add FOO'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  payload 'secret-rm>/dev/null FOO'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  payload 'echo x && /opt/kc/bin/secret-rotate<in'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "blocks a line continuation and an upper-case name" {
  for c in $'secret-rm\\\n FOO' 'SECRET-RM FOO' '~/.local/bin/SECRET-ROTATE FOO' 'Secret-Paste FOO' 'git -c core.pager=secret-rm log' 'rg --pre=secret-rm x .'; do
    payload "$c"
    run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
}

@test "a grep error asks instead of allowing" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\nexit 2\n' > "$BATS_TEST_TMPDIR/bin/grep"
  chmod +x "$BATS_TEST_TMPDIR/bin/grep"
  payload "echo hello"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"permissionDecision":"ask"'* ]] || false
  [[ "$output" == *"grep failed"* ]] || false
}

@test "allows reading a human-only command's source by path" {
  for c in 'cat bin/secret-add' 'diff bin/secret-rm bin/secret-rotate' 'shellcheck bin/secret-add bin/secret-paste' 'ls ~/.local/bin/secret-rotate'; do
    payload "$c"
    run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
}

@test "blocks a path form behind a launcher, an assignment or a reader with a chain" {
  for c in 'env ~/.local/bin/secret-rm FOO' 'sudo /opt/kc/bin/secret-add FOO' 'bash ~/.local/bin/secret-rm FOO' 'xargs ~/.local/bin/secret-rm < names' 'FOO=1 ~/.local/bin/secret-rm X' '{ ~/.local/bin/secret-rm FOO; }' 'if ~/.local/bin/secret-rm FOO; then :; fi' 'cat x; ~/.local/bin/secret-rm FOO' 'cat $(~/.local/bin/secret-paste FOO)' 'rg --pre ~/.local/bin/secret-rm x .' 'git -c core.pager=~/.local/bin/secret-rm log' 'git diff -- bin/secret-rm' $'cat x\n~/.local/bin/secret-rm FOO'; do
    payload "$c"
    run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
}

@test "still allows secret-list and \$(secret NAME) next to the new boundaries" {
  payload 'echo "$(secret FOO)" && ~/.local/bin/secret-list'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "blocks secret-add-file directly and in a command chain" {
  payload "secret-add-file --base64 --delete-source shared/test input.pem"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *"human-only"* ]] || false
  payload "echo ready && secret-add-file shared/test input.pem"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *"human-only"* ]] || false
}

@test "blocks secret-config (agent must not change cache duration)" {
  payload "secret-config 1h --force"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *"human-only"* ]] || false
}

@test "allows secret read and secret-list" {
  payload "secret GITHUB_TOKEN"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 0 ]
  payload "secret-list"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 0 ]
}

@test "allows inline-secret-shaped string when wrapped in \$(secret ...)" {
  payload 'curl -H "Authorization: Bearer $(secret STRIPE)" https://api.stripe.com'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 0 ]
}

@test "blocks a raw inline token (github)" {
  payload 'curl -H "Authorization: Bearer ghp_0123456789012345678901234567890123" x'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Inline secret detected"* ]] || false
}

@test "BYPASS_SECRET_GATE=1 allows everything" {
  payload "secret-add FOO"
  BYPASS_SECRET_GATE=1 run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 0 ]
}

@test "blocks anthropic sk-ant- token" {
  payload 'curl -H "x-api-key: sk-ant-api03-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" x'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "blocks openai sk-proj- token" {
  payload 'export OPENAI_API_KEY=sk-proj-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "blocks postgres connection URI with embedded password" {
  payload 'psql postgres://user:p4ssw0rd@db.example.com:5432/app'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "blocks https URL with embedded basic-auth" {
  payload 'git clone https://user:t0ken-abc-xyz@github.com/c0x12c/secret-keychain.git'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "blocks curl -u user:secret basic auth" {
  payload 'curl -u admin:s3cret-p4ss-word https://api.example.com/v1/x'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "blocks JWT triple" {
  payload 'curl -H "Authorization: Bearer eyJhbGciOiJIUzI1NiIs.eyJzdWIiOiIxMjM0NTY3.SflKxwRJSMeKKF2QT4f"'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "blocks npm token" {
  payload 'echo //registry.npmjs.org/:_authToken=npm_abcdefghijklmnopqrstuvwxyz0123456789 > .npmrc'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ]
}

@test "allows benign URL with port but no userinfo" {
  payload 'curl https://api.example.com:8443/v1/users'
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 0 ]
}

# A gate that cannot run must not allow silently: Claude Code lets the call through
# on exit 0 and on any exit but 2, so the only safe answer left is an "ask".
@test "missing jq -> ask, never a silent allow" {
  mkdir -p "$BATS_TEST_TMPDIR/pathsbx"
  for util in bash grep cat echo; do
    ln -sf "$(command -v $util)" "$BATS_TEST_TMPDIR/pathsbx/$util"
  done
  run bash -c "PATH='$BATS_TEST_TMPDIR/pathsbx' bash '$GATE' </dev/null 2>/dev/null"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"permissionDecision":"ask"'* ]] || false
  [[ "$output" == *"jq is not on PATH"* ]] || false
}

@test "a crash part-way through -> ask, never a silent allow" {
  # jq that passes the input check and then fails: set -e ends the gate with exit 5,
  # which Claude Code would have treated as an allow.
  payload "ls"
  mkdir -p "$BATS_TEST_TMPDIR/pathsbx"
  for util in bash grep cat echo sed tr; do
    ln -sf "$(command -v $util)" "$BATS_TEST_TMPDIR/pathsbx/$util"
  done
  printf '#!/bin/bash\ncase "$*" in *object*) exit 0 ;; *) exit 5 ;; esac\n' > "$BATS_TEST_TMPDIR/pathsbx/jq"
  chmod +x "$BATS_TEST_TMPDIR/pathsbx/jq"
  run bash -c "PATH='$BATS_TEST_TMPDIR/pathsbx' bash '$GATE' < '$BATS_TEST_TMPDIR/p.json' 2>/dev/null"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"permissionDecision":"ask"'* ]] || false
  [[ "$output" == *"exit 5"* ]] || false
}

@test "BYPASS_SECRET_GATE=1 still skips the gate when jq is missing" {
  mkdir -p "$BATS_TEST_TMPDIR/pathsbx"
  ln -sf "$(command -v bash)" "$BATS_TEST_TMPDIR/pathsbx/bash"
  run bash -c "BYPASS_SECRET_GATE=1 PATH='$BATS_TEST_TMPDIR/pathsbx' bash '$GATE' </dev/null"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "blocks granting: secret-grant NAME, by path, chained, and behind a launcher" {
  for c in "secret-grant FOO" "secret-grant FOO --for 7d" "secret-grant FOO --to job-a --for 7d" "secret-grant --to job-a FOO" "/x/bin/secret-grant FOO" "env secret-grant FOO" \
           "SECRET-GRANT FOO" "secret-grant --list; secret-grant FOO" "secret-grant --list \$(secret-grant FOO)" \
           "bash bin/secret-grant FOO" "cat bin/secret-grant | bash"; do
    payload "$c"
    run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
    [[ "$output" == *"secret-grant is human-only"* ]] || false
  done
}

@test "blocks a grant hidden by quoting, escaping or brace expansion" {
  for c in "se''cret-grant FOO --to job-a --for 1h" "\"secret-grant\" FOO" "secret\\-grant FOO" "secret-{grant,decoy} FOO" "/x/bin/secret-{grant,x} FOO" "\$'secret-grant' FOO" \
           "secret-gr*nt FOO" "se''cret-rm FOO" "secret-\$(echo grant) FOO" "secret-gran\$'t' FOO" "{secret-grant,} FOO" \
           "{secret-grant,FOO,--to,job-a}" "secret-grant\${IFS}FOO" "secret-gr\${a}ant FOO" "secret-gr\`\`ant FOO" \
           "cat x =(secret-grant FOO --to job-a)" "bash <<<'secret-grant FOO --to job-a'" "bash <<<'secret-rm FOO'" "bash <<<secret-grant FOO" "\$'secret-gr\\x61nt' FOO" "\$'\\163ecret-grant' FOO" "\$'\\563ecret-grant' API_KEY --to job-a" "s=secret; \"\$s\"-grant API_KEY --to job-a" "s=secret ; \"\$s\"-rm FOO" "X=secr; \${X}et-grant FOO --to job-a" "X=secr; \${X}et-rm FOO" "export s=secret
\"\$s\"-grant FOO --to j" "se\${UNSET_VAR:-}cret-grant FOO" "\$'secret-\\x67rant' FOO" "\$(echo secret)-rm FOO" "\$'secret-grant\\0suffix' API_KEY --to job-a" "\${x}secret-grant FOO --to job-a" "\"\$x\"secret-grant FOO" "\"\$x\"secret-rm FOO" "secret-\\
grant FOO --to job-a"; do
    payload "$c"
    run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
  for c in "ls bin/secret-*" "secret FOO" "echo \$(secret FOO)" "kubectl get secret app-secret-\$ENV -o yaml" "kubectl get cm \$APP-config -o yaml" "kubectl get secret app \$APP-config -o yaml" "kubectl get configmap \${APP}-config" "kubectl get secrets -o name | grep \${APP}-config" "kubectl create secret generic db --from-literal=DB_SECRET=x -n \$APP-config" "cp app.conf \$HOME-config.bak" "aws secretsmanager get-secret-value --secret-id \$ENV-config" "curl -d '{\"secret-id\":\"x\"}' https://example.invalid" "secret-grant --list" "~/.local/bin/secret-grant --list" "/x/bin/secret-grant --sweep"; do
    payload "$c"
    run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
    [ "$status" -eq 0 ] || { echo "not allowed: $c ($output)"; return 1; }
  done
}

@test "a shell-built secret- name says why it was blocked" {
  payload "find bin -name 'secret-*'"
  run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
  [ "$status" -eq 2 ] || false
  [[ "$output" == *"built by the shell"* ]] || false
}

@test "allows the narrowing secret-grant calls and reading its source" {
  for c in "secret-grant --list" "secret-grant --revoke FOO" "secret-grant --revoke FOO --to job-a" "secret-grant --revoke --all" "secret-grant --sweep" \
           "cat bin/secret-grant" "grep -n relay bin/secret-grant"; do
    payload "$c"
    run bash "$GATE" < "$BATS_TEST_TMPDIR/p.json"
    [ "$status" -eq 0 ] && [ -z "$output" ] || { echo "not allowed: $c ($output)"; return 1; }
  done
}
