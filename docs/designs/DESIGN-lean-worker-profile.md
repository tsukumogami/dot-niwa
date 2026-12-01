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

Not written yet: a later /design phase replaces this line.

## Decision Outcome

Not written yet: a later /design phase replaces this line.

## Solution Architecture

Not written yet: a later /design phase replaces this line.

## Implementation Approach

Not written yet: a later /design phase replaces this line.

## Security Considerations

Not written yet: a later /design phase replaces this line.

## Consequences

Not written yet: a later /design phase replaces this line.
