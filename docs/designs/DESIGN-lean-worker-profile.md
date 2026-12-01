---
schema: design/v1
status: Draft
problem: |
  A session dispatched on this workspace's default `worker` profile carries
  about 56K tokens of fixed launch context on its first call, before it reads
  its brief, out of a 280,000-token compaction window. Most of that is
  listings the worker never uses: tool schemas and their prompt paragraphs,
  bundled skills, account connectors and unused MCP tools. The `worker`
  profile sets only the compaction window, so none of the trim niwa already
  offers reaches it, and every worker pays the full cost again at each
  handover.
---

# DESIGN: Lean worker profile

## Status

Draft

## Context and Problem Statement

`niwa dispatch` launches a background Claude Code session in its own niwa
instance. This workspace makes `worker` its default dispatch profile
(`[session] default_dispatch_profile = "worker"` in `.niwa/workspace.toml`),
so every dispatch that names no `--profile` takes it. Today that profile sets
one key, `auto_compact_window = 280000`.

A throwaway worker launched on this profile, with a 1.4 KB brief and no skill
or subagent use, read 56,464 context tokens on its first API call, before any
tool ran. That is about a fifth of the window spent before the worker does
anything. Workers that then read a brief and a plan reached 85K to 90K at
read-in, which leaves roughly 130K of working room before the handover point
near 220K. Each handover pays the fixed launch cost again in the successor.

The harness doesn't break the first-call figure down by source. An inventory
of what the session saw at launch, with token counts estimated at bytes/4,
puts the largest itemized parts at:

| Source | Estimated tokens | Use seen in seven worker transcripts |
|--------|------------------|--------------------------------------|
| Skill listing, about 90 entries | 9,000 to 12,000 | 5 distinct skills, 5 calls |
| CLAUDE.md-style files | about 4,000 | always loaded |
| Agent-type list, 16 types | about 2,000 | 6 types used |
| Deferred MCP tool names and server instructions | about 3,000 | one MCP tool call |
| Built-in tool schemas, about 15 in full | not measurable from config | see below |

Across those transcripts workers called Bash, Edit, Write, Agent, SendMessage,
Read, ToolSearch, Skill, EnterWorktree, ListAgents, ReadNotifications,
TaskStop and Monitor. They never called Artifact, Workflow, AskUserQuestion,
SendFeedback, ReportFindings, any bundled skill, or any tool from the
account's connectors.

niwa already has a way to trim turn-0 context. A dispatch profile accepts
three trim keys beside the window (niwa's `docs/guides/dispatch-profiles.md`
and `docs/designs/DESIGN-coordinator-dispatch-profile.md`):

- `drop_tools` renders as `permissions.deny` in the launch `--settings`
  document. A rule naming a whole tool removes it from the model's tool list
  and its paragraph from the system prompt. ToolSearch and CronCreate can't be
  dropped.
- `drop_bundled_skills = true` renders as `disableBundledSkills`, leaving out
  the skills that ship with Claude Code.
- `drop_account_connectors = true` sets `ENABLE_CLAUDEAI_MCP_SERVERS=false`,
  leaving out the account's claude.ai connectors while the workspace's and
  plugins' MCP servers stay.

This workspace's `coordinator` profile uses all three, and niwa's design for
them measured a backgrounded session's turn 0 dropping from about 51.5K to
21.2K tokens under that trim, about 10K of it from denying Skill. A worker
can't take that profile as it stands: workers invoke skills mid-run through
the Skill tool, shirabe skills hand off hop to hop through it, and the
background-session prompt tells a worker to isolate itself with EnterWorktree.

The question this design answers is what a worker-shaped trim looks like with
the keys niwa already has, what each key would save a worker and cost it, and
whether any remaining cost is worth a new niwa key.

## Decision Drivers

- **Keep every tool and skill a worker uses.** Skill, EnterWorktree, Agent,
  SendMessage, ListAgents, ToolSearch, TaskStop and Monitor, the workspace's
  plugin skills and agent types, and the workspace MCP server stay reachable.
- **Existing keys first.** A trim that needs only `.niwa/workspace.toml` lands
  in this repo with no niwa release. A new niwa key has to show a saving that
  pays for its design, code, tests and release.
- **Every saving has a figure behind it.** Estimates are marked as estimates
  with their basis until a launch on the new profile measures them.
- **Unprofiled sessions don't change.** A session started by hand, and any
  dispatch that names another profile, launch as before.
- **Recorded launches stay resumable.** niwa refuses to resume or retask a
  worker whose recorded profile was removed or had its drops changed, so the
  change must not alter a profile that live workers were launched on.
- **The config test stays exact.** `tests/session-config.test.sh` pins the
  `[session]` shape byte for byte, and the change updates that pin rather
  than loosening it.

## Considered Options

### Decision 1: Which trim keys the worker profile carries

Resolved inline.

The three existing keys each remove something workers never use, but
`drop_tools` can also remove things they do, so the question is which tool
names go on the list. Workers made zero calls to Artifact, Workflow,
SendFeedback, ReportFindings, AskUserQuestion or ScheduleWakeup across seven
transcripts, and none to any bundled skill or account connector. They did call
Skill (5 calls) and EnterWorktree (5 calls).

Key assumptions:

- `disableBundledSkills` leaves plugin skills listed. niwa's docs imply this
  without stating it; the gating launch in Decision 4 confirms it.
- A deny rule naming `mcp__claude-in-chrome` removes all of that server's
  tools, and does nothing on a host where the server isn't present.
- No skill a worker runs unattended calls AskUserQuestion or ScheduleWakeup.
  A dispatched worker has no one at its prompt and routes questions to
  whoever launched it. No skill in the shirabe, koto or workspace plugins
  names ScheduleWakeup, and niwa's own launch check found its keep-alive arms
  with CronCreate, which a profile can't drop, not ScheduleWakeup.

#### Chosen: All three keys, with a worker-shaped drop list

```toml
auto_compact_window = 280000
drop_tools = ["Artifact", "Workflow", "SendFeedback", "ReportFindings",
              "AskUserQuestion", "ScheduleWakeup", "mcp__claude-in-chrome"]
drop_bundled_skills = true
drop_account_connectors = true
```

Decision 2 settles which profile table carries these keys. niwa measured its coordinator trim, which uses all three keys and also denies
Skill and EnterWorktree, at about 51.5K to 21.2K turn-0 tokens, about 10K of
that from Skill alone. The worker keeps Skill and EnterWorktree, so it can
take the rest of that trim. Estimated saving: 15K to 20K tokens off a first
call of 56,464, landing near 36K to 41K. This is an estimate based on niwa's
coordinator measurement minus the Skill share, and on the launch inventory:
bundled skills about 3K (a guess, not measurable from config), account
connectors about 2K to 3K, the browser server's tools about 500. One item has
a measured figure of its own: shirabe's `DESIGN-coordinate-entry-budget.md`
measured ScheduleWakeup at 1,734 turn-0 tokens. A launch on
the new profile replaces it with a measured figure (Implementation Approach).

#### Alternatives Considered

- **The two booleans only, no `drop_tools`.** Smaller and lower risk, but it
  leaves the largest prompt paragraphs in place, Artifact's and Workflow's
  among them, which is most of the non-Skill part of niwa's measured saving.
- **The `coordinator` trim as it stands, with Skill and EnterWorktree
  denied.** Saves about 10K more (niwa's measurement), but breaks workers:
  they invoke skills mid-run, shirabe skills hand off hop to hop through
  Skill, and only a leading slash command in the dispatch prompt survives a
  denied Skill.
- **A tool allowlist.** niwa rejected it in its profile design; it would
  hide every tool Claude Code adds until someone edits the list.
- **Denying user-level plugin MCP servers by name.** Those come from one
  person's own setup, not this workspace, and belong in that person's
  config.

### Decision 2: How the trim reaches workers

Resolved inline.

Every `niwa dispatch` that names no `--profile` takes the workspace's
`default_dispatch_profile`, today `worker`, and most dispatches name none.
niwa checks a resumed or retasked worker's recorded settings against the
current config, and refuses when the recorded profile was removed or its
drops changed (niwa's `docs/guides/dispatch-profiles.md`). So editing
`worker` itself would leave every worker launched before the change unable to
resume or take a retask until it was dispatched afresh.

This question was first settled as an in-place change to `worker`. The
security review in Phase 5 found the resume refusal above, and the question
was resolved again with it as a constraint.

Key assumptions:

- A gating launch can run from a temporary profile outside this repo, so the
  repo never carries a trial profile.
- Few dispatches name `--profile worker` explicitly, and those can move to
  the new profile on their own.

#### Chosen: A new `worker-lean` profile, made the default in the same change

The trim goes into a new `[session.dispatch_profiles.worker-lean]` table, and
`default_dispatch_profile` changes from `worker` to `worker-lean` in the same
change. Every dispatch that names no profile gets the trim from then on, and
`worker` stays declared and unchanged, so every recorded launch on it still
resumes and takes retasks. This is the pattern the workspace already uses
for its coordinator: `coordinator` carries the trim, and `coordinator-window`
stays declared because recorded launches name it.

Before the change merges, a launch from a temporary profile with the same
keys measures the first-call figure and checks that a worker keeps what it
needs (Decision 4).

#### Alternatives Considered

- **Change `worker` in place.** Reaches the same dispatches with no new
  profile, but niwa refuses to resume or retask every in-flight worker whose
  record names `worker` until it's dispatched afresh.
- **A new profile that dispatches opt into with `--profile`, default
  unchanged.** Keeps old records working but misses every dispatch that names
  no profile, which is most of them.
- **A new profile now and a default flip later.** Two changes for nothing the
  single change doesn't already give.

### Decision 3: Whether a new niwa profile key is worth it now

Resolved inline.

Three costs sit outside the existing keys' reach: the plugin skill listing
(9K to 12K, estimated), the agent-type list (about 2K, estimated) and the
workspace MCP server's tool names (about 1.7K with instructions, estimated).
Most of each is something workers use: they call plugin skills and chain
through them, spawn six of the sixteen agent types, and run a skill that
reads through the workspace MCP server.

#### Chosen: No new key now, with a condition to reopen

Each candidate key would need a niwa design, code, tests and a release, and
the part it could remove without breaking a worker is small:

| Candidate niwa key | Safe saving (estimate) | Why it stops there |
|--------------------|------------------------|--------------------|
| Per-profile plugin disable | about 1.1K | Only one workspace plugin has skills workers never call |
| Per-skill hide list | up to about 7K | Must name each unit's skills; changes with every plugin release |
| Agent-type deny list | about 1K | Ten unused types; niwa refuses scoped deny rules by design |
| Per-profile MCP server selection | none | The workspace's one server is needed |

That's 1K to 2K of dependable saving against 15K to 20K (estimated) from
config alone. Reopen this if a measured launch on the trimmed profile still
shows plugin listings above about 10K of a first call under 40K, or if a
plugin whose skills workers never call grows past a few thousand tokens.

#### Alternatives Considered

- **A per-profile plugin disable key now.** Reaches about 1.1K (estimated)
  safely; not worth a niwa release on its own.
- **A per-skill hide list now.** niwa's profile design already rejected
  per-skill overrides because the list churns with plugin releases, and a
  static list breaks the unit that needs a hidden skill.
- **An agent-type deny list now.** About 1K (estimated), and it would need
  niwa to accept scoped deny rules, which its grammar refuses on purpose.

### Decision 4: What the gating launch has to show

Resolved inline, from the implicit-decision review of the Implementation
Approach.

The gating launch could pass on capability checks alone, or also require the
measured saving to clear a threshold.

#### Chosen: Capability checks pass the gate; the figure is recorded, not thresholded

The launch passes when a worker on the trimmed profile can still load a skill
mid-run and has EnterWorktree, Agent, SendMessage and ListAgents, and when the
dropped items are actually gone while plugin skills stay listed. The
first-call figure it measures replaces this design's estimates. The trim only
removes things workers never call, so a smaller saving than estimated is
still a saving and no reason to hold the change.

#### Alternatives Considered

- **Require the measured saving to reach 15K.** Holds back a change that
  costs workers nothing over a number that is itself an estimate, and gives
  no reason to drop any one key.

## Decision Outcome

A new `worker-lean` profile in `.niwa/workspace.toml` takes the same three
trim keys the `coordinator` profile already uses, with a drop list shaped for
workers: it removes six built-in tools no worker calls plus the browser MCP
server, and keeps Skill and EnterWorktree, which workers do call. The same
change makes `worker-lean` the default dispatch profile, so every unprofiled
dispatch gets the trim, and leaves `worker` declared and unchanged, so
workers already launched on it still resume and take retasks. It merges only
after a launch from a temporary profile with the same keys measures the
first call and shows the tools workers need still work. No niwa change is needed. The
costs the existing keys can't reach are mostly things workers use, and the
part a new key could safely remove is about 1K to 2K (estimated), so those
keys wait for a measured launch that shows they'd matter.

Estimated result: a first call of about 36K to 41K tokens, down from 56,464,
which returns 15K to 20K of the 280,000 window to every worker and to every
successor after a handover. The figure is an estimate until the gating
launch measures it.

## Solution Architecture

### Overview

The change is config only. `.niwa/workspace.toml` gains a
`[session.dispatch_profiles.worker-lean]` table with the window and the three
trim keys, and `default_dispatch_profile` names it. niwa already renders the
keys into the launch `--settings` document of every dispatch that takes the
profile, so no niwa code changes and no niwa release is needed. The existing
`niwa` floor for profiles (0.45.0) already covers all four keys.

### Components

- **`.niwa/workspace.toml`, `[session]`.** `default_dispatch_profile` changes
  from `"worker"` to `"worker-lean"`, and the comment above it says so.
- **`.niwa/workspace.toml`, `[session.dispatch_profiles.worker-lean]`.** A new
  table:

  ```toml
  [session.dispatch_profiles.worker-lean]
  auto_compact_window = 280000
  drop_tools = ["Artifact", "Workflow", "SendFeedback", "ReportFindings",
                "AskUserQuestion", "ScheduleWakeup", "mcp__claude-in-chrome"]
  drop_bundled_skills = true
  drop_account_connectors = true
  ```

  Its comment says what the trim drops, that it keeps Skill and EnterWorktree
  because workers call them, how it differs from the `coordinator` trim, and
  that changing its drops later refuses the resume of workers launched on it,
  so a later change goes into a new profile the same way this one does.
- **`.niwa/workspace.toml`, `[session.dispatch_profiles.worker]`.** The table
  is unchanged. Its comment is rewritten to say it stays declared because
  recorded launches name it, as the `coordinator-window` comment does.
- **`tests/session-config.test.sh`.** The `want` literal (line 108) pins the
  whole `[session]` shape as sorted-key JSON. It changes in two places:
  `"default_dispatch_profile": "worker-lean"`, and a new `"worker-lean"` entry
  in `dispatch_profiles`, `{"auto_compact_window": 280000,
  "drop_account_connectors": true, "drop_bundled_skills": true,
  "drop_tools": [...]}`, with the list in the order the TOML declares it. The
  `worker` entry stays as it is. The test stays an exact match.
- **niwa, unchanged.** `drop_tools` becomes `permissions.deny`,
  `drop_bundled_skills` becomes `disableBundledSkills`, and
  `drop_account_connectors` becomes `ENABLE_CLAUDEAI_MCP_SERVERS=false` in the
  settings document's `env` and the worker's environment.

### Key Interfaces

- **The worker's launch settings document.** After the change, an
  unprofiled dispatch's `--settings` document carries `permissions.deny` with the seven names above,
  `disableBundledSkills: true`, and `ENABLE_CLAUDEAI_MCP_SERVERS=false` beside
  `CLAUDE_CODE_AUTO_COMPACT_WINDOW=280000` in `env`. Everything else in it
  (`enabledMcpjsonServers`, remote control, message acceptance, hooks) is
  unchanged.
- **niwa's load and dispatch checks.** Every name on the list matches niwa's
  tool-name grammar, none is ToolSearch or CronCreate, and the profile both
  sets and drops, so niwa loads it and dispatches with it.
- **Resume and retask.** niwa checks a recorded launch's settings against the
  current config and refuses when its profile was removed or its drops
  changed. A worker launched on `worker` before the change still matches
  `worker`, which is unchanged, so it resumes and takes retasks as before. A
  worker launched on `worker-lean` resumes on `worker-lean`.

### Data Flow

`niwa dispatch` with no `--profile` resolves `worker-lean` from
`default_dispatch_profile`, builds the settings document with the profile's
entries, and launches Claude Code with it. Claude Code removes the denied
tools and their prompt paragraphs, skips its bundled skills and the account's
connectors, and starts the session. No state is stored beyond what niwa
already records for a launch.

## Implementation Approach

### Phase 1: Gating launch

Before any repo change merges, declare a temporary profile with exactly the
keys above in the root workspace config of the host that runs the check, and
dispatch one throwaway worker on it with a short brief. The brief has the
worker read its own first-call context the same way the 56,464 baseline was
read (input plus cache-read plus cache-write tokens from the first assistant
turn's usage block), then load a skill mid-run through the Skill tool, check
that EnterWorktree, Agent, SendMessage and ListAgents are in its tool list,
check that the denied tools, the bundled skills and the account connectors
are absent while the plugin skills are listed, and send a report. Remove the
temporary profile afterwards.

The launch passes when every check holds. Its first-call figure replaces the
estimates in this design. If a check fails, the failing key or name comes off
the worker trim and the launch runs again.

Deliverables:
- A measured first-call figure for the trimmed worker profile.
- A pass on the five capability checks.

### Phase 2: Profile change

Add the `worker-lean` table, point `default_dispatch_profile` at it, and
rewrite the comments on `[session]`, `worker` and `worker-lean` in
`.niwa/workspace.toml`. Update the `want` literal in
`tests/session-config.test.sh`. Run `bash tests/session-config.test.sh`
locally and in CI. The PR body carries the gating launch's first-call figure
and the Claude Code and niwa versions it ran on, and nothing else from that
launch.

Deliverables:
- `.niwa/workspace.toml`
- `tests/session-config.test.sh`

### Phase 3: First real dispatch

After merge and the next `niwa apply`, the first worker dispatched with no
`--profile` reads its first-call context the same way. If the figure is
within a few hundred tokens of the gating launch, the change is done. If not,
the difference is what the gating launch's environment didn't load, and it's
recorded beside this design's figures.

Deliverables:
- A first-call figure from a real worker on the new profile.

## Security Considerations

This change is configuration only. It adds no code, dependency or network
call, so the review comes down to what the trim does and doesn't guarantee.

The drop list renders as `permissions.deny`, which removes tools from the
model's list to save context. It isn't a permission boundary. A worker that
keeps Bash can run `niwa dispatch` with another profile or none and start a
child holding every denied tool, and anyone can still name the untrimmed
`worker` profile. This design claims a context saving and nothing more. The
trim doesn't touch the workspace's PreToolUse hooks, which attach to Bash, or
niwa's authority grants and the settings that carry them, and it adds no
allow rule. As a side effect a default worker no longer holds Artifact, the
browser server or the account's connectors, which narrows what an injected
instruction could reach directly. That's incidental and shouldn't be relied
on.

Dispatches that name no profile take the trimmed profile, so a coordinator
dispatched without a flag would lose AskUserQuestion. Coordinator dispatches
keep naming their own profile, as they do today. The `worker` profile stays
declared and unchanged, so niwa's resume check fails closed instead of
relaunching a worker under settings the config no longer describes. Once
records name `worker-lean`, changing its drops refuses their resume too,
which its comment says.

The trim relies on Claude Code honoring deny names, the bundled-skills switch
and the connectors switch. If a release stops honoring one, workers regain
those tools, which is today's state. niwa's live checks for its profiles
catch that drift. Plugin skills stay listed and their trust is unchanged.

The gating launch uses a temporary profile on the host that runs it, removed
afterwards. Its transcript may name tools, connectors, plugins and local
paths. The public PR body carries only the first-call token figure and the
Claude Code and niwa versions, and the same holds for the figure recorded
after the first real dispatch.

## Consequences

### Positive

- Every worker dispatched with no `--profile` starts with an estimated 15K to
  20K tokens more working room in the 280,000 window, and so does every
  successor after a handover, which pays the launch cost again.
- The change needs no niwa code or release. It's two files in this repo and
  can be reverted the same way.
- Workers already running on `worker` aren't disturbed: their recorded
  profile is unchanged, so they resume and take retasks as before.
- A worker on the new default no longer sees AskUserQuestion, so it can't
  stall on a question nobody is there to answer. That's a default, not a
  guarantee: a session that keeps Bash can still dispatch a child with
  another profile or none.

### Negative

- The saving is an estimate until the gating launch measures it. niwa's
  coordinator measurement ran on a different Claude Code version and a scratch
  workspace, so the worker's figure may land outside 15K to 20K.
- A worker can't call any dropped tool. A future unit that needs one, such as
  publishing an artifact, has to dispatch with another profile or without the
  default.
- `disableBundledSkills` and the account-connector switch are Claude Code
  behaviours niwa documents but doesn't control. A Claude Code release could
  change what they remove.
- The largest itemized cost, the plugin skill listing, stays. So do the
  agent-type list and the CLAUDE.md files.
- The workspace declares one more profile, and `worker` can't be removed
  while any recorded launch names it.
- A dispatch that names `--profile worker` explicitly keeps the untrimmed
  launch until it's changed to name `worker-lean` or no profile.

### Mitigations

- The gating launch measures the saving and checks the kept capabilities
  before the change merges, and Phase 3 measures it again on a real worker.
- A unit that needs a dropped tool can name `worker` with `--profile`; the
  trim is a context saving, not a permission boundary.
- The comment on `worker` says why it stays declared, as the
  `coordinator-window` comment already does, so a later cleanup doesn't
  remove it while records still name it.
- niwa's dispatch-profiles guide carries live checks with the Claude Code
  version they last passed on, which flags a behaviour change in the switches
  this profile relies on.
- Decision 3 names the condition under which a new niwa key for the plugin
  listing is worth reopening, with the candidate keys and their estimated
  savings already weighed.
