# tsukumogami workspace config

Declarative workspace configuration for the tsukumogami org, managed by
[niwa](https://github.com/tsukumogami/niwa).

## Prerequisites

niwa clones over SSH: the config repo at `niwa init`, and every repo at
`niwa create` through the SSH URL GitHub lists for it. You need a GitHub SSH
key and `github.com` in `~/.ssh/known_hosts`. `gh auth login --git-protocol ssh`
can generate a key and upload it for you; then run `ssh -T git@github.com` once
to accept the host key.

Everything else but Claude Code installs with [tsuku](https://tsuku.dev):

```bash
tsuku install git gh jq
tsuku install tsukumogami/niwa tsukumogami/koto tsukumogami/shirabe
```

The `tsukumogami/` recipes live in each tool's own repo, and tsuku asks you to
approve each of those sources the first time. Here's why each tool is on the
list:

- **niwa** 0.45.0 or newer, which some settings in `workspace.toml` need.
- **koto**. niwa asks it before removing an instance or worktree
  (`[session.before_remove]`). Without koto, niwa keeps everything.
- **shirabe**. The compaction hooks here run it from
  `~/.tsuku/tools/current/shirabe`, and the shirabe plugin's hook blocks
  `git push`, `gh pr create` and `gh pr edit` until it's installed.
- **jq**. The pre-tool-use and stop hooks under `.niwa/hooks/` parse their
  input with it.
- **Claude Code**. Install it with Anthropic's own installer; tsuku's `claude`
  recipe doesn't support macOS yet.

## Setup

Log in with `gh` first. When `GH_TOKEN` isn't set, niwa calls the GitHub API
with the token `gh auth token` prints.

```bash
niwa init tsukumogami --from tsukumogami/dot-niwa
cd tsukumogami
niwa create
```

`niwa init` creates `./tsukumogami/`. If niwa's shell wrapper is loaded, init
has already moved you into it, so skip the `cd`.

You don't need a vault client or any secret to set up. Cloning does need the
GitHub SSH key above.

## Secrets

This workspace declares a handful of optional secrets. **None of them is
required.** Every repo clones, builds and tests without any of them set, and
`niwa create` succeeds on a host with no secret manager installed.

If a declared key has no value, niwa reports it once, leaves it out of the
generated environment files, and carries on. Each key's description in
`.niwa/workspace.toml` says what it buys and what happens without it.

The one worth setting is `GH_TOKEN`. Unauthenticated GitHub API calls are capped
at 60 requests an hour, which is usually enough to clone this org but will
rate-limit a busy session:

```bash
export GH_TOKEN=$(gh auth token)
```

Maintainers get the rest through their own arrangements; nothing about that is
needed to contribute.

## Structure

```
.niwa/workspace.toml Workspace declaration
claude/              CLAUDE.md content hierarchy
hooks/               Claude Code hook scripts (auto-discovered)
env/                 Environment files (auto-discovered)
extensions/          Shirabe extension files (distributed via [files])
```

Hook tests live outside `.niwa/`, because niwa installs every `.sh` under
`hooks/<event>/` as a hook. The gate hook is a shim over `niwa gate hook`;
run its case table, which uses a stub niwa, with
`bash tests/gate-online.test.sh`, and the table of the gate it falls back to
with `bash tests/gate-online-pre-shim.test.sh`; CI runs both on Linux and
macOS.
`bash tests/session-config.test.sh` checks the `[session]` tables: it compares
the on-reap and before-remove commands, shell text inside TOML, with the
expected text byte for byte, then runs them against stubs.
`bash tests/over.test.sh` runs the scripts in `.niwa/answers/` that decide
whether a finished session may be removed, against stubs in a scratch home.
[docs/finished-sessions.md](docs/finished-sessions.md) describes what they do
and how to switch them on.
`bash tests/config-load.test.sh [path-to-niwa]` asks niwa itself to load
`.niwa/workspace.toml`, since `niwa dispatch` reads the file from main at every
launch and a file niwa refuses stops every dispatch even when it is valid TOML.
CI runs it against the latest niwa release, which
`.github/scripts/download-latest-niwa.sh` resolves at job time and checks
against that release's `checksums.txt`.

### Repo-level context

A repo receives context when this config declares it: a `[content.repos.*]`
entry in `.niwa/workspace.toml`, or — with no entry — a file at
`claude/repos/<repo>.md`, which niwa discovers on its own. An entry may draw its
text from here, from a private overlay, or from both, and only an entry can
declare subdirectory content.

Either way it arrives in the instance as that repo's `CLAUDE.local.md`. Edit the
source here; the generated file is rewritten on every `niwa apply`.

## Updating

After modifying workspace.toml or any config files:

```bash
niwa apply
```
