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
# NIWA_REMOVE_PATH, NIWA_REMOVE_STEP, NIWA_SESSION_IDS and, when a case sets
# it, NIWA_REMOVE_SESSIONS_ENDED for before_remove),
# plus each name the table's env, secrets and optional_secrets lists declare, when it's set,
# against stubs in a scratch HOME: no koto or shirabe installed on the host is
# ever reached. Both env lists carry koto's session store settings, and on_reap's
# secrets and before_remove's optional_secrets the store's access key pair, so the store cases check that koto
# sees each setting unchanged and each key set, that no credential value
# reaches a hook's output, and that on_reap returns koto's failure.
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

# The physical path: the commands under test print it, and mktemp may give one
# that goes through a link.
work=$(mktemp -d) || exit 1
work=$(cd -P "$work" && pwd -P) || exit 1
trap 'rm -rf "$work"' EXIT

# The names both env lists declare: koto's home and its session store
# settings. Any of them in the caller's environment would reach the commands
# through the env lists; only the cases that set them should pass them.
store_names="KOTO_HOME KOTO_SESSION_BACKEND KOTO_SESSION_CLOUD_BUCKET KOTO_SESSION_CLOUD_ENDPOINT KOTO_SESSION_CLOUD_REGION KOTO_SESSION_CLOUD_PATH_STYLE KOTO_SESSION_CLOUD_CHECK_WINDOW_SECS KOTO_SESSION_CLOUD_MARKER_RETAIN_DAYS"
# The store's credential variables. niwa refuses a credential-shaped name in
# env, so the two koto keys come through on_reap's secrets list and
# before_remove's optional_secrets, which niwa fills from the workspace's
# declared secrets; the AWS_ names are in no list. GH_TOKEN is in before_remove's only, for its pull request
# lookup. The cases set all five to a marker value and check that the marker
# never reaches a hook's output and that koto sees only what its list names.
cred_names="KOTO_SESSION_CLOUD_ACCESS_KEY KOTO_SESSION_CLOUD_SECRET_KEY GH_TOKEN AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY"
# shellcheck disable=SC2086
unset $store_names $cred_names

# The expected command, as three steps joined by "; ". The first closes the
# anchor and keeps koto's exit status in r, saying so on stderr when it isn't
# 0; the guards that skip koto leave r at 0. The second records the removal
# and never fails. The third exits with koto's status. Quoted heredocs, so
# nothing here is expanded or unescaped.
step1=$(cat <<'EOF'
r=0; if [ -n "$NIWA_REAP_KEY" ] && command -v koto >/dev/null 2>&1 && koto session anchor close --help >/dev/null 2>&1; then koto session anchor close --key="$NIWA_REAP_KEY" --harness-session="$NIWA_SESSION_ID" || r=$?; fi; [ "$r" -eq 0 ] || echo "on_reap: koto session anchor close exited $r" >&2
EOF
)
step2=$(cat <<'EOF'
v=$(ls "$HOME/.claude/plugins/cache/shirabe/shirabe" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1); s="$HOME/.claude/plugins/cache/shirabe/shirabe/$v/skills/coordinate/scripts/unit-removed.sh"; [ -n "$v" ] && [ -O "$s" ] && [ -x "$s" ] && "$s" record >/dev/null 2>&1 || true
EOF
)
step3='exit "$r"'
printf '%s; %s; %s' "$step1" "$step2" "$step3" >"$work/expected"

# The expected before-remove command. A path that's gone exits 0, so niwa
# removes it; gone means its nearest existing ancestor is a directory the
# process can search, so a path under an unsearchable parent goes on to koto
# instead; .niwa/answers/over.sh is asked whether koto's store is the one the
# switch file asks for, and any answer but its one yes exits 2 with that answer,
# before koto is asked anything; no koto, or a koto whose `session needed --help` fails, exits 2,
# so niwa keeps it; otherwise koto's own exit status decides, and koto is
# given --owner-ended only when NIWA_REMOVE_SESSIONS_ENDED is exactly 1. Once
# koto doesn't need the path, the step reap goes on to .niwa/answers/
# before-remove.sh, from the workspace root, and that script's exit status is
# the command's; every other step exits 0.
before=$(cat <<'EOF'
p=$NIWA_REMOVE_PATH; while [ -n "$p" ] && [ ! -e "$p" ] && [ ! -L "$p" ]; do q=${p%/*}; q=${q:-/}; [ "$q" = "$p" ] && break; p=$q; done; [ "$p" != "$NIWA_REMOVE_PATH" ] && [ -d "$p" ] && [ -x "$p" ] && exit 0; s=$(sh .niwa/answers/over.sh store 2>/dev/null); [ "$s" = "the store is fine" ] || { echo "${s:-cannot check: $PWD/.niwa/answers/over.sh is missing or gave no answer}"; exit 2; }; command -v koto >/dev/null 2>&1 || exit 2; koto session needed --help >/dev/null 2>&1 || exit 2; if [ "${NIWA_REMOVE_SESSIONS_ENDED-}" = 1 ]; then set -- --owner-ended; else set --; fi; koto session needed "$@" "$NIWA_REMOVE_PATH" || exit; [ "${NIWA_REMOVE_STEP-}" = reap ] || exit 0; [ -s .niwa/answers/before-remove.sh ] || exit 2; exec sh .niwa/answers/before-remove.sh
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
# Each table's env and secrets lists, one name per line, for the runs below.
for name, table, key in (("env", on_reap, "env"), ("env-before", before_remove, "env"),
                         ("secrets", on_reap, "secrets"), ("secrets-before", before_remove, "optional_secrets")):
    with open(out + "/" + name, "w", encoding="utf-8") as f:
        f.write("".join(n + "\n" for n in table.get(key) or []))
with open(out + "/shape.json", "w", encoding="utf-8") as f:
    json.dump({
        # [session.removal] has a check of its own below.
        "session_keys": sorted(k for k in session if k != "removal"),
        "on_reap_keys": sorted(on_reap),
        "on_reap_env": on_reap.get("env"),
        "on_reap_secrets": on_reap.get("secrets"),
        "timeout": on_reap.get("timeout"),
        "over": session.get("over"),
        "before_remove_keys": sorted(before_remove),
        "before_remove_timeout": before_remove.get("timeout"),
        "before_remove_env": before_remove.get("env"),
        "before_remove_optional_secrets": before_remove.get("optional_secrets"),
        "default_dispatch_profile": session.get("default_dispatch_profile"),
        "dispatch_env": session.get("dispatch_env"),
        "dispatch_profiles": session.get("dispatch_profiles"),
    }, f, sort_keys=True)
with open(out + "/removal.json", "w", encoding="utf-8") as f:
    json.dump(session.get("removal"), f, sort_keys=True)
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
want='{"before_remove_env": ["KOTO_HOME", "KOTO_SESSION_BACKEND", "KOTO_SESSION_CLOUD_BUCKET", "KOTO_SESSION_CLOUD_ENDPOINT", "KOTO_SESSION_CLOUD_REGION", "KOTO_SESSION_CLOUD_PATH_STYLE", "KOTO_SESSION_CLOUD_CHECK_WINDOW_SECS", "KOTO_SESSION_CLOUD_MARKER_RETAIN_DAYS"], "before_remove_keys": ["command", "env", "optional_secrets", "timeout"], "before_remove_optional_secrets": ["KOTO_SESSION_CLOUD_ACCESS_KEY", "KOTO_SESSION_CLOUD_SECRET_KEY", "GH_TOKEN"], "before_remove_timeout": "20s", "default_dispatch_profile": "worker-browser", "dispatch_env": {"passthrough": ["KOTO_DISPATCHER_ANCHOR"], "unset": ["KOTO_ANCHOR"]}, "dispatch_profiles": {"coordinator": {"auto_compact_window": 280000, "drop_account_connectors": true, "drop_bundled_skills": true, "drop_tools": ["Artifact", "Workflow", "SendFeedback", "ReportFindings", "EnterWorktree", "Skill"]}, "coordinator-window": {"auto_compact_window": 280000}, "worker": {"auto_compact_window": 280000}, "worker-browser": {"auto_compact_window": 280000, "drop_account_connectors": true, "drop_bundled_skills": true, "drop_tools": ["Artifact", "Workflow", "SendFeedback", "ReportFindings", "ScheduleWakeup"]}, "worker-lean": {"auto_compact_window": 280000, "drop_account_connectors": true, "drop_bundled_skills": true, "drop_tools": ["Artifact", "Workflow", "SendFeedback", "ReportFindings", "ScheduleWakeup", "mcp__claude-in-chrome"]}}, "on_reap_env": ["KOTO_HOME", "KOTO_SESSION_BACKEND", "KOTO_SESSION_CLOUD_BUCKET", "KOTO_SESSION_CLOUD_ENDPOINT", "KOTO_SESSION_CLOUD_REGION", "KOTO_SESSION_CLOUD_PATH_STYLE", "KOTO_SESSION_CLOUD_CHECK_WINDOW_SECS", "KOTO_SESSION_CLOUD_MARKER_RETAIN_DAYS"], "on_reap_keys": ["command", "env", "secrets", "timeout"], "on_reap_secrets": ["KOTO_SESSION_CLOUD_ACCESS_KEY", "KOTO_SESSION_CLOUD_SECRET_KEY"], "over": {"command": "sh .niwa/answers/over.sh", "env": ["KOTO_HOME"], "timeout": "5s"}, "session_keys": ["answers", "before_remove", "default_dispatch_profile", "dispatch_env", "dispatch_profiles", "on_reap", "over"], "timeout": "20s"}'
if [ "$shape" = "$want" ]; then
    ok "timeouts, env and secrets lists, dispatch_env lists, dispatch profiles, the default profile and [session] keys are exactly as declared"
else
    bad "[session] shape: got $shape"
fi

# A niwa that doesn't know a key only warns about it, so a misspelt one would pass
# for the real one without a word.
case $(cat "$work/removal.json") in
null | '{"confirm_session": "koto"}') ok "[session.removal] is left out, or holds confirm_session = \"koto\" and nothing else" ;;
*) bad "[session.removal]: got $(cat "$work/removal.json")" ;;
esac

# over.sh goes by NIWA_VERSION, which niwa itself sets. Listed for a command, an
# older niwa could hand on a value from its own surroundings, and the script would
# take that niwa for a new one. So no list of these commands may have the name.
if listed=$(jq -r '[.over.env, .over.secrets, .over.optional_secrets, .before_remove_env, .before_remove_optional_secrets, .on_reap_env, .on_reap_secrets]
    | map(. // []) | add | index("NIWA_VERSION") | if . == null then "no" else "yes" end' "$work/shape.json") && [ "$listed" = no ]; then
    ok "NIWA_VERSION is on no list of the over, before_remove and on_reap commands"
else
    bad "NIWA_VERSION is on a list of the over, before_remove or on_reap command, so an older niwa could pass a value from its surroundings"
fi

# declared <list-file>...: sets the array `passed` to NAME=VALUE for each name
# the table's lists declare that is set here, the way niwa adds them to its
# fixed environment. A declared name that isn't set is left out. Here a
# secret's value comes from this environment; niwa resolves it from the
# workspace's secrets instead, and passes it the same way.
declared() {
    passed=()
    local n f
    for f in "$@"; do
        while IFS= read -r n; do
            [ -n "$n" ] || continue
            if [ -n "${!n+x}" ]; then
                passed+=("$n=${!n}")
            fi
        done <"$f"
    done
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
    declared "$work/env" "$work/secrets"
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

# --- The session store settings ---

# A koto stub that logs its arguments to store-args.log and, for each name in
# store_names, NAME=value (or NAME=unset) to store-env.log, and for each name
# in cred_names, NAME=set or NAME=unset to store-cred.log. --help exits with
# the status in $work/help.rc; any other call prints $work/stub.out and exits
# with the status in $work/stub.rc. The stub never prints a variable's value.
storekoto=$work/store-koto
mkdir -p "$storekoto"
cp -P "$base"/* "$storekoto"/
cat >"$storekoto/koto" <<EOF
#!$(command -v sh)
for a in "\$@"; do printf '[%s]' "\$a"; done >>"$work/store-args.log"
echo >>"$work/store-args.log"
for n in $store_names; do
    if v=\$($(command -v printenv) "\$n"); then printf '%s=%s\n' "\$n" "\$v"; else printf '%s=unset\n' "\$n"; fi
done >>"$work/store-env.log"
for n in $cred_names; do
    if $(command -v printenv) "\$n" >/dev/null; then echo "\$n=set"; else echo "\$n=unset"; fi
done >>"$work/store-cred.log"
case " \$* " in *" --help "*) exit "\$($(command -v cat) "$work/help.rc")" ;; esac
$(command -v cat) "$work/stub.out"
exit "\$($(command -v cat) "$work/stub.rc")"
EOF
chmod +x "$storekoto/koto"

# The workspace root niwa runs the commands from, with a before-remove.sh that
# logs that it ran, prints the line in $work/last.out and exits with the status
# in $work/last.rc, and an over.sh that prints what's in $work/store.says when
# it's asked about the store.
wsroot=$work/wsroot
mkdir -p "$wsroot/.niwa/answers"
cat >"$wsroot/.niwa/answers/before-remove.sh" <<EOF
echo ran >>"$work/last.log"
$(command -v cat) "$work/last.out"
exit "\$($(command -v cat) "$work/last.rc")"
EOF
: >"$work/last.out"; echo 0 >"$work/last.rc"
cat >"$wsroot/.niwa/answers/over.sh" <<EOF
[ "\$*" = store ] && $(command -v cat) "$work/store.says"
EOF
echo "the store is fine" >"$work/store.says"

# run_before_env <PATH> <remove-path>: the before-remove command under sh -c
# with niwa's fixed environment for the gate and the names before_remove's
# env list declares. Prints the exit status.
run_before_env() {
    declared "$work/env-before" "$work/secrets-before"
    cd "$wsroot" || exit 1
    env -i PATH="$1" HOME="$home" NIWA_REMOVE_PATH="$2" NIWA_REMOVE_STEP=reap \
        NIWA_SESSION_IDS="sess-1 sess-2" ${passed[@]+"${passed[@]}"} \
        "$base/sh" -c "$(cat "$work/command-before")" >"$work/out" 2>&1
    echo "$?"
}

# store_stub <help-rc> <rc> <out>: what the store stub answers. An empty
# <out> prints nothing.
store_stub() {
    : >"$work/store-args.log"; : >"$work/store-env.log"; : >"$work/store-cred.log"
    echo "$1" >"$work/help.rc"; echo "$2" >"$work/stub.rc"
    if [ -n "$3" ]; then printf '%s\n' "$3"; fi >"$work/stub.out"
}

# export_store <prefix>: exports every store and credential name with a value
# of its own, with a space and shell metacharacters in it so a value that's
# re-split or expanded on the way shows.
export_store() {
    local n
    for n in $store_names $cred_names; do
        export "$n=$1 $n \$x *"
    done
}

# expected_env <prefix|unset>: the store-env.log block one koto call writes.
expected_env() {
    local n
    for n in $store_names; do
        if [ "$1" = unset ]; then echo "$n=unset"; else echo "$n=$1 $n \$x *"; fi
    done
}

# Every name reaches the koto each hook starts, unchanged, on each call it
# makes (the --help probe and the command itself).
store_stub 0 0 ""
rc=$(export_store v1; run "$storekoto" "$home" key-1)
want_env=$(expected_env v1; expected_env v1)
if [ "$rc" = 0 ] && [ "$(cat "$work/store-env.log")" = "$want_env" ]; then
    ok "store settings set: on_reap passes every one, and koto sees each unchanged"
else
    bad "on_reap doesn't pass the store settings unchanged: rc=$rc seen=[$(cat "$work/store-env.log")]"
fi

store_stub 0 0 "not needed"
rc=$(export_store v1; run_before_env "$storekoto" "$work")
if [ "$rc" = 0 ] && [ "$(cat "$work/store-env.log")" = "$want_env" ]; then
    ok "store settings set: before_remove passes every one, and koto sees each unchanged"
else
    bad "before_remove doesn't pass the store settings unchanged: rc=$rc seen=[$(cat "$work/store-env.log")]"
fi

# The access key pair reaches koto through each secrets list; the AWS_ names,
# in neither list, never do.
want_cred=$(printf '%s\n' KOTO_SESSION_CLOUD_ACCESS_KEY=set KOTO_SESSION_CLOUD_SECRET_KEY=set GH_TOKEN=unset AWS_ACCESS_KEY_ID=unset AWS_SECRET_ACCESS_KEY=unset)
store_stub 0 0 ""
rc=$(export_store v1; run "$storekoto" "$home" key-1)
if [ "$rc" = 0 ] && [ "$(cat "$work/store-cred.log")" = "$want_cred
$want_cred" ]; then
    ok "access keys set: on_reap passes the two in its secrets list and no other credential"
else
    bad "on_reap's credentials: rc=$rc seen=[$(cat "$work/store-cred.log")]"
fi
want_cred=$(printf '%s\n' "$want_cred" | sed 's/^GH_TOKEN=unset$/GH_TOKEN=set/')
store_stub 0 0 "not needed"
rc=$(export_store v1; run_before_env "$storekoto" "$work")
if [ "$rc" = 0 ] && [ "$(cat "$work/store-cred.log")" = "$want_cred
$want_cred" ]; then
    ok "access keys set: before_remove passes the three in its optional_secrets list and no other credential"
else
    bad "before_remove's credentials: rc=$rc seen=[$(cat "$work/store-cred.log")]"
fi

# A koto refusal from the anchor close reaches niwa: the hook exits non-zero
# with koto's error object in its output, and the removal is still recorded.
# The run has marker values in the credential variables, and none of them may
# appear in what the hook prints.
refusal='{"error":"the store this process resolved is not the session'"'"'s","command":"session anchor close","code":"store_mismatch"}'
store_stub 0 3 "$refusal"
rc=$(export_store SECRET-MARKER-5d1c; run "$storekoto" "$home" key-1)
if [ "$rc" != 0 ] && grep -q '"code":"store_mismatch"' "$work/out" \
    && [ "$(cat "$work/removed.log")" = "0.10.0 record" ]; then
    ok "anchor close exits 3: on_reap exits $rc with koto's code in its output, and still records the removal"
else
    bad "on_reap swallowed koto's failure, so koto's exit status never reaches niwa: rc=$rc removed=[$(cat "$work/removed.log")] out=[$(cat "$work/out")]"
fi
if ! grep -q SECRET-MARKER-5d1c "$work/out"; then
    ok "on_reap's output carries no credential value"
else
    bad "on_reap's output carries a credential value"
fi

store_stub 0 1 "needed: session v1 is running"
rc=$(export_store SECRET-MARKER-5d1c; run_before_env "$storekoto" "$work")
if [ "$rc" = 1 ] && ! grep -q SECRET-MARKER-5d1c "$work/out"; then
    ok "before_remove's output carries no credential value"
else
    bad "before_remove: rc=$rc, or its output carries a credential value"
fi

# Nothing exported: the same koto command lines as before, nothing extra in
# koto's environment, and the same exit statuses.
store_stub 0 0 ""
rc=$(run "$storekoto" "$home" key-1)
if [ "$rc" = 0 ] && [ ! -s "$work/out" ] \
    && [ "$(cat "$work/store-args.log")" = "[session][anchor][close][--help]
[session][anchor][close][--key=key-1][--harness-session=sess-1]" ] \
    && [ "$(cat "$work/store-env.log")" = "$(expected_env unset; expected_env unset)" ]; then
    ok "store settings unset: on_reap runs the same koto command line with none of them"
else
    bad "store settings unset: rc=$rc args=[$(cat "$work/store-args.log")] env=[$(cat "$work/store-env.log")]"
fi

for want in 0 1 2; do
    store_stub 0 "$want" "koto's line"
    rc=$(run_before_env "$storekoto" "$work")
    if [ "$rc" = "$want" ] && [ "$(cat "$work/store-args.log")" = "[session][needed][--help]
[session][needed][$work]" ] \
        && [ "$(cat "$work/store-env.log")" = "$(expected_env unset; expected_env unset)" ]; then
        ok "store settings unset: before_remove runs the same koto command line and returns koto's $want"
    else
        bad "store settings unset, koto $want: rc=$rc args=[$(cat "$work/store-args.log")] env=[$(cat "$work/store-env.log")]"
    fi
done

# A koto without `session anchor close`: on_reap skips it and still exits 0.
store_stub 2 0 ""
rc=$(run "$storekoto" "$home" key-1)
if [ "$rc" = 0 ] && [ ! -s "$work/out" ] \
    && [ "$(cat "$work/store-args.log")" = "[session][anchor][close][--help]" ] \
    && [ "$(cat "$work/removed.log")" = "0.10.0 record" ]; then
    ok "koto without the anchor close verb: on_reap exits 0 quietly and records the removal"
else
    bad "koto without the verb: rc=$rc args=[$(cat "$work/store-args.log")] out=[$(cat "$work/out")]"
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
# before_remove's env list declares. Prints the exit status. When the caller
# sets ENDED (to any value, empty included), it's passed as
# NIWA_REMOVE_SESSIONS_ENDED, the way niwa passes its finding; otherwise the
# variable is missing, as from a niwa that predates it.
run_before() {
    : >"$work/needed.log"; : >"$work/koto-home.log"
    printf '%s\n' "$4" >"$work/needed.out"
    echo "$3" >"$work/needed.rc"
    declared "$work/env-before" "$work/secrets-before"
    local ended=()
    [ -n "${ENDED+x}" ] && ended=(NIWA_REMOVE_SESSIONS_ENDED="$ENDED")
    : >"$work/last.log"
    cd "$wsroot" || exit 1
    env -i PATH="$1" HOME="$home" NIWA_REMOVE_PATH="$2" NIWA_REMOVE_STEP="${STEP-reap}" \
        NIWA_SESSION_IDS="sess-1 sess-2" ${passed[@]+"${passed[@]}"} \
        ${ended[@]+"${ended[@]}"} \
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

# --- The sessions-ended finding ---

# niwa's finding reaches koto as --owner-ended only when the variable is
# exactly 1. Every other value, and a missing one, asks koto as before.
rc=$(unset ENDED; run_before "$needkoto" "$inst" 1 "needed")
if [ "$rc" = 1 ] && [ "$(sed -n 2p "$work/needed.log")" = "[session][needed][$inst]" ]; then
    ok "sessions-ended unset: koto is asked with no flag"
else
    bad "sessions-ended unset: rc=$rc log=[$(cat "$work/needed.log")]"
fi

rc=$(ENDED=1 run_before "$needkoto" "$inst" 0 "not needed")
if [ "$rc" = 0 ] && [ "$(cat "$work/out")" = "not needed" ] \
    && [ "$(cat "$work/needed.log")" = "[session][needed][--help]
[session][needed][--owner-ended][$inst]" ]; then
    ok "sessions-ended 1: koto is asked with --owner-ended before the path"
else
    bad "sessions-ended 1: rc=$rc log=[$(cat "$work/needed.log")] out=[$(cat "$work/out")]"
fi

for v in 0 "" 01 " 1" "1 " yes true; do
    rc=$(ENDED=$v run_before "$needkoto" "$inst" 1 "needed")
    if [ "$rc" = 1 ] && [ "$(sed -n 2p "$work/needed.log")" = "[session][needed][$inst]" ]; then
        ok "sessions-ended [$v]: koto is asked with no flag"
    else
        bad "sessions-ended [$v]: wanted no flag: rc=$rc log=[$(cat "$work/needed.log")]"
    fi
done

for want in 0 1 2 3; do
    rc=$(ENDED=1 run_before "$needkoto" "$inst" "$want" "koto says $want")
    if [ "$rc" = "$want" ] && [ "$(cat "$work/out")" = "koto says $want" ]; then
        ok "sessions-ended 1, koto exits $want: the command exits $want with koto's line"
    else
        bad "sessions-ended 1, koto exits $want: rc=$rc out=[$(cat "$work/out")]"
    fi
done

rc=$(ENDED=1 run_before "$needkoto" "$odd" 0 "not needed")
if [ "$rc" = 0 ] && [ "$(sed -n 2p "$work/needed.log")" = "[session][needed][--owner-ended][$odd]" ]; then
    ok "sessions-ended 1 with a path holding spaces, quotes, \$ and *: koto gets the flag and the path as one argument"
else
    bad "sessions-ended 1, odd path: rc=$rc log=[$(cat "$work/needed.log")]"
fi

rc=$(ENDED=1 run_before "$oldkoto" "$inst" 1 "needed")
if [ "$rc" = 2 ] && [ "$(cat "$work/needed.log")" = "[session][needed][--help]" ]; then
    ok "sessions-ended 1 with a koto without the verb: exits 2, so niwa keeps the path"
else
    bad "sessions-ended 1, old koto: rc=$rc log=[$(cat "$work/needed.log")]"
fi

# --- The step reap goes on to before-remove.sh ---

# Its status and its last line are the command's own.
for want in 0 1 2; do
    echo "$want" >"$work/last.rc"; echo "the last look says $want" >"$work/last.out"
    rc=$(run_before "$needkoto" "$inst" 0 "not needed")
    if [ "$rc" = "$want" ] && [ "$(cat "$work/last.log")" = ran ] \
        && [ "$(tail -n 1 "$work/out")" = "the last look says $want" ]; then
        ok "reap, koto says not needed: before-remove.sh decides, here with $want"
    else
        bad "reap, before-remove.sh exits $want: rc=$rc log=[$(cat "$work/last.log")] out=[$(cat "$work/out")]"
    fi
done
# before-remove.sh would now refuse. It isn't asked when koto already has.
for want in 1 2; do
    rc=$(run_before "$needkoto" "$inst" "$want" "needed")
    if [ "$rc" = "$want" ] && [ ! -s "$work/last.log" ]; then
        ok "reap, koto exits $want: that's the answer, and before-remove.sh isn't asked"
    else
        bad "reap, koto exits $want: rc=$rc log=[$(cat "$work/last.log")]"
    fi
done
# Nor for any other step, so a person's own removal goes as it did before:
# koto is asked, and its "needed" and "can't decide" keep the path.
for s in cleanup destroy reset vet ""; do
    for want in 0 1 2; do
        rc=$(STEP=$s run_before "$needkoto" "$inst" "$want" "koto says $want")
        if [ "$rc" = "$want" ] && [ ! -s "$work/last.log" ] && [ "$(cat "$work/out")" = "koto says $want" ] \
            && [ "$(sed -n 2p "$work/needed.log")" = "[session][needed][$inst]" ]; then
            ok "step [$s], koto exits $want: that's the answer, and before-remove.sh isn't asked"
        else
            bad "step [$s], koto exits $want: rc=$rc log=[$(cat "$work/last.log")] out=[$(cat "$work/out")]"
        fi
    done
done
# A missing before-remove.sh keeps the path.
mv "$wsroot/.niwa/answers/before-remove.sh" "$work/moved.sh"
rc=$(run_before "$needkoto" "$inst" 0 "not needed")
if [ "$rc" != 0 ]; then
    ok "reap without before-remove.sh: exits $rc, so niwa keeps the path"
else
    bad "reap without before-remove.sh: exits 0"
fi

# --- The switch file asks for a shared store that isn't set here ---

# Whatever the step, before koto is asked anything. A path that's gone is
# still let go first.
for s in reap cleanup destroy reset vet ""; do
    for says in "couldn't check: koto's shared store isn't set here" "the store is fine too" ""; do
        echo "$says" >"$work/store.says"
        rc=$(STEP=$s run_before "$needkoto" "$inst" 0 "not needed")
        if [ "$rc" = 2 ] && [ ! -s "$work/needed.log" ] && [ ! -s "$work/last.log" ] \
            && [ "$(cat "$work/out")" = "${says:-cannot check: $wsroot/.niwa/answers/over.sh is missing or gave no answer}" ]; then
            ok "step [$s], over.sh says [$says] about the store: exits 2 with that, and koto isn't asked"
        else
            bad "step [$s], over.sh says [$says]: rc=$rc log=[$(cat "$work/needed.log")] out=[$(cat "$work/out")]"
        fi
    done
done
rc=$(run_before "$needkoto" "$work/ws/gone" 0 "not needed")
if [ "$rc" = 0 ] && [ ! -s "$work/needed.log" ]; then
    ok "a path that's gone, and the store isn't set: exits 0"
else
    bad "a path that's gone, and the store isn't set: rc=$rc"
fi
echo "the store is fine" >"$work/store.says"
rm "$wsroot/.niwa/answers/over.sh"
rc=$(STEP=destroy run_before "$needkoto" "$inst" 0 "not needed")
if [ "$rc" = 2 ] && [ ! -s "$work/needed.log" ] \
    && [ "$(cat "$work/out")" = "cannot check: $wsroot/.niwa/answers/over.sh is missing or gave no answer" ]; then
    ok "no over.sh: exits 2 and names it, so niwa keeps the path"
else
    bad "no over.sh: rc=$rc log=[$(cat "$work/needed.log")]"
fi

# --- The real over.sh, on machines with and without the switch file ---

# A removal by hand on a machine that never had the file works as it did before
# there was one, and no name on the keep list holds it. A file that can't be
# used does, and the reason names it.
real=$(dirname "$toml")/answers/over.sh
if [ -f "$real" ]; then
    cp "$real" "$wsroot/.niwa/answers/over.sh"
    switch=$home/.config/tsukumogami/remove-finished-sessions
    # shellcheck disable=SC2088  # printed like this
    named="~/.config/tsukumogami/remove-finished-sessions can't be used:"
    # hand WHAT RC OUT: a removal by hand with the switch file as it is.
    hand() {
        for s in cleanup destroy retire; do
            rc=$(STEP=$s run_before "$needkoto:/usr/bin:/bin" "$inst" 0 "not needed")
            case $(cat "$work/out") in "$3"*) says=yes ;; *) says=no ;; esac
            asked=no
            [ ! -s "$work/needed.log" ] || asked=yes
            [ "$2" = 0 ] && want=yes || want=no
            if [ "$rc" = "$2" ] && [ "$says" = yes ] && [ "$asked" = "$want" ]; then
                ok "by hand, step [$s], $1: exits $2"
            else
                bad "by hand, step [$s], $1: rc=$rc asked koto=$asked out=[$(cat "$work/out")]"
            fi
        done
    }
    rm -rf "$home/.config/tsukumogami"
    hand "no switch file, and never a folder for it" 0 "not needed"
    mkdir -p "$home/.config/tsukumogami"
    hand "no switch file" 0 "not needed"
    KOTO_SESSION_BACKEND=local hand "no switch file, the local store, and no key or token" 0 "not needed"
    log=$home/.koto/sessions/r1/koto-r1.state.jsonl
    mkdir -p "${log%/*}"
    printf '{"seq":1}\n{"seq":2' >"$log"
    hand "no switch file, and a koto log that ends in half a line" 0 "not needed"
    for first in on off; do
        printf '%s\nkoto 900.62.0\nkeep worker_gone\nkeep inst-1\n' "$first" >"$switch"
        printf '{"seq":1}\n{"seq":2' >"$log"
        hand "$first, and a koto log that ends in half a line" 2 "couldn't check: one of koto's logs on this machine ends in half a line"
        if [ "$(id -u)" != 0 ]; then
            chmod 000 "$log"
            hand "$first, and a koto log that can't be read" 2 "couldn't check: can't read all folders of koto's runs"
            chmod 600 "$log"
        fi
        printf '{"seq":1}\n' >"$log"
        hand "$first, and the keep list names it and one that's gone" 0 "not needed"
        KOTO_SESSION_BACKEND=local hand "$first, the same, the local store, and no key or token" 0 "not needed"
        printf 'store shared\n' >>"$switch"
        KOTO_SESSION_BACKEND=cloud hand "$first, the same, and a shared store that's set" 0 "not needed"
        hand "$first, the same, and a shared store that isn't set" 2 "couldn't check: koto's shared store isn't set here"
        printf '%s\nkep worker_gone\n' "$first" >"$switch"
        hand "$first, and a line that doesn't belong there" 2 "couldn't check: $named line 2"
    done
    rm -rf "$home/.config/tsukumogami" "$home/.koto"
else
    bad "there's no over.sh beside $toml"
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
