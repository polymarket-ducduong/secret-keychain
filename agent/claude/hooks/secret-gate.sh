#!/bin/bash
# PreToolUse hook (Bash) for secret-keychain.
#
# Two hard blocks (exit 2):
#   1. Mutations are human-only: secret-add / secret-paste / secret-rm /
#      secret-load / secret-rotate, and granting (secret-grant NAME). The agent
#      may only READ via $(secret NAME), list names with secret-list, and narrow
#      grants with secret-grant --list / --revoke [--to JOB] / --sweep.
#   2. Inline secret-shaped strings in a command - force the $(secret NAME) form.
#
# COVERAGE - this is friction, not a wall:
#   - Catches the common idioms only. It does NOT catch a secret written to a
#     temp file then re-read, nor non-standard token shapes (generic DB
#     passwords, custom tokens). Pair it with the permissions.deny rules in
#     settings.snippet.json (hard wall) and secret-gate-write.sh (Edit/Write).
#
# Contract: exit 2 + {"decision":"block","reason":...} blocks and shows the reason
#           to both the model and the user. exit 0 allows. A gate that cannot run -
#           no jq, unreadable input, a crash - answers "ask" instead of allowing.
# Bypass:   BYPASS_SECRET_GATE=1
#
# shellcheck disable=SC2016  # single quotes are intentional: literal $(secret) / JSON
set -eu

[ "${BYPASS_SECRET_GATE:-0}" = "1" ] && exit 0

GATE_NAME=secret-gate GATE_WHAT=command
# Fail closed, without becoming a deny-all. Claude Code stops a tool call only on
# exit 2 or a JSON deny/ask; any other exit, and a plain exit 0, lets it through
# (https://code.claude.com/docs/en/hooks, "Other exit codes"). So a gate that cannot
# do its job must say so the one way that still stops the call - an "ask", which puts
# the decision in front of the user rather than allowing silently or blocking all calls.
ask() {
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"%s could not check this %s (%s), so it needs your approval."}}\n' "$GATE_NAME" "$GATE_WHAT" "$1"
  exit 0
}
# shellcheck disable=SC2329  # called by the EXIT trap below
on_exit() {
  local rc=$?
  trap - EXIT
  # 0 is an allow, 2 is a block; anything else is the gate breaking.
  [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ] || ask "it failed with exit $rc"
}
trap on_exit EXIT

# grep exits 1 on no match and 2 on an error. An error must not read as "no match",
# which would allow the call, so anything above 1 becomes an ask.
matches() {
  local text="$1" rc=0
  shift
  printf '%s\n' "$text" | grep -q "$@" 2>/dev/null || rc=$?
  [ "$rc" -le 1 ] || ask "grep failed with exit $rc"
  return "$rc"
}

command -v jq >/dev/null 2>&1 || ask "jq is not on PATH - brew install jq"
input="$(cat)"
printf '%s' "$input" | jq -e 'type == "object"' >/dev/null 2>&1 || ask "its input is not a JSON object"
cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty')"
[ -z "$cmd" ] && exit 0

# Quotes and backslashes are gone before bash runs a word (se''cret-x, "secret"-x, secret\-x all
# run the same program), and a backslash-newline joins two lines into one word, so step 1 matches
# a copy with the joins made and quotes and backslashes removed. $'...' is decoded first, since
# its escapes spell any name ($'secret-gr\x61nt'). $ starts a word too.
cmd_raw="$cmd"
cmd="$(printf '%s' "$cmd" | perl -0pe '
  BEGIN { sub ansi { my $s = shift;
    $s =~ s/\\(x[0-9A-Fa-f]{1,2}|u[0-9A-Fa-f]{1,4}|U[0-9A-Fa-f]{1,8}|[0-7]{1,3}|c.|.)/
      my $e = $1; $e =~ m{^[xuU]} ? chr(hex(substr($e, 1))) : $e =~ m{^[0-7]} ? chr(oct($e) & 255)
      : $e =~ m{^c(.)} ? chr(ord(uc $1) ^ 64) : $e eq "n" ? "\n" : $e eq "t" ? "\t" : $e/ge;
    $s =~ s/\0.*//s; return $s } }
  s/\$\x27((?:[^\x27\\]|\\.)*)\x27/ansi($1)/ge; s/\\\n//g; s/[\x27"\\]//g')"
# A chain runs a second command: ; & | ` < > $( and zsh's =( process substitution.
chain='[;&|`<>]|\$\(|=\('


# 1. Block secret mutations and the cache-duration control - storing, removing,
#    upgrading, and changing the autolock window are the human's job. Letting an
#    agent extend the cache (secret-config) widens its own future blast radius.
#    A bare name matches anywhere it starts a word. A path to one (.../bin/secret-rm)
#    matches anywhere too, so env, sudo, bash, xargs or VAR=1 in front cannot hide it -
#    unless the whole command is one read-only verb on one line with nothing chained,
#    so reading a command's source by path still works.
names='secret-(add-file|add|paste|rm|rename|load|rotate|upgrade|config)'
# A trailing backslash continues the command on the next line, so it ends a name too.
end='([[:space:];&|<>)`"'"'"'\\]|$)'
# = starts a word too: git -c core.pager=NAME and rg --pre=NAME run NAME.
bare='(^|[;&|<>[:space:](`"'"'"'\\=$])'"$names$end"
# Only verbs that never run a program named in their arguments - git (-c core.pager),
#    rg (--pre), less and bat (pagers) can, so they are not readers.
readers='^[[:space:]]*(cat|head|tail|grep|ls|wc|file|stat|diff|shellcheck)([[:space:]]|$)'
human_only=0
# macOS file names are case-insensitive, so SECRET-RM runs the same tool.
if matches "$cmd" -iE -e "$bare"; then
  human_only=1
elif matches "$cmd" -iE "/$names$end"; then
  # grep reads line by line, so a newline is a chain too.
  if [[ "$cmd" == *$'\n'* ]] || ! matches "$cmd" -E "$readers" || matches "$cmd" -E "$chain"; then
    human_only=1
  fi
fi
# secret-grant copies values out of the main keychain, so granting is human-only too - but its
# --list, --revoke and --sweep only narrow what is granted, and stay open to one plain call.
# A secret- name built by the shell - a brace, glob, comma, $ or backtick inside or right after it
# (secret-{grant,x}, secret-gr${a}ant, secret-$(echo grant), {secret-grant,}, secret-grant${IFS})
# - is a name no pattern here sees, so it is human-only unless one plain reader reads it.
# The same for a human-only suffix finished onto a prefix the shell builds ("$s"-grant,
# se${X:-}cret-grant, $(echo secret)-rm). A prefix can still be built with no trace in the text
# (an alias, a script file, eval of an encoded string): this gate is a guardrail for an agent that
# follows its instructions, not a boundary - while the main keychain is unlocked, `security` reads it.
# Both halves only count when "cret" appears outside the plain words secret and secrets (kubectl get secret x,
# $(secret NAME)), inside a hyphenated word (get-secret-value, --secret-id), in an underscore identifier (DB_SECRET) and in aws secretsmanager, so $APP-config or a JSON "secret-id" key in an unrelated
# command does not block, while s=secret; "$s"-grant and $(echo secret)-rm still do.
cret_seen="$(printf '%s' "$cmd" | perl -pe 's/(?<![A-Za-z0-9_=-])secrets?(?=\s|$)//gi; s/secretsmanager//gi; s/[A-Za-z0-9]*_secrets?(?:_[A-Za-z0-9_]*)?(?![A-Za-z0-9_-])//gi; s/(?<![A-Za-z0-9_-])secrets?_[A-Za-z0-9_]+(?![A-Za-z0-9_-])//gi; s/[A-Za-z0-9_]*-secret[A-Za-z0-9_-]*//gi')"
built='[$})`][A-Za-z0-9_]*(secret-|-(grant|add-file|add|paste|rm|rename|load|rotate|upgrade|config)([^A-Za-z0-9_-]|$))|[{,]secret-(grant|add-file|add|paste|rm|rename|load|rotate|upgrade|config)'
# A built suffix naming a command that grants, deletes or replaces a secret blocks with no "cret" in
# sight (X=secr; ${X}et-grant): those suffixes are rare in ordinary names, unlike -config or -add.
strong='[$})`][A-Za-z0-9_]*-(grant|add-file|paste|rm|rename|rotate|upgrade)([^A-Za-z0-9_-]|$)'
if [ "$human_only" -eq 0 ] && { matches "$cmd" -iE '(^|[^A-Za-z0-9_.-])secret-[A-Za-z-]*[][{}*?$`,]' || matches "$cmd" -iE "$strong" || { matches "$cret_seen" -iE 'cret' && matches "$cmd" -iE "$built"; }; } \
  && { [[ "$cmd" == *$'\n'* ]] || ! matches "$cmd" -E "$readers" || matches "$cmd" -E "$chain"; }; then
  echo '{"decision":"block","reason":"A secret- command name here is built by the shell (a brace, glob, comma, $ or backtick in or next to it), so the gate cannot tell which program runs; it is treated as human-only. Quotes are read through, so this also fires on prose inside a quoted argument (a commit message, a find -name pattern): rephrase it, or ask the user to run the command."}'
  exit 2
fi
if [ "$human_only" -eq 0 ] && matches "$cmd" -iE -e '(^|[;&|<>[:space:](`"'"'"'\\=/$])secret-grant'"$end"; then
  if [[ "$cmd" == *$'\n'* ]] || matches "$cmd" -E "$chain" \
    || ! { matches "$cmd" -E '^[[:space:]]*([^[:space:];&|]*/)?secret-grant[[:space:]]+--(list|sweep|revoke)([[:space:]]|$)' || matches "$cmd" -E "$readers"; }; then
    echo '{"decision":"block","reason":"secret-grant is human-only: granting copies a secret out of the main keychain for unattended jobs. The agent may run secret-grant --list, --revoke or --sweep, which only narrow what is granted. Ask the user to run the grant. Quotes are read through, so this also fires on prose inside a quoted argument (a commit message, a PR body): rephrase it rather than ask for a grant."}'
    exit 2
  fi
fi
if [ "$human_only" -eq 1 ]; then
  echo '{"decision":"block","reason":"secret-add / secret-paste / secret-rm / secret-rename / secret-load / secret-rotate / secret-upgrade / secret-config are human-only. The agent may only read secrets via $(secret NAME) or list names with secret-list. secret-config (cache duration) is human-only because longer caches widen the agent blast radius. Ask the user to make the change."}'
  exit 2
fi

cmd="$cmd_raw"

# 2. Strip $(secret NAME) substitutions before the pattern scan. Replace each
#    with a single space - a non-credential character that also breaks any
#    [^space/@]+ capture (so `postgres://u:$(secret PASS)@host` doesn't read
#    as a URI-with-password shape after sanitization). The surrounding command
#    is still scanned, so a real inline credential elsewhere (e.g.
#    `curl -u admin:realpass https://$(secret HOST)/x`) still blocks.
sanitized="$(echo "$cmd" | sed -E 's/\$\(secret [^)]+\)/ /g')"

# 3. Block inline secret-shaped strings - force the resolver instead.
#    Coverage: vendor API keys (Stripe, GitHub, npm, HF, Slack, Notion, SendGrid,
#    Anthropic, OpenAI, AWS, GCP), JWTs, connection URIs with embedded passwords,
#    and curl basic-auth -u/--user flags. Update this block when adding a new
#    vendor; keep each shape on its own line for readability.
patterns='sk-ant-[A-Za-z0-9_-]{40,}'
patterns="$patterns|sk-proj-[A-Za-z0-9_-]{40,}"
patterns="$patterns|sk-[A-Za-z0-9_-]{40,}"
patterns="$patterns|sk_(live|test)_[A-Za-z0-9]{20,}"
patterns="$patterns|rk_live_[A-Za-z0-9]{20,}"
patterns="$patterns|ghp_[A-Za-z0-9]{30,}"
patterns="$patterns|gho_[A-Za-z0-9]{30,}"
patterns="$patterns|github_pat_[A-Za-z0-9_]{60,}"
patterns="$patterns|npm_[A-Za-z0-9]{30,}"
patterns="$patterns|hf_[A-Za-z0-9]{30,}"
patterns="$patterns|xox[baprs]-[A-Za-z0-9-]{20,}"
patterns="$patterns|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}"
patterns="$patterns|AIza[A-Za-z0-9_-]{30,}"
patterns="$patterns|ntn_[A-Za-z0-9]{40,}"
patterns="$patterns|SG\.[A-Za-z0-9_.-]{60,}"
patterns="$patterns|eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_.+/=-]{10,}"
patterns="$patterns|(postgres|postgresql|mysql|mongodb|redis|amqp|amqps)://[^[:space:]/@]+:[^[:space:]/@]+@"
patterns="$patterns|https?://[A-Za-z0-9._~%+-]+:[A-Za-z0-9._~%!()*+,;=-]{6,}@"
patterns="$patterns|(^|[[:space:]])-u[[:space:]]+[^[:space:]]+:[^[:space:]]"
patterns="$patterns|(^|[[:space:]])--user[[:space:]]+[^[:space:]]+:[^[:space:]]"

if matches "$sanitized" -E "$patterns"; then
  echo '{"decision":"block","reason":"Inline secret detected. Use $(secret NAME) instead, e.g. curl -H \"Authorization: Bearer $(secret YOUR_KEY)\" ... . Run secret-list for available names."}'
  exit 2
fi

exit 0
