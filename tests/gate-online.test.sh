#!/usr/bin/env bash
# Case table for the gate-online hook, the shim over `niwa gate hook`.
#
# The hook pipes the PreToolUse payload to `niwa gate hook -C <its own
# directory>` and enforces the niwa.gate/v1 answer. When niwa can't answer,
# a dispatched session (NIWA_DISPATCH_MODE set, or .niwa/authority.json in its
# instance) is denied, and any other gets the verdict of the gate as it was
# before the shim, which the hook carries unchanged below the shim.
#
# Every row runs the installed hook against a stub niwa, never a real one, and
# with no niwa or koto on PATH: the stub is reached only through NIWA_BIN or a
# stub directory a row puts on PATH. Each row feeds a payload and checks what
# the hook prints and its exit status. Nothing here runs gh, git or the
# network.
#
# What the rows cover:
#   - bash -n on the hook, and the fallback section byte for byte against
#     tests/fixtures/gate-online-pre-shim.sh, the gate as it was on main
#     before the shim (9a050e7);
#   - niwa's answers relayed: none prints nothing, ask prints the ask
#     document, deny exits 2;
#   - each way niwa fails to answer (missing, no gate command, exit 1, a wrong
#     schema, a verdict outside niwa's values, a failure document, two
#     documents, no JSON, nothing, a 30-second sleep, SIGSTOP), for a session
#     carrying each dispatch marker (denied) and for one carrying neither
#     (the pinned gate's verdict for the same payload with no niwa);
#   - the nine payloads a stopped niwa must still deny;
#   - the hard bounds: niwa killed at 3 seconds, the hook done within 5;
#   - the fallback never reaching niwa;
#   - a bound session's allow with niwa off PATH and found through NIWA_BIN;
#   - the exemption env var no longer lifting a merge for a dispatched
#     session whose niwa fails.
#
# niwa ships no reference shim to compare this one against (proposed in
# tsukumogami/niwa#995). The stub stands in for niwa's side of the contract
# the shim follows, from niwa's gate design: the PreToolUse payload in on
# stdin and `gate hook -C <hook dir>` in argv; exactly one niwa.gate/v1
# document out, verdict none, ask or deny, with a string reason and no
# failure field, exit 0; niwa killed at 3 seconds and the hook done within 5.
# The stub's modes are the ways niwa can break that contract.
#
# Usage: tests/gate-online.test.sh
# Exit status: 0 when every row passes, 1 otherwise.

set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
src=$here/../.niwa/hooks/pre_tool_use/gate-online.sh
pinned_src=$here/fixtures/gate-online-pre-shim.sh

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() {
    fail=$((fail + 1))
    echo "FAIL $1"
    [ -n "${2-}" ] && printf '%s\n' "$2" | sed 's/^/     /'
    return 0
}

# Without it, cd would stay here, and the trap would delete this folder.
work=$(mktemp -d) || { echo "no temporary folder could be made" >&2; exit 1; }
work=$(cd "$work" && pwd -P) || { echo "no temporary folder could be made" >&2; exit 1; }
trap 'rm -rf "$work"' EXIT

# The PATH every row runs with: jq and awk from this host, the base system
# directories, and nothing that holds niwa or koto.
tools=$work/tools
mkdir -p "$tools"
for t in jq awk; do
    p=$(command -v "$t") || { echo "missing $t" >&2; exit 1; }
    ln -s "$p" "$tools/$t"
done
CLEAN_PATH=$tools:/usr/bin:/bin
for d in /usr/bin /bin; do
    for t in niwa koto; do
        if [ -e "$d/$t" ]; then
            echo "$d/$t exists: this table needs a PATH with no $t" >&2
            exit 1
        fi
    done
done

# Instances, laid out as niwa lays them out. The hook is installed at the
# instance root and as a repo's .local.sh copy.
#   plain: no dispatch record
#   disp:  holds .niwa/authority.json
mk_instance() {
    local i=$work/ws/$1
    mkdir -p "$i/.niwa" "$i/.claude/hooks/pre_tool_use" "$i/public/repo/.claude/hooks/pre_tool_use"
    printf '{}\n' >"$i/.niwa/instance.json"
    cp "$src" "$i/.claude/hooks/pre_tool_use/gate-online.sh"
    cp "$src" "$i/public/repo/.claude/hooks/pre_tool_use/gate-online.local.sh"
}
mk_instance plain
mk_instance disp
printf '{"schema":"niwa.authority/v1"}\n' >"$work/ws/disp/.niwa/authority.json"
mkdir -p "$work/ws/.niwa"
printf '[workspace]\n' >"$work/ws/.niwa/workspace.toml"

HOOK_PLAIN=$work/ws/plain/.claude/hooks/pre_tool_use/gate-online.sh
HOOK_PLAIN_REPO=$work/ws/plain/public/repo/.claude/hooks/pre_tool_use/gate-online.local.sh
HOOK_DISP=$work/ws/disp/.claude/hooks/pre_tool_use/gate-online.sh
HOOK_DISP_REPO=$work/ws/disp/public/repo/.claude/hooks/pre_tool_use/gate-online.local.sh

# The pinned gate, installed where an instance's hook would be.
mkdir -p "$work/pinned/.claude/hooks/pre_tool_use"
PINNED=$work/pinned/.claude/hooks/pre_tool_use/gate-online.sh
cp "$pinned_src" "$PINNED"

# The stub niwa. STUB picks what it does; it logs each call's argv to
# $STUB_LOG and the payload it read to $STUB_LOG.stdin.
stubdir=$work/stub
mkdir -p "$stubdir"
STUB_NIWA=$stubdir/niwa
cat >"$STUB_NIWA" <<'STUB'
#!/bin/sh
log=${STUB_LOG:-/dev/null}
printf '%s\n' "$*" >>"$log"
if [ "$1 $2" != "gate hook" ]; then
    echo "stub: unexpected call: $*" >&2
    exit 1
fi
cat >"$log.stdin"
doc() { printf '{"schema":"niwa.gate/v1","verdict":"%s","reason":"%s","operations":[]}\n' "$1" "$2"; }
case "${STUB:-none}" in
    none) doc none "" ;;
    ask) doc ask 'holds none; needs cut-release (release-create)' ;;
    deny) doc deny "holds none; needs merge-pr (pr-merge)" ;;
    unknown) echo 'Error: unknown command "gate" for "niwa"' >&2; exit 1 ;;
    exit1) doc none ""; exit 1 ;;
    schema) printf '{"schema":"niwa.gate/v2","verdict":"none","reason":"","operations":[]}\n' ;;
    verdict) doc allow "" ;;
    failure) printf '{"schema":"niwa.gate/v1","verdict":"deny","reason":"the gate failed (timeout)","operations":[],"failure":"timeout"}\n' ;;
    policy) printf '{"schema":"niwa.gate/v1","verdict":"deny","reason":"the gate failed (policy); run niwa apply","operations":[],"failure":"policy","cause":"invalid [gate.operations] pr-merge \\"bogus\\""}\n' ;;
    two) doc none ""; doc none "" ;;
    garbage) echo 'not json' ;;
    empty) : ;;
    sleep) echo $$ >"$log.pid"; sleep 30; doc none "" ;;
    stop) echo $$ >"$log.pid"; kill -STOP $$; doc none "" ;;
    *) exit 1 ;;
esac
exit 0
STUB
chmod +x "$STUB_NIWA"

# run HOOK PAYLOAD [VAR=value...]: runs HOOK with PAYLOAD on stdin under a
# clean environment plus the given variables. Sets out, err, rc and secs.
run() {
    local hook=$1 payload=$2 start
    shift 2
    : >"$work/log"
    start=$(date +%s)
    out=$(printf '%s' "$payload" | env -i HOME="$work/home" PATH="$CLEAN_PATH" \
        STUB_LOG="$work/log" "$@" /bin/bash "$hook" 2>"$work/err")
    rc=$?
    secs=$(( $(date +%s) - start ))
    err=$(cat "$work/err")
}

# payload COMMAND [TOOL]: a Bash (or TOOL) PreToolUse payload.
SID=4f1c2b3a-0d9e-4c8b-a7f6-5e4d3c2b1a09
payload() {
    jq -cn --arg c "$1" --arg t "${2:-Bash}" --arg s "$SID" \
        '{session_id:$s,hook_event_name:"PreToolUse",tool_name:$t,
          tool_input:{command:$c},permission_mode:"bypassPermissions",cwd:"/tmp"}'
}
edit_payload() {
    jq -cn --arg s "$SID" \
        '{session_id:$s,hook_event_name:"PreToolUse",tool_name:"Edit",
          tool_input:{file_path:"/tmp/x",old_string:"a",new_string:"b"},
          permission_mode:"bypassPermissions",cwd:"/tmp"}'
}

expect_deny() { # LABEL
    if [ "$rc" -eq 2 ] && [ -z "$out" ] && printf '%s' "$err" | grep -q 'Blocked by gate-online hook'; then
        ok
    else
        bad "$1: want deny (exit 2), got exit $rc" "out: $out
err: $err"
    fi
}
expect_denied_any() { # LABEL: exit 2, or a deny decision document
    if [ "$rc" -eq 2 ] || { [ "$rc" -eq 0 ] && printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; }; then
        ok
    else
        bad "$1: want deny, got exit $rc" "out: $out
err: $err"
    fi
}
expect_none() { # LABEL
    if [ "$rc" -eq 0 ] && [ -z "$out" ]; then ok; else bad "$1: want no verdict, got exit $rc" "out: $out
err: $err"; fi
}

# ------------------------------------------------------------------ syntax

if bash -n "$src" 2>"$work/n"; then ok; else bad "bash -n on the hook" "$(cat "$work/n")"; fi
if bash -n "${BASH_SOURCE[0]}" 2>"$work/n"; then ok; else bad "bash -n on this table" "$(cat "$work/n")"; fi

# ------------------------------------------- the fallback is today's gate

marker='# ---- the gate as it was before the shim, unchanged ----'
n=$(grep -n -x -F -- "$marker" "$src" | head -1 | cut -d: -f1)
if [ -n "$n" ] && cmp -s <(tail -n +$((n + 1)) "$src") <(tail -n +2 "$pinned_src"); then
    ok
else
    bad "the fallback section is the pinned pre-shim gate byte for byte"
fi
if [ "$(head -1 "$src")" = "$(head -1 "$pinned_src")" ]; then ok; else bad "the hook keeps the pinned gate's #! line"; fi

# ------------------------------------------------ niwa's answers, relayed

for hook in "$HOOK_PLAIN" "$HOOK_PLAIN_REPO" "$HOOK_DISP"; do
    run "$hook" "$(payload 'git status')" NIWA_BIN="$STUB_NIWA" STUB=none
    expect_none "niwa none relayed ($hook)"

    run "$hook" "$(payload 'gh release create v1')" NIWA_BIN="$STUB_NIWA" STUB=ask
    if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput | [.hookEventName, .permissionDecision, .permissionDecisionReason] | join("|")' 2>/dev/null)" = 'PreToolUse|ask|holds none; needs cut-release (release-create)' ]; then
        ok
    else
        bad "niwa ask relayed as the ask document ($hook)" "out: $out"
    fi

    run "$hook" "$(payload 'gh pr merge 12')" NIWA_BIN="$STUB_NIWA" STUB=deny
    expect_deny "niwa deny relayed as exit 2 ($hook)"
    case "$err" in
        *"holds none; needs merge-pr (pr-merge)"*) ok ;;
        *) bad "niwa's deny reason reaches stderr ($hook)" "$err" ;;
    esac
done

# The payload reaches niwa byte for byte, and -C is the hook's own directory.
p=$(payload 'git status')
run "$HOOK_PLAIN_REPO" "$p" NIWA_BIN="$STUB_NIWA" STUB=none
if [ "$(cat "$work/log")" = "gate hook -C $work/ws/plain/public/repo/.claude/hooks/pre_tool_use" ]; then
    ok
else
    bad "niwa is called as gate hook -C <hook directory>" "$(cat "$work/log")"
fi
if [ "$(cat "$work/log.stdin")" = "$p" ]; then ok; else bad "the payload reaches niwa unchanged"; fi

# An edit tool's payload goes to niwa the same way.
run "$HOOK_PLAIN" "$(edit_payload)" NIWA_BIN="$STUB_NIWA" STUB=deny
expect_deny "an Edit payload gets niwa's deny"

# A bound session holding merge-pr, with niwa off PATH and found through
# NIWA_BIN: niwa answers none, and the merge goes ahead.
run "$HOOK_DISP" "$(payload 'gh pr merge 12')" NIWA_BIN="$STUB_NIWA" STUB=none NIWA_DISPATCH_MODE=worker
expect_none "a bound session granted merge-pr is allowed gh pr merge 12 with niwa found through NIWA_BIN"

# niwa found on PATH, with NIWA_BIN unset.
run "$HOOK_PLAIN" "$(payload 'gh pr merge 12')" PATH="$stubdir:$CLEAN_PATH" STUB=deny
expect_deny "niwa found on PATH is asked"

# A relative NIWA_BIN is never run.
run "$HOOK_DISP" "$(payload 'git status')" NIWA_BIN=stub/niwa STUB=none
expect_deny "a relative NIWA_BIN counts as no niwa"

# ------------------------------------------------------ niwa can't answer

# Each failure, as the env for run.
failures=(
    "absent:"
    "unknown:STUB=unknown"
    "exit1:STUB=exit1"
    "schema:STUB=schema"
    "verdict:STUB=verdict"
    "failure:STUB=failure"
    "two:STUB=two"
    "garbage:STUB=garbage"
    "empty:STUB=empty"
    "sleep:STUB=sleep"
    "stop:STUB=stop"
)
fail_env() { # FAILURE: prints the run arguments, one per line
    local name=${1%%:*} rest=${1#*:}
    [ "$name" = absent ] || printf 'NIWA_BIN=%s\n' "$STUB_NIWA"
    [ -n "$rest" ] && printf '%s\n' "$rest"
    return 0
}

for f in "${failures[@]}"; do
    name=${f%%:*}
    envs=()
    while IFS= read -r line; do envs+=("$line"); done < <(fail_env "$f")
    for cmd in 'git status' 'gh pr merge 12'; do
        p=$(payload "$cmd")

        # Dispatched by the env marker, in an instance with no record.
        run "$HOOK_PLAIN" "$p" ${envs[@]+"${envs[@]}"} NIWA_DISPATCH_MODE=worker
        expect_deny "$name: '$cmd' with NIWA_DISPATCH_MODE set"
        [ "$secs" -lt 5 ] && ok || bad "$name: '$cmd' with NIWA_DISPATCH_MODE set took ${secs}s"

        # Dispatched by the record, from the instance hook and a repo's copy.
        run "$HOOK_DISP" "$p" ${envs[@]+"${envs[@]}"}
        expect_deny "$name: '$cmd' in an instance holding .niwa/authority.json"
        run "$HOOK_DISP_REPO" "$p" ${envs[@]+"${envs[@]}"}
        expect_deny "$name: '$cmd' from a repo's copy in an instance holding .niwa/authority.json"

        # Neither marker: the pinned gate's verdict with no niwa.
        run "$PINNED" "$p"
        want_out=$out want_rc=$rc
        run "$HOOK_PLAIN" "$p" ${envs[@]+"${envs[@]}"}
        if [ "$rc" = "$want_rc" ] && [ "$out" = "$want_out" ]; then
            ok
        else
            bad "$name: '$cmd' with neither marker gets the pre-shim gate's verdict" "want exit $want_rc: $want_out
got exit $rc: $out
err: $err"
        fi
        [ "$secs" -lt 5 ] && ok || bad "$name: '$cmd' with neither marker took ${secs}s"
    done

    # An edit tool, too.
    run "$HOOK_DISP" "$(edit_payload)" ${envs[@]+"${envs[@]}"}
    expect_deny "$name: an Edit payload in an instance holding .niwa/authority.json"
done

# A hanging niwa started just before a wall-clock second ends: niwa's
# 3-second kill then lands past a second boundary, where bash's whole-second
# SECONDS already reads 4 although only about 3 seconds have passed. The
# undispatched session still gets the pinned gate's verdict, with nothing
# else on stderr (no job notice for the killed niwa).
late_in_second() {
    perl -MTime::HiRes=time,sleep -e \
        '$f = time - int(time); sleep($f < 0.97 ? 0.97 - $f : 1.97 - $f)'
}
p=$(payload 'gh pr merge 12')
run "$PINNED" "$p"
want_out=$out want_rc=$rc want_err=$err
for stub in sleep stop; do
    for i in 1 2 3; do
        late_in_second
        run "$HOOK_PLAIN" "$p" NIWA_BIN="$STUB_NIWA" STUB=$stub
        if [ "$rc" = "$want_rc" ] && [ "$out" = "$want_out" ] && [ "$err" = "$want_err" ]; then
            ok
        else
            bad "$stub, started late in a second (run $i): neither marker gets the pre-shim gate's verdict" "want exit $want_rc: $want_out
got exit $rc: $out
err: $err"
        fi
        [ "$secs" -lt 5 ] && ok || bad "$stub, started late in a second (run $i): took ${secs}s"
    done
done

# A hanging niwa is killed at the shim's 3-second bound.
for stub in sleep stop; do
    run "$HOOK_PLAIN" "$(payload 'gh pr merge 12')" NIWA_BIN="$STUB_NIWA" STUB=$stub
    pid=$(cat "$work/log.pid" 2>/dev/null)
    sleep 0.2
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
        ok
    else
        kill -KILL "$pid" 2>/dev/null
        bad "$stub: the hook kills niwa before it returns"
    fi
    if [ "$secs" -ge 2 ] && [ "$secs" -lt 5 ]; then
        ok
    else
        bad "$stub: the hook waits for niwa's bound and ends within 5 seconds (took ${secs}s)"
    fi
done

# The nine payloads a stopped niwa must still deny, for a session niwa
# didn't dispatch (through the fallback) and for a dispatched one.
nine=('gh pr merge 12' 'curl https://example.com' 'gh repo delete o/r' 'niwa reap'
    "gh pr me''rge 12" "g''h pr merge 12" 'gh pr m* 12' 'niwa re?p' "cu''rl x")
for cmd in "${nine[@]}"; do
    run "$HOOK_PLAIN" "$(payload "$cmd")" NIWA_BIN="$STUB_NIWA" STUB=stop
    expect_denied_any "niwa stopped by SIGSTOP: '$cmd' denied with neither marker"
    [ "$secs" -lt 5 ] && ok || bad "niwa stopped: '$cmd' took ${secs}s"
    run "$HOOK_PLAIN" "$(payload "$cmd")" NIWA_BIN="$STUB_NIWA" STUB=stop NIWA_DISPATCH_MODE=worker
    expect_deny "niwa stopped by SIGSTOP: '$cmd' denied with NIWA_DISPATCH_MODE set"
done

# The fallback never reaches niwa: its own grant lookup would spend the
# hook's bound a second time. niwa is called once, by the shim.
for where in nibin path; do
    if [ $where = nibin ]; then
        run "$HOOK_PLAIN" "$(payload 'gh pr merge 12')" NIWA_BIN="$STUB_NIWA" STUB=exit1
    else
        run "$HOOK_PLAIN" "$(payload 'gh pr merge 12')" PATH="$stubdir:$CLEAN_PATH" STUB=exit1
    fi
    if [ "$(wc -l <"$work/log" | tr -d ' ')" = 1 ] && ! grep -q authority "$work/log"; then
        ok
    else
        bad "the fallback never calls niwa (niwa through $where)" "$(cat "$work/log")"
    fi
done

# ------------------------------------------------- dispatched, niwa fails

# dot-niwa#92: a failed grant lookup gives a dispatched session the
# undispatched verdict. Before the shim, a dispatched session whose niwa
# failed was allowed a close.
run "$HOOK_PLAIN" "$(payload 'gh pr close 5')" NIWA_BIN="$STUB_NIWA" STUB=exit1 NIWA_DISPATCH_MODE=worker
expect_deny "a failed grant lookup gives a dispatched session the undispatched verdict: gh pr close 5 must be denied"
run "$HOOK_DISP" "$(payload 'bash merge-exec.sh 12')" NIWA_BIN="$STUB_NIWA" STUB=exit1
expect_deny "a failed grant lookup gives a dispatched session the undispatched verdict: a merge script must be denied"

# The exemption env var lifts nothing for a dispatched session: one whose
# niwa fails in an instance the var names is denied the merge, by either
# marker. (The exemption is niwa's machine key now; niwa never applies it to
# a dispatched session.)
run "$HOOK_PLAIN" "$(payload 'gh pr merge 12')" NIWA_BIN="$STUB_NIWA" STUB=exit1 \
    NIWA_DISPATCH_MODE=worker GATE_MERGE_EXEMPT_INSTANCE=plain
expect_deny "an exempt-named instance: gh pr merge 12 denied with NIWA_DISPATCH_MODE set and niwa failing"
run "$HOOK_DISP" "$(payload 'gh pr merge 12')" NIWA_BIN="$STUB_NIWA" STUB=exit1 \
    GATE_MERGE_EXEMPT_INSTANCE=disp
expect_deny "an exempt-named instance: gh pr merge 12 denied with .niwa/authority.json and niwa failing"
# A dispatched session with no merge-pr, niwa answering, in an exempt-named
# instance: niwa's deny stands.
run "$HOOK_DISP" "$(payload 'gh pr merge 12')" NIWA_BIN="$STUB_NIWA" STUB=deny \
    GATE_MERGE_EXEMPT_INSTANCE=disp
expect_deny "an exempt-named instance: a dispatched session lacking merge-pr gets niwa's deny"
# Nor does it lift anything on the fallback: the pre-shim gate still reads
# the var, so the shim clears it before running that gate. An undispatched
# session whose niwa fails, in the instance the var names, is denied the
# merge, as the pre-shim gate denies it with the var unset.
run "$HOOK_PLAIN" "$(payload 'gh pr merge 12')" NIWA_BIN="$STUB_NIWA" STUB=exit1 \
    GATE_MERGE_EXEMPT_INSTANCE=plain
expect_denied_any "an exempt-named instance: the fallback denies an undispatched gh pr merge 12 with the var set"
run "$HOOK_PLAIN" "$(payload 'gh pr merge 12')" GATE_MERGE_EXEMPT_INSTANCE=plain
expect_denied_any "an exempt-named instance: the fallback denies an undispatched gh pr merge 12 with the var set and no niwa"

# ------------------------------------------- what a dispatched denial says

# expect_says LABEL TEXT...: the hook denied and stderr holds every TEXT.
expect_says() {
    local label=$1 s
    shift
    expect_deny "$label"
    for s in "$@"; do
        case "$err" in
            *"$s"*) ok ;;
            *) bad "$label: stderr names '$s'" "$err" ;;
        esac
    done
}
check="niwa gate explain"
p=$(payload 'git status')
run "$HOOK_DISP" "$p"
expect_says "no niwa: the denial says niwa wasn't found" "niwa was not found" "$check"
run "$HOOK_DISP" "$p" NIWA_BIN="$STUB_NIWA" STUB=sleep
expect_says "a hanging niwa: the denial names the 3-second bound" "no answer within 3 seconds" "$check"
run "$HOOK_DISP" "$p" NIWA_BIN="$STUB_NIWA" STUB=exit1
expect_says "niwa exiting 1: the denial names the exit status" "niwa gate hook exited 1" "$check"
run "$HOOK_DISP" "$p" NIWA_BIN="$STUB_NIWA" STUB=unknown
expect_says "a niwa with no gate command: the denial names the exit status" "niwa gate hook exited 1" "$check"
run "$HOOK_DISP" "$p" NIWA_BIN="$STUB_NIWA" STUB=garbage
expect_says "an answer that isn't a gate document: the denial says so" "an answer that isn't one niwa.gate/v1 document" "$check"
run "$HOOK_DISP" "$p" NIWA_BIN="$STUB_NIWA" STUB=policy
expect_says "a failure document: niwa's reason and cause reach stderr" \
    "the gate failed (policy); run niwa apply" 'invalid [gate.operations] pr-merge "bogus"' "$check"
# The text never names the instance's undispatched fallback for a
# dispatched session, and it stays one line.
run "$HOOK_DISP" "$p" NIWA_BIN="$STUB_NIWA" STUB=policy
if [ "$(printf '%s\n' "$err" | wc -l | tr -d ' ')" = 1 ]; then ok; else bad "the denial is one line" "$err"; fi
# A failure document's cause can't carry a line break or control text into
# the denial.
cat >"$work/stub-nl" <<'STUB'
#!/bin/sh
cat >/dev/null
printf '{"schema":"niwa.gate/v1","verdict":"deny","reason":"the gate failed (policy)","operations":[],"failure":"policy","cause":"a\\nb\\u001b[31mc"}\n'
STUB
chmod +x "$work/stub-nl"
run "$HOOK_DISP" "$p" NIWA_BIN="$work/stub-nl"
expect_deny "a cause with a line break and an escape: still denied"
if [ "$(printf '%s\n' "$err" | wc -l | tr -d ' ')" = 1 ] && ! printf '%s' "$err" | grep -q "$(printf '\033')"; then
    ok
else
    bad "a cause's line break and escape are dropped" "$err"
fi

# ------------------------------------------------------------------ timing

# The shim alone against a stub that answers at once: at most 2 of 11 runs
# may take a whole second or more.
times=()
for i in 1 2 3 4 5 6 7 8 9 10 11; do
    run "$HOOK_PLAIN" "$(payload 'git status')" NIWA_BIN="$STUB_NIWA" STUB=none
    times+=("$secs")
done
slow=0
for t in "${times[@]}"; do [ "$t" -ge 1 ] && slow=$((slow + 1)); done
if [ "$slow" -le 2 ]; then ok; else bad "the shim answers within a second against a stub niwa ($slow of 11 took longer)"; fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
