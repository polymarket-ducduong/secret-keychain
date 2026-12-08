# Changelog

All notable changes to `secret-keychain` adhere to [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- `secret-grant NAME... --to JOB --for <n>m|h|d` grants named secrets to one dagu job: each value is copied into `relay.keychain`, whose random password lives in the login keychain, with the job and an expiry. While the main keychain is locked, `secret` serves a live grant without a dialog, but only to a reader whose `DAG_NAME` is that job and that has a `dagu` ancestor; every other caller is refused and logged. `--to` is required. `JOB` is the DAG's `name:` field when it has one, else its file name. `--list`, `--revoke NAME [--to JOB]|--all`, `--revoke --to JOB` (every grant to one job), `--sweep` and `--reset` manage grants. Granting is human-only in `secret-gate.sh`; the narrowing calls stay open to the agent. Each source keychain gets its own relay (`relay.keychain` for `ai.keychain`, `relay-<name>.keychain` otherwise, with a checksum suffix for a path outside `~/Library/Keychains`; a relative path is resolved against the working directory first), and a relay may not be the source, login or password-store keychain. List, revoke and sweep touch only items that carry a grant's expiry; a sweep re-reads each expiry before deleting and exits non-zero when a delete fails. Granted names are letters, digits and `. _ - /`, so a namespaced name such as `shared/app-key` can be granted. A job running inside a dagu project (`DAGU_PROJECT` set) is never served, because same-named DAGs in two projects share `DAG_NAME`. Sourcing the relay library turns tracing off. The gate strips quotes and backslashes before matching, and blocks a brace, glob, `$` or backtick that builds a `secret-` command name.
- `lib/kcctl.py`: reads a keychain's lock state and unlocks or creates one through the Security framework, with the password on stdin rather than in argv.

### Changed
- `secret` no longer waits on an unlock dialog when no person is there. On a locked keychain with no relay grant it exits 75 at once with a hint, unless stdin or stderr is a terminal or the caller is an interactive Claude Code session or a hook it runs (any `CLAUDE_CODE_ENTRYPOINT` but `sdk-*`). Every refusal is logged with the caller and the reason. Reading the lock state needs `python3` with the Command Line Tools; without it the read is as before and can still open a dialog. `SECRET_PROMPT=1` always restores the dialog and `SECRET_PROMPT=0` never shows it.

### Fixed
- `secret-gate.sh` and `secret-gate-write.sh` no longer let a call through when they
  cannot run. Missing `jq`, an unreadable payload, or a crash part-way through used to
  end in exit 0 (or exit 1 under `set -e`), and Claude Code proceeds with the tool call
  on any exit but 2 - so the gate allowed silently. They now answer
  `permissionDecision: "ask"` with the reason, which still never blocks every call.
  `BYPASS_SECRET_GATE*` behave as before.
- Every command now reads and writes under the login name (`id -un`), not `$USER`. A process can inherit a different `USER` - a restored Claude session had it set to the account email - so `secret` missed items stored under the login name, and `secret-add`, `secret-add-file`, `secret-paste`, `secret-load`, `secret-rename`, `secret-rm` and `secret-rotate` wrote or deleted under whichever value `USER` held. One shell could then store a secret that another could not read.
  Upgrading: an item already stored under another account (usually the value `USER` held, such as the email) is still listed but no longer readable or removable through these commands. Name that account explicitly - a lookup by service alone can return the login-name copy when both exist. Confirm the old item with `security find-generic-password -a OLD_ACCOUNT -s NAME "${SECRET_KEYCHAIN:-ai.keychain}"`, store the value again from its original source with `secret-paste NAME` or `secret-add-file NAME FILE`, check that `secret NAME` now reads it, and only then run `security delete-generic-password -a OLD_ACCOUNT -s NAME "${SECRET_KEYCHAIN:-ai.keychain}"`. Never use your login name as OLD_ACCOUNT.
- Locked or unreadable keychains now report a read failure instead of a missing secret, and refuse writes that depend on a lookup.
- `secret-gate.sh` now blocks a path to a human-only command (`~/.local/bin/...`) wherever it appears, so `env`, `sudo`, `bash`, `xargs` or `VAR=1` in front no longer hide it. The one exception is a single read-only command on one line with nothing chained (`cat`, `diff`, `grep`, `shellcheck` and a few more), so reading the source by path still works. `git`, `rg`, `less` and `bat` are not exempt, because they can run a program named in their arguments. A leading backslash, a line continuation or redirect right after the name, `$( )`, backticks or quotes around it, and any letter case (`SECRET-RM`, which macOS runs as the same file) are caught too. If a scan's `grep` fails, both gates now answer `ask` instead of reading the error as no match. The gate stays friction, not a guarantee: a name assembled from pieces it cannot see, such as a value read from a file or the environment at run time, still passes. Quotes, braces and globs around a `secret-` name are covered by the Added entry above, and so is a `$` or backtick that builds one.

## [0.6.0] - 2026-11-19

### Added
- Human-only `secret-add-file [--base64] [--delete-source] NAME FILE` stores a file and verifies its SHA-256 readback.
  Previously, private keys needed manual base64 encoding into the clipboard before `secret-paste`, and downloads were easy to leave behind.
  Optional source deletion happens only after verification; values and digests are never printed.
  Raw mode takes a single printable line; use `--base64` for key files.

## [0.5.0] - 2026-08-12

### Added
- `secret-rename OLD NEW` - rename a secret while keeping its value. Previously
  this meant `secret-add` under the new name plus `secret-rm` of the old one:
  two prompts, the value re-typed or re-pasted, and a window where a typo in the
  new name loses the only copy. The value now moves in-process and never reaches
  stdout, a pipe, or shell history.
  - Ordering is add-then-delete: a failed add leaves the original intact, and a
    failed delete leaves a usable copy under both names (and says so) rather
    than destroying the only copy.
  - Refuses to overwrite an existing `NEW` without `-f`, since clobbering would
    destroy a value the caller never named.

### Security
- `secret-rename` is human-only, like every other mutation: it is blocked by
  `agent/claude/hooks/secret-gate.sh` and by `permissions.deny` in
  `settings.snippet.json`. Shipping the command without this would have left it
  as the only unguarded mutation, quietly widening what an agent can do to the
  keychain.

## [0.4.2] - 2026-08-10

### Changed
- CI only, no runtime change: bumped the pinned GitHub Actions -
  `actions/checkout` v4 to v7 and `softprops/action-gh-release` v2 to v3.

## [0.4.1] - 2026-08-10

### Changed
- CI: the "Changelog touched" gate no longer runs on Dependabot PRs. A
  dependency bump ships no user-visible behavior, and Dependabot can neither
  edit `CHANGELOG.md` nor add the `[skip changelog]` escape hatch to a body it
  doesn't author - so the gate blocked every dependency PR with no action its
  author could take.

## [0.4.0] - 2026-06-27

### Added
- Update notifier: low-frequency commands (`secret-list`, `secret-init`,
  `secret-add`) print a one-line "new version available" notice to stderr when a
  newer released tag exists. It is throttled (one network check per day,
  `SECRET_UPDATE_INTERVAL`), non-blocking (the `git ls-remote` check runs in the
  background and only writes a cache; the notice appears on the next run), and
  notify-only - it points you at `secret-upgrade` and never auto-upgrades. Opt
  out with `SECRET_NO_UPDATE_CHECK=1`; auto-skipped under `CI` and when stderr is
  not a TTY. The hot-path `secret` fetch is never touched.

## [0.3.0] - 2026-06-27

### Added
- Consistent `-h` / `--help` on every command, with usage and examples; `secret
  --help` also prints a command index for discoverability.
- Shared UI layer (`lib/ui.sh`): status lines are colorized when stderr is a TTY
  and `NO_COLOR` is unset, and stay plain when piped, redirected, or under test.
  Secret values are never routed through it (still stdout-only).
- `secret-rm [-f]` confirms before deleting when run interactively; pipes,
  automation, and agents proceed unprompted (`-f`/`--yes` skips the prompt).
- `secret-list` now prints an empty-state message and a count footer (on stderr,
  so `secret-list | grep` stays clean).

### Changed
- `secret-add` / `secret-paste` distinguish create (`stored:`) from overwrite
  (`updated:`), surfacing that an existing value is being replaced. `secret-add`
  also confirms an overwrite interactively (skippable with `-f`; piped input is
  never blocked).

## [0.2.1] - 2026-06-26

### Changed
- One-line `curl ... | bash` install. `install.sh` is now self-bootstrapping:
  piped via curl it clones into `~/.secret-keychain` (override with
  `SECRET_KEYCHAIN_HOME`) and re-execs itself there, passing args through.
  Running it from inside a clone works exactly as before.
- The symlink step now links every command in `bin/` instead of a hardcoded
  list, so `secret-rotate`, `secret-load`, and `secret-audit` are linked on
  install/upgrade.

### Added
- Animated terminal demo in the README (`demo/secret-keychain.gif`), rendered
  with [VHS](https://github.com/charmbracelet/vhs) from the committed
  `demo/demo.tape`. The recording runs the real tools against a throwaway
  keychain it creates and deletes, so it never touches a real keychain.
- Agent-safety demo in the README's AI-agent section
  (`demo/secret-keychain-agent.gif`, driven by `demo/agent-demo.sh`): a staged
  Claude Code session where the secret resolution and both PreToolUse guardrail
  blocks (human-only mutation, inline-token rejection) are the real shipped
  `secret-gate.sh` hook.

## [0.2.0] - 2026-06-05

### Added
- `install.sh` now checks out the highest released `vX.Y.Z` tag by default
  (detached HEAD), prints the resolved version, then symlinks. New flags
  `--ref <tag|branch|sha>` and `--track master` opt into a specific ref or the
  bleeding edge; `SKIP_CHECKOUT=1` does symlink-only.
- `secret-upgrade` defaults to tag mode (moves to the newest released tag);
  `--track master` / `SECRET_UPGRADE_TRACK=master` preserves `git pull --ff-only`,
  and `--ref` pins an explicit ref. Refuses on a named non-`master` branch to
  protect WIP (detached-HEAD and `master` are allowed).
- `secret --version` prints the current tag, or `master@<sha>` / `<branch>@<sha>`
  / `unknown` outside a tagged checkout, sourced from `git describe`.

### Changed
- Install and upgrade now consume released tags instead of riding `master` HEAD.

## [0.1.0] - 2026-06-05

### Added
- Initial release of the `secret-keychain` tool kit.
- Commands: `secret`, `secret-add`, `secret-paste`, `secret-list`, `secret-rm`,
  `secret-init`, `secret-upgrade`, `secret-config`.
- Agent kit under `agent/`: behavioral contract (`AGENTS.md`), Claude Code
  PreToolUse hooks for Bash + Edit/Write/MultiEdit, and a permissions snippet.
- Hermetic `bats` test suite with a file-backed `security(1)` stub plus an
  opt-in real-Keychain integration suite (`RUN_LIVE=1 test/run.sh`).
- CI: shellcheck + bats on macOS via `.github/workflows/validate.yml`.

[Unreleased]: https://github.com/c0x12c/secret-keychain/compare/v0.4.2...HEAD
[0.4.2]: https://github.com/c0x12c/secret-keychain/compare/v0.4.1...v0.4.2
[0.4.1]: https://github.com/c0x12c/secret-keychain/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/c0x12c/secret-keychain/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/c0x12c/secret-keychain/compare/v0.2.1...v0.3.0
[0.2.1]: https://github.com/c0x12c/secret-keychain/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/c0x12c/secret-keychain/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/c0x12c/secret-keychain/releases/tag/v0.1.0
