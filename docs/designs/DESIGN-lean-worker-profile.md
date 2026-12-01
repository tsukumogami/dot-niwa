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
  without stating it; the gating launch in Decision 2 confirms it.
- A deny rule naming `mcp__claude-in-chrome` removes all of that server's
  tools, and does nothing on a host where the server isn't present.
- No skill a worker runs unattended calls AskUserQuestion or ScheduleWakeup.
  A dispatched worker has no one at its prompt and routes questions to
  whoever launched it. No skill in the shirabe, koto or workspace plugins
  names ScheduleWakeup, and niwa's own launch check found its keep-alive arms
  with CronCreate, which a profile can't drop, not ScheduleWakeup.

#### Chosen: All three keys, with a worker-shaped drop list

```toml
[session.dispatch_profiles.worker]
auto_compact_window = 280000
drop_tools = ["Artifact", "Workflow", "SendFeedback", "ReportFindings",
              "AskUserQuestion", "ScheduleWakeup", "mcp__claude-in-chrome"]
drop_bundled_skills = true
drop_account_connectors = true
```

niwa measured its coordinator trim, which uses all three keys and also denies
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

Every `niwa dispatch` that names no `--profile` takes `worker`, and most
dispatches name none. niwa refuses to resume or retask a record
whose profile is no longer declared, so a profile declared once has to stay
declared.

Key assumptions:

- A gating launch can run from a temporary profile outside this repo, so the
  repo never carries a trial profile.

#### Chosen: Change `worker` in place, gated on a measured launch

The trim goes into the existing `worker` table. Before the change merges, a
launch from a temporary profile with the same keys measures the first-call
figure and shows a worker can still load a skill mid-run, enter a worktree
and message whoever launched it. Only an in-place change reaches the
unprofiled dispatches that pay the cost, and it adds no profile that has to
stay declared. The trim removes only things workers never call, so a resumed
worker that picks it up loses nothing it uses.

#### Alternatives Considered

- **A new `worker-lean` profile that dispatches opt into with `--profile`.**
  Misses every dispatch that names no profile, which is most of them, and
  leaves a second worker profile declared for good.
- **A new profile now and a default flip later.** Two changes and the same
  permanent extra profile, for safety the gating launch already gives before
  merge.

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

## Decision Outcome

The `worker` profile in `.niwa/workspace.toml` takes the same three trim keys
the `coordinator` profile already uses, with a drop list shaped for workers:
it removes six built-in tools no worker calls plus the browser MCP server,
and keeps Skill and EnterWorktree, which workers do call. The change is made
in place, so every unprofiled dispatch gets it, and it merges only after a
launch from a temporary profile with the same keys measures the first call
and shows the tools workers need still work. No niwa change is needed. The
costs the existing keys can't reach are mostly things workers use, and the
part a new key could safely remove is about 1K to 2K (estimated), so those
keys wait for a measured launch that shows they'd matter.

Estimated result: a first call of about 36K to 41K tokens, down from 56,464,
which returns 15K to 20K of the 280,000 window to every worker and to every
successor after a handover. The figure is an estimate until the gating
launch measures it.

## Solution Architecture

Not written yet: a later /design phase replaces this line.

## Implementation Approach

Not written yet: a later /design phase replaces this line.

## Security Considerations

Not written yet: a later /design phase replaces this line.

## Consequences

Not written yet: a later /design phase replaces this line.
