#!/usr/bin/env bash
# Checks for the [session] tables in .niwa/workspace.toml.
#
# The on-reap and before-remove commands are shell text inside TOML, so a
# quoting slip changes what niwa runs without any load error. The first checks
# parse the file with a TOML parser and compare each command with the expected
# text byte for byte, along with the timeouts, both dispatch_env lists, the
# dispatch profiles and the default profile's value. The rest run each parsed
# command under sh -c, the way niwa does, with only the variables niwa passes
# it (PATH, HOME, NIWA_REAP_KEY and NIWA_SESSION_ID for on_reap; PATH, HOME,
# NIWA_REMOVE_PATH, NIWA_REMOVE_STEP and NIWA_SESSION_IDS for before_remove),
# plus each name the table's env list declares, when it's set, against stubs in
# a scratch HOME: no koto or shirabe installed on the host is ever reached.
#
# Usage: tests/session-config.test.sh [path-to-workspace.toml]
#
# Exit status: 0 when every check passes, 1 otherwise.
#
# Requires: python3 3.11 or later (tomllib)

set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
toml=${1:-$here/../.niwa/workspace.toml}

if [ ! -f "$toml" ]; then
    echo "workspace.toml not found: $toml" >&2
    exit 1
fi

pass=0
fail=0

ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A KOTO_HOME from the caller's environment would reach the commands through
# the env lists; only the cases that set it should pass one.
unset KOTO_HOME

# The expected command, as two steps joined by "; ". Quoted heredocs, so
# nothing here is expanded or unescaped.
step1=$(cat <<'EOF'
[ -n "$NIWA_REAP_KEY" ] && command -v koto >/dev/null 2>&1 && koto session anchor close --help >/dev/null 2>&1 && koto session anchor close --key="$NIWA_REAP_KEY" --harness-session="$NIWA_SESSION_ID"
EOF
)
step2=$(cat <<'EOF'
v=$(ls "$HOME/.claude/plugins/cache/shirabe/shirabe" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1); s="$HOME/.claude/plugins/cache/shirabe/shirabe/$v/skills/coordinate/scripts/unit-removed.sh"; [ -n "$v" ] && [ -O "$s" ] && [ -x "$s" ] && "$s" record >/dev/null 2>&1 || true
EOF
)
printf '%s; %s' "$step1" "$step2" >"$work/expected"

# The expected before-remove command. A path that's gone exits 0, so niwa
# removes it; gone means its nearest existing ancestor is a directory the
# process can search, so a path under an unsearchable parent goes on to koto
# instead; no koto, or a koto whose `session needed --help` fails, exits 2,
# so niwa keeps it; otherwise koto's own exit status decides.
before=$(cat <<'EOF'
p=$NIWA_REMOVE_PATH; while [ -n "$p" ] && [ ! -e "$p" ] && [ ! -L "$p" ]; do q=${p%/*}; q=${q:-/}; [ "$q" = "$p" ] && break; p=$q; done; [ "$p" != "$NIWA_REMOVE_PATH" ] && [ -d "$p" ] && [ -x "$p" ] && exit 0; command -v koto >/dev/null 2>&1 || exit 2; koto session needed --help >/dev/null 2>&1 || exit 2; exec koto session needed "$NIWA_REMOVE_PATH"
EOF
)
printf '%s' "$before" >"$work/expected-before"

# Parse the file and write out what the checks need. -I keeps python from
# importing anything from this directory or the caller's.
if ! python3 -I - "$toml" "$work" <<'EOF'
import json, sys, tomllib
toml_path, out = sys.argv[1], sys.argv[2]
with open(toml_path, "rb") as f:
    doc = tomllib.load(f)
session = doc.get("session", {})
on_reap = session.get("on_reap", {})
before_remove = session.get("before_remove", {})
with open(out + "/command", "w", encoding="utf-8", newline="") as f:
    f.write(on_reap.get("command", ""))
with open(out + "/command-before", "w", encoding="utf-8", newline="") as f:
    f.write(before_remove.get("command", ""))
# Each table's env list, one name per line, for the runs below.
for name, table in (("env", on_reap), ("env-before", before_remove)):
    with open(out + "/" + name, "w", encoding="utf-8") as f:
        f.write("".join(n + "\n" for n in table.get("env") or []))
with open(out + "/shape.json", "w", encoding="utf-8") as f:
    json.dump({
        "session_keys": sorted(session),
        "on_reap_keys": sorted(on_reap),
        "on_reap_env": on_reap.get("env"),
        "timeout": on_reap.get("timeout"),
        "before_remove_keys": sorted(before_remove),
        "before_remove_timeout": before_remove.get("timeout"),
        "before_remove_env": before_remove.get("env"),
        "default_dispatch_profile": session.get("default_dispatch_profile"),
        "dispatch_env": session.get("dispatch_env"),
        "dispatch_profiles": session.get("dispatch_profiles"),
    }, f, sort_keys=True)
EOF
then
    echo "could not parse $toml" >&2
    exit 1
fi

if cmp -s "$work/expected" "$work/command"; then
    ok "on_reap.command equals the expected text byte for byte"
else
    bad "on_reap.command differs from the expected text"
    diff <(cat "$work/expected"; echo) <(cat "$work/command"; echo) | sed 's/^/     /'
fi

if cmp -s "$work/expected-before" "$work/command-before"; then
    ok "before_remove.command equals the expected text byte for byte"
else
    bad "before_remove.command differs from the expected text"
    diff <(cat "$work/expected-before"; echo) <(cat "$work/command-before"; echo) | sed 's/^/     /'
fi

shape=$(cat "$work/shape.json")
want='{"before_remove_env": ["KOTO_HOME"], "before_remove_keys": ["command", "env", "timeout"], "before_remove_timeout": "10s", "default_dispatch_profile": "worker-lean", "dispatch_env": {"passthrough": ["KOTO_DISPATCHER_ANCHOR"], "unset": ["KOTO_ANCHOR"]}, "dispatch_profiles": {"coordinator": {"auto_compact_window": 280000, "drop_account_connectors": true, "drop_bundled_skills": true, "drop_tools": ["Artifact", "Workflow", "SendFeedback", "ReportFindings", "EnterWorktree", "Skill"]}, "coordinator-window": {"auto_compact_window": 280000}, "worker": {"auto_compact_window": 280000}, "worker-lean": {"auto_compact_window": 280000, "drop_account_connectors": true, "drop_bundled_skills": true, "drop_tools": ["Artifact", "Workflow", "SendFeedback", "ReportFindings", "ScheduleWakeup", "mcp__claude-in-chrome"]}}, "on_reap_env": ["KOTO_HOME"], "on_reap_keys": ["command", "env", "timeout"], "session_keys": ["before_remove", "default_dispatch_profile", "dispatch_env", "dispatch_profiles", "on_reap"], "timeout": "20s"}'
if [ "$shape" = "$want" ]; then
    ok "timeouts, dispatch_env lists, dispatch profiles, the default profile and [session] keys are exactly as declared"
else
    bad "[session] shape: got $shape"
fi

# declared <env-file>: sets the array `passed` to NAME=VALUE for each name the
# table's env list declares that is set here, the way niwa adds them to its
# fixed environment. A declared name that isn't set is left out.
declared() {
    passed=()
    local n
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        if [ -n "${!n+x}" ]; then
            passed+=("$n=${!n}")
        fi
    done <"$1"
}

# --- Running the command ---

# The tools the command may use, and nothing else; koto is added per case.
base=$work/base
mkdir -p "$base"
for t in sh ls grep sort tail; do
    p=$(command -v "$t") || { echo "missing tool: $t" >&2; exit 1; }
    ln -s "$p" "$base/$t"
done

# A koto stub that logs its arguments, and the KOTO_HOME it sees (or "unset")
# to koto-home.log, and a newer shirabe version whose unit-removed.sh logs its
# arguments, beside an older one that must not run.
withkoto=$work/with-koto
mkdir -p "$withkoto"
cp -P "$base"/* "$withkoto"/
cat >"$withkoto/koto" <<EOF
#!$(command -v sh)
echo "\$*" >>"$work/koto.log"
echo "\${KOTO_HOME-unset}" >>"$work/koto-home.log"
EOF
chmod +x "$withkoto/koto"

home=$work/home
cache=$home/.claude/plugins/cache/shirabe/shirabe
for v in 0.9.0 0.10.0 0.10.1-dev; do
    d=$cache/$v/skills/coordinate/scripts
    mkdir -p "$d"
    cat >"$d/unit-removed.sh" <<EOF
#!$(command -v sh)
echo "$v \$*" >>"$work/removed.log"
EOF
    chmod +x "$d/unit-removed.sh"
done

# run <PATH> <HOME> <reap-key>: the command under sh -c with niwa's fixed
# environment and the names on_reap's env list declares. Prints the exit
# status.
run() {
    : >"$work/koto.log"; : >"$work/koto-home.log"; : >"$work/removed.log"
    declared "$work/env"
    env -i PATH="$1" HOME="$2" NIWA_REAP_KEY="$3" NIWA_SESSION_ID=sess-1 \
        ${passed[@]+"${passed[@]}"} \
        "$base/sh" -c "$(cat "$work/command")" >"$work/out" 2>&1
    echo "$?"
}

rc=$(run "$withkoto" "$home" key-1)
if [ "$rc" = 0 ] && [ ! -s "$work/out" ] \
    && [ "$(cat "$work/koto.log")" = "session anchor close --help
session anchor close --key=key-1 --harness-session=sess-1" ] \
    && [ "$(cat "$work/removed.log")" = "0.10.0 record" ]; then
    ok "with koto: closes the anchor by key and session, then records through the newest release"
else
    bad "with koto: rc=$rc koto=[$(cat "$work/koto.log")] removed=[$(cat "$work/removed.log")] out=[$(cat "$work/out")]"
fi

kh=$work/koto-home
rc=$(KOTO_HOME=$kh run "$withkoto" "$home" key-1)
if [ "$rc" = 0 ] && [ "$(sed -n 2p "$work/koto.log")" = "session anchor close --key=key-1 --harness-session=sess-1" ] \
    && [ "$(cat "$work/koto-home.log")" = "$kh
$kh" ]; then
    ok "KOTO_HOME set: on_reap passes it, and koto sees it for the anchor close"
else
    bad "on_reap doesn't pass KOTO_HOME: rc=$rc koto=[$(cat "$work/koto.log")] KOTO_HOME seen=[$(cat "$work/koto-home.log")]"
fi

rc=$(run "$withkoto" "$home" "")
if [ "$rc" = 0 ] && [ ! -s "$work/koto.log" ] && [ "$(cat "$work/removed.log")" = "0.10.0 record" ]; then
    ok "no reap key: koto is never called, the removal is still recorded"
else
    bad "no reap key: rc=$rc koto=[$(cat "$work/koto.log")] removed=[$(cat "$work/removed.log")]"
fi

rc=$(run "$base" "$home" key-1)
if [ "$rc" = 0 ] && [ ! -s "$work/out" ] && [ "$(cat "$work/removed.log")" = "0.10.0 record" ]; then
    ok "no koto on PATH: exits 0 quietly"
else
    bad "no koto on PATH: rc=$rc out=[$(cat "$work/out")]"
fi

rc=$(run "$withkoto" "$work/empty-home" key-1)
if [ "$rc" = 0 ] && [ ! -s "$work/out" ] && [ ! -s "$work/removed.log" ]; then
    ok "no shirabe installed: exits 0 quietly"
else
    bad "no shirabe installed: rc=$rc out=[$(cat "$work/out")]"
fi

chmod -x "$cache/0.10.0/skills/coordinate/scripts/unit-removed.sh"
rc=$(run "$withkoto" "$home" key-1)
if [ "$rc" = 0 ] && [ ! -s "$work/removed.log" ]; then
    ok "newest script not executable: nothing else runs in its place"
else
    bad "newest script not executable: rc=$rc removed=[$(cat "$work/removed.log")]"
fi

# --- Running the before-remove command ---

# A koto stub for the verb: logs each call one argument per line and the
# KOTO_HOME it sees (or "unset") to koto-home.log, prints the line in
# $work/needed.out and exits with the status in $work/needed.rc when asked
# about a path, and answers --help with 0.
needkoto=$work/need-koto
mkdir -p "$needkoto"
cp -P "$base"/* "$needkoto"/
cat >"$needkoto/koto" <<EOF
#!$(command -v sh)
for a in "\$@"; do printf '[%s]' "\$a"; done >>"$work/needed.log"
echo >>"$work/needed.log"
echo "\${KOTO_HOME-unset}" >>"$work/koto-home.log"
[ "\$3" = --help ] && exit 0
$(command -v cat) "$work/needed.out"
exit "\$($(command -v cat) "$work/needed.rc")"
EOF
chmod +x "$needkoto/koto"

# A koto from before the verb: `koto session needed --help` fails the way an
# unknown subcommand does.
oldkoto=$work/old-koto
mkdir -p "$oldkoto"
cp -P "$base"/* "$oldkoto"/
cat >"$oldkoto/koto" <<EOF
#!$(command -v sh)
for a in "\$@"; do printf '[%s]' "\$a"; done >>"$work/needed.log"
echo >>"$work/needed.log"
echo "error: unrecognized subcommand 'needed'" >&2
exit 2
EOF
chmod +x "$oldkoto/koto"

# A koto whose `session needed --help` fails some other way, with a status
# other than 2, so the case below checks the guard's own exit code.
brokenkoto=$work/broken-koto
mkdir -p "$brokenkoto"
cp -P "$base"/* "$brokenkoto"/
cat >"$brokenkoto/koto" <<EOF
#!$(command -v sh)
for a in "\$@"; do printf '[%s]' "\$a"; done >>"$work/needed.log"
echo >>"$work/needed.log"
echo "error: something else went wrong" >&2
exit 1
EOF
chmod +x "$brokenkoto/koto"

# run_before <PATH> <remove-path> <koto exit> <koto line>: the command under
# sh -c with niwa's fixed environment for the gate and the names
# before_remove's env list declares. Prints the exit status.
run_before() {
    : >"$work/needed.log"; : >"$work/koto-home.log"
    printf '%s\n' "$4" >"$work/needed.out"
    echo "$3" >"$work/needed.rc"
    declared "$work/env-before"
    env -i PATH="$1" HOME="$home" NIWA_REMOVE_PATH="$2" NIWA_REMOVE_STEP=reap \
        NIWA_SESSION_IDS="sess-1 sess-2" ${passed[@]+"${passed[@]}"} \
        "$base/sh" -c "$(cat "$work/command-before")" >"$work/out" 2>&1
    echo "$?"
}

inst=$work/ws/inst-1
mkdir -p "$inst"
rc=$(run_before "$needkoto" "$inst" 0 "not needed")
if [ "$rc" = 0 ] && [ "$(cat "$work/out")" = "not needed" ] \
    && [ "$(cat "$work/needed.log")" = "[session][needed][--help]
[session][needed][$inst]" ]; then
    ok "koto says not needed: exits 0, so niwa removes the path"
else
    bad "not needed: rc=$rc log=[$(cat "$work/needed.log")] out=[$(cat "$work/out")]"
fi

rc=$(KOTO_HOME=$kh run_before "$needkoto" "$inst" 0 "not needed")
if [ "$rc" = 0 ] && [ "$(sed -n 2p "$work/needed.log")" = "[session][needed][$inst]" ] \
    && [ "$(cat "$work/koto-home.log")" = "$kh
$kh" ]; then
    ok "KOTO_HOME set: before_remove passes it, and koto sees it when asked about the path"
else
    bad "before_remove doesn't pass KOTO_HOME: rc=$rc log=[$(cat "$work/needed.log")] KOTO_HOME seen=[$(cat "$work/koto-home.log")]"
fi

rc=$(run_before "$needkoto" "$inst" 1 "needed: session v1 is running")
if [ "$rc" = 1 ] && [ "$(cat "$work/out")" = "needed: session v1 is running" ]; then
    ok "koto says needed: exits 1 with koto's line, so niwa keeps the path"
else
    bad "needed: rc=$rc out=[$(cat "$work/out")]"
fi

rc=$(run_before "$needkoto" "$inst" 2 "can't decide: the sessions directory can't be found")
if [ "$rc" = 2 ] && [ "$(cat "$work/out")" = "can't decide: the sessions directory can't be found" ]; then
    ok "koto can't decide: exits 2 with koto's line, so niwa keeps the path"
else
    bad "can't decide: rc=$rc out=[$(cat "$work/out")]"
fi

odd="$work/ws/a dir \$HOME \"q\" *"
mkdir -p "$odd"
rc=$(run_before "$needkoto" "$odd" 1 "needed")
if [ "$rc" = 1 ] && [ "$(sed -n 2p "$work/needed.log")" = "[session][needed][$odd]" ]; then
    ok "a path with spaces, quotes, \$ and * reaches koto as one argument, unexpanded"
else
    bad "odd path: rc=$rc log=[$(cat "$work/needed.log")]"
fi

rc=$(run_before "$needkoto" "$work/ws/gone" 1 "needed")
if [ "$rc" = 0 ] && [ ! -s "$work/out" ] && [ ! -s "$work/needed.log" ]; then
    ok "a path that no longer exists: exits 0 quietly without asking koto"
else
    bad "gone path: rc=$rc log=[$(cat "$work/needed.log")] out=[$(cat "$work/out")]"
fi

rc=$(run_before "$needkoto" "$work/ws/gone-parent/gone/inst" 1 "needed")
if [ "$rc" = 0 ] && [ ! -s "$work/out" ] && [ ! -s "$work/needed.log" ]; then
    ok "a path whose parents are gone too: exits 0 quietly without asking koto"
else
    bad "gone parents: rc=$rc log=[$(cat "$work/needed.log")] out=[$(cat "$work/out")]"
fi

# A path that exists under a parent the process can't search: -e and -L are
# both false for it, as for a gone path, but it isn't gone. Skipped as root,
# who can search any directory.
if [ "$(id -u)" != 0 ]; then
    mkdir -p "$work/ws/locked/inst"
    chmod 000 "$work/ws/locked"
    rc=$(run_before "$needkoto" "$work/ws/locked/inst" 1 "needed")
    chmod 755 "$work/ws/locked"
    if [ "$rc" != 0 ] && [ -d "$work/ws/locked/inst" ] \
        && [ "$(sed -n 2p "$work/needed.log")" = "[session][needed][$work/ws/locked/inst]" ]; then
        ok "a path under an unsearchable parent isn't taken as gone: koto is asked, and its 1 keeps the path"
    else
        bad "unsearchable parent: wanted a non-zero exit so niwa keeps the path: rc=$rc log=[$(cat "$work/needed.log")]"
    fi

    mkdir -p "$work/ws/locked2/inst"
    chmod 000 "$work/ws/locked2"
    rc=$(run_before "$base" "$work/ws/locked2/inst" 0 "not needed")
    chmod 755 "$work/ws/locked2"
    if [ "$rc" = 2 ] && [ -d "$work/ws/locked2/inst" ]; then
        ok "a path under an unsearchable parent with no koto: exits 2, so niwa keeps the path"
    else
        bad "unsearchable parent, no koto: wanted exit 2 so niwa keeps the path: rc=$rc"
    fi
else
    ok "unsearchable parent cases skipped: running as root"
fi

ln -s "$work/ws/gone" "$work/ws/dangling"
rc=$(run_before "$needkoto" "$work/ws/dangling" 1 "needed")
if [ "$rc" = 1 ] && [ "$(sed -n 2p "$work/needed.log")" = "[session][needed][$work/ws/dangling]" ]; then
    ok "a dangling symlink still exists as a path: koto is asked and decides"
else
    bad "dangling symlink: rc=$rc log=[$(cat "$work/needed.log")]"
fi

rc=$(run_before "$needkoto" "" 2 "can't decide")
if [ "$rc" = 2 ] && [ "$(sed -n 2p "$work/needed.log")" = "[session][needed][]" ]; then
    ok "an empty path is never taken as gone: koto is asked and decides"
else
    bad "empty path: rc=$rc log=[$(cat "$work/needed.log")]"
fi

rc=$(run_before "$base" "$inst" 1 "needed")
if [ "$rc" = 2 ] && [ ! -s "$work/out" ]; then
    ok "no koto on PATH: exits 2 quietly, so niwa keeps the path"
else
    bad "no koto: wanted a non-zero exit (2) so niwa keeps the path: rc=$rc out=[$(cat "$work/out")]"
fi

rc=$(run_before "$oldkoto" "$inst" 1 "needed")
if [ "$rc" = 2 ] && [ ! -s "$work/out" ] \
    && [ "$(cat "$work/needed.log")" = "[session][needed][--help]" ]; then
    ok "koto without the verb: exits 2 quietly, so niwa keeps the path, and never asks about it"
else
    bad "old koto: wanted a non-zero exit (2) so niwa keeps the path: rc=$rc log=[$(cat "$work/needed.log")] out=[$(cat "$work/out")]"
fi

rc=$(run_before "$brokenkoto" "$inst" 1 "needed")
if [ "$rc" = 2 ] && [ ! -s "$work/out" ] \
    && [ "$(cat "$work/needed.log")" = "[session][needed][--help]" ]; then
    ok "koto whose --help fails another way: exits 2, not koto's status, and never asks about the path"
else
    bad "broken koto: wanted a non-zero exit (2) so niwa keeps the path: rc=$rc log=[$(cat "$work/needed.log")] out=[$(cat "$work/out")]"
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
