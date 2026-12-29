#!/usr/bin/env bash
# Asks a real niwa to load .niwa/workspace.toml, and fails when it can't.
#
# `niwa dispatch` fetches this repo's main for every launch, so a merged
# workspace.toml that niwa refuses stops every dispatch until a revert lands.
# A TOML parser can't catch that: the file is valid TOML and niwa's own rules
# reject it (a CLAUDE_ name in [session.dispatch_env] passthrough, a dispatch
# profile name with an underscore). A copy of those rules here would drift as
# niwa adds more, so this runs niwa's loader itself.
#
# niwa has no validate command. `niwa status --audit-secrets` is the read-only
# command that runs the full loader: it finds .niwa/workspace.toml from the
# working directory, loads it the way dispatch does, and prints the *.secrets
# classification. It never resolves a vault, contacts a host, or writes a
# file. A load error is printed verbatim and exits 1. It would also exit 1
# for a plaintext secret with a vault configured, which this public config
# has no vault for, and which would be worth failing on anyway.
#
# Each check copies the file into a scratch workspace and runs niwa there
# with only PATH and a scratch HOME, so nothing on the host is read or
# touched.
#
# The first check loads the file as it is and must pass; on a failure niwa's
# own message is printed, so the author can see what to fix, and nothing else
# runs. The rest make the two mistakes that have reached main before and
# require niwa to refuse each with its own message, so a niwa that stopped
# checking them, or a change that made the mutation miss, fails here instead
# of passing quietly.
#
# Usage: tests/config-load.test.sh [path-to-niwa] [path-to-workspace.toml]
#   The defaults are the niwa found on PATH and this repo's
#   .niwa/workspace.toml.
#
# Exit status: 0 when every check passes, 1 otherwise.

set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
niwa=${1:-$(command -v niwa || true)}
toml=${2:-$here/../.niwa/workspace.toml}

if [ -z "$niwa" ] || [ ! -x "$niwa" ]; then
    echo "niwa not found: ${1:-niwa on PATH}" >&2
    exit 1
fi
if [ ! -f "$toml" ]; then
    echo "workspace.toml not found: $toml" >&2
    exit 1
fi

pass=0
fail=0

ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

work=$(mktemp -d) || { echo "no temporary folder could be made" >&2; exit 1; }
trap 'rm -rf "$work"' EXIT

echo "niwa: $("$niwa" --version 2>&1 | head -1)"

# load NAME: runs niwa's loader on $work/NAME/.niwa/workspace.toml. Sets
# load_out to niwa's combined output and load_rc to its exit status.
load() {
    local dir=$work/$1
    mkdir -p "$dir/home"
    load_out=$(cd "$dir" && env -i PATH="$PATH" HOME="$dir/home" \
        "$niwa" status --audit-secrets 2>&1)
    load_rc=$?
}

# stage NAME: makes $work/NAME/.niwa/ and prints the path of its
# workspace.toml, for the caller to fill.
stage() {
    mkdir -p "$work/$1/.niwa"
    printf '%s\n' "$work/$1/.niwa/workspace.toml"
}

# expect_refused LABEL NAME WANT: niwa must fail to load NAME and say WANT.
expect_refused() {
    local label=$1 name=$2 want=$3
    load "$name"
    if [ "$load_rc" -eq 0 ]; then
        bad "$label: niwa loaded it"
        printf '%s\n' "$load_out" | sed 's/^/     /'
    elif ! printf '%s\n' "$load_out" | grep -qF -- "$want"; then
        bad "$label: niwa refused it, but without: $want"
        printf '%s\n' "$load_out" | sed 's/^/     /'
    else
        ok "$label: refused with: $want"
    fi
}

# The file as it is.
cp "$toml" "$(stage current)"
load current
if [ "$load_rc" -eq 0 ]; then
    ok "niwa loads .niwa/workspace.toml"
else
    bad "niwa can't load .niwa/workspace.toml (exit $load_rc); niwa says:"
    printf '%s\n' "$load_out" | sed 's/^/     /'
    # The mutations below start from the same file, so they would only
    # repeat this error.
    echo
    echo "passed: $pass, failed: $fail (the mutation checks need a file that loads)"
    exit 1
fi

# A dispatch profile whose name has an underscore. niwa allows only lowercase
# letters, digits and dashes there.
f=$(stage profile-underscore)
cp "$toml" "$f"
printf '\n[session.dispatch_profiles.worker_wide]\nauto_compact_window = 280000\n' >>"$f"
expect_refused "dispatch profile named worker_wide" profile-underscore \
    '"worker_wide" is not a profile name'

# A CLAUDE_ name added to [session.dispatch_env] passthrough. niwa reserves
# the prefix. The name goes first in the array, so the edit doesn't depend on
# what the list holds today, only on it being written on one line.
f=$(stage claude-passthrough)
sed 's/^passthrough = \[/passthrough = ["CLAUDE_CODE_AUTO_COMPACT_WINDOW", /' "$toml" >"$f"
if cmp -s "$toml" "$f"; then
    bad "CLAUDE_ name in dispatch_env passthrough: no one-line passthrough = [ in the file to add it to"
else
    expect_refused "CLAUDE_ name in dispatch_env passthrough" claude-passthrough \
        'names starting CLAUDE_ are reserved'
fi

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
