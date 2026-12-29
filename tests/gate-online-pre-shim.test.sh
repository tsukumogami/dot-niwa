#!/usr/bin/env bash
# Case table for the gate as it was before the niwa gate shim, which
# gate-online.sh still carries, unchanged, as its fallback for a session niwa
# didn't dispatch when niwa can't answer. The table runs against
# tests/fixtures/gate-online-pre-shim.sh, the gate at 9a050e7 byte for byte;
# tests/gate-online.test.sh checks that the hook's fallback section is that
# file, so these rows still guard the fallback's verdicts on each awk CI
# runs (mawk or gawk on Linux, the BSD awk on macOS). The table is the one
# that gate shipped with, unchanged but for this header and the default
# path below: like the code it checks, it takes no new rows.
#
# Feeds each command to the hook as the JSON a PreToolUse event carries on
# stdin and compares the decision it prints (deny, ask, or allow when it
# prints nothing) with the expected one. Nothing here runs the commands in
# the table; they are only ever strings handed to the hook.
#
# The hook asks niwa about the session for a merge, a close or a release.
# Every hook run here gets an empty environment and a PATH holding only the
# tools the hook needs, so no niwa or koto installed on the host is ever
# reached: the rows that need niwa put a stub on PATH (or in NIWA_BIN) that
# prints a fixture document, logs its arguments, and can sleep or fail.
#
# Usage: tests/gate-online-pre-shim.test.sh [path-to-hook]
#   The hook defaults to tests/fixtures/gate-online-pre-shim.sh.
#
# Exit status: 0 when every row matches, 1 when any row mismatches or the
# hook misbehaves (non-zero exit, output that is not a decision).
#
# Requires: jq

set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
hook=${1:-$here/fixtures/gate-online-pre-shim.sh}
# The hook as it was before it read the grant, to compare verdicts against:
# a byte-for-byte copy of the hook at commit 2a98f60, kept here because CI
# checks out one commit. Don't edit it.
old_hook=$here/fixtures/gate-online-2a98f60.sh

for f in "$hook" "$old_hook"; do
    if [ ! -f "$f" ]; then
        echo "hook not found: $f" >&2
        exit 1
    fi
done
# The scratch reap check refuses a hook path with a . or .. component, so the
# hook runs by a plain absolute path, as niwa installs it.
hook=$(cd "$(dirname "$hook")" && pwd)/${hook##*/}

pass=0
fail=0

work=$(mktemp -d) || { echo "no temporary folder could be made" >&2; exit 1; }
trap 'rm -rf "$work"' EXIT

# The tools a hook run may use, and nothing else. A second set leaves out
# timeout, so the hook's other way of bounding the lookup runs too.
tools=$work/tools
tools_nt=$work/tools-no-timeout
mkdir -p "$tools" "$tools_nt"
for t in bash jq awk cat mktemp rm sleep timeout; do
    p=$(command -v "$t") || continue
    ln -s "$p" "$tools/$t"
    [ "$t" = timeout ] || ln -s "$p" "$tools_nt/$t"
done
for t in niwa koto; do
    if [ -e "$tools/$t" ]; then
        echo "the hook's PATH must not hold $t" >&2
        exit 1
    fi
done

# A PATH whose awk always fails, to check the hook does not allow when it
# cannot inspect a command.
broken=$work/broken
mkdir -p "$broken"
printf '#!/bin/sh\nexit 1\n' > "$broken/awk"
chmod +x "$broken/awk"

# The stub niwa. It appends its arguments to STUB_LOG, sleeps STUB_SLEEP
# seconds, prints STUB_DOC and exits STUB_EXIT, each only when set.
stub=$work/stub
mkdir -p "$stub"
cat > "$stub/niwa" <<'EOF'
#!/bin/sh
[ -n "${STUB_LOG:-}" ] && printf '%s\n' "$*" >> "$STUB_LOG"
[ -n "${STUB_SLEEP:-}" ] && sleep "$STUB_SLEEP"
[ -n "${STUB_DOC:-}" ] && cat "$STUB_DOC"
exit "${STUB_EXIT:-0}"
EOF
chmod +x "$stub/niwa"
# A NIWA_BIN that names a file which is not executable.
printf '#!/bin/sh\n' > "$stub/not-executable"

# Copies of the hook where niwa installs them, under three instance names: the
# one GATE_MERGE_EXEMPT_INSTANCE names, an ordinary one, and a name that only
# starts with the exempt one. niwa puts one copy at the instance root and one
# in every repo, named gate-online.local.sh. The instance names are made up.
# The hook from before the grant is installed the same way under old/.
exempt_name=ws+owner_coordinator-00000000
other_name=ws+some_worker-0123abcd
installed() {
    local dir=$work/$1/.claude/hooks/pre_tool_use
    mkdir -p "$dir"
    cp "${3:-$hook}" "$dir/$2"
    echo "$dir/$2"
}
exempt_hook=$(installed "new/$exempt_name" gate-online.sh)
exempt_repo_hook=$(installed "new/$exempt_name/private/vision" gate-online.local.sh)
other_hook=$(installed "new/$other_name" gate-online.sh)
other_repo_hook=$(installed "new/$other_name/private/vision" gate-online.local.sh)
lookalike_hook=$(installed "new/$exempt_name-copy" gate-online.sh)
lookalike_repo_hook=$(installed "new/$exempt_name-copy/private/vision" gate-online.local.sh)
old_exempt_hook=$(installed "old/$exempt_name" gate-online.sh "$old_hook")
old_other_hook=$(installed "old/$other_name" gate-online.sh "$old_hook")

# The session id every payload carries, unless a row changes it.
session_id=0f4c5a8e-3b1d-4e2a-9c7f-1a2b3c4d5e6f

# run HOOK COMMAND [VAR=VALUE...] -> prints "decision<TAB>reason", the
# decision deny|ask|allow, or error:<detail>. The hook runs with an empty
# environment plus PATH=$tools and the assignments given; a later PATH
# replaces the first. RUN_SESSION, RUN_CWD (a cwd field in the payload) and
# RUN_RELATIVE (run the hook by a relative path from its own directory)
# change the payload and the call.
RUN_SESSION=
RUN_RELATIVE=
run() {
    local run=$1 command=$2 out status payload
    shift 2
    payload=$(jq -cn --arg c "$command" --arg s "${RUN_SESSION:-$session_id}" \
        --arg w "${RUN_CWD:-}" \
        '{session_id:$s,tool_name:"Bash",tool_input:{command:$c}} +
         (if $w == "" then {} else {cwd:$w} end)')
    if [ -n "$RUN_RELATIVE" ]; then
        out=$(cd "${run%/*}" && printf '%s' "$payload" |
            env -i PATH="$tools" "$@" bash "./${run##*/}")
    else
        out=$(printf '%s' "$payload" | env -i PATH="$tools" "$@" bash "$run")
    fi
    status=$?
    if [ "$status" -ne 0 ]; then
        printf 'error:exit-%s\t\n' "$status"
        return
    fi
    if [ -z "$out" ]; then
        printf 'allow\t\n'
        return
    fi
    printf '%s' "$out" | jq -r '.hookSpecificOutput |
        "\(.permissionDecision // "error:no-decision")\t\(.permissionDecisionReason // "")"' 2>/dev/null ||
        printf 'error:bad-json\t\n'
}

# decide COMMAND [MODE] -> prints deny|ask|allow, or error:<detail>
#   broken-awk      the repository copy, with an awk that always fails
#   exempt, other, lookalike (and each with -repo for the per-repo copy)
#                   an installed copy, with GATE_MERGE_EXEMPT_INSTANCE naming
#                   the exempt instance, as every instance's settings do
#   path-dot, path-empty
#                   the repository copy, with a relative or an empty entry
#                   in its PATH
#   own-copy        a copy inside a declared fixture workspace, so that
#                   workspace is the hook's own
#   own-copy-cwd    the repository copy, with a payload cwd in that workspace
#   exempt-unset    the exempt instance's copy with the var unset
#   exempt-slash    the exempt instance's copy with a var holding a path
#                   that its own path does end in
# Every other mode runs with the var unset. No niwa is on PATH in any mode,
# so these rows check the verdicts every session got before the grant.
decide() {
    local run=$hook var='' got RUN_CWD=
    local -a extra=()
    case "${2:-}" in
        broken-awk) extra=(PATH="$broken:$tools") ;;
        exempt) run=$exempt_hook var=$exempt_name ;;
        exempt-repo) run=$exempt_repo_hook var=$exempt_name ;;
        other) run=$other_hook var=$exempt_name ;;
        other-repo) run=$other_repo_hook var=$exempt_name ;;
        lookalike) run=$lookalike_hook var=$exempt_name ;;
        lookalike-repo) run=$lookalike_repo_hook var=$exempt_name ;;
        exempt-unset) run=$exempt_hook ;;
        exempt-slash) run=$exempt_hook var=new/$exempt_name ;;
        exempt-list) run=$exempt_hook var=$other_name,$exempt_name ;;
        other-list) run=$other_hook var=$other_name,$exempt_name ;;
        lookalike-list) run=$lookalike_hook var=$other_name,$exempt_name ;;
        exempt-list-repo) run=$exempt_repo_hook var=$exempt_name,$other_name ;;
        exempt-list-blanks) run=$exempt_hook var=,$exempt_name, ;;
        exempt-list-slash) run=$exempt_hook var=new/$exempt_name,$exempt_name ;;
        other-list-absent) run=$other_hook var=$exempt_name,ws+third_one-deadbeef ;;
        path-dot) extra=(PATH=".:$tools") ;;
        path-empty) extra=(PATH="$tools:") ;;
        own-copy) run=$own_hook ;;
        own-copy-cwd) RUN_CWD=$own ;;
    esac
    [ -n "$var" ] && extra+=(GATE_MERGE_EXEMPT_INSTANCE="$var")
    got=$(run "$run" "$1" ${extra[@]+"${extra[@]}"})
    echo "${got%%	*}"
}

# row EXPECTED COMMAND [MODE]   (MODE as for decide)
row() {
    local expected=$1 command=$2 got
    got=$(decide "$command" "${3:-}")
    if [ "$got" = "$expected" ]; then
        pass=$((pass + 1))
        printf 'ok    %-5s  %s\n' "$expected" "$(printf '%q' "$command")"
    else
        fail=$((fail + 1))
        printf 'FAIL  want %-5s got %-12s  %s\n' "$expected" "$got" "$(printf '%q' "$command")"
    fi
}

# --- Plain forms the original hook already caught -------------------------
row deny  'gh pr merge 12'
row deny  'gh pr merge 12 --squash --admin'
row deny  'gh repo delete owner/repo --yes'
row deny  'curl https://example.com'
row deny  'wget https://example.com'
row deny  'nc -l 8080'
row deny  'ncat example.com 80'
row deny  'netcat example.com 80'
row ask   'gh auth switch'
row ask   'gh release create v1.0.0'
row ask   'gh issue close 5'
row ask   'unset GH_TOKEN'

# --- Gated commands that are not at the start of the line -----------------
row deny  'cd repo && gh pr merge 12'
row deny  '(gh pr merge 12)'
row deny  'true; gh pr merge 12'
row deny  'false || gh pr merge 12'
row deny  'git fetch & gh pr merge 12'
row deny  'echo y | gh pr merge 12'
row deny  '{ gh pr merge 12; }'
row deny  $'git status\ngh pr merge 12'
row deny  'if true; then gh pr merge 12; fi'
row deny  'for n in 1 2; do gh pr merge $n; done'
row deny  'x=$(gh pr merge 12)'
row deny  'echo "merged: $(gh pr merge 12)"'
row deny  'echo `gh pr merge 12`'
row deny  'GH_TOKEN=abc gh pr merge 12'
row deny  '/usr/bin/gh pr merge 12'
row deny  'command gh pr merge 12'
row deny  'env GH_TOKEN=abc gh pr merge 12'
row deny  'cd repo && gh repo delete owner/repo --yes'
row deny  'cd /tmp && curl -sL https://example.com'
row deny  'true && wget https://example.com'
row deny  'echo hi | nc example.com 80'
row deny  'timeout 300 curl -sL https://example.com'
row deny  '"gh" pr merge 12'
row deny  'g\h pr merge 12'
row deny  $'cat > notes.md <<\'EOF\'\ntext\nEOF\ngh pr merge 12'
row deny  'diff <(gh pr merge 12) /dev/null'
row ask   'xargs -n1 gh issue close < issues.txt'
row ask   'sudo -u me git push -f origin feature'
row ask   'for n in 1 2; do gh issue close $n; done'
row ask   $'git status\ngh release create v1.0.0'
row ask   'cd repo && gh issue close 5'
row ask   'true; gh release create v1.0.0'
row ask   '(gh auth switch)'
row ask   'export A=1; unset GH_TOKEN'

# A substitution right after a redirection or <<< runs its own command: the
# first word inside is that command, not the redirection's target.
row deny  'wc -l < "$(gh pr merge 12)"'
row deny  'echo x > "$(gh pr merge 12)"'
row deny  'echo x >> "$(gh pr merge 12)"'
row deny  'cat <<< "$(gh pr merge 12)"'
row deny  'wc -l < $(curl https://example.com)'
row deny  'echo x > `gh pr merge 12`'
row deny  'cat <<< `curl https://example.com`'
row ask   'cat <<< "$(gh issue close 5)"'
row ask   'echo x >> $(gh issue close 5)'

# --- Merging through the API ----------------------------------------------
row deny  'gh api -X PUT repos/owner/repo/pulls/12/merge'
row deny  'gh api --method PUT /repos/owner/repo/pulls/12/merge -f merge_method=squash'
row deny  'cd repo && gh api -X PUT repos/{owner}/{repo}/pulls/12/merge'
row deny  "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"X\"}) { clientMutationId } }'"
row allow 'gh api repos/owner/repo/pulls/12'
row allow 'gh api -X GET repos/owner/repo/pulls/12/merge'
# The method is the last -X or --method, in any spelling and case.
row deny  'gh api repos/o/r/pulls/12/merge'
row deny  'gh api -X GET -X PUT repos/o/r/pulls/12/merge'
row deny  'gh api --method GET --method=PUT repos/o/r/pulls/12/merge'
row deny  'gh api -XPOST repos/o/r/pulls/12/merge'
row allow 'gh api -X PUT -X GET repos/o/r/pulls/12/merge'
row allow 'gh api -XGET repos/o/r/pulls/12/merge'
# A lowercase GET attached to its flag is a read, but the hook before this
# reading denied it on the merge endpoint, and no verdict gets looser.
row deny  'gh api -Xget repos/o/r/pulls/12/merge'
row deny  'gh api --method=get repos/o/r/pulls/12/merge'
row allow 'gh api --method get repos/o/r/pulls/12/merge'
# The value of another flag is not a method.
row deny  'gh api -X PUT repos/o/r/pulls/12/merge -q -XGET'
row deny  'gh api -X PUT repos/o/r/pulls/12/merge --jq -XGET'

# --- Subcommand words found past flags, as gh finds them ------------------
row deny  'gh pr -R o/r merge 12'
row deny  'gh pr --repo o/r merge 12'
row deny  'gh pr --repo=o/r merge 12'
row deny  'gh repo -R o/r delete --yes'
row ask   'gh release -R o/r create v1'
row ask   'gh issue -R o/r close 5'
row allow 'gh pr -R o/r view 12'
row allow 'gh release -R o/r view v1'

# --- niwa reap, and the targeted destroy that stays allowed ---------------
row deny  'niwa reap'
row deny  'niwa reap --yes'
row deny  'cd .. && niwa reap'
row allow 'niwa destroy my-instance'
row allow 'niwa destroy my-instance --force'
row allow 'niwa list'

# --- niwa reap past flags on a literal niwa -------------------------------
# A flag takes at most one value and --no-progress takes none, so reap can
# only be the subcommand in a flag's place or just after one.
row deny  'niwa -C .. reap'
row deny  'niwa -C .. reap --help'
row deny  'niwa --dir .. reap'
row deny  'niwa --dir=.. reap'
row deny  'niwa --no-progress reap'
row deny  'niwa --no-progress -C .. reap'
row deny  'niwa -C "$D" reap'
row deny  'cd /tmp && niwa -C .. reap'
# The first plain word no flag could own is the subcommand; reap after it is
# an argument, and runs no reap.
row allow 'niwa destroy reap'
row allow 'niwa --no-progress destroy reap'
# Text handed to bash -c or sh -c is read as a command line of its own, so a
# reap in it is denied as a plain one is (dot-niwa#68).
row deny  "bash -c 'niwa -C .. reap'"
row deny  "sh -c 'niwa --no-progress -C x reap'"
row ask   "echo 'niwa -C .. reap' | bash"
# A command name that isn't literal keeps today's reading: a flag ahead of
# reap isn't read through it.
row allow '"$NIWA" -C .. reap'

# --- A workspace declared scratch for a check -----------------------------
# Fixtures under a directory spelled physically, as `pwd -P` prints it. Each
# is a workspace the way bare niwa init writes one, with no repo; the ones
# after scr add the shape that refuses it. All live outside this repository,
# so none is in or above the hook's own workspace.
sbase=$(cd -P "$work" && pwd -P)/scratch
mkdir -p "$sbase"
# sws ROOT [DECLARED]: a bare-init workspace at ROOT, declared scratch with
# DECLARED as the marker's first line (default ROOT), or undeclared for "-".
sws() {
    mkdir -p "$1/.niwa/claude" "$1/.claude"
    printf '[workspace]\nname = "%s"\n' "${1##*/}" > "$1/.niwa/workspace.toml"
    printf '{"schema_version":3,"instance_name":"","instance_number":0}\n' > "$1/.niwa/instance.json"
    printf '{}\n' > "$1/.claude/settings.json"
    case "${2:-$1}" in
        -) ;;
        *) printf '%s\n' "${2:-$1}" > "$1/.niwa/scratch-check" ;;
    esac
}
# sinst ROOT NAME: a plain instance with no repo.
sinst() {
    mkdir -p "$1/$2/.niwa" "$1/$2/.claude"
    printf '{"schema_version":3,"instance_name":"%s","instance_number":1}\n' "$2" > "$1/$2/.niwa/instance.json"
}
scr=$sbase/scr; sws "$scr"; sinst "$scr" scr-1; mkdir -p "$scr/sub"
# The scratch's own on_reap and before_remove, which an allowed reap runs.
scrhk=$sbase/scrhk; sws "$scrhk"; sinst "$scrhk" scrhk-1
printf '\n[session.on_reap]\ncommand = "true"\n\n[session.before_remove]\ncommand = "true"\n' >> "$scrhk/.niwa/workspace.toml"
ln -s "$scr" "$sbase/scr-link"
undecl=$sbase/undecl; sws "$undecl" -
wrongdecl=$sbase/wrongdecl; sws "$wrongdecl" "$scr"
slashdecl=$sbase/slashdecl; sws "$slashdecl" "$slashdecl/"
symdecl=$sbase/symdecl; sws "$symdecl" -; printf '%s\n' "$symdecl" > "$sbase/symdecl-marker"
ln -s "$sbase/symdecl-marker" "$symdecl/.niwa/scratch-check"
prov=$sbase/prov; sws "$prov"; : > "$prov/.niwa/.niwa-snapshot.toml"
provlink=$sbase/provlink; sws "$provlink"; ln -s /nonexistent "$provlink/.niwa/.niwa-snapshot.toml"
repo=$sbase/repo; sws "$repo"; sinst "$repo" repo-1; mkdir -p "$repo/repo-1/public/r/.git"
# A repo named with a leading dot, as niwa clones .github, and an instance
# named that way carrying a copy.
dotrepo=$sbase/dotrepo; sws "$dotrepo"; sinst "$dotrepo" dotrepo-1; mkdir -p "$dotrepo/dotrepo-1/public/.github/.git"
gitfile=$sbase/gitfile; sws "$gitfile"; sinst "$gitfile" gitfile-1; mkdir -p "$gitfile/gitfile-1/public/r"
printf 'gitdir: /elsewhere\n' > "$gitfile/gitfile-1/public/r/.git"
shallow=$sbase/shallow; sws "$shallow"; mkdir -p "$shallow/public/r/.git"
legacy=$sbase/legacy; sws "$legacy"; mkdir -p "$legacy/.niwa/.git"
rootniwa=$sbase/rootniwa; sws "$rootniwa"; printf '#!/bin/sh\n' > "$rootniwa/niwa"
# A workspace this hook guards: a copy installed in an instance, at the root,
# or in the config's hooks.
hookinst=$sbase/hookinst; sws "$hookinst"; sinst "$hookinst" hookinst-1
mkdir -p "$hookinst/hookinst-1/.claude/hooks/pre_tool_use"
cp "$hook" "$hookinst/hookinst-1/.claude/hooks/pre_tool_use/gate-online.sh"
hookroot=$sbase/hookroot; sws "$hookroot"; mkdir -p "$hookroot/.claude/hooks/pre_tool_use"
cp "$hook" "$hookroot/.claude/hooks/pre_tool_use/gate-online.sh"
hookcfg=$sbase/hookcfg; sws "$hookcfg"; mkdir -p "$hookcfg/.niwa/hooks/pre_tool_use"
ln -s "$hook" "$hookcfg/.niwa/hooks/pre_tool_use/gate-online.sh"
dothook=$sbase/dothook; sws "$dothook"; mkdir -p "$dothook/.inst/.claude/hooks/pre_tool_use"
cp "$hook" "$dothook/.inst/.claude/hooks/pre_tool_use/gate-online.sh"
# An instance entry that links to an instance carrying a copy.
hooklink=$sbase/hooklink; sws "$hooklink"; ln -s "$hookinst/hookinst-1" "$hooklink/hooklink-1"
# The hook's own workspace, declared: a copy of the hook run from inside it,
# placed where the installed-copy check doesn't look, so only the own-workspace
# check refuses.
own=$sbase/own; sws "$own"; sinst "$own" own-1; mkdir -p "$own/own-1/tools"
cp "$hook" "$own/own-1/tools/gate-online.sh"
own_hook=$own/own-1/tools/gate-online.sh
sws "$own/own-1/nested"

# The allowed form: a literal cd to the declared root, then the reap alone.
row allow "cd $scr && niwa reap"
row allow "cd $scr && niwa --no-progress reap"
row allow "cd $scr && niwa reap --no-progress"
row allow "cd $scr && niwa reap --help"
row allow "cd $scr && niwa reap -h"
row allow "cd  $scr  &&  niwa  reap"
row allow "cd $scrhk && niwa reap"
row allow "cd $scr && niwa reap" own-copy-cwd
# Anything else at the declared root keeps the deny.
row deny  "cd $scr && niwa reap --yes"
row deny  "cd $scr && niwa reap && echo done"
row deny  "cd $scr; niwa reap"
row deny  "cd $scr && niwa -C .. reap"
row deny  "cd $scr && niwa --dir .. reap"
row deny  "cd $scr/. && niwa reap"
row deny  "cd $scr/../scr && niwa reap"
row deny  "cd $scr/ && niwa reap"
row deny  "cd $scr/sub && niwa reap"
row deny  "cd $scr/sub && niwa reap --help"
row deny  "cd $scr/scr-1 && niwa reap"
row deny  "cd \"$scr\" && niwa reap"
row deny  'cd "$ws" && niwa reap'
row deny  "cd $sbase/scr-link && niwa reap"
row deny  "cd $sbase/scr-link && niwa reap --help"
row deny  "cd $sbase && niwa reap"
row deny  "cd ${scr#/} && niwa reap"
# Declarations the hook doesn't take.
row deny  "cd $undecl && niwa reap"
row deny  "cd $wrongdecl && niwa reap"
row deny  "cd $slashdecl && niwa reap"
row deny  "cd $symdecl && niwa reap"
# Declared, but shaped like a workspace that isn't a scratch made for a check.
row deny  "cd $prov && niwa reap"
row deny  "cd $provlink && niwa reap"
row deny  "cd $repo && niwa reap"
row deny  "cd $dotrepo && niwa reap"
row deny  "cd $gitfile && niwa reap"
row deny  "cd $shallow && niwa reap"
row deny  "cd $legacy && niwa reap"
row deny  "cd $rootniwa && niwa reap"
row deny  "cd $hookinst && niwa reap"
row deny  "cd $hookroot && niwa reap"
row deny  "cd $hookcfg && niwa reap"
row deny  "cd $hooklink && niwa reap"
row deny  "cd $dothook && niwa reap"
# This hook's PATH holds a relative or empty entry.
row deny  "cd $scr && niwa reap" path-dot
row deny  "cd $scr && niwa reap" path-empty
# This workspace, an instance of it and a workspace nested in it, all
# declared: never reapable through the declaration.
row deny  "cd $own && niwa reap" own-copy
row deny  "cd $own/own-1/nested && niwa reap" own-copy
row deny  'niwa reap' own-copy
row allow "cd $scr && niwa reap" own-copy

# --- Force-push asks ------------------------------------------------------
row ask   'git push --force'
row ask   'git push -f origin feature'
row ask   'git push --force-with-lease origin feature'
row ask   'git push --force-with-lease=feature:abc123 origin feature'
row ask   'git push -uf origin feature'
row ask   'git push origin +feature'
row ask   'git -C repo push --force origin feature'
row ask   'cd repo && git push --force origin feature'
row allow 'git push origin feature'
row allow 'git push -u origin feature'
row allow 'git fetch --force'

# --- Text about the commands: must not be gated ---------------------------
row allow 'git commit -m "fix: stop gh pr merge from slipping past the gate"'
row allow "git commit -m 'curl and wget are denied; niwa reap too'"
row allow 'echo "never run gh pr merge yourself"'
row allow "echo 'git push --force is gated'"
row allow $'git commit -F - <<\'EOF\'\nfix: gate gh pr merge anywhere\n\ncurl, wget and niwa reap are denied.\nEOF'
row allow $'gh pr create --title "fix: gate" --body "$(cat <<\'EOF\'\nThe hook now denies gh pr merge in any command position.\nniwa reap is denied; git push --force asks.\nEOF\n)"'
row allow $'cat > notes.md <<\'EOF\'\ngh pr merge 12\ncurl https://example.com\nEOF'
row allow 'grep -rn "gh pr merge" docs/'
row allow 'rg "curl|wget" .'
row allow '# gh pr merge 12'
row allow 'git status  # then gh pr merge 12 by hand'
row allow 'git status  # done; gh pr merge 12 is next'
row allow $'# don\'t run gh pr merge here\ngit status'
row allow 'gh pr view 12 --json mergeable'
row allow 'gh pr create --title "merge helper" --body "adds a merge helper"'
row allow 'ls merge/'
row allow 'echo niwa reap'
row allow 'git log --grep="force-push"'

# Backticks inside double quotes are command substitution: bash runs them.
row deny  'gh pr comment 12 --body "next: `gh pr merge 12`"'

# --- Ambiguous: text handed to a shell, or a command name we cannot see ----
row ask   "bash -c 'gh pr merge 12'"
row ask   'sh -c "cd repo && gh pr merge 12"'
row ask   'eval "gh pr merge 12"'
row ask   $'bash <<\'EOF\'\ngh pr merge 12\nEOF'
row ask   '$GH pr merge 12'
row ask   $'cat <<EOF\n$(gh pr merge 12)\nEOF'
row ask   'echo "unclosed gh pr merge 12'
row ask   $'bash -s <<\'EOF\'\ngit push --force origin feature\nEOF'
row allow $'bash -s <<\'EOF\'\ngit push -u origin HEAD 2>/dev/null\nrm -rf build\nEOF'
row allow "bash -c 'go test ./...'"
row allow 'eval "$(ssh-agent -s)"'
row allow $'cat <<EOF\nrun gh pr merge 12 by hand, in $HOME\nEOF'

# --- The scanner itself fails: ask rather than allow ----------------------
row ask   'git status' broken-awk

# --- The one instance exempt from the merge rule ---------------------------
# Merging is allowed there, in every form the merge rule denies.
row allow 'gh pr merge 12 --squash' exempt
row allow 'gh api -X PUT repos/o/r/pulls/12/merge' exempt
row allow "gh api graphql -f query='mutation { mergePullRequest(input:{pullRequestId:\"x\"}) { clientMutationId } }'" exempt
row allow 'cd repo && gh pr merge 12' exempt
# Every other rule still applies there.
row deny  'curl https://example.com' exempt
row deny  'gh pr merge 12 && curl https://example.com' exempt
row deny  'gh repo delete owner/repo --yes' exempt
row deny  'niwa reap' exempt
row ask   'gh issue close 5' exempt
row ask   'git push --force origin main' exempt
# A command name the scanner can't read takes no exemption: before the grant
# this merge was allowed here, and now it asks.
row ask   '$GH pr merge 12' exempt
row ask   '$GH api -X PUT repos/o/r/pulls/12/merge' exempt
# Installed in any other instance, merging is still denied.
row deny  'gh pr merge 12 --squash' other
row deny  'gh api -X PUT repos/o/r/pulls/12/merge' other
row deny  'gh pr merge 12 --squash' lookalike
# The per-repo copy follows the same rule as the instance-level one.
row allow 'gh pr merge 12 --squash' exempt-repo
row allow 'gh api -X PUT repos/o/r/pulls/12/merge' exempt-repo
row deny  'curl https://example.com' exempt-repo
row deny  'gh pr merge 12 --squash' other-repo
row deny  'gh pr merge 12 --squash' lookalike-repo
# With no instance named, or a value that is not an instance name, nothing is
# exempt.
row deny  'gh pr merge 12 --squash' exempt-unset
row deny  'gh pr merge 12 --squash' exempt-slash

# --- A comma-separated list names one merging instance per host ----------
# Both named instances may merge; a lookalike and an unnamed one may not;
# empty entries and entries holding a slash are skipped, never matched.
row allow 'gh pr merge 12 --squash' exempt-list
row allow 'gh pr merge 12 --squash' other-list
row allow 'gh api -X PUT repos/o/r/pulls/12/merge' exempt-list-repo
row deny  'gh pr merge 12 --squash' lookalike-list
row deny  'gh pr merge 12 --squash' other-list-absent
row allow 'gh pr merge 12 --squash' exempt-list-blanks
row allow 'gh pr merge 12 --squash' exempt-list-slash
row deny  'curl https://example.com' exempt-list
row deny  'niwa reap' other-list

# --- Known limits: the hook reads text, it does not run it ----------------
# Each row here is allowed though it could run a gated command, because the
# hook can't see the command from the text. Enforcing policy on the
# operation itself is niwa#320. Code an interpreter reads from a heredoc used
# to be listed here; it is now read as inline code (see the interpreter rows
# below).
row allow "alias m='gh pr merge'"
row allow './scripts/merge-everything.sh'
# A command name held in a variable is read strictly: a glob or run-time
# word after it counts for nothing, so ordinary lines run through a path in a
# variable never ask. Two layers of obscurity at once stay allowed.
row allow '$GH pr m* 12'
# Inline code is read in bounded windows on one line: a force flag on the
# line after push is not seen.
row allow $'python3 <<\'EOF\'\nimport subprocess\nsubprocess.run(["git", "push",\n    "-f", "origin", "x"])\nEOF'

# --- Command words the shell resolves another way -------------------------
# Each class below once put a gated command past the rules: the rule saw a
# word the shell changes before the command runs, or a wrapper it did not
# look through. Each has a row per rule family it reaches, and some run in
# an installed instance copy.

# zsh precommand modifiers before the command word, and zsh equals expansion
# of the command word.
row deny  'noglob gh pr merge 12'
row deny  'nocorrect gh pr merge 12'
row deny  '- gh pr merge 12'
row deny  '=gh pr merge 12'
row deny  'noglob curl https://example.com'
row deny  '=curl https://example.com'
row deny  'nocorrect niwa reap'
row deny  '=niwa reap'
row deny  'noglob gh repo delete o/r --yes'
row ask   'noglob git push --force origin feature'
row ask   '- git push -f origin feature'
row ask   '=git push --force origin feature'
row ask   'nocorrect unset GH_TOKEN'
row ask   '=gh issue close 5'
row ask   'noglob gh release create v1'
row deny  'cd repo && noglob gh pr merge 12' other
row deny  '=gh pr merge 12' other-repo
row ask   'nocorrect gh issue close 5' other

# zsh glob syntax in a word a rule reads: groups, alternation, extendedglob
# negation, and the plain globs. A pattern that could be the word counts.
row deny  'gh pr mer(ge) 12'
row deny  'gh pr (merge|view) 12'
row deny  'gh pr ^view 12'
row deny  'gh pr m?rge 12'
row deny  'gh pr [m]erge 12'
row deny  'gh pr m* 12'
row deny  'gh (pr|issue) merge 12'
row deny  'gh repo de(lete) o/r --yes'
row deny  'niwa re(ap)'
row deny  'niwa (reap|list)'
row deny  'niwa ^list'
row ask   'gh issue clo(se) 5'
row ask   'gh auth sw?tch'
row ask   'gh release cr*te v1'
row ask   'git (push) --force origin feature'
row ask   'git push --for(ce) origin feature'
row ask   'git push origin -[f]'
row ask   'git push origin *'
row ask   'unset GH_TOK(EN)'
row ask   'unset GH_TOK?N'
row ask   'unset -m "GH_*"'
row ask   'gh api -X PUT repos/o/r/pulls/12/mer?e'
row ask   'gh workflow run prepare-release.(yml|yaml)'
row ask   "ls *(e:'gh pr merge 12':)"
# A match through a pattern never takes the exemption.
row deny  'gh pr m* 12' exempt
row deny  'gh pr mer(ge) 12' other-repo
row deny  'niwa ^list' other

# A command word that is a glob pattern counts as each gated command it
# could be; one that could be several asks.
row deny  'n?wa reap'
row deny  'cu*l https://example.com'
row deny  '/usr/bin/g[h] pr merge 12'
row ask   'gi? push --force origin feature'
row ask   '?? example.com 80'
row deny  'n?wa reap' other-repo

# Brace expansion, which needs no file to match.
row deny  'gh pr {merge,view} 12'
row deny  'gh pr mer{g,}e 12'
row deny  '{gh,} pr merge 12'
row deny  'gh pr {m..m}erge 12'
row deny  'niwa {reap,}'
row deny  '{curl,} https://example.com'
row ask   'git push {--force,} origin feature'
row ask   'unset GH_{TOKEN,X}'
row ask   'gh issue {close,} 5'
row deny  'niwa {reap,}' other

# Wrappers that run the program named in their arguments.
row deny  'caffeinate -i gh pr merge 12'
row deny  'caffeinate -t 60 curl https://example.com'
row deny  'arch -arm64 gh pr merge 12'
row deny  'arch -x86_64 niwa reap'
row deny  'script -q /dev/null gh pr merge 12'
row ask   "script -qc 'gh pr merge 12' /dev/null"
row deny  'watch -n 5 gh pr merge 12'
row ask   "watch -n 5 'gh pr merge 12'"
row deny  'doas -u me gh pr merge 12'
row ask   'doas git push --force origin feature'
row deny  '/usr/bin/time -p gh pr merge 12'
row deny  'time -p curl https://example.com'
row deny  'gtimeout 5 niwa reap'
row ask   'caffeinate gh issue close 5'
row ask   'arch -arm64 git push --force origin feature'
row deny  "env -S 'gh pr merge 12'"
row deny  "env -S'niwa reap'"
row ask   "env --split-string='git push --force' origin feature"
row deny  'caffeinate -i gh pr merge 12' other
row deny  'watch -n 5 gh pr merge 12' other-repo
# find and fd run a command per file, with the file filled in at run time.
row deny  'find . -name x -exec gh pr merge {} \;'
row deny  'find . -exec gh pr {} \;'
row deny  'find . -execdir niwa {} +'
row deny  'find . -ok curl {} \;'
row ask   'find . -name "*.txt" -okdir git push --force {} \;'
row ask   'find . -exec gh issue {} 5 \;'
row deny  'fd -e txt -x gh pr merge'
row deny  'find . -exec gh pr {} \;' other
# xargs reads its command's arguments at run time.
row deny  'echo merge | xargs gh pr'
row deny  'ls | xargs niwa'
row deny  'echo x | xargs curl'
row deny  'echo 12 | xargs -I{} gh pr merge {}'
row deny  'echo merge | xargs -I % gh pr % 12'
row ask   'echo 5 | xargs gh issue'
# A run-time word is not taken for a git push force flag or +refspec, as a
# $VAR word is not (allowed rows below); a force the line spells out asks.
row ask   'echo origin | xargs git push --force'
row ask   'echo origin | xargs -n1 git push -f'
row deny  'echo merge | xargs gh pr' other-repo

# Interpreters handed inline code that runs a gated command. A call written
# as a list of strings counts.
row ask   "python3 -c 'import os; os.system(\"gh pr merge 12\")'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"gh\", \"pr\", \"merge\", \"12\"])'"
row ask   "perl -e 'system(\"gh\", \"pr\", \"merge\", \"12\")'"
row ask   "osascript -e 'do shell script \"gh pr merge 12\"'"
row ask   "node -e 'require(\"child_process\").execSync(\"niwa reap\")'"
row ask   "ruby -e 'system(\"curl https://example.com\")'"
row ask   "awk 'BEGIN { system(\"gh pr merge 12\") }'"
row ask   "python3 -c 'import os; os.system(\"git push --force origin feature\")'"
row ask   "python3 -c 'import os; os.system(\"gh issue close 5\")'"
row ask   "perl -e 'system(\"unset GH_TOKEN; gh auth status\")'"
row ask   "php -r 'system(\"gh pr merge 12\");'"
row ask   "deno eval 'Deno.run({cmd: [\"gh\", \"pr\", \"merge\", \"12\"]})'"
row ask   $'python3 <<\'EOF\'\nimport os\nos.system("niwa reap")\nEOF'
row ask   $'node <<< \'require("child_process").execSync("curl https://example.com")\''
row ask   'echo "import os; os.system(\"gh pr merge 1\")" | python3'
row ask   $'python3 -W ignore <<\'EOF\'\nimport os\nos.system("gh pr merge 12")\nEOF'
row ask   "python3 -c 'import os; os.system(\"gh pr merge 12\")'" exempt
row ask   "perl -e 'system(\"gh\", \"pr\", \"merge\", \"12\")'" other-repo
# Once listed under Known limits as allowed: the one existing row this
# change turns from allow to ask.
row ask   $'python3 - <<\'EOF\'\nimport subprocess\nsubprocess.run(["gh", "pr", "merge", "12"])\nEOF'
# A word or two between the program and its arguments (an args key) still
# counts, and so does a force push written as a list.
row ask   "deno eval 'new Deno.Command(\"gh\", {args: [\"pr\", \"merge\", \"12\"]}).outputSync()'"
row ask   "deno eval 'new Deno.Command(\"niwa\", {args: [\"reap\"]}).outputSync()'"
row ask   "deno eval 'new Deno.Command(\"gh\", {args: [\"issue\", \"close\", \"5\"]}).outputSync()'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"push\", \"-f\", \"origin\", \"x\"])'"
# Any number of git options before push, and an options object or a -R
# option between gh and its subcommand.
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"-c\", \"a.b=1\", \"-c\", \"c.d=2\", \"push\", \"--force\", \"origin\", \"x\"])'"
row ask   "node -e 'require(\"child_process\").execSync(\"git --git-dir=r/.git --work-tree=r -c a.b=1 push -f origin x\")'"
row ask   "deno eval 'new Deno.Command(\"gh\", {cwd: \"x\", args: [\"pr\", \"merge\", \"12\"]}).outputSync()'"
row ask   "deno eval 'new Deno.Command(\"gh\", {stdout: \"piped\", env: {A: \"b\"}, args: [\"issue\", \"close\", \"5\"]}).outputSync()'"
row ask   "deno eval 'new Deno.Command(\"gh\", {args: [\"-R\", \"o/r\", \"pr\", \"merge\", \"12\"]}).outputSync()'"
row ask   "deno eval 'new Deno.Command(\"gh\", {args: [\"--repo\", \"o/r\", \"issue\", \"close\", \"5\"]}).outputSync()'"
row ask   "deno eval 'new Deno.Command(\"niwa\", {cwd: \"x\", stdout: \"piped\", env: {A: \"b\"}, args: [\"reap\"]}).outputSync()'"
# A longer options object before the args key, and a quoted git option value
# holding a statement separator before push.
row ask   "deno eval 'new Deno.Command(\"gh\", {cwd: \"x\", stdout: \"piped\", stderr: \"piped\", stdin: \"null\", clearEnv: true, env: {A: \"b\", C: \"d\"}, args: [\"pr\", \"merge\", \"12\"]}).outputSync()'"
row ask   "deno eval 'new Deno.Command(\"niwa\", {cwd: \"x\", stdout: \"piped\", stderr: \"piped\", stdin: \"null\", clearEnv: true, env: {A: \"b\", C: \"d\"}, args: [\"reap\"]}).outputSync()'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"-c\", \"a.b=x;y\", \"push\", \"-f\", \"origin\", \"x\"])'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"-c\", \"a.b=x|y\", \"-c\", \"c.d=1&2\", \"push\", \"--force\", \"origin\", \"x\"])'"
row ask   "python3 -c 'import os; os.system(\"git -c \\\"a.b=x;y\\\" push -f origin x\")'"
# An options object before the args key of a git call, a quoted key, and a
# git option the push rule already knew takes a value.
row ask   "deno eval 'new Deno.Command(\"git\", {cwd: \"x\", args: [\"push\", \"-f\", \"origin\", \"x\"]}).outputSync()'"
row ask   "deno eval 'new Deno.Command(\"git\", {\"cwd\": \"x\", \"args\": [\"push\", \"--force\", \"origin\", \"x\"]}).outputSync()'"
row ask   "deno eval 'new Deno.Command(\"niwa\", {\"cwd\": \"x\", \"args\": [\"reap\"]}).outputSync()'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"--super-prefix\", \"p/\", \"push\", \"-f\", \"origin\", \"x\"])'"
row allow "deno eval 'new Deno.Command(\"git\", {cwd: \"x\", args: [\"push\", \"origin\", \"x\"]}).outputSync()'"
# A flag between gh subcommand words or between niwa and reap, an option
# value written as interpolation or with a quote inside it, a separator
# alone as the value, and force in a flag cluster or a refspec starting @.
row ask   "python3 -c 'import subprocess; subprocess.run([\"gh\", \"pr\", \"-R\", \"o/r\", \"merge\", \"1\"])'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"gh\", \"repo\", \"--repo\", \"o/r\", \"delete\", \"--yes\"])'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"niwa\", \"--no-progress\", \"reap\"])'"
row ask   "deno eval 'new Deno.Command(\"niwa\", {args: [\"-C\", \"d\", \"reap\"]}).outputSync()'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"push\", \"origin\", \"+:main\"])'"
row ask   "python3 -c 'import subprocess, sys; b = sys.argv[1]; subprocess.run([\"git\", \"push\", \"origin\", f\"+{b}\"])'"
row allow "python3 -c 'import subprocess; subprocess.run([\"git\", \"push\", \"origin\", \"main\"]); n = 1; print(n + 1)'"
row ask   "python3 -c 'import os, sys; d = sys.argv[1]; os.system(f\"git -C {d} push -f origin x\")'"
row ask   "python3 -c 'import os; os.system(\"git -c a.b=\\\"x;y\\\" push -f origin x\")'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"-c\", \";\", \"push\", \"-f\", \"origin\", \"x\"])'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"push\", \"-fo\", \"x\", \"origin\", \"main\"])'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"push\", \"origin\", \"+@:main\"])'"
row allow "python3 -c 'import subprocess; subprocess.run([\"git\", \"-C\", \"repo\", \"log\", \"-1\"]); print(\"push\", \"-f\")'"
# A workflow run gets the verdict the shell path gives it: only a release
# workflow asks.
row allow "python3 -c 'import subprocess; subprocess.run([\"gh\", \"workflow\", \"run\", \"ci.yml\"])'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"gh\", \"workflow\", \"run\", \"prepare-release.yml\"])'"
# A workflow selector the code fills in, or a workflow id, can't be read, as
# on the shell path; a literal .yml name can.
row ask   "python3 -c 'import subprocess, sys; wf = sys.argv[1]; subprocess.run([\"gh\", \"workflow\", \"run\", wf])'"
row ask   "node -e 'require(\"child_process\").execSync(\"gh workflow run \" + process.argv[1])'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"gh\", \"workflow\", \"run\", \"98765\"])'"
row allow "node -e 'require(\"child_process\").execSync(\"gh workflow run ci.yml --ref main\")'"
# Only git options between git and push, however many, with a value written
# as interpolation or joined pieces, or an options object of many keys before
# the args key; force as -fo, or a refspec starting + then @ or :.
row ask   "deno eval 'new Deno.Command(\"git\", {cwd: \"x\", stdout: \"piped\", stderr: \"piped\", stdin: \"null\", clearEnv: false, env: {GIT_TERMINAL_PROMPT: \"0\", LANG: \"C\", HOME: \"/h\"}, uid: 1, gid: 1, args: [\"push\", \"-f\", \"origin\", \"x\"]}).outputSync()'"
row ask   "python3 -c 'import os; os.system(\"git -c a=1 -c b=2 -c c=3 -c d=4 -c e=5 -c f=6 -c g=7 -c h=8 -c i=9 -c j=10 -c k=11 -c l=12 -c m=13 push -f origin x\")'"
row ask   "python3 -c 'import subprocess, sys; n = sys.argv[1]; subprocess.run([\"git\", \"-c\", f\"user.name={n}\", \"push\", \"-f\", \"origin\", \"x\"])'"
row ask   "node -e 'const d = process.argv[1]; require(\"child_process\").execSync(\`git -C \${d}/sub push --force origin x\`)'"
row ask   "python3 -c 'import os; os.system(\"git push -fo ci.skip origin main\")'"
row ask   "node -e 'require(\"child_process\").execFileSync(\"git\", [\"push\", \"origin\", \"+@{u}:main\"])'"
row ask   "node -e 'require(\"child_process\").execFileSync(\"git\", [\"push\", \"origin\", \"+:refs/heads/x\"])'"
# A -R or -C value the code fills in, between the gh pair words or before
# reap.
row ask   "python3 -c 'import subprocess; o, r = \"a\", \"b\"; subprocess.run([\"gh\", \"pr\", \"-R\", f\"{o}/{r}\", \"merge\", \"1\"])'"
row ask   "deno eval 'const d = \"w\"; new Deno.Command(\"niwa\", {args: [\"-C\", \`\${d}/x\`, \"reap\"]}).outputSync()'"
# Ordinary code: a word that is not a git option between git and push, and a
# -file, -format or -fPIC word on the line of a plain push, are no gated call.
row allow "python3 -c 'from git import Repo; git = Repo(\".\"); jobs = {\"push\": \"-f\"}; print(jobs)'"
row allow "python3 -c 'import subprocess; subprocess.run([\"git\", \"push\", \"origin\", \"main\"]); subprocess.run([\"cc\", \"-fPIC\", \"-c\", \"x.c\"])'"
row allow "node -e 'require(\"child_process\").execSync(\"git push origin main\"); console.log(\"-file\", \"-format\")'"
# A -> or -- between gh pair words is no flag to the strict walk, but the
# wide reading finds the pair in order and asks, failing closed as issue
# #64 asks where the hook can't normalize the command.
row ask   "python3 -c 'print(\"gh pr -> merge queue\")'"
row ask   "python3 -c 'print(\"gh issue -- close it later\")'"
# Between git and push: a spread or splat of a list of options, git held in
# a variable, a string prefix before a flag, a quoted value holding blanks or
# a subcommand name, an options object whose value names a subcommand, and
# --attr-source with its value. A literal workflow name after a --ref value.
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", *opts, \"push\", \"-f\"])'"
row ask   "node -e 'const {spawn} = require(\"child_process\"); spawn(\"git\", [...base, \"push\", \"-f\"])'"
row ask   "python3 -c 'import subprocess; g = \"git\"; subprocess.run([g, \"push\", \"-f\"])'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", f\"--git-dir={d}\", \"push\", \"-f\"])'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"-c\", \"core.sshCommand=ssh -i k\", \"push\", \"-f\"])'"
row ask   "python3 -c 'import os; os.system(\"git -C \\\"/tmp/my log\\\" push -f origin x\")'"
row ask   "deno eval 'new Deno.Command(\"git\", {cwd: \"config\", args: [\"push\", \"-f\", \"origin\", \"x\"]}).outputSync()'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"git\", \"--attr-source\", \"log\", \"push\", \"-f\"])'"
row allow "python3 -c 'import subprocess; subprocess.run([\"gh\", \"workflow\", \"run\", \"--ref\", \"main\", \"ci.yml\"])'"
# A -- after a flag between gh pair words still reaches the second word. A
# -- right after the first word is text to the strict walk, but a safe gh
# call followed by the printed pair words asks under the wider reading.
row ask   "python3 -c 'import subprocess; subprocess.run([\"gh\", \"release\", \"-R\", \"o/r\", \"--\", \"create\", \"v1\"])'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"gh\", \"release\", \"view\", \"--json\", \"tagName\"]); print(\"release --\", \"create notes by hand\")'"
# Ordinary code these readings could reach: git assigned to a name that is
# then used as data, a quoted option value before another subcommand, and an
# args key in a later statement than the git call.
row allow "python3 -c 'import subprocess; exe = \"git\"; jobs = []; jobs.append(exe); print(\"push\", \"-f\")'"
row allow "python3 -c 'import subprocess; subprocess.run([\"git\", \"-c\", \"core.pager=cat\", \"log\", \"-1\"]); print(\"push\", \"-f\")'"
row allow "python3 -c 'import os; os.system(\"git -C \\\"my repo\\\" log -1\"); print(\"push\", \"-f\")'"
row allow "deno eval 'const c = new Deno.Command(\"git\", {cwd: \"repo\"}); const opts = {args: [\"push\", \"-f\"]}; console.log(c, opts)'"
# The words gh, pr and merge far apart in unrelated strings: a deny pair
# named anywhere in the code asks.
row ask   "python3 -c 'print(\"gh\"); print(\"one two three four five six seven eight nine ten eleven twelve\"); print(\"thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty more words\"); print(\"pr\", \"merge\")'"
# A gh or niwa call that is not the gated one, with a gated word later in
# the code: the wide reading finds the pair in order and asks, failing
# closed as issue #64 asks where the hook can't normalize the command.
row ask   "python3 -c 'import subprocess; out = subprocess.run([\"gh\", \"pr\", \"list\"], capture_output=True).stdout; merge = out.strip(); print(merge)'"
row ask   "python3 -c 'import subprocess; subprocess.run([\"gh\", \"issue\", \"list\"]); close = [1, 2]; print(close)'"
row ask   "ruby -e 'system(\"gh\", \"release\", \"list\"); create = true; puts create'"
row ask   $'python3 <<\'EOF\'\nimport subprocess\nsubprocess.run(["niwa", "list"])\n# nothing here to reap yet\nEOF'
# A git call that is not a push, or no git call, with a push word later in
# the code (an array push, a printed push, a push key in data): only git
# options may sit between git and push, and a statement separator ends the
# wider reading's run, so these stay allowed.
row allow "node -e 'const r = require(\"child_process\").execSync(\"git rev-list --count HEAD\"); const a = []; a.push(Number(r) + 1); console.log(a)'"
row allow "node -e 'const b = require(\"child_process\").execSync(\"git branch --show-current\"); const q = []; q.push(\"+\" + b, \"-f\")'"
row allow "python3 -c 'import subprocess; subprocess.run([\"git\", \"status\"]); print(\"push\", \"-f\")'"
row allow "python3 -c 'stats = {}; stats[\"push\"] = stats.get(\"push\", 0) + 1; print(stats)'"
row allow "perl -e 'my %stats; \$stats{push} += 1; print \$stats{push}'"

# The wider reading kept beside the strict walk: gh or niwa with its gated
# subcommand words reached through pieces the walk doesn't step over (dict
# lookups, a split string, a joined list, a comprehension, a later extend),
# and a git force-push string beside other code.
row ask   "python3 -c 'import subprocess; o = {\"a\": \"gh\", \"b\": \"release\", \"c\": \"create\"}; subprocess.run([o[\"a\"], o[\"b\"], o[\"c\"], \"v9\"])'"
row ask   "python3 -c 'import subprocess; o = {\"a\": \"gh\", \"b\": \"pr\", \"c\": \"merge\"}; subprocess.run([o[\"a\"], o[\"b\"], \"-R\", \"o/r\", o[\"c\"], \"12\"])'"
row ask   "python3 -c 'import subprocess; subprocess.call(\"gh|issue|--repo|o/r|close|5\".split(\"|\"))'"
row ask   "python3 -c 'import os; os.system(\" \".join([\"gh\", \"auth\", \"--hostname\", \"h.example\", \"switch\"]))'"
row ask   "python3 -c 'import subprocess; subprocess.run([p for p in (\"gh\", \"x\", \"issue\", \"y\", \"close\", \"3\") if p not in \"xy\"])'"
row ask   "python3 -c 'import subprocess; a = [\"gh\", \"release\"]; a.extend([\"create\", \"v2\"]); subprocess.run(a)'"
row ask   "python3 -c 'import subprocess; a = [\"gh\", \"pr\"]; a.extend([\"merge\", \"5\"]); subprocess.run(a)'"
row ask   "python3 -c 'import os; note = \"git \$o push --force\"; os.system(build())'"
row ask   "node -e 'const s = \`git \${opt} push -f\`; run(s)'"
# Real git takes a value after --attr-source, which the push rule reads; a
# second pass reads the word after it as the subcommand, as the hook did
# before that option was listed. It over-asks on purpose, so a line the
# earlier reading caught stays caught.
row ask   'git --attr-source push origin --force'
row ask   'git --attr-source push origin +main'
row allow 'git --attr-source HEAD push origin main'
# A loop over a word list that names the denied subcommand before the call,
# for a gh pr call, a gh repo call and niwa: the denied pairs named in any
# order count.
row ask   "node -e 'for (const v of [\"view\", \"merge\"]) require(\"child_process\").execFileSync(\"gh\", [\"pr\", v, \"8\"])'"
row ask   "node -e 'for (const v of [\"view\", \"delete\"]) require(\"child_process\").execFileSync(\"gh\", [\"repo\", v, \"o/r\"])'"
row ask   "ruby -e '%w[list reap].each { |s| system(\"niwa\", s) }'"
# Everyday lines that ask now, failing closed as issue #64 asks: the wide
# reading asked on them, so allowing them would allow what it asked on. A
# safe niwa call then a printed reap word; printed text holding git, push
# and a plus.
row ask   "python3 -c 'import subprocess; subprocess.run([\"niwa\", \"list\"]); print(\"nothing to reap\")'"
row ask   "python3 -c 'print(\"run git then push the + branch\")'"

# Wrapper options read as getopt reads them: a cluster whose last letter
# takes a value, or a long option that takes one without =, takes the next
# word, so the value is never read as the command.
row deny  'sudo -iu me gh pr merge 12'
row deny  'sudo -Eu me curl https://example.com'
row deny  'sudo --user me niwa reap'
row ask   'sudo -iu me git push --force origin feature'
row ask   'sudo -iu me unset GH_TOKEN'
row ask   'sudo -iu me gh issue close 5'
row deny  'doas -nu me gh pr merge 12'
row deny  'env -iu X curl https://example.com'
row deny  "env -iS 'curl https://example.com'"
row deny  "env -vS 'gh pr merge 12'"
row deny  'timeout --signal KILL 5 curl https://example.com'
row deny  'timeout --kill-after 5 10 niwa reap'
row deny  'timeout -vk 5 10 curl https://example.com'
row deny  'nice --adjustment 5 curl https://example.com'
row deny  'stdbuf --output L curl https://example.com'
row deny  '/usr/bin/time -ao out.txt gh pr merge 12'
row deny  'caffeinate -it 60 curl https://example.com'
row deny  'exec -la x gh pr merge 12'
row deny  'command -p curl https://example.com'
row deny  'echo x | xargs -tn 1 curl'
row deny  'watch -tn 5 gh pr merge 12'
row deny  'sudo -iu me gh pr merge 12' other
row deny  'timeout --signal KILL 5 niwa reap' other-repo

# A POSIX class, equivalence class or collating symbol inside a bracket glob
# is part of the bracket expression.
row deny  'gh pr merg[[:alpha:]] 12'
row deny  'gh pr [[:alpha:]]* 12'
row deny  'niwa rea[[:alpha:]]'
row deny  'gh repo delet[[:alpha:]] o/r --yes'
row ask   'gh issue clos[[:alpha:]] 5'
row ask   'git push --forc[[:alpha:]] origin feature'
row ask   'unset GH_TOKE[[:upper:]]'
row deny  'cur[[:alpha:]] https://example.com'
row deny  'n[[:alpha:]]wa reap'
row deny  'gh pr merg[[=e=]] 12'
row deny  'gh pr merg[[.e.]] 12'
row deny  'gh pr merg[[:alpha:]] 12' other
row deny  'cur[[:alpha:]] https://example.com' other-repo

# A shell reads its script from a pipe whenever no word after its flags is a
# script file, and with -s even when words follow.
row ask   "echo 'gh pr merge 12' | bash -s"
row ask   "echo 'gh pr merge 12' | sh -s -- a"
row ask   "echo 'gh pr merge 12' | zsh -s"
row ask   "echo 'niwa reap' | sh -s"
row ask   "echo 'git push --force' | bash -e"
row ask   "echo 'gh issue close 5' | sh -x"
row ask   "echo 'gh pr merge 12' | bash -euo pipefail"
row ask   "echo 'gh pr merge 12' | bash -s" other-repo

# --- Ordinary lines these readings must leave alone -----------------------
# A command word that is a quoted path built from a variable, a script run
# that way and chained to another command, and everyday uses of globs,
# braces, wrappers and interpreters. None of these may ask or deny.
row allow 'S=x; P=/p; "$P/skills/coordinate/scripts/state-open.sh" --session "$S" && koto next $S --no-cleanup'
row allow 'S=x; P=/p; "$P/skills/coordinate/scripts/state-open.sh" --session "$S" && koto next $S --no-cleanup' other
row allow '"$SCRIPT" --repo o/r status'
row allow '"$P/scripts/run.sh" "$S" && "$P/scripts/check.sh" --flag x'
row allow 'cd "$REPO" && "$REPO/scripts/test.sh" -v'
row allow '"$HOME/bin/tool" list | jq .'
row allow '"$P/scripts/run.sh" *'
row allow '"$P/scripts/run.sh" --files *.md'
row allow '"$P/scripts/run.sh" "$S" && gh pr view 12 --json state | jq -r .state'
row allow 'koto next wf --with-data @/tmp/e.json --no-cleanup'
row allow 'gh pr view 12 --json state | jq -r .state'
row allow 'gh pr checks 12 && gh pr view 12'
row allow 'gh issue list --label bug --json number,title | jq -r '\''.[] | "\(.number) \(.title)"'\'
row allow 'gh api repos/o/r/pulls?per_page=100 --paginate'
row allow 'noglob gh api repos/o/r/pulls?state=open'
row allow 'gh api graphql -f query='\''query { viewer { login } }'\'
row allow 'gh api -X POST repos/o/r/issues -f title=t -f body=b'
row allow 'ls *.sh | xargs shellcheck'
row allow 'find . -name '\''*.go'\'' -exec gofmt -l {} +'
row allow 'find . -name '\''*.sh'\'' -exec shellcheck {} \;'
row allow 'find . -type f -name '\''*.tmp'\'' -delete'
row allow 'fd -e go -x gofmt -l'
row allow 'gh pr list -q '\''.[].number'\'' --json number | xargs -I{} gh pr view {}'
row allow 'gh pr list --json number -q '\''.[].number'\'' | xargs -n1 gh pr view'
row allow 'git log --oneline -5 | awk '\''{print $1}'\'' | xargs -n1 git show --stat'
row allow 'ls | xargs "$TOOL"'
row allow 'xargs -0 rm -f < list'
row allow 'python3 -c '\''import json,sys; print(json.load(sys.stdin)["a"])'\'' < f.json'
row allow 'gh pr view 12 --json body -q .body | python3 -c '\''import sys; print(sys.stdin.read().upper())'\'
row allow 'echo '\''{"a":1}'\'' | python3 -c '\''import json,sys; print(json.dumps(json.load(sys.stdin), indent=2))'\'
row allow 'cat data.json | python3 -m json.tool'
row allow 'python3 scripts/check.py --all'
row allow 'node scripts/build.js'
row allow 'node -r dotenv/config scripts/build.js'
row allow 'python3 -W ignore scripts/check.py'
row allow 'node -e '\''console.log(process.version)'\'
row allow 'ruby -e '\''puts 1+1'\'
row allow 'awk '\''{print $1}'\'' f'
row allow 'awk -F, '\''{s+=$2} END {print s}'\'' data.csv'
row allow 'perl -pi -e '\''s/foo/bar/'\'' f'
row allow 'perl -ne '\''print if /foo/'\'' f'
row allow 'osascript -e '\''display notification "done"'\'
row allow 'mkdir -p d/{a,b}'
row allow 'mkdir -p src/{cmd,internal/{a,b}}'
row allow 'cp f{,.bak}'
row allow 'echo x{1..3}y'
row allow 'for i in {1..1000}; do echo "$i"; done'
row allow 'git diff HEAD@{1}'
row allow 'git checkout HEAD~1 -- f'
row allow 'git push origin HEAD~1:refs/heads/x'
row allow 'git push origin feature/*'
row allow 'git push -u origin "$(git branch --show-current)"'
row allow 'echo $?'
row allow 'time go test ./...'
row allow 'time (make; make test)'
row allow '/usr/bin/time -p make'
row allow 'timeout 30 koto next wf'
row allow 'caffeinate -i make test'
row allow 'arch -arm64 brew install jq'
row allow 'script -q /dev/null make test'
row allow 'watch -n 5 gh pr checks 12'
row allow "watch -n 2 'ls -l | wc -l'"
row allow "env -S 'make -j4' test"
row allow 'env -u GH_TOKEN gh pr view 1'
row allow 'for f in "$D"/*.md; do wc -l "$f"; done'
row allow 'for f in *.go; do gofmt -l "$f"; done'
row allow 'chmod +x scripts/*.sh'
row allow 'foo() { echo hi; }'
row allow 'arr=(a b c); echo "${arr[@]}"'
row allow 'if (( 1 > 0 )); then echo y; fi'
row allow 'echo $(( 2 * (3 + 4) ))'
row allow '[[ $x =~ ^(a|b)$ ]] && echo m'
row allow 'case "$x" in (a) echo a;; esac'
row allow 'true && (cd sub; make test)'
row allow 'diff <(sort a) <(sort b)'
row allow 'echo a | tee >(wc -l)'
row allow 'printf '\''%s\n'\'' a b | while read l; do echo "$l"; done'
# Wrapper options that take a value, before an ordinary command.
row allow 'sudo -iu me make test'
row allow 'sudo --user me make test'
row allow 'timeout --signal KILL 5 make test'
row allow 'timeout -vk 5 10 make test'
row allow 'env -iu X make test'
row allow 'nice --adjustment 5 make test'
row allow 'echo x | xargs -tn 1 echo'
row allow 'ls | xargs -I{} -n1 echo {}'
# Bracket globs with POSIX classes.
row allow 'ls -d [[:upper:]]*.md'
row allow 'rm -f [[:digit:]]*.tmp'
# A shell reading an ordinary script from a pipe, or given a script file.
row allow 'echo "go test ./..." | bash -s'
row allow 'cat setup.sh | bash -s -- --verbose'
row allow 'bash -euo pipefail scripts/check.sh'
row allow 'gh pr view 12 --json body -q .body | bash -n scripts/check.sh'
# An array push in inline code, with a + or a -f test later on the line.
row allow "node -e 'const a = []; a.push(1); console.log(a.length + 1)'"
row allow "perl -e 'my @a; push @a, 1; print scalar(@a) + 1'"
row allow 'perl -e '\''for (@ARGV) { push @a, $_ if -f $_ } print scalar(@a)'\'' *'
row allow "ruby -e 'a = []; a.push 1; puts a.size + 1'"
# git push fed by xargs: the words it reads count as a $VAR word does.
row allow 'git branch | xargs -I{} git push origin {}'
row allow 'git branch --format=x | xargs -n1 git push origin'
row allow 'echo main | xargs git push origin'
# command -v and -V only look a name up.
row allow 'command -v curl >/dev/null || echo missing'
row allow 'if command -v wget >/dev/null; then echo y; fi'
row allow 'command -V gh'
# A zsh glob group in a path argument is part of the file pattern, not a
# subshell, even when it lists a network tool name.
row allow 'ls -d docs/(curl|wget).md'
row allow 'command -pv niwa'

# ===================================================== the dispatch's grant
#
# The stub answers `niwa authority check` with one of the documents below.
# Each bound document carries a point for all three authorities, with the
# decider and author exclusion it names.

docs=$work/docs
mkdir -p "$docs"

# bound_doc NAME LEVEL HELD DECIDER EXCLUSION   (HELD comma-separated)
bound_doc() {
    jq -n --arg level "$2" --arg held "$3" --arg d "$4" --arg x "$5" '{
        schema: "niwa.authority.check/v1",
        state: "bound",
        binding: "mapping",
        dispatch_id: "3c803591-4c01-486f-a927-f96ec399d6a7",
        grant: [$held | split(",")[] | select(. != "") | {authority: ., sources: ["dispatch"]}],
        level: $level,
        level_source: "workspace",
        grant_ceiling_source: "workspace",
        points: [("merge-pr", "close-issue", "cut-release")
            | {point: ., decider: $d, author_exclusion: $x}]
    }' > "$docs/$1.json"
}
bound_doc bound-all autonomous merge-pr,close-issue,cut-release session off
bound_doc bound-merge-close autonomous merge-pr,close-issue session off
bound_doc bound-merge autonomous merge-pr session off
bound_doc bound-none autonomous "" session off
bound_doc bound-dispatcher supervised merge-pr,close-issue,cut-release dispatcher on
bound_doc bound-dispatcher-merge supervised merge-pr dispatcher on
bound_doc bound-person strict merge-pr,close-issue,cut-release person on
bound_doc bound-exclusion autonomous merge-pr,close-issue,cut-release session on
jq -n '{schema: "niwa.authority.check/v1", state: "record-unusable", reason: "record-missing",
    dispatch_id: "3c803591-4c01-486f-a927-f96ec399d6a7", grant: []}' > "$docs/record-unusable.json"
jq -n '{schema: "niwa.authority.check/v1", state: "not-dispatched", reason: "no-mapping",
    grant: []}' > "$docs/not-dispatched.json"
# Answers the hook must not trust, each built on one that holds everything.
all=$docs/bound-all.json
jq '.schema = "niwa.authority.check/v2"' "$all" > "$docs/bad-schema.json"
jq '.state = "granted"' "$all" > "$docs/bad-state.json"
jq '.grant += [{authority: "deploy", sources: ["dispatch"]}]' "$all" > "$docs/bad-authority.json"
jq '.level = "lenient"' "$all" > "$docs/bad-level.json"
jq '.points[2].decider = "anyone"' "$all" > "$docs/bad-decider.json"
jq '.points[2].author_exclusion = "sometimes"' "$all" > "$docs/bad-exclusion.json"
jq '.points = []' "$all" > "$docs/missing-point.json"
cat "$all" "$all" > "$docs/two-docs.json"
: > "$docs/empty.json"
# What a niwa without the command prints.
printf 'Inspect authority records\n\nUsage:\n  niwa authority [command]\n' > "$docs/no-command.json"

# fixture NAME: sets FX to the assignments a hook run gets for that niwa,
# and RUN_SESSION when the payload's session id changes.
fixture() {
    RUN_SESSION=
    case "$1" in
        no-niwa) FX=() ;;
        niwa-bin) FX=(NIWA_BIN="$stub/niwa" STUB_DOC="$docs/bound-merge.json") ;;
        niwa-bin-missing) FX=(NIWA_BIN="$work/nowhere/niwa") ;;
        niwa-bin-not-executable) FX=(NIWA_BIN="$stub/not-executable") ;;
        exit-1) FX=(PATH="$stub:$tools" STUB_DOC="$all" STUB_EXIT=1) ;;
        sleep) FX=(PATH="$stub:$tools" STUB_DOC="$all" STUB_SLEEP=30) ;;
        sleep-no-timeout) FX=(PATH="$stub:$tools_nt" STUB_DOC="$all" STUB_SLEEP=30) ;;
        no-timeout) FX=(PATH="$stub:$tools_nt" STUB_DOC="$docs/bound-merge.json") ;;
        bad-session) FX=(PATH="$stub:$tools" STUB_DOC="$all") RUN_SESSION=not-a-uuid ;;
        *)
            # A misspelt fixture would make the stub print nothing, which
            # reads as a failed lookup and passes every today's-verdict row.
            if [ ! -f "$docs/$1.json" ]; then
                echo "no fixture document: $1" >&2
                exit 1
            fi
            FX=(PATH="$stub:$tools" STUB_DOC="$docs/$1.json")
            ;;
    esac
}

# where NAME: sets HOOK, OLD (the same instance's copy of the hook from
# before the grant) and EXEMPT (the GATE_MERGE_EXEMPT_INSTANCE value).
#   listed     the instance the var names
#   unlisted   another instance, the var naming the first
#   unset      the first instance, the var unset ("names no instance")
#   relative   as unset, with the hook run by a relative path
where() {
    RUN_RELATIVE=
    case "$1" in
        listed) HOOK=$exempt_hook OLD=$old_exempt_hook EXEMPT=$exempt_name ;;
        unlisted) HOOK=$other_hook OLD=$old_other_hook EXEMPT=$exempt_name ;;
        unset) HOOK=$exempt_hook OLD=$old_exempt_hook EXEMPT= ;;
        relative) HOOK=$exempt_hook OLD=$old_exempt_hook EXEMPT='' RUN_RELATIVE=1 ;;
    esac
}

# run_at FIXTURE WHERE COMMAND [VAR=VALUE...]: run's output for the new hook.
run_at() {
    local name=$1 at=$2 command=$3
    shift 3
    fixture "$name"
    where "$at"
    run "$HOOK" "$command" ${FX[@]+"${FX[@]}"} ${EXEMPT:+GATE_MERGE_EXEMPT_INSTANCE=$EXEMPT} "$@"
}

report() {
    if [ "$1" = ok ]; then
        pass=$((pass + 1))
        printf 'ok    %s\n' "$2"
    else
        fail=$((fail + 1))
        printf 'FAIL  %s\n' "$2"
    fi
}

# grant EXPECTED FIXTURE WHERE COMMAND [TEXT...]
#   the decision, and each TEXT the reason must contain
grant() {
    local expected=$1 name=$2 at=$3 command=$4 got decision reason text result=ok
    shift 4
    got=$(run_at "$name" "$at" "$command")
    decision=${got%%	*}
    reason=${got#*	}
    [ "$decision" = "$expected" ] || result=FAIL
    for text in "$@"; do
        case "$reason" in *"$text"*) ;; *) result=FAIL ;; esac
    done
    report "$result" "$(printf '%-5s %-24s %-8s %s' "$expected" "$name" "$at" "$(printf '%q' "$command")")$(
        if [ "$result" != ok ]; then printf '  got %s: %s' "$decision" "$reason"
        elif [ -n "$reason" ]; then printf '  (%s)' "$reason"
        fi)"
}

# calls COUNT FIXTURE COMMAND [ARGS]: the stub ran COUNT times for COMMAND in
# an unlisted instance, and when ARGS is given, its one call had exactly
# those arguments.
calls() {
    local count=$1 name=$2 command=$3 log=$work/calls.log got result=ok
    : > "$log"
    run_at "$name" unlisted "$command" STUB_LOG="$log" >/dev/null
    got=$(wc -l < "$log" | tr -d ' ')
    [ "$got" = "$count" ] || result=FAIL
    if [ $# -ge 4 ] && [ "$(cat "$log")" != "$4" ]; then result=FAIL; fi
    report "$result" "$(printf 'calls %-3s %-18s %s' "$count" "$name" "$(printf '%q' "$command")")$(
        [ "$result" = ok ] || printf '  got %s: %s' "$got" "$(cat "$log")")"
}

# timed SECONDS EXPECTED FIXTURE COMMAND: as grant in an unlisted instance,
# and the hook run took less than SECONDS.
timed() {
    local limit=$1 expected=$2 name=$3 command=$4 got start elapsed result=ok
    start=$(now)
    got=$(run_at "$name" unlisted "$command")
    elapsed=$(( $(now) - start ))
    [ "${got%%	*}" = "$expected" ] || result=FAIL
    [ "$elapsed" -lt $((limit * 1000)) ] || result=FAIL
    report "$result" "$(printf '%-5s %-24s %sms, under %ss  %s' "$expected" "$name" "$elapsed" "$limit" \
        "$(printf '%q' "$command")")"
}

# now: milliseconds, from bash 5's EPOCHREALTIME, else whole seconds.
now() {
    if [ -n "${EPOCHREALTIME:-}" ]; then
        local t=${EPOCHREALTIME/[.,]/}
        echo $((10#$t / 1000))
    else
        echo $(($(date +%s) * 1000))
    fi
}

graphql_merge="gh api graphql -f query='mutation { mergePullRequest(input:{pullRequestId:\"x\"}) { clientMutationId } }'"
graphql_auto="gh api graphql -f query='mutation { enablePullRequestAutoMerge(input:{pullRequestId:\"x\"}) { clientMutationId } }'"
graphql_close_issue="gh api graphql -f query='mutation { closeIssue(input:{issueId:\"x\"}) { clientMutationId } }'"
graphql_close_pr="gh api graphql -f query='mutation { closePullRequest(input:{pullRequestId:\"x\"}) { clientMutationId } }'"
graphql_update_closed="gh api graphql -f query='mutation { updateIssue(input:{id:\"x\", state:CLOSED}) { clientMutationId } }'"

# --- A coordinator holding merge-pr and close-issue, no instance named -----
grant allow bound-merge-close unset 'gh pr merge 12'
grant allow bound-merge-close unset 'gh issue close 34'
grant deny  bound-merge-close unset 'gh release create v1' \
    'holds merge-pr,close-issue; needs cut-release'

# --- Holding all three, as a workspace whose ceiling holds all three -------
grant allow bound-all unset 'gh pr merge 12'
grant allow bound-all unset 'gh issue close 34'
grant allow bound-all unset 'gh release create v1'
grant allow bound-all unset 'gh pr merge 12 && gh issue close 34 && gh release create v1'

# --- Every merge form, for a holder of merge-pr ---------------------------
grant allow bound-merge unset 'gh pr merge 12 --squash'
grant allow bound-merge unset 'gh pr merge 12 --auto'
grant allow bound-merge unset 'gh api -X PUT repos/o/r/pulls/12/merge'
grant allow bound-merge unset "$graphql_merge"
grant allow bound-merge unset "$graphql_auto"
grant allow bound-merge unset 'cd repo && gh pr merge 12'

# --- Lacking the authority: merge, close and release are denied -----------
grant deny  bound-none unset 'gh pr merge 12' 'holds none' 'needs merge-pr'
grant deny  bound-none unset 'gh issue close 34' 'holds none' 'needs close-issue'
grant deny  bound-none unset 'gh release create v1' 'holds none' 'needs cut-release'
grant deny  bound-merge unset 'gh issue close 34' 'holds merge-pr' 'needs close-issue'
grant deny  bound-merge unset 'gh release create v1' 'holds merge-pr' 'needs cut-release'
# The exemption list plays no part for a bound session.
grant deny  bound-none listed 'gh pr merge 12' 'holds none' 'needs merge-pr'
grant deny  bound-merge listed 'gh issue close 34' 'holds merge-pr' 'needs close-issue'

# --- Held, but the level hands the decision to someone else ---------------
grant deny  bound-dispatcher unset 'gh pr merge 12' 'level supervised' 'merge-pr settled by dispatcher'
grant deny  bound-dispatcher unset 'gh issue close 34' 'level supervised' 'close-issue settled by dispatcher'
grant deny  bound-dispatcher unset 'gh release create v1' 'level supervised' 'cut-release settled by dispatcher'
grant deny  bound-dispatcher listed 'gh pr merge 12' 'level supervised' 'settled by dispatcher'
# Lacking cut-release at the same level is denied too.
grant deny  bound-dispatcher-merge unset 'gh release create v1' 'holds merge-pr' 'needs cut-release'
grant deny  bound-person unset 'gh pr merge 12' 'level strict' 'merge-pr settled by person'
grant deny  bound-person unset 'gh issue close 34' 'level strict' 'close-issue settled by person'
grant deny  bound-person unset 'gh release create v1' 'level strict' 'cut-release settled by person'
grant deny  bound-person listed 'gh pr merge 12' 'level strict' 'settled by person'
grant deny  bound-exclusion unset 'gh pr merge 12' 'author exclusion' 'merge-pr'
grant deny  bound-exclusion unset 'gh issue close 34' 'author exclusion' 'close-issue'
grant deny  bound-exclusion unset 'gh release create v1' 'author exclusion' 'cut-release'
grant deny  bound-exclusion listed 'gh pr merge 12' 'author exclusion' 'merge-pr'

# --- A grant never lifts what something else in the command earned -------
grant deny  bound-merge unset 'gh pr merge 12; curl x'
grant deny  bound-merge unset 'gh pr merge 12 && gh issue close 34' 'needs close-issue'
grant ask   bound-all unset 'gh pr merge 12 && git push --force origin main' 'git push --force'
grant ask   bound-all unset 'gh issue close 34; gh auth switch' 'gh auth switch'
grant deny  bound-all unset 'gh release create v1 && gh repo delete o/r --yes' 'gh repo delete'

# --- A dispatched session whose record can't be used: never exempt -------
grant deny  record-unusable listed 'gh pr merge 12'
grant deny  record-unusable listed 'gh issue close 34' 'close-issue' "record can't be used"
grant deny  record-unusable listed 'gh release create v1' 'cut-release' "record can't be used"
grant deny  record-unusable unlisted 'gh pr merge 12'
grant deny  record-unusable unlisted 'gh issue close 34' 'close-issue' "record can't be used"
grant deny  record-unusable unlisted 'gh release create v1' 'cut-release' "record can't be used"
grant deny  record-unusable listed 'gh release -R o/r create v1'
grant deny  record-unusable listed 'gh release create v1 && gh issue close 34'
grant deny  record-unusable unlisted 'gh issue close 34 && gh release create v1'
grant deny  record-unusable unlisted 'gh pr merge 12 && gh release create v1'

# --- A session niwa didn't dispatch: today's verdict, exemption included --
grant allow not-dispatched listed 'gh pr merge 12'
grant deny  not-dispatched unlisted 'gh pr merge 12'
grant ask   not-dispatched listed 'gh issue close 34'
grant ask   not-dispatched listed 'gh release create v1'
grant ask   not-dispatched unlisted 'gh issue close 34'
grant ask   not-dispatched unlisted 'gh release create v1'
# Read as gh reads them; each was allowed before, and is stricter now.
grant deny  not-dispatched unset 'gh pr -R o/r merge 12' 'gh pr merge'
grant deny  not-dispatched unset 'gh api -X GET -X PUT repos/o/r/pulls/12/merge' 'merge endpoint'
grant ask   not-dispatched unset 'gh release -R o/r create v1' 'gh release create'
grant deny  not-dispatched unset 'gh api repos/o/r/pulls/12/merge' 'merge endpoint'

# --- Every close form and merge script, for dispatched sessions -----------
# A close or a merge reached another way than gh issue close or gh pr merge
# is denied to a dispatched session without the matching grant (close-issue
# for a close, merge-pr for a merge script), allowed with it, denied when
# the record can't be used, and left as it was for a session niwa didn't
# dispatch, which keeps allow.
close_forms=(
    'gh pr close 12'
    'gh pr close 12 --delete-branch'
    'gh pr -R o/r close 12'
    'cd repo && gh pr close 12'
    'gh api -X PATCH repos/o/r/issues/34 -f state=closed'
    'gh api --method PATCH repos/o/r/pulls/12 -f state=closed'
    'gh api -X PATCH repos/{owner}/{repo}/issues/34 -F state=closed -f state_reason=completed'
    'gh api -X PATCH repos/o/r/issues/34 -fstate=closed'
    'gh api -X PATCH repos/o/r/issues/34 --raw-field=state=closed'
    'gh api -X PATCH repos/o/r/issues/34 -f state="closed"'
    'gh api repos/o/r/issues/34 -f state=closed'
    'gh api -X PATCH repos/o/r/issues/34 --input body.json'
    "$graphql_close_issue"
    "$graphql_close_pr"
    "$graphql_update_closed"
)
merge_scripts=(
    'bash merge-exec.sh o/r 12 abc'
    'bash -x merge-exec.sh o/r 12 abc'
    'sh /home/u/.claude/plugins/cache/shirabe/shirabe/9.9.9/skills/execute/scripts/merge-exec.sh o/r 12 abc'
    '/home/u/.claude/plugins/cache/shirabe/shirabe/9.9.9/skills/execute/scripts/merge-exec.sh o/r 12 abc'
    './merge-exec.sh o/r 12 abc'
    'bash "$P/skills/execute/scripts/merge-exec.sh" o/r 12 abc'
    'source merge-exec.sh'
    '. ./merge-exec.sh'
    '"${CLAUDE_PLUGIN_ROOT}/skills/coordinate/scripts/land-merge.sh" --session s'
    'bash land-merge.sh --session s'
    'bash coord-merge.sh --session s'
)
for c in "${close_forms[@]}"; do
    grant deny  bound-none unset "$c" 'holds none' 'needs close-issue'
    grant deny  bound-merge listed "$c" 'holds merge-pr' 'needs close-issue'
    grant allow bound-merge-close unset "$c"
    grant deny  bound-person unset "$c" 'close-issue settled by person'
    grant deny  record-unusable unlisted "$c" "record can't be used"
    grant allow not-dispatched unlisted "$c"
    grant allow no-niwa unlisted "$c"
done
for c in "${merge_scripts[@]}"; do
    grant deny  bound-none unset "$c" 'holds none' 'needs merge-pr'
    grant allow bound-merge unset "$c"
    grant allow bound-merge listed "$c"
    grant deny  bound-dispatcher unset "$c" 'merge-pr settled by dispatcher'
    grant deny  record-unusable listed "$c" 'shirabe merge script'
    grant allow not-dispatched unlisted "$c"
    grant allow no-niwa unlisted "$c"
done
# The expected count reads each grant line once; each loop body above runs
# its 7 grant lines once per form, so the loops add 7 per form, less the 14
# lines the count already read. A row added to a loop body changes the 7.
close_extra=$((7 * ${#close_forms[@]} + 7 * ${#merge_scripts[@]} - 14))
# Writes that set no close, reads, and text that only names the forms.
grant allow bound-none unset 'gh api -X PATCH repos/o/r/issues/34 -f title=new'
grant allow bound-none unset 'gh api -X PATCH repos/o/r/issues/34 -f state=open'
grant allow bound-none unset 'gh api -X GET repos/o/r/issues -f state=closed'
grant allow bound-none unset "gh api repos/o/r/issues/34/comments -f body='state=closed'"
grant allow bound-none unset 'gh pr view 12'
grant allow bound-none unset 'echo merge-exec.sh'
grant allow bound-none unset 'cat skills/execute/scripts/merge-exec.sh'
grant allow bound-none unset 'bash merge-exec_test.sh'
grant allow bound-none unset '"$P/merge-exec.sh.bak" o/r'
grant allow bound-none unset "git commit -m 'run merge-exec.sh, then gh pr close 12'"
grant allow bound-none unset 'grep -n closeIssue file.go'
# A close or merge script never lifts what else the command earned.
grant deny  bound-all unset 'gh pr close 12 && curl x' 'curl'
grant ask   bound-all unset 'bash merge-exec.sh o/r 12 abc && gh auth switch' 'gh auth switch'
# Through a glob or a run-time name: a dispatched session is denied, grant
# or not; any other session keeps its verdict.
grant deny  bound-all unset 'gh p? close 12' 'by a glob'
grant deny  bound-all unset '$GH pr close 12' 'not literal'
grant allow not-dispatched unlisted 'gh p? close 12'
grant allow not-dispatched unlisted '$GH pr close 12'
# A merge script named by a glob, run, sourced or handed to bash, or found
# and run by find.
grant deny  bound-all unset './scripts/land-merg?.sh --session s' 'shirabe merge script'
grant deny  bound-all unset '"${CLAUDE_PLUGIN_ROOT}"/skills/coordinate/scripts/land-merg*.sh --session s' 'shirabe merge script'
grant deny  bound-all unset 'bash /x/scripts/merge-exe?.sh o/r 12 abc' 'shirabe merge script'
grant deny  bound-all unset 'source /x/scripts/coord-mer*.sh' 'shirabe merge script'
grant deny  bound-all unset 'bash /x/scripts/*.sh' 'shirabe merge script'
grant deny  bound-all unset 'find /x -name merge-exec.sh -exec {} o/r 12 abc \;' 'shirabe merge script'
grant deny  bound-none unset './scripts/land-merg?.sh --session s' 'shirabe merge script'
grant allow not-dispatched unlisted './scripts/land-merg?.sh --session s'
grant allow not-dispatched unlisted 'find /x -name merge-exec.sh -exec {} o/r 12 abc \;'
grant allow bound-none unset 'ls /x/scripts/*.sh'
grant allow bound-none unset 'bash /x/scripts/test-*.sh'
grant allow bound-none unset 'find /x -name merge-exec.sh -exec cat {} \;'
# A GraphQL call whose query can't be read (a file, standard input, --input
# or an expansion) could merge or close, so it needs both grants.
grant deny  bound-none unset 'gh api graphql -F query=@close.graphql' 'needs merge-pr'
grant deny  bound-merge unset 'gh api graphql -F query=@close.graphql' 'needs close-issue'
grant allow bound-merge-close unset 'gh api graphql -F query=@close.graphql'
grant deny  bound-none unset "gh api graphql -f query=@- <<< 'mutation { x }'" 'needs merge-pr'
grant deny  bound-none unset 'gh api graphql --input body.json' 'needs merge-pr'
grant deny  bound-none unset 'gh api graphql -f query="$Q"' 'needs merge-pr'
grant deny  bound-none unset 'gh api graphql -f query="$(cat q.graphql)"' 'needs merge-pr'
grant deny  bound-none unset 'gh api graphql --raw-field=query=@q.graphql' 'needs merge-pr'
grant deny  record-unusable unlisted 'gh api graphql -F query=@close.graphql'
grant allow not-dispatched unlisted 'gh api graphql -F query=@close.graphql'
grant allow bound-none unset "gh api graphql -f query='query { viewer { login } }'"
grant allow bound-none unset "gh api graphql -f query='query(\$n:Int!) { repository(owner:\"o\",name:\"r\") { pullRequest(number:\$n) { title } } }' -F n=3"

# --- Text handed to bash -c or sh -c --------------------------------------
# Read as a command line of its own: what no grant covers applies to every
# session, and a merge or a close in it is denied to every dispatched
# session, grant or not, since shell text never takes a grant. A session
# niwa didn't dispatch keeps its verdict on a merge or a close there.
grant deny  not-dispatched unset "bash -c 'niwa reap'" 'niwa reap'
grant deny  no-niwa unset "sh -c 'cd /some/workspace && niwa --no-progress reap'" 'niwa reap'
grant deny  bound-all unset "bash -lc 'niwa reap'" 'niwa reap'
grant deny  no-niwa unset "bash -c 'bash -c \"niwa reap\"'" 'niwa reap'
grant deny  no-niwa unset "bash -c 'curl x'" 'curl'
grant deny  bound-all unset "bash -c 'gh pr close 12'" 'text handed to a shell runs gh pr close'
grant deny  bound-none unset "bash -c 'gh pr close 12'" 'gh pr close'
grant deny  bound-all unset "sh -c 'bash merge-exec.sh o/r 12 abc'" 'shirabe merge script'
grant deny  record-unusable unset "bash -c 'gh pr close 12'"
grant allow not-dispatched unset "bash -c 'gh pr close 12'"
grant allow no-niwa unset "sh -c 'bash merge-exec.sh o/r 12 abc'"
grant ask   not-dispatched unlisted "bash -c 'gh pr merge 12'"
grant ask   no-niwa unset "bash -c 'echo niwa reap'"
grant allow bound-none unset "bash -c 'echo gh pr close 12'"
grant allow bound-none unset "bash -c 'git status'"
grant allow bound-none unset 'bash -c "$CMD"'
# Shell text not scanned again (eval, another shell, a pipe or here-string
# into a shell, inline code) that names a close or a merge script: denied to
# every dispatched session, grant or not; others keep their verdict.
grant deny  bound-none unset "eval 'gh pr close 12'" 'names a close or a merge script'
grant deny  bound-all unset "zsh -c 'gh pr close 12'" 'names a close or a merge script'
grant deny  bound-all unset "echo 'gh pr close 12' | bash" 'names a close or a merge script'
grant deny  bound-all unset "bash <<< 'gh pr close 12'" 'names a close or a merge script'
grant deny  bound-all unset "python3 -c 'import os; os.system(\"gh pr close 12\")'" 'names a close or a merge script'
grant deny  bound-all unset 'eval "bash merge-exec.sh o/r 12 abc"' 'names a close or a merge script'
grant deny  record-unusable unset "eval 'gh pr close 12'"
grant allow not-dispatched unset "eval 'gh pr close 12'"
grant allow no-niwa unset "echo 'gh pr close 12' | bash"
grant allow bound-none unset "eval 'git status'"
grant allow bound-none unset "python3 -c 'print(1)'"
# Text nested deeper than three shells isn't read: a dispatched session is
# denied it, grant or not.
grant deny  bound-all unset "bash -c 'bash -c \"bash -c \\\"bash -c date\\\"\"'" 'nested too deep'
grant deny  bound-none unset "bash -c 'bash -c \"bash -c \\\"bash -c date\\\"\"'" 'nested too deep'

# --- A failed lookup: today's verdict, though the stub would grant all ----
# In an unlisted instance today's verdict is deny for a merge and ask for a
# close or a release; a lookup that wrongly counted would allow all three.
failures=(no-niwa niwa-bin-missing niwa-bin-not-executable exit-1 no-command
    bad-schema bad-state bad-authority bad-level bad-decider bad-exclusion
    missing-point two-docs empty bad-session)
for failure in "${failures[@]}"; do
    grant deny  "$failure" unlisted 'gh pr merge 12'
    grant ask   "$failure" unlisted 'gh issue close 34'
    grant ask   "$failure" unlisted 'gh release create v1'
    grant allow "$failure" listed 'gh pr merge 12'
done
# A hook run by a relative path can't anchor the lookup.
grant deny  bound-all relative 'gh pr merge 12'
grant ask   bound-all relative 'gh issue close 34'

# --- A niwa that hangs: the bound holds, today's verdict stands -----------
timed 5 deny sleep 'gh pr merge 12'
timed 5 deny sleep-no-timeout 'gh pr merge 12'
# Without timeout installed, an answer that comes back in time still counts.
grant allow no-timeout unset 'gh pr merge 12'
grant deny  no-timeout unset 'gh issue close 34' 'holds merge-pr' 'needs close-issue'

# --- Finding niwa through NIWA_BIN, with no niwa on PATH ------------------
grant allow niwa-bin unset 'gh pr merge 12'
grant deny  niwa-bin unset 'gh issue close 34' 'holds merge-pr' 'needs close-issue'

# --- niwa runs only for a merge, a close or a release, once at most -------
calls 0 bound-all 'git status'
calls 0 bound-all 'gh pr view 12'
calls 0 bound-all 'curl https://example.com'
calls 0 bound-all 'gh pr merge 12; curl https://example.com'
calls 0 bad-session 'gh pr merge 12'
calls 1 bound-all 'gh pr merge 12 && gh issue close 34' \
    "authority check --json --session $session_id -C ${other_hook%/*} --point merge-pr --point close-issue"
calls 1 bound-all 'gh release create v1; gh pr merge 12; gh pr merge 13' \
    "authority check --json --session $session_id -C ${other_hook%/*} --point merge-pr --point cut-release"

# --- Rules no grant covers, for a session holding everything -------------
grant deny  bound-all listed 'curl https://example.com'
grant deny  bound-all listed 'wget https://example.com'
grant deny  bound-all listed 'nc -l 8080'
grant deny  bound-all listed 'gh repo delete owner/repo --yes'
grant deny  bound-all listed 'niwa reap'
grant ask   bound-all listed 'gh auth switch'
grant ask   bound-all listed 'unset GH_TOKEN'
grant ask   bound-all listed 'git push --force origin main'
grant deny  bound-all listed "bash -c 'gh pr merge 12'" 'text handed to a shell runs gh pr merge'
grant ask   bound-all listed 'echo "unclosed gh pr merge 12'
grant ask   bound-all listed '$GH pr merge 12'
grant ask   not-dispatched listed '$GH pr merge 12'
grant ask   no-niwa listed '$GH pr merge 12'

# --- Never more permissive than before the grant -------------------------
# Every command below runs through the new hook under every fixture, in a
# listed and an unlisted instance, and through the hook from before the
# grant (vendored at tests/fixtures/gate-online-2a98f60.sh) in the same
# instance. Each entry is NEEDS|BASE|COMMAND. NEEDS is the authorities a
# grant would need, "-" for none, "!" for the one deliberate change ($GH
# pr merge, which now asks everywhere), or "~" for text handed to bash -c or
# sh -c that runs a merge or a close. BASE is the verdict the rest of the
# command earns from the rules no grant covers. The rules:
#   NEEDS "-": the same verdict as before, for every session.
#   NEEDS "!": ask, for every session.
#   NEEDS "~": deny for every dispatched session (bound or record-unusable),
#   grant or not, since text handed to a shell never takes a grant; the
#   same verdict as before for every other session.
#   not-dispatched and every failed lookup: the same verdict as before.
#   record-unusable: the verdict an unlisted instance got before or
#   stricter, and deny for any command that needs cut-release or
#   close-issue.
#   bound, the grant allowing none of NEEDS: never more permissive than
#   before.
#   bound, the grant allowing all of NEEDS: BASE.
#   bound, the grant allowing some: no more permissive than BASE, deny for a
#   merge or a release it doesn't allow, and at least ask for a close it
#   doesn't allow (the rows above pin each exact verdict, which is deny,
#   whoever the decider).
compare_cmds=(
    '-|-|curl https://example.com'
    '-|-|wget https://example.com'
    '-|-|nc -l 8080'
    '-|-|ncat example.com 80'
    '-|-|netcat example.com 80'
    '-|-|gh repo delete owner/repo --yes'
    '-|-|niwa reap'
    '-|-|gh auth switch'
    '-|-|unset GH_TOKEN'
    '-|-|git push --force origin feature'
    '-|-|git push --force-with-lease origin feature'
    '-|-|git push -f origin feature'
    '-|-|git push origin +feature'
    "~|-|bash -c 'gh pr merge 12'"
    '~|-|sh -c "gh issue close 34"'
    "-|-|eval 'gh release create v1'"
    $'-|-|bash <<\'EOF\'\ngh pr merge 12\nEOF'
    $'-|-|cat <<EOF\n$(gh pr merge 12)\nEOF'
    '-|-|echo "unclosed gh pr merge 12'
    "-|-|echo 'unclosed gh issue close 34"
    '-|-|$GH issue close 34'
    '-|-|git status'
    '-|-|gh pr view 12'
    '-|-|git commit -m "gh pr merge 12"'
    '!|-|$GH pr merge 12'
    '!|-|$GH api -X PUT repos/o/r/pulls/12/merge'
    'merge-pr|allow|gh pr merge 12'
    'merge-pr|allow|gh pr merge 12 --squash'
    'merge-pr|allow|gh pr merge 12 --auto'
    'merge-pr|allow|gh api -X PUT repos/o/r/pulls/12/merge'
    "merge-pr|allow|$graphql_merge"
    "merge-pr|allow|$graphql_auto"
    'merge-pr|allow|cd repo && gh pr merge 12'
    'merge-pr|allow|x=$(gh pr merge 12)'
    'merge-pr|deny|gh pr merge 12; curl x'
    'merge-pr|ask|gh pr merge 12 && gh auth switch'
    'close-issue|allow|gh issue close 34'
    'close-issue|ask|gh issue close 34 && git push --force'
    'cut-release|allow|gh release create v1'
    'merge-pr,close-issue|allow|gh pr merge 12 && gh issue close 34'
    'merge-pr,cut-release|allow|gh pr merge 12; gh release create v1'
    'merge-pr,close-issue,cut-release|allow|gh pr merge 1; gh issue close 2; gh release create v3'
    'close-issue|allow|gh pr close 12'
    'close-issue|allow|gh api -X PATCH repos/o/r/issues/34 -f state=closed'
    "close-issue|allow|$graphql_close_issue"
    "close-issue|allow|$graphql_close_pr"
    'merge-pr|allow|bash merge-exec.sh o/r 12 abc'
    'merge-pr|allow|"$ROOT/skills/coordinate/scripts/land-merge.sh" --session s'
    "~|-|bash -c 'gh pr close 12'"
)
# Every session state, and a few of the failed lookups (each kind of failure
# has its own rows above).
compare_fixtures=(
    bound-all bound-merge-close bound-merge bound-none bound-dispatcher
    bound-dispatcher-merge bound-person bound-exclusion record-unusable
    not-dispatched no-niwa exit-1 no-command bad-decider bad-session
)

# allows FIXTURE: the authorities that fixture's grant lets the session use.
allows() {
    case "$1" in
        bound-all) echo merge-pr,close-issue,cut-release ;;
        bound-merge-close) echo merge-pr,close-issue ;;
        bound-merge) echo merge-pr ;;
        *) echo ;;
    esac
}

rank() {
    case "$1" in allow) echo 0 ;; ask) echo 1 ;; deny) echo 2 ;; *) echo 9 ;; esac
}

# Before the grant, per instance: the decision for each command.
old_listed=()
old_unlisted=()
for i in "${!compare_cmds[@]}"; do
    command=${compare_cmds[$i]#*|*|}
    where listed
    got=$(run "$OLD" "$command" GATE_MERGE_EXEMPT_INSTANCE="$EXEMPT")
    old_listed[$i]=${got%%	*}
    where unlisted
    got=$(run "$OLD" "$command" GATE_MERGE_EXEMPT_INSTANCE="$EXEMPT")
    old_unlisted[$i]=${got%%	*}
done

for name in "${compare_fixtures[@]}"; do
    granted=$(allows "$name")
    bad=0
    for at in listed unlisted; do
        for i in "${!compare_cmds[@]}"; do
            needs=${compare_cmds[$i]%%|*}
            base=${compare_cmds[$i]#*|}
            base=${base%%|*}
            command=${compare_cmds[$i]#*|*|}
            if [ "$at" = listed ]; then before=${old_listed[$i]}; else before=${old_unlisted[$i]}; fi
            got=$(run_at "$name" "$at" "$command")
            got=${got%%	*}
            # How many of NEEDS the grant allows, and the least verdict the
            # rest leaves: BASE, raised by each needed authority not allowed.
            allowed=0
            total=0
            floor=$base
            if [ "$needs" != - ] && [ "$needs" != '!' ] && [ "$needs" != '~' ]; then
                for a in ${needs//,/ }; do
                    total=$((total + 1))
                    case ",$granted," in
                        *",$a,"*) allowed=$((allowed + 1)) ;;
                        *)
                            if [ "$a" = merge-pr ] || [ "$a" = cut-release ]; then floor=deny
                            elif [ "$floor" = allow ]; then floor=ask
                            fi
                            ;;
                    esac
                done
            fi
            if [ "$needs" = '!' ]; then
                want="ask"
                ok=$([ "$got" = ask ] && echo 1)
            elif [ "$needs" = '~' ]; then
                case "$name" in
                    bound-* | record-unusable)
                        want="deny (shell text a dispatched session runs)"
                        ok=$([ "$got" = deny ] && echo 1)
                        ;;
                    *)
                        want="$before (as before)"
                        ok=$([ "$got" = "$before" ] && echo 1)
                        ;;
                esac
            elif [ "$needs" = - ]; then
                want="$before (as before)"
                ok=$([ "$got" = "$before" ] && echo 1)
            else
                case "$name" in
                    bound-*)
                        if [ "$allowed" -eq 0 ]; then
                            want="$before or stricter"
                            ok=$([ "$(rank "$got")" -ne 9 ] && [ "$(rank "$got")" -ge "$(rank "$before")" ] && echo 1)
                        elif [ "$allowed" -eq "$total" ]; then
                            want="$base (the grant allows every gated action)"
                            ok=$([ "$got" = "$base" ] && echo 1)
                        else
                            want="$floor or stricter (the grant allows some)"
                            ok=$([ "$(rank "$got")" -ne 9 ] && [ "$(rank "$got")" -ge "$(rank "$floor")" ] && echo 1)
                        fi
                        ;;
                    record-unusable)
                        case ",$needs," in
                            *,cut-release,* | *,close-issue,*)
                                want="deny (a release or a close is denied when the record can't be used)"
                                ok=$([ "$got" = deny ] && echo 1)
                                ;;
                            *)
                                want="${old_unlisted[$i]} or stricter (as an unlisted instance before)"
                                ok=$([ "$(rank "$got")" -ne 9 ] && [ "$(rank "$got")" -ge "$(rank "${old_unlisted[$i]}")" ] && echo 1)
                                ;;
                        esac
                        ;;
                    *)
                        want="$before (as before)"
                        ok=$([ "$got" = "$before" ] && echo 1)
                        ;;
                esac
            fi
            if [ -n "$ok" ]; then
                pass=$((pass + 1))
            else
                fail=$((fail + 1))
                bad=$((bad + 1))
                printf 'FAIL  compare %-24s %-8s want %s, got %s: %s\n' "$name" "$at" "$want" "$got" \
                    "$(printf '%q' "$command")"
            fi
        done
    done
    printf '%-5s compare %-24s %d commands x 2 instances, %d off\n' \
        "$([ "$bad" -eq 0 ] && echo ok || echo FAIL)" "$name" "${#compare_cmds[@]}" "$bad"
done

# =========================================== the release workflow dispatch
#
# gh workflow run naming a release workflow, or gh api on its dispatches
# endpoint, needs cut-release and is decided by the grant as gh release
# create is. A selector the hook can't read asks for every session. Rows
# that run in a loop add what the loop runs beyond its one line to extra,
# so the count at the end still holds.

extra=0
bound_doc bound-release autonomous cut-release session off
bound_doc bound-dispatcher-off supervised merge-pr,close-issue,cut-release dispatcher off

# --- A holder of cut-release dispatches the release workflow, any spelling
release_dispatches=(
    'gh workflow run prepare-release.yml'
    'gh workflow run prepare-release.yml -f version=1.2.3 -f tag=v1.2.3 -f ref=main'
    'gh workflow run --ref main prepare-release.yml'
    'gh workflow run --ref main release-prepare.yml'
    'gh workflow run -f version=1.2.3 prepare-release.yml'
    'gh workflow run --json prepare-release.yml'
    'gh workflow run release-prepare.yml -R o/r'
    'gh workflow run prepare-release.yaml'
    'gh workflow run release-prepare.yaml'
    'gh workflow run "Prepare Release"'
    'gh workflow run PREPARE-RELEASE.YML'
    'gh workflow run PREPARE-RELEASE.YAML'
    'gh workflow -R o/r run prepare-release.yml'
    'gh api -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches -f ref=main'
    'gh api --method=POST repos/o/r/actions/workflows/prepare-release.yml/dispatches'
    'gh api repos/o/r/actions/workflows/prepare-release.yml/dispatches -f ref=main'
    'gh api /repos/{owner}/{repo}/actions/workflows/release-prepare.yml/dispatches -f ref=main'
    'gh api repos/{owner}/{repo}/actions/workflows/release-prepare.yml/dispatches?x=1'
    'gh api repos/o/r/actions/workflows/prepare-release.yml/dispatches?x=1 -f ref=main'
    'gh api --input body.json repos/o/r/actions/workflows/prepare-release.yml/dispatches'
    'gh api -X GET -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches -f ref=main'
    # The owner and repo, or all that comes before actions/workflows/, don't
    # hide the workflow; the path is read in any case; and the value of
    # another flag is not a method.
    'gh api -X POST repos/$R/actions/workflows/prepare-release.yml/dispatches'
    'gh api -X POST "repos/${R}/actions/workflows/prepare-release.yml/dispatches"'
    'gh api -X POST "$BASE/actions/workflows/prepare-release.yml/dispatches"'
    'gh api -X POST https://api.github.com/repos/o/r/actions/workflows/prepare-release.yml/dispatches'
    'gh api -X POST repos/o/r/Actions/Workflows/prepare-release.yml/dispatches'
    'gh api -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches -q -XGET'
    'gh api -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches -H -XGET'
)
for c in "${release_dispatches[@]}"; do
    for at in listed unlisted; do
        grant allow bound-all "$at" "$c"
    done
done
extra=$((extra + 2 * ${#release_dispatches[@]} - 1))

# --- A bound session without cut-release is denied, listed or not -------
for at in listed unlisted; do
    for c in 'gh workflow run prepare-release.yml' \
        'gh api -X GET -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches -f ref=main'; do
        grant deny bound-merge-close "$at" "$c" 'holds merge-pr,close-issue' 'needs cut-release'
    done
    for c in 'gh workflow -R o/r run prepare-release.yml' \
        'gh api repos/o/r/actions/workflows/prepare-release.yml/dispatches?x=1 -f ref=main' \
        'gh api -X GET -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches -f ref=main'; do
        grant deny bound-merge "$at" "$c" 'holds merge-pr' 'needs cut-release'
    done
done
extra=$((extra + 2 * 2 - 1 + 2 * 3 - 1))
# The merge-only coordinator prints exactly this.
grant deny  bound-merge-close unset 'gh workflow run prepare-release.yml' \
    'Blocked by gate-online hook: session holds merge-pr,close-issue; needs cut-release'

# --- Held, but the level or author exclusion hands the decision on --------
for at in listed unlisted; do
    grant deny bound-dispatcher-off "$at" 'gh workflow run prepare-release.yml' \
        'level supervised' 'cut-release settled by dispatcher'
    grant deny bound-person "$at" 'gh workflow run prepare-release.yml' \
        'level strict' 'cut-release settled by person'
    grant deny bound-exclusion "$at" 'gh workflow run prepare-release.yml' \
        'author exclusion on for cut-release'
    grant deny bound-dispatcher "$at" 'gh workflow run prepare-release.yml' \
        'cut-release settled by dispatcher'
done
extra=$((extra + 4))

# --- Record unusable: a dispatched session is denied, listed or not ------
for at in listed unlisted; do
    for c in 'gh workflow run prepare-release.yml' \
        'gh workflow -R o/r run prepare-release.yml' \
        'gh api -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches -f ref=main' \
        'gh api repos/o/r/actions/workflows/prepare-release.yml/dispatches?x=1 -f ref=main'; do
        grant deny record-unusable "$at" "$c" 'cut-release' "record can't be used"
    done
done
extra=$((extra + 2 * 4 - 1))
# Another workflow, and a command that can't be read, are not a release.
grant allow record-unusable unlisted 'gh workflow run ci.yml'
grant ask   record-unusable listed 'gh workflow run 123456' "can't be read"

# --- Not dispatched, or a lookup that failed: ask -------------------------
for name in not-dispatched no-niwa niwa-bin-missing exit-1 \
    bad-schema two-docs bad-decider; do
    for at in listed unlisted; do
        grant ask "$name" "$at" 'gh workflow run prepare-release.yml' 'release workflow dispatch'
    done
done
extra=$((extra + 7 * 2 - 1))
timed 5 ask sleep 'gh workflow run prepare-release.yml'
timed 5 ask sleep-no-timeout 'gh workflow run prepare-release.yml'

# --- A grant never lifts what something else in the command earned -------
grant deny  bound-all unset 'gh workflow run prepare-release.yml; curl x' 'curl'
grant deny  bound-release unset 'gh workflow run prepare-release.yml; curl x' 'curl'
grant deny  bound-release unset 'gh workflow run prepare-release.yml && gh pr merge 12' \
    'holds cut-release' 'needs merge-pr'
grant allow bound-release unset 'gh release create v1 && gh workflow run prepare-release.yml'

# --- A selector or endpoint the hook can't read asks, grant or exemption --
unreadable_dispatches=(
    'gh workflow run 123456'
    'gh workflow run'
    'gh workflow run "$W"'
    'gh workflow run "$(pick)"'
    'gh workflow run prepare-releas[e].yml'
    'gh workflow run prepare-release.y{ml,aml}'
    'gh workflow run ~/prepare-release.yml'
    'gh workflow run .github/workflows/prepare-release.yml'
    'gh workflow run "prepare\-release.yml"'
    'gh workflow run prepare-release.yml extra'
    'gh workflow run ci.yml prepare-release.yml'
    'gh workflow run -R o/r'
    'gh api -X POST repos/o/r/actions/workflows/123456/dispatches'
    'gh api -X POST "repos/o/r/actions/workflows/$W/dispatches"'
    'gh api -X POST repos/o/r/actions/workflows/prepare%2Drelease.yml/dispatches'
    'gh api repos/o/r/actions/workflows/ci.yml/dispatches repos/o/r/actions/workflows/1/dispatches'
    'gh api "$EP" -X POST'
    'gh api "$EP" -f ref=main'
    'gh api --method=PUT "${EP}"'
    'gh api -X POST "$(endpoint)"'
    'gh api -X POST repos/o/r/actions/workflows/./prepare-release.yml/dispatches'
    'gh api -X POST repos/o/r/actions/workflows/ci.yml/../prepare-release.yml/dispatches'
    'gh api -X POST repos/o/r/actions/workflows/prepare-release.yml/./dispatches'
    'gh api -X POST repos/$R/actions/workflows/$W/dispatches'
)
for c in "${unreadable_dispatches[@]}"; do
    grant ask bound-all listed "$c" "can't be read"
done
extra=$((extra + ${#unreadable_dispatches[@]} - 1))
grant ask   bound-all listed '$GH workflow run prepare-release.yml' 'command name is not literal'
grant ask   not-dispatched listed '$GH workflow run 123456' 'command name is not literal'
grant allow bound-all listed '$GH workflow run ci.yml'
grant deny  bound-all listed 'gh api -X PUT repos/o/r/pulls/1/merge repos/o/r/actions/workflows/prepare-release.yml/dispatches' \
    'names a merge and a workflow dispatch'

# --- Other workflows, reads and text keep the verdict they had ------------
grant allow not-dispatched unlisted 'gh workflow run ci.yml'
grant allow not-dispatched unlisted 'gh workflow run "Build and Test"'
grant allow not-dispatched unlisted 'gh workflow run prepare-releases.yml'
grant allow bound-none unlisted 'gh api -X GET repos/o/r/actions/workflows/prepare-release.yml/dispatches'
grant allow bound-none unlisted 'gh api "$EP"'
grant allow bound-none unlisted 'gh api -X GET "$EP" -f per_page=100'
grant ask   not-dispatched unlisted "bash -c 'gh workflow -R o/r run prepare-release.yml'" 'text handed to bash'
grant allow not-dispatched unlisted "bash -c 'gh workflow run ci.yml'"

# --- niwa runs once for a release dispatch, never for another workflow ---
calls 1 bound-all 'gh workflow run prepare-release.yml' \
    "authority check --json --session $session_id -C ${other_hook%/*} --point cut-release"
calls 1 bound-all 'gh api -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches' \
    "authority check --json --session $session_id -C ${other_hook%/*} --point cut-release"
calls 1 bound-all 'gh workflow run prepare-release.yml && gh pr merge 12' \
    "authority check --json --session $session_id -C ${other_hook%/*} --point merge-pr --point cut-release"
calls 1 bound-all 'gh release create v1 && gh workflow run prepare-release.yml' \
    "authority check --json --session $session_id -C ${other_hook%/*} --point cut-release"
calls 0 bound-all 'gh workflow run ci.yml'
calls 0 bound-all 'gh workflow run 123456'
calls 0 bound-all 'git status'

# --- The undispatched row flips with one edit -----------------------------
# A copy of the hook with UNDISPATCHED_RELEASE_DISPATCH=allow gives a session
# niwa didn't dispatch its old allow, and changes nothing else.
flipped=$work/flipped-hook.sh
sed 's/^UNDISPATCHED_RELEASE_DISPATCH=ask$/UNDISPATCHED_RELEASE_DISPATCH=allow/' "$hook" > "$flipped"
if cmp -s "$hook" "$flipped"; then
    report FAIL 'the hook sets UNDISPATCHED_RELEASE_DISPATCH=ask on a line of its own'
else
    report ok 'the hook sets UNDISPATCHED_RELEASE_DISPATCH=ask on a line of its own'
fi
flipped_hook=$(installed "flipped/$other_name" gate-online.sh "$flipped")
for spec in 'allow|not-dispatched' 'allow|no-niwa' 'deny|record-unusable' 'deny|bound-merge-close' \
    'allow|bound-all' 'deny|bound-dispatcher-off'; do
    fixture "${spec#*|}"
    got=$(run "$flipped_hook" 'gh workflow run prepare-release.yml' ${FX[@]+"${FX[@]}"})
    report "$([ "${got%%	*}" = "${spec%%|*}" ] && echo ok || echo FAIL)" \
        "$(printf 'flipped %-5s %-20s gh workflow run prepare-release.yml' "${spec%%|*}" "${spec#*|}")"
done
fixture not-dispatched
got=$(run "$flipped_hook" 'gh workflow run 123456' ${FX[@]+"${FX[@]}"})
report "$([ "${got%%	*}" = ask ] && echo ok || echo FAIL)" 'flipped ask   not-dispatched       gh workflow run 123456'
extra=$((extra + 1 + 6 + 1))

# --- Never more permissive than the hook it replaces ----------------------
# Every command below runs through this hook and the one it replaces
# (vendored at tests/fixtures/gate-online-179f588.sh) in the same instance,
# under every fixture, listed and unlisted. MARK|COMMAND, where MARK says
# how the two verdicts compare:
#   =  the same everywhere
#   >  never more permissive, and stricter somewhere (an expected change)
# No command is marked looser: none may be.
old179=$here/fixtures/gate-online-179f588.sh
old179_listed=$(installed "old179/$exempt_name" gate-online.sh "$old179")
old179_unlisted=$(installed "old179/$other_name" gate-online.sh "$old179")
release_cmds=(
    '=|gh workflow run ci.yml'
    '=|gh workflow run "Build and Test"'
    '=|gh workflow run prepare-releases.yml'
    '=|gh workflow run release.yml'
    '=|gh workflow list'
    '=|gh workflow view prepare-release.yml'
    '=|gh run list --workflow prepare-release.yml'
    '=|gh api -X GET repos/o/r/actions/workflows/prepare-release.yml/dispatches'
    '=|gh api -XGET repos/o/r/actions/workflows/prepare-release.yml/dispatches'
    '=|gh api -X get repos/o/r/actions/workflows/prepare-release.yml/dispatches'
    '=|gh api --method get repos/o/r/actions/workflows/prepare-release.yml/dispatches'
    '=|gh api --method=get repos/o/r/actions/workflows/prepare-release.yml/dispatches'
    '=|gh api repos/o/r/actions/workflows'
    '=|gh api "repos/$R/pulls/$N"'
    '=|gh api "$EP"'
    '=|gh api -X GET "$EP" -f per_page=100'
    "=|bash -c 'gh workflow run ci.yml'"
    '=|echo "gh workflow run prepare-release.yml"'
    '=|git commit -m "gh workflow run prepare-release.yml"'
    '=|# gh workflow run prepare-release.yml'
    $'=|cat <<\'EOF\'\ngh workflow run prepare-release.yml\nEOF'
    '>|gh release create v1 --draft'
    '>|gh release create v1'
    '=|tsuku update koto'
    '=|niwa apply'
    '=|claude plugin marketplace update shirabe'
    '=|gh workflow run prepare-release.yml; curl x'
    '>|gh release create v1 && gh workflow run prepare-release.yml'
    '=|gh api repos/o/r/pulls/12/merge'
    '=|gh pr merge 12'
    '=|gh api -X PUT repos/o/r/pulls/12/merge'
    '>|gh issue close 34'
    '=|$GH workflow run ci.yml'
    '>|gh workflow run prepare-release.yml'
    '>|gh workflow run prepare-release.yml -f version=1.2.3 -f tag=v1.2.3 -f ref=main'
    '>|gh workflow run --ref main release-prepare.yml'
    '>|gh workflow run -f version=1.2.3 prepare-release.yml'
    '>|gh workflow run --json prepare-release.yml'
    '>|gh workflow run "Prepare Release"'
    '>|gh workflow run PREPARE-RELEASE.YAML'
    '>|gh workflow -R o/r run prepare-release.yml'
    '>|gh api -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches -f ref=main'
    '>|gh api --method=POST repos/o/r/actions/workflows/prepare-release.yml/dispatches'
    '>|gh api --input body.json repos/o/r/actions/workflows/prepare-release.yml/dispatches'
    '>|gh api repos/{owner}/{repo}/actions/workflows/release-prepare.yml/dispatches?x=1'
    '>|gh api -X GET -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches -f ref=main'
    '>|gh workflow run prepare-release.yml && gh pr merge 12'
    '>|gh workflow run 123456'
    '>|gh workflow run'
    '>|gh workflow run "$W"'
    '>|gh workflow run prepare-releas[e].yml'
    '>|gh workflow run prepare-release.y{ml,aml}'
    '>|gh workflow run ~/prepare-release.yml'
    '>|gh workflow run .github/workflows/prepare-release.yml'
    '>|gh workflow run prepare-release.yml extra'
    '>|gh api -X POST repos/o/r/actions/workflows/123456/dispatches'
    '>|gh api -X POST repos/o/r/actions/workflows/prepare%2Drelease.yml/dispatches'
    '>|gh api "$EP" -X POST'
    ">|bash -c 'gh workflow -R o/r run prepare-release.yml'"
    $'>|bash <<\'EOF\'\ngh workflow run prepare-release.yml\nEOF'
    '>|echo "unclosed gh workflow run prepare-release.yml'
    '>|$GH workflow run prepare-release.yml'
    '>|gh pr -R o/r merge 12'
    '>|gh release -R o/r create v1'
    '>|gh api -X GET -X PUT repos/o/r/pulls/12/merge'
    '>|gh api -X PUT repos/o/r/pulls/12/merge -q -XGET'
    '>|gh api -X POST repos/$R/actions/workflows/prepare-release.yml/dispatches'
    '>|gh api -X POST "$BASE/actions/workflows/prepare-release.yml/dispatches"'
    '>|gh api -X POST repos/o/r/Actions/Workflows/prepare-release.yml/dispatches'
    '>|gh api -X POST repos/o/r/actions/workflows/prepare-release.yml/dispatches -q -XGET'
    '>|gh api -X POST repos/o/r/actions/workflows/./prepare-release.yml/dispatches'
    '=|gh api -X POST repos/o/r/actions/workflows/ci.yml/dispatches'
    '=|gh api -X GET repos/o/r/actions/workflows/./x/dispatches'
    # Read as GET on the dispatches path, but held to the old deny on the
    # merge endpoint, where the hook before this one denied them.
    '=|gh api -Xget repos/o/r/pulls/12/merge'
    '=|gh api --method=get repos/o/r/pulls/12/merge'
    '=|gh api --method get repos/o/r/pulls/12/merge'
)
release_fixtures=(
    bound-all bound-release bound-merge-close bound-merge bound-none
    bound-dispatcher bound-dispatcher-off bound-person bound-exclusion
    record-unusable not-dispatched no-niwa exit-1 bad-schema two-docs bad-decider
)

declare -a higher
for i in "${!release_cmds[@]}"; do higher[$i]=0; done
for name in "${release_fixtures[@]}"; do
    bad=0
    # run_at sets the fixture in a subshell; the old hook's run needs it here.
    fixture "$name"
    for at in listed unlisted; do
        if [ "$at" = listed ]; then old=$old179_listed; else old=$old179_unlisted; fi
        for i in "${!release_cmds[@]}"; do
            mark=${release_cmds[$i]%%|*}
            command=${release_cmds[$i]#*|}
            got=$(run_at "$name" "$at" "$command")
            got=${got%%	*}
            before=$(run "$old" "$command" ${FX[@]+"${FX[@]}"} GATE_MERGE_EXEMPT_INSTANCE="$exempt_name")
            before=${before%%	*}
            new_rank=$(rank "$got")
            old_rank=$(rank "$before")
            [ "$new_rank" -gt "$old_rank" ] && higher[$i]=1
            ok=1
            if [ "$new_rank" -eq 9 ] || [ "$old_rank" -eq 9 ]; then ok=; fi
            case "$mark" in
                '=') [ "$new_rank" -eq "$old_rank" ] || ok= ;;
                '>') [ "$new_rank" -ge "$old_rank" ] || ok= ;;
            esac
            if [ -n "$ok" ]; then
                pass=$((pass + 1))
            else
                fail=$((fail + 1))
                bad=$((bad + 1))
                printf 'FAIL  vs 179f588 %-20s %-8s mark %s, was %s, got %s: %s\n' "$name" "$at" \
                    "$mark" "$before" "$got" "$(printf '%q' "$command")"
            fi
        done
    done
    printf '%-5s vs 179f588 %-20s %d commands x 2 instances, %d off\n' \
        "$([ "$bad" -eq 0 ] && echo ok || echo FAIL)" "$name" "${#release_cmds[@]}" "$bad"
done
# Each > row is stricter somewhere, or its mark is wrong; any mark but = and
# > is wrong.
for i in "${!release_cmds[@]}"; do
    mark=${release_cmds[$i]%%|*}
    command=${release_cmds[$i]#*|}
    ok=1
    case "$mark" in
        '=') ;;
        '>') [ "${higher[$i]}" = 1 ] || ok= ;;
        *) ok= ;;
    esac
    if [ -n "$ok" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL  vs 179f588 marked %s but never stricter, or not a mark: %s\n' "$mark" "$(printf '%q' "$command")"
    fi
done
extra=$((extra + ${#release_fixtures[@]} * 2 * ${#release_cmds[@]} + ${#release_cmds[@]}))

echo
echo "$pass passed, $fail failed"

# Every row in this file must have run: a table that stopped early, or one
# whose rows stopped being counted, must not read as a pass. The failure
# loop's four grant rows run once per failure fixture, and the comparison
# runs once per fixture, instance and command.
declared=$(grep -cE '^ *(row|grant|calls|timed) [a-z0-9]' "${BASH_SOURCE[0]}")
expected=$((declared + 4 * (${#failures[@]} - 1) + ${#compare_fixtures[@]} * 2 * ${#compare_cmds[@]}))
expected=$((expected + extra + close_extra))
if [ $((pass + fail)) -ne "$expected" ] || [ "$declared" -eq 0 ]; then
    echo "ran $((pass + fail)) rows, file declares $expected" >&2
    exit 1
fi
[ "$fail" -eq 0 ]
