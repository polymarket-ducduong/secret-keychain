# secret-keychain

**Encrypted, name-addressable secrets for your terminal - backed by the macOS Keychain, in ~80 lines of auditable bash.**

Stop pasting API keys into `.env` files and `export` lines. Store a secret once, under a
name, then drop it into any command - the value is read from the encrypted Keychain at call
time and handed straight to the process. It never lands in your shell history, your
environment, or a file on disk.

```sh
# store it once (hidden prompt)
secret-add GITHUB_TOKEN

# use it anywhere - only the *name* is ever typed
curl -H "Authorization: Bearer $(secret GITHUB_TOKEN)" https://api.github.com/user
```

No account, no server, no daemon, no cost. Just the Keychain you already have, made ergonomic.

<p align="center">
  <img src="demo/secret-keychain.gif" alt="Storing a secret, listing names, using it inline in a curl call, and confirming the value never persists in the environment" width="100%">
</p>

> Recorded with [VHS](https://github.com/charmbracelet/vhs) from [`demo/demo.tape`](demo/demo.tape) - regenerate with `vhs demo/demo.tape`. The demo runs against a throwaway keychain that is created and deleted by the recording; your real keychain is never touched.

**AI-agent safe by design.** An agent can *use* your secrets but never store, leak, or even see them:

<p align="center">
  <img src="demo/secret-keychain-agent.gif" alt="An AI agent reads a secret via $(secret NAME) without the value entering its transcript, then is blocked by the PreToolUse gate when it tries to store a secret or paste a raw token inline" width="100%">
</p>

> Illustrative Claude Code session - the transcript chrome is staged, but the secret resolution and both guardrail blocks are the real shipped [`secret-gate.sh`](agent/claude/hooks/secret-gate.sh) hook. More in [Use it from an AI coding agent](#use-it-from-an-ai-coding-agent); regenerate with `vhs demo/agent-demo.tape`.

---

## 60-second start

```sh
curl -fsSL https://raw.githubusercontent.com/c0x12c/secret-keychain/master/install.sh | bash
secret-init         # creates the keychain + autolock (asks for a keychain password, once)
```

The installer clones into `~/.secret-keychain` (the latest released tag), then symlinks the `secret-*` commands into `~/.local/bin`.

Bleeding edge instead of the latest release:
```sh
curl -fsSL https://raw.githubusercontent.com/c0x12c/secret-keychain/master/install.sh | bash -s -- --track master
```

Prefer to clone yourself? `git clone` the repo and run `./install.sh` from inside it - same result, any clone location works.

Make sure your install dir (`~/.local/bin`) is on `PATH`. Done - you're ready to store secrets.
To upgrade later, run `secret-upgrade` for the newest release or `secret-upgrade --track master` to keep following `master`; use `secret --version` to see what you're on. Release notes for each tag live at <https://github.com/c0x12c/secret-keychain/releases>.

---

## The whole tool in one table

| You want to… | Run this |
|---|---|
| Store a secret (hidden prompt) | `secret-add NAME` |
| Store a file, optionally base64-encoded | `secret-add-file [--base64] [--delete-source] NAME FILE` |
| Store a secret from the clipboard (safest) | copy the value, then `secret-paste NAME` |
| Update / rotate a secret | `secret-rotate NAME` |
| Print a secret | `secret NAME` |
| Use a secret in a command | `... $(secret NAME) ...` |
| List the names you've stored | `secret-list` |
| Bulk-load secrets from a file | `secret-load path/to/.env` |
| View the audit log | `secret-audit` |
| Delete a secret | `secret-rm NAME` |
| Rename a secret (keeps the value) | `secret-rename OLD NEW` |
| Set up the keychain (first run) | `secret-init` |
| Change the autolock duration | `secret-config <duration>` |
| Show the current autolock duration | `secret-config --show` |
| Let one scheduled job read named secrets while the keychain is locked | `secret-grant NAME --to JOB --for 24h` |
| See, revoke or clean up those grants | `secret-grant --list`, `--revoke NAME [--to JOB]`, `--sweep` |
| Upgrade to the latest version | `secret-upgrade` |

That's the entire surface. Everything below is just recipes for the middle column.

---

## How do I…?

### …store a secret?

**Typed in (hidden):**
```sh
secret-add STRIPE_PROD          # prompts; your typing is not echoed
```

**From the clipboard** - preferred for high-value keys, because the value never appears as a
command-line argument:
```sh
# copy the secret to your clipboard first (Cmd-C), then:
secret-paste STRIPE_PROD        # stores it and clears your clipboard
```

**Rotate / replace** an existing one - archives the old value, then prompts for the new one:
```sh
secret-rotate STRIPE_PROD
```

**Bulk-load** several secrets from a file:
```sh
secret-load .env.production
```

**From a private key file**, verifying storage before deleting the download:
```sh
secret-add-file --base64 --delete-source shared/example-app-key ~/Downloads/app.private-key.pem
```
Like `secret-add`, it stores the value through `security -w`, so the value is briefly visible in `ps` while it runs. Base64 does not hide it.

### …use a secret in a command?

**In a `curl` header:**
```sh
curl -H "Authorization: Bearer $(secret STRIPE_PROD)" https://api.stripe.com/v1/charges
```

**As an env var for a single command only** (not exported, not inherited afterward):
```sh
DATABASE_URL="$(secret DATABASE_URL)" ./migrate.sh
```

**Exported for the current shell session:**
```sh
export OPENAI_API_KEY="$(secret OPENAI_API_KEY)"
```

**Piped into a tool that reads from stdin:**
```sh
secret GH_TOKEN | gh auth login --with-token
```

**Inside your own script:**
```sh
token="$(secret GH_TOKEN)"
```

### …see what I've stored?

```sh
secret-list                     # prints names only - never values
```

### …check whether a secret exists?

```sh
secret GH_TOKEN >/dev/null 2>&1 && echo "have it" || echo "missing"
```

### …delete a secret?

```sh
secret-rm GH_TOKEN
```

### …inspect the audit log?

```sh
secret-audit            # last 50 audit entries
secret-audit --all      # full log
secret-audit --blocks   # only BLOCKED_INLINE entries
```

### …change how long the keychain stays unlocked between prompts?

Use `secret-config` to set the autolock timeout without re-running `secret-init`:

```sh
secret-config 10m            # 10 minutes - fewer password prompts during a session
secret-config --show         # print the current timeout
secret-config 1h --force     # >15m requires --force (logged with a reason)
```

Default cap is **15 minutes**. `--force` allows up to **4 hours** and writes one
line to `~/.claude/state/secret-config.log` (timestamp, user, previous → new,
reason - provide it via `SECRET_FORCE_REASON=...` or the interactive prompt).
Above 4 hours is always rejected; `0` is rejected by design.

Longer caches reduce password prompts but widen the window in which a
prompt-injection or a compromised tool output can fetch secrets without
re-prompting. The cap is a security knob, not a UX knob.

Every `secret <NAME>` fetch is also appended to
`~/.claude/state/secret-fetch.log` (name, parent PID, parent command - **never
the value**). The append is best-effort; a failed log write never breaks the
fetch.

### …let a scheduled job read a secret while the keychain is locked?

A locked keychain answers a read with an unlock dialog, and a scheduled job waits on it until someone clicks. Grant that one job the names it needs instead. A grant names the [dagu](https://github.com/dagu-org/dagu) job it is for; there is no grant for every job.

```sh
secret-grant LINEAR_API_KEY --to job-linear-sync --for 7d   # reads the main keychain (unlock it if asked)
secret-grant --list                                         # name, job and expiry, never values
secret-grant --revoke LINEAR_API_KEY --to job-linear-sync   # one job's grant; without --to, every job's
secret-grant --revoke --to job-linear-sync                  # every grant to one job; or --revoke --all
```

How it works:

- A grant copies each value into a second keychain, `relay.keychain`: one item per secret and job, with the job and expiry in the item comment. It holds nothing else.
- Only the named job gets it. `secret` serves a grant when `DAG_NAME` (which dagu sets for every step) names its job and a `dagu` process is among the reader's ancestors. Any other caller with no person to answer - another job, headless `claude -p`, a shell that only sets `DAG_NAME` - exits 75, and the refusal is logged with the caller and the reason. A hook or tool run by an interactive Claude Code session inherits its `CLAUDE_CODE_ENTRYPOINT`, so it counts as a person and gets the dialog. `--to` must be a DAG in `SECRET_GRANT_DAGS_DIR` (or `DAGU_DAGS_DIR`) when either is set.
- `relay.keychain` has a random password, kept in your login keychain and readable by `/usr/bin/security` without a dialog while you are logged in. Your main keychain's password is never stored anywhere.
- When the main keychain is locked, `secret NAME` serves the calling job's live grant from `relay.keychain`, unlocking it if needed, and logs `via=relay to=JOB` in the audit log. Without a grant it exits 75 at once instead of opening a dialog - unless a person may be there to answer: stdin or stderr is a terminal, or an interactive Claude Code session (any `CLAUDE_CODE_ENTRYPOINT` such as `cli` or `claude-desktop`; headless `claude -p` is `sdk-cli` and fails fast). `SECRET_PROMPT=1` always keeps the dialog, `SECRET_PROMPT=0` never shows it. A Claude Code session started detached, in tmux with nobody watching, still counts as a person: set `SECRET_PROMPT=0` in its environment. Reading the lock state needs `python3` with the Command Line Tools; without it `secret` reads as before.
- Every relay read deletes all expired grants first. A grant nobody reads again is removed only by `secret-grant --sweep`, so schedule it hourly from a scheduler running as you, such as a LaunchAgent or a dagu job (a system LaunchDaemon cannot read your login keychain, so its sweep would fail); until then the expired copy stays readable with `security`. Grants last at most 30 days (`SECRET_GRANT_MAX_HOURS`).
- A grant is a copy: after rotating a secret, grant it again. `secret-grant --reset` removes the relay keychain and its password item.
- Granting is human-only in the agent gate; `--list`, `--revoke` and `--sweep` only narrow what is granted, so an agent may run them.

- Each source keychain has its own relay: grants from `ai.keychain` live in `relay.keychain`, grants from `work.keychain` in `relay-work.keychain`, so a reader of one never gets the other's value. `SECRET_RELAY_KEYCHAIN` must name a keychain of its own whose file name starts with `relay`, because `--reset` deletes it.
- `secret-rm`, `secret-rename` and `secret-rotate` do not touch grants: a removed or rotated secret stays readable from the relay until its grant expires. Revoke it too (`secret-grant --revoke NAME`), and grant the new value after a rotation.

What it does not do: it is no wall against other programs running as you. The job check stops accidental cross-job reads, not a job that lies: any dagu step can set `DAG_NAME` to another job's name. The job check is a policy enforced by `secret`, not by macOS: any program running as you can open `relay.keychain` with `security`, just as it can read the main keychain while it is unlocked. What a grant limits is which secrets stay readable while you are away, to which job, and for how long.

### …upgrade to the latest version?

```sh
secret-upgrade                  # moves to the newest released tag + re-links the symlinks
secret-upgrade --track master   # keeps following master via git pull --ff-only
```

`secret-upgrade` runs against the clone the tool was installed from - the curl
installer puts that at `~/.secret-keychain`; a manual `git clone` uses wherever you
cloned. It follows the install symlink back to the repo either way. By default it
fetches tags and checks out the highest released `vX.Y.Z`; `--track master` keeps
you on the bleeding edge, and `--ref <tag|branch|sha>` pins an explicit ref.
Use `secret --version` to confirm the current tag or branch. It refuses on a dirty
working tree or when you're on a named non-`master` branch, to avoid moving WIP.
Tarball installs (no `.git/` directory) must re-clone manually. Release notes for
each tag are on the [GitHub Releases page](https://github.com/c0x12c/secret-keychain/releases).

### …use a separate keychain (e.g. work vs personal)?

Set `SECRET_KEYCHAIN` and run `secret-init` once for it. Every command then targets it:
```sh
export SECRET_KEYCHAIN=work.keychain   # put this in your shell rc to make it stick
secret-init
secret-add DEPLOY_KEY
```

---

## Configuration

| Variable | Default | Purpose |
|---|---|---|
| `SECRET_KEYCHAIN` | `ai.keychain` | Keychain name used by every command. |
| `SECRET_AUTOLOCK_SECONDS` | `300` | Initial autolock timeout applied by `secret-init`. After setup, change it with `secret-config <duration>`. |
| `SECRET_STATE_DIR` | `~/.claude/state` | Where `secret` writes the per-fetch audit log and `secret-config` writes the `--force` log. |
| `SECRET_FORCE_REASON` | _(unset)_ | Reason recorded by `secret-config <dur> --force`. If unset and stdin is a TTY, the script prompts; otherwise the log records `unspecified`. |
| `SECRET_NO_UPDATE_CHECK` | _(unset)_ | Set to `1` to disable the "new version available" notice. Also auto-skipped under `CI` and whenever stderr isn't a TTY. |
| `SECRET_UPDATE_INTERVAL` | `86400` | Minimum seconds between background version checks (default once/day). |
| `SECRET_PROMPT` | _(unset)_ | On a locked keychain: `1` always shows the unlock dialog, even to a job holding a grant; `0` never does. Unset, it shows only when stdin or stderr is a terminal or in an interactive Claude Code session. |
| `SECRET_GRANT_MAX_HOURS` | `720` | Longest `secret-grant --for` accepted. |
| `SECRET_GRANT_DAGS_DIR` | `$DAGU_DAGS_DIR` | dagu DAG directory. `secret-grant --to JOB` accepts JOB when `JOB.yaml` is there with no other `name:`, or when any DAG file there defines a DAG or sub-DAG named JOB (a check that the name exists; the grant is still served only to a reader whose `DAG_NAME` is JOB). It refuses JOB when no DAG matches, or when `JOB.yaml` names a different job. |
| `SECRET_RELAY_KEYCHAIN` | `relay.keychain` for `ai.keychain`, else `relay-<name>.keychain` (plus a checksum when the source is a path outside `~/Library/Keychains`) | Keychain that holds relay grants. Its file name must start with `relay`. |
| `SECRET_RELAY_PWSTORE` | `login.keychain-db` | Keychain that holds the relay keychain's password. |
| `NO_COLOR` | _(unset)_ | Honored by every command - disables ANSI color in status output. |

### Update notices

Low-frequency commands (`secret-list`, `secret-init`, `secret-add`) print a
one-line notice to stderr when a newer released tag exists, pointing you at
`secret-upgrade`. The check is throttled (once/day) and non-blocking: it refreshes
a cache in the background, so the notice appears on a later run and never delays
the command. Because the notice is written to stderr, piping stdout (e.g.
`secret-list | grep KEY`) stays clean. It never auto-upgrades and never runs on
the hot-path `secret` fetch. It is suppressed under `CI`, when stderr is not a
TTY, and with `SECRET_NO_UPDATE_CHECK=1`.

---

## Why it's safe

- **Encrypted at rest.** Secrets live in the macOS Keychain, not in plaintext files.
- **Out of your history when read.** `$(secret NAME)` resolves in the child process - the
  value never enters your shell history or environment. (`secret-add` still passes the value
  to `security` as `-w VALUE`, so it is briefly visible in `ps` during storage - prefer
  `secret-paste` for crown jewels.)
- **Isolated.** A dedicated keychain (`ai.keychain`) with its own password, separate from your
  login keychain, so a script that reads secrets can't silently reach everything you own.
- **Auto re-locks.** After the configured timeout of idle time, or on sleep. The next read
  prompts to unlock when a person may be there to answer: stdin or stderr is a terminal, an interactive
  Claude Code session, or `SECRET_PROMPT=1`. Any other read serves the calling dagu job's live
  `secret-grant` grant or exits 75 at once. Default is 5 minutes; `secret-config` adjusts it within a 15m
  cap (up to 4h with `--force`, logged with a reason).
- **Every fetch is audited.** `secret <NAME>` appends one line to
  `~/.claude/state/secret-fetch.log`: timestamp, name, parent PID, parent command. The value
  is never written. Useful for "what did the agent pull while the cache was open?" A read
  served from a relay grant adds a second line ending `via=relay to=JOB`, a refused one a line with `refused=relay caller=JOB why=REASON` (read this file directly: `secret-audit` shows the gate's audit log, not this one), and `secret-grant` writes
  timestamped `grant=`, `revoke=`, `expired=` and `relay-reset` lines.

### Known limits - read these

- **Universal Clipboard.** `secret-paste` clears the local clipboard via `pbcopy </dev/null`,
  but if Handoff / Universal Clipboard is enabled the value has already replicated to other
  Apple devices' clipboards. Disable Handoff for the run, or copy a throwaway string after.
- **`unset` is not zeroing.** `secret-add` clears `$value` from the shell's symbol table on
  exit, but does not zero the memory pages - the kernel handles that on process exit.
- **Single-user namespace.** Every command in this repo shares one keychain (default
  `ai.keychain`). Use `SECRET_KEYCHAIN=work.keychain` to split work/personal. Per-repo
  namespaces are not yet a built-in feature.

## Use it from an AI coding agent

Coding agents (Claude Code, etc.) can read secrets safely without ever seeing the value in
plaintext: they call `$(secret NAME)` inline and are blocked from storing or deleting secrets.
See the [agent demo above](#secret-keychain) for the read-safe / blocked-write flow in action.

See [`agent/AGENTS.md`](agent/AGENTS.md) for the rules. The Claude Code guardrails in
[`agent/claude/`](agent/claude/) ship as three layers:

- `permissions.deny` - hard wall against `secret-add` / `secret-paste` / `secret-rm` / `secret-rename` / `secret-load` / `secret-rotate`.
- `secret-gate.sh` - PreToolUse on `Bash`: blocks mutations and inline secret-shaped strings
  in commands (Stripe, GitHub, npm, JWT, AWS, GCP, Anthropic, OpenAI, connection URIs with
  embedded passwords, curl `-u user:secret`).
- `secret-gate-write.sh` - PreToolUse on `Edit | Write | MultiEdit`: same patterns, applied to
  file contents so an agent can't quietly land a secret in `.env` or source.

Both hooks fail closed: if `jq` isn't on `PATH`, the input can't be read, or the hook
itself fails, it answers `ask`, so the call waits for your approval instead of going
through unchecked. Claude Code lets a tool call proceed on any exit other than 2, so a
warning on stderr alone would not stop it.

## Tests

```sh
./test/run.sh        # shellcheck + hermetic bats (stubbed Keychain) + hook tests
```

Requires [`bats-core`](https://github.com/bats-core/bats-core) (`brew install bats-core`).

## Requirements

macOS only - uses the built-in `security`, `pbpaste`/`pbcopy`, and `stty`. No other dependencies.

## License

MIT - see [LICENSE](LICENSE).
