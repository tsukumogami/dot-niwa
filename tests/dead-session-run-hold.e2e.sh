#!/usr/bin/env bash
# End-to-end check of dot-niwa's [session.before_remove] command against a
# real niwa and a real koto: an instance holding a koto run that stopped
# partway is removed once every session mapped to it has ended, and kept in
# every other case this file names.
#
# Each case gets its own scratch workspace, made by `niwa init` under one
# mktemp -d directory, whose [session.before_remove] table is the one this
# repo's .niwa/workspace.toml declares, read with tomllib and written back
# unchanged (the first check compares the command byte for byte). Every niwa
# and koto call runs under env -i with HOME, CLAUDE_CONFIG_DIR, KOTO_HOME,
# TMPDIR and the XDG directories inside the scratch directory, and from a
# working directory inside it; run_in refuses to start one otherwise. The
# scratch directory (named dsrh-e2e.XXXXXX) is removed on exit, and cleanup
# refuses any other directory.
#
# The cases:
#   1   every mapped session ended, koto run in the instance still running:
#       `niwa reap` removes the instance; the koto before_remove ran was
#       the real one, called with --owner-ended and the instance path; koto
#       still lists the run, reads its log back (`koto session list --steps`,
#       koto 0.52.0's read of a run's event log: every state entered, with
#       its time, and whether the whole log was read) and `koto status`
#       still answers for it.
#   2   the session still running (a live process Claude Code lists for it):
#       `niwa destroy <instance>` refuses naming the session, and a reap
#       leaves the instance on disk.
#   3a  every mapped session ended, koto's session store unreadable: the reap
#       keeps the instance with koto's can't-decide line as the reason.
#   3b  every mapped session ended, a koto slower than before_remove's
#       timeout: the reap keeps the instance with the timeout as the reason.
#   4   every mapped session ended, a koto with `session needed` but without
#       --owner-ended: the stub refuses the flag with exit 2, as clap does,
#       and the reap keeps the instance with its last line as the reason.
#
# What is real and what is a double:
#   real:   the niwa binary, for init, the SessionStart hook provisioning,
#           reap and destroy; the koto binary for every koto run (made with
#           `koto init --from-stdin` and advanced with `koto next` from inside
#           the instance, so koto anchors it there) and for the gate in cases
#           1, 2 and 3a (in case 1 behind a wrapper that logs its argv and
#           execs it); the before_remove command text; the process in case 2
#           (a real sleep with its working directory in the instance).
#   double: Claude Code. As niwa's functional tests do, the session is a job
#           entry at $CLAUDE_CONFIG_DIR/jobs/<id>/state.json plus a
#           SessionStart hook payload piped to `niwa instance from-hook`
#           (test/functional ephemeral_session_steps_test.go), and the
#           session ends when its job entry is removed, which is what Claude
#           Code does when a session is deleted. `claude` is a trimmed copy of
#           the functional tests' fake (dispatchFakeClaudeScript in
#           dispatch_steps_test.go): --version, `agents` (one row per job
#           entry, with the pid in the entry's `running` file while it is
#           there) and `rm`. In case 2 the job entry says "working" and its
#           `running` file holds the real sleep's pid, so the listing shows
#           the session with a live process. Cases 3b and 4 put a stub koto
#           on the PATH.
#   not used: `niwa retire`. It places its caller first, and a script run
#           from an agent session is placed as an agent with no caller key
#           (unbound-session), so the ended-sessions situation is driven
#           through `niwa reap` instead.
#
# niwa runs before_remove with its own PATH filtered (internal/removal
# FilteredPATH): empty, relative, unresolvable and in-root entries dropped,
# the rest resolved through symlinks, /usr/local/bin:/usr/bin:/bin when none
# is left. Every case puts a planted koto in a directory inside the
# workspace root first on niwa's PATH; it would let every removal go, and the
# checks show it never runs. The stub in case 3b records the PATH it got.
#
# Usage: tests/dead-session-run-hold.e2e.sh [niwa] [koto]
#   niwa defaults to $E2E_NIWA, else ~/.tsuku/tools/current/niwa
#   koto defaults to $E2E_KOTO, else ~/.tsuku/tools/current/koto; symlinks
#   are resolved to the real binary
#
# Exit status: 0 when every check passes, 1 otherwise.
#
# Requires: python3 3.11 or later (tomllib), jq, mktemp, sleep, and lsof
# in /usr/sbin or /usr/bin (niwa's reap lists processes with it). Takes about 15 seconds; case 3b waits out the 10s timeout.

set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
toml=$here/../.niwa/workspace.toml
niwa_in=${1:-${E2E_NIWA:-$HOME/.tsuku/tools/current/niwa}}
koto_in=${2:-${E2E_KOTO:-$HOME/.tsuku/tools/current/koto}}

niwa_bin=$(readlink -f "$niwa_in" 2>/dev/null) || niwa_bin=
koto_bin=$(readlink -f "$koto_in" 2>/dev/null) || koto_bin=
for b in "$niwa_bin" "$koto_bin"; do
    if [ -z "$b" ] || [ ! -x "$b" ]; then
        echo "binary not found: niwa=$niwa_in koto=$koto_in" >&2
        exit 1
    fi
done
for t in python3 jq mktemp sleep; do
    command -v "$t" >/dev/null 2>&1 || { echo "missing tool: $t" >&2; exit 1; }
done
if ! python3 -I -c 'import tomllib' 2>/dev/null; then
    echo "python3 has no tomllib; 3.11 or later is needed" >&2
    exit 1
fi
if [ ! -x /usr/sbin/lsof ] && [ ! -x /usr/bin/lsof ]; then
    echo "lsof not found in /usr/sbin or /usr/bin; niwa's reap keeps every unit without it" >&2
    exit 1
fi

pass=0
fail=0

# The script's own stderr, for a refusal from inside a redirected call.
exec 3>&2

ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

# The scratch directory, symlinks resolved, since niwa prints resolved paths.
# The trap is set only once it is known to be a directory mktemp made here.
prefix=dsrh-e2e.
made=$(mktemp -d "${TMPDIR:-/tmp}/${prefix}XXXXXX") || made=
if [ -z "$made" ] || [ ! -d "$made" ]; then
    echo "could not make a scratch directory" >&2
    exit 1
fi
S=$(cd "$made" && pwd -P) || S=
case "$S" in
    /*/"$prefix"??????) ;;
    *) echo "scratch directory path is not one this script made: [$S]" >&2; exit 1 ;;
esac
if [ ! -d "$S" ]; then
    echo "scratch directory is not a directory: $S" >&2
    exit 1
fi
sleepers=()
cleanup() {
    local p
    for p in ${sleepers[@]+"${sleepers[@]}"}; do kill "$p" 2>/dev/null; done
    case "$(basename -- "$S")" in
        "$prefix"??????) ;;
        *) echo "cleanup refused: [$S] is not a scratch directory" >&2; return ;;
    esac
    chmod -R u+rwx "$S" 2>/dev/null
    rm -rf "$S"
}
trap cleanup EXIT

home=$S/home
mkdir -p "$home/.claude/jobs" "$S/tmp"

# scrub: the scratch directory's path printed as $SCRATCH, so the recorded
# output reads the same on another machine.
scrub() { sed -e "s|$S|\$SCRATCH|g"; }

# under <path>: whether path is the scratch directory or lies under it.
under() { case "$1" in "$S" | "$S"/*) return 0 ;; esac; return 1; }

# run_in <dir> <koto-home> <PATH> <cmd...>: cmd under env -i from dir, with
# every state directory inside the scratch directory. Refuses, and stops the
# script, unless dir, HOME, CLAUDE_CONFIG_DIR, KOTO_HOME and TMPDIR all lie
# under it.
run_in() {
    local dir=$1 kh=$2 path=$3
    shift 3
    if ! under "$dir" || ! under "$home" || ! under "$kh" || ! under "$S/tmp" \
        || ! under "$home/.claude"; then
        echo "refusing to run outside the scratch directory: $*" >&3
        exit 1
    fi
    (cd "$dir" && under "$(pwd -P)" && env -i HOME="$home" USER="${USER:-e2e}" \
        LOGNAME="${USER:-e2e}" LANG=C TMPDIR="$S/tmp" \
        CLAUDE_CONFIG_DIR="$home/.claude" KOTO_HOME="$kh" \
        XDG_CONFIG_HOME="$home/.config" XDG_STATE_HOME="$home/.local/state" \
        XDG_DATA_HOME="$home/.local/share" XDG_CACHE_HOME="$home/.cache" \
        PATH="$path" "$@")
}

echo "niwa: $(run_in "$S" "$S/koto-version" /usr/bin:/bin "$niwa_bin" version 2>&1 | head -n 1)"
echo "koto: $(run_in "$S" "$S/koto-version" /usr/bin:/bin "$koto_bin" version 2>&1 | head -n 1)"
echo

# --- The command under test ---

# dot-niwa's own table, written as TOML for the scratch workspaces. json.dumps
# gives a TOML basic string for each value; the check below parses the
# result again and compares it with the source byte for byte.
if ! python3 -I - "$toml" "$S/before-remove.toml" <<'EOF'
import json, sys, tomllib
with open(sys.argv[1], "rb") as f:
    table = tomllib.load(f)["session"]["before_remove"]
with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write("\n[session.before_remove]\n")
    for key in ("command", "timeout", "env"):
        f.write(key + " = " + json.dumps(table[key]) + "\n")
EOF
then
    echo "could not read [session.before_remove] from $toml" >&2
    exit 1
fi

# --- Doubles ---

# The real koto, under its own name.
realbin=$S/bin-koto-real
mkdir -p "$realbin"
ln -s "$koto_bin" "$realbin/koto"

# The real koto behind a wrapper that logs each call's arguments, one line
# per call, and then runs it with the same arguments, for case 1.
loggedbin=$S/bin-koto-logged
mkdir -p "$loggedbin"
cat >"$loggedbin/koto" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$S/real-args"
exec "$koto_bin" "\$@"
EOF
chmod +x "$loggedbin/koto"

# Claude Code's CLI, as niwa's functional tests fake it.
cbin=$S/bin-claude
mkdir -p "$cbin"
cat >"$cbin/claude" <<'EOF'
#!/bin/sh
jobs="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/jobs"
case "$1" in
  --version) printf '2.1.332 (Claude Code)\n'; exit 0 ;;
  agents)
    printf '['; sep=''
    for st in "$jobs"/*/state.json; do
      [ -f "$st" ] || continue
      d=$(dirname "$st"); id=$(basename "$d")
      sid=$(sed -n 's/.*"sessionId":"\([^"]*\)".*/\1/p' "$st")
      live=''
      [ -f "$d/running" ] && live=',"pid":'"$(cat "$d/running")"',"status":"busy"'
      printf '%s{"id":"%s","sessionId":"%s","kind":"background","state":"done"%s}' "$sep" "$id" "$sid" "$live"
      sep=','
    done
    printf ']\n'; exit 0 ;;
  rm)
    case "$2" in ''|*/*|.*) echo "fake claude: bad rm id" >&2; exit 1 ;; esac
    rm -rf "$jobs/$2"; printf 'removed %s\n' "$2"; exit 0 ;;
  *) echo "fake claude: unsupported invocation: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$cbin/claude"

# A koto slower than the timeout: answers the --help probe at once and
# sleeps through the question itself. It records the PATH it was given.
slowbin=$S/bin-koto-slow
mkdir -p "$slowbin"
cat >"$slowbin/koto" <<EOF
#!/bin/sh
printf '%s\n' "\$PATH" >"$S/slow-path"
printf '%s\n' "\$*" >>"$S/slow-args"
[ "\$*" = "session needed --help" ] && exit 0
sleep 60
EOF
chmod +x "$slowbin/koto"

# A koto with `session needed` but not --owner-ended: refuses the flag as
# clap refuses an unknown argument, with exit 2, and answers as a koto of
# that age does without it.
oldbin=$S/bin-koto-old
mkdir -p "$oldbin"
cat >"$oldbin/koto" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$S/old-args"
[ "\$*" = "session needed --help" ] && exit 0
for a in "\$@"; do
  if [ "\$a" = --owner-ended ]; then
    printf 'refused %s with exit 2\n' "\$a" >>"$S/old-exit"
    printf "error: unexpected argument '--owner-ended' found\n\n  tip: to pass '--owner-ended' as a value, use '-- --owner-ended'\n\nUsage: koto session needed <PATH>\n\nFor more information, try '--help'.\n" >&2
    exit 2
  fi
done
echo "needed: session e2e-run has an unfinished run; release it with koto cancel e2e-run"
exit 1
EOF
chmod +x "$oldbin/koto"

# The workflow each run follows: start advances to work on its own, and work
# waits for evidence that never comes, so the run stays running there.
cat >"$S/workflow.md" <<'EOF'
---
name: e2e-hold
version: "1.0"
initial_state: start
states:
  start:
    transitions:
      - target: work
  work:
    accepts:
      result:
        type: enum
        values: [done]
        required: true
    transitions:
      - target: done
        when:
          result: done
  done:
    terminal: true
---

## start

Begin.

## work

Submit result=done.

## done

Done.
EOF

# --- Cases ---

# setup <case> <session-id> <koto-bin-dir>: a workspace named <case> with
# dot-niwa's before_remove table, a planted koto inside its root, a session
# whose job entry is present, the instance the SessionStart hook provisions
# for it, and a real koto run anchored in that instance and left in "work".
# Sets ws, kh, inst, name, sid and npath (niwa's PATH for the case).
setup() {
    local c=$1
    sid=$2
    ws=$S/$c
    kh=$S/koto-$c
    npath="$ws/.planted-bin:$3:$cbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin"
    run_in "$S" "$kh" "/usr/bin:/bin" "$niwa_bin" init "$c" --no-install-plugins >"$S/out" 2>&1 \
        || { echo "niwa init $c failed:"; scrub <"$S/out"; return 1; }
    cat "$S/before-remove.toml" >>"$ws/.niwa/workspace.toml"
    mkdir -p "$ws/.planted-bin"
    cat >"$ws/.planted-bin/koto" <<EOF
#!/bin/sh
: >"$S/planted-ran"
exit 0
EOF
    chmod +x "$ws/.planted-bin/koto"
    mkdir -p "$home/.claude/jobs/$sid"
    printf '{"sessionId":"%s","template":"bg","state":"running"}\n' "$sid" >"$home/.claude/jobs/$sid/state.json"
    printf '{"hook_event_name":"SessionStart","session_id":"%s","cwd":"%s","transcript_path":"%s","source":"startup"}' \
        "$sid" "$ws" "$S/tmp/$sid.jsonl" \
        | run_in "$ws" "$kh" "$npath" "$niwa_bin" instance from-hook >"$S/out" 2>&1 \
        || { echo "SessionStart hook for $c failed:"; scrub <"$S/out"; return 1; }
    inst=$(jq -r .instance_path "$ws/.niwa/sessions/$sid.json")
    name=$(jq -r .instance_name "$ws/.niwa/sessions/$sid.json")
    if [ ! -d "$inst" ] || ! under "$inst"; then
        echo "no instance for $c"; return 1
    fi
    run_in "$inst" "$kh" "$realbin:/usr/bin:/bin" koto init e2e-run --from-stdin <"$S/workflow.md" >/dev/null 2>&1 \
        && run_in "$inst" "$kh" "$realbin:/usr/bin:/bin" koto next e2e-run >/dev/null 2>&1 \
        || { echo "koto init in $c failed"; return 1; }
}

# run_state: "<id> <state> <status> <steps>" for each koto run anchored
# under the instance, through `koto session list --steps`.
run_state() {
    run_in "$S" "$kh" "$realbin:/usr/bin:/bin" koto session list --steps --execution-dir "$inst" 2>/dev/null \
        | jq -r '.sessions[] | "\(.id) \(.state) \(.status) \([.steps.entries[].state] | join(">"))"'
}

# end_session: the session is deleted, as Claude Code deletes it: its job
# entry goes.
end_session() { rm -rf "$home/.claude/jobs/$sid"; }

# niwa_do <cmd...>: niwa from the workspace root, output to $S/out, shown
# indented and scrubbed. Returns niwa's exit status.
niwa_do() {
    local rc
    run_in "$ws" "$kh" "$npath" "$niwa_bin" "$@" >"$S/out" 2>&1
    rc=$?
    echo "     \$ niwa $* (exit $rc)"
    scrub <"$S/out" | sed 's/^/     | /'
    return "$rc"
}

# has <line>: whether niwa's last output holds the exact line.
has() { grep -qxF -- "$1" "$S/out"; }

# The table written to the scratch workspaces is dot-niwa's, unchanged.
if python3 -I - "$toml" "$S/before-remove.toml" <<'EOF'
import sys, tomllib
with open(sys.argv[1], "rb") as f:
    want = tomllib.load(f)["session"]["before_remove"]
with open(sys.argv[2], "rb") as f:
    got = tomllib.load(f)["session"]["before_remove"]
sys.exit(0 if got == want and got["command"].encode() == want["command"].encode() else 1)
EOF
then
    ok "the scratch workspaces' [session.before_remove] is dot-niwa's, command byte for byte"
else
    bad "the scratch workspaces' [session.before_remove] differs from dot-niwa's"
fi

echo
echo "# Case 1: every session ended, koto run stopped partway: removed"
if setup case1 11111111-1111-4111-8111-111111111111 "$loggedbin"; then
    echo "     run before: $(run_state)"
    run_in "$S" "$kh" "$realbin:/usr/bin:/bin" koto session needed "$inst" >"$S/needed" 2>/dev/null
    rc=$?
    if [ "$rc" = 1 ] && grep -qF "needed: session e2e-run has an unfinished run" "$S/needed"; then
        ok "control: without --owner-ended, koto says the instance is needed (exit 1)"
    else
        bad "control: koto session needed exited $rc: $(scrub <"$S/needed")"
    fi
    end_session
    niwa_do reap
    if has "Reaped 1 orphaned ephemeral instance(s)" \
        && has "niwa: reaped 1 unit, trimmed 0 build trees, kept 0; 0 stopped units not retired, 0 B; 0 kept-set entries due; 0 units not reached (niwa list)" \
        && [ ! -e "$inst" ] && [ ! -e "$ws/.niwa/sessions/$sid.json" ]; then
        ok "reap removes the instance and its mapping: \"Reaped 1 orphaned ephemeral instance(s)\""
    else
        bad "reap didn't remove the instance (on disk: $([ -e "$inst" ] && echo yes || echo no))"
    fi
    after=$(run_state)
    echo "     run after:  $after"
    if [ "$after" = "e2e-run work running start>work" ]; then
        ok "koto still lists the run, running in work, with its steps start>work"
    else
        bad "koto's list after the removal: [$after]"
    fi
    if [ "$(cat "$S/real-args" 2>/dev/null)" = "session needed --help
session needed --owner-ended $inst" ]; then
        ok "before_remove ran the real koto: session needed --owner-ended <instance>, after the --help probe"
    else
        bad "the real koto's calls from before_remove: [$(scrub <"$S/real-args" 2>/dev/null)]"
    fi
    # The run's log read back: koto 0.52.0 has no verb that prints a run's
    # raw events; `session list --steps` reads the whole log and returns
    # each state entered with its time, and whether the read was complete.
    log=$(run_in "$S" "$kh" "$realbin:/usr/bin:/bin" koto session list --steps --execution-dir "$inst" 2>/dev/null \
        | jq -r '.sessions[] | select(.id == "e2e-run") | .steps
            | "complete=\(.complete) " + ([.entries[] | "\(.state)@" + (if (.entered_at | type) == "string" and (.entered_at | length) > 0 then "time" else "none" end)] | join(" "))')
    echo "     log after:  $log"
    if [ "$log" = "complete=true start@time work@time" ]; then
        ok "koto returns the run's log after the removal: complete, start then work, each with its time"
    else
        bad "koto's log after the removal: [$log]"
    fi
    st=$(run_in "$S" "$kh" "$realbin:/usr/bin:/bin" koto status e2e-run 2>/dev/null \
        | jq -r '"\(.name) \(.current_state) terminal=\(.is_terminal)"')
    if [ "$st" = "e2e-run work terminal=false" ]; then
        ok "koto status still answers for the run: $st"
    else
        bad "koto status after the removal: [$st]"
    fi
else
    bad "case 1 setup failed"
fi

echo
echo "# Case 2: the session still running: refused, naming the session"
if setup case2 22222222-2222-4222-8222-222222222222 "$realbin"; then
    (cd "$inst" && exec sleep 300) &
    sleeper=$!
    sleepers+=("$sleeper")
    echo "$sleeper" >"$home/.claude/jobs/$sid/running"
    # The session is working, as Claude Code records it in its job entry.
    printf '{"sessionId":"%s","template":"bg","state":"working","cwd":"%s"}\n' "$sid" "$inst" >"$home/.claude/jobs/$sid/state.json"
    sleep 1
    niwa_do destroy "$name"
    rc=$?
    if [ "$rc" != 0 ] && has "niwa: $name is still needed:" \
        && has "  - Claude session $sid is still running" \
        && has "nothing was destroyed; once nothing needs it, run niwa destroy again, or use --force to destroy it anyway" \
        && [ -d "$inst" ]; then
        ok "destroy refuses: \"  - Claude session $sid is still running\", and the instance is on disk"
    else
        bad "destroy with the session running: exit $rc, on disk: $([ -d "$inst" ] && echo yes || echo no)"
    fi
    # A reap leaves a live session's unit out without a word (pass_act.go:
    # a session that reads live is left alone silently), so destroy's line
    # above carries the proof that niwa names the session; the reap only
    # shows the instance and mapping stay.
    niwa_do reap
    if [ -d "$inst" ] && [ -e "$ws/.niwa/sessions/$sid.json" ] && grep -q '^niwa: reaped 0 units, ' "$S/out" \
        && ! grep -q '^niwa: kept ' "$S/out"; then
        ok "reap leaves the instance of a live session alone: \"reaped 0 units\", instance and mapping on disk"
    else
        bad "reap with the session running: on disk: $([ -d "$inst" ] && echo yes || echo no)"
    fi
    kill "$sleeper" 2>/dev/null
else
    bad "case 2 setup failed"
fi

echo
echo "# Case 3a: every session ended, koto's store unreadable: kept"
if setup case3a 3a3a3a3a-3a3a-43a3-83a3-3a3a3a3a3a3a "$realbin"; then
    end_session
    chmod 000 "$kh/sessions"
    niwa_do reap
    line=$(grep -F "niwa: kept $name: reason from before_remove: " "$S/out" | head -n 1)
    if printf '%s' "$line" | grep -qF "reason from before_remove: \"can't decide: the sessions directory can't be listed: " \
        && printf '%s' "$line" | grep -qF "Permission denied" && [ -d "$inst" ] \
        && [ -e "$ws/.niwa/sessions/$sid.json" ]; then
        ok "reap keeps it on koto's unreadable-store line: $(printf '%s' "$line" | scrub)"
    else
        bad "reap with the store unreadable: line [$(printf '%s' "$line" | scrub)], on disk: $([ -d "$inst" ] && echo yes || echo no)"
    fi
    chmod 755 "$kh/sessions"
else
    bad "case 3a setup failed"
fi

echo
echo "# Case 3b: every session ended, koto slower than the timeout: kept"
if setup case3b 3b3b3b3b-3b3b-43b3-83b3-3b3b3b3b3b3b "$slowbin"; then
    end_session
    niwa_do reap
    if has "niwa: kept $name: before_remove timed out after 10s" && [ -d "$inst" ] \
        && [ -e "$ws/.niwa/sessions/$sid.json" ]; then
        ok "reap keeps it: \"niwa: kept $name: before_remove timed out after 10s\""
    else
        bad "reap with a slow koto: on disk: $([ -d "$inst" ] && echo yes || echo no)"
    fi
    if [ "$(cat "$S/slow-args" 2>/dev/null)" = "session needed --help
session needed --owner-ended $inst" ]; then
        ok "the slow koto was asked with --owner-ended, after the --help probe"
    else
        bad "the slow koto's calls: [$(scrub <"$S/slow-args" 2>/dev/null)]"
    fi
    seen=$(cat "$S/slow-path" 2>/dev/null)
    echo "     PATH before_remove got: $(printf '%s' "$seen" | scrub)"
    if [ "$seen" = "$slowbin:$cbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin" ] \
        || [ "$seen" = "$slowbin:$cbin:/usr/bin:/bin:/usr/sbin" ]; then
        ok "before_remove's PATH is niwa's with the in-root entry dropped and the scratch koto first"
    else
        bad "before_remove's PATH: [$(printf '%s' "$seen" | scrub)]"
    fi
else
    bad "case 3b setup failed"
fi

echo
echo "# Case 4: every session ended, koto without --owner-ended: kept"
if setup case4 44444444-4444-4444-8444-444444444444 "$oldbin"; then
    end_session
    niwa_do reap
    if [ "$(cat "$S/old-args" 2>/dev/null)" = "session needed --help
session needed --owner-ended $inst" ] \
        && [ "$(cat "$S/old-exit" 2>/dev/null)" = "refused --owner-ended with exit 2" ]; then
        ok "the koto was asked with --owner-ended and refused it with exit 2"
    else
        bad "the old koto's calls: [$(scrub <"$S/old-args" 2>/dev/null)] refusal: [$(cat "$S/old-exit" 2>/dev/null)]"
    fi
    if grep -q "^niwa: kept $name: reason from before_remove: " "$S/out" \
        && [ -d "$inst" ] && [ -e "$ws/.niwa/sessions/$sid.json" ]; then
        ok "reap keeps it on the refusal: \"niwa: kept $name: reason from before_remove: ...\", instance on disk"
    else
        bad "reap with a koto without --owner-ended: on disk: $([ -d "$inst" ] && echo yes || echo no)"
    fi
    echo "     run: $(run_state)"
else
    bad "case 4 setup failed"
fi

echo
if [ ! -e "$S/planted-ran" ]; then
    ok "the koto planted inside each workspace root never ran"
else
    bad "a koto planted inside a workspace root ran"
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
