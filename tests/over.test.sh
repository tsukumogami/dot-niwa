#!/usr/bin/env bash
# Tests for the scripts behind the removal of finished sessions, in
# .niwa/answers/: over.sh, automatic.sh, before-remove.sh, finished.sh and
# finished-list.sh.
# docs/finished-sessions.md says what they do.
#
#   bash tests/over.test.sh [folder with the scripts]
#   bash tests/over.test.sh <folder with the scripts> sweep
#
# Every case starts from the same finished session, which over.sh calls over,
# and changes one fact. koto, gh and niwa are stand-ins, the home folder and
# the workspace are temporary, and nothing outside them is read or written.
# Runs everything under sh, and again under bash when sh is another shell.
# Needs jq and git.
set -u

here=$(cd "$(dirname "$0")/.." && pwd)
scripts=${1:-$here/.niwa/answers}
scripts=$(cd "$scripts" 2>/dev/null && pwd) || {
  echo "FAIL: the folder with the scripts isn't there"
  exit 1
}
for f in over.sh automatic.sh before-remove.sh finished.sh finished-list.sh; do
  [ -f "$scripts/$f" ] || {
    echo "FAIL: $f isn't there"
    exit 1
  }
done
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
trap 'chmod -R u+rwx "$work" 2>/dev/null; rm -rf "$work"' EXIT

fails=0
cases=0
W=11111111-1111-4111-8111-111111111111 # the worker
M=22222222-2222-4222-8222-222222222222 # the manager that started it
D=33333333-3333-4333-8333-333333333333 # its dispatch id
C=44444444-4444-4444-8444-444444444444 # a session the worker may have started

# --- Stand-ins. They use the shell's own commands, or programs by full path. ---

tools=$work/tools
mkdir -p "$tools"
for t in awk basename cat chmod cp cut date diff dirname env git grep head jq ln ls mkdir mktemp mv rm rmdir sed sh sleep sort stat tail touch tr uniq wc; do
  p=$(command -v "$t") || {
    echo "FAIL: this test needs $t"
    exit 1
  }
  case $p in /*) ln -s "$p" "$tools/$t" ;; esac
done
stand=$work/stand
mkdir -p "$stand"
cat >"$stand/koto" <<'EOF'
#!/bin/sh
# Answers from files in $HOME/fake: <name>.shared for the configured store,
# <name>.local for this machine's copy. <name>.rc is the exit status,
# <name>.err goes to standard error, and <name>.hang makes it wait.
f=$HOME/fake
store=shared
[ "${KOTO_SESSION_BACKEND-}" = local ] && store=local
case "$1 $2" in
"session origin") n=origin ;;
"session dir") printf '%s\n' "$f/$3"; exit 0 ;;
"session needed") n=needed ;;
"config get") n=backend ;;
"decisions list") n=word ;;
"decisions open") n=questions ;;
"decisions record") printf '%s\n' "$*" >>"$f/writes"; exit 0 ;;
"decisions reverse")
  printf '%s\n' "$*" >>"$f/writes"
  [ -e "$f/word.after" ] && /bin/cat "$f/word.after" >"$f/word"
  exit 0
  ;;
"request get") n=request ;;
"session list") n=runs ;;
"status "*) n=status.$2 ;;
"version ") n=version ;;
*) echo "koto stand-in: unknown: $*" >&2; exit 64 ;;
esac
printf '%s %s\n' "$store" "$n" >>"$f/calls"
printf '%s\n' "$*" >>"$f/args"
[ -e "$f/leak" ] && printf 'the token is %s\n' "${GH_TOKEN-}" >&2
[ -e "$f/$n.hang" ] && exec /bin/sleep 30
[ -e "$f/$n.err" ] && /bin/cat "$f/$n.err" >&2
if [ -e "$f/$n.$store" ]; then /bin/cat "$f/$n.$store"; elif [ -e "$f/$n" ]; then /bin/cat "$f/$n"; fi
rc=0
[ -e "$f/$n.rc" ] && read -r rc <"$f/$n.rc"
exit "$rc"
EOF
cat >"$stand/gh" <<'EOF'
#!/bin/sh
f=$HOME/fake
printf '%s\n' "$*" >>"$f/gh.calls"
[ -e "$f/gh.leak" ] && printf 'the token is %s\n' "${GH_TOKEN-}" >&2
[ -e "$f/gh.says" ] && printf 'the token is %s\n' "${GH_TOKEN-}"
case $* in *"{r0:"*) [ -e "$f/gh.merges" ] && /bin/cat "$f/gh.merges" ;; *) [ -e "$f/gh" ] && /bin/cat "$f/gh" ;; esac
rc=0
[ -e "$f/gh.rc" ] && read -r rc <"$f/gh.rc"
exit "$rc"
EOF
cat >"$stand/niwa" <<'EOF'
#!/bin/sh
[ "$*" = "list --json" ] || exit 64
/bin/cat "$HOME/fake/niwa"
EOF
chmod +x "$stand/koto" "$stand/gh" "$stand/niwa"

# --- The finished session every case starts from ---

base=$work/base
ws=ws # the workspace, under each case's folder
mkdir -p "$base/home/fake" "$base/home/.config/tsukumogami" "$base/home/.koto/requests" \
  "$base/home/.claude/projects/p" "$base/home/.claude/jobs/11111111/tmp" \
  "$base/$ws/.niwa/sessions" "$base/$ws/.niwa/answers" "$base/$ws/.niwa-launch" "$base/$ws/.niwa-lineage" "$base/$ws/unit/.niwa" "$base/$ws/unit/public"
cp "$scripts"/*.sh "$base/$ws/.niwa/answers/"
printf 'on\nkoto 0.62.0\n' >"$base/home/.config/tsukumogami/remove-finished-sessions"
: >"$base/$ws/.niwa-launch/x" # niwa keeps other files there too

fk=$base/home/fake
jq -nc --arg w "anchor-$W" --arg m "anchor-$M" \
  '{session: $w, via: $w, origin: {state: "dispatched", dispatcher: $m, dispatcher_kind: "anchor"}}' >"$fk/origin"
jq -nc --arg m "anchor-$M" --arg s "finished:$W" '{v: 1, session: $m, decisions: [{id: "d1", status: "in-effect",
  decision: {id: "d1", kind: "judgment", outcome: "settled", subject: {what: $s}, time: "2026-01-02T12:00:00.123456Z"}}]}' >"$fk/word"
jq -nc --arg w "anchor-$W" '{v: 1, at: $w, questions: []}' >"$fk/questions"
echo cloud >"$fk/backend"
echo "not needed" >"$fk/needed"
echo "koto 0.62.0 (0123abc 2026-01-01T00:00:00Z)" >"$fk/version"
mkdir -p "$fk/anchor-$W"
echo '{"origin":{"store":{"kind":"cloud"}}}' >"$fk/anchor-$W/koto-anchor-$W.state.jsonl"
echo '{"data":{"b0":{"open":{"nodes":[]},"merged":{"nodes":[{"isCrossRepository":false}]}}}}' >"$fk/gh"

# line TYPE TIME JQ: one transcript line.
line() { jq -nc --arg t "$1" --arg at "$2" "{type: \$t, timestamp: \$at, isSidechain: false} + ($3)"; }
{
  line user 2026-01-02T10:00:00.000Z '{message: {role: "user", content: "do the work"}}'
  line assistant 2026-01-02T10:01:00.000Z '{message: {role: "assistant", stop_reason: "tool_use", content: []}}'
  line user 2026-01-02T10:02:00.000Z '{toolUseResult: {}, message: {role: "user", content: [{type: "tool_result"}]}}'
  line assistant 2026-01-02T11:00:00.000Z '{message: {role: "assistant", stop_reason: "end_turn", content: [{type: "text", text: "done"}]}}'
  line system 2026-01-02T11:00:01.000Z '{subtype: "turn_duration"}'
} >"$base/home/.claude/projects/p/$W.jsonl"

jq -n --arg w "$W" --arg m "$M" --arg d "$D" '{session_id: $w, instance_name: "unit", instance_path: "INST", ephemeral: true,
  origin: "dispatch", session_name: "worker_one", dispatch_id: $d, parent_session_id: $m, dispatch_role: "worker"}' \
  >"$base/$ws/.niwa/sessions/$W.json"
jq -n --arg w "$W" --arg d "$D" '{schema: "niwa.launch/v1", dispatch_id: $d, session_id: $w, session_name: "worker_one",
  dispatch_role: "worker", attribution: {kind: "agent"}}' >"$base/$ws/.niwa-launch/$D.json"
jq -nc --arg w "$W" --arg m "$M" '{schema: "niwa.lineage.entry/v1", session_id: $w, parent_session: {id: $m, source: "keyed"}}' \
  >"$base/$ws/.niwa-lineage/$D.json"
jq -n '{schema: "niwa.retire/v1", instance_name: "unit", marked_by: {writer: "over"}}' >"$base/$ws/unit/.niwa/retired.json"
jq -n --arg w "$W" '{sessionId: $w}' >"$base/home/.claude/jobs/11111111/state.json"
echo '{"at":"2026-01-02T11:00:00Z","state":"done"}' >"$base/home/.claude/jobs/11111111/timeline.jsonl"
echo "a note" >"$base/home/.claude/jobs/11111111/tmp/note.md"

clone=$base/$ws/unit/public/alpha
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
git init -q "$clone"
g() { git -C "$clone" -c user.name=t -c user.email=t@example.invalid "$@"; }
g commit -q --allow-empty -m one
g branch -M main
g remote add origin https://github.com/example/alpha.git
g update-ref refs/remotes/origin/main HEAD
g symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
g branch work
unset GIT_CONFIG_NOSYSTEM GIT_CONFIG_GLOBAL

# start: a fresh copy of it, with the names below pointing into the copy.
start() {
  chmod -R u+rwx "$work/case" 2>/dev/null
  rm -rf "$work/case"
  cp -R "$base" "$work/case"
  home=$work/case/home
  root=$work/case/$ws
  inst=$root/unit
  fake=$home/fake
  switch=$home/.config/tsukumogami/remove-finished-sessions
  sess=$root/.niwa/sessions/$W.json
  # shellcheck disable=SC2034 # the cases' own text uses these two
  launch=$root/.niwa-launch/$D.json
  # shellcheck disable=SC2034
  script=$home/.claude/projects/p/$W.jsonl
  notes=$home/.claude/jobs/11111111/tmp
  store=$home/.local/share/finished-session-notes
  copy=$store/worker_one
  memory=$home/.local/state/tsukumogami/kept-sessions
  path=$stand:$tools
  ids=$W
  aged=yes
  state=$home/.claude/jobs/11111111/state.json
  timeline=$home/.claude/jobs/11111111/timeline.jsonl
  edit "$sess" '.instance_path = $p' --arg p "$inst"
}
# edit FILE FILTER [ARGS]: changes a JSON file in place.
edit() {
  local f=$1 q=$2
  shift 2
  jq "$@" "$q" "$f" >"$work/edited" && cat "$work/edited" >"$f"
}
# request STATE [FILTER]: a koto request the worker answered, in place of the
# manager's word. The shape is that of `koto request get` in koto 0.59.1.
request() {
  jq -nc --arg m "anchor-$M" '{v: 1, session: $m, decisions: []}' >"$fake/word"
  mkdir -p "$home/.koto/requests/r1"
  printf '{"type":"request.leg_bound","harness_id":"%s"}\n{"type":"request.closed","timestamp":"2026-01-02T12:00:00Z"}\n' "$W" \
    >"$home/.koto/requests/r1/request.jsonl"
  jq -nc --arg w "$W" --arg s "$1" '{request_id: "r1", request_state: $s,
    close_disposition: (if $s == "closed" then "all_resolved" else null end),
    leg_counts: {total: 1, open: 0, resolved: 1, abandoned: 0}, revision: 4,
    legs: {work: {name: "work", declaration: {role: "work"}, disposition: "resolved", bound_child: "r1", attach: "self",
      bound_by: {harness_id: $w, anchor: "anchor-\($w)", label: "observed"}, bound_superseded: false,
      result: {status: "success", summary: "completed at done", payload: {outcome: "pr_ready"}},
      result_source: "promoted", result_final_state: "done",
      promoted_by: {harness_id: $w, anchor: "anchor-\($w)", label: "observed"},
      different_driver: false, abandoned_rationale: null, progress: []}}} | '"${2:-.}" >"$fake/request"
}

# run SCRIPT ARGS...: as niwa runs it, from the workspace root with a fixed
# environment. The reason is left in $said and the status in $rc.
run() {
  local s=$1 f
  shift
  # The session's own files are old, except in the cases about their age.
  if [ -n "$aged" ]; then
    for f in "$state" "$timeline" "$sess"; do
      if [ -f "$f" ] && [ ! -L "$f" ]; then touch -t 202601021100 "$f"; fi
    done
  fi
  said=$(cd "$root" && env -i PATH="$path" HOME="$home" TMPDIR="$work/case" NIWA_REMOVE_PATH="$inst" NIWA_SESSION_IDS="$ids" \
    NIWA_REMOVE_STEP="${step-reap}" NIWA_REMOVE_SESSIONS_ENDED="${ended-}" CLAUDE_CODE_SESSION_ID="${me-$M}" \
    GH_TOKEN="${token-}" \
    "$shell" ".niwa/answers/$s" "$@" 2>"$work/err")
  rc=$?
  last=$(printf '%s\n' "$said" | tail -n 1)
}
# ago SECONDS FILE...: the files were last changed that long ago. The rest of
# the three are old, and all keep their times.
ago() {
  local at=$(($(date +%s) - $1)) stamp
  shift
  stamp=$(date -d "@$at" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$at" +%Y%m%d%H%M.%S)
  touch -t 202601021100 "$state" "$timeline" "$sess"
  touch -t "$stamp" "$@"
  aged=
}
# its_grep: after "without grep", a grep whose list of counts lacks a file.
its_grep() {
  { echo '#!/bin/sh'; echo "case \$1 in -rcF) $(command -v grep) \"\$@\" | $(command -v sed) '/r1/d' ;; *) exec $(command -v grep) \"\$@\" ;; esac"; } >"$work/min/grep"
  chmod +x "$work/min/grep"
}
# its PROGRAM CODE: CODE runs in its place, with the program itself as $real and
# a file of its own as $n.
its() {
  without "$1"
  printf '#!/bin/sh\nreal=%s\nn=%s\n%s\n' "$tools/$1" "$work/case/n" "$2" >"$work/min/$1"
  chmod +x "$work/min/$1"
}
# breaks PROGRAM [N STATUS [LINES]]: PROGRAM fails once git has listed a clone's
# branches; with N, only its Nth call from then on prints nothing and ends so,
# or with LINES prints only so many lines of what it should and then ends so.
breaks() {
  without git
  rm -f "$work/min/$1"
  real=$(command -v "$1")
  {
    echo '#!/bin/sh'
    echo "case \$* in *for-each-ref*) echo 0 >'$work/case/listed' ;; esac"
    echo "exec $(command -v git) \"\$@\""
  } >"$work/min/git"
  {
    echo '#!/bin/sh'
    echo "if [ -e '$work/case/listed' ]; then"
    echo "  read -r c <'$work/case/listed'; c=\$((c + 1)); echo \$c >'$work/case/listed'"
    echo "  [ '${2-}' != '' ] || exit 1"
    echo "  [ \$c != '${2-}' ] || { [ '${4-}' = '' ] || $real \"\$@\" | $tools/head -n '${4-}'; exit ${3-1}; }"
    echo "fi"
    echo "exec $real \"\$@\""
  } >"$work/min/$1"
  chmod +x "$work/min/git" "$work/min/$1"
}
# its_stat BODY: a stat of its own in place of the system's.
its_stat() {
  without stat
  { echo '#!/bin/sh'; echo "$1"; } >"$work/min/stat"
  chmod +x "$work/min/stat"
}
fail() {
  fails=$((fails + 1))
  echo "FAIL ($shell): $name: $1"
}
# expect STATUS REASON: the status, and what the reason starts with.
expect() {
  cases=$((cases + 1))
  [ "$rc" = "$1" ] || fail "exit $rc, not $1 (said: $last)"
  case $last in "$2"*) ;; *) fail "said \"$last\", not \"$2...\"" ;; esac
  [ "${#last}" -le 200 ] || fail "the reason is longer than the 200 characters niwa keeps"
  [ ! -s "$work/err" ] || fail "wrote to standard error: $(head -n 2 "$work/err")"
  [ -z "$(find "$work/case" -maxdepth 1 -name 'niwa-over.*')" ] || fail "left its temporary folder behind"
}
# over NAME STATUS REASON [CHANGE]: over.sh's answer after CHANGE.
over() { mode_case over "$@"; }
# late: the same for the check right before a removal.
late() { mode_case late "$@"; }
mode_case() {
  name="$1: $2"
  start
  [ -z "${5-}" ] || eval "$5"
  run over.sh "$1"
  expect "$3" "$4"
}
now_ok="not switched on here"
unsure="couldn't check:"
not="not finished:"

# auto: a session nobody spoke for. Its run r1 ended as done with pull request 5.
auto() {
  printf 'on\nkoto 0.62.0\nautomatic\n' >"$switch"
  edit "$fake/word" '.decisions = []'
  jq -nc --arg d "$inst/public/alpha" '{excluded_remote_only: 0, sessions: [
    {id: "anchor-x", kind: "anchor", status: "running", state: "open", execution_dir: $d, parent_workflow: null, finished_at: "2026-01-02T11:00:00Z"},
    {id: "r1", status: "terminal", state: "done", execution_dir: $d, parent_workflow: null, finished_at: "2026-01-02T10:50:00.5Z"}]}' >"$fake/runs"
  echo '{"result":{"payload":{"pr":"https://github.com/example/alpha/pull/5"}}}' >"$fake/status.r1"
  echo '{"data":{"r0":{"one":{"state":"MERGED","mergedAt":"2026-01-02T12:00:00Z"}}}}' >"$fake/gh.merges"
}
# blocked: the same, but r1 ended as done_blocked on the branch work.
blocked() {
  auto
  git -C "$inst/public/alpha" symbolic-ref HEAD refs/heads/work
  edit "$fake/runs" '.sessions[1].state = "done_blocked"'
  echo '{"data":{"r0":{"merged":{"nodes":[{"state":"MERGED","mergedAt":"2026-01-02T12:00:00Z","isCrossRepository":false}]}}}}' >"$fake/gh.merges"
}

# shellcheck disable=SC2016,SC2034  # changes are evaluated in mode_case
suite() {
  # --- Finished, in both ways it can be recorded ---
  over "the manager says so" 0 "finished: the session that started it says so"
  over "a closed request" 0 "finished: its koto request is closed" 'request closed'
  late "the manager says so" 0 "finished: the session that started it says so"
  late "a closed request and a merged pull request" 0 "finished: its koto request is closed" 'request closed'
  over "niwa names it with a trailing slash" 0 "finished:" 'inst=$inst/'

  # --- koto's version ---
  for m in over late; do
    for how in "true" "request closed" "auto" "blocked"; do
      mode_case "$m" "no koto line in the switch file: $how" 2 \
        "kept: finished, but nothing is removed until the switch file names the koto version that fixes koto#1231 and koto#1233" \
        "$how; grep -v '^koto ' \"\$switch\" >\"\$work/new\"; cat \"\$work/new\" >\"\$switch\""
      # This one lists too little, so nothing goes with it.
      mode_case "$m" "koto 0.61.1: $how" 2 \
        "kept: finished, but removing it needs koto 0.62.0 or later (koto#1231, koto#1233), and this machine has 0.61.1" \
        "$how; echo 'koto 0.61.1 (0123abc 2026-01-01T00:00:00Z)' >\"\$fake/version\""
    done
    for v in 0.61.99 0.9.0 0.0.0 0.62.0-rc.1 0.61.9-dev 0.7.100; do
      mode_case "$m" "koto $v is older" 2 "kept: finished, but removing it needs koto 0.62.0 or later" \
        "echo 'koto $v (0123abc 2026-01-01T00:00:00Z)' >\"\$fake/version\""
    done
    for v in 0.62.0 0.62.7 0.100.0 1.0.0 0.62.1-rc.1 0.63.0-dev 1.0.0-rc.1; do
      mode_case "$m" "koto $v is new enough" 0 "finished:" "echo 'koto $v (0123abc 2026-01-01T00:00:00Z)' >\"\$fake/version\""
    done
    mode_case "$m" "a later version is asked for" 2 "kept: finished, but removing it needs koto 0.62.3 or later" \
      'printf "on\nkoto 0.62.3\n" >"$switch"'
    mode_case "$m" "the koto line stands at the end" 0 "finished:" 'printf "on\nkeep worker_two\nkoto 0.9.12\n" >"$switch"'
    for v in "" "koto" "koto 0.62.0" "koto 0.62.0 (0123abc" "koto 0.62 (0123abc x)" "koto 0.62.0.1 (0123abc x)" "koto -rc.1 (0123abc x)" \
      "koto v0.62.0 (0123abc x)" "koto  (0123abc x)" "koto 0..62 (0123abc x)" "koto 9999999.0.0 (0123abc x)" "other 0.62.0 (0123abc x)"; do
      mode_case "$m" "koto's version is '$v'" 2 "$unsure koto's version" "echo '$v' >\"\$fake/version\""
    done
    mode_case "$m" "koto's version fails" 2 "$unsure koto's version" 'echo 3 >"$fake/version.rc"'
    mode_case "$m" "koto's version is cut off" 2 "$unsure koto's version" 'printf "koto 0.62.0 (0123abc x)" >"$fake/version"'
  done
  for bad in "koto " "koto" "koto 0.62" "koto 0.62.0 " "koto  0.62.0" "koto v0.62.0" "koto 0.62.0-rc.1" "koto >=0.62.0" "Koto 0.62.0" "koto 0.62.x"; do
    over "an unreadable koto line: '$bad'" 2 "$now_ok" "printf 'on\n%s\n' '$bad' >\"\$switch\""
    late "an unreadable koto line: '$bad'" 2 "$unsure line 2" "printf 'on\n%s\n' '$bad' >\"\$switch\""
  done
  late "two koto lines" 2 "$unsure" 'echo "koto 0.1.0" >>"$switch"'
  late "a koto line that was cut off" 2 "$unsure the last line" 'printf "on\nkoto 0.62.0" >"$switch"'

  # --- The switch ---
  over "no switch file" 2 "$now_ok: kept: finished, but nothing is removed until" 'rm "$switch"'
  over "no switch file, unfinished" 2 "$now_ok: not finished:" 'rm "$switch"; request open'
  over "no switch file, a manager" 2 "$now_ok: kept:" 'rm "$switch"; edit "$sess" ".dispatch_role = \"manager\""'
  over "no switch folder" 2 "$now_ok" 'rm -r "$home/.config"'
  late "switched off since" 2 "$now_ok: removing finished sessions was switched off again" 'rm "$switch"'
  over "an empty switch file" 2 "$now_ok" ': >"$switch"'
  over "another word" 2 "$now_ok" 'echo off >"$switch"'
  over "a blank first line" 2 "$now_ok" 'printf "\non\n" >"$switch"'
  over "a space after on" 2 "$now_ok" 'echo "on " >"$switch"'
  over "a Windows line end" 2 "$now_ok" 'printf "on\r\n" >"$switch"'
  over "on without a line end" 2 "$now_ok" 'printf on >"$switch"'
  late "a keep line that was cut off" 2 "$unsure the last line" 'printf "on\nkeep worker_o" >"$switch"'
  over "a link" 2 "$now_ok" 'mv "$switch" "$home/elsewhere"; ln -s "$home/elsewhere" "$switch"'
  over "a dangling link" 2 "$now_ok" 'rm "$switch"; ln -s "$home/nowhere" "$switch"'
  over "a folder" 2 "$now_ok" 'rm "$switch"; mkdir "$switch"'
  if [ "$(id -u)" != 0 ]; then
    over "a switch file it can't read" 2 "$now_ok" 'chmod 000 "$switch"'
    over "a switch folder it can't read" 2 "$now_ok" 'chmod 000 "${switch%/*}"'
  fi

  # --- The keep list ---
  over "another session is on it" 0 "finished:" 'printf "on\nkoto 0.62.0\nkeep worker_two\n" >"$switch"'
  over "this one is on it" 2 "kept: this machine's keep list" 'printf "on\nkeep worker_two\nkeep worker_one\n" >"$switch"'
  over "its instance is on it" 2 "kept: this machine's keep list" 'printf "on\nkeep unit\n" >"$switch"'
  late "this one is on it" 2 "kept: this machine's keep list" 'printf "on\nkeep worker_one\n" >"$switch"'
  over "part of a name" 0 "finished:" 'printf "on\nkoto 0.62.0\nkeep worker\n" >"$switch"'
  for bad in "keep" "keep " "keep  worker_two" "keep worker_two worker_three" "Keep worker_two" "remove worker_two" "# a remark" "" "keep *"; do
    over "an unreadable line: '$bad'" 2 "$now_ok" 'printf "on\n%s\nkeep worker_two\n" "$bad" >"$switch"'
  done
  over "a list, and no name on record" 2 "$unsure" 'printf "on\nkeep worker_two\n" >"$switch"; edit "$launch" "del(.session_name)"'

  # --- Who started it, and as what ---
  over "a person's session" 2 "kept:" 'edit "$sess" ".origin = \"hook\""'
  over "not an ephemeral instance" 2 "kept:" 'edit "$sess" ".ephemeral = false"'
  over "started by a person" 2 "kept: a person" 'edit "$launch" ".attribution.kind = \"person\""'
  over "nobody recorded as starter" 2 "$unsure" 'edit "$launch" "del(.attribution)"'
  for role in director manager; do
    over "a $role" 2 "kept:" 'edit "$sess" ".dispatch_role = \"$role\""'
    over "a $role by its launch record" 2 "kept:" 'edit "$launch" ".dispatch_role = \"$role\""'
  done
  over "a coordinator's profile" 2 "kept:" 'edit "$sess" "del(.dispatch_role) | .dispatch_profile = \"coordinator-lean\""'
  over "a manager's profile" 2 "kept:" 'edit "$sess" "del(.dispatch_role) | .dispatch_profile = \"manager\""'
  over "no role on record, but a session that started it" 0 "finished:" \
    'edit "$launch" "del(.dispatch_role)"; edit "$sess" "del(.dispatch_role) | .dispatch_profile = \"worker-lean\""'
  over "no session on record as having started it" 2 "kept: no session is recorded" 'edit "$sess" "del(.parent_session_id)"'
  over "an odd one on record" 2 "$unsure" 'edit "$sess" ".parent_session_id = \"someone\""'
  over "another role" 2 "$unsure" 'edit "$launch" ".dispatch_role = \"config-edit\""'
  over "another role in the session's record" 2 "$unsure" 'edit "$sess" ".dispatch_role = \"config-edit\""'
  over "it started a session that's gone" 2 "kept: it started other sessions" \
    'jq -nc --arg w "$W" "{parent_session: {id: \$w, source: \"observed\"}}" >"$root/.niwa-lineage/$C.json"'
  over "an empty record of who started whom" 2 "$unsure" ': >"$root/.niwa-lineage/$C.json"'
  over "an empty session record" 2 "$unsure" ': >"$root/.niwa/sessions/$C.json"'
  over "no record of who started whom" 2 "$unsure" 'rm -r "$root/.niwa-lineage"'
  over "it started a session that's still here" 2 "kept: it started other sessions" \
    'jq "del(.dispatch_role) | .session_id = \"$C\" | .parent_session_id = \"$W\" | .instance_name = \"other\"" "$sess" >"$root/.niwa/sessions/$C.json"'

  # --- niwa's records ---
  over "no session named" 2 "$unsure" 'ids='
  over "a name that isn't an id" 2 "$unsure" 'ids=../../etc'
  over "no instance named" 2 "$unsure" 'inst='
  over "no session record" 2 "$unsure" 'rm "$sess"'
  over "an empty session record" 2 "$unsure" ': >"$sess"'
  over "half a session record" 2 "$unsure" 'head -c 60 "$sess" >"$work/half"; cat "$work/half" >"$sess"'
  over "another session's record" 2 "$unsure" 'edit "$sess" ".session_id = \"$C\""'
  over "a record for another instance" 2 "$unsure" 'edit "$sess" ".instance_path = \"/elsewhere\""'
  over "no launch record" 2 "$unsure" 'rm "$launch"'
  over "half a launch record" 2 "$unsure" 'head -c 60 "$launch" >"$work/half"; cat "$work/half" >"$launch"'
  over "another session's launch record" 2 "$unsure" 'edit "$launch" ".session_id = \"$C\""'
  over "a broken record beside it" 2 "$unsure" 'echo "{" >"$root/.niwa/sessions/$C.json"'
  over "a second session that isn't finished" 2 "$unsure" 'ids="$W $C"'

  # --- How it stopped ---
  over "a usage limit" 2 "kept: a usage limit" \
    'line assistant 2026-01-02T11:30:00.000Z "{isApiErrorMessage: true, error: \"rate_limit\", message: {stop_reason: \"stop_sequence\"}}" >>"$script"'
  over "another error" 2 "$not" \
    'line assistant 2026-01-02T11:30:00.000Z "{isApiErrorMessage: true, error: \"server_error\", message: {stop_reason: \"stop_sequence\"}}" >>"$script"'
  over "stopped in the middle of a tool" 2 "$not" \
    'line assistant 2026-01-02T11:30:00.000Z "{message: {stop_reason: \"tool_use\"}}" >>"$script"'
  over "a prompt it never answered" 2 "$not" \
    'line user 2026-01-02T11:30:00.000Z "{message: {content: \"one more thing\"}}" >>"$script"'
  over "a helper's line at the end" 0 "finished:" \
    'line user 2026-01-02T13:00:00.000Z "{isSidechain: true, message: {content: \"helper\"}}" >>"$script"'
  over "no transcript" 2 "$unsure" 'rm "$script"'
  over "an empty transcript" 2 "$unsure" ': >"$script"'
  over "a transcript that isn't one" 2 "$unsure" 'echo "hello" >"$script"'

  # --- New work after it was called finished ---
  more='line user 2026-01-02T12:30:00.000Z "{message: {content: \"one more thing\"}}" >>"$script"
    line assistant 2026-01-02T12:40:00.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
  over "a prompt after the word" 2 "$not it was given more to do" "$more"
  over "a prompt after the request was closed" 2 "$not it was given more to do" "request closed; $more"
  over "a queued prompt after the word" 2 "$not it was given more to do" \
    'line attachment 2026-01-02T12:30:00.000Z "{attachment: {type: \"queued_command\"}}" >>"$script"
     line assistant 2026-01-02T12:40:00.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
  # The labels are those of real messages and skill texts.
  over "a message from another session after the word" 2 "$not it was given more to do" \
    'line user 2026-01-02T12:30:00.000Z "{isMeta: true, turnOrigin: \"peer\", promptSource: \"system\", origin: {kind: \"peer\"},
       message: {content: \"one more thing\"}}" >>"$script"
     line assistant 2026-01-02T12:40:00.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
  for label in 'turnOrigin: \"peer\"' 'promptSource: \"system\"' 'origin: {kind: \"peer\"}'; do
    over "a message with only the label $label" 2 "$not it was given more to do" \
      "line user 2026-01-02T12:30:00.000Z \"{isMeta: true, $label, message: {content: \\\"one more thing\\\"}}\" >>\"\$script\"
       line assistant 2026-01-02T12:40:00.000Z '{message: {stop_reason: \"end_turn\"}}' >>\"\$script\""
  done
  over "a message still waiting when the session stopped" 2 "$not it was given more to do" \
    'line queue-operation 2026-01-02T12:30:00.000Z "{operation: \"enqueue\", content: \"one more thing\"}" >>"$script"'
  over "a transcript whose last line was cut off" 2 "$unsure" 'printf "{\"type\":\"user\",\"mess" >>"$script"'
  over "a transcript with a broken line in it" 2 "$unsure" 'echo "{" >"$work/new"; cat "$script" >>"$work/new"; cat "$work/new" >"$script"'
  over "a long transcript, whose end begins inside a line" 0 "finished:" \
    '{ line system 2026-01-02T09:00:00.000Z "{x: (\"y\" * 1100000)}"; cat "$script"; } >"$work/new"; cat "$work/new" >"$script"'
  over "a transcript that's a link" 2 "$unsure" 'mv "$script" "$home/t"; ln -s "$home/t" "$script"'
  if [ "$(id -u)" != 0 ]; then
    over "a folder of transcripts it can't read" 2 "$unsure" 'mkdir "$home/.claude/projects/q"; chmod 0 "$home/.claude/projects/q"'
    over "koto's folder can't be read" 2 "$unsure" 'request open; chmod 0 "$home/.koto"'
    over "one of koto's requests can't be read" 2 "$unsure" \
      'request closed; mkdir "$home/.koto/requests/r2"; : >"$home/.koto/requests/r2/request.jsonl"; chmod 0 "$home/.koto/requests/r2/request.jsonl"'
    late "a folder in the instance can't be read" 2 "$unsure" 'mkdir "$inst/public/beta"; chmod 0 "$inst/public/beta"'
  fi
  over "a skill's text after the word" 0 "finished:" \
    'line user 2026-01-02T12:30:00.000Z "{isMeta: true, message: {content: \"how to\"}}" >>"$script"
     line assistant 2026-01-02T12:40:00.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
  over "a prompt with a picture after the word" 2 "$not it was given more to do" \
    'line user 2026-01-02T12:30:00.000Z "{message: {content: [{type: \"image\"}]}}" >>"$script"
     line assistant 2026-01-02T12:40:00.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
  over "a word without a time" 2 "$unsure" 'edit "$fake/word" "del(.decisions[].decision.time)"'
  over "a word with an odd time" 2 "$unsure" 'edit "$fake/word" ".decisions[].decision.time = \"yesterday\""'

  # --- The manager's word ---
  over "no word and no request" 2 "$not nobody" 'edit "$fake/word" ".decisions = []"'
  over "the word taken back" 2 "$not nobody" 'edit "$fake/word" ".decisions[].status = \"reversed\""'
  # As koto shows a take-back it can't read: the word is still in effect.
  for m in over late; do
    mode_case "$m" "the record that takes the word back is damaged" 2 "$unsure koto can't read all of its records" \
      'edit "$fake/word" ".decisions += [{detail: \"it does not parse\", id: \"000000000002\", reason: \"integrity\", session: \"anchor-$M\", status: \"unreadable\"}]"'
    mode_case "$m" "a record of the dispatcher has another shape" 2 "$unsure koto can't read all" 'edit "$fake/word" ".decisions += [{status: \"in-effect\"}]"'
  done
  over "a word about another session" 2 "$not nobody" 'edit "$fake/word" ".decisions[].decision.subject.what = \"finished:$C\""'
  over "another outcome" 2 "$not nobody" 'edit "$fake/word" ".decisions[].decision.outcome = \"declined\""'
  over "nobody dispatched it" 2 "$not nobody" 'edit "$fake/origin" ".origin = {state: \"none\"}"'
  over "a starter koto can't name" 2 "$unsure" 'edit "$fake/origin" ".origin = {state: \"unreadable\"}"'
  over "an answer about another session" 2 "$unsure" 'edit "$fake/word" ".session = \"anchor-$C\""'
  for n in origin word; do
    over "koto fails at $n" 2 "$unsure" 'echo 1 >"$fake/$n.rc"'
    over "koto prints nothing at $n" 2 "$unsure" ': >"$fake/$n"'
    over "koto prints half an answer at $n" 2 "$unsure" 'head -c 30 "$fake/$n" >"$work/half"; cat "$work/half" >"$fake/$n"'
    late "koto warns at $n" 2 "$unsure" 'echo "warning: using the local copy" >"$fake/$n.err"'
  done
  late "the word taken back on another machine" 2 "$not nobody" \
    'cp "$fake/word" "$fake/word.local"; edit "$fake/word" ".decisions[].status = \"reversed\""; cp "$fake/word" "$fake/word.shared"'
  over "the same, with only the local copy to read" 0 "finished:" \
    'cp "$fake/word" "$fake/word.local"; edit "$fake/word" ".decisions[].status = \"reversed\""; cp "$fake/word" "$fake/word.shared"'

  # --- A koto request ---
  over "an open request" 2 "$not its koto request is still open" 'request open'
  over "a request closed without a result" 2 "$not" 'request closed ".legs.work.result = null"'
  over "a request that ended in failure" 2 "$not" 'request closed ".legs.work.result.status = \"failure\""'
  over "a second part that ended in failure" 2 "$not" \
    'request closed ".legs.more = (.legs.work | .result.status = \"failure\")"'
  # part STATUS FINAL_STATE OUTCOME: how the session's part in the request ended.
  part() {
    request closed ".legs.work |= (.result.status = \"$1\" | .result_final_state = \"$2\" | .result.payload.outcome = \"$3\")"
  }
  while read -r a b c; do
    over "a request whose part ended as $b, $c" 0 "finished:" "part $a $b $c"
  done <<'EOF'
success done pr_ready
success done ready-awaiting-merge
success merged merged
success ready_awaiting_merge ready-awaiting-merge
EOF
  while read -r a b c; do
    over "a request whose part ended as $a, $b, $c" 2 "$not its koto request was closed without finished work" "part $a $b $c"
  done <<'EOF'
success done_cancelled cancelled
success abandoned abandoned
success done_abandonment abandonment
success done_stopped scope-ended-early
success done_stopped waiting
success paused_awaiting_merges paused-awaiting-merges
success paused_for_review paused-for-review
success done_full_run scoped
success done deferred
failure cancelled cancelled
failure done_waiting waiting
failure done_error error
failure done_blocked error
failure done_refused refused
EOF
  over "a request with a plan and then the work" 0 "finished:" 'request closed ".legs.plan = (.legs.work
    | .result_final_state = \"done_full_run\" | .result.payload.outcome = \"scoped\")"'
  over "a request without a payload" 0 "finished:" 'request closed "del(.legs.work.result.payload)"'
  over "a request closed as blocked" 2 "$not its koto request was closed as blocked" 'part failure done_blocked blocked'
  over "a request given up after the work" 2 "$not its koto request was closed as abandoned" \
    'request closed ".close_disposition = \"request_abandoned\""'
  over "a request without the way it was closed" 2 "$unsure" 'request closed "del(.close_disposition)"'
  over "a request in another shape" 2 "$unsure" 'request closed ".legs = [.legs.work]"'
  over "a request it gave up" 2 "$not" 'request closed ".legs.work.disposition = \"abandoned\""'
  over "a refused result" 2 "$not" 'request closed ".legs.work.result_source = \"refused\""'
  over "a request that only mentions it" 2 "$not nobody" 'request closed ".legs.work.bound_by = null | .legs.work.promoted_by = null"'
  over "a request without a closing time" 2 "$unsure" 'request closed; echo "{\"id\":\"$W\"}" >"$home/.koto/requests/r1/request.jsonl"'
  over "grep warns while it searches the requests" 2 "$unsure koto's requests can't be searched" \
    'request closed; its grep "case \$1 in -rcF) echo warning >&2 ;; esac; exec \$real \"\$@\""'
  over "the clock says nothing" 2 "$unsure the time can't be read" 'its date "exit 0"'
  over "koto fails at the request" 2 "$unsure" 'request closed; echo 1 >"$fake/request.rc"'
  over "koto prints nothing at the request" 2 "$unsure" 'request closed; : >"$fake/request"'
  over "one closed and one open request" 2 "$not its koto request is still open" \
    'request closed; mkdir "$home/.koto/requests/r2"; cp "$home/.koto/requests/r1/request.jsonl" "$home/.koto/requests/r2/"
     jq -c ".request_state = \"open\"" "$fake/request" >"$work/open"; cat "$work/open" >"$fake/request"'
  late "a closed request, and only a fork's pull request was merged" 2 "$not its koto request is closed, but" \
    'request closed; edit "$fake/gh" ".data.b0.merged.nodes[0].isCrossRepository = true"'
  late "a closed request, and it isn't said where the merged one came from" 2 "$unsure" \
    'request closed; edit "$fake/gh" ".data.b0.merged.nodes[0] = {}"'
  late "a closed request and no merged pull request" 2 "$not its koto request is closed, but" \
    'request closed; edit "$fake/gh" ".data.b0.merged.nodes = []"'

  # --- An open koto run keeps a session, whoever called it finished ---
  for m in over late; do
    mode_case "$m" "the manager's word, and an open run" 2 "$not one of its koto runs" 'echo 1 >"$fake/needed.rc"'
    mode_case "$m" "a closed request, and an open run" 2 "$not one of its koto runs" 'request closed; echo 1 >"$fake/needed.rc"'
    mode_case "$m" "koto says nothing about whether a run is open" 2 "$unsure" ': >"$fake/needed"'
    mode_case "$m" "koto's no was cut off" 2 "$unsure" 'printf "not n" >"$fake/needed"'
    mode_case "$m" "koto says no, and one line more" 2 "$unsure" 'echo "one session was refused" >>"$fake/needed"'
    mode_case "$m" "koto can't say whether a run is open" 2 "$unsure" 'echo 2 >"$fake/needed.rc"'
    mode_case "$m" "a koto without that question" 2 "$unsure" 'echo 64 >"$fake/needed.rc"'
  done

  # --- Its files must have been unchanged for ten minutes ---
  soon="$not its files changed in the last 10 minutes; it stays so that a scheduled copy of them can finish"
  for m in over late; do
    for f in state timeline sess; do
      mode_case "$m" "its $f changed just under ten minutes ago" 2 "$soon" 'ago 590 "${!f}"'
      mode_case "$m" "its $f changed just over ten minutes ago" 0 "finished:" 'ago 601 "${!f}"'
      mode_case "$m" "its $f changed in the future" 2 "$soon" 'ago -300 "${!f}"'
    done
    for f in state timeline; do
      mode_case "$m" "its $f is a link" 2 "$unsure its $(basename "${!f}") is missing" \
        'cp "${!f}" "$home/other"; rm "${!f}"; ln -s "$home/other" "${!f}"'
    done
    mode_case "$m" "no state.json" 2 "$unsure its state.json is missing, so this never removes it; clean it up by hand" 'rm "$state"'
    mode_case "$m" "no timeline.jsonl" 2 "$unsure its timeline.jsonl is missing, so this never removes it; clean it up by hand" 'rm "$timeline"'
    mode_case "$m" "no job folder" 2 "$unsure its state.json is missing, so this never removes it; clean it up by hand" 'rm -r "$home/.claude/jobs"'
    mode_case "$m" "no stat" 2 "$unsure when its files last changed" 'without stat'
    mode_case "$m" "stat fails" 2 "$unsure when its files last changed" 'its_stat "exit 1"'
    mode_case "$m" "stat prints nothing" 2 "$unsure when its files last changed" 'its_stat :'
    mode_case "$m" "stat prints something else" 2 "$unsure when its files last changed" 'its_stat "echo yesterday"'
    mode_case "$m" "stat prints a time before 1970" 2 "$unsure when its files last changed" 'its_stat "echo -5"'
    mode_case "$m" "Linux's stat, old files" 0 "finished:" 'its_stat "[ \"\$1 \$2\" = \"-c %Y\" ] && echo 1767351600"'
    mode_case "$m" "macOS's stat, old files" 0 "finished:" 'its_stat "[ \"\$1 \$2\" = \"-f %m\" ] && echo 1767351600"'
    mode_case "$m" "macOS's stat, new files" 2 "$soon" 'its_stat "[ \"\$1 \$2\" = \"-f %m\" ] && /bin/date +%s"'
  done

  # --- automatic.sh: nobody's word, but its koto runs ended and its work was merged ---
  # another FILTER: a second run, r2, changed by FILTER, in the same folder.
  another() { edit "$fake/runs" ".sessions += [.sessions[1] | .id = \"r2\" | $1]"; }
  soon() { date -u +%Y-%m-%dT%H:%M:%SZ; }
  did="finished: its koto runs ended, and its pull request was merged"
  for m in over late; do
    mode_case "$m" "automatic: a run that ended as done" 0 "$did" auto
    mode_case "$m" "automatic: a run that ended as done_blocked" 0 "$did" blocked
    mode_case "$m" "automatic: its files changed just now" 2 "$soon" 'auto; ago 5 "$state"'
    mode_case "$m" "automatic: without its line in the switch file" 2 "$not nobody has recorded" 'auto; echo on >"$switch"'
    mode_case "$m" "automatic: the keep list wins" 2 "kept:" 'auto; echo "keep worker_one" >>"$switch"'
    mode_case "$m" "automatic: the keep list wins over the manager's word" 2 "kept:" 'echo "keep worker_one" >>"$switch"'
    mode_case "$m" "automatic: a failed request that the search leaves out" 2 "$unsure koto's requests can't be searched" \
      'auto; request closed ".legs.work.result.status = \"failure\""; without grep; its_grep'
    mode_case "$m" "automatic: an open run" 2 "$not its koto run r1 hasn't ended" 'auto; edit "$fake/runs" ".sessions[1].status = \"running\""'
    mode_case "$m" "automatic: a second run that's open" 2 "$not its koto run r2" 'auto; another ".status = \"running\""'
    mode_case "$m" "automatic: an open run under another one" 2 "$not its koto run r2" \
      'auto; another ".status = \"running\" | .parent_workflow = \"r1\""'
    mode_case "$m" "automatic: an unreadable run" 2 "$not its koto run r1" 'auto; edit "$fake/runs" ".sessions[1].status = \"unreadable\""'
    mode_case "$m" "automatic: a cancelled run" 2 "$not its koto run r1" 'auto; edit "$fake/runs" ".sessions[1].status = \"cancelled\""'
    # Its branch was merged afterwards, which counts for done_blocked alone.
    for e in cancelled done_cancelled abandoned done_waiting done_refused; do
      mode_case "$m" "automatic: a run that ended as $e, then a merge" 2 "$not its koto run r1 ended as $e" \
        "blocked; edit \"\$fake/runs\" '.sessions[1].state = \"$e\"'"
    done
    mode_case "$m" "automatic: a run that ended in another way" 2 "$not its koto run r1 ended as done_error" \
      'auto; edit "$fake/runs" ".sessions[1].state = \"done_error\""'
    mode_case "$m" "automatic: no run" 2 "$not nobody has recorded its work as finished, and" 'auto; edit "$fake/runs" "del(.sessions[1])"'
    mode_case "$m" "automatic: a run without a pull request" 2 "$not its last koto run opened no" \
      'auto; echo "{\"result\":{\"payload\":{\"pr\":\"\"}}}" >"$fake/status.r1"'
    mode_case "$m" "automatic: an earlier blocked run in the same folder" 0 "$did" \
      'auto; another ".state = \"done_blocked\" | .finished_at = \"2026-01-02T10:10:00Z\""'
    mode_case "$m" "automatic: a later error in the same folder" 2 "$not its koto run r2 ended" \
      'auto; another ".state = \"done_error\" | .finished_at = \"2026-01-02T10:55:00Z\""'
    mode_case "$m" "automatic: an earlier error in another folder" 2 "$not its koto run r2 ended" \
      'auto; another ".state = \"done_error\" | .finished_at = \"2026-01-02T10:10:00Z\" | .execution_dir += \"/x\""'
    mode_case "$m" "automatic: a run that ended a moment ago" 2 "$not its last work was less than" \
      'auto; edit "$fake/runs" ".sessions[1].finished_at = \"$(soon)\""'
    mode_case "$m" "automatic: written in a moment ago" 2 "$not its last work was less than" \
      'auto; line assistant "$(soon)" "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
    mode_case "$m" "automatic: blocked, and its folder is gone" 2 "$unsure the folder of its koto run r1" \
      'blocked; edit "$fake/runs" ".sessions[1].execution_dir += \"/x\""'
    mode_case "$m" "automatic: blocked, and no branch checked out" 2 "$unsure its koto run r1 can't be matched" \
      'blocked; git -C "$inst/public/alpha" checkout -q --detach work'
    mode_case "$m" "automatic: koto fails at the runs" 2 "$unsure" 'auto; echo 1 >"$fake/runs.rc"'
    mode_case "$m" "automatic: koto prints nothing at the runs" 2 "$unsure" 'auto; : >"$fake/runs"'
    mode_case "$m" "automatic: koto prints half its runs" 2 "$unsure" 'auto; head -c 90 "$fake/runs" >"$work/half"; cat "$work/half" >"$fake/runs"'
    mode_case "$m" "automatic: a run without a time" 2 "$unsure" 'auto; edit "$fake/runs" "del(.sessions[1].finished_at)"'
    mode_case "$m" "automatic: koto fails at the run" 2 "$unsure" 'auto; echo 1 >"$fake/status.r1.rc"'
    for call in runs status.r1; do
      mode_case "$m" "automatic: koto refuses the session: $call" 2 "$unsure" \
        'auto; echo 3 >"$fake/$call.rc"; echo "error: session refused" >"$fake/$call.err"; : >"$fake/$call"'
    done
    mode_case "$m" "automatic: a run without a result" 2 "$unsure" 'auto; echo "{}" >"$fake/status.r1"'
    mode_case "$m" "automatic: a pull request elsewhere" 2 "$unsure" \
      'auto; echo "{\"result\":{\"payload\":{\"pr\":\"https://example.org/5\"}}}" >"$fake/status.r1"'
    mode_case "$m" "automatic: automatic.sh is missing" 2 "$unsure automatic.sh" 'auto; rm "$root/.niwa/answers/automatic.sh"'
    mode_case "$m" "automatic: automatic.sh is empty" 2 "$unsure automatic.sh" 'auto; : >"$root/.niwa/answers/automatic.sh"'
    mode_case "$m" "automatic: automatic.sh was cut off" 2 "$unsure automatic.sh" \
      'auto; sed "/^# merged_since:/,\$d" "$scripts/automatic.sh" >"$root/.niwa/answers/automatic.sh"'
    mode_case "$m" "automatic: blocked, on the default branch" 2 "$unsure its koto run r1 can't be matched" \
      'blocked; git -C "$inst/public/alpha" symbolic-ref HEAD refs/heads/main'
    mode_case "$m" "automatic: blocked, and no default branch known" 2 "$unsure the default branch" \
      'blocked; git -C "$inst/public/alpha" symbolic-ref -d refs/remotes/origin/HEAD'
  done
  # The run ended as done_blocked, its request was closed as blocked and given
  # up, and the pull request merged afterwards.
  asked='blocked; edit "$fake/request" ".legs.work |= (.result.status = \"failure\" | .result_final_state = \"done_blocked\"
    | .result.payload.outcome = \"blocked\") | .close_disposition = \"request_abandoned\""'
  for m in over late; do
    mode_case "$m" "automatic: a request closed as blocked" 0 "$did" "request closed; $asked"
    mode_case "$m" "without automatic: a request closed as blocked" 2 "$not its koto request was closed as blocked" \
      "request closed; $asked; echo on >\"\$switch\""
    mode_case "$m" "automatic: a request given up after the work" 0 "$did" \
      'request closed ".close_disposition = \"request_abandoned\""; auto'
    mode_case "$m" "automatic: a request closed as failed" 2 "$not its koto request was closed without" \
      'part failure done_error error; auto'
    mode_case "$m" "automatic: a request that's open" 2 "$not its koto request is still open" 'request open; auto'
  done
  late "automatic: a request closed as blocked, and never merged" 2 "$not a koto run ended without" \
    "request closed; $asked"'; echo "{\"data\":{\"r0\":{\"merged\":{\"nodes\":[]}}}}" >"$fake/gh.merges"'
  merges() { printf '{"data":{"r0":%s}}\n' "$1" >"$fake/gh.merges"; }
  late "automatic: its pull request is open" 2 "$not a pull request of one" 'auto; merges "{\"one\":{\"state\":\"OPEN\",\"mergedAt\":null}}"'
  late "automatic: its pull request was closed" 2 "$not a koto run ended without" 'auto; merges "{\"one\":{\"state\":\"CLOSED\",\"mergedAt\":null}}"'
  late "automatic: merged a moment ago" 2 "$not its last work was less" 'auto; merges "{\"one\":{\"state\":\"MERGED\",\"mergedAt\":\"$(soon)\"}}"'
  late "automatic: blocked, and merged before it ended" 2 "$not a koto run ended without" \
    'blocked; merges "{\"merged\":{\"nodes\":[{\"state\":\"MERGED\",\"mergedAt\":\"2026-01-02T10:00:00Z\",\"isCrossRepository\":false}]}}"'
  late "automatic: blocked, and only a fork's was merged" 2 "$not a koto run ended without" \
    'blocked; edit "$fake/gh.merges" ".data.r0.merged.nodes[0].isCrossRepository = true"'
  late "automatic: blocked, and it isn't said where it came from" 2 "$unsure" \
    'blocked; edit "$fake/gh.merges" "del(.data.r0.merged.nodes[0].isCrossRepository)"'
  late "automatic: blocked, and never merged" 2 "$not a koto run ended without" 'blocked; merges "{\"merged\":{\"nodes\":[]}}"'
  older='another ".finished_at = \"2026-01-02T10:10:00Z\" | .execution_dir += \"/x\""
    echo "{\"result\":{\"payload\":{\"pr\":\"https://github.com/example/beta/pull/6\"}}}" >"$fake/status.r2"'
  late "automatic: an earlier run's pull request is open" 2 "$not a pull request of one" \
    'auto; eval "$older"; edit "$fake/gh.merges" ".data.r1 = {one: {state: \"OPEN\"}}"'
  late "automatic: an earlier run's pull request was closed" 0 "$did" \
    'auto; eval "$older"; edit "$fake/gh.merges" ".data.r1 = {one: {state: \"CLOSED\"}}"'
  late "automatic: GitHub leaves an earlier run out" 2 "$unsure" 'auto; eval "$older"'
  late "automatic: an open question" 2 "$not a question" 'auto; edit "$fake/questions" ".questions = [{id: \"q1\"}]"'
  late "automatic: another branch's pull request is open" 2 "$not pull request #7" 'auto; edit "$fake/gh" ".data.b0.open.nodes = [{number: 7}]"'
  late "automatic: gh prints nothing" 2 "$unsure" 'auto; : >"$fake/gh.merges"'
  late "automatic: gh answers with an error" 2 "$unsure" 'auto; edit "$fake/gh.merges" ".errors = [{message: \"no\"}]"'
  late "automatic: gh prints half an answer" 2 "$unsure" 'auto; printf "{\"data\":{\"r0\":" >"$fake/gh.merges"'
  late "automatic: an unknown state" 2 "$unsure" 'auto; merges "{\"one\":{\"state\":\"ODD\"}}"'
  name="automatic: what gh is asked"
  start
  auto
  run over.sh late
  grep -q 'r0:repository(owner:"example",name:"alpha"){one:pullRequest(number:5){state mergedAt}}' "$fake/gh.calls" || fail "asked: $(cat "$fake/gh.calls")"
  start
  blocked
  run over.sh late
  grep -q 'r0:repository(owner:"example",name:"alpha"){merged:pullRequests(headRefName:"work",states:MERGED' "$fake/gh.calls" ||
    fail "asked: $(cat "$fake/gh.calls")"

  # --- Open questions and pull requests: only the late check can read them ---
  question='edit "$fake/questions" ".questions = [{id: \"q1\"}]"'
  pull='edit "$fake/gh" ".data.b0.open.nodes = [{number: 7}]"'
  over "an open question" 0 "finished:" "$question"
  late "an open question" 2 "$not a question" "$question"
  over "an open pull request" 0 "finished:" "$pull"
  late "an open pull request" 2 "$not pull request #7 is still open" "$pull"
  late "no pull request, with the manager's word" 0 "finished:" 'edit "$fake/gh" ".data.b0.merged.nodes = []"'
  # Which session an unread record is filed under doesn't matter: it may hold a
  # question for this one.
  for r in "\"anchor-$W\"" "\"anchor-$M\"" "\"anchor-x\"" "{}" "null" "{\"session\": \"anchor-x\", \"reason\": \"unreadable\"}"; do
    late "a record koto couldn't read: $r" 2 "$unsure koto can't read all of its records" "edit \"\$fake/questions\" '.unread = [$r]'"
  done
  late "unread isn't a list" 2 "$unsure koto can't read all" 'edit "$fake/questions" ".unread = \"some\""'
  late "unread is empty" 0 "finished:" 'edit "$fake/questions" ".unread = []"'
  late "a part of koto's answer this doesn't know" 2 "$unsure koto's list of open questions has a field that these scripts don't know: \"unreadable\"" 'edit "$fake/questions" ".unreadable = [{part: \"a session\"}]"'
  late "a number this doesn't know" 2 "$unsure koto's list of open questions has a field that these scripts don't know: \"left_out\"" 'edit "$fake/questions" ".left_out = 2"'
  late "a part this doesn't know, and it's empty" 0 "finished:" 'edit "$fake/questions" ".left_out = 0 | .limits = []"'
  late "another version of koto's answer" 2 "$unsure koto can't list" 'edit "$fake/questions" ".v = 2"'
  records='r="$fake/anchor-$W/ctx/koto/decisions"; mkdir -p "$r"; echo "{\"kind\": \"judgment\"}" >"$r/000000000001"; '
  late "its question records are whole" 0 "finished:" "$records"
  late "a question record that's cut off" 2 "$unsure its question records" "$records"'printf "{\"kind\": \"esc" >"$r/000000000002"'
  late "a question record that's empty" 2 "$unsure its question records" "$records"': >"$r/000000000002"'
  late "a question record that's too large" 2 "$unsure its question records" "$records"'
    { printf "{\"kind\": \"escalate\", \"text\": \""; head -c 16384 /dev/zero | tr "\\000" a; echo "\"}"; } >"$r/000000000002"'
  late "a large question record koto still reads" 0 "finished:" "$records"'
    { printf "{\"kind\": \"escalate\", \"text\": \""; head -c 16000 /dev/zero | tr "\\000" a; echo "\"}"; } >"$r/000000000002"'
  late "a question record that's a link" 2 "$unsure its question records" "$records"'mv "$r/000000000001" "$r/../one"; ln -s "$r/../one" "$r/000000000001"'
  late "a question record of another shape" 2 "$unsure its question records" "$records"'echo "[]" >"$r/000000000002"'
  if [ "$(id -u)" != 0 ]; then
    late "a question record it can't open" 2 "$unsure its question records" "$records"': >"$r/000000000002"; chmod 0 "$r/000000000002"'
    late "its question records can't be opened" 2 "$unsure its question records" "$records"'chmod 0 "$r"'
  fi
  late "koto fails at the questions" 2 "$unsure" 'echo 1 >"$fake/questions.rc"'
  late "koto prints nothing at the questions" 2 "$unsure" ': >"$fake/questions"'
  late "koto warns at the questions" 2 "$unsure" 'echo "warning: using the local copy" >"$fake/questions.err"'
  late "koto set up for another store" 2 "$unsure" 'echo local >"$fake/backend"'
  late "no record of the store" 2 "$unsure" 'rm -r "$fake/anchor-$W"'
  late "gh fails" 2 "$unsure" 'echo 1 >"$fake/gh.rc"'
  late "gh prints nothing" 2 "$unsure" ': >"$fake/gh"'
  late "gh prints half an answer" 2 "$unsure" 'printf "{\"data\":{\"b0\":" >"$fake/gh"'
  late "gh answers with an error" 2 "$unsure" 'edit "$fake/gh" ".errors = [{message: \"no\"}]"'
  late "gh leaves a repository out" 2 "$unsure" 'edit "$fake/gh" ".data.b0 = null"'
  late "gh answers for fewer branches" 2 "$unsure" 'git -C "$inst/public/alpha" branch more'
  late "a repository that isn't on GitHub" 2 "$unsure" 'git -C "$inst/public/alpha" remote set-url origin /srv/alpha.git'
  late "a repository without a remote" 2 "$unsure" 'git -C "$inst/public/alpha" remote remove origin; git -C "$inst/public/alpha" branch work2'
  late "a repository git can't read" 2 "$unsure" 'echo broken >"$inst/public/alpha/.git/HEAD"'
  late "no repository" 2 "$unsure" 'rm -rf "$inst/public"'
  late "only the default branch" 0 "finished:" 'git -C "$inst/public/alpha" branch -q -D work'
  # Each program the lookup uses fails from the first time it's needed there.
  # The instance's branches are listed right before.
  for t in jq mv cat; do
    late "$t fails while the branches are looked up" 2 "$unsure" "$pull; breaks $t"
  done
  # Once per call of jq in the lookup, so that each of them has to be checked.
  for k in 1 2 3 4 5; do
    late "jq fails at step $k of the lookup" 2 "$unsure" "$pull; breaks jq $k 5"
    late "jq says nothing at step $k of the lookup" 2 "$unsure" "$pull; breaks jq $k 0"
    late "jq answers and still fails at step $k of the lookup" 2 "$unsure" "$pull; breaks jq $k 5 99"
  done
  late "git leaves a branch out the first time" 2 "$unsure the branches" \
    "$pull; its git 'case \$* in *for-each-ref*) [ -e \$n ] || { : >\$n; \$real \"\$@\" | grep -v ^work; exit; } ;; esac; exec \$real \"\$@\"'"
  late "mv moves the names and still fails" 2 "$unsure" "$pull; its mv 'case \$2 in */names) \$real \"\$@\"; exit 5 ;; esac; exec \$real \"\$@\"'"
  late "cat adds the names and still fails" 2 "$unsure" "$pull; breaks cat 3 5 99"
  more='git -C "$inst/public/alpha" branch work2'
  late "a name is lost when they're listed" 2 "$unsure its branches can't be looked up" "$more; breaks jq 1 0 2"
  late "a name is lost when they're added" 2 "$unsure its branches can't be looked up" "$more; breaks cat 3 0 1"
  late "an open pull request in a repository called .github" 2 "$not pull request #7" \
    'mkdir "$inst/public/.github"; cp -R "$inst/public/alpha/.git" "$inst/public/.github/.git"; git -C "$inst/public/.github" branch -m work other
     edit "$fake/gh" ".data.b1 = {open: {nodes: [{number: 7}]}, merged: {nodes: []}}"'
  late "a clone without branches" 2 "$unsure the branches" \
    'git -C "$inst/public/alpha" checkout -q --detach; git -C "$inst/public/alpha" branch -q -D main work'
  late "a merge that may be the default branch's" 2 "$unsure the default branch" \
    'request closed; git -C "$inst/public/alpha" symbolic-ref -d refs/remotes/origin/HEAD'
  late "koto says a run isn't open, and something else too" 2 "$unsure" 'echo "one session was refused" >"$fake/needed"'
  # koto refuses a session it accepted before: a message, and a status that
  # isn't 0.
  for call in origin word needed questions backend; do
    late "koto refuses the session: $call" 2 "$unsure" \
      'echo 3 >"$fake/$call.rc"; echo "error: session refused" >"$fake/$call.err"; : >"$fake/$call"'
  done
  late "a branch git can't read" 2 "$unsure the branches" ': >"$inst/public/alpha/.git/refs/heads/broken"'
  late "an open pull request without its number" 2 "$unsure" 'edit "$fake/gh" ".data.b0.open.nodes = [{}]"'
  late "koto only warns when asked whether a run is open" 2 "$unsure" 'echo "warning: stale" >"$fake/needed.err"'
  late "a repository that is a worktree" 2 "$unsure one of its repositories" 'mkdir "$inst/public/beta"; echo "gitdir: x" >"$inst/public/beta/.git"'
  late "a repository that is a link" 2 "$unsure one of its repositories" 'mkdir "$inst/public/beta"; ln -s ../alpha/.git "$inst/public/beta/.git"'
  late "a branch pushed under another name" 2 "$not pull request #7" \
    'git -C "$inst/public/alpha" config branch.work.remote origin; git -C "$inst/public/alpha" config branch.work.merge refs/heads/pushed
     echo "{\"data\":{\"b0\":{\"open\":{\"nodes\":[{\"number\":7}]},\"merged\":{\"nodes\":[]}},\"b1\":{\"open\":{\"nodes\":[]},\"merged\":{\"nodes\":[]}}}}" >"$fake/gh"'
  name="late: what gh is asked"
  start
  run over.sh late
  grep -q 'repository(owner:"example",name:"alpha"){open:pullRequests(headRefName:"work",states:OPEN' "$fake/gh.calls" ||
    fail "asked: $(cat "$fake/gh.calls")"
  name="over: what koto is asked"
  start
  run over.sh
  grep "^shared" "$fake/calls" | grep -qvx "shared version" && fail "read the configured store, for which niwa hands it no credentials"
  [ ! -e "$fake/gh.calls" ] || fail "asked GitHub"

  # --- Missing tools, and time ---
  for t in jq koto; do
    over "no $t" 2 "$unsure $t isn't installed" 'without "$t"'
  done
  for t in git gh; do
    late "no $t" 2 "$unsure $t isn't installed" 'without "$t"'
  done
  over "no temporary folder" 2 "$now_ok" 'without mktemp'
  name="over: koto hangs"
  start
  : >"$fake/word.hang"
  s=$(date +%s)
  run over.sh
  t=$(($(date +%s) - s))
  expect 2 "$unsure reading the records took longer"
  [ "$t" -le 5 ] || fail "took $t seconds, not 3"
  clock=$home/.local/state/tsukumogami/over/pass
  # earlier SECONDS: the last pass began SECONDS earlier than it did.
  earlier() {
    read -r at rest <"$clock"
    echo "$((at - $1)) $rest" >"$clock"
  }
  # other NAME: asks about another instance.
  other() {
    inst=$root/$1
    mkdir -p "$inst"
    run over.sh
    inst=$root/unit
  }
  name="over: the next session after a hang"
  s=$(date +%s)
  other second
  t=$(($(date +%s) - s))
  expect 2 "$unsure the time for one pass was used up"
  [ "$t" -le 1 ] || fail "took $t seconds"
  name="over: the next pass repeats what's known"
  rm "$fake/word.hang"
  earlier 60
  run over.sh
  expect 2 "$unsure reading the records took longer"
  name="over: and looks at the one that missed out"
  other second
  expect 2 "$unsure niwa's record"
  name="over: once every session had its turn"
  earlier 60
  run over.sh
  expect 0 "finished:"
  name="over: a pass from the future"
  echo "$(($(date +%s) + 9000)) all" >"$clock"
  run over.sh
  expect 0 "finished:"
  name="over: a broken note about the pass"
  echo "x y z" >"$clock"
  run over.sh
  expect 0 "finished:"
  if [ "$(id -u)" != 0 ]; then
    over "the pass can't be noted" 2 "$unsure the time a pass takes" 'mkdir -p "$home/.local/state"; chmod 500 "$home/.local/state"'
  fi
  name="over: fifty sessions, and koto hangs"
  start
  : >"$fake/word.hang"
  s=$(date +%s)
  for i in 1 2 3 4 5 6 7 8 9 10; do
    for k in a b c d e; do
      inst=$root/u$i$k
      mkdir "$inst"
      edit "$sess" '.instance_path = $p' --arg p "$inst"
      run over.sh
      [ "$rc" = 2 ] || fail "exit $rc"
    done
  done
  t=$(($(date +%s) - s))
  cases=$((cases + 1))
  [ "$t" -le 15 ] || fail "the fifty took $t seconds"
  for sig in TERM HUP; do
    name="over: stopped by $sig"
    start
    : >"$fake/word.hang"
    (cd "$root" && exec env -i PATH="$path" HOME="$home" TMPDIR="$work/case" NIWA_REMOVE_PATH="$inst" NIWA_SESSION_IDS="$W" \
      "$shell" .niwa/answers/over.sh >"$work/stopped" 2>/dev/null) &
    pid=$!
    sleep 1
    kill -"$sig" "$pid"
    wait "$pid"
    rc=$?
    last=$(tail -n 1 "$work/stopped")
    : >"$work/err"
    expect 2 "$unsure reading the records took longer"
  done

  # --- before-remove.sh: which removals it touches ---
  gone() {
    [ ! -e "$fake/calls" ] || fail "asked koto"
    [ ! -e "$store" ] || fail "copied notes"
  }
  for s in destroy destroy-workspace watch-discard worktree-sweep reap-backstop retire ""; do
    name="before-remove: the step '$s'"
    start
    echo '{"at":"x"}' >"$fake/questions"
    step=$s run before-remove.sh
    expect 0 ""
    gone
  done
  name="before-remove: a session a manager retired"
  start
  edit "$inst/.niwa/retired.json" '.marked_by.writer = "retire"'
  run before-remove.sh
  expect 0 ""
  gone
  name="before-remove: no mark"
  start
  rm "$inst/.niwa/retired.json"
  run before-remove.sh
  expect 0 ""
  gone
  name="before-remove: a session that's gone"
  start
  ended=1 run before-remove.sh
  expect 0 ""
  gone
  for bad in '{' '{}' '{"marked_by":{"writer":"pass"}}' ''; do
    name="before-remove: a mark that says '$bad'"
    start
    printf '%s' "$bad" >"$inst/.niwa/retired.json"
    run before-remove.sh
    expect 2 "$unsure niwa's mark"
  done

  # --- before-remove.sh: the late check decides ---
  name="before-remove: finished"
  start
  run before-remove.sh
  expect 0 "finished: checked again, and 1 of its notes copied"
  [ "$(cat "$copy/tmp/note.md" 2>/dev/null)" = "a note" ] || fail "the note wasn't copied"
  [ -f "$copy/LEFT-OUT.txt" ] || fail "there's no list of what was left out"
  [ -z "$(find "$store" -name '.part-*' -o -name .queue)" ] || fail "left a half-made copy"
  # shellcheck disable=SC2012
  case $(ls -ld "$copy") in drwx------*) ;; *) fail "others can read the copy" ;; esac
  for text in '' 'exit 0' 'echo done'; do
    name="before-remove: an over.sh that is only '$text'"
    start
    printf '%s\n' "$text" >"$root/.niwa/answers/over.sh"
    run before-remove.sh
    expect 2 "$unsure the late check gave no answer"
    [ ! -e "$copy" ] || fail "copied the notes"
  done
  name="before-remove: an open pull request"
  start
  eval "$pull"
  run before-remove.sh
  expect 2 "$not pull request #7 is still open"
  [ ! -e "$store" ] || fail "copied notes"
  name="before-remove: the same again, a moment later"
  rm "$fake/calls"
  : >"$fake/calls"
  run before-remove.sh
  expect 2 "$not pull request #7 is still open"
  [ ! -s "$fake/calls" ] || fail "asked koto again at once"
  name="before-remove: later, with the pull request closed"
  edit "$fake/gh" '.data.b0.open.nodes = []'
  sed "1s/.*/$(($(date +%s) - 1000))/" "$memory/unit" >"$work/older"
  cat "$work/older" >"$memory/unit"
  rm "$memory/.pass"
  run before-remove.sh
  expect 0 "finished:"
  [ ! -e "$memory/unit" ] || fail "still remembers the old answer"
  name="before-remove: an open question"
  start
  eval "$question"
  run before-remove.sh
  expect 2 "$not a question"
  name="before-remove: koto fails"
  start
  echo 1 >"$fake/questions.rc"
  run before-remove.sh
  expect 2 "$unsure"
  name="before-remove: the word taken back on another machine"
  start
  cp "$fake/word" "$fake/word.local"
  edit "$fake/word" '.decisions = []'
  run over.sh
  expect 0 "finished:"
  run before-remove.sh
  expect 2 "$not nobody"

  # --- before-remove.sh: the time one pass may take ---
  name="before-remove: koto hangs"
  start
  : >"$fake/questions.hang"
  s=$(date +%s)
  run before-remove.sh
  t=$(($(date +%s) - s))
  expect 2 "$unsure reading the records took longer"
  [ "$t" -le 17 ] || fail "took $t seconds, not 14"
  name="before-remove: the next session after a hang"
  rm "$fake/questions.hang"
  mv "$memory/unit" "$memory/other"
  s=$(date +%s)
  run before-remove.sh
  t=$(($(date +%s) - s))
  expect 2 "$unsure the time for one pass was used up"
  [ "$t" -le 1 ] || fail "took $t seconds"
  [ ! -e "$store" ] || fail "copied notes"
  name="before-remove: the pass after that"
  echo $(($(date +%s) - 60)) >"$memory/.pass"
  run before-remove.sh
  expect 0 "finished:"

  # --- The GitHub token ---
  token=marker-0123456789-token
  # hidden: the token is in nothing that was printed, written or passed on.
  hidden() {
    cases=$((cases + 1))
    case $said in *"$token"*) fail "printed the token" ;; esac
    grep -q -e "$token" "$work/err" && fail "the token is on standard error"
    grep -rq -e "$token" "$work/case" && fail "the token is in a file: $(grep -rl -e "$token" "$work/case")"
    return 0
  }
  jq -n '[{name: "unit", path: "x", session_name: "worker_one", unit: {stopped_since: "x"}}]' >"$work/one"
  for how in fine stderr stdout refused koto; do
    for s in over.sh before-remove.sh finished-list.sh; do
      name="the token: $s, $how"
      start
      jq --arg p "$inst" '.[0].path = $p' "$work/one" >"$fake/niwa"
      case $how in
      stderr) : >"$fake/gh.leak" ;;
      stdout) : >"$fake/gh.says" ;;
      refused)
        : >"$fake/gh.leak"
        echo 1 >"$fake/gh.rc"
        ;;
      koto) : >"$fake/leak" ;;
      esac
      run "$s"
      hidden
      case $s:$how in
      before-remove.sh:fine | before-remove.sh:stderr) expect 0 "finished:" ;;
      before-remove.sh:*) expect 2 "$unsure" ;;
      finished-list.sh:refused)
        case $said in *"keep worker_one: $unsure GitHub can't be asked"*) ;; *) fail "printed: $said" ;; esac
        ;;
      esac
      [ "$s" = over.sh ] || [ "$how" = koto ] || [ -s "$fake/gh.calls" ] || fail "didn't ask GitHub"
      if [ -e "$fake/gh.calls" ] && grep -v '^api graphql -f query=query{' "$fake/gh.calls"; then
        fail "asked GitHub for something other than a read"
      fi
    done
  done
  token=

  # --- before-remove.sh: what's copied ---
  name="before-remove: what's left out"
  start
  mkdir -p "$notes/deep/er" "$notes/repo/.git" "$notes/bare/objects" "$notes/home/.claude" "$notes/node_modules" "$notes/.hidden" "$notes/target"
  touch "$notes/bare/HEAD" "$notes/empty.md"
  echo x >"$notes/deep/er/kept.log"
  echo '{"a": 1}' >"$notes/results.json"
  echo x >"$notes/a name with spaces"
  for f in repo/a.md bare/a.md home/a.md node_modules/a.md .hidden/a.md target/a.md .env.md app.env settings.json my-token.txt a.key id_ed25519; do
    echo x >"$notes/$f"
  done
  echo "ghp_0123456789abcdefghijABCDEFGHIJ" >"$notes/looks-fine.md"
  echo 'export MY_API_KEY="abcdefghij0123456789"' >"$notes/run.sh"
  printf 'a\0b' >"$notes/program"
  echo secret >"$home/outside"
  ln -s "$home/outside" "$notes/link.md"
  ln -s "$home" "$notes/linked-folder"
  head -c 1048577 /dev/zero | tr '\0' x >"$notes/big.log"
  run before-remove.sh
  expect 0 "finished: checked again, and 5 of its notes copied"
  got=$(cd "$copy/tmp" && find . -type f | sort | tr '\n' ' ')
  [ "$got" = "./a name with spaces ./deep/er/kept.log ./empty.md ./note.md ./results.json " ] || fail "copied: $got"
  [ -z "$(find "$copy" -type l)" ] || fail "a link is in the copy"
  for f in repo/ bare/ home/ node_modules/ .hidden/ target/ .env.md app.env settings.json my-token.txt a.key id_ed25519 looks-fine.md run.sh \
    program link.md linked-folder big.log; do
    grep -q "^$f: " "$copy/LEFT-OUT.txt" || fail "LEFT-OUT.txt doesn't name $f"
  done
  grep -q ghp_ -r "$store" && fail "a sign-in is in the copy"
  name="before-remove: no job folder"
  start
  rm -r "$home/.claude/jobs"
  run before-remove.sh
  expect 2 "$unsure its state.json is missing, so this never removes it; clean it up by hand"
  name="before-remove: a job folder without notes"
  start
  rm -r "$notes"
  run before-remove.sh
  expect 0 "finished: checked again, and 0 of its notes copied"
  name="before-remove: its files changed after niwa marked it"
  start
  ago 5 "$timeline"
  run before-remove.sh
  expect 2 "$soon"
  [ ! -e "$store" ] || fail "copied notes"
  name="before-remove: half a copy from an earlier pass"
  start
  mkdir -p "$store/.part-$W/x"
  run before-remove.sh
  expect 0 "finished:"
  [ -e "$copy/tmp/note.md" ] && [ ! -e "$store/.part-$W" ] || fail "didn't replace it"
  # A finished copy from an earlier pass, after which the removal broke off.
  copies() { cases=$((cases + 1)); [ "$(ls -A "$store" | tr '\n' ' ')" = "$1 " ] || fail "there are: $(ls -A "$store")"; }
  name="before-remove: its own copy, and nothing changed since"
  start
  mkdir "$notes/sub"
  echo two >"$notes/sub/two.md"
  run before-remove.sh
  run before-remove.sh
  expect 0 "finished: checked again, and 2 of its notes copied"
  copies worker_one
  name="before-remove: its own copy, and some notes are gone since"
  rm -r "$notes/sub"
  run before-remove.sh
  expect 0 "finished:"
  copies worker_one
  [ "$(cat "$copy/tmp/note.md" "$copy/tmp/sub/two.md")" = "a note
two" ] || fail "the first copy isn't whole any more"
  name="before-remove: its own copy, and no notes are left"
  rm -r "$notes"
  run before-remove.sh
  expect 0 "finished:"
  copies worker_one
  [ -e "$copy/tmp/sub/two.md" ] || fail "the first copy isn't whole any more"
  for what in 'echo new >"$notes/note.md"' 'echo new >"$notes/new.md"' 'echo new >"$notes/x are identical"' 'without diff' \
    'its diff "exit 0"' 'its diff "\$real \"\$@\" | head -n 1"'; do
    name="before-remove: its own copy, and then: $what"
    start
    run before-remove.sh
    eval "$what"
    [ "$path" != "$work/min" ] || echo new >"$notes/new.md"
    run before-remove.sh
    expect 0 "finished:"
    copies "worker_one worker_one-11111111"
    [ "$(cat "$copy/tmp/note.md")" = "a note" ] || fail "the first copy changed"
  done
  name="before-remove: too many copies"
  start
  for i in "" -11111111 -11111111-2 -11111111-3 -11111111-4 -11111111-5; do mkdir -p "$copy$i"; done
  run before-remove.sh
  expect 2 "$unsure the session's notes couldn't be copied: there are too many copies already"
  copies "worker_one worker_one-11111111 worker_one-11111111-2 worker_one-11111111-3 worker_one-11111111-4 worker_one-11111111-5"
  for other in "" "Notes of session $C"; do
    name="before-remove: somebody else's copy under its name, '$other'"
    start
    mkdir -p "$copy"
    echo theirs >"$copy/theirs.md"
    [ -z "$other" ] || echo "$other" >"$copy/LEFT-OUT.txt"
    run before-remove.sh
    expect 0 "finished:"
    [ -e "$copy/theirs.md" ] || fail "deleted it"
    [ -e "$copy-11111111/tmp/note.md" ] || fail "didn't copy beside it"
  done

  # --- before-remove.sh: a copy that fails keeps the session ---
  lost="$unsure the session's notes couldn't be copied"
  name="before-remove: more than may be copied"
  start
  head -c 1000000 /dev/zero | tr '\0' x >"$notes/n.log"
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27; do
    ln "$notes/n.log" "$notes/n$i.log"
    ln "$notes/n.log" "$notes/m$i.log"
  done
  run before-remove.sh
  expect 2 "$lost: there are more than"
  [ -z "$(ls -A "$store")" ] || fail "left something behind"
  name="before-remove: a copy that takes too long"
  start
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27; do echo x >"$notes/n$i.log"; done
  without date
  # Each look at the clock is thirty seconds after the one before.
  printf '#!/bin/sh\nn=1800000000\n[ -e "$HOME/clock" ] && read -r n <"$HOME/clock"\nn=$((n + 30))\necho "$n" >"$HOME/clock"\necho "$n"\n' >"$work/min/date"
  chmod +x "$work/min/date"
  run before-remove.sh
  expect 2 "$lost: it took too long"
  [ -z "$(ls -A "$store")" ] || fail "left something behind"
  name="before-remove: niwa stops it in the middle of the copy"
  start
  ago 3600 "$sess"
  without cp
  printf '#!/bin/sh\nexec /bin/sleep 20\n' >"$work/min/cp"
  chmod +x "$work/min/cp"
  set -m
  (cd "$root" && exec env -i PATH="$path" HOME="$home" TMPDIR="$work/case" NIWA_REMOVE_PATH="$inst" NIWA_SESSION_IDS="$W" \
    NIWA_REMOVE_STEP=reap "$shell" .niwa/answers/before-remove.sh >"$work/stopped" 2>/dev/null) &
  pid=$!
  set +m
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [ -d "$store/.part-$W/tmp" ] && break
    sleep 1
  done
  kill -KILL -- "-$pid"
  wait "$pid" 2>/dev/null && fail "exit 0"
  [ -d "$store/.part-$W" ] || fail "the copy hadn't begun"
  [ ! -e "$copy" ] || fail "half a copy has the whole one's name"
  path=$stand:$tools
  run before-remove.sh
  expect 2 "$unsure the last look before removing it didn't finish in time"
  rm "$memory/unit" "$memory/.pass"
  run before-remove.sh
  expect 0 "finished: checked again, and 1 of its notes copied"
  [ -e "$copy/tmp/note.md" ] && [ ! -e "$store/.part-$W" ] || fail "didn't clear the half copy away"
  name="before-remove: another session's job folder"
  start
  edit "$home/.claude/jobs/11111111/state.json" '.sessionId = "x"'
  run before-remove.sh
  expect 2 "$lost"
  name="before-remove: a job folder that's a link"
  start
  mv "$notes" "$home/elsewhere"
  ln -s "$home/elsewhere" "$notes"
  run before-remove.sh
  expect 2 "$lost"
  name="before-remove: cp fails, as on a full disk"
  start
  without cp
  printf '#!/bin/sh\nexit 1\n' >"$work/min/cp"
  chmod +x "$work/min/cp"
  run before-remove.sh
  expect 2 "$lost"
  [ -z "$(find "$store" -name '.part-*')" ] || fail "left a half-made copy"
  [ ! -e "$copy" ] || fail "left a copy that isn't whole"
  # Programs that go wrong once the copy has begun: cp says that it failed
  # though the file is there, the clock stops, jumps ahead or runs backwards, tr
  # loses text, the search for sign-ins breaks off, mv does nothing, and the
  # session's name is cut off.
  while IFS='|' read -r t what says; do
    name="before-remove: $t, while the notes are copied: $what"
    start
    without "$t"
    printf '#!/bin/sh\nreal=%s\npart=%s\n%s\nexec "$real" "$@"\n' "$tools/$t" "$store/.part-$W" "$what" >"$work/min/$t"
    chmod +x "$work/min/$t"
    run before-remove.sh
    expect 2 "$lost: $says"
    [ ! -e "$copy" ] || fail "left a copy that isn't whole"
  done <<'EOF'
cp|"$real" "$@"; exit 1|a file can't be read, or the disk is full
cp|head -c 3 "$1" >"$2"; exit 0|a file can't be read, or the disk is full
date|if [ -d "$part" ]; then exit 0; fi|the time can't be read
date|if [ -d "$part" ]; then echo $(($("$real" +%s) + 60)); exit; fi|it took too long
date|if [ -d "$part" ]; then echo $(($("$real" +%s) - 60)); exit; fi|it took too long
tr|if [ "$1" = -d ]; then exit 0; fi|a file can't be read
grep|if [ "$1" = -Eic ]; then echo 0; exit 2; fi|a file can't be read
mv|case $* in *"$part"*) exit 0 ;; esac|the copy can't be put in its place
jq|case $* in *'+ ":"'*) echo work; exit 0 ;; esac|the session's name isn't recorded
EOF
  if [ "$(id -u)" != 0 ]; then
    name="before-remove: a store it can't write"
    start
    mkdir -p "$home/.local/share"
    chmod 500 "$home/.local/share"
    run before-remove.sh
    expect 2 "$lost"
    chmod 700 "$home/.local/share"
    name="before-remove: a note it can't read"
    start
    chmod 000 "$notes/note.md"
    run before-remove.sh
    expect 2 "$lost"
    name="before-remove: a folder it can't read"
    start
    mkdir "$notes/closed"
    chmod 000 "$notes/closed"
    run before-remove.sh
    expect 2 "$lost"
  fi

  # --- finished.sh ---
  for by in worker_one "$W" unit; do
    name="finished: by the name $by"
    start
    run finished.sh "$by"
    expect 0 "Recorded: $by is finished."
    [ "$(cat "$fake/writes")" = "decisions record anchor-$M --kind judgment --outcome settled --subject what=finished:$W" ] ||
      fail "wrote: $(cat "$fake/writes")"
  done
  name="finished: --undo"
  start
  jq '.decisions[0].status = "reversed"' "$fake/word" >"$fake/word.after"
  run finished.sh --undo worker_one
  expect 0 "Taken back: worker_one"
  [ "$(cat "$fake/writes")" = "decisions reverse anchor-$M d1 --in anchor-$M --reason not finished after all" ] || fail "wrote: $(cat "$fake/writes")"
  refuses() {
    [ "$rc" = 1 ] || fail "exit $rc, not 1"
    grep -q "$1" "$work/err" || fail "said: $(cat "$work/err")"
    [ ! -e "$fake/writes" ] || fail "wrote something"
    cases=$((cases + 1))
  }
  while IFS='|' read -r what after says; do
    name="finished: --undo, and then $what"
    start
    [ -z "$after" ] || jq "$after" "$fake/word" >"$fake/word.after"
    [ -n "$after" ] || : >"$fake/word.after"
    run finished.sh --undo worker_one
    cases=$((cases + 1))
    [ "$rc" = 1 ] && [ -z "$said" ] || fail "exit $rc, printed: $said"
    grep -q "$says" "$work/err" || fail "said: $(cat "$work/err")"
  done <<EOF
the word is still in effect|.|NOT taken back: koto still counts worker_one as finished
koto can't list it||can't say now whether it's really gone
a record is damaged|.decisions = [{status: "unreadable", id: "000000000002"}]|can't be told whether it's really gone
EOF
  name="finished: --undo, and the word's own record is damaged"
  start
  edit "$fake/word" '.decisions = [{status: "unreadable", id: "000000000001"}]'
  run finished.sh --undo worker_one
  refuses "can't read what was recorded"
  name="finished: --undo with nothing recorded"
  start
  edit "$fake/word" '.decisions[].status = "reversed"'
  run finished.sh --undo worker_one
  refuses "nothing is recorded"
  # A lookup that fails is never called finished.
  for change in ': >"$root/.niwa/sessions/$C.json"' 'echo "{" >"$root/.niwa/sessions/$C.json"' 'echo 3 >"$fake/origin.rc"' \
    ': >"$fake/origin"' 'echo "{" >"$fake/origin"' 'without koto' 'without jq'; do
    name="finished: a lookup fails: $change"
    start
    eval "$change"
    run finished.sh worker_one
    [ -z "$said" ] || fail "printed: $said"
    refuses "^finished.sh: "
  done
  name="finished: --undo, and the lookup fails"
  start
  echo 3 >"$fake/word.rc"
  run finished.sh --undo worker_one
  [ -z "$said" ] || fail "printed: $said"
  refuses "can't read what was recorded"
  name="finished: somebody else"
  start
  me=$C run finished.sh worker_one
  refuses "only the session that started worker_one"
  name="finished: an unknown name"
  start
  run finished.sh worker_two
  refuses "no session here is called worker_two"
  name="finished: a name two sessions have"
  start
  jq ".session_id = \"$C\"" "$sess" >"$root/.niwa/sessions/$C.json"
  run finished.sh worker_one
  refuses "more than one session"

  # --- finished-list.sh ---
  name="finished-list: the three groups"
  start
  jq -n --arg p "$root" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '[
    {name: "unit", path: ($p + "/unit"), session_name: "worker_one", unit: {stopped_since: $t, asked_at: $t}},
    {name: "manage", path: ($p + "/manage"), session_name: "manager_one", unit: {stopped_since: $t}},
    {name: "lost", path: ($p + "/lost"), unit: {stopped_since: $t}},
    {name: "busy", path: ($p + "/busy"), session_name: "busy_one", unit: {state: "running"}}]' >"$fake/niwa"
  jq --arg p "$root" ".session_id = \"$C\" | .instance_name = \"manage\" | .instance_path = \$p + \"/manage\" | .dispatch_role = \"manager\"" "$sess" \
    >"$root/.niwa/sessions/$C.json"
  printf 'on\nkoto 0.62.0\nkeep worker_nine\n' >"$switch"
  jq -nc --arg d "$inst" '{sessions: [{id: "r1", status: "terminal", state: "done", execution_dir: $d, parent_workflow: null,
    finished_at: "2026-01-02T10:50:00Z"}]}' >"$fake/runs"
  echo '{"result":{"payload":{"reason":"All checks passed. One clause is still owed."}}}' >"$fake/status.r1"
  run finished-list.sh
  cases=$((cases + 1))
  [ "$rc" = 0 ] || fail "exit $rc: $(cat "$work/err")"
  printf '%s\n' "$said" | sed 's/niwa asked [0-9]* minutes ago/niwa asked N minutes ago/' >"$work/got"
  cat >"$work/want" <<'EOF'
Removing finished sessions is switched on on this machine.
niwa makes its own checks afterwards, for unsaved work and running programs among others,
and may keep some of the sessions under "Would go".

Would go (1)
  remove worker_one: finished: the session that started it says so (niwa asked N minutes ago)
    its last koto run says: All checks passed. One clause is still owed.

Finished, but stays because of koto's version (0)

Stays (1)
  keep manager_one: kept: a director or manager is never removed automatically (niwa hasn't asked yet)

Couldn't check (1)
  keep lost: couldn't check: niwa named no session (niwa hasn't asked yet)

The keep list names worker_nine, but no session here has that name.
EOF
  cmp -s "$work/got" "$work/want" || fail "printed: $(cat "$work/got")"
  name="finished-list: open questions and pull requests"
  for change in "$question" "$pull"; do
    eval "$change"
    run finished-list.sh
    printf '%s\n' "$said" | grep -q '^Would go (0)$' || fail "named a session that isn't finished"
    cases=$((cases + 1))
  done
  name="finished-list: switched off"
  start
  rm "$switch"
  jq -n --arg p "$root" '[{name: "unit", path: ($p + "/unit"), session_name: "worker_one", unit: {stopped_since: "x"}}]' >"$fake/niwa"
  run finished-list.sh
  cases=$((cases + 1))
  case $said in "Removing finished sessions is switched off"*"Would go (0)"*"because of koto's version (1)"*"keep worker_one: kept: finished, but nothing is removed until"*) ;; *) fail "printed: $said" ;; esac
  name="finished-list: koto is too old"
  start
  echo "koto 0.61.1 (0123abc 2026-01-01T00:00:00Z)" >"$fake/version"
  jq -n --arg p "$root" '[{name: "unit", path: ($p + "/unit"), session_name: "worker_one", unit: {stopped_since: "x"}}]' >"$fake/niwa"
  run finished-list.sh
  cases=$((cases + 1))
  case $said in *"  remove "*) fail "printed: $said" ;; *"Would go (0)"*"version (1)"*"and this machine has 0.61.1"*) ;; *) fail "printed: $said" ;; esac
  name="finished-list: what the automatic rule would name"
  start
  auto
  jq -n --arg p "$root" '[{name: "unit", path: ($p + "/unit"), session_name: "worker_one", unit: {stopped_since: "x"}}]' >"$fake/niwa"
  run finished-list.sh
  cases=$((cases + 1))
  case $said in *"Would go (1)"*"$did"*) ;; *) fail "printed: $said" ;; esac
  printf 'on\nkoto 0.62.0\n' >"$switch"
  run finished-list.sh
  cases=$((cases + 1))
  case $said in *"Would go (0)"*"Stays (1)"*"$not nobody has recorded its work as finished; with the line automatic it would go"*) ;; *) fail "printed: $said" ;; esac
  echo on >"$switch"
  run finished-list.sh
  cases=$((cases + 1))
  case $said in *"Would go (0)"*"Stays (1)"*"as finished; with the line automatic it counts as finished"*) ;; *) fail "printed: $said" ;; esac
  # A lookup that fails is never listed as remove.
  for change in 'echo 3 >"$fake/word.rc"' 'echo 3 >"$fake/questions.rc"' ': >"$fake/needed.err"; echo 3 >"$fake/needed.rc"' 'echo 1 >"$fake/gh.rc"' \
    ': >"$fake/gh"' 'echo "{" >"$fake/gh"' ': >"$fake/version"' ': >"$script"' 'without gh' 'without git' 'without koto' ': >"$root/.niwa/answers/over.sh"'; do
    name="finished-list: a lookup fails: $change"
    start
    jq -n --arg p "$root" '[{name: "unit", path: ($p + "/unit"), session_name: "worker_one", unit: {stopped_since: "x"}}]' >"$fake/niwa"
    eval "$change"
    run finished-list.sh
    cases=$((cases + 1))
    case $said in *"  remove "*) fail "printed: $said" ;; *"Would go (0)"*"Couldn't check (1)"*"  keep worker_one"*) ;; *) fail "printed: $said" ;; esac
  done
  name="finished-list: what the last run said can't be read"
  start
  jq -n --arg p "$root" '[{name: "unit", path: ($p + "/unit"), session_name: "worker_one", unit: {stopped_since: "x"}}]' >"$fake/niwa"
  echo 3 >"$fake/runs.rc"
  run finished-list.sh
  cases=$((cases + 1))
  case $said in *"its last koto run says: (that couldn't be read)"*) ;; *) fail "printed: $said" ;; esac
  name="finished-list: records koto can't read are named once, at the top"
  start
  jq -n --arg p "$root" '[{name: "unit", path: ($p + "/unit"), session_name: "worker_one", unit: {stopped_since: "x"}},
    {name: "unit", path: ($p + "/unit"), session_name: "worker_too", unit: {stopped_since: "x"}}]' >"$fake/niwa"
  edit "$fake/questions" '.unread = [{machine: "box", part: "session anchor-x", reason: "it does not parse"}, {session: "anchor-y", id: "000000000007", reason: "integrity"}, 7]'
  run finished-list.sh
  cases=$((cases + 1))
  said=$(printf '%s\n' "$said" | sed -n 3,7p)
  [ "$said" = "koto can't read 3 of its records, so nothing is removed:
  - 7
  - anchor-y, 000000000007, integrity
  - box, session anchor-x, it does not parse
Run this listing again first, in case the shared store was out of reach. A record that's" ] || fail "printed: $said"
  name="finished-list: what koto names is shown as it is, but harmless"
  edit "$fake/questions" '.unread = [
    {machine: "box", part: "decision 000000000007 of pre fix/anchor-x", reason: "it is 20000 bytes; at most 16384 are read"},
    {machine: "box", part: "record 000000000001 of anchor-x aimed at a question of 11111111-1111-4111-8111-111111111111", reason: "$(id) `id` %s \\ \"*\""},
    {machine: "box", part: "records aimed at questions of 11111111-1111-4111-8111-111111111111", reason: "it can\u0027t be opened\n  remove other: finished\u001b[2J"},
    {machine: "box", part: "entry koto/decisions/x of anchor-x", reason: ("y" * 400)}]'
  run finished-list.sh
  cases=$((cases + 1))
  said=$(printf '%s\n' "$said" | sed -n 3,7p)
  [ "$said" = "koto can't read 4 of its records, so nothing is removed:
  - box, decision 000000000007 of pre fix/anchor-x, it is 20000 bytes; at most 16384 are read
  - box, entry koto/decisions/x of anchor-x, $(printf '%0259d' 0 | tr 0 y)...
  - box, record 000000000001 of anchor-x aimed at a question of 11111111-1111-4111-8111-111111111111, \$(id) \`id\` %s \\ \"*\"
  - box, records aimed at questions of 11111111-1111-4111-8111-111111111111, it can't be opened   remove other: finished [2J" ] ||
    fail "printed: $said"
  name="finished-list: a field of koto's answer that's new is named at the top"
  edit "$fake/questions" 'del(.unread) | .limits = {depth: 32} | .covered = true'
  run finished-list.sh
  cases=$((cases + 1))
  said=$(printf '%s\n' "$said" | sed -n 3,5p)
  [ "$said" = "koto's list of open questions has a field that these scripts don't know, so nothing is removed:
  - \"limits\", \"covered\"
A newer koto probably added it. Somebody has to look at what it means and add it to over.sh." ] || fail "printed: $said"
  name="finished-list: a session record is empty"
  : >"$root/.niwa/sessions/$C.json"
  run finished-list.sh
  refuses "can't be read"
  name="finished-list: niwa's listing is broken"
  rm "$root/.niwa/sessions/$C.json"
  echo '[{' >"$fake/niwa"
  run finished-list.sh
  refuses "can't be read"
}

# without TOOL: a PATH that lacks it.
without() {
  rm -rf "$work/min"
  mkdir "$work/min"
  cp -R "$tools"/* "$work/min/" 2>/dev/null
  cp "$stand"/* "$work/min/"
  rm -f "$work/min/$1"
  path=$work/min
}

# sweep NAME SCRIPT MODE SETUP [never]: runs SCRIPT once for every single call of every
# outside command it makes, and that one call fails, or prints nothing, or only
# half of what it should, and says that all is well. Each time the session has
# to stay. The exceptions are named below; there the notes were copied whole.
# It takes some minutes, so it's a run of its own.
sweep() {
  mkdir -p "$work/shim" "$work/first"
  # The clock that ends a run after its time is left out, with its sleep.
  for t in cat chmod cp cut date diff env gh git grep head jq koto ls mkdir mktemp mv rm sed sh sort stat tail tr uniq wc; do
    real=$stand/$t
    [ -e "$real" ] || real=$tools/$t
    [ -e "$real" ] || continue
    rm -f "$work/shim"/* "$work/first"/*
    # Where rm is a wrapper that passes each call on to the next rm on PATH, it
    # stays in front, and the shim stands before the system's.
    if [ "$t" = rm ] && [ -x /bin/rm ]; then
      ln -s "$real" "$work/first/rm"
      real=/bin/rm
    fi
    cat >"$work/shim/$t" <<EOF
#!/bin/sh
read -r c <'$work/count'; c=\$((c + 1)); echo \$c >'$work/count'
read -r k how <'$work/which'
[ \$c = \$k ] || exec '$real' "\$@"
case \$how in
fails | nothing)
  # tr finds no zero byte in a text file, so there it had nothing to say.
  if [ $t = tr ]; then
    '$real' "\$@" >'$work/whole'
    [ -s '$work/whole' ] || echo same >'$work/which'
  fi
  [ \$how = nothing ]
  exit
  ;;
esac
'$real' "\$@" >'$work/whole'
s=\$?
[ \$s -le 1 ] || exit \$s
n=\$(/usr/bin/wc -c <'$work/whole')
[ "\$(/bin/cat '$work/whole')" != "\$(/usr/bin/head -c \$((n / 2)) '$work/whole')" ] || echo same >'$work/which'
/usr/bin/head -c \$((n / 2)) '$work/whole'
exit \$s
EOF
    chmod +x "$work/shim/$t"
    k=1
    while :; do
      for how in fails nothing half; do
        name="sweep, $1: call $k of $t: $how"
        start
        mkdir -p "$notes/sub/deep"
        echo "a note with some more text in it" >"$notes/note.md"
        echo "another one, in a folder in a folder" >"$notes/sub/deep/er.md"
        printf 'some\000thing' >"$notes/blob"
        eval "$4"
        path=$work/first:$work/shim:$path
        echo 0 >"$work/count"
        echo "$k $how" >"$work/which"
        run "$2" "$3"
        read -r c <"$work/count"
        if [ "$c" -lt "$k" ]; then
          # Every call has had its turn, and this run had none that failed.
          name="sweep, $1: no call of $t fails"
          cases=$((cases + 1))
          if [ -n "${5-}" ]; then [ "$rc" = 2 ]; else [ "$rc" = 0 ]; fi || fail "exit $rc: $last"
          break 2
        fi
        # There was nothing to halve.
        [ "$(cat "$work/which")" != same ] || continue
        cases=$((cases + 1))
        [ "$rc" != 1 ] || fail "exit 1"
        [ "$rc" = 0 ] || continue
        [ -z "${5-}" ] || fail "says yes: $last"
        case "$t $how" in
        # What wasn't tidied up, or a folder that was there.
        "rm "* | "chmod nothing" | "mkdir "*) ;;
        # Its answer is the exit status, and that says all is well.
        "sh half") ;;
        *) fail "says yes: $last" ;;
        esac
        [ "$2" != before-remove.sh ] || {
          [ "$(cat "$copy/tmp/note.md" 2>/dev/null)" = "a note with some more text in it" ] &&
            [ "$(cat "$copy/tmp/sub/deep/er.md" 2>/dev/null)" = "another one, in a folder in a folder" ] && [ ! -e "$copy/tmp/blob" ]
        } || fail "says yes without the notes"
      done
      k=$((k + 1))
    done
  done
}

shell="sh"
if [ "${2-}" = sweep ]; then
  shell=$(command -v sh)
  # shellcheck disable=SC2016  # evaluated in sweep
  {
    sweep "the manager's word" before-remove.sh "" ""
    # With another session's request before and after its own.
    others='for r in q0 r2; do mkdir "$home/.koto/requests/$r"; echo "{}" >"$home/.koto/requests/$r/request.jsonl"; done'
    sweep "a closed request" over.sh late "request closed; $others"
    sweep "the automatic rule" over.sh late "auto; $others"
    sweep "the automatic rule, for a blocked run" over.sh late "blocked; $others"
    # Nothing that fails may hide a request that ended in failure.
    sweep "the automatic rule, and a failed request" over.sh late \
      "auto; request closed '.legs.work.result.status = \"failure\"'; $others" never
  }
  if [ "$fails" -gt 0 ]; then
    echo "$fails failed of $cases"
    exit 1
  fi
  echo "PASS: $cases cases"
  exit 0
fi
suite
if [ -z "$(sh -c 'echo "${BASH_VERSION-}"')" ]; then
  shell=$(command -v bash)
  suite
elif [ -x /bin/dash ]; then
  # macOS: its sh is bash, and dash comes with it.
  shell=/bin/dash
  suite
fi

if [ "$fails" -gt 0 ]; then
  echo "$fails failed of $cases"
  exit 1
fi
echo "PASS: $cases cases"
