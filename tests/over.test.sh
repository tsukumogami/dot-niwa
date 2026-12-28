#!/usr/bin/env bash
# Tests for the scripts behind the removal of finished sessions, in
# .niwa/answers/: over.sh, automatic.sh, before-remove.sh, finished.sh and
# finished-list.sh.
# docs/finished-sessions.md says what they do.
#
#   bash tests/over.test.sh [folder with the scripts]
#   bash tests/over.test.sh <folder with the scripts> part <1 to 4>
#   bash tests/over.test.sh <folder with the scripts> sweep
#   bash tests/over.test.sh <folder with the scripts> koto <a real koto>
#
# Every case starts from the same finished session, which over.sh calls over,
# and changes one fact. koto and gh are stand-ins, the home folder and
# the workspace are temporary, and nothing outside them is read or written.
# Part 1 is the first half of the cases under sh, and part 2 the same half under a second
# shell: bash, or dash where sh is bash. Parts 3 and 4 are the second half. The last line
# of each gives the number of its cases and a sum over their names. Without a part, all
# four run one after another, and tests/over-parts.sh compares them.
# Needs jq and git.
#
# Most cases run on a copy of over.sh in which one line is changed: looks that have three
# seconds have nine there, so that a slow machine doesn't turn a case red that isn't about
# time. The cases about time run on the scripts as they are, and so do a few ordinary ones.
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
# Without it, cd would stay here, and the trap would delete this folder.
work=$(mktemp -d) || { echo "no temporary folder could be made" >&2; exit 1; }
work=$(cd "$work" && pwd -P) || { echo "no temporary folder could be made" >&2; exit 1; }
trap 'chmod -R u+rwx "$work" 2>/dev/null; rm -rf "$work"' EXIT

# Without a part. Each part is a process of its own, and so is what compares them, so no
# case can change a name that decides here what runs.
if [ $# -lt 2 ]; then
  lines=()
  for n in 1 2 3 4; do
    "$BASH" "$0" "$scripts" part "$n" | tee "$work/said"
    lines+=("$(tail -n 1 "$work/said")")
  done
  "$BASH" "$(dirname "$0")/over-parts.sh" "${lines[@]}"
  exit
fi

fails=0
cases=0
# counted: one more case, whose name goes onto the list that the parts are compared by.
counted() {
  cases=$((cases + 1))
  printf '%s\n' "${name//"$work"/WORK}" >>"$work/list"
}
W=11111111-1111-4111-8111-111111111111 # the worker
M=22222222-2222-4222-8222-222222222222 # the manager that started it
D=33333333-3333-4333-8333-333333333333 # its dispatch id
C=44444444-4444-4444-8444-444444444444 # a session the worker may have started
A=aaaaaaaa-1111-4111-8111-111111111111 # two others
B=bbbbbbbb-1111-4111-8111-111111111111
O=anchor-$W # the worker's own koto run

# --- Stand-ins. They use the shell's own commands, or programs by full path. ---

tools=$work/tools
mkdir -p "$tools"
for t in awk basename cat chmod cmp cp cut date diff dirname env find git grep head jq ln ls mkdir mktemp mv rm rmdir sed sh sleep sort stat tail touch tr uname uniq wc; do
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
# <name>.err goes to standard error, <name>.slow makes the configured store wait three seconds and
# <name>.hang for good. <name>.wait makes this machine's copy wait as many seconds as it
# says, so only the last look. A session can have files of its own, <name>.anchor-<id>.
f=$HOME/fake
store=shared
[ "${KOTO_SESSION_BACKEND-}" = local ] && store=local
case "$1 $2" in
"session origin") n=origin; [ -e "$f/$n.$3" ] && n=$n.$3 ;;
"session dir") echo "$3" >>"$f/dirs"; [ ! -e "$f/dir.err" ] || /bin/cat "$f/dir.err" >&2; printf '%s\n' "$f/$3"; exit 0 ;;
"session needed")
  [ -d "$3" ] || { echo "can't decide: the path can't be resolved: No such file or directory (os error 2)"; exit 2; }
  n=needed
  case $3 in */.claude/jobs/*) [ -e "$f/needed.job" ] && n=needed.job ;; esac
  ;;
"config get") n=backend; [ "$3" = machine.name ] && n=machine ;;
"decisions list") n=word; [ -e "$f/$n.$3" ] && n=$n.$3 ;;
"decisions copies") n=copies ;;
"decisions open") n=questions; [ -e "$f/$n.$4" ] && n=$n.$4 ;;
"decisions history") n=history; q=$n.$(printf '%s' "$3" | /usr/bin/tr / .); [ -e "$f/$q" ] && n=$q ;;
"decisions record" | "decisions reverse")
  [ -e "$f/record.err" ] && /bin/cat "$f/record.err" >&2
  [ -e "$f/record.rc" ] && exit 1
  printf '%s\n' "$*" >>"$f/writes"
  [ -e "$f/word.after" ] && /bin/cat "$f/word.after" >"$f/word"
  exit 0
  ;;
"request get") n=request; [ -e "$f/$n.$3" ] && n=$n.$3 ;;
"session list") n=runs; [ -e "$f/$n.in-${4##*/}" ] && n=$n.in-${4##*/} ;;
"version ") n=version ;;
*) echo "koto stand-in: unknown: $*" >&2; exit 64 ;;
esac
printf '%s %s\n' "$store" "$n" >>"$f/calls"
printf '%s\n' "$*" >>"$f/args"
[ -e "$f/leak" ] && printf 'the token is %s\n' "${GH_TOKEN-}" >&2
[ -e "$f/$n.hang" ] && exec /bin/sleep 30
[ "$store" = shared ] && [ -e "$f/$n.slow" ] && /bin/sleep 3
[ "$store" = local ] && [ -e "$f/$n.wait" ] && read -r s <"$f/$n.wait" && /bin/sleep "$s"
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
chmod +x "$stand/koto" "$stand/gh"

# --- The finished session every case starts from ---

base=$work/base
ws=ws # the workspace, under each case's folder
mkdir -p "$base/home/fake" "$base/home/.config/tsukumogami" "$base/home/.koto/requests" "$base/home/.koto/sessions/anchor-x" \
  "$base/home/.claude/projects/p" "$base/home/.claude/sessions" "$base/home/.claude/jobs/11111111/tmp" \
  "$base/$ws/.niwa/sessions" "$base/$ws/.niwa/answers" "$base/$ws/.niwa-launch" "$base/$ws/.niwa-lineage" "$base/$ws/unit/.niwa" "$base/$ws/unit/public"
cp "$scripts"/*.sh "$base/$ws/.niwa/answers/"
# Nine at most: the note about a pass has one digit for the seconds that were used.
roomy=$work/roomy.sh
three='^pass_secs=3 #'
if [ "$(grep -c "$three" "$scripts/over.sh")" != 1 ] || [ "$(grep -c '^pass_secs=' "$scripts/over.sh")" != 1 ]; then
  echo "FAIL: over.sh doesn't have the one line that begins with \"pass_secs=3 #\", so its cases can't be given more time"
  exit 1
fi
sed "s/$three/pass_secs=9; [ \"\$limit\" != 3 ] || limit=9 #/" "$scripts/over.sh" >"$roomy"
if [ "$(diff "$scripts/over.sh" "$roomy" | grep -c '^>')" != 1 ] || ! cp "$roomy" "$base/$ws/.niwa/answers/over.sh"; then
  echo "FAIL: the copy of over.sh with more time isn't the script with one line changed"
  exit 1
fi
printf 'on\nkoto 900.62.0\n' >"$base/home/.config/tsukumogami/remove-finished-sessions"
: >"$base/home/.config/tsukumogami/sessions-never-searched"
: >"$base/$ws/.niwa-launch/x" # niwa keeps other files there too

fk=$base/home/fake
jq -nc --arg w "anchor-$W" --arg m "anchor-$M" \
  '{session: $w, via: $w, origin: {state: "dispatched", dispatcher: $m, dispatcher_kind: "anchor"}}' >"$fk/origin"
jq -nc --arg m "anchor-$M" --arg s "finished:$W" '{v: 1, session: $m, decisions: [{id: "d1", status: "in-effect",
  decision: {id: "d1", kind: "judgment", outcome: "settled", subject: {what: $s}, time: "2026-01-02T12:00:00.123456Z"}}]}' >"$fk/word"
jq -nc --arg w "anchor-$W" '{v: 1, at: $w, questions: []}' >"$fk/questions"
echo cloud >"$fk/backend"
echo '{"sessions": [{"id": "anchor-x", "kind": "anchor"}]}' >"$fk/runs"
echo '{"type":"anchor_started","payload":{}}' >"$base/home/.koto/sessions/anchor-x/koto-anchor-x.state.jsonl"
echo "not needed" >"$fk/needed"
echo "koto 900.62.0 (0123abc 2026-01-01T00:00:00Z)" >"$fk/version"
echo here >"$fk/machine"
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
jq -n --arg w "$W" '{sessionId: $w, resumeSessionId: $w, state: "done", tempo: "idle", updatedAt: "2026-01-02T11:00:01.123Z"}' >"$base/home/.claude/jobs/11111111/state.json"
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

# in_store: notes the names of all that is in the case's store of koto's, and the kinds of
# its records, in $work/stores. koto_places says what they come to.
in_store() {
  [ -d "$work/case/home/.koto" ] || return 0
  (
    cd "$work/case/home/.koto" || exit
    echo ==
    find . ! -type d
    find . -type d -name 'anchor-*' -path '*/held-by/*' | sed 's,$,/,'
    find . -type f -path './sessions/*/ctx/koto/*/[0-9]*' -exec grep -o '"kind": *"[a-z-]*"' /dev/null {} +
  ) >>"$work/stores" 2>/dev/null
}
# koto_places FILE: the kinds of places in it, one a line: names and ids are words there,
# and a record has its kind behind it.
koto_places() {
  awk '
    /^==$/ { split("", had); next }
    /:"kind": *"/ {
      path = $0; sub(/:"kind": *".*/, "", path)
      if (path in had) next
      had[path] = 1; kind = $0; sub(/.*"kind": *"/, "", kind); sub(/"$/, "", kind)
      print place(path) " " kind; next
    }
    { print place($0) }
    function place(p,  n, s, i) {
      n = split(p, s, "/")
      if (s[2] == "sessions" && n > 2) {
        if (n == 4 && s[4] == "koto-" s[3] ".state.jsonl") s[4] = "koto-RUN.state.jsonl"
        s[3] = "RUN"
        if (s[6] == "aimed" || s[6] == "copies") { if (n > 6) s[7] = "ID" }
        if (s[6] == "links" && s[8] ~ /^anchor-/) s[8] = "anchor-ID"
        if (s[6] == "children" && n == 10) s[7] = s[8] = s[9] = "ID"
      } else if (s[2] == "requests" && n > 2) s[3] = "REQUEST"
      if (s[n] ~ /^[0-9]+$/ && length(s[n]) == 12) s[n] = "NUMBER"
      p = s[2]
      for (i = 3; i <= n; i++) p = p "/" s[i]
      return p
    }' "$1" | sort -u
}

# stand_in_places: every place in koto's store that the cases above the part with a real
# koto use, as koto_places names it. That part checks that koto puts something at each.
# Those with "by hand" before them it doesn't check: koto needs a shared store to make them,
# or the case is about something that koto wouldn't leave there.
stand_in_places() {
  cat <<'EOF'
by hand: others/r1/request.jsonl
by hand: requests
requests/REQUEST/request.jsonl
by hand: requests/REQUEST/request.jsonl.old
by hand: sessions
sessions/RUN
by hand: sessions/RUN/ctx/koto/aimed/ID/.lock
by hand: sessions/RUN/ctx/koto/aimed/ID/000000000009.lock
sessions/RUN/ctx/koto/aimed/ID/NUMBER
by hand: sessions/RUN/ctx/koto/aimed/ID/NUMBER accept
sessions/RUN/ctx/koto/aimed/ID/NUMBER answer
sessions/RUN/ctx/koto/aimed/ID/NUMBER carried
sessions/RUN/ctx/koto/aimed/ID/NUMBER moot
by hand: sessions/RUN/ctx/koto/aimed/ID/NUMBER new
by hand: sessions/RUN/ctx/koto/aimed/ID/NUMBER person
sessions/RUN/ctx/koto/aimed/ID/NUMBER readdress
sessions/RUN/ctx/koto/aimed/ID/NUMBER reverse
by hand: sessions/RUN/ctx/koto/aimed/ID/NUMBER session
sessions/RUN/ctx/koto/aimed/ID/NUMBER settled-on-intent
sessions/RUN/ctx/koto/copies/ID/NUMBER
by hand: sessions/RUN/ctx/koto/copies/ID/NUMBER carried
by hand: sessions/RUN/ctx/koto/copies/ID/x
by hand: sessions/RUN/ctx/koto/decisions/.lock
by hand: sessions/RUN/ctx/koto/decisions/000000000002.lock
sessions/RUN/ctx/koto/decisions/NUMBER
by hand: sessions/RUN/ctx/koto/decisions/NUMBER accept
by hand: sessions/RUN/ctx/koto/decisions/NUMBER answer
sessions/RUN/ctx/koto/decisions/NUMBER escalate
by hand: sessions/RUN/ctx/koto/decisions/NUMBER gate-pass
sessions/RUN/ctx/koto/decisions/NUMBER judgment
by hand: sessions/RUN/ctx/koto/decisions/NUMBER moot
by hand: sessions/RUN/ctx/koto/decisions/NUMBER new
by hand: sessions/RUN/ctx/koto/decisions/NUMBER reverse
by hand: sessions/RUN/ctx/koto/decisions/NUMBER session
by hand: sessions/RUN/ctx/koto/decisions/NUMBER settled-on-intent
by hand: sessions/RUN/ctx/koto/decisions/NUMBER verdict
by hand: sessions/RUN/ctx/koto/imported-from
sessions/RUN/ctx/koto/links/held-by/anchor-ID
sessions/RUN/koto-RUN.state.jsonl
by hand: sessions/RUN/version.json
EOF
}
# known_places: the places that the cases used are all in that list.
known_places() {
  name="every place the cases use in koto's store is compared with a real koto's"
  counted
  in_store
  stand_in_places | sed 's/^by hand: //' >"$work/known"
  strays=$(koto_places "$work/stores" | grep -vxF -f "$work/known")
  [ -z "$strays" ] || fail "not in the list: $strays"
}
# real_places: koto put something at each place in it.
real_places() {
  name="real koto: it stores things where the cases have them"
  counted
  in_store
  koto_places "$work/stores" >"$work/real_ones"
  strays=$(stand_in_places | grep -v '^by hand: ' | grep -vxF -f "$work/real_ones")
  [ -z "$strays" ] || fail "koto has nothing there: $strays"
}

# start: a fresh copy of it, with the names below pointing into the copy.
start() {
  chmod -R u+rwx "$work/case" 2>/dev/null
  in_store
  rm -rf "$work/case"
  cp -R "$base" "$work/case"
  home=$work/case/home
  root=$work/case/$ws
  inst=$root/unit
  fake=$home/fake
  switch=$home/.config/tsukumogami/remove-finished-sessions
  nevers=$home/.config/tsukumogami/sessions-never-searched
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
  backend=
  unset niwa niwa_name machine_name script_dir handed
  state=$home/.claude/jobs/11111111/state.json
  timeline=$home/.claude/jobs/11111111/timeline.jsonl
  edit "$sess" '.instance_path = $p' --arg p "$inst"
  [ -z "$unchanged" ] || delivered
}
# delivered: the case runs on over.sh as it is. While $unchanged is set, every case does.
unchanged=
delivered() { cp "$scripts/over.sh" "$root/.niwa/answers/over.sh"; }
# prepare COMMANDS: what a case changes first. One of them that fails is a fault of the
# case: it's written down, and the test fails at its end. Never call this after || or &&,
# where bash wouldn't notice.
prepare() {
  set -E
  set -o pipefail
  trap 'echo "the setup of \"$name\", at: $BASH_COMMAND" >>"$work/unknown"' ERR
  eval "$1"
  trap - ERR
  set +o pipefail
  set +E
}
# edit FILE FILTER [ARGS]: changes a JSON file in place.
edit() {
  local f=$1 q=$2
  shift 2
  jq "$@" "$q" "$f" >"$work/edited" && cat "$work/edited" >"$f" || fail "the case can't be set up: $q"
}
# request STATE [FILTER]: a koto request that the manager's run `lead` opened and
# the worker answered, in place of the manager's word. The shape is that of
# `koto request get`.
request() {
  jq -nc --arg m "anchor-$M" '{v: 1, session: $m, decisions: []}' >"$fake/word"
  mkdir -p "$home/.koto/requests/r1" "$home/.koto/sessions/lead"
  echo '{"workflow":"lead"}' >"$home/.koto/sessions/lead/koto-lead.state.jsonl"
  printf '{"type":"request.leg_bound","harness_id":"%s"}\n{"type":"request.leg_result","timestamp":"2026-01-02T11:00:00Z","payload":{"leg_name":"work"}}\n{"type":"request.closed","timestamp":"2026-01-02T12:00:00Z"}\n' "$W" \
    >"$home/.koto/requests/r1/request.jsonl"
  jq -nc --arg w "$W" --arg s "$1" '{request_id: "r1", request_state: $s,
    requested_by: "lead", coordinator_of_record: "lead",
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
    "${niwa_name-NIWA_VERSION}=${niwa-900.71.0}" "${token_name-GH_TOKEN}=${token-made-up}" GH_HOST="${gh_host-}" KOTO_HOME="${koto_home-}" KOTO_SESSION_BACKEND="${backend-}" KOTO_MACHINE_NAME="${machine_name-}" \
    FINISHED_NAMES="${handed-}" "$shell" "${script_dir-.niwa/answers}/$s" "$@" </dev/null 2>"$work/err"
    exit $?)
  rc=$?
  last=$(printf '%s\n' "$said" | tail -n 1)
}
# handed_over NAME...: the koto runs that the last look saw, as it leaves their names for
# the last question: those in the instance, and then those in the job folder, here none.
handed_over() {
  handed=$work/case/names
  printf '%s\n' "$@" . . >"$handed.runs"
}
# sibling NAME ID: another finished session, that the same manager started.
sibling() {
  local j=$home/.claude/jobs/${2%%-*} f
  cp -R "$root/unit" "$root/$1"
  jq --arg n "$1" --arg i "$2" --arg p "$root/$1" '.session_id = $i | .dispatch_id = $i | .instance_name = $n | .session_name = "worker_" + $n
    | .instance_path = $p' "$sess" >"$root/.niwa/sessions/$2.json"
  jq --arg n "$1" --arg i "$2" '.session_id = $i | .dispatch_id = $i | .session_name = "worker_" + $n' "$launch" >"$root/.niwa-launch/$2.json"
  jq -c --arg i "$2" '.session_id = $i' "$root/.niwa-lineage/$D.json" >"$root/.niwa-lineage/$2.json"
  cp "$script" "$home/.claude/projects/p/$2.jsonl"
  cp -R "$home/.claude/jobs/11111111" "$j"
  jq --arg i "$2" '.sessionId = $i | del(.resumeSessionId)' "$state" >"$j/state.json"
  touch -t 202601021100 "$j/state.json" "$j/timeline.jsonl" "$root/.niwa/sessions/$2.json"
  mkdir "$fake/anchor-$2"
  cp "$fake/anchor-$W/koto-anchor-$W.state.jsonl" "$fake/anchor-$2/koto-anchor-$2.state.jsonl"
  for f in origin questions; do sed "s/$W/$2/g" "$fake/$f" >"$fake/$f.anchor-$2"; done
  edit "$fake/word" '.decisions += [.decisions[0] | .id = $n | .decision.id = $n | .decision.subject.what = "finished:" + $i]' --arg n "$1" --arg i "$2"
  echo "$2" >"$work/case/ids.$1"
}
# pass NAME...: what niwa does in one pass over these instances, one after the
# other: the answers are in $work/case/said.<name>. The commands in $then run
# after the first of them.
pass() {
  echo "$W" >"$work/case/ids.unit"
  touch -t 202601021100 "$state" "$timeline" "$sess"
  printf '%s\n' "${then-}" >"$work/case/then"
  (cd "$root" && env -i PATH="$path" HOME="$home" GH_TOKEN=made-up TMPDIR="$work/case" NIWA_VERSION=900.71.0 NIWA_REMOVE_STEP=reap "$shell" -c '
    shell=$1
    shift
    for u in "$@"; do
      read -r NIWA_SESSION_IDS <"../ids.$u"
      NIWA_REMOVE_PATH=$PWD/$u
      export NIWA_SESSION_IDS NIWA_REMOVE_PATH
      "$shell" .niwa/answers/before-remove.sh >"../said.$u" 2>>../said.err
      echo "$?" >>"../said.$u"
      [ ! -e ../then ] || { . ../then; rm ../then; }
    done' pass "$shell" "$@")
}
# answered NAME STATUS REASON: what one of them got as its answer.
answered() {
  counted
  local got
  got=$(tail -n 2 "$work/case/said.$1" | tr '\n' '|')
  case $got in "$3"*"|$2|") ;; *) fail "$1 got: $got" ;; esac
  [ ! -s "$work/case/said.err" ] || fail "wrote to standard error: $(head -n 2 "$work/case/said.err")"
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
# standin FILE: writes a program of the tests' own there, from standard input.
# The folders it goes to also hold links to the system's programs, so it makes a
# new file or none: it never writes through a link.
standin() {
  rm -f "$1"
  if ! (set -C && cat >"$1") 2>/dev/null || [ -L "$1" ]; then
    echo "FAIL: the stand-in $1 can't be written"
    kill -TERM "$$"
    exit 1
  fi
  chmod +x "$1"
}
# its_grep: after "without grep", a grep whose list of counts lacks a file.
its_grep() {
  { echo '#!/bin/sh'; echo "case \$1 in -rcF) $(command -v grep) \"\$@\" | $(command -v sed) '/r1/d' ;; *) exec $(command -v grep) \"\$@\" ;; esac"; } | standin "$work/min/grep"
}
# its PROGRAM CODE: CODE runs in its place, with the program itself as $real and
# a file of its own as $n.
its() {
  without "$1"
  printf '#!/bin/sh\nreal=%s\nn=%s\n%s\n' "$tools/$1" "$work/case/n" "$2" | standin "$work/min/$1"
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
  } | standin "$work/min/git"
  {
    echo '#!/bin/sh'
    echo "if [ -e '$work/case/listed' ]; then"
    echo "  read -r c <'$work/case/listed'; c=\$((c + 1)); echo \$c >'$work/case/listed'"
    echo "  [ '${2-}' != '' ] || exit 1"
    echo "  [ \$c != '${2-}' ] || { [ '${4-}' = '' ] || $real \"\$@\" | $tools/head -n '${4-}'; exit ${3-1}; }"
    echo "fi"
    echo "exec $real \"\$@\""
  } | standin "$work/min/$1"
}
# its_koto WHAT CODE: CODE runs after koto was asked for WHAT.
its_koto() {
  without git
  ln -s "$(command -v git)" "$work/min/git"
  { echo '#!/bin/sh'; echo "$stand/koto \"\$@\""; echo 'rc=$?'; echo "case \"\$1 \$2\" in '$1') $2 ;; esac"; echo 'exit $rc'; } | standin "$work/min/koto"
}
# its_stat BODY: a stat of its own in place of the system's.
its_stat() {
  without stat
  { echo '#!/bin/sh'; echo "$1"; } | standin "$work/min/stat"
}
fail() {
  fails=$((fails + 1))
  echo "FAIL ($shell): $name: $1"
}
# expect STATUS REASON: the status, and what the reason starts with.
expect() {
  counted
  [ "$rc" = "$1" ] || fail "exit $rc, not $1 (said: $last)"
  case $last in "$2"*) ;; *) fail "said \"$last\", not \"$2...\"" ;; esac
  # Where the reason ends in what the system said about a path, it's as long as that
  # path. There, all that stands before the path has to fit.
  fits=$last
  [ -z "${ends_in_path-}" ] || fits=${last%%/*}
  # What a run waited for is only in the listing, which cuts nothing, so that may be longer.
  case $1:$fits in "0:finished: "*"; waited for a person to merge "*) fits= ;; esac
  [ -n "${whole_path-}" ] || [ "${#fits}" -le 200 ] || fail "the reason is longer than the 200 characters niwa keeps"
  # A session that stays has no word about the looks on questions in its reason.
  case $1:$last in 0:*) ;; *"${none_open#; }"*) fail "names a look, but the session stays: $last" ;; esac
  [ ! -s "$work/err" ] || fail "wrote to standard error: $(head -n 2 "$work/err")"
  [ -z "$(find "$work/case" -maxdepth 1 \( -name 'niwa-over.*' -o -name 'finished.*' \))" ] || fail "left its temporary folder behind"
}
# What a yes says at its end about the looks on questions: over asks koto
# about each question, and the other modes ask for its own list as well.
none_open="; no open question found that it asked, passed on or was asked"
none_waits=", and koto lists none"
# over NAME STATUS REASON [CHANGE]: over.sh's answer after CHANGE.
over() { mode_case over "$@"; }
# late: the same for the check right before a removal.
late() { mode_case late "$@"; }
mode_case() {
  name="$1: $2"
  start
  prepare "${5-}"
  run over.sh "$1"
  expect "$3" "$4"
  case $1:$last in
  over:"finished: "*"$none_open" | late:"finished: "*"$none_open$none_waits" | last:"finished: "*"$none_open$none_waits") ;;
  full:"finished: "*"$none_open$none_waits" | automatic:"finished: "*"$none_open$none_waits") ;;
  *:"finished: "*) fail "doesn't say which looks on questions were made: $last" ;;
  esac
}
now_ok="not switched on here"
# A name that a terminal would act on, and one that git takes for a branch.
wild=$(printf 'x\033[2J\302\233\342\200\256y')
wild8=$(printf 'x\302\233\342\200\256y')
unsure="couldn't check:"
no_time="not finished in time right before the removal, so it stays for now:"
# shellcheck disable=SC2088  # printed like this
badswitch="$unsure ~/.config/tsukumogami/remove-finished-sessions can't be used:"
not="not finished:"

# log_of RUN [FILTER]: koto's log of RUN, begun on this machine; FILTER changes it.
log_of() {
  mkdir -p "$home/.koto/sessions/$1"
  # In the cases, the manager's session has the id id-m, and any other its name after id-.
  jq -nc --arg r "$1" --arg m "anchor-$M" '{schema_version: 1, workflow: "x", session_id: (if $r == $m then "id-m" else "id-\($r)" end)}, {seq: 1, type: "workflow_initialized", payload: {machine: "here"}}, {seq: 2, type: "transitioned", payload: {}}' |
    jq -c "${2:-.}" >"$home/.koto/sessions/$1/koto-$1.state.jsonl"
}
# begun RUN TIME: its log, with the time when it began.
begun() { log_of "$1" "if .schema_version then .created_at = \"$2\" else . end"; }
# asks RUN [WHO [WRITER]]: a question in RUN, to the owner or to WHO, as koto keeps
# it, and its history with nothing after it. Its files are $asked and $history. The
# logs are here, and the list of runs that continued elsewhere is empty.
asks() {
  asked=$home/.koto/sessions/$1/ctx/koto/decisions
  mkdir -p "$asked"
  asked=$asked/000000000002
  history=$fake/history.id-$1.000000000002
  jq -nc --arg r "$1" --arg to "${2-person:owner}" --arg by "anchor-${3-$W}" '{v: 1, id: "000000000002", kind: "escalate", outcome: "escalated",
    session: {name: $r, id: "id-\($r)"}, subject: {question: "q1", text: "Which", recipient: $to}, written_by: $by, time: "2026-01-02T10:30:00.5Z",
    decider: {kind: "session", anchor: {value: $by, source: "observed"}, harness: {value: ($by | ltrimstr("anchor-")), source: "observed"}}}' >"$asked"
  jq -nc --arg r "$1" --arg to "${2-person:owner}" '{v: 1, identity: "id-\($r)/000000000002", open: true, status: "in-effect", standing: "open", raiser: {name: $r, id: "id-\($r)"},
    addressees: [{kind: ($to | split(":")[0])}], question: {id: "000000000002", text: "Which"}, answer: null,
    entries: [{entry: "raise", session: $r, session_id: "id-\($r)", id: "000000000002", time: "2026-01-02T10:30:00.5Z"}]}' >"$history"
  for r in "anchor-$W" "anchor-$M" anchor-x "$1"; do log_of "$r"; done
  runs_away=$home/.config/tsukumogami/runs-continued-elsewhere
  : >"$runs_away"
}
# answers TIME [KIND [ID [RUN]]]: the answer to it, by a person or another KIND, in the
# manager's anchor or in RUN.
answers() {
  edit "$history" '{entry: "answer", id: $i, session: $s, session_id: "id-m", outcome: "answered", counted: true, governs: true,
    text: "a", reading: "verified", time: $at, decider: {kind: $k}} as $a | .answer = $a | .open = false | .standing = "answered"
    | (.entries[] | select(.entry == "answer") | .governs) = false | .entries += [$a]' --arg s "${4-anchor-$M}" --arg at "$1" --arg k "${2-person}" --arg i "${3-000000000009}"
}
# cites RUN [ID]: a decision in RUN names that answer.
cites() {
  edit "$history" '.entries += [{entry: "citing", id: "000000000003", session: $r, session_id: "id-\($r)", kind: "judgment", time: "2026-01-02T13:30:00Z",
    cites: [{session: $s, id: $i}]}]' --arg r "$1" --arg s "anchor-$M" --arg i "${2-000000000009}"
}
# settles TIME: the question was settled from what the owner had said before.
settles() {
  edit "$history" '.open = false | .standing = "settled-on-intent" | .entries += [{entry: "settled-on-intent", id: "000000000009", session: $s, session_id: "id-m",
    counted: true, words: "go on", at: "x", time: $at, decider: {kind: "session"}}]
    | .closed_by = {kind: "settled-on-intent", session: $s, id: "000000000009", written_by: $s, time: $at}' --arg s "anchor-$M" --arg at "$1"
}
# removed RUN [RECIPIENT [KIND]]: the session asked something in RUN, somebody of KIND
# answered it in the manager's anchor, and RUN isn't here any more. koto has a copy of
# the question, in $copies; the answer's file is $aimed.
removed() {
  copies=$fake/copies
  aimed=$home/.koto/sessions/anchor-$M/ctx/koto/aimed/id-$1
  mkdir -p "$aimed"
  aimed=$aimed/000000000009
  jq -nc --arg r "$1" --arg k "${3-person}" '{v: 1, id: "000000000009", kind: "answer", outcome: "answered", subject: {session: $r, id: "000000000002"},
    target: {id: "id-\($r)", decision: "000000000002"}, decider: {kind: $k}, time: "2026-01-02T11:00:00.5Z"}' >"$aimed"
  jq -nc --arg r "$1" --arg d "anchor-$M" --arg to "${2-person:owner}" '{v: 1, session: $d, accepted: [{identity: "id-\($r)/000000000002", source: "copy", open: false,
    record: {kind: "escalate", subject: {recipient: $to}}}], conflicting: [], unlinked: [], unread: [], unreadable: [], invalid: [], missing: []}' >"$copies"
  runs_away=$home/.config/tsukumogami/runs-continued-elsewhere
  [ -e "$runs_away" ] || : >"$runs_away"
}
# aimed_in ANCHOR [KIND]: a record there that's aimed at a question, in $aimed: a
# session's answer to somebody else, or one of another KIND.
aimed_in() {
  aimed=$home/.koto/sessions/$1/ctx/koto/aimed/id-q
  mkdir -p "$aimed"
  aimed=$aimed/000000000004
  jq -nc --arg k "${2-answer}" '{v: 1, id: "000000000004", kind: $k, outcome: (if $k == "answer" then "answered" else "passed" end), subject: {session: "q", id: "000000000002", recipient: "person:owner"},
    target: {id: "q", decision: "000000000002"}, decider: {kind: "session"}, time: "2026-01-02T10:40:00.5Z"}' >"$aimed"
}
# passes RUN [WRITER [ASKER]]: the question of ASKER, $C, is passed on to the owner in
# RUN, by the session WRITER, $W, or by nobody that the record names.
passes() {
  local asker=${3:-anchor-$C}
  aimed=$home/.koto/sessions/$1/ctx/koto/aimed/id-$asker
  mkdir -p "$aimed"
  aimed=$aimed/000000000004
  jq -nc --arg r "$asker" --arg w "${2-$W}" '{v: 1, id: "000000000004", kind: "readdress", outcome: "passed", subject: {recipient: "person:owner"},
    target: {id: "id-\($r)", decision: "000000000002"}, time: "2026-01-02T10:40:00.5Z"}
    | if $w == "" then . else .written_by = "anchor-" + $w | .decider = {kind: "session", anchor: {value: .written_by}, harness: {value: $w}} end' >"$aimed"
}
# passed_and_gone: it passed on a question of $C, which isn't here any more.
passed_and_gone() {
  asks "anchor-$C" person:owner "$C"
  passes "$O"
  rm -r "$home/.koto/sessions/anchor-$C"
  echo '{"code": "decision_not_found", "command": "decisions history", "error": "made up"}' >"$history"
  echo 2 >"$history.rc"
}
# shown_answered: koto shows the owner's answer to it where it was given.
shown_answered() {
  removed "anchor-$C"
  # That list has only the questions of the session itself.
  edit "$copies" ".accepted = []"
  edit "$fake/word" '.decisions += [{id: "000000000009", status: "in-effect", counted: true, governs: true, reading: "verified", decision: {id: "000000000009",
    kind: "answer", outcome: "answered", subject: {}, decider: {kind: "person"}, time: "2026-01-02T11:00:00.5Z", target: {id: "id-anchor-\($c)", decision: "000000000002"}}}]' --arg c "$C"
}
# carries RUN TO [WRITER [ASKER]]: the same, but it's carried from somebody to TO.
carries() {
  passes "$1" "${3-$W}" "${4-}"
  edit "$aimed" '.kind = "carried" | .outcome = "carried" | .subject = {from: "anchor:x", to: $to, reason: "made up"}' --arg to "$2"
}
# closed HOW BY: the session BY closed the question in $history without an answer.
closed() {
  edit "$history" '"2026-01-02T11:00:00Z" as $at | .open = false | .standing = $how
    | .closed_by = {kind: $how, session: $by, id: "000000000009", written_by: $by, time: $at}
    | .entries += [{entry: $how, id: "000000000009", session: $by, session_id: "id-m", counted: true, words: "go on", at: "x", time: $at, decider: {kind: "session"}}]'     --arg how "$1" --arg by "$2"
}
# withdrawn [REASON [RUN]]: the last question asked was withdrawn, in its run or in RUN.
withdrawn() {
  local r=${asked%/ctx/koto/*}
  r=${r##*/}
  aimed=$home/.koto/sessions/${2-$r}/ctx/koto/aimed/id-$r
  mkdir -p "$aimed"
  aimed=$aimed/000000000009
  jq -nc --arg r "$r" --arg in "${2-$r}" --arg why "${1-made up}" '{v: 1, id: "000000000009", kind: "answer", outcome: "withdrawn", session: {name: $in, id: "id-\($in)"},
    subject: {session: $r, id: "000000000002"}, target: {id: "id-\($r)", decision: "000000000002"}, reason: $why, decider: {kind: "session"}, time: "2026-01-02T11:00:00Z"}' >"$aimed"
  edit "$history" '{entry: "answer", id: "000000000009", session: $in, session_id: "id-\($in)", outcome: "withdrawn", counted: true, governs: true, text: null, reading: "session",
    time: "2026-01-02T11:00:00Z", decider: {kind: "session"}} as $a | .open = false | .standing = "withdrawn" | .answer = $a | .entries += [$a]' --arg in "${2-$r}"
}
# noted RUN BODY: one more record in RUN, which names the session.
noted() {
  mkdir -p "$home/.koto/sessions/$1/ctx/koto/decisions"
  jq -nc --arg w "$O" '{v: 1, id: "000000000007", session: {name: "x", id: "id-x"}, subject: {what: $w}, time: "2026-01-02T10:40:00.5Z"} | '"$2" >"$home/.koto/sessions/$1/ctx/koto/decisions/000000000007"
  [ "$(jq -r .id "$home/.koto/sessions/$1/ctx/koto/decisions/000000000007" 2>&1)" = 000000000007 ] || fail "the case can't be set up: its record isn't there"
}
# passed_up: the session asked its starter, which passed that up to the owner, in
# $aimed, and then answered it.
passed_up() {
  asks "$O" "session:anchor-$M"
  answers 2026-01-02T11:00:00Z session
  aimed_in "anchor-$M" readdress
}
# spoiled HOW: what $aimed becomes.
spoiled() {
  case $1 in
  "is cut short") head -c 60 "$aimed" >"$fake/half" && cat "$fake/half" >"$aimed" ;;
  "is empty") : >"$aimed" ;;
  "can't be read") chmod 000 "$aimed" ;;
  "is in a folder that can't be read") chmod 000 "${aimed%/*}" ;;
  "is in a folder that can only be listed") chmod 400 "${aimed%/*}" ;;
  "is below a folder that can't be read") chmod 000 "${aimed%/*/*}" ;;
  "holds "*) printf '%s\n' "${1#holds }" >"$aimed" ;;
  *) false ;;
  esac
}
# Each of these, a line each, and those that another account's rights would hide.
all_spoiled="is cut short
is empty
holds []
holds {}
holds null
holds 3
holds \"x\""
[ "$(id -u)" = 0 ] || all_spoiled="$all_spoiled
can't be read
is in a folder that can't be read
is in a folder that can only be listed
is below a folder that can't be read"
# says TEXT: a line of the session's transcript, before its other ones.
says() {
  { jq -nc --arg t "$1" '{type: "note", isSidechain: true, text: $t}' && cat "$script"; } >"$home/new"
  cat "$home/new" >"$script"
}
# helper: the session had a helper, whose transcript is $helper.
helper() {
  helper=${script%.jsonl}/subagents/agent-a1.jsonl
  mkdir -p "${helper%/*}"
  echo '{"type":"user","isSidechain":true}' >"$helper"
}
# word_says [ID...]: the manager's word names these answers, and says that the
# session's run stayed on this machine and that nothing outside is unread. It covers
# the answers up to its own second.
word_says() {
  edit "$fake/word" '.decisions[0].decision.evidence = [{kind: "pointer", value: ("read:id-m/" + ($ids | splits(" ") | select(. != "")))}, ("as-of:2026-01-02T12:00:00Z", "no-unread-answers-outside", "stayed-on-this-machine" | {kind: "pointer", value: .})]' --arg ids "$*"
}
# as_of TIME: that word covers the answers up to TIME, as finished.sh was given it.
as_of() { edit "$fake/word" '.decisions[0].decision.evidence |= map(if .value | startswith("as-of:") then .value = "as-of:" + $t else . end)' --arg t "$1"; }
# held RUN ID: koto's note says that the session ID holds RUN.
held() { mkdir -p "$home/.koto/sessions/$1/ctx/koto/links/held-by" && : >"$home/.koto/sessions/$1/ctx/koto/links/held-by/anchor-$2"; }
# held_by_manager RUN: the same for the manager.
held_by_manager() {
  held "$1" "$M"
  log_of "$1"
}
# in_unit RUN: koto lists it among the runs in the instance.
in_unit() {
  edit "$fake/runs" '.sessions += [{id: $r}]' --arg r "$1"
  mkdir -p "$home/.koto/sessions/$1"
  log_of "$1"
}

# in_starters_unit RUN: the manager has an instance, and koto lists RUN there.
in_starters_unit() {
  mkdir -p "$root/boss"
  jq --arg i "$M" --arg p "$root/boss" '.session_id = $i | .session_name = "manager_one" | .instance_path = $p' "$sess" >"$root/.niwa/sessions/$M.json"
  jq -nc --arg r "$1" '{sessions: [{id: $r}]}' >"$fake/runs.in-boss"
  log_of "$1"
}

# runlog RUN FROM TO PAYLOAD: what koto keeps of a run: how it ended and its result.
runlog() {
  mkdir -p "$home/.koto/sessions/$1"
  log=$home/.koto/sessions/$1/koto-$1.state.jsonl
  jq -nc --arg f "$2" --arg t "$3" --argjson p "$4" '{type: "transitioned", payload: {from: "entry", to: $f}},
    {type: "transitioned", payload: {from: $f, to: $t}}, {type: "request_store.result", payload: {result: {payload: $p}}}' >"$log"
}
# auto: a session nobody spoke for. Its run r1 ended as done with pull request 5.
auto() {
  printf 'on\nkoto 900.62.0\nautomatic\n' >"$switch"
  edit "$fake/word" '.decisions = []'
  jq -nc --arg d "$inst/public/alpha" '{excluded_remote_only: 0, sessions: [
    {id: "anchor-x", kind: "anchor", status: "running", state: "open", execution_dir: $d, parent_workflow: null, finished_at: "2026-01-02T11:00:00Z"},
    {id: "r1", status: "terminal", state: "done", execution_dir: $d, parent_workflow: null, created_at: "2026-01-02T10:05:00.5Z",
      finished_at: "2026-01-02T10:50:00.5Z"}]}' >"$fake/runs"
  runlog r1 ci_monitor "done" '{"pr": "https://github.com/example/alpha/pull/5"}'
  one MERGED '"2026-01-02T12:00:00Z"'
}
merges() { printf '{"data":{"r0":%s}}\n' "$1" >"$fake/gh.merges"; }
# one STATE TIME: the pull request a run named.
one() { merges "{\"one\":{\"state\":\"$1\",\"mergedAt\":$2,\"headRefOid\":\"x\",\"isCrossRepository\":false}}"; }
# blocked: the same, but r1 ended as done_blocked on the branch work, and what
# was merged is the last commit there.
blocked() {
  auto
  git -C "$inst/public/alpha" symbolic-ref HEAD refs/heads/work
  edit "$fake/runs" '.sessions[1].state = "done_blocked"'
  runlog r1 ci_monitor done_blocked '{}'
  merges "{\"merged\":{\"nodes\":[{\"state\":\"MERGED\",\"mergedAt\":\"2026-01-02T12:00:00Z\",\"isCrossRepository\":false,
    \"headRefOid\":\"$(git -C "$inst/public/alpha" rev-parse work)\"}]}}"
}
# hours N: the time N hours ago.
hours() { jq -nr --argjson h "$1" 'now - $h * 3600 | todate'; }

# shellcheck disable=SC2016,SC2034  # changes are evaluated in mode_case
# refuses TEXT: finished.sh recorded nothing, and said this.
refuses() {
  [ "$rc" = 1 ] || fail "exit $rc, not 1"
  grep -q "$1" "$work/err" || fail "said: $(cat "$work/err")"
  [ ! -e "$fake/writes" ] || fail "wrote something"
  counted
}
# A command that this file doesn't have would only leave a line in the output (bash 4 or later).
command_not_found_handle() {
  echo "a command that isn't there: $1" >>"$work/unknown"
  return 127
}
# all_set: every command of this test was there, and every case was set up.
all_set() {
  [ -s "$work/unknown" ] || return 0
  name="every case is set up"
  fail "$(sort -u "$work/unknown" | head -n 20)"
}

# What both halves of the cases use.
# locked: the session's own files, out of reach. A stand-in notes each program
# that is given one of them.
locked() {
  aged=
  [ "$(id -u)" = 0 ] || chmod 000 "$script" "$inst/public" "$home/.claude/jobs/11111111"
  rm -rf "$work/min"
  mkdir "$work/min"
  # Not rm: it reads nothing, and it may be a wrapper that looks for the next
  # rm on PATH, which would be this stand-in again.
  cp -R "$tools/rm" "$work/min/rm"
  for p in "$tools"/* "$stand"/*; do
    [ "${p##*/}" != rm ] || continue
    printf '#!/bin/sh\ncase "$*" in *"%s"* | *"%s"* | *"%s"*) echo "%s $*" >>"%s" ;; esac\nexec "%s" "$@"\n' \
      "$script" "$inst/public" "$home/.claude/jobs/11111111" "${p##*/}" "$work/case/opened" "$p" | standin "$work/min/${p##*/}"
  done
  path=$work/min
}
# queue TIME WHAT: its transcript says that a message was put in the queue, or taken out.
queue() { line queue-operation "$1" "{operation: \"$2\"}" >>"$script"; }
# by FIELD NAME: the request says that this run opened it, or answers for it.
by() { edit "$fake/request" ".$1 = \"$2\""; }
# one_run ROUTE: it has the run r1, and ROUTE says that its work is finished.
one_run() {
  cat "$fake/word" >"$work/word"
  auto
  case $1 in
  word) cat "$work/word" >"$fake/word" ;;
  request) request closed ;;
  esac
}
# copy NAME RUN [FOLDER...]: a koto run by that name, which says that it's a
# copy of RUN, imported from each of these folders in turn.
copy() {
  from=$home/.koto/sessions/$1/ctx/koto/imported-from
  copylog=$home/.koto/sessions/$1/koto-$1.state.jsonl
  mkdir -p "${from%/*}"
  printf '{"from_session":"%s","from_session_id":"0000"}' "$2" >"$from"
  shift 2
  [ $# -gt 0 ] || set -- /elsewhere
  echo '{"workflow":"a copy"}' >"$copylog"
  for at in "$@"; do jq -nc --arg w "$at" '{type: "session_imported", payload: {from_workspace: $w, from_session: "q"}}' >>"$copylog"; done
  echo "$later_branch" >>"$copylog"
}
# another FILTER: a second run, r2, changed by FILTER, in the same folder.
another() { edit "$fake/runs" ".sessions += [.sessions[1] | .id = \"r2\" | $1]"; }
# waits_for WHAT: its last run's result names its pull request, 5, and waits.
waits_for() { runlog r1 ci_monitor "done" "{\"pr\": \"https://github.com/example/alpha/pull/5\", \"waiting\": \"$1\"}"; }
# on_branch RUN BRANCH: what koto notes of a run's branch.
on_branch() {
  jq -nc --arg b "$2" '{type: "variable_captured", payload: {key: "BRANCH", value: $b}}, {type: "variable_captured", payload: {key: "OTHER", value: "x"}}' \
    >>"$home/.koto/sessions/$1/koto-$1.state.jsonl"
}
# An earlier run in the same folder. first STATE RESULT [BRANCH]: r2 ended so.
first() {
  another ".state = \"$1\" | .finished_at = \"2026-01-02T10:10:00Z\""
  runlog r2 ci_monitor "$1" "$2"
  [ -z "${3-}" ] || on_branch r2 "$3"
}
# for_both: each half starts with it, because some cases give these names to something else.
for_both() {
  child='jq -nc --arg w "$W" --arg c "$C" "{session_id: \$c, instance: \"other\", parent_session: {id: \$w, source: \"observed\"}}" >"$root/.niwa-lineage/$C.json"; '
  ran='echo "{}" >"$home/.claude/projects/p/$C.jsonl"; '
  mine='{ request closed; edit "$fake/runs" ".sessions += [{id: \"r1\"}]"; runlog r1 x "done" "{}"; }'
  soon="$not its files changed in the last 10 minutes; it stays so that a scheduled copy of them can finish"
  imported='{"type":"session_imported","payload":{"from_workspace":"/elsewhere"}}'
  later_branch='{"type":"variable_captured","payload":{"key":"BRANCH","value":"later"}}'
  copied="kept: a koto run is a copy of one of its runs, so it's kept"
  did="finished: its koto runs ended, and its pull request was merged"
  five=https://github.com/example/alpha/pull/5
  named="$not everything else is met; its koto request was never closed, so it's only named now and goes at the next pass"
  t1=2026-01-02T11:30:00.5Z # before the word
  t2=2026-01-02T13:00:00.5Z # after it
}

# The cases, in two halves. Neither needs that the other ran before.
first_half() {
  for_both
  name="no script calls a koto command that deletes or ends something"
  counted
  ! grep -vhE '^ *#' "$scripts"/*.sh | grep -E 'cleanup|[^-]prune|cancel' || fail "see above"
  # --- Finished, in both ways it can be recorded ---
  over "the manager says so" 0 "finished: the session that started it says so"
  over "a closed request" 0 "finished: its koto request is closed" 'request closed'
  late "the manager says so" 0 "finished: the session that started it says so"
  late "a closed request and a merged pull request" 0 "finished: its koto request is closed" 'request closed'
  over "niwa names it with a trailing slash" 0 "finished:" 'inst=$inst/'

  # --- The same on over.sh as it is, from start to end ---
  unchanged=yes
  for m in over late last; do
    mode_case "$m" "as it is: the manager says so" 0 "finished: the session that started it says so"
    cmp -s "$scripts/over.sh" "$root/.niwa/answers/over.sh" || fail "that isn't over.sh as it is"
    mode_case "$m" "as it is: an open question" 2 "$not a question it asked is still open" 'asks "$O"'
    mode_case "$m" "as it is: its transcript can't be read" 2 "$unsure" 'echo "{" >>"$script"'
  done
  unchanged=
  # Anywhere else a look may take longer than three seconds.
  over "a look of more than three seconds has the time here" 0 "finished:" 'echo 1 >"$fake/word.slow"; echo 1 >"$fake/origin.slow"'
  mode_case last "a look of more than three seconds has the time here" 0 "finished:" 'echo 4 >"$fake/word.wait"'

  # --- What a yes says, in full and at its longest, and which looks it names ---
  # exactly MODE REASON CHANGE: the whole reason, which niwa keeps uncut.
  exactly() {
    mode_case "$1" "the whole reason: $2" 0 "$2" "$3"
    counted
    [ "$last" = "$2" ] && [ "${#last}" -le 200 ] || fail "said \"$last\", with ${#last} characters"
  }
  so="finished: the session that started it says so"
  merged="finished: its koto runs ended, and its pull request was merged"
  for m in over late last full automatic; do
    looks=$none_open
    [ "$m" = over ] || looks=$looks$none_waits
    exactly "$m" "$so$looks" :
    exactly "$m" "finished: its koto request is closed$looks" 'request closed'
    [ "$m" = automatic ] || exactly "$m" "$merged$looks" auto
  done
  exactly automatic "$merged$none_open$none_waits" auto
  exactly over "$merged; its koto request was never closed$none_open" 'request open; auto'
  # skipped MODE LOOK REASON: over.sh without LOOK doesn't name it.
  skipped() {
    name="$1: without $2, the reason doesn't name that look"
    start
    grep -vxF "  $2 \"\$id\"" "$roomy" >"$root/.niwa/answers/over.sh"
    ! cmp -s "$roomy" "$root/.niwa/answers/over.sh" || fail "over.sh doesn't have that look"
    run over.sh "$1"
    expect 0 "$3"
    [ "$last" = "$3" ] || fail "said \"$last\""
  }
  for m in over late last full; do
    skipped "$m" passed_on "$so"
    [ "$m" = over ] || skipped "$m" no_questions "$so$none_open"
  done

  # --- The last check, which reads this machine's copy ---
  mode_case last "the manager says so" 0 "finished: the session that started it says so"
  mode_case last "a run that ended as done" 0 "finished: its koto runs ended" auto
  mode_case last "a question that came up since" 2 "$not a question" \
    'cp "$fake/questions" "$fake/questions.shared"; edit "$fake/questions" ".questions = [{id: \"q1\"}]"; cp "$fake/questions" "$fake/questions.local"'
  mode_case last "a message that came since" 2 "$not a message to it was still waiting" \
    'line queue-operation 2026-01-02T12:30:00.000Z "{operation: \"enqueue\", content: \"one more thing\"}" >>"$script"'
  mode_case last "its transcript can't be read" 2 "$unsure" 'echo "{" >>"$script"'
  mode_case last "koto can't read all of its records" 2 "$unsure koto can't read all" 'edit "$fake/questions" ".unread = [{reason: \"x\"}]"'
  # What others change while the last look goes on: koto answers its first question or its
  # last one, and right after that it's there.
  came="$no_time a message or a new record came in during the look"
  word_file='starter=$home/.koto/sessions/anchor-$M/ctx/koto/decisions
    log_of "anchor-$M"; mkdir -p "$starter"; echo "{\"kind\":\"judgment\",\"decision\":{\"subject\":{\"what\":\"x\"}}}" >"$starter/000000000001"'
  mode_case last "nothing comes in during the look" 0 "finished: the session that started it says so" "$word_file"
  mode_case last "a message comes in during the look" 2 "$came" \
    'line queue-operation 2026-01-02T12:30:00.000Z "{operation: \"enqueue\"}" >"$work/case/more"; its_koto "decisions open" "/bin/cat $work/case/more >>$script"'
  # koto writes that beside the store of whoever takes the word back, under the id of the
  # session whose record it was.
  taken_back() {
    echo '{"kind": "reverse"}' >"$fake/back"
    its_koto "decisions open" "/bin/mkdir -p $home/.koto/sessions/$1/ctx/koto/aimed/$2; /bin/cat $fake/back >$home/.koto/sessions/$1/ctx/koto/aimed/$2/000000000002"
  }
  mode_case last "the word is taken back during the look" 2 "$came" "$word_file; "'taken_back "anchor-$M" id-m'
  mode_case last "another session takes the word back during the look" 2 "$came" "$word_file; "'log_of above; taken_back above id-m'
  mode_case last "another word during the look" 2 "$came" "$word_file; "'its_koto "decisions open" ": >$starter/000000000002"'
  mode_case last "its starter's first record comes in during the look" 2 "$came" \
    'starter=$home/.koto/sessions/anchor-$M/ctx/koto/decisions; its_koto "decisions open" "/bin/mkdir -p $starter; : >$starter/000000000001"'
  mode_case last "a record of somebody else's before the look" 0 "finished:" "$word_file; "'aimed_in above'
  mode_case last "a question comes in during the look" 2 "$not a question" \
    'echo "{\"v\": 1, \"at\": \"$O\", \"questions\": [{\"id\": \"q1\"}]}" >"$work/case/more"; its_koto "session needed" "/bin/cat $work/case/more >$fake/questions"'
  mode_case last "a message waits by the job record since" 2 "$not a message is still waiting" 'edit "$state" ".inFlight = {queued: 1}"'
  mode_case last "a message begins to wait during the look" 2 "$came" \
    'jq -c ".inFlight = {queued: 1}" "$state" >"$work/case/more"; its_koto "decisions open" "/bin/cat $work/case/more >$state"'
  mode_case last "switched off since" 2 "$now_ok: removing finished sessions was switched off again" 'rm "$switch"'
  name="last: what it asks"
  start
  auto
  run over.sh last
  grep "^shared" "$fake/calls" | grep -qvx "shared version" && fail "read the shared store"
  [ ! -e "$fake/gh.calls" ] || fail "asked GitHub"

  # --- What a killed run left behind ---
  name="over: old temporary folders"
  start
  mkdir "$work/case/niwa-over.abcdef"
  echo x >"$work/case/niwa-over.abcdef/x"
  touch -t 202601021100 "$work/case/niwa-over.abcdef"
  run over.sh
  expect 0 "finished:"

  # --- Every number has one place, at the top of over.sh ---
  number() { sed "s/^$1=[0-9]*/$1=$2/" "$roomy" >"$root/.niwa/answers/over.sh"; }
  over "other hours of quiet" 2 "$not its last work was less than 900000 hours ago" 'auto; number idle_hours 900000'
  over "fewer hours of quiet" 0 "finished:" 'auto; number idle_hours 2; edit "$fake/runs" ".sessions[1].finished_at = \"$(hours 3)\""'
  over "as many hours as now" 2 "$not its last work was less than 6 hours ago" 'auto; edit "$fake/runs" ".sessions[1].finished_at = \"$(hours 3)\""'
  over "other hours for a request nobody closed" 2 "$not its koto request was never closed; if" 'request open; auto; number request_hours 900000'
  over "other minutes" 2 "$not its files changed in the last 99999999 minutes" 'number quiet_minutes 99999999'

  # --- koto's version ---
  for m in over late; do
    for how in "true" "request closed" "auto" "blocked"; do
      mode_case "$m" "no koto line in the switch file: $how" 2 \
        "kept: finished, but nothing is removed until the switch file names the koto version this needs; docs/finished-sessions.md says which fixes it has to hold" \
        "$how; grep -v '^koto ' \"\$switch\" >\"\$work/new\"; cat \"\$work/new\" >\"\$switch\""
      # This one lists too little, so nothing goes with it.
      mode_case "$m" "koto 900.61.1: $how" 2 \
        "kept: finished, but removing it needs koto 900.62.0 or later, and this machine has 900.61.1" \
        "$how; echo 'koto 900.61.1 (0123abc 2026-01-01T00:00:00Z)' >\"\$fake/version\""
    done
    for v in 900.61.99 900.9.0 0.0.0 900.62.0-rc.1 900.61.9-dev 900.7.100; do
      mode_case "$m" "koto $v is older" 2 "kept: finished, but removing it needs koto 900.62.0 or later" \
        "echo 'koto $v (0123abc 2026-01-01T00:00:00Z)' >\"\$fake/version\""
    done
    for v in 900.62.0 900.62.7 900.100.0 901.0.0 900.62.1-rc.1 900.63.0-dev 901.0.0-rc.1; do
      mode_case "$m" "koto $v is new enough" 0 "finished:" "echo 'koto $v (0123abc 2026-01-01T00:00:00Z)' >\"\$fake/version\""
    done
    mode_case "$m" "a later version is asked for" 2 "kept: finished, but removing it needs koto 900.62.3 or later" \
      'printf "on\nkoto 900.62.3\n" >"$switch"'
    mode_case "$m" "the koto line stands at the end" 0 "finished:" 'printf "on\nkeep worker_two\nkoto 900.9.12\n" >"$switch"'
    for v in "" "koto" "koto 900.62.0" "koto 900.62.0 (0123abc" "koto 900.62 (0123abc x)" "koto 900.62.0.1 (0123abc x)" "koto -rc.1 (0123abc x)" \
      "koto v900.62.0 (0123abc x)" "koto  (0123abc x)" "koto 900..62 (0123abc x)" "koto 9999999.0.0 (0123abc x)" "other 900.62.0 (0123abc x)"; do
      mode_case "$m" "koto's version is '$v'" 2 "$unsure koto's version" "echo '$v' >\"\$fake/version\""
    done
    mode_case "$m" "koto's version fails" 2 "$unsure koto's version" 'echo 3 >"$fake/version.rc"'
    mode_case "$m" "koto's version is cut off" 2 "$unsure koto's version" 'printf "koto 900.62.0 (0123abc x)" >"$fake/version"'
  done

  # The script names the oldest one that may be used, and nothing else does.
  oldest=$(sed -n 's/^oldest_koto=\([0-9.]*\).*/\1/p' "$scripts/over.sh")
  name="the oldest koto is named once"
  counted
  case $oldest in *.*.*) ;; *) fail "over.sh doesn't name it: $oldest" ;; esac
  [ "$(cat "$scripts"/*.sh | grep -cF -e "$oldest" -e oldest_koto=)" = 1 ] || fail "$oldest stands in more than one line of the scripts"
  two=${oldest#*.}
  two=${two%.*}
  before=${oldest%%.*}.$((two - 1)).1
  later=${oldest%%.*}.$((two + 1)).0
  # kotos LINE HAS: the line in the switch file, and the koto on this machine.
  kotos() {
    printf 'on\nkoto %s\nautomatic\n' "$1" >"$switch"
    echo "koto $2 (0123abc 2026-01-01T00:00:00Z)" >"$fake/version"
  }
  for m in over late last full; do
    for how in true "request closed" auto; do
      mode_case "$m" "the line says koto $before, and so does koto: $how" 2 \
        "kept: finished, but removing it needs koto $oldest or later, and this machine has $before" "$how; kotos $before $before"
      mode_case "$m" "the line says koto $before, and koto is $oldest: $how" 0 "finished:" "$how; kotos $before $oldest"
      mode_case "$m" "the line says koto $later, and koto is $oldest: $how" 2 \
        "kept: finished, but removing it needs koto $later or later, and this machine has $oldest" "$how; kotos $later $oldest"
    done
    mode_case "$m" "the line says koto 0.0.1, and koto is $before" 2 "kept: finished, but removing it needs koto $oldest or later" "kotos 0.0.1 $before"
    mode_case "$m" "the line says koto $before, and koto is $oldest-rc.1" 2 "kept: finished, but removing it needs koto $oldest or later" "kotos $before $oldest-rc.1"
    mode_case "$m" "the line says koto $oldest, and so does koto" 0 "finished:" "kotos $oldest $oldest"
    mode_case "$m" "the line says koto $later, and so does koto" 0 "finished:" "kotos $later $later"
  done
  mode_case store "the line and koto are $before" 0 "the store is fine" "kotos $before $before"
  name="before-remove: the line and koto are $before, in a pass"
  start
  kotos "$before" "$before"
  run before-remove.sh
  expect 2 "kept: finished, but removing it needs koto $oldest or later"
  [ ! -e "$store" ] || fail "copied notes"
  for s in cleanup destroy retire reset; do
    name="before-remove: the line and koto are $before, by hand, for $s"
    step=$s run before-remove.sh
    expect 0 ""
  done
  for bad in "koto " "koto" "koto 900.62" "koto 900.62.0 " "koto  900.62.0" "koto v900.62.0" "koto 900.62.0-rc.1" "koto >=900.62.0" "Koto 900.62.0" "koto 900.62.x"; do
    over "an unreadable koto line: '$bad'" 2 "$badswitch line 2" "printf 'on\n%s\n' '$bad' >\"\$switch\""
    late "an unreadable koto line: '$bad'" 2 "$badswitch line 2" "printf 'on\n%s\n' '$bad' >\"\$switch\""
  done
  late "two koto lines" 2 "$unsure" 'echo "koto 900.1.0" >>"$switch"'
  late "a koto line that was cut off" 2 "$badswitch its last line" 'printf "on\nkoto 900.62.0" >"$switch"'

  # --- The switch ---
  # Off, or without the file, nothing at all is looked at: this works without
  # any of the programs that could, and writes nothing.
  for off in 'echo off >"$switch"' 'printf "off\nkoto 900.62.0\nautomatic\nkeep worker_two\n" >"$switch"' 'rm "$switch"' 'rm -r "$home/.config"'; do
    for how in true auto blocked "request closed" "request open; auto"; do
      over "$how, then $off" 2 "$now_ok: removing finished sessions is switched off" "$how; $off"
      late "$how, then $off" 2 "$now_ok: removing finished sessions was switched off again" "$how; $off"
      mode_case last "$how, then $off" 2 "$now_ok: removing finished sessions was switched off again" "$how; $off"
    done
    name="looks at nothing, after: $off"
    for m in over late last; do
      start
      prepare "$off"
      rm -rf "$work/min"
      mkdir "$work/min"
      path=$work/min
      [ "$(id -u)" = 0 ] || chmod 000 "$script" "$inst" "${notes%/tmp}"
      find "$work/case" -print 2>/dev/null | sort >"$work/before"
      said=$(cd "$root" && env -i PATH="$path" HOME="$home" GH_TOKEN=made-up TMPDIR="$work/case" NIWA_REMOVE_PATH="$inst" NIWA_SESSION_IDS="$ids" \
        "$(command -v "$shell")" .niwa/answers/over.sh "$m" 2>"$work/err")
      rc=$?
      last=$said
      expect 2 "$now_ok: removing finished sessions"
      find "$work/case" -print 2>/dev/null | sort >"$work/after"
      cmp -s "$work/before" "$work/after" || fail "$m wrote something: $(diff "$work/before" "$work/after")"
    done
    name="before-remove: switched off since it was marked, by: $off"
    start
    run over.sh over
    expect 0 "finished:"
    prepare "$off"
    run before-remove.sh
    expect 2 "$now_ok: removing finished sessions was switched off again"
    [ ! -e "$store" ] || fail "copied its notes"
  done
  # A listing reads on while it's off, but never without a keep list.
  mode_case full "switched off" 0 "finished:" 'printf "off\nkoto 900.62.0\n" >"$switch"'
  mode_case automatic "switched off" 0 "finished: its koto runs ended" 'auto; printf "off\nkoto 900.62.0\n" >"$switch"'
  mode_case full "no switch file" 2 "$unsure there's no file with this machine's keep list" 'rm "$switch"'
  mode_case automatic "no switch file" 2 "$unsure there's no file with this machine's keep list" 'auto; rm "$switch"'
  for m in over late last full automatic; do
    for bad in "" "Off" "off " "yes" "keep worker_two" "on off" "automatic"; do
      mode_case "$m" "the first line is '$bad'" 2 "$badswitch line 1 isn't on or off" "auto; printf '%s\n' '$bad' >\"\$switch\""
    done
    mode_case "$m" "off, and a line that can't be read" 2 "$badswitch line 2 isn't one" 'printf "off\nkep worker_two\n" >"$switch"'
  done
  # --- The line that says koto's store is a shared one ---
  nostore="$unsure koto's shared store isn't set here"
  for first in on off; do
    mode_case store "$first: no line about the store" 0 "the store is fine" "echo $first >\"\$switch\""
    mode_case store "$first: a shared store, and it's set" 0 "the store is fine" "printf '$first\nstore shared\n' >\"\$switch\"; backend=cloud"
    mode_case store "$first: a shared store, and nothing is set" 2 "$nostore" "printf '$first\nstore shared\n' >\"\$switch\""
    mode_case store "$first: a shared store, and the local one is set" 2 "$nostore" "printf '$first\nstore shared\n' >\"\$switch\"; backend=local"
    mode_case store "$first: a shared store, set to something else" 2 "$nostore" "printf '$first\nstore shared\n' >\"\$switch\"; backend=clouds"
    mode_case store "$first: a shared store, and koto's home is set too" 2 "$nostore" \
      "printf '$first\nstore shared\n' >\"\$switch\"; backend=cloud; koto_home=\$home/.koto"
    koto_home=
  done
  mode_case store "no switch file" 0 "the store is fine" 'rm "$switch"'
  mode_case store "the switch file is empty" 2 "$badswitch it's empty" ': >"$switch"'
  mode_case store "the switch file is a folder" 2 "$badswitch it isn't a file" 'rm "$switch"; mkdir "$switch"'
  mode_case store "nobody ever had a folder for it" 0 "the store is fine" 'rm -r "${switch%/*}"'
  mode_case store "a line that was cut off" 2 "$badswitch its last line has no line end" 'printf "on\nkeep worker_o" >"$switch"'
  mode_case store "two koto versions" 2 "$badswitch it names more than one" 'printf "on\nkoto 900.62.0\nkoto 900.63.0\n" >"$switch"'
  if [ "$(id -u)" != 0 ]; then
    mode_case store "a switch file it can't read" 2 "$badswitch it isn't a file" 'chmod 000 "$switch"'
    mode_case store "a switch folder it can't read" 2 "$badswitch its folder" 'chmod 000 "${switch%/*}"'
  fi
  # A removal by hand asks this alone. The keep list is for the clean-up that
  # runs by itself: no name on it holds a removal by hand.
  for first in on off; do
    for more in "" "store shared"; do
      for k in worker_gone worker_one unit; do
        to_file="printf '%s\n' $first 'keep $k' ${more:+'$more'} >\"\$switch\"; backend=cloud"
        what="$first, ${more:-no line about the store}, and the keep list names $k"
        mode_case store "$what" 0 "the store is fine" "$to_file"
        name="before-remove: retired by a manager: $what"
        start
        prepare "$to_file"
        edit "$inst/.niwa/retired.json" '.marked_by.writer = "retire"'
        run before-remove.sh
        expect 0 ""
      done
    done
  done
  for m in store over late last full automatic; do
    for bad in "store" "store local" "store share" "store  shared" "store shared " " store shared" "Store shared" "store shared x"; do
      mode_case "$m" "a line about the store written wrongly: '$bad'" 2 "$badswitch line 3 isn't one" "backend=cloud; echo '$bad' >>\"\$switch\""
    done
  done
  for m in late last full automatic; do
    mode_case "$m" "a shared store, and it's set" 0 "finished:" 'echo "store shared" >>"$switch"; auto; echo "store shared" >>"$switch"; backend=cloud'
    mode_case "$m" "a shared store, and nothing is set" 2 "$nostore" 'auto; echo "store shared" >>"$switch"'
  done
  # niwa asks this one without any settings.
  over "a shared store, and nothing is set" 0 "finished:" 'echo "store shared" >>"$switch"'
  name="store: what it asks"
  start
  run over.sh store
  [ ! -e "$fake/args" ] || fail "asked koto: $(cat "$fake/args")"
  over "an empty switch file" 2 "$unsure" ': >"$switch"'
  over "another word" 2 "$unsure" 'echo yes >"$switch"'
  over "a blank first line" 2 "$unsure" 'printf "\non\n" >"$switch"'
  over "a space after on" 2 "$unsure" 'echo "on " >"$switch"'
  over "a Windows line end" 2 "$unsure" 'printf "on\r\n" >"$switch"'
  over "on without a line end" 2 "$unsure" 'printf on >"$switch"'
  late "a keep line that was cut off" 2 "$badswitch its last line has no line end" 'printf "on\nkeep worker_o" >"$switch"'
  over "a link" 2 "$unsure" 'mv "$switch" "$home/elsewhere"; ln -s "$home/elsewhere" "$switch"'
  over "a dangling link" 2 "$unsure" 'rm "$switch"; ln -s "$home/nowhere" "$switch"'
  over "a folder" 2 "$unsure" 'rm "$switch"; mkdir "$switch"'
  if [ "$(id -u)" != 0 ]; then
    over "a switch file it can't read" 2 "$unsure" 'chmod 000 "$switch"'
    over "a switch folder it can't read" 2 "$unsure" 'chmod 000 "${switch%/*}"'
  fi

  # --- The keep list ---
  over "another session is on it" 0 "finished:" 'printf "on\nkoto 900.62.0\nkeep worker_two\n" >"$switch"'
  over "this one is on it" 2 "kept: this machine's keep list" 'printf "on\nkeep worker_two\nkeep worker_one\n" >"$switch"'
  over "its instance is on it" 2 "kept: this machine's keep list" 'printf "on\nkeep unit\n" >"$switch"'
  late "this one is on it" 2 "kept: this machine's keep list" 'printf "on\nkeep worker_one\n" >"$switch"'
  over "the name in its session record is on it" 2 "kept: this machine's keep list" \
    'printf "on\nkeep worker_new\n" >"$switch"; edit "$sess" ".session_name = \"worker_new\""'
  # A name that no session has stops the listing only. Otherwise one kept
  # session that's gone would stop every removal, and nobody would see it.
  for m in over late last; do
    mode_case "$m" "a name that no session has is on it" 0 "finished:" 'echo "keep nobody" >>"$switch"'
  done
  name="before-remove: a name that no session has is on the keep list"
  start
  echo "keep nobody" >>"$switch"
  run before-remove.sh
  expect 0 "finished:"
  # Nothing of a kept session is opened, in any mode: its transcript, its job
  # folder and its instance can't be read here, and nothing else notices.
  for m in over late last full automatic; do
    for sw in on off; do
      case $m:$sw in over:off | late:off | last:off) continue ;; esac
      for how in true auto blocked "request open"; do
        name="$m: kept with $sw, and nothing of it is opened: $how"
        start
        prepare "$how"
        printf '%s\nkoto 900.62.0\nautomatic\nkeep worker_one\n' "$sw" >"$switch"
        locked
        run over.sh "$m"
        expect 2 "kept: this machine's keep list names it"
        [ ! -e "$work/case/opened" ] || fail "opened: $(cat "$work/case/opened")"
        [ ! -e "$fake/calls" ] || fail "asked koto: $(cat "$fake/calls")"
      done
    done
  done
  name="kept: the stand-ins do notice"
  start
  aged=
  locked
  [ "$(id -u)" = 0 ] || chmod 644 "$script"
  run over.sh over
  [ -e "$work/case/opened" ] || fail "noticed nothing"
  # Of two sessions in an instance the keep list names the second.
  name="kept: the second session of an instance"
  start
  jq --arg i "$C" '.session_id = $i | .dispatch_id = $i | .session_name = "worker_second"' "$sess" >"$root/.niwa/sessions/$C.json"
  jq --arg i "$C" '.session_id = $i | .dispatch_id = $i | .session_name = "worker_second"' "$launch" >"$root/.niwa-launch/$C.json"
  jq -c --arg i "$C" '.session_id = $i' "$root/.niwa-lineage/$D.json" >"$root/.niwa-lineage/$C.json"
  ids="$W $C"
  echo "keep worker_second" >>"$switch"
  locked
  run over.sh over
  expect 2 "kept: this machine's keep list names it"
  [ ! -e "$work/case/opened" ] || fail "opened: $(cat "$work/case/opened")"
  over "part of a name" 0 "finished:" 'printf "on\nkoto 900.62.0\nkeep worker\n" >"$switch"'
  for bad in "keep" "keep " "keep  worker_two" "keep worker_two worker_three" "Keep worker_two" "remove worker_two" "# a remark" "" "keep *"; do
    over "an unreadable line: '$bad'" 2 "$badswitch line 2" 'printf "on\n%s\nkeep worker_two\n" "$bad" >"$switch"'
  done
  over "a list, and no name on record" 2 "$unsure" 'printf "on\nkeep worker_two\n" >"$switch"; edit "$launch" "del(.session_name)"'

  # --- Who started it, and as what ---
  over "a person's session" 2 "kept:" 'edit "$sess" ".origin = \"hook\""'
  over "not an ephemeral instance" 2 "kept:" 'edit "$sess" ".ephemeral = false"'
  over "started by a person" 2 "kept: a person" 'edit "$launch" ".attribution.kind = \"person\""'
  over "nobody recorded as starter" 2 "$unsure it isn't recorded who" 'edit "$launch" "del(.attribution)"'
  over "an unknown role on record" 2 "$unsure niwa recorded an unknown role" 'edit "$launch" ".dispatch_role = \"helper\""'
  for m in over late last; do
    mode_case "$m" "nobody recorded as starter, and on the keep list" 2 "kept: this machine's keep list" \
      'edit "$launch" "del(.attribution)"; echo "keep worker_one" >>"$switch"'
    mode_case "$m" "an unknown role, and on the keep list" 2 "kept: this machine's keep list" \
      'edit "$launch" ".dispatch_role = \"helper\""; echo "keep worker_one" >>"$switch"'
  done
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
  for m in over late last; do
    mode_case "$m" "it started a session that's gone" 0 "finished:" "$child$ran"
    # One that was sent to another machine never ran here.
    mode_case "$m" "it started a session that never ran here" 2 "$unsure it isn't known what became of a session that it started" "$child"
    mode_case "$m" "it started a session whose instance is still here" 2 "$unsure it isn't known" "$child$ran"'mkdir "$root/other"'
    mode_case "$m" "it started a session whose job folder is still here" 2 "$unsure it isn't known" "$child$ran"'mkdir "$home/.claude/jobs/44444444"'
    for lacks in session_id instance; do
      mode_case "$m" "it started a session, and there's no $lacks on record" 2 "$unsure it isn't known" \
        "$child$ran"'edit "$root/.niwa-lineage/$C.json" "del(.'$lacks')"'
    done
    mode_case "$m" "one it started is gone, and another isn't known" 2 "$unsure it isn't known" \
      "$child$ran"'jq ".session_id = \"$D\"" "$root/.niwa-lineage/$C.json" >"$root/.niwa-lineage/x.json"'
  done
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
  again="$not something happened after it was called finished: read everything since your last answer, stop it, then record finished again"
  again_request="$not something happened after its koto request was closed: read everything since your last answer, stop it, then record finished"
  more='line user 2026-01-02T12:30:00.000Z "{message: {content: \"one more thing\"}}" >>"$script"
    line assistant 2026-01-02T12:40:00.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
  over "a prompt after the word" 2 "$again" "$more"
  over "a prompt after the request was closed" 2 "$again_request" "request closed; $more"
  over "a queued prompt after the word" 2 "$again" \
    'line attachment 2026-01-02T12:30:00.000Z "{attachment: {type: \"queued_command\"}}" >>"$script"
     line assistant 2026-01-02T12:40:00.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
  # The labels are those of real messages and skill texts.
  over "a message from another session after the word" 2 "$again" \
    'line user 2026-01-02T12:30:00.000Z "{isMeta: true, turnOrigin: \"peer\", promptSource: \"system\", origin: {kind: \"peer\"},
       message: {content: \"one more thing\"}}" >>"$script"
     line assistant 2026-01-02T12:40:00.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
  for label in 'turnOrigin: \"peer\"' 'promptSource: \"system\"' 'origin: {kind: \"peer\"}'; do
    over "a message with only the label $label" 2 "$again" \
      "line user 2026-01-02T12:30:00.000Z \"{isMeta: true, $label, message: {content: \\\"one more thing\\\"}}\" >>\"\$script\"
       line assistant 2026-01-02T12:40:00.000Z '{message: {stop_reason: \"end_turn\"}}' >>\"\$script\""
  done
  over "a message still waiting when the session stopped" 2 "$not a message to it was still waiting" 'queue 2026-01-02T12:30:00.000Z enqueue'
  over "a message still waiting, though it's older than the word" 2 "$not a message to it was still waiting" 'queue 2026-01-02T11:10:00.000Z enqueue'
  over "two messages, and one was still waiting" 2 "$not a message to it was still waiting" \
    'queue 2026-01-02T11:10:00.000Z enqueue; queue 2026-01-02T11:11:00.000Z enqueue; queue 2026-01-02T11:12:00.000Z dequeue'
  for how in dequeue remove popAll; do
    over "a message that got its turn: $how" 0 "finished:" "queue 2026-01-02T11:10:00.000Z enqueue; queue 2026-01-02T11:11:00.000Z $how"
  done
  # shellcheck disable=SC2016 # its evaluates it
  for how in 'exit 1' '$real "$@" | /usr/bin/tail -n 1; exit 0'; do
    over "a message, and a search for it that fails: $how" 2 "$unsure the session's transcript" \
      "queue 2026-01-02T11:10:00.000Z enqueue; queue 2026-01-02T11:11:00.000Z enqueue; queue 2026-01-02T11:12:00.000Z popAll
       its grep 'case \"\$*\" in \"-F \"*queue-operation*) $how ;; esac; exec \$real \"\$@\"'"
  done
  over "a message, and an unknown word about it" 2 "$unsure" 'queue 2026-01-02T11:10:00.000Z enqueue; queue 2026-01-02T11:11:00.000Z odd'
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
  over "an answer after the word, and only a skill's text before it" 2 "$again" \
    'line user 2026-01-02T12:30:00.000Z "{isMeta: true, message: {content: \"how to\"}}" >>"$script"
     line assistant 2026-01-02T12:40:00.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
  over "a prompt with a picture after the word" 2 "$again" \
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
  # keep TIME: the dispatcher asked to keep it. gone: it's not here any more.
  keep_it() { edit "$fake/word" ".decisions += [{id: \"d2\", status: \"in-effect\", decision: {id: \"d2\", kind: \"judgment\", outcome: \"settled\",
    subject: {what: \"keep:$W\"}, time: \"$1\"}}]"; }
  boss='jq ".session_id = \"$M\" | .session_name = \"manager_one\" | .instance_name = \"other\" | .parent_session_id = null" "$sess" >"$root/.niwa/sessions/$M.json"; '
  for m in over late last; do
    mode_case "$m" "kept by the one that started it" 2 "kept: manager_one put it on its keep list at 2026-01-02T13:00 UTC" "$boss"'keep_it 2026-01-02T13:00:00Z'
    mode_case "$m" "kept by one that's gone since" 2 "kept: the session that started it put it on its keep list at 2026-01-02T13:00 UTC and is gone since, so a person" \
      'keep_it 2026-01-02T13:00:00Z'
    mode_case "$m" "kept, and nobody called it finished" 2 "kept:" 'auto; keep_it 2026-01-02T13:00:00Z'
    mode_case "$m" "kept, and its request is closed" 2 "kept:" 'request closed; keep_it 2026-01-02T13:00:00Z'
    mode_case "$m" "kept, and it was told something later" 2 "kept:" 'keep_it 2026-01-02T12:10:00Z
      line user 2026-01-02T12:30:00.000Z "{message: {content: \"wait\"}}" >>"$script"
      line assistant 2026-01-02T12:40:00.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"'
    mode_case "$m" "kept, and called finished later" 0 "finished:" 'keep_it 2026-01-02T11:30:00Z'
    mode_case "$m" "kept, and that was taken back" 0 "finished:" 'keep_it 2026-01-02T13:00:00Z; edit "$fake/word" ".decisions[1].status = \"reversed\""'
    mode_case "$m" "somebody else is kept" 0 "finished:" 'keep_it 2026-01-02T13:00:00Z; edit "$fake/word" ".decisions[1].decision.subject.what = \"keep:$C\""'
    mode_case "$m" "kept at a time that can't be read" 2 "$unsure" 'keep_it yesterday'
    mode_case "$m" "kept, and koto can't list it" 2 "$unsure" 'auto; keep_it 2026-01-02T13:00:00Z; echo 1 >"$fake/word.rc"'
    mode_case "$m" "kept, in a record that's damaged" 2 "$unsure koto can't read all" \
      'auto; edit "$fake/word" ".decisions = [{status: \"unreadable\", id: \"000000000009\", reason: \"integrity\"}]"'
  done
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
  # --- Whose word a closed request is ---
  # closer NAME: whoever closed it gave this name.
  closer() { edit_lines "$home/.koto/requests/r1/request.jsonl" "if .type == \"request.closed\" then .payload = {disposition: \"all_resolved\", issued_by: \"$1\"} else . end"; }
  edit_lines() { jq -c "$2" "$1" >"$work/lines" && cat "$work/lines" >"$1"; }
  # second: its instance has a second session, as after a resume.
  second() {
    jq --arg i "$C" '.session_id = $i | .dispatch_id = $i | .session_name = "worker_second"' "$sess" >"$root/.niwa/sessions/$C.json"
    jq --arg i "$C" '.session_id = $i | .dispatch_id = $i | .session_name = "worker_second"' "$launch" >"$root/.niwa-launch/$C.json"
    jq -c --arg i "$C" '.session_id = $i' "$root/.niwa-lineage/$D.json" >"$root/.niwa-lineage/$C.json"
    ids="$W $C"
  }
  itself="its koto request itself, and nobody else called it finished"
  for m in over late last; do
    mode_case "$m" "its manager opened the request and closed it" 0 "finished: its koto request is closed" "$mine"
    mode_case "$m" "its manager opened the request, and gave a name when closing it" 0 "finished: its koto request is closed" "$mine; closer lead"
    mode_case "$m" "its manager's session opened the request" 0 "finished: its koto request is closed" \
      "$mine; "'by requested_by "anchor-$M"; mkdir "$home/.koto/sessions/anchor-$M"; echo "{}" >"$home/.koto/sessions/anchor-$M/koto-anchor-$M.state.jsonl"'
    mode_case "$m" "one of its own runs opened the request" 2 "$not it opened $itself" "$mine; by requested_by r1"
    mode_case "$m" "one of its own runs answers for the request" 2 "$not it opened $itself" "$mine; by coordinator_of_record r1"
    mode_case "$m" "it opened the request itself" 2 "$not it opened $itself" "$mine; "'by requested_by "anchor-$W"'
    mode_case "$m" "it opened the request itself, under its plain id" 2 "$not it opened $itself" "$mine; "'by requested_by "$W"'
    mode_case "$m" "another session in its instance opened the request" 2 "$not it opened $itself" "$mine; "'by requested_by anchor-x'
    mode_case "$m" "a run of its own in another folder opened the request" 2 "$not it opened $itself" \
      "$mine; "'mkdir -p "$home/.koto/sessions/lead/ctx/koto/links/held-by"; echo "{}" >"$home/.koto/sessions/lead/ctx/koto/links/held-by/anchor-$W"'
    mode_case "$m" "a run of the instance's other session opened the request, in another folder" 2 "$not it opened $itself" \
      "$mine; "'second; mkdir -p "$home/.koto/sessions/lead/ctx/koto/links/held-by"; echo "{}" >"$home/.koto/sessions/lead/ctx/koto/links/held-by/anchor-$C"'
    mode_case "$m" "its manager's run says who holds it" 0 "finished:" \
      "$mine; "'mkdir -p "$home/.koto/sessions/lead/ctx/koto/links/held-by"; echo "{}" >"$home/.koto/sessions/lead/ctx/koto/links/held-by/anchor-$M"'
    mode_case "$m" "one of its own runs closed the request" 2 "$not it closed $itself" "$mine; closer r1"
    mode_case "$m" "it closed the request itself" 2 "$not it closed $itself" "$mine; "'closer "anchor-$W"'
    mode_case "$m" "the run that opened the request is gone" 2 "$not it can't be told who opened its koto request, and nobody else called it finished" \
      "$mine; "'rm -r "$home/.koto/sessions/lead"'
    mode_case "$m" "a name that's no run opened the request" 2 "$not it can't be told who opened its koto request" "$mine; by requested_by 'a person'"
    mode_case "$m" "a path opened the request" 2 "$not it can't be told who opened its koto request" "$mine; by requested_by ../sessions/lead"
    for f in requested_by coordinator_of_record; do
      mode_case "$m" "the request doesn't say $f" 2 "$unsure koto can't read one of this session's requests" "$mine; "'edit "$fake/request" "del(.$f)"'
    done
    mode_case "$m" "koto fails at the runs, with a closed request" 2 "$unsure koto can't list the runs" "$mine; "'echo 1 >"$fake/runs.rc"'
    # The manager's word counts whoever opened the request, and so does the
    # automatic rule.
    mode_case "$m" "it opened the request itself, and its manager called it finished" 0 "finished: the session that started it says so" \
      'cat "$fake/word" >"$work/word"; '"$mine; "'by requested_by r1; cat "$work/word" >"$fake/word"'
    mode_case "$m" "it opened the request itself, and automatic is on" 0 "finished: its koto runs ended, and its pull request was merged" \
      'request closed; auto; by requested_by r1'
  done
  # A second request that somebody else closed doesn't make up for its own.
  over "one request of its own and one of its manager's" 2 "$not it opened $itself" \
    "$mine; "'mkdir "$home/.koto/requests/r2"; cp "$home/.koto/requests/r1/request.jsonl" "$home/.koto/requests/r2/"
     jq -c ".requested_by = \"r1\"" "$fake/request" >"$fake/request.r2"'

  over "a request that only mentions it" 2 "$not nobody" 'request closed ".legs.work.bound_by = null | .legs.work.promoted_by = null"'
  over "a request without a closing time" 2 "$unsure" 'request closed; echo "{\"id\":\"$W\"}" >"$home/.koto/requests/r1/request.jsonl"'
  over "grep warns while it searches the requests" 2 "$unsure koto's requests can't be searched" \
    'request closed; its grep "case \$1 in -rcF) echo warning >&2 ;; esac; exec \$real \"\$@\""'
  over "the clock says nothing" 2 "$unsure the time can't be read" 'its date "exit 0"'
  over "the clock says only half of it" 2 "$unsure the time can't be read" 'its date "echo 17672"'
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
    # Outside the instance too: in its job folder, or in any other place.
    mode_case "$m" "an open run in its job folder" 2 "$not a koto run in its job folder hasn't ended" \
      'echo "needed: x" >"$fake/needed.job"; echo 1 >"$fake/needed.job.rc"'
    mode_case "$m" "a closed request, and an open run in its job folder" 2 "$not a koto run in its job folder hasn't ended" \
      'request closed; echo 1 >"$fake/needed.job.rc"; : >"$fake/needed.job"'
    mode_case "$m" "koto can't say whether a run in its job folder is open" 2 "$unsure koto can't say whether a run in its job folder" \
      'echo 2 >"$fake/needed.job.rc"; echo "not needed" >"$fake/needed.job"'
    mode_case "$m" "koto says nothing about its job folder" 2 "$unsure koto can't say whether a run in its job folder" ': >"$fake/needed.job"'
    mode_case "$m" "a run it holds somewhere else" 2 "$unsure it holds the koto run r9 outside its instance, and that isn't looked into" "held r9 $W"
    mode_case "$m" "a closed request, and a run it holds somewhere else" 2 "$unsure it holds the koto run r9 outside its instance" "request closed; held r9 $W"
    mode_case "$m" "a run that another session holds" 0 "finished:" "held r9 $M"
    mode_case "$m" "a run it holds in its instance" 0 "finished:" "auto; held r1 $W"
    mode_case "$m" "a run it holds, whose name only begins like one in its instance" 2 "$unsure it holds the koto run r11 outside" "auto; held r11 $W"
    [ "$(id -u)" = 0 ] || mode_case "$m" "it can't be read who holds a run" 2 "$unsure it can't be read which session holds" \
      "held r9 $M"'; chmod 000 "$home/.koto/sessions/r9/ctx/koto/links/held-by"'
  done

  # --- What happened after it was called finished, and what's open ---
  # ended_as STATE TEMPO TIME [FILTER]: what state.json says, and when it was last
  # changed. The manager's word and the closing of the request are from 12:00.
  ended_as() { edit "$state" ".state = \"$1\" | .tempo = \"$2\" | .updatedAt = \"2026-01-02T$3Z\" | ${4-.}"; }
  # answer TIME: the end of one more turn.
  answer() { line assistant "2026-01-02T$1Z" '{message: {stop_reason: "end_turn"}}' >>"$script"; }
  # said_by WAY: how it came to count as finished.
  said_by() {
    case $1 in
    word) ;;
    request) request closed ;;
    automatic) auto ;;
    esac
  }
  # entries STATE TIME...: the timeline, and nothing else in it.
  entries() {
    : >"$timeline"
    while [ $# -gt 0 ]; do
      echo "{\"at\":\"2026-01-02T$2Z\",\"state\":\"$1\"}" >>"$timeline"
      shift 2
    done
  }
  open_end="$not its last turn ended with something open for a person"
  stood="$not it stood at a question when it was stopped: wake it, answer, let the turn end, then stop it and record finished"
  odd_line="$unsure its job folder can't be read: timeline.jsonl isn't as expected"
  odd_state="$unsure its job folder can't be read: state.json isn't as expected"
  for m in over late last full; do
    for way in word request automatic; do
      case $way in
      word) yes="finished: the session that started it says so" since=$again ;;
      request) yes="finished: its koto request is closed" since=$again_request ;;
      automatic) yes="finished: its koto runs ended" ;;
      esac
      n="by $way:"
      # Something is open for a person: nothing said before or after counts.
      mode_case "$m" "$n called finished in a turn that ended with a question" 2 "$open_end" \
        "said_by $way"'; answer 13:00:00.000; ended_as blocked blocked 13:00:02.5 ".needs = \"which one?\" | .needsAsk = {q: 1}"'
      for f in '.state = "blocked"' '.tempo = "blocked"' '.needs = "x"' '.needsAsk = {q: 1}' '.needsAsk = true' '.needs = ["x"]' '.block = "x"' '.block = {reason: "x"}'; do
        mode_case "$m" "$n done, but $f" 2 "$open_end" "said_by $way"'; edit "$state" "$f"'
        mode_case "$m" "$n stopped, but $f" 2 "$open_end" "said_by $way"'; ended_as stopped idle 11:00:01 "$f"'
      done
      mode_case "$m" "$n a message waits by the job record" 2 "$not a message is still waiting for this session" \
        "said_by $way"'; edit "$state" ".inFlight = {tasks: 0, queued: 1}"'
      for f in 'del(.inFlight)' '.inFlight = null' '.inFlight = {tasks: 0}' '.inFlight = {queued: null}' '.inFlight = {queued: 0}'; do
        mode_case "$m" "$n no message waits: $f" 0 "$yes" "said_by $way"'; edit "$state" "$f"'
      done
      for f in '.inFlight = {queued: "1"}' '.inFlight = {queued: -1}' '.inFlight = {queued: []}' '.inFlight = 1'; do
        mode_case "$m" "$n state.json with $f" 2 "$odd_state" "said_by $way"'; edit "$state" "$f"'
      done
      mode_case "$m" "$n nothing open, in every way to say so" 0 "$yes" \
        "said_by $way"'; edit "$state" ".needs = \"\" | .needsAsk = null | .block = {}"'
      for f in 'del(.state)' '.state = 1' '.state = ""' 'del(.tempo)' '.tempo = null' 'del(.updatedAt)' '.updatedAt = "yesterday"' '.updatedAt = "2999-01-01T00:00:00Z"'; do
        mode_case "$m" "$n state.json with $f" 2 "$odd_state" "said_by $way"'; edit "$state" "$f"'
      done
      # It stood at a question. A stop clears that from state.json, and writes no
      # entry of its own into the timeline.
      for f in stopped "done" working; do
        mode_case "$m" "$n a question, and then the record says $f" 2 "$stood" \
          "said_by $way; entries working 10:00:01 blocked 11:00:01; ended_as '$f' idle 11:30:00.5"
      done
      mode_case "$m" "$n a question, and no other entry" 2 "$stood" "said_by $way; entries blocked 11:00:01; ended_as stopped idle 11:30:00.5"
      mode_case "$m" "$n a question before the last prompt, and no entry since" 2 "$stood" "said_by $way; entries 'done' 09:30:00 blocked 09:40:00"
      # Something woke it, and it was stopped before another turn ended. The last
      # turn ended at 11:00:00.
      woken="running 11:10:00 working 11:10:05; ended_as stopped idle 11:30:00.5"
      mode_case "$m" "$n a question, and then only woken" 2 "$stood" "said_by $way; entries working 10:00:01 blocked 11:00:01 $woken"
      mode_case "$m" "$n a question answered, then another one, and then only woken" 2 "$stood" \
        "said_by $way; entries blocked 10:30:00 working 10:31:00 blocked 11:00:01 $woken"
      for at in 11:00:00.999 11:00:00.000 10:59:59.999 10:59:59.000; do
        mode_case "$m" "$n a question at $at, and then only woken" 2 "$stood" "said_by $way; entries blocked $at $woken"
      done
      mode_case "$m" "$n a question answered in the next turn" 0 "$yes" \
        "said_by $way; entries blocked 11:00:01 working 11:20:00 'done' 11:30:01; ended_as 'done' idle 11:30:01.5"'
         line user 2026-01-02T11:20:00.000Z "{message: {content: \"this one\"}}" >>"$script"; answer 11:30:00.000'
      for at in '' '"at":"yesterday",' '"at":null,'; do
        mode_case "$m" "$n a question with the time '$at'" 2 "$odd_line" \
          "said_by $way; echo '{$at\"state\":\"blocked\"}' >\"\$timeline\"; echo '{\"at\":\"2026-01-02T11:00:01Z\",\"state\":\"done\"}' >>\"\$timeline\""
      done
      mode_case "$m" "$n half a line in the middle of timeline.jsonl" 2 "$odd_line" \
        "said_by $way"'; w=$(cat "$timeline"); printf "{\"at\":\"x\",\"sta\n%s\n" "$w" >"$timeline"'
      mode_case "$m" "$n a question, answered, and done" 0 "$yes" "said_by $way; entries blocked 09:59:00 working 10:00:01 'done' 11:00:01"
      mode_case "$m" "$n no timeline.jsonl" 2 "$unsure its timeline.jsonl is missing" "said_by $way"'; rm "$timeline"'
      mode_case "$m" "$n an empty timeline.jsonl" 2 "$odd_line" "said_by $way"'; : >"$timeline"'
      mode_case "$m" "$n an empty line at the end of timeline.jsonl" 2 "$odd_line" "said_by $way"'; echo >>"$timeline"'
      mode_case "$m" "$n half a line at the end of timeline.jsonl" 2 "$odd_line" "said_by $way"'; printf "{\"at\":\"x\",\"sta" >>"$timeline"'
      for l in '[]' '{}' '{"state":1}' '{"state":""}' '{"state":"done"} {"state":"done"}'; do
        mode_case "$m" "$n the last line of timeline.jsonl is $l" 2 "$odd_line" "said_by $way"'; echo "$l" >>"$timeline"'
      done
      [ "$(id -u)" = 0 ] || mode_case "$m" "$n timeline.jsonl may not be read" 2 "$odd_line" "said_by $way"'; chmod 000 "$timeline"'
      # The end of the last turn can't be told.
      mode_case "$m" "$n no transcript" 2 "$unsure" "said_by $way"'; rm "$script"'
      mode_case "$m" "$n a transcript without a turn" 2 "$unsure" "said_by $way"'; line system 2026-01-02T11:00:00.000Z "{}" >"$script"'
      mode_case "$m" "$n a transcript that was cut off" 2 "$unsure" "said_by $way"'; printf "{\"type\":\"assis" >>"$script"'
      mode_case "$m" "$n a last turn without an end" 2 "$not" \
        "said_by $way"'; line assistant 2026-01-02T11:30:00.000Z "{message: {stop_reason: \"tool_use\"}}" >>"$script"'
      mode_case "$m" "$n a last turn whose end has no time" 2 "$unsure" \
        "said_by $way"'; line assistant "" "{timestamp: null, message: {stop_reason: \"end_turn\"}}" >>"$script"'
      [ "$way" != automatic ] || continue
      # Each of the three times alone, later than the word or the closing.
      mode_case "$m" "$n the turn it was said in ended later, and the record is older" 2 "$since" "said_by $way"'; answer 13:00:00.000'
      mode_case "$m" "$n the record changed later" 2 "$since" "said_by $way"'; ended_as "done" idle 13:00:02.5'
      mode_case "$m" "$n stopped later" 2 "$since" "said_by $way"'; ended_as stopped idle 13:00:02.5'
      mode_case "$m" "$n a message later, and no answer" 2 "$since" "said_by $way"'; queue 2026-01-02T13:00:00.000Z enqueue; queue 2026-01-02T13:00:01.000Z dequeue'
      # Equal times keep, and so does a second that rounding may have made.
      for at in 12:00:00.000 12:00:00.999 11:59:59.999 11:59:59.000; do
        mode_case "$m" "$n its last turn ended at $at" 2 "$since" "said_by $way; answer $at"
        mode_case "$m" "$n its record changed at $at" 2 "$since" "said_by $way; ended_as 'done' idle $at"
      done
      mode_case "$m" "$n its last turn ended just before that" 0 "$yes" "said_by $way"'; answer 11:59:58.000; ended_as "done" idle 11:59:58.999'
      mode_case "$m" "$n stopped, and that later" 0 "$yes" "said_by $way"'; ended_as stopped idle 11:30:00.5'
      mode_case "$m" "$n a question answered in the same turn, and that later" 0 "$yes" "said_by $way; entries blocked 10:30:00 'done' 11:00:01"
      mode_case "$m" "$n a question two seconds before the turn's end, and then only woken" 0 "$yes" "said_by $way; entries blocked 10:59:58.999 $woken"
      mode_case "$m" "$n a question answered, and the turn's end isn't in the timeline" 0 "$yes" "said_by $way; entries blocked 10:30:00 working 10:31:00"
      mode_case "$m" "$n Claude Code's own lines later" 0 "$yes" \
        "said_by $way"'; line system 2026-01-02T19:00:00.000Z "{subtype: \"informational\"}" >>"$script"; echo "{\"type\":\"cost-state\"}" >>"$script"'
    done
    mode_case "$m" "a word from the future" 2 "$unsure a recorded time can't be read" 'edit "$fake/word" ".decisions[0].decision.time = \"2999-01-01T00:00:00Z\""'
  done
  over "a word from before the last turn, and one from after it" 0 "finished: the session that started it says so" \
    'answer 13:00:00.000; edit "$fake/word" ".decisions += [.decisions[0] | .id = \"d2\" | .decision.id = \"d2\" | .decision.time = \"2026-01-02T14:00:00Z\"]"'
  over "a request closed before the last turn, and a word from after it" 0 "finished: the session that started it says so" \
    'w=$(cat "$fake/word"); request closed; echo "$w" >"$fake/word"; answer 12:10:00.000; edit "$fake/word" ".decisions[0].decision.time = \"2026-01-02T12:30:00Z\""'

  # --- What the line automatic asks of the last turn ---
  # In a session as start makes it, the prompt is from 10:00, the turn's end from
  # 11:00, and the record from a second later.
  unshown="$not nobody called it finished, and Claude Code's record doesn't show that its last turn ended with nothing open"
  for m in over late last full; do
    n="automatic, its last turn:"
    mode_case "$m" "$n done in both files" 0 "finished: its koto runs ended" 'auto; entries working 10:00:01 "done" 11:00:01'
    for s in stopped working resting; do
      mode_case "$m" "$n the record says $s" 2 "$unshown" "auto; ended_as $s idle 11:00:01"
      mode_case "$m" "$n the timeline ends with $s" 2 "$unshown" "auto; entries 'done' 10:30:00 $s 11:00:01"
    done
    mode_case "$m" "$n the record is older than the turn" 2 "$unshown" 'auto; answer 11:30:00.000'
    mode_case "$m" "$n the record is from the same second" 2 "$unshown" 'auto; ended_as "done" idle 11:00:00.999'
    mode_case "$m" "$n a question since the last prompt" 2 "$unshown" 'auto; entries blocked 10:30:00 "done" 11:00:01'
    mode_case "$m" "$n a question in the second of the last prompt" 2 "$unshown" 'auto; entries blocked 10:00:00.5 "done" 11:00:01'
    mode_case "$m" "$n a question before the last prompt" 0 "finished: its koto runs ended" 'auto; entries blocked 09:59:59.9 "done" 11:00:01'
    mode_case "$m" "$n its last prompt isn't in the end of the transcript" 2 "$unshown" \
      'auto; tail -n 2 "$script" >"$work/new"; cat "$work/new" >"$script"'
    mode_case "$m" "$n an answered request nobody closed, and stopped" 2 "$unshown" \
      'request open; w=$(cat "$fake/request"); auto; echo "$w" >"$fake/request"; ended_as stopped idle 11:00:01'
    mode_case "$m" "$n no timeline.jsonl" 2 "$unsure its timeline.jsonl is missing" 'auto; rm "$timeline"'
    mode_case "$m" "$n an empty timeline.jsonl" 2 "$odd_line" 'auto; : >"$timeline"'
    mode_case "$m" "$n timeline.jsonl ends in half a line" 2 "$odd_line" 'auto; printf "{\"at\":\"x\",\"sta" >>"$timeline"'
    for l in '[]' '{}' '{"state":1}'; do
      mode_case "$m" "$n a line $l in timeline.jsonl" 2 "$odd_line" 'auto; echo "$l" >"$timeline"; echo "{\"state\":\"done\"}" >>"$timeline"'
    done
    mode_case "$m" "$n a question without a time" 2 "$odd_line" 'auto; echo "{\"state\":\"blocked\"}" >"$timeline"; echo "{\"state\":\"done\"}" >>"$timeline"'
    [ "$(id -u)" = 0 ] || mode_case "$m" "$n timeline.jsonl may not be read" 2 "$unsure" 'auto; chmod 000 "$timeline"'
  done
  # What counts as a prompt: each of these came after a question, and was answered.
  asked='auto; entries blocked 12:10:00 "done" 12:40:01; ended_as "done" idle 12:40:02'
  for f in '{message: {content: \"more\"}}' '{message: {content: [{type: \"image\"}]}}' '{isMeta: true, turnOrigin: \"peer\", message: {content: \"more\"}}' \
    '{isMeta: true, promptSource: \"system\", message: {content: \"more\"}}' '{isMeta: true, origin: {kind: \"peer\"}, message: {content: \"more\"}}'; do
    over "automatic, a question answered by a prompt like $f" 0 "finished: its koto runs ended" \
      "$asked; line user 2026-01-02T12:30:00.000Z \"$f\" >>\"\$script\"; answer 12:40:00.000"
  done
  over "automatic, a question answered by a queued prompt" 0 "finished: its koto runs ended" \
    "$asked"'; line attachment 2026-01-02T12:30:00.000Z "{attachment: {type: \"queued_command\"}}" >>"$script"; answer 12:40:00.000'
  over "automatic, a question, and only a skill's text since" 2 "$unshown" \
    "$asked"'; line user 2026-01-02T12:30:00.000Z "{isMeta: true, message: {content: \"how to\"}}" >>"$script"; answer 12:40:00.000'
  name="pass: something came up after the late check"
  start
  sibling b "$C"
  then='jq ".state = \"blocked\"" "$HOME/.claude/jobs/'${C%%-*}'/state.json" >../new && cat ../new >"$HOME/.claude/jobs/'${C%%-*}'/state.json" && touch -t 202601021100 "$HOME/.claude/jobs/'${C%%-*}'/state.json"'
  pass unit b
  then=
  answered unit 0 "finished: checked again"
  answered b 2 "$open_end"
  name="pass: it stood at a question after the late check"
  start
  sibling b "$C"
  then='echo "{\"at\":\"2026-01-02T11:00:01Z\",\"state\":\"blocked\"}" >>"$HOME/.claude/jobs/'${C%%-*}'/timeline.jsonl"'
  pass unit b
  then=
  answered unit 0 "finished: checked again"
  answered b 2 "$stood"

  # --- Which niwa asks ---
  # The script names the oldest one that may, and nothing else does.
  oldest=$(sed -n 's/^oldest_niwa=\([0-9.]*\).*/\1/p' "$scripts/over.sh")
  name="the oldest niwa is named once"
  counted
  case $oldest in *.*.*) ;; *) fail "over.sh doesn't name it: $oldest" ;; esac
  [ "$(cat "$scripts"/*.sh | grep -cF -e "$oldest" -e oldest_niwa=)" = 1 ] || fail "$oldest stands in more than one line of the scripts"
  old_niwa="kept: nothing is removed unless niwa $oldest or later asks"
  silent="$old_niwa, and this one doesn't say its version, so it's older"
  one=${oldest%%.*}
  two=${oldest#*.}
  two=${two%.*}
  three=${oldest##*.}
  for m in over late last; do
    for v in "$oldest" "$one.$two.$((three + 1))" "$one.$((two + 1)).0" "$one.$((two + 29)).0" "$one.1000.0" "$((one + 1)).0.0"; do
      mode_case "$m" "niwa $v asks" 0 "finished:" 'niwa=$v'
    done
    for v in "$one.$((two - 1)).0" "$one.$((two - 1)).99" "$one.9.9" "v$oldest" "$oldest-rc.1" "$oldest+x" "$oldest.0" "$one.$two" "$one" dev dev-0123456789ab \
      dev-0123456789ab-dirty unknown "$oldest " " $oldest" "$one..$two" 999999.0.0; do
      mode_case "$m" "niwa '$v' asks" 2 "$old_niwa, and this one says it's $v" 'niwa=$v'
    done
    mode_case "$m" "a niwa that doesn't say its version asks" 2 "$silent" 'niwa_name=UNUSED'
    mode_case "$m" "a niwa with an empty version asks" 2 "$silent" 'niwa='
    mode_case "$m" "a niwa whose version is two lines asks" 2 "$old_niwa, and this one's version can't be read" 'niwa="$oldest
$oldest"'
    mode_case "$m" "a niwa with a very long version asks" 2 "$old_niwa, and this one's version can't be read" 'niwa=$oldest$(printf "%0300d" 0)'
    mode_case "$m" "switched off, and an old niwa asks" 2 "$now_ok" 'niwa=0.1.0; echo off >"$switch"'
  done
  mode_case runs "the oldest niwa that may asks" 0 "no koto run needs it" 'handed_over anchor-x; niwa=$oldest'
  mode_case runs "an old niwa asks" 2 "$old_niwa, and this one says it's 0.1.0" 'handed_over anchor-x; niwa=0.1.0'
  mode_case runs "a niwa that doesn't say its version asks" 2 "$silent" 'handed_over anchor-x; niwa_name=UNUSED'
  # niwa doesn't start the listing, and a removal by hand has nothing to do with it.
  for m in full automatic; do mode_case "$m" "nobody says a version" 0 "finished:" 'niwa_name=UNUSED'; done
  mode_case store "an old niwa asks" 0 "the store is fine" 'niwa=0.1.0'
  mode_case store "a niwa that doesn't say its version asks" 0 "the store is fine" 'niwa_name=UNUSED'
  for v in 0.1.0 dev ""; do
    name="before-remove: niwa '$v', in a pass"
    start
    niwa=$v
    [ -n "$v" ] || niwa_name=UNUSED
    run before-remove.sh
    expect 2 "$old_niwa"
    [ ! -e "$store" ] || fail "copied notes"
    for s in cleanup destroy retire reset; do
      name="before-remove: niwa '$v', by hand, for $s"
      step=$s run before-remove.sh
      expect 0 ""
    done
    name="before-remove: niwa '$v', and the owner ended the session"
    ended=1 run before-remove.sh
    expect 0 ""
    name="before-remove: niwa '$v', and a manager retired the session"
    edit "$inst/.niwa/retired.json" '.marked_by.writer = "retire"'
    run before-remove.sh
    expect 0 ""
  done

  # --- Its files must have been unchanged for ten minutes ---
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
    mode_case "$m" "only its own job folder is gone" 2 "$unsure its state.json is missing, so this never removes it; clean it up by hand" 'rm -r "$home/.claude/jobs/11111111"'
    for f in .claude/jobs .claude/jobs/11111111; do
      mode_case "$m" "$f can't be opened" 2 "$unsure its job folder can't be read" 'chmod 000 "$home/$f"'
    done
    mode_case "$m" "no stat" 2 "$unsure when its files last changed" 'without stat'
    mode_case "$m" "stat fails" 2 "$unsure when its files last changed" 'its_stat "exit 1"'
    mode_case "$m" "stat prints nothing" 2 "$unsure when its files last changed" 'its_stat :'
    mode_case "$m" "stat prints something else" 2 "$unsure when its files last changed" 'its_stat "echo yesterday"'
    mode_case "$m" "stat prints a time before 1970" 2 "$unsure when its files last changed" 'its_stat "echo -5"'
    mode_case "$m" "Linux's stat, old files" 0 "finished:" 'its_stat "[ \"\$1 \$2\" = \"-c %Y\" ] && echo 1767351600"'
    mode_case "$m" "macOS's stat, old files" 0 "finished:" 'its_stat "[ \"\$1 \$2\" = \"-f %m\" ] && echo 1767351600"'
    mode_case "$m" "macOS's stat, new files" 2 "$soon" 'its_stat "[ \"\$1 \$2\" = \"-f %m\" ] && /bin/date +%s"'
  done

  over "its job goes on under another id" 2 "$unsure its job folder is another session's, or it went on under another id" \
    'edit "$state" ".resumeSessionId = \"$C\""'
  over "its job folder is another session's" 2 "$unsure its job folder is another session's" 'edit "$state" ".sessionId = \"$C\""'
  over "its job folder can't be read" 2 "$unsure its job folder can't be read" 'echo "{" >"$state"'
  over "its job was never resumed" 0 "finished:" 'edit "$state" "del(.resumeSessionId)"'

  # --- Something is mounted below what a removal deletes ---
  # mounted LINE...: a Linux machine whose list of mounts is a usual one and
  # these lines. The scripts read the list with jq, so that's what stands in.
  mounted() {
    its uname 'echo Linux'
    {
      printf '%s\n' '28 1 252:1 / / rw,relatime shared:1 - ext4 /dev/vda1 rw' '29 28 0:26 / /proc rw,nosuid shared:13 - proc proc rw'
      for at in "$@"; do printf '%s\n' "90 28 252:1 /elsewhere $at rw,relatime shared:1 - ext4 /dev/vda1 rw"; done
    } >"$work/mounts"
    reads_mounts
  }
  reads_mounts() {
    printf '%s\n' '#!/bin/sh' "case \"\$*\" in */proc/self/mountinfo) exec '$tools/jq' \"\$1\" \"\$2\" \"\$3\" \"\$4\" \"\$5\" \"\$6\" \"\$7\" \"\$8\" '$work/mounts' ;; esac" \
      "exec '$tools/jq' \"\$@\"" | standin "$work/min/jq"
  }
  job=$home/.claude/jobs/11111111
  below="kept: unmount what is mounted in its"
  nolist="$unsure the list of what's mounted on this machine can't be read"
  for m in over late last; do
    mode_case "$m" "nothing is mounted below it" 0 "finished:" 'mounted'
    mode_case "$m" "a mount below the job folder" 2 "$below job folder at tmp/data" 'mounted "$job/tmp/data"'
    mode_case "$m" "a mount below the instance" 2 "$below instance at public/alpha/x" 'mounted "$inst/public/alpha/x"'
    mode_case "$m" "the job folder itself is a mount" 2 "kept: unmount its job folder, which is a mounted folder" 'mounted "$job"'
    mode_case "$m" "the instance itself is a mount" 2 "kept: unmount its instance, which is a mounted folder" 'mounted "$inst"'
    mode_case "$m" "mounts at neighbours with similar names" 0 "finished:" 'mounted "${job}2" "$job-x/tmp" "${inst}2/a" "$root/other/unit/a" "${job%1}"'
    mode_case "$m" "a mount with a space in its path" 2 "$below job folder at tmp/my data" 'mounted "$job/tmp/my\\040data"'
    mode_case "$m" "a mount with a tab and a backslash in its path" 2 "$below instance at a?b\\c" 'mounted "$inst/a\\011b\\134c"'
    mode_case "$m" "a mount in the middle of the list" 2 "$below job folder at x" 'mounted /a "$job/x" /b'
    mode_case "$m" "the list of mounts isn't there" 2 "$nolist" 'mounted; rm "$work/mounts"'
    mode_case "$m" "the list of mounts is empty" 2 "$nolist" 'mounted; : >"$work/mounts"'
    mode_case "$m" "the list of mounts was cut off" 2 "$nolist" 'mounted; printf "91 28 252:1 / /ho" >>"$work/mounts"'
    mode_case "$m" "a line of the list of mounts is odd" 2 "$nolist" 'mounted; echo "91 28 252:1" >>"$work/mounts"'
    mode_case "$m" "macOS has no such list" 0 "finished:" 'mounted "$job/x"; its uname "echo Darwin"; rm "$work/mounts"; reads_mounts'
    mode_case "$m" "another system without such a list" 2 "$nolist" 'mounted; its uname "echo Other"; rm "$work/mounts"; reads_mounts'
    for how in 'exit 1' : 'printf Darw'; do
      mode_case "$m" "it can't be told which system it is: $how" 2 "$unsure it can't be told which system this is" "its uname '$how'"
    done
  done
  late "the job folder is reached through a link" 2 "$below job folder at x" \
    'mv "$home/.claude/jobs" "$home/elsewhere"; ln -s "$home/elsewhere" "$home/.claude/jobs"; mounted "$home/elsewhere/11111111/x"'
  late "the instance is reached through a link, and something is mounted in it" 2 "$below instance at a/x" \
    'mv "$inst" "$root/real"; ln -s real "$inst"; mounted "$root/real/a/x"'
  late "a mount in the instance with an empty name" 2 "$below instance at $inst/" 'mounted "$inst/"'

  # --- A koto run that was brought here from another machine ---
  brought="kept: one of its koto runs was brought here from another machine, so it's kept"
  for m in over late last; do
    for route in word request auto; do
      mode_case "$m" "a run that wasn't imported: $route" 0 "finished:" "one_run $route"
      mode_case "$m" "an imported run, never ticked since: $route" 2 "$brought" "one_run $route; "'echo "$imported" >>"$log"'
      mode_case "$m" "an imported run, ticked since: $route" 2 "$brought" \
        "one_run $route; "'{ echo "$imported"; cat "$log"; } >"$work/log"; cat "$work/log" >"$log"'
      mode_case "$m" "an imported run, written with a space: $route" 2 "$brought" "one_run $route; "'echo "{\"type\": \"session_imported\"}" >>"$log"'
      mode_case "$m" "an imported run that was started over: $route" 2 "$brought" \
        "one_run $route; "'{ echo "{\"workflow\":\"r1\",\"absorbed\":[{\"from\":\"\",\"kind\":\"imported\",\"name\":\"q1\"},{\"kind\":\"replaced\",\"name\":\"r1\"}]}"; cat "$log"; } >"$work/log"; cat "$work/log" >"$log"'
      mode_case "$m" "a run that was started over, and never imported: $route" 0 "finished:" \
        "one_run $route; "'{ echo "{\"workflow\":\"r1\",\"absorbed\":[{\"kind\":\"replaced\",\"name\":\"imported\"}]}"; cat "$log"; } >"$work/log"; cat "$work/log" >"$log"'
      mode_case "$m" "a run that only mentions an import: $route" 0 "finished:" \
        "one_run $route; "'jq -nc "{type: \"note\", payload: {text: \"\\\"type\\\":\\\"session_imported\\\"\"}}" >>"$log"'
      mode_case "$m" "an imported run under another one: $route" 2 "$brought" \
        "one_run $route; "'edit "$fake/runs" ".sessions += [.sessions[1] | .id = \"r2\" | .parent_workflow = \"r1\"]"; runlog r2 x "done" "{}"; echo "$imported" >>"$log"'
      mode_case "$m" "an imported anchor: $route" 2 "$brought" \
        "one_run $route; "'echo "$imported" >>"$home/.koto/sessions/anchor-x/koto-anchor-x.state.jsonl"'

      # --- A koto run that another one is a copy of ---
      mode_case "$m" "a run that another one is a copy of: $route" 2 "$copied" "one_run $route; copy other r1"
      mode_case "$m" "a run that a copy with other spaces names: $route" 2 "$copied" \
        "one_run $route; copy other r1; "'jq . "$from" >"$work/from"; cat "$work/from" >"$from"'
      mode_case "$m" "an earlier run that another one is a copy of: $route" 2 "$copied" \
        "one_run $route; "'edit "$fake/runs" ".sessions = [.sessions[0], .sessions[1] + {id: \"r2\", finished_at: \"2026-01-02T10:10:00Z\"}, .sessions[1]]"; echo "$later_branch" >>"$log"; runlog r2 x "done" "{}"; echo "$later_branch" >>"$log"; copy other r2'
      mode_case "$m" "an anchor that another one is a copy of: $route" 2 "$copied" "one_run $route; copy other anchor-x"
      mode_case "$m" "one of three copies names its run: $route" 2 "$copied" "one_run $route; copy a q1; copy b r1; copy c q2"
      mode_case "$m" "copies of other runs only: $route" 0 "finished:" "one_run $route; copy a q1; copy b q2"
      mode_case "$m" "copies of runs whose names begin or end the same: $route" 0 "finished:" \
        "one_run $route; copy a r1_r2; copy b r; copy c xr1; copy d r1.old"
      mode_case "$m" "a copy's file that can't be read: $route" 2 "$unsure can't read " "one_run $route; copy a q1; copy b q2; "'rm "$from"; mkdir "$from"'
      case $last in *"/b/ctx/koto/imported-from") ;; *) fail "doesn't name the file: $last" ;; esac
    done
    for bad in '' '{"from_session":"q' '{}' '[]' '"r1"' 'null' '{"from_session":null}' '{"from_session":""}' '{"from_session":["r1"]}' '{"from_session":"q1"}{"from_session":"q2"}'; do
      mode_case "$m" "a copy's file that isn't whole: '$bad'" 2 "$unsure can't read " 'one_run word; copy a q1; copy b q2; printf %s "$bad" >"$from"; copy c q3'
      case $last in *"/b/ctx/koto/imported-from") ;; *) fail "doesn't name the file: $last" ;; esac
    done
    # The folder that a copy came from is in its log.
    mode_case "$m" "a copy with the same name, from its instance" 2 "$copied" 'one_run word; copy q1 q1 "$inst"'
    mode_case "$m" "a copy with the same name, from a folder in its instance" 2 "$copied" 'one_run word; copy q1 q1 "$inst/public/alpha"'
    mode_case "$m" "a copy with the same name, from a folder in it that's gone" 2 "$copied" 'one_run word; copy q1 q1 "$inst/gone/sub"'
    mode_case "$m" "copies from folders whose names begin or end the same" 0 "finished:" \
      'one_run word; copy q1 q1 "$inst-1"; copy q2 q2 "${inst}2/public"; copy q3 q3 "$root"; copy q4 q4 "/other$inst"; mkdir "$inst-1"'
    mode_case "$m" "the second of three imports was from its instance" 2 "$copied" 'one_run word; copy a q1 /a "$inst" /b'
    mode_case "$m" "the last of three copies came from its instance" 2 "$copied" 'one_run word; copy a q1; copy b q2; copy c q3 "$inst"'
    mode_case "$m" "a copy from a link to its instance" 2 "$copied" 'one_run word; ln -s "$root" "$work/case/link"; copy a q1 "$work/case/link/unit/public"'
    mode_case "$m" "a copy from a link to another folder" 0 "finished:" 'one_run word; ln -s "$home" "$work/case/link"; copy a q1 "$work/case/link"'
    mode_case "$m" "a copy from a folder that's gone" 0 "finished:" 'one_run word; copy a q1 /nowhere/unit'
    mode_case "$m" "its instance is reached through a link, and the copy names the real one" 2 "$copied" \
      'one_run word; copy a q1 "$inst/gone"; mv "$root" "$work/case/real"; ln -s "$work/case/real" "$root"
       copy a q1 "$work/case/real/unit/gone"'
    mode_case "$m" "a copy's log is gone" 2 "$unsure can't read " 'one_run word; copy a q1; copy b q2; rm "$copylog"; copy c q3'
    case $last in *"/b/koto-b.state.jsonl") ;; *) fail "doesn't name the file: $last" ;; esac
    mode_case "$m" "a copy's log is a link" 2 "$unsure can't read " 'one_run word; copy b q2; mv "$copylog" "$work/log"; ln -s "$work/log" "$copylog"'
    for bad in '' '{"type":"note"}' '{"type":"session_imported","payl' '{"type":"session_imported"}' '{"type":"session_imported","payload":{"from_workspace":""}}' \
      '{"type":"session_imported","payload":{"from_workspace":null}}' '{"type":"session_imported","payload":{"from_workspace":"elsewhere"}}' \
      '{"type":"session_imported","payload":{"from_workspace":"/a\nb"}}' '{"note":{"type":"session_imported"}}'; do
      mode_case "$m" "a copy's log that doesn't say from where: '$bad'" 2 "$unsure can't read " 'one_run word; copy a q1; copy b q2; printf "%s\n" "$bad" >"$copylog"; copy c q3'
      case $last in *"/b/koto-b.state.jsonl") ;; *) fail "doesn't name the file: $last" ;; esac
    done
    mode_case "$m" "one of a copy's two imports doesn't say from where" 2 "$unsure can't read " \
      'one_run word; copy b q2; echo "{\"type\":\"session_imported\"}" >>"$copylog"'
    mode_case "$m" "the temporary folder can't be written to" 2 "$unsure the temporary folder can't be written to" \
      'one_run word; its mktemp "d=\$(\$real \"\$@\") && $tools/mkdir \"\$d/imported-from.end\" && echo \"\$d\""'
    mode_case "$m" "a copy's folder is a link" 2 "$copied" \
      'one_run word; copy other r1; mv "$home/.koto/sessions/other" "$work/case/other"; ln -s "$work/case/other" "$home/.koto/sessions/other"'
    mode_case "$m" "a copy's file is a link to nothing" 2 "$unsure can't read " 'one_run word; copy other r1; rm "$from"; ln -s "$work/case/gone" "$from"'
    if [ "$(id -u)" != 0 ]; then
      mode_case "$m" "a copy's file that this account may not read" 2 "$unsure can't read " 'one_run word; copy a q1; chmod 0 "$from"'
      mode_case "$m" "a run's folder that this account may not read" 2 "$unsure koto's runs can't all be searched: " \
        'one_run word; copy a q1; chmod 0 "$home/.koto/sessions/a"'
      case $last in *"/sessions/a"*) ;; *) fail "doesn't name the folder: $last" ;; esac
      chmod 700 "$home/.koto/sessions/a"
    fi
    mode_case "$m" "no run at all" 2 "$unsure koto's runs can't all be searched: " 'rm -r "$home/.koto/sessions"; echo "{\"sessions\": []}" >"$fake/runs"'
    koto_home=$work/case/kept-elsewhere
    mode_case "$m" "koto's store is somewhere else, and a copy is in it" 2 "$copied" 'one_run word; copy other r1; mv "$home/.koto" "$koto_home"'
    mode_case "$m" "koto's store is somewhere else, and a copy isn't in it" 0 "finished:" \
      'one_run word; mv "$home/.koto" "$koto_home"; copy other r1'
    koto_home=
    norun="$unsure the log of this session's koto run r1 can't be read"
    mode_case "$m" "a run without a log, with the manager's word" 2 "$norun" 'one_run word; rm "$log"'
    mode_case "$m" "a run whose log is a link, with the manager's word" 2 "$norun" 'one_run word; mv "$log" "$work/log"; ln -s "$work/log" "$log"'
    mode_case "$m" "koto fails at the runs, with the manager's word" 2 "$unsure koto can't list the runs" 'echo 1 >"$fake/runs.rc"'
    mode_case "$m" "koto prints nothing at the runs, with the manager's word" 2 "$unsure koto's list" ': >"$fake/runs"'
    mode_case "$m" "koto prints half its runs, with the manager's word" 2 "$unsure koto's list" 'one_run word; head -c 90 "$fake/runs" >"$work/half"; cat "$work/half" >"$fake/runs"'
    mode_case "$m" "koto lists a run by an odd name, with the manager's word" 2 "$unsure koto's list" 'one_run word; edit "$fake/runs" ".sessions[1].id = \"../r1\""'
  done

  # --- automatic.sh: nobody's word, but its koto runs ended and its work was merged ---
  soon() { hours 0; }
  owed="$not the result of its koto run r1 names something that's still to be done"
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
    for e in done done_already_complete; do
      mode_case "$m" "automatic: a run under another one ended as $e" 0 "$did" \
        "auto; another '.parent_workflow = \"r1\" | .state = \"$e\"'; runlog r2 x done '{}'"
    done
    for e in done_blocked cancelled done_waiting ""; do
      mode_case "$m" "automatic: a run under another one ended as '$e'" 2 "$not its koto run r2, a part of another run, ended as $e" \
        "auto; another '.parent_workflow = \"r1\" | .state = \"$e\"'; runlog r2 x done '{}'"
    done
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
      'auto; runlog r1 ci_monitor "done" "{\"pr\": \"\"}"'
    for e in done_blocked done_cancelled done_error; do
      mode_case "$m" "automatic: an earlier run, $e, and koto knows no branch" 2 "$unsure koto didn't record the branch of its earlier run r2, which ended as $e" \
        "auto; on_branch r1 later; first $e '{}'"
      mode_case "$m" "automatic: an earlier run, $e, on another branch" 2 "$not its earlier koto run r2 ended as $e, and no later run on its branch finished that" \
        "auto; on_branch r1 later; first $e '{}' work"
      mode_case "$m" "automatic: an earlier run, $e, on the same branch" 0 "$did" "auto; on_branch r1 later; first $e '{}' later"
      mode_case "$m" "automatic: an earlier run, $e, and koto doesn't know the later one's branch" 2 "$not its earlier koto run r2 ended as $e" \
        "auto; first $e '{}' later"
      mode_case "$m" "automatic: an earlier run, $e, and a part of the later branch" 2 "$not its earlier koto run r2 ended as $e" \
        "auto; on_branch r1 later; first $e '{}' late"
    done
    mode_case "$m" "automatic: neither run's branch is known" 2 "$unsure koto didn't record the branch of its earlier run r2" \
      'auto; first done_blocked "{}"'
    mode_case "$m" "automatic: an earlier run with two branches" 2 "$unsure koto didn't record the branch of its earlier run r2" \
      'auto; on_branch r1 later; first done_blocked "{}" later; on_branch r2 work'
    mode_case "$m" "automatic: an earlier run with the same branch noted twice" 0 "$did" \
      'auto; on_branch r1 later; first done_blocked "{}" later; on_branch r2 later'
    mode_case "$m" "automatic: an earlier run with an odd branch" 2 "$unsure koto didn't record the branch of its earlier run r2" \
      'auto; on_branch r1 "a b"; first done_blocked "{}" "a b"'
    mode_case "$m" "automatic: an earlier run on a branch called unknown" 0 "$did" \
      'auto; on_branch r1 unknown; first done_blocked "{}" unknown'
    mode_case "$m" "automatic: a later run on the same branch owed nothing any more" 0 "$did" \
      'auto; on_branch r1 later; first "done" "{\"next\": \"merge it\"}" later'
    mode_case "$m" "automatic: an earlier run on another branch still owes something" 2 "$not the result of its koto run r2 names something" \
      'auto; on_branch r1 later; first "done" "{\"next\": \"merge it\"}" work'
    mode_case "$m" "automatic: an earlier run ended as done, without a pull request, and its branch is there" 0 "$did" \
      'auto; on_branch r1 later; first "done" "{}" work'
    mode_case "$m" "automatic: an earlier run ended as done, without a pull request, and its branch is gone" 2 "$unsure its earlier koto run r2 named no pull request, and its branch is gone" \
      'auto; on_branch r1 later; first "done" "{}" gone'
    mode_case "$m" "automatic: an earlier run ended as done, and nothing is known of it" 2 "$unsure koto didn't record the branch of its earlier run r2, which ended as done" \
      'auto; on_branch r1 later; first "done" "{}"'
    mode_case "$m" "automatic: an earlier run without a log" 2 "$unsure the log of this session's koto run r2 can't be read" \
      'auto; on_branch r1 later; first "done" "{}" later; rm "$home/.koto/sessions/r2/koto-r2.state.jsonl"'
    # The same branch name in another folder is another branch: r4 ended there
    # on it after r2, and r3 before r4.
    mode_case "$m" "automatic: a later run on a branch of that name in another folder" 2 "$not its earlier koto run r2 ended as done_blocked" \
      'auto; on_branch r1 later; first done_blocked "{}" same; git -C "$inst/public/alpha" branch same
      edit "$fake/runs" "(.sessions[1] | .execution_dir += \"/x\") as \$x | .sessions += [\$x + {id: \"r3\", finished_at: \"2026-01-02T10:20:00Z\"}, \$x + {id: \"r4\", finished_at: \"2026-01-02T10:30:00Z\"}]"
      for r in r3 r4; do runlog $r ci_monitor "done" "{}"; on_branch $r same; done'
    mode_case "$m" "automatic: three runs on one branch, and only the last ended well" 0 "$did" \
      'auto; on_branch r1 later; first done_error "{}" later
      edit "$fake/runs" ".sessions += [.sessions[2] | .id = \"r3\" | .finished_at = \"2026-01-02T10:20:00Z\"]"
      runlog r3 ci_monitor done_error "{}"; on_branch r3 later'
    mode_case "$m" "automatic: a later error in the same folder" 2 "$not its koto run r2 ended" \
      'auto; runlog r2 ci_monitor done_error "{}"; another ".state = \"done_error\" | .finished_at = \"2026-01-02T10:55:00Z\""'
    mode_case "$m" "automatic: an earlier error in another folder" 2 "$not its koto run r2 ended" \
      'auto; another ".state = \"done_error\" | .finished_at = \"2026-01-02T10:10:00Z\" | .execution_dir += \"/x\""'
    mode_case "$m" "automatic: a run that ended a moment ago" 2 "$not its last work was less than" \
      'auto; edit "$fake/runs" ".sessions[1].finished_at = \"$(soon)\""'
    mode_case "$m" "automatic: written in a moment ago" 2 "$not its last work was less than" \
      'auto; line assistant "$(hours 0.01)" "{message: {stop_reason: \"end_turn\"}}" >>"$script"; edit "$state" ".updatedAt = \"$(soon)\""'
    mode_case "$m" "automatic: blocked, and its folder is gone" 2 "$unsure the folder of its koto run r1" \
      'blocked; edit "$fake/runs" ".sessions[1].execution_dir += \"/x\""'
    mode_case "$m" "automatic: blocked, and no branch checked out" 2 "$unsure its koto run r1 can't be matched" \
      'blocked; git -C "$inst/public/alpha" checkout -q --detach work'
    mode_case "$m" "automatic: koto fails at the runs" 2 "$unsure" 'auto; echo 1 >"$fake/runs.rc"'
    mode_case "$m" "automatic: koto prints nothing at the runs" 2 "$unsure" 'auto; : >"$fake/runs"'
    mode_case "$m" "automatic: koto prints half its runs" 2 "$unsure" 'auto; head -c 90 "$fake/runs" >"$work/half"; cat "$work/half" >"$fake/runs"'
    mode_case "$m" "automatic: a run without a time" 2 "$unsure" 'auto; edit "$fake/runs" "del(.sessions[1].finished_at)"'
    mode_case "$m" "automatic: koto refuses the session" 2 "$unsure" \
      'auto; echo 3 >"$fake/runs.rc"; echo "error: session refused" >"$fake/runs.err"; : >"$fake/runs"'
    nolog="$unsure the log of this session's koto run r1 can't be read"
    mode_case "$m" "automatic: a run without a log" 2 "$nolog" 'auto; rm "$log"'
    mode_case "$m" "automatic: an empty log" 2 "$nolog" 'auto; : >"$log"'
    mode_case "$m" "automatic: a log that was cut off" 2 "$unsure one of koto's logs on this machine ends in half a line" 'auto; head -c 200 "$log" >"$work/half"; cat "$work/half" >"$log"'
    mode_case "$m" "automatic: a run without a result" 2 "$nolog" 'auto; sed "\$d" "$log" >"$work/half"; cat "$work/half" >"$log"'
    mode_case "$m" "automatic: a result from before the end" 2 "$nolog" \
      'auto; line transitioned x "{payload: {from: \"done\", to: \"done\"}}" >>"$log"'
    mode_case "$m" "automatic: a log with another end than koto's list" 2 "$nolog" 'auto; runlog r1 ci_monitor done_error "{}"'
    mode_case "$m" "automatic: a pull request elsewhere" 2 "$nolog" 'auto; runlog r1 ci_monitor "done" "{\"pr\": \"https://example.org/5\"}"'
    mode_case "$m" "automatic: a run without a beginning" 2 "$unsure" 'auto; edit "$fake/runs" "del(.sessions[1].created_at)"'
    for owes in waiting question next; do
      mode_case "$m" "automatic: a result that still owes something: $owes" 2 "$not the result of its koto run r1 names something that's still to be done" \
        'auto; runlog r1 ci_monitor "done" "{\"pr\": \"https://github.com/example/alpha/pull/5\", \"'$owes'\": \"x\"}"'
      mode_case "$m" "automatic: a result with an empty $owes" 0 "$did" \
        'auto; runlog r1 ci_monitor "done" "{\"pr\": \"https://github.com/example/alpha/pull/5\", \"'$owes'\": \"\"}"'
    done
    # It only waited for a person to merge its own pull request.
    mode_case "$m" "automatic: waited for the merge" 0 "$did" "auto; waits_for $five:human"
    mode_case "$m" "automatic: waited for the merge, written twice" 0 "$did" "auto; waits_for $five:human,$five:human"
    mode_case "$m" "automatic: blocked, and waited for the merge" 0 "$did" \
      "blocked; runlog r1 ci_monitor done_blocked '{\"pr\": \"$five\", \"waiting\": \"$five:human\"}'"'; edit "$fake/gh.merges" ".data.r0 = {one: .data.r0.merged.nodes[0]}"'
    for w in https://github.com/example/alpha/pull/6:human https://github.com/example/beta/pull/5:human \
      https://github.com/other/alpha/pull/5:human "#5:human" alpha#5:human example/alpha#5:human 5:human "$five" "$five:" "$five:predecessor" \
      "$five:human " " $five:human" "$five:human," ",$five:human" "$five:human, $five:human" "$five:human,$five:predecessor" \
      "$five:human,https://github.com/example/alpha/pull/6:human" "$five:human and more" "$five:Human" "x$five:human" human; do
      mode_case "$m" "automatic: waits for something else: $w" 2 "$owed" "auto; waits_for '$w'"
    done
    mode_case "$m" "automatic: waits for a merge, in a list" 2 "$owed" "auto; runlog r1 ci_monitor 'done' '{\"pr\": \"$five\", \"waiting\": [\"$five:human\"]}'"
    mode_case "$m" "automatic: waits for a merge, and names no pull request" 2 "$owed" \
      "auto; runlog r1 ci_monitor 'done' '{\"waiting\": \"$five:human\"}'"
    mode_case "$m" "automatic: waits for a merge, and both addresses are empty" 2 "$owed" \
      "auto; runlog r1 ci_monitor 'done' '{\"pr\": \"\", \"waiting\": \":human\"}'"
    for owes in question next; do
      mode_case "$m" "automatic: waited for the merge, and a $owes" 2 "$owed" \
        "auto; runlog r1 ci_monitor 'done' '{\"pr\": \"$five\", \"waiting\": \"$five:human\", \"$owes\": \"x\"}'"
    done
    for from in verification verification_plan verification_ready verification_deferred ci_monitor ci_pass_counting; do
      mode_case "$m" "automatic: blocked at $from" 0 "$did" "blocked; runlog r1 $from done_blocked '{}'"
    done
    for from in implementation analysis take_issue "done" release_issue verification_new odd-name; do
      mode_case "$m" "automatic: blocked at $from" 2 "$not its koto run r1 was blocked before its change was checked" \
        "blocked; runlog r1 $from done_blocked '{}'"
    done
    back='blocked; runlog r1 release_issue done_blocked "{}"; edit "$log" "if .payload.from == \"entry\" then .payload.from = \"FROM\" else . end" -c'
    mode_case "$m" "automatic: blocked at ci_monitor, and the issue was given back" 0 "$did" "$(printf '%s' "$back" | sed s/FROM/ci_monitor/)"
    mode_case "$m" "automatic: blocked at implementation, and the issue was given back" 2 "$not its koto run r1 was blocked before" \
      "$(printf '%s' "$back" | sed s/FROM/implementation/)"
    mode_case "$m" "automatic: blocked, and something is still owed" 2 "$not the result of its koto run r1 names" \
      'blocked; runlog r1 ci_monitor done_blocked "{\"next\": \"merge it\"}"'
    mode_case "$m" "automatic: told something after its last turn" 2 "$not it was told something after its last turn" \
      'auto; queue 2026-01-02T11:10:00.000Z enqueue; queue 2026-01-02T11:11:00.000Z remove'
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
    # A request nobody closed, though the session answered it.
    open="$not its koto request is still open"
    mode_case "$m" "without automatic: a request it answered" 2 "$open" 'request open; auto; echo on >"$switch"'
    for e in "failure done_blocked blocked" "failure done_error error" "success done_cancelled cancelled" "success done_stopped waiting" "success done deferred"; do
      mode_case "$m" "automatic: an open request that ended as $e" 2 "$open" "part $e; edit \"\$fake/request\" '.request_state = \"open\"'; auto"
    done
    mode_case "$m" "automatic: an open request without an answer" 2 "$open" 'request open ".legs.work |= (.result = null | .disposition = \"open\")"; auto'
    mode_case "$m" "automatic: an open request with one part unanswered" 2 "$open" \
      'request open ".legs.more = (.legs.work | .name = \"more\" | .result = null | .disposition = \"open\")"; auto'
    for owes in waiting question next; do
      mode_case "$m" "automatic: an open request that names something in $owes" 2 "$open" \
        "request open '.legs.work.result.payload.$owes = \"a clause\"'; auto"
    done
    mode_case "$m" "automatic: an answer koto gives no time for" 2 "$unsure koto doesn't say when this session answered" \
      'request open; sed -i.old /leg_result/d "$home/.koto/requests/r1/request.jsonl"; auto'
    mode_case "$m" "automatic: an open request it answered 23 hours ago" 2 "$not its koto request was never closed; if nothing else happens it may go from" \
      'request open; sed "s/2026-01-02T11:00:00Z/$(hours 23)/" "$home/.koto/requests/r1/request.jsonl" >"$work/new"; cat "$work/new" >"$home/.koto/requests/r1/request.jsonl"; auto'
    mode_case "$m" "automatic: an open request, and no pull request" 2 "$not its last koto run opened no" 'request open; auto; runlog r1 ci_monitor "done" "{}"'
  done
  over "automatic: an open request it answered" 0 "$did; its koto request was never closed" 'request open; auto'
  # Its words may say that something is owed. Nothing here reads them.
  over "automatic: an open request, and a clause is owed by its words" 0 "$did" \
    'request open ".legs.work.result.payload.reason = \"All done. One clause is still owed.\""; auto'
  two='request open; mkdir "$home/.koto/requests/r2"; cp "$home/.koto/requests/r1/request.jsonl" "$home/.koto/requests/r2/"; auto; '
  over "automatic: two requests, one closed and one it answered" 0 "$did; its koto request was never closed" \
    "$two"'jq -c ".request_state = \"closed\" | .close_disposition = \"all_resolved\"" "$fake/request" >"$fake/request.r2"'
  over "automatic: two requests, one failed and one it answered" 2 "$not its koto request was closed without" \
    "$two"'jq -c ".request_state = \"closed\" | .close_disposition = \"all_resolved\" | .legs.work.result.status = \"failure\"" "$fake/request" >"$fake/request.r2"'
  over "automatic: two requests, one unanswered and one it answered" 2 "$open" "$two"'jq -c ".legs.work.result = null" "$fake/request" >"$fake/request.r2"'
  late "automatic: an open request, and its pull request was closed" 2 "$not a koto run ended without" 'request open; auto; one CLOSED null'
  late "automatic: the first time everything is met" 2 "$named" 'request open; auto'
  note=$home/.local/state/tsukumogami/named/unit
  name="automatic: a moment later"
  run over.sh late
  expect 2 "$named"
  before() { sed "1s/.*/$(($(date +%s) - $1))/" "$note" >"$work/older"; cat "$work/older" >"$note"; }
  name="automatic: in a later pass"
  before 60
  run over.sh late
  expect 0 "$did; its koto request was never closed"
  name="automatic: in a later pass, by the listing's own question"
  run over.sh automatic
  expect 0 "$did; its koto request was never closed"
  for change in 'queue 2026-01-02T10:59:00.000Z enqueue; queue 2026-01-02T11:00:02.000Z popAll; line assistant 2026-01-02T11:00:03.000Z "{message: {stop_reason: \"end_turn\"}}" >>"$script"; edit "$state" ".updatedAt = \"2026-01-02T11:00:05Z\""' \
    'one MERGED "\"2026-01-02T12:01:00Z\""' 'edit "$fake/runs" ".sessions[1].finished_at = \"2026-01-02T10:51:00Z\""' \
    'another ".finished_at = \"2026-01-02T10:10:00Z\" | .execution_dir += \"/x\""; runlog r2 x "done" "{}"' \
    'sed "s/T11:00:00Z/T11:00:09Z/" "$home/.koto/requests/r1/request.jsonl" >"$work/new"; cat "$work/new" >"$home/.koto/requests/r1/request.jsonl"' \
    'echo x >"$note"' 'rm "$note"' 'before -9000'; do
    name="automatic: named, and then: $change"
    start
    request open
    auto
    run over.sh late
    before 60
    prepare "$change"
    run over.sh late
    expect 2 "$named"
  done
  name="automatic: only the late check notes that it was named"
  start
  request open
  auto
  for m in over last full automatic; do run over.sh "$m"; done
  expect 2 "$named"
  [ ! -e "${note%/*}" ] || fail "noted it"
  name="automatic: named, and then kept"
  run over.sh late
  before 60
  echo "keep worker_one" >>"$switch"
  run over.sh late
  expect 2 "kept: this machine's keep list"
  if [ "$(id -u)" != 0 ]; then
    late "automatic: it can't be noted that it was named" 2 "$unsure it can't be noted" \
      'request open; auto; mkdir -p "$home/.local/state"; chmod 500 "$home/.local/state"'
  fi
  # koto warns about an object it wrote itself (koto#1232).
  probe='echo "warning: skipping an object: koto-probe" >"$fake/runs.err"'
  late "automatic: koto warns when it lists the runs" 2 "$unsure koto can't list the runs" "auto; $probe"
  late "without automatic: the same warning" 2 "$unsure koto can't list the runs of this session" "$probe"
  late "automatic: a request closed as blocked, and never merged" 2 "$not a koto run ended without" \
    "request closed; $asked"'; echo "{\"data\":{\"r0\":{\"merged\":{\"nodes\":[]}}}}" >"$fake/gh.merges"'
  late "automatic: its pull request is open" 2 "$not a pull request of one" 'auto; one OPEN null'
  late "automatic: its pull request was closed" 2 "$not a koto run ended without" 'auto; one CLOSED null'
  late "automatic: merged a moment ago" 2 "$not its last work was less" 'auto; one MERGED "\"$(soon)\""'
  late "automatic: blocked, and merged before it began" 2 "$not a koto run ended without" \
    'blocked; edit "$fake/gh.merges" ".data.r0.merged.nodes[0].mergedAt = \"2026-01-02T10:00:00Z\""'
  late "automatic: blocked, and merged before it ended" 0 "$did" \
    'blocked; edit "$fake/gh.merges" ".data.r0.merged.nodes[0].mergedAt = \"2026-01-02T10:40:00Z\""'
  late "automatic: blocked, and something else was merged" 2 "$not a koto run ended without a merged pull request of its last commit" \
    'blocked; edit "$fake/gh.merges" ".data.r0.merged.nodes[0].headRefOid = \"y\""'
  late "automatic: blocked, and a commit was made after it" 2 "$not a koto run ended without a merged pull request of its last commit" \
    'blocked; git -C "$inst/public/alpha" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m two'
  late "automatic: blocked, and it isn't said which commit was merged" 2 "$unsure" \
    'blocked; edit "$fake/gh.merges" "del(.data.r0.merged.nodes[0].headRefOid)"'
  theirs='blocked; runlog r1 ci_monitor done_blocked "{\"pr\": \"https://github.com/example/alpha/pull/5\"}"; '
  late "automatic: blocked, and it named the merged pull request" 0 "$did" \
    "$theirs"'edit "$fake/gh.merges" ".data.r0 = {one: .data.r0.merged.nodes[0]}"'
  late "automatic: blocked, and what it named was merged with another commit" 2 "$not a koto run ended without" \
    "$theirs"'edit "$fake/gh.merges" ".data.r0 = {one: (.data.r0.merged.nodes[0] | .headRefOid = \"y\")}"'
  late "automatic: blocked, and only a fork's was merged" 2 "$not a koto run ended without" \
    'blocked; edit "$fake/gh.merges" ".data.r0.merged.nodes[0].isCrossRepository = true"'
  late "automatic: blocked, and it isn't said where it came from" 2 "$unsure" \
    'blocked; edit "$fake/gh.merges" "del(.data.r0.merged.nodes[0].isCrossRepository)"'
  late "automatic: blocked, and never merged" 2 "$not a koto run ended without" 'blocked; merges "{\"merged\":{\"nodes\":[]}}"'
  older='another ".finished_at = \"2026-01-02T10:10:00Z\" | .execution_dir += \"/x\""
    runlog r2 ci_monitor "done" "{\"pr\": \"https://github.com/example/beta/pull/6\"}"
    second() { edit "$fake/gh.merges" ".data.r1 = {one: {state: \"$1\", mergedAt: null, headRefOid: \"z\", isCrossRepository: false}}"; }'
  late "automatic: an earlier run's pull request is open" 2 "$not a pull request of one" \
    'auto; eval "$older"; second OPEN'
  late "automatic: an earlier run's pull request was closed" 0 "$did" \
    'auto; eval "$older"; second CLOSED'
  # The same in the same folder: its pull request is asked for by its number.
  # earlier STATE OF THE RUN, BRANCH, STATE OF ITS PULL REQUEST.
  earlier() {
    auto
    on_branch r1 later
    first "$1" "{\"pr\": \"https://github.com/example/beta/pull/6\"}" "$2"
    edit "$fake/gh.merges" ".data.r1 = {one: {state: \"$3\", mergedAt: (if \"$3\" == \"MERGED\" then \"2026-01-02T11:00:00Z\" else null end),
      headRefOid: \"z\", isCrossRepository: false}}"
  }
  for at in later work gone ""; do
    late "automatic: an earlier run in the same folder, done on '$at', and its pull request is open" 2 "$not a pull request of one of its koto runs is still open" "earlier done '$at' OPEN"
    for s in MERGED CLOSED; do
      late "automatic: an earlier run in the same folder, done on '$at', and its pull request is $s" 0 "$did" "earlier done '$at' $s"
    done
  done
  # Any other end keeps the session, whatever became of its pull request, unless
  # a later run on its branch settled it.
  for e in done_blocked done_cancelled done_error done_new; do
    for s in OPEN MERGED CLOSED; do
      late "automatic: an earlier run in the same folder, $e on 'work', and its pull request is $s" 2 "$not its earlier koto run r2 ended as $e, and no later run on its branch finished that" \
        "earlier $e work $s"
      late "automatic: an earlier run in the same folder, $e on no known branch, and its pull request is $s" 2 "$unsure koto didn't record the branch of its earlier run r2, which ended as $e" \
        "earlier $e '' $s"
    done
    late "automatic: an earlier run in the same folder, $e on 'later', and its pull request is open" 2 "$not a pull request of one of its koto runs is still open" "earlier $e later OPEN"
    for s in MERGED CLOSED; do
      late "automatic: an earlier run in the same folder, $e on 'later', and its pull request is $s" 0 "$did" "earlier $e later $s"
    done
  done
  late "automatic: an earlier run's pull request is asked for by its number" 0 "$did" 'earlier "done" work MERGED'
  grep -q 'r1:repository(owner:"example",name:"beta"){one:pullRequest(number:6)' "$fake/gh.calls" || fail "asked: $(cat "$fake/gh.calls")"
  late "automatic: GitHub leaves out an earlier run in the same folder" 2 "$unsure" 'earlier "done" gone OPEN; edit "$fake/gh.merges" "del(.data.r1)"'
  for w in $five:human $five:human,$five:human; do
    late "automatic: it says what it waited for: $w" 0 "$did; waited for a person to merge $five; merged on 2026-01-02" "auto; waits_for $w"
    late "automatic: waited for the merge, and it was closed: $w" 2 "$not a koto run waited for a person to merge its pull request, and that was closed instead" \
      "auto; waits_for $w; one CLOSED null"
    late "automatic: waited for the merge, and it's still open: $w" 2 "$not a pull request of one" "auto; waits_for $w; one OPEN null"
  done
  late "automatic: waited for the merge, a moment ago" 2 "$not its last work was less" "auto; waits_for $five:human; "'one MERGED "\"$(soon)\""'
  late "automatic: waited for the merge, and GitHub fails" 2 "$unsure GitHub" "auto; waits_for $five:human; echo 1 >\"\$fake/gh.rc\""
  late "automatic: waited for the merge, and GitHub leaves it out" 2 "$unsure" "auto; waits_for $five:human; merges '{\"one\":null}'"
  late "automatic: waited for the merge, and GitHub says no more" 2 "$unsure" "auto; waits_for $five:human; : >\"\$fake/gh.merges\""
  # For an earlier run a closed pull request is enough, unless it waited for the merge.
  six=https://github.com/example/beta/pull/6
  late "automatic: an earlier run waited for a merge, and it was closed" 2 "$not a koto run waited for a person to merge" \
    'auto; eval "$older"; second CLOSED; runlog r2 ci_monitor "done" "{\"pr\": \"$six\", \"waiting\": \"$six:human\"}"'
  late "automatic: an earlier run waited for the last one's merge" 2 "$not the result of its koto run r2 names" \
    'auto; eval "$older"; second CLOSED; runlog r2 ci_monitor "done" "{\"pr\": \"$six\", \"waiting\": \"$five:human\"}"'
  late "automatic: without waiting, nothing is said about it" 0 "$did" auto
  case $said in *"waited for"*) fail "said: $said" ;; esac
  late "automatic: an open request, and its own answer waits for the merge" 2 "$not its koto request" \
    "request open '.legs.work.result.payload.waiting = \"$five:human\"'; auto"
  late "automatic: GitHub leaves an earlier run out" 2 "$unsure" 'auto; eval "$older"'
  late "automatic: an open question" 2 "$not a question" 'auto; edit "$fake/questions" ".questions = [{id: \"q1\"}]"'
  late "automatic: another branch's pull request is open" 2 "$not pull request #7" 'auto; edit "$fake/gh" ".data.b0.open.nodes = [{number: 7}]"'
  late "automatic: gh prints nothing" 2 "$unsure" 'auto; : >"$fake/gh.merges"'
  late "automatic: gh answers with an error" 2 "$unsure" 'auto; edit "$fake/gh.merges" ".errors = [{message: \"no\"}]"'
  late "automatic: gh prints half an answer" 2 "$unsure" 'auto; printf "{\"data\":{\"r0\":" >"$fake/gh.merges"'
  late "automatic: an unknown state" 2 "$unsure" 'auto; one ODD null'
  name="automatic: what gh is asked"
  start
  auto
  run over.sh late
  grep -q 'r0:repository(owner:"example",name:"alpha"){one:pullRequest(number:5){state mergedAt headRefOid isCrossRepository}}' "$fake/gh.calls" || fail "asked: $(cat "$fake/gh.calls")"
  start
  blocked
  run over.sh late
  grep -q 'r0:repository(owner:"example",name:"alpha"){merged:pullRequests(headRefName:"work",states:MERGED' "$fake/gh.calls" ||
    fail "asked: $(cat "$fake/gh.calls")"

  # --- The owner's answers. The manager's word is from 12:00 ---
  unread="$not the owner answered"
  unconfirmed="$not nobody confirmed"
  open="$not a question it asked is still open"
  away="kept: a koto run of its, or of the session that started it, was continued on another machine"
  for m in over late last full; do
    # A question of the session's own, in its anchor, in a run of its own, or in a
    # run outside its instance.
    # The last two are in a run whose record names only the decider.
    alone="asks alone; edit \"\$asked\" '.written_by = \"alone\" | .decider"
    for where in 'asks "$O"' 'in_unit r5; asks r5' 'asks elsewhere' "$alone.harness = null'" "$alone.anchor.value = \"unknown\"'"; do
      n="the owner's answer, $where:"
      mode_case "$m" "$n the word doesn't name it" 2 "$unread" "$where; answers $t1; word_says"
      mode_case "$m" "$n a word from before this was asked" 2 "$unread" "$where; answers $t1"
      mode_case "$m" "$n the word names it" 0 "finished:" "$where; answers $t1; word_says 000000000009"
      mode_case "$m" "$n the word names it and has the earlier time" 0 "finished:" "$where; answers $t2; word_says 000000000009"
      mode_case "$m" "$n the word names another" 2 "$unread" "$where; answers $t1; word_says 000000000008"
      mode_case "$m" "$n a second one arrives after the word, with an earlier time" 2 "$unread" \
        "$where; answers $t1; word_says 000000000009; edit \"\$history\" '.entries += [.answer + {id: \"000000000008\", time: \"2026-01-02T11:00:00Z\", counted: false, governs: false, reason: \"waits_on_person\"}]'"
      mode_case "$m" "$n cited in its anchor" 0 "finished:" "$where; answers $t2; cites \"\$O\"; word_says"
      mode_case "$m" "$n cited in its starter's anchor" 0 "finished:" "$where; answers $t2; cites \"anchor-\$M\"; word_says"
      mode_case "$m" "$n cited in its starter's run" 0 "finished:" "$where; answers $t2; held_by_manager lead; cites lead; word_says"
      mode_case "$m" "$n cited by somebody else" 2 "$unread" "$where; answers $t2; cites \"anchor-\$C\"; word_says"
      mode_case "$m" "$n cited in a run of somebody else" 2 "$unread" "$where; answers $t2; log_of other; cites other; word_says"
      mode_case "$m" "$n another answer is cited" 2 "$unread" "$where; answers $t2; cites \"\$O\" 000000000008; word_says"
      mode_case "$m" "$n cited, and then a new one" 2 "$unread" "$where; answers $t1; cites \"\$O\"; answers $t2 person 000000000010; word_says"
      mode_case "$m" "$n a newer one took its place, and only that's cited" 2 "$unread" "$where; answers $t1 person 000000000008; answers $t2; cites \"\$O\"; word_says"
      mode_case "$m" "$n a newer one took its place, one is cited and the word names the other" 0 "finished:" \
        "$where; answers $t1 person 000000000008; answers $t2; cites \"\$O\"; word_says 000000000008"
      mode_case "$m" "$n an earlier one arrives after the word, and koto counts it" 2 "$unread" \
        "$where; answers $t1; word_says 000000000009; edit \"\$history\" '.entries += [.answer + {id: \"000000000008\", time: \"2026-01-02T11:00:00Z\", governs: false}]'"
      mode_case "$m" "$n not counted, and none is in effect" 2 "$open" \
        "$where; answers $t1; word_says 000000000009; edit \"\$history\" '.open = true | .answer = null | .entries[-1] += {counted: false, governs: false}'"
      mode_case "$m" "$n still open" 2 "$open" "$where; word_says"
      mode_case "$m" "$n withdrawn without an answer" 2 "kept: a question it asked was closed without an answer" "$where; withdrawn; word_says"
      # A closed request says nothing about the answer, nor where the run went on.
      mode_case "$m" "$n a closed request and no word" 2 "$unread" "request closed; $where; answers $t1"
      mode_case "$m" "$n a closed request, and cited" 2 "$unconfirmed" "request closed; $where; answers $t1; cites \"\$O\""
      # What can't be read, or isn't as expected: the same wherever it asked.
      [ "$where" = 'asks "$O"' ] || continue
      ok="$where; answers $t1; word_says 000000000009"
      for odd in 'del(.decider)' '.decider = "x"' '.decider = 3' '.decider = []' '.decider = {anchor: "x"}' '.decider.anchor = "x"' '.decider.anchor.value = 3' \
        '.decider.anchor.value = ["x"]' '.decider.harness = ["x"]' '.decider.harness.value = 3' '.decider.harness.value = {}' '.written_by = 3' '.written_by = ["x"]' \
        '.id = 200000000002' '.id = ""' 'del(.id)' '.session = "x"' 'del(.session)' '.session.id = 3' '.session.id = ""' '.kind = 3' '.kind = []' '.kind = null'; do
        mode_case "$m" "$n the question's record has $odd" 2 "$unsure" "$where; answers $t1; word_says 000000000009; edit \"\$asked\" '$odd'"
      done
      mode_case "$m" "$n koto fails" 2 "$unsure" "$ok; echo 1 >\"\$history.rc\""
      mode_case "$m" "$n koto prints nothing" 2 "$unsure" "$ok; : >\"\$history\""
      mode_case "$m" "$n koto prints half of it" 2 "$unsure" "$ok; head -c 200 \"\$history\" >\"\$fake/half\"; cat \"\$fake/half\" >\"\$history\""
      mode_case "$m" "$n koto's lock is beside the question" 0 "finished:" "$ok; : >\"\$asked.lock\"; : >\"\${asked%/*}/.lock\""
      mode_case "$m" "$n the question's file is cut off" 2 "$unsure" "$ok; head -c 230 \"\$asked\" >\"\$fake/half\"; cat \"\$fake/half\" >\"\$asked\""
      for odd in '.identity = "x/000000000002"' '.v = 2' '.open = null' 'del(.open)' '.entries = null' 'del(.addressees)' '.addressees = [{}]' \
        '.entries += [{entry: "unreadable", id: "000000000004"}]' '.entries += [3]' '.entries += [{}]' \
        '.entries[-1].time = null' '.entries[-1].decider = null' '.entries[-1].decider = {}' '.entries[-1].decider = "session"' '.entries[-1].decider = 3' '.entries[-1].decider = ["session"]' \
        '.entries[-1].decider.kind = 3' '.entries[-1].decider.kind = ["session"]' '.entries[-1].decider.kind = null' '.entries[-1].id = 200000000002' '.entries[-1].session = 3' \
        '.entries[-1].text = 3' '.entries[-1].option = []' '.entries[-1].meaning = {}' '.open = "false"' '.question = "x"' 'del(.question)' '.entries[-1].counted = null' '.entries[-1].governs = "yes"' \
        '.entries[-1].id = "../x"' '.entries[-1].session_id = null' '.answer = null' '.answer.id = "000000000008"' '.answer.session = "x"' \
        '.entries += [.entries[-1]]' '.entries += [{entry: "citing", session: "x", cites: null}]' '.entries += [{entry: "citing", session: 3, cites: []}]'; do
        mode_case "$m" "$n its history with $odd" 2 "$unsure" "$ok; edit \"\$history\" '$odd'"
      done
    done
    mode_case "$m" "one answer read and one not" 2 "$unread" "asks \"\$O\"; answers $t1; in_unit r5; asks r5; answers $t2 person 000000000010; word_says 000000000009"
    mode_case "$m" "a run whose question sits beside a decision that isn't one" 0 "finished:" "asks \"\$O\"; answers $t1; word_says 000000000009; jq '.id = \"000000000005\" | .kind = \"judgment\"' \"\$asked\" >\"\${asked%2}5\""
    # Its starter answered: that needs neither a look nor a word about it.
    mode_case "$m" "a question to its starter, answered" 0 "finished:" "asks \"\$O\" \"session:anchor-\$M\"; answers $t2 session; rm \"\$runs_away\""
    mode_case "$m" "a question to its starter, still open" 2 "$open" 'asks "$O" "session:anchor-$M"'
    mode_case "$m" "a question to its starter, passed up and answered by the owner" 2 "$unread" "asks \"\$O\" \"session:anchor-\$M\"; answers $t2; edit \"\$history\" '.addressees += [{kind: \"person\"}]'; word_says"
    mode_case "$m" "a question to the owner, answered by its starter" 2 "$unconfirmed" "asks \"\$O\"; answers $t2 session"
    mode_case "$m" "a question to its starter, answered by a person" 2 "$unread" "asks \"\$O\" \"session:anchor-\$M\"; answers $t2; word_says"
    mode_case "$m" "the same, cited, and nobody confirmed anything" 2 "$unconfirmed" "asks \"\$O\" \"session:anchor-\$M\"; answers $t2; cites \"\$O\""
    # Settled from what the owner had said before: that's an answer too.
    for to in person:owner "session:anchor-$M"; do
      n="a question to ${to%%:*}, settled from the owner's words:"
      mode_case "$m" "$n the word doesn't name it" 2 "$unread" "asks \"\$O\" $to; settles $t1; word_says"
      mode_case "$m" "$n the word names it" 2 "kept: a question it asked was closed without an answer" "asks \"\$O\" $to; settles $t1; word_says 000000000009"
      mode_case "$m" "$n cited" 2 "kept: a question it asked was closed without an answer" "asks \"\$O\" $to; settles $t1; cites \"\$O\"; word_says"
      mode_case "$m" "$n cited, and nobody confirmed anything" 2 "kept: a question it asked was closed without an answer" "asks \"\$O\" $to; settles $t1; cites \"\$O\""
    done
    for odd in '.words = 3' 'del(.id)' '.session = "../x"' '.session_id = null' '.time = "x"'; do
      mode_case "$m" "a question settled from the owner's words, with $odd" 2 "$unsure" "asks \"\$O\"; settles $t1; word_says 000000000009; edit \"\$history\" '.entries[-1] |= ($odd)'"
    done
    mode_case "$m" "a question that nobody needs answered any more" 2 "kept: a question it asked was closed without an answer" "asks \"\$O\"; closed moot \"anchor-\$M\"; word_says"
    for odd in '.text = 3' '.option = {}' '.meaning = ["x"]' '.id = "000000000009\n"' '.session_id = "id-m\n"'; do
      mode_case "$m" "an answer with $odd" 2 "$unsure" "asks \"\$O\"; answers $t1; word_says 000000000009; edit \"\$history\" '.entries[-1] |= ($odd) | .answer = .entries[-1]'"
    done
    mode_case "$m" "a kind of entry that isn't known" 2 "$unsure" "asks \"\$O\"; answers $t1; word_says 000000000009; edit \"\$history\" '.entries += [{entry: \"new\"}]'"
    # What its starter holds is looked at only if it asked something.
    mode_case "$m" "a run of its starter with an odd name" 2 "$unsure a koto run of the session that started it" \
      "asks \"\$O\"; answers $t1; word_says 000000000009; held_by_manager 'a b'"
    mode_case "$m" "a run of its starter with an odd name, and it asked nobody" 0 "finished:" "held_by_manager 'a b'"

    # The list of sessions that are never searched.
    never="~/.config/tsukumogami/sessions-never-searched"
    mode_case "$m" "it's never searched" 2 "kept: $never names it" 'echo "$W" >>"$nevers"'
    [ ! -s "$fake/args" ] || fail "asked koto: $(cat "$fake/args")"
    mode_case "$m" "it's never searched, and no file of its can be read" 2 "kept: $never names it" \
      'echo "$W" >>"$nevers"; rm -r "$home/.claude/projects" "$home/.claude/jobs" "$home/.koto/sessions"'
    mode_case "$m" "it's never searched, with a remark behind its id" 2 "kept: $never names it" 'printf "# one\n\n%s \t# why\n" "$W" >"$nevers"'
    mode_case "$m" "another one is never searched" 0 "finished:" 'printf "# %s\n%s\n" "$W" "$B" >"$nevers"'
    mode_case "$m" "another session of its instance is never searched" 2 "kept: $never names it" \
      'jq --arg i "$B" ".session_id = \$i" "$sess" >"$root/.niwa/sessions/$B.json"; ids="$W $B"; echo "$B" >"$nevers"'
    [ ! -s "$fake/args" ] || fail "asked koto: $(cat "$fake/args")"
    mode_case "$m" "its starter is never searched" 2 "$unsure $never names the session that started this one" 'echo "$M" >"$nevers"'
    [ ! -s "$fake/args" ] || fail "asked koto: $(cat "$fake/args")"
    mode_case "$m" "the one that koto names as its starter is never searched" 2 "$unsure $never names the session that started this one" \
      'echo "$C" >"$nevers"; edit "$fake/origin" ".origin.dispatcher = \$d" --arg d "anchor-$C"'
    mode_case "$m" "no list of sessions that are never searched" 2 "$unsure $never isn't a file" 'rm "$nevers"'
    mode_case "$m" "that list is a link" 2 "$unsure $never isn't a file" 'mv "$nevers" "$home/x"; ln -s "$home/x" "$nevers"'
    mode_case "$m" "that list is a folder" 2 "$unsure $never isn't a file" 'rm "$nevers"; mkdir "$nevers"'
    [ "$(id -u)" = 0 ] || mode_case "$m" "that list can't be read" 2 "$unsure $never isn't a file" 'chmod 000 "$nevers"'
    for odd in worker_one 11111111 "keep $W" "$W $B" "x$W" "${W}0" "${W%?}G" " $W" "--------------------------------$W"; do
      mode_case "$m" "that list has the line $odd" 2 "$unsure $never can't be used: line 2 " "printf '%s\n' '$B' '$odd' >\"\$nevers\""
    done
    mode_case "$m" "that list's last line has no end" 2 "$unsure $never can't be used: its last line" 'printf "%s\n%s" "$B" "$W" >"$nevers"'

    # The run in which it asked was removed.
    gone="kept: a koto run that asked the owner something isn't here any more"
    unknown="$unsure koto can't say whether a koto run that asked the owner something is gone"
    n="the run that asked is gone:"
    mode_case "$m" "$n the owner answered" 2 "$gone" 'removed r9'
    mode_case "$m" "$n the word names the answer" 2 "$gone" 'removed r9; word_says 000000000009'
    mode_case "$m" "$n another question was answered and read" 2 "$gone" "asks \"\$O\"; answers $t1; word_says 000000000009; removed r9"
    mode_case "$m" "$n its koto request is closed" 2 "$gone" 'removed r9; request closed'
    mode_case "$m" "$n the question was still open" 2 "$gone" "removed r8; removed r9; edit \"\$copies\" '.accepted[0] += {identity: \"id-x/000000000004\", open: true}'"
    mode_case "$m" "$n settled from the owner's words" 2 "$gone" "removed r9 person:owner session; edit \"\$aimed\" '.kind = \"settled-on-intent\"'"
    mode_case "$m" "$n it asked its starter, and a person answered" 2 "$gone" 'removed r9 "session:anchor-$M"'
    mode_case "$m" "$n it asked its starter, and that one answered" 0 "finished:" 'removed r9 "session:anchor-$M" session; echo 1 >"$copies.rc"'
    mode_case "$m" "$n another run has its name now" 2 "$gone" "asks r9 person:owner \"\$C\"; edit \"\$asked\" '.session.id = \"id-new\"'; removed r9"
    mode_case "$m" "$n it was another session's" 0 "finished:" "word_says; removed r9; edit \"\$copies\" '.accepted = []'"
    # Do the transcripts name the run?
    lost='removed r9; edit "$copies" ".accepted = []"'
    knew="kept: its transcripts name a koto run that isn't here any more and in which the owner was asked something"
    blind="$unsure the session's transcripts can't be searched for a koto run that asked the owner something"
    mode_case "$m" "$n its transcript names it" 2 "$knew" "$lost; says 'koto init r9'"
    mode_case "$m" "$n its transcript has the run's id" 2 "$knew" "$lost; says id-r9"
    mode_case "$m" "$n its transcript has a longer name with it" 2 "$knew" "$lost; says 'the run far9-r9.x'"
    mode_case "$m" "$n the word names the answer, and its transcript the run" 2 "$knew" "$lost; says r9; word_says 000000000009"
    mode_case "$m" "$n its koto request is closed, and its transcript names the run" 2 "$knew" "$lost; says r9; request closed"
    mode_case "$m" "$n its transcript in another folder names it" 2 "$knew" \
      "$lost; mkdir \"\$home/.claude/projects/q\"; echo r9 >\"\$home/.claude/projects/q/\$W.jsonl\"; touch -t 202001010000 \"\$home/.claude/projects/q/\$W.jsonl\""
    mode_case "$m" "$n a helper's transcript names it" 2 "$knew" "$lost; helper; echo r9 >>\"\$helper\""
    mode_case "$m" "$n a tool's saved output names it" 2 "$knew" "$lost; mkdir -p \"\${script%.jsonl}/tool-results\"; echo r9 >\"\${script%.jsonl}/tool-results/a.txt\""
    mode_case "$m" "$n one of two runs is named" 2 "$knew" "removed r8; $lost; says r8"
    mode_case "$m" "$n a helper of its names nothing of it" 0 "finished:" "$lost; word_says; helper"
    mode_case "$m" "$n another session's transcript names it" 0 "finished:" "$lost; word_says; echo r9 >\"\$home/.claude/projects/p/\$B.jsonl\""
    mode_case "$m" "$n the folder of its helpers is a link" 2 "$blind" "$lost; mkdir \"\$home/x\"; ln -s \"\$home/x\" \"\${script%.jsonl}\""
    mode_case "$m" "$n the folder of its helpers is a file" 2 "$blind" "$lost; echo x >\"\${script%.jsonl}\""
    mode_case "$m" "$n a link among its helpers' files" 2 "$blind" "$lost; helper; ln -s \"\$home/x\" \"\${helper%/*}/b.jsonl\""
    if [ "$(id -u)" != 0 ]; then
      mode_case "$m" "$n the folder of its helpers can't be listed" 2 "$blind" "$lost; helper; chmod 000 \"\${helper%/*}\""
      mode_case "$m" "$n a helper's transcript can't be read" 2 "$blind" "$lost; helper; chmod 000 \"\$helper\""
    fi
    outside="not finished: nobody confirmed that no koto run it made outside its own folders has an open question to the owner or an unread answer"
    mode_case "$m" "$n nobody knows whose it was, and nobody confirmed anything" 2 "$outside" "$lost"
    mode_case "$m" "$n nobody knows whose it was, and only the other thing is confirmed" 2 "$outside" "$lost; word_says; edit \"\$fake/word\" 'del(.decisions[0].decision.evidence[-2])'"
    mode_case "$m" "it asked, and nobody confirmed that nothing outside is unread" 2 "$outside" \
      "asks \"\$O\"; answers $t1; word_says 000000000009; edit \"\$fake/word\" 'del(.decisions[0].decision.evidence[-2])'"
    # The manager's word covers what the owner had answered by then.
    since="$outside, not since the owner's last answer; finished.sh asks"
    ok="$lost; word_says"
    mode_case "$m" "$n nobody knows whose it was, and it was answered before the word" 0 "finished:" "$ok; edit \"\$aimed\" '.time = \"2026-01-02T11:59:59.9Z\"'"
    mode_case "$m" "$n nobody knows whose it was, and it was answered after the word" 2 "$since" "$ok; edit \"\$aimed\" '.time = \"$t2\"'"
    mode_case "$m" "$n nobody knows whose it was, and it was answered in the same second" 2 "$since" "$ok; edit \"\$aimed\" '.time = \"2026-01-02T12:00:00.0Z\"'"
    mode_case "$m" "$n nobody knows whose the two are, and one was answered after the word" 2 "$since" "removed r8; edit \"\$aimed\" '.time = \"$t2\"'; $ok"
    mode_case "$m" "$n the same, and it asked something that was read" 2 "$since" "asks \"\$O\"; answers $t1; $lost; word_says 000000000009; edit \"\$aimed\" '.time = \"$t2\"'"
    mode_case "$m" "$n nobody knows whose it was, and a newer word covers it" 0 "finished:" \
      "$ok; edit \"\$aimed\" '.time = \"$t2\"'; edit \"\$fake/word\" '.decisions += [.decisions[0] | .id = \"d2\" | .decision.time = \"2026-01-02T13:30:00Z\" | .decision.evidence[-3].value = \"as-of:2026-01-02T13:20:00Z\"]'"
    mode_case "$m" "$n nobody knows whose it was, and a newer word covers only earlier ones" 2 "$since" \
      "$ok; edit \"\$aimed\" '.time = \"$t2\"'; edit \"\$fake/word\" '.decisions += [.decisions[0] | .id = \"d2\" | .decision.time = \"2026-01-02T13:30:00Z\"]'"
    # That's what the owner had answered when finished.sh first looked, not when the word came.
    for at in "0 finished: 11:00:00.5" "2 $since 11:45:00" "2 $since 11:45:00.5" "2 $since 11:59:59.9" "2 $since 13:00:00"; do
      mode_case "$m" "$n nobody knows whose it was, and the look was at 11:45, the answer at ${at##* }" "${at%% *}" "$(at=${at% *}; echo "${at#* }")" \
        "$ok; as_of 2026-01-02T11:45:00Z; edit \"\$aimed\" '.time = \"2026-01-02T${at##* }Z\"'"
    done
    mode_case "$m" "$n nobody knows whose it was, and the word has no time of a look" 2 "$outside" "$ok; edit \"\$fake/word\" 'del(.decisions[0].decision.evidence[-3])'"
    mode_case "$m" "it asked, and the word has no time of a look" 2 "$outside" \
      "asks \"\$O\"; answers $t1; word_says 000000000009; edit \"\$fake/word\" 'del(.decisions[0].decision.evidence[-3])'"
    for at in "" yesterday 2026-01-02 "2026-01-02 11:45:00Z" 2026-01-02T12:00:01Z 2999-01-01T00:00:00Z; do
      mode_case "$m" "$n nobody knows whose it was, and the time of the look is '$at'" 2 "$unsure" "$ok; as_of '$at'"
    done
    mode_case "$m" "$n nobody knows whose it was, and the word has two times of a look" 2 "$unsure" "$ok; edit \"\$fake/word\" '.decisions[0].decision.evidence |= [.[0], .[0]] + .'"
    for odd in 'del(.time)' '.time = null' '.time = 3' '.time = "x"' '.time = "2026-01-02T11:00:00"' '.time = "2026-01-02 11:00:00Z"' '.time = "2026-01-02T11:00:00Z\n"'; do
      mode_case "$m" "$n nobody knows whose it was, and its answer has $odd" 2 "$unsure koto can't say when the owner answered" "$ok; edit \"\$aimed\" '$odd'"
    done
    mode_case "$m" "$n koto is asked for the copies of its starter's child" 2 "$gone" 'removed r9'
    grep -qx "decisions copies --in anchor-$M --child anchor-$W --json" "$fake/args" || fail "asked: $(cat "$fake/args")"
    # Any warning beside koto's list of runs keeps the session.
    warns="echo \"warning: the header of session r5 can't be read, so it isn't listed\""
    mode_case "$m" "koto can't read a run in its list" 2 "$unsure koto can't list the runs of this session" "asks \"\$O\"; answers $t1; word_says 000000000009; $warns >\"\$fake/runs.err\""
    mode_case "$m" "koto can't read a run in its list, and it asked nobody" 2 "$unsure koto can't list the runs of this session" "$warns >\"\$fake/runs.err\""
    mode_case "$m" "koto can't read a run in the list of its starter's" 2 "$unsure koto can't list the runs of the session that started it" \
      "in_starters_unit near; asks \"\$O\"; answers $t1; word_says 000000000009; $warns >\"\$fake/runs.in-boss.err\""
    mode_case "$m" "$n the copy is of a decision" 0 "finished:" "word_says; removed r9; edit \"\$copies\" '.accepted[0].record.kind = \"judgment\"'"
    mode_case "$m" "$n the copy is of a question that's still here" 0 "finished:" "word_says; removed r9; edit \"\$copies\" '.accepted[0].source = \"original\"'"
    mode_case "$m" "every question that was answered is here: no copies are asked for" 0 "finished:" "in_unit r5; asks r5; answers $t1; word_says 000000000009; removed r5; echo 1 >\"\$copies.rc\""
    mode_case "$m" "$n koto fails" 2 "$unknown" 'removed r9; echo 1 >"$copies.rc"'
    mode_case "$m" "$n koto prints nothing" 2 "$unknown" 'removed r9; : >"$copies"'
    mode_case "$m" "$n koto prints half of it" 2 "$unknown" 'removed r9; head -c 60 "$copies" >"$fake/half"; cat "$fake/half" >"$copies"'
    for odd in '.v = 2' '.session = "x"' 'del(.missing)' '.accepted = null' '.accepted += [3]' '.accepted[0].source = "x"' 'del(.accepted[0].identity)' 'del(.accepted[0].record)' \
      'del(.accepted[0].record.subject)' '.accepted[0].record.subject.recipient = 3' '.conflicting = [{}]' '.unlinked = [{}]' '.unread = [{}]' '.unreadable = [{}]' '.invalid = [{}]' '.missing = [{}]'; do
      mode_case "$m" "$n koto's copies have $odd" 2 "$unknown" "removed r9; edit \"\$copies\" '$odd'"
    done
    for odd in 'del(.kind)' '.kind = 3' '.kind = []' '.kind = null' 'del(.decider)' '.decider = "session"' '.decider = "person"' '.decider = 3' '.decider = []' \
      '.decider = ["session"]' '.decider = {}' '.decider = null' '.decider.kind = 3' '.decider.kind = []' '.decider.kind = {}' '.decider.kind = null' \
      'del(.subject)' '.subject = "x"' '.subject = 3' '.subject = []' '.subject = {}' '.subject.id = "x"' '.subject.id = 200000000002' '.subject.id = [2]' '.subject.id = ""' \
      'del(.subject.id)' '.subject.session = "../x"' '.subject.session = 3' '.subject.session = ["r9"]' '.subject.session = ""' 'del(.subject.session)' '3' '"x"' '[]' 'null'; do
      mode_case "$m" "$n the answer's record has $odd" 2 "$unknown" "removed r9; edit \"\$aimed\" '$odd'"
    done
    mode_case "$m" "$n the answer's record is cut off" 2 "$unknown" 'removed r9; head -c 60 "$aimed" >"$fake/half"; cat "$fake/half" >"$aimed"'
    mode_case "$m" "$n the answer's record is empty" 2 "$unknown" 'removed r9; : >"$aimed"'
    # An empty file beside one that holds two records: as many records as files.
    two='{ cat "$f"; cat "$f"; } >"$work/two"; cat "$work/two" >"$f"'
    mode_case "$m" "$n the answer's record is empty, and another file has two" 2 "$unknown" "removed r9; : >\"\$aimed\"; removed r8; f=\$aimed; $two"
    mode_case "$m" "a question's file is empty, and another has two" 2 "$unsure its question records" \
      "asks \"\$O\"; answers $t1; word_says 000000000009; f=\$asked; $two; in_unit r5; asks r5; : >\"\$asked\""
    mode_case "$m" "a run's note on its copy is empty, and another has two" 2 "$unsure can't read " \
      "word_says; copy a q1; : >\"\$from\"; copy b q2; f=\$from; $two"
    # The word itself.
    for odd in '.kind = 3' '.kind = null' '.outcome = 3' '.outcome = ["settled"]' 'del(.outcome)' '.subject = "x"' '.subject = null' '.subject.what = 3' '.subject.what = ["x"]' '.time = 3'; do
      mode_case "$m" "a later word to keep it has $odd" 2 "$unsure koto can't read what the session that started this one recorded" \
        "edit \"\$fake/word\" '.decisions += [.decisions[0] | .id = \"d2\" | .decision.time = \"2026-01-02T12:30:00Z\" | .decision.subject.what = \"keep:$W\" | .decision |= ($odd)]'"
    done
    mode_case "$m" "$n koto's lock is beside the answer" 2 "$gone" 'removed r9; : >"$aimed.lock"; : >"${aimed%/*}/.lock"'
    # A damaged record that's aimed at a question keeps the session, in whichever folder it is.
    for story in 'aimed_in "anchor-$W"' 'aimed_in "anchor-$B"' 'aimed_in somebody' \
      'asks "$O"; answers 2026-01-02T11:00:00Z; word_says 000000000009; aimed_in "anchor-$B"' passed_up 'passed_up; edit "$history" ".open = true | .answer = null | .standing = \"open\" | .entries |= map(select(.entry != \"answer\"))"'; do
      case $story in
      *open*) mode_case "$m" "$story: whole" 2 "" "$story" ;;
      *) mode_case "$m" "$story: whole" 0 "finished:" "word_says 000000000009; $story" ;;
      esac
      while IFS= read -r how <&3; do
        why=$unknown
        # The look for the runs that may hold a question comes first, and goes there too.
        [ "$how" != "is below a folder that can't be read" ] || why="$unsure koto's runs can't all be searched for its questions"
        mode_case "$m" "$story: that record $how" 2 "$why" "word_says 000000000009; $story; spoiled \"\$how\""
      done 3<<EOT
$all_spoiled
EOT
    done
    # A session that it started asked: that one's answer isn't this one's.
    mode_case "$m" "an answer to a session below it" 0 "finished:" "asks \"anchor-\$C\" person:owner \"\$C\"; answers $t2"

    # The question's text has this one's id.
    mode_case "$m" "another session's question that names this one" 0 "finished:" "asks \"anchor-\$C\" person:owner \"\$C\"; answers $t2; edit \"\$asked\" '.subject.text = \$w' --arg w \"about \$W\""
    mode_case "$m" "an answer cited in the session's own run" 0 "finished:" "asks \"\$O\"; answers $t2; in_unit r5; cites r5; word_says"
    mode_case "$m" "an answer cited in another session's anchor that's in its instance" 2 "$unread" "asks \"\$O\"; answers $t2; cites anchor-x; word_says"
    mode_case "$m" "an answer cited in a run in its starter's instance, which that one doesn't hold" 2 "$unread" "asks \"\$O\"; answers $t2; in_starters_unit near; cites near; word_says"

    # What koto says it couldn't read.
    ok="asks \"\$O\"; answers $t1; word_says 000000000009"
    mode_case "$m" "koto names nothing unread" 0 "finished:" "$ok; edit \"\$history\" '.unread = []'"
    [ "$m" = over ] || [ "$m" = last ] && said_ok="0:finished:" || said_ok="2:$unsure"
    mode_case "$m" "a record in some run was cut off" 2 "$unsure its question records" \
      'mkdir -p "$home/.koto/sessions/other/ctx/koto/decisions"; printf "{\"v\":1,\"kind\":\"esc" >"$home/.koto/sessions/other/ctx/koto/decisions/000000000004"'
    asked_not='{machine: "machine not known", part: "records aimed at questions of 0a0a", reason: "the store is local here, so the bucket, which may hold more of them, wasn\u0027t asked"}'
    mode_case "$m" "koto says that the shared store wasn't asked" "${said_ok%%:*}" "${said_ok#*:}" "$ok; edit \"\$history\" '.unread = [$asked_not]'"
    mode_case "$m" "koto says that and something else" 2 "$unsure" "$ok; edit \"\$history\" '.unread = [$asked_not, {machine: \"m\", part: \"p\", reason: \"r\"}]'"
    mode_case "$m" "koto's index of answers has no mark" 2 "$unsure koto's index of answers" \
      "$ok; edit \"\$history\" '.unread = [{machine: \"m\", part: \"completion mark of the index of aimed records\", reason: \"r\"}]'"
    for odd in null '{}' '"x"' '[3]' '[{}]' '[{machine: "m", part: "p"}]' '[{machine: "m", part: "p", reason: "r", more: 1}]' '[{machine: "m", part: "p", reason: 3}]'; do
      mode_case "$m" "koto's unread is $odd" 2 "$unsure" "$ok; edit \"\$history\" '.unread = $odd'"
    done

    # The manager's confirmation. A session that never asked the owner needs none.
    mode_case "$m" "no confirmation, though the answer is cited" 2 "$unconfirmed" "asks \"\$O\"; answers $t1; cites \"\$O\""
    mode_case "$m" "no confirmation, though the word names the answer" 2 "$unconfirmed" "$ok; edit \"\$fake/word\" 'del(.decisions[0].decision.evidence[-1])'"
    mode_case "$m" "a newer word without the confirmation" 2 "$unread" \
      "$ok; edit \"\$fake/word\" '.decisions += [.decisions[0] | .id = \"d2\" | .decision.time = \"2026-01-02T12:30:00Z\" | del(.decision.evidence)]'"
    mode_case "$m" "a newer word with it" 0 "finished:" \
      "$ok; edit \"\$fake/word\" '.decisions += [.decisions[0] | .id = \"d2\" | .decision.time = \"2026-01-02T12:30:00Z\"] | del(.decisions[0].decision.evidence)'"
    for odd in '3' '[3]' '[{kind: "pointer", value: 3}]' '[{kind: "pointer", value: "read:x"}]' '[{kind: "pointer", value: "read:a/00000000000g"}]'; do
      mode_case "$m" "the word's evidence is $odd" 2 "$unsure" "$ok; edit \"\$fake/word\" '.decisions[0].decision.evidence = $odd'"
    done

    # The list of runs that continued on another machine.
    list="$unsure ~/.config/tsukumogami/runs-continued-elsewhere"
    # Its own run and one that its starter holds, one in its starter's instance, and one
    # outside both in which it asked something.
    ready="in_unit r5; held_by_manager lead; in_starters_unit near; asks far; answers $t1; $ok"
    mode_case "$m" "no list of runs" 2 "$list" "$ok; rm \"\$runs_away\""
    mode_case "$m" "the list is a link" 2 "$list" "$ok; mv \"\$runs_away\" \"\$home/x\"; ln -s \"\$home/x\" \"\$runs_away\""
    mode_case "$m" "the list is a folder" 2 "$list" "$ok; rm \"\$runs_away\"; mkdir \"\$runs_away\""
    [ "$(id -u)" = 0 ] || mode_case "$m" "the list can't be read" 2 "$list" "$ok; chmod 000 \"\$runs_away\""
    for odd in 'a b' ' lead' '../x' 'lead\r' '.x' '-x y'; do
      mode_case "$m" "the list has the line $odd" 2 "$list" "$ok; printf 'other\n$odd\n' >\"\$runs_away\""
    done
    mode_case "$m" "the list's last line has no end" 2 "$list" "$ok; printf 'other\nlea' >\"\$runs_away\""
    mode_case "$m" "the list has other names, a remark and an empty line" 0 "finished:" "$ok; printf '# %s\n\nother\n' \"\$O\" >\"\$runs_away\""
    for who in "$O" "anchor-$M" r5 lead near far; do
      mode_case "$m" "the list names $who" 2 "$away" "$ready; echo $who >\"\$runs_away\""
    done
    mode_case "$m" "the list names it, and it asked nobody" 0 "finished:" "echo $O >\"\$home/.config/tsukumogami/runs-continued-elsewhere\""

    # What the logs say.
    for who in "$O" "anchor-$M" r5 lead near far; do
      n="the log of $who"
      mode_case "$m" "$n names another machine" 2 "$away" "$ready; log_of $who '(.payload.machine | strings) = \"there\"'"
      mode_case "$m" "$n names none" 2 "$unsure" "$ready; log_of $who 'del(.payload.machine)'"
      mode_case "$m" "$n has no beginning" 2 "$unsure" "$ready; log_of $who 'select(.seq != 1)'"
      mode_case "$m" "$n isn't there" 2 "$unsure" "$ready; rm \"\$home/.koto/sessions/$who/koto-$who.state.jsonl\""
      mode_case "$m" "$n has a line that can't be read" 2 "$unsure" "$ready; echo '{\"type\":' >>\"\$home/.koto/sessions/$who/koto-$who.state.jsonl\""
      mode_case "$m" "$n has a line that's no event" 2 "$unsure" "$ready; echo 3 >>\"\$home/.koto/sessions/$who/koto-$who.state.jsonl\""
      mode_case "$m" "$n shows a program started elsewhere" 2 "$away" "$ready; echo '{\"type\":\"background_started\",\"payload\":{\"machine\":\"there\"}}' >>\"\$home/.koto/sessions/$who/koto-$who.state.jsonl\""
      mode_case "$m" "$n shows a program started here" 0 "finished:" "$ready; echo '{\"type\":\"background_started\",\"payload\":{\"machine\":\"here\"}}' >>\"\$home/.koto/sessions/$who/koto-$who.state.jsonl\""
      mode_case "$m" "$n shows that another host took it over" 2 "$away" "$ready; echo '{\"type\":\"session_superseded\",\"payload\":{\"actor\":{\"host\":\"there.example\"}}}' >>\"\$home/.koto/sessions/$who/koto-$who.state.jsonl\""
      mode_case "$m" "$n shows that this host took it over" 0 "finished:" "$ready; echo '{\"type\":\"session_superseded\",\"payload\":{\"actor\":{\"host\":\"$(uname -n)\"}}}' >>\"\$home/.koto/sessions/$who/koto-$who.state.jsonl\""
      mode_case "$m" "$n shows that somebody took it over" 2 "$unsure" "$ready; echo '{\"type\":\"session_superseded\",\"payload\":{}}' >>\"\$home/.koto/sessions/$who/koto-$who.state.jsonl\""
      beside="for r in \"\$O\" \"anchor-\$M\" r5; do echo '{\"machine_id\":\"aa\"}' >\"\$home/.koto/sessions/\$r/version.json\"; done"
      mode_case "$m" "$n: the ids beside the logs agree, and one has none" 0 "finished:" "$ready; $beside"
      mode_case "$m" "$n: another id is beside it" 2 "$away" "$ready; $beside; echo '{\"machine_id\":\"bb\"}' >\"\$home/.koto/sessions/$who/version.json\""
      mode_case "$m" "$n: the file beside it names no id" 2 "$unsure" "$ready; $beside; echo '{}' >\"\$home/.koto/sessions/$who/version.json\""
      mode_case "$m" "$n: the file beside it can't be read" 2 "$unsure" "$ready; $beside; echo '{' >\"\$home/.koto/sessions/$who/version.json\""
    done
    mode_case "$m" "its starter's run was brought here" 2 "$away" "held_by_manager lead; $ok; echo '{\"type\":\"session_imported\",\"payload\":{}}' >>\"\$home/.koto/sessions/lead/koto-lead.state.jsonl\""
    mode_case "$m" "another session's run was continued elsewhere" 0 "finished:" "$ok; log_of other '(.payload.machine | strings) = \"there\"'"
    mode_case "$m" "the logs name another machine, and it asked nobody" 0 "finished:" 'log_of "$O" "(.payload.machine | strings) = \"there\""'
    # This machine's name.
    mode_case "$m" "koto has another name for this machine" 2 "$away" "$ok; echo there >\"\$fake/machine\""
    mode_case "$m" "the settings give this machine another name" 2 "$away" "$ok; machine_name=there"
    mode_case "$m" "the settings give it the name in the logs, and koto another" 0 "finished:" "$ok; machine_name=here; echo there >\"\$fake/machine\""
    mode_case "$m" "koto can't say this machine's name" 2 "$unsure" "$ok; echo 2 >\"\$fake/machine.rc\""
    short=$(uname -n)
    short=$(printf %s "${short%%.*}" | tr -c 'A-Za-z0-9._-' - | cut -c 1-64)
    as_host="for r in \"\$O\" \"anchor-\$M\" anchor-x; do log_of \"\$r\" '(.payload.machine | strings) = \"$short\"'; done"
    mode_case "$m" "koto has no name for it, so it's the host's" 0 "finished:" "$ok; : >\"\$fake/machine\"; echo 1 >\"\$fake/machine.rc\"; $as_host"
    mode_case "$m" "the logs have the host's name, and koto another" 2 "$away" "$ok; $as_host"
  done
  over "koto hangs at an answer's history" 2 "$unsure reading the records took longer" "delivered; asks \"\$O\"; answers $t1; word_says 000000000009; : >\"\$history.hang\""
  over "koto hangs at the copies of a run's questions" 2 "$unknown: that took longer" 'delivered; removed r9; : >"$copies.hang"'
  over "the search of its transcripts hangs" 2 "$blind: that took longer" "delivered; $lost; says r9; "'its grep "case \$* in *-rlF*) exec /bin/sleep 30 ;; esac; exec \$real \"\$@\""'
  # Before a removal it says that the time ran out, and the first look keeps its words.
  # A session that something was found for keeps its reason in all of them.
  for m in over late last; do
    case $m in over) cut_off=$unsure ;; *) cut_off=$no_time ;; esac
    mode_case "$m" "the time runs out at who called it finished" 2 "$cut_off reading the records took longer than" 'delivered; : >"$fake/word.hang"'
    mode_case "$m" "the time runs out at whether a run is gone" 2 "$cut_off ${unknown#"$unsure "}: that took longer than" 'delivered; removed r9; : >"$copies.hang"'
    mode_case "$m" "nobody called it finished" 2 "$not nobody has recorded its work as finished" 'edit "$fake/word" ".decisions = []"; cp "$fake/word" "$fake/word.local"'
    mode_case "$m" "koto fails, but in time" 2 "$unsure" 'echo 1 >"$fake/word.rc"'
  done
  # Nothing that belongs to a session that's never searched is printed, also when
  # it can't be read or only half of it.
  mark="made-up-secret"
  # holding: each file in this case that has the mark in it or in its name.
  holding() { { grep -rlF "$mark" "$work/case"; find "$work/case" -name "*$mark*"; } 2>/dev/null | grep -v "^$fake/" | sort -u; }
  hidden() {
    start
    echo "$B" >"$nevers"
    prepare "$2"
    holding >"$work/before"
    for s in "over.sh over" "over.sh late" "over.sh last" "over.sh runs" "over.sh full" "over.sh automatic" "over.sh unread" "finished.sh worker_one" \
      "finished.sh --as-of 2026-01-02T11:45:00Z --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine worker_one" "finished.sh --undo worker_one" finished-list.sh; do
      name="another one is never searched: $s, $1"
      # shellcheck disable=SC2086
      run $s
      counted
      ! grep -q "$mark" "$work/err" || fail "printed to standard error: $(head -c 300 "$work/err")"
      case $said in *"$mark"*) fail "printed: $said" ;; esac
      holding | cmp -s - "$work/before" || fail "wrote it down: $(holding | diff "$work/before" -)"
      [ -z "$(find "$work/case" -maxdepth 1 \( -name 'niwa-over.*' -o -name 'finished*' \))" ] || fail "left its temporary files behind"
    done
  }
  theirs="mkdir -p \"\$home/.koto/sessions/anchor-\$B/ctx/koto/decisions\""
  hidden "a record of its is cut off" "$theirs; printf '{\"v\":1,\"kind\":\"$mark' >\"\$home/.koto/sessions/anchor-\$B/ctx/koto/decisions/000000000004\""
  hidden "its log can't be read" "$theirs; echo '{\"type\":\"$mark' >\"\$home/.koto/sessions/anchor-\$B/koto-anchor-\$B.state.jsonl\""
  hidden "an answer that it holds is cut off" "removed r9; mkdir -p \"\$home/.koto/sessions/anchor-\$B/ctx/koto/aimed/id-r9\"; printf '{\"v\":1,\"kind\":\"$mark' >\"\$home/.koto/sessions/anchor-\$B/ctx/koto/aimed/id-r9/000000000007\""
  hidden "its transcript" "removed r9; edit \"\$copies\" '.accepted = []'; echo '$mark r9' >\"\$home/.claude/projects/p/\$B.jsonl\""
  hidden "the answer is in its records" "asks \"\$O\"; answers $t1 person 000000000009 anchor-\$B; edit \"\$history\" '.entries[-1].text = \"$mark\"'"
  hidden "the question is in a run that it holds" "asks far; answers $t1; edit \"\$history\" '.question.text = \"$mark\"'; held far \$B"
  hidden "the question is in its own records" "asks \"anchor-\$B\"; answers $t1; edit \"\$history\" '.question.text = \"$mark\"'"
  hidden "koto fails at the history" "asks \"\$O\"; answers $t1; echo '$mark' >\"\$history.err\"; echo 1 >\"\$history.rc\""
  hidden "koto stops in the middle of the history" "asks \"\$O\"; printf '{\"v\": 1, \"text\": \"$mark' >\"\$history\""
  hidden "koto names a part of the history that it can't read" "asks \"\$O\"; answers $t1; edit \"\$history\" '.unread = [{machine: \"m\", part: \"p\", reason: \"$mark\"}]'"
  hidden "koto fails at the copies" "removed r9; echo '$mark' >\"\$copies\"; echo '$mark' >\"\$copies.err\"; echo 1 >\"\$copies.rc\""
  hidden "koto can't decide whether a run is open" "echo \"can't decide: $mark\" >\"\$fake/needed\"; echo 2 >\"\$fake/needed.rc\""
  hidden "koto can't read a record of the starter's" "edit \"\$fake/word\" '.decisions += [{id: \"d9\", status: \"unreadable\", reason: \"$mark\", detail: \"$mark\"}]'"
  for f in machine session part record id; do
    hidden "koto can't read a record, and names its $f" "edit \"\$fake/questions\" '.unread = [{machine: \"m\", part: \"p\", reason: \"r\"} + {$f: \"x/$mark\"}]'"
    hidden "koto can't read a record of the starter's, and names its $f" "edit \"\$fake/word\" '.decisions += [{status: \"unreadable\", $f: \"$mark\"}]'"
    hidden "koto can't read a part of the history, and names its $f" "asks \"\$O\"; answers $t1; edit \"\$history\" '.unread = [{machine: \"m\", part: \"p\", reason: \"r\"} + {$f: \"$mark\"}]'"
  done
  hidden "koto can't read something, and says what in a word" "edit \"\$fake/questions\" '.unread = [\"$mark\", 7]'"
  hidden "a run of its was continued on another machine" "asks \"\$O\"; answers $t1; echo $mark >\"\$home/.config/tsukumogami/runs-continued-elsewhere\""
  hidden "koto has a record without a form" "edit \"\$fake/word\" '.decisions += [\"$mark\"]'"
  hidden "koto can't read an open question" "edit \"\$fake/questions\" '.unreadable = [{session: \"s\", id: \"1\", reason: \"$mark\"}] | .undecidable = .unreadable'"
  for f in origin word questions runs; do
    hidden "koto fails: $f" "echo '$mark' >\"\$fake/$f\"; echo '$mark' >\"\$fake/$f.err\"; echo 1 >\"\$fake/$f.rc\""
    hidden "koto warns: $f" "echo '$mark' >\"\$fake/$f.err\""
  done
  hidden "it's the one that's looked at" "echo \"\$W\" >\"\$nevers\"; asks \"\$O\"; answers $t1; edit \"\$history\" '.entries[-1].text = \"$mark\"'; says '$mark'; auto; runlog r1 ci_monitor \"done\" '{\"reason\": \"$mark\"}'"
  # Its koto runs' names, and the names of files and folders in them.
  whose="so this session stays; tell this machine's director"
  hidden "the answer is in a run of its starter's that it holds too" "held_by_manager lead; asks \"\$O\"; answers $t1 person 000000000009 lead; edit \"\$history\" '.entries[-1].text = \"$mark\"'; held lead \$B"
  others="held $mark \$B; log_of $mark"
  gone_log="rm \"\$home/.koto/sessions/$mark/koto-$mark.state.jsonl\""
  hidden "a run's name" "$others; asks $mark; answers $t1"
  hidden "a run's name, and it's gone" "removed $mark"
  hidden "a run's name, and nobody knows whose it was" "removed $mark; edit \"\$copies\" '.accepted = []'; says 'koto init $mark'"
  hidden "a run's name, and the note on its copy is cut off" "$others; copy $mark q1; printf '{' >\"\$from\""
  hidden "a run's name, and the log of a copy is gone" "$others; copy $mark q1; rm \"\$copylog\""
  hidden "a run's name, and the log of a copy names no folder" "$others; copy $mark q1 elsewhere"
  hidden "a file's name" "copy x1 q1; mv \"\$from\" \"\$work/case/$mark\"; ln -s \"\$work/case/$mark\" \"\$from\"; printf '{' >\"\$work/case/$mark\""
  hidden "a run that it holds too" "$others; held $mark \"\$W\""
  hidden "a run that it holds too, without a log" "$others; held $mark \"\$W\"; $gone_log; asks \"\$O\"; answers $t1; word_says 000000000009"
  hidden "a run in the instance that it holds too, without a log" "$others; in_unit $mark; $gone_log; asks \"\$O\"; answers $t1; word_says 000000000009"
  hidden "a run of its starter's that it holds too, without a log" "$others; held_by_manager $mark; $gone_log; asks \"\$O\"; answers $t1; word_says 000000000009"
  hidden "a run of its starter's, without a log" "held_by_manager $mark; $gone_log; asks \"\$O\"; answers $t1; word_says 000000000009"
  if [ "$(id -u)" != 0 ]; then
    hidden "a run's name, and its folder can't be opened" "$others; chmod 000 \"\$home/.koto/sessions/$mark\""
    hidden "a folder's name, and it can't be opened" "$others; mkdir -p \"\$home/.koto/sessions/$mark/$mark\"; chmod 000 \"\$home/.koto/sessions/$mark/$mark\""
    hidden "a run's name, and the note on its copy can't be opened" "$others; copy $mark q1; chmod 000 \"\$from\""
    hidden "the folder that a copy came from can't be opened" "$others; mkdir -p \"\$work/case/$mark/x\"; copy $mark q1 \"\$work/case/$mark/x\"; chmod 000 \"\$work/case/$mark\""
    hidden "a question's file can't be opened" "$others; asks $mark; chmod 000 \"\$asked\""
  fi
  one='echo "$B" >"$nevers"; '
  for m in over late last full; do
    # They still say what couldn't be read, how much of it, and whom to tell.
    mode_case "$m" "one is never searched, and two notes on copies are cut off" 2 "$unsure can't read koto's notes on which run another one is a copy of (2), $whose" \
      "$one copy a q1; printf '{' >\"\$from\"; copy b q2; printf '{' >\"\$from\"; copy c q3"
    mode_case "$m" "one is never searched, and two logs of copies are gone" 2 "$unsure can't read koto's logs of imported runs, or the folders that they name (2), $whose" \
      "$one copy a q1; rm \"\$copylog\"; copy b q2; rm \"\$copylog\"; copy c q3"
    mode_case "$m" "one is never searched, and a run that both hold is outside its instance" 2 \
      "$unsure it holds a koto run outside its instance, and that isn't looked into; tell this machine's director" "$one held r9 $W; held r9 $B"
    mode_case "$m" "one is never searched, and a run of its own is outside its instance" 2 "$unsure it holds the koto run r9 outside its instance" "$one held r9 $W"
    mode_case "$m" "one is never searched, and the log of a run in its instance that both hold is gone" 2 "$unsure the log of this session's koto run can't be read" \
      "$one in_unit r5; held r5 $B; rm \"\$home/.koto/sessions/r5/koto-r5.state.jsonl\""
    mode_case "$m" "one is never searched, and holds a run in its instance that hasn't ended" 2 "$not its koto run hasn't ended" \
      "$one auto; held r1 $B; edit \"\$fake/runs\" '.sessions[1].status = \"running\"'"
    asked_one="$one asks \"\$O\"; answers $t1; word_says 000000000009"
    mode_case "$m" "one is never searched, and the log of a run of its own is gone" 2 "$unsure the log of this session's koto run r5 can't be read" \
      "$asked_one; in_unit r5; rm \"\$home/.koto/sessions/r5/koto-r5.state.jsonl\""
    mode_case "$m" "one is never searched, and two logs of its starter's runs are gone" 2 \
      "$unsure can't read koto's logs of some runs (2), so it can't be told where it ran; tell this machine's director" \
      "$asked_one; for r in r6 r7; do held_by_manager \$r; rm \"\$home/.koto/sessions/\$r/koto-\$r.state.jsonl\"; done"
    # A run outside both instances that it holds too: the log stays closed. Its log
    # names another machine here, which would be another reason.
    away_too='.payload.machine |= (if . == "here" then "there" else . end)'
    mode_case "$m" "one is never searched, and holds a run of its starter's outside" 2 "$unsure can't read koto's logs of some runs (1), so it can't be told where it ran; tell this machine's director" \
      "$asked_one; held_by_manager r6; log_of r6 '$away_too'; held r6 $B"
    mode_case "$m" "one is never searched, and holds a run outside in which it asked" 2 "$unsure can't read koto's logs of some runs (1), so it can't be told where it ran; tell this machine's director" \
      "$one asks far; answers $t1; word_says 000000000009; log_of far '$away_too'; held far $B"
    mode_case "$m" "one is never searched, and holds a run in the starter's instance" 0 "finished:" \
      "$asked_one; in_starters_unit near; held near $B"
    mode_case "$m" "an unread answer in the records of one that's never searched" 2 "$unsure an answer of the owner's can't be shown here; tell this machine's director" \
      "$one asks \"\$O\"; answers $t1 person 000000000009 anchor-$B; word_says"
    [ "$(id -u)" = 0 ] || mode_case "$m" "one is never searched, and a run's folder can't be opened" 2 "$unsure can't read all folders of koto's runs (1), $whose" \
      "$one copy a q1; chmod 0 \"\$home/.koto/sessions/a\""
  done
  # What a worker can choose is printed as plain characters: in every script, on both
  # outputs, and in the file with the last answer.
  plainly() {
    start
    prepare "$2"
    for s in "over.sh over" "over.sh late" "over.sh last" "over.sh runs" "over.sh full" "over.sh automatic" before-remove.sh "finished.sh worker_one" \
      "finished.sh --undo worker_one" "finished.sh $W" finished-list.sh; do
      name="a name with control characters: $s, $1"
      # shellcheck disable=SC2086
      run $s
      counted
      n=$({ printf '%s' "$said"; cat "$work/err" "$home"/.local/state/tsukumogami/over/answers/* 2>/dev/null; } | LC_ALL=C tr -d '\n\40-\176' | wc -c)
      [ "$n" -eq 0 ] || fail "$n bytes of it: $(printf '%s' "$said" | cat -v)"
    done
  }
  plainly "a clone's folder" 'mkdir -p "$inst/x/y/$wild/.git"'
  plainly "a run's folder" 'copy "$wild" q1; printf "{" >"$from"'
  plainly "a run that it holds" 'held "$wild" "$W"'
  plainly "a run in koto's list" 'edit "$fake/runs" ".sessions += [{id: \$n}]" --arg n "$wild"'
  plainly "a branch" 'git -C "$inst/public/alpha" branch "$wild8"; auto'
  plainly "the branch that it's on" 'auto; git -C "$inst/public/alpha" branch "$wild8" && git -C "$inst/public/alpha" symbolic-ref HEAD "refs/heads/$wild8"'
  plainly "a clone that git can't read" 'mv "$inst/public/alpha" "$inst/public/$wild"; echo broken >"$inst/public/$wild/.git/HEAD"'
  plainly "a remote" 'git -C "$inst/public/alpha" remote add "$wild8" /srv/x; git -C "$inst/public/alpha" remote set-url origin "/srv/$wild8"'
  odd_result='auto; runlog r1 ci_monitor "done" "$(jq -nc --arg n "$wild" "{pr: \$n} + {reason: \$n}")"'
  plainly "a run's result" "$odd_result"
  for m in over late last full automatic; do
    mode_case "$m" "a run's result with control characters" 2 "$unsure the log of this session's koto run r1 can't be read" "$odd_result"
  done
  plainly "a run's last state" 'auto; runlog r1 "$wild" "done" "{}"; edit "$fake/runs" ".sessions[1].state = \$n" --arg n "$wild"'
  plainly "a question" 'asks "$O"; edit "$history" ".question = {label: \$n, text: \$n, options: [{label: \$n, reason: \$n}]}" --arg n "$wild"'
  plainly "an answer" 'asks "$O"; answers '$t1'; edit "$history" ".entries[-1] += {text: \$n, meaning: \$n}" --arg n "$wild"'
  plainly "a field of koto's" 'edit "$fake/questions" ".[\$n] = [3]" --arg n "$wild"'
  plainly "a record that koto can't read" 'edit "$fake/questions" ".unread = [{reason: \$n}]" --arg n "$wild"'
  plainly "a request's parts" 'request closed; edit "$fake/request" ".requested_by = \$n | .legs.work.name = \$n | .legs.work.result.payload.outcome = \$n" --arg n "$wild"'
  for f in origin word questions runs needed; do
    plainly "koto's words: $f" 'echo "$wild" >"$fake/'$f'.err"; echo 1 >"$fake/'$f'.rc"'
  done
  plainly "gh's words" 'echo "$wild" >"$fake/gh.err"; echo 1 >"$fake/gh.rc"'
  plainly "the session's name" 'edit "$sess" ".session_name = \$n" --arg n "$wild8"'
  plainly "its instance's name" 'edit "$sess" ".instance_name = \$n | del(.session_name)" --arg n "$wild8"'
  plainly "its starter's name" 'edit "$fake/word" ".decisions[0].decision.subject.what |= sub(\"finished\"; \"keep\")"; jq --arg i "$M" --arg n "$wild" ".session_id = \$i | .session_name = \$n | .instance_path += \"2\"" "$sess" >"$root/.niwa/sessions/$M.json"'
  over "one answer is read, and then koto hangs" 2 "$unsure reading the records took longer" \
    "delivered; asks \"\$O\"; answers $t1; word_says 000000000009; in_unit r5; asks r5; answers $t1; : >\"\$history.hang\""
  # Each look goes by the store that it asks: the question is open in this machine's
  # copy, and answered in the shared store.
  arrived='asks "$O"; cp "$history" "$fake/copy"; word_says; answers '$t2'; mv "$history" "$history.shared"; mv "$fake/copy" "$history.local"; : >"$history"'
  over "the question is open in the copy, and answered in the shared store" 2 "$open" "$arrived"
  late "the question is open in the copy, and answered in the shared store" 2 "$unread" "$arrived"
  # The shared store is asked again after the questions.
  its_end='its_koto "decisions history" "echo 3 >\"\$HOME/fake/origin.rc\""'
  late "the shared store is cut off after the first look" 2 "$unsure koto can't say which session started this one" "asks \"\$O\"; answers $t1; word_says 000000000009; $its_end"
  late "the same without a question" 0 "finished:" "$its_end"

  # --- This test without a part ---
  # small STATUS LAST TEXT: the test with two made-up cases in each half, which take names
  # that some real cases take too, and then TEXT. In each of them the shell that would run
  # the scripts writes down itself which one it is.
  small() {
    local ended end
    counted
    mkdir -p "$work/small"
    : >"$work/small/ran"
    cat >"$work/small/half" <<'EOF'
  for n in 1 2; do
    name="${FUNCNAME[0]}, case $n"
    counted
    "$shell" -c 'if [ -n "${BASH_VERSION-}" ]; then echo "$0 bash"; else echo "$0 other"; fi' "${FUNCNAME[0]}" >>"$RAN"
  done
  part="exit 1"
  for other in x ""; do :; done
EOF
    printf '%s\n' "$3" '  half_ended=$shell' >>"$work/small/half"
    awk -v half="$work/small/half" '
      /^[a-z]+_half\(\) \{$/ { print; while ((getline line <half) > 0) print line; close(half); inside = 1 }
      inside && /^}$/ { inside = 0 }
      ! inside' "$0" >"$work/small/over.test.sh"
    cp "$(dirname "$0")/over-parts.sh" "$work/small/over-parts.sh"
    RAN=$work/small/ran "$BASH" "$work/small/over.test.sh" "$scripts" >"$work/small/out" 2>&1
    ended=$?
    end=$(tail -n 1 "$work/small/out")
    [ "$ended" = "$1" ] && [[ $end == $2* ]] || fail "exit $ended: $end"
  }
  name="without a part: every case runs once under each of two shells"
  small 0 "All four parts passed, with the same cases under both shells" ""
  # The numbers stand here, and come from nothing that chooses a shell.
  counts=$(sort "$work/small/ran" | uniq -c | tr -s ' \n' ' ')
  [ "$counts" = " 2 first_half bash 2 first_half other 2 second_half bash 2 second_half other " ] || fail "ran:$counts"
  name="without a part: one is killed"
  small 1 "FAIL: part 3 didn't pass" '[ "${FUNCNAME[0]} $shell" != "second_half sh" ] || kill -TERM $$'
  name="without a part: one ends before its last line, and says that all is well"
  small 1 "FAIL: part 3 didn't pass" '[ "${FUNCNAME[0]} $shell" != "second_half sh" ] || exit 0'
  name="without a part: one shell runs a case that the other doesn't"
  small 1 "FAIL: the shells didn't run the same cases in the first half" '[ "$shell" = sh ] || { name="one more" && counted; }'
  name="without a part: a case ends its half early"
  small 1 "FAIL: part 1 didn't pass" 'run_part=9'
  name="without a part: a case leaves another shell behind"
  small 1 "FAIL: part 4 didn't pass" '[ "${FUNCNAME[0]}" != second_half ] || shell=sh'
  half_ended=$shell
}

second_half() {
  for_both
  # --- A koto log that ends in half a line ---

  half="$unsure one of koto's logs on this machine ends in half a line"
  some_log="$unsure koto's logs on this machine can't all be read"
  one_answer='asks "$O"; answers 2026-01-02T11:00:00Z; word_says 000000000009'
  # cut_log RUN [TEXT]: RUN's log ends in TEXT, without a line end.
  cut_log() {
    mkdir -p "$home/.koto/sessions/$1"
    printf '%s' "${2-{\"seq\":9,\"timestamp\":\"2026-01-02T0}" >>"$home/.koto/sessions/$1/koto-$1.state.jsonl"
  }
  # unasked: koto wasn't asked anything, and nothing names the run.
  unasked() {
    [ ! -e "$fake/calls" ] || fail "asked koto: $(head -n 3 "$fake/calls" | tr '\n' ' ')"
    [ ! -e "$fake/dirs" ] || fail "asked koto for the folder of $(head -n 1 "$fake/dirs")"
    case $said in *somebody*) fail "named the run: $said" ;; esac
  }
  # The question before every removal, by hand too: only where there's a switch file,
  # and without the list of sessions that are never searched, so nothing is named.
  somebodys="\$home/.koto/sessions/somebody/koto-somebody.state.jsonl"
  for first in on off; do
    is="echo $first >\"\$switch\""
    mode_case store "$first: every log is whole" 0 "the store is fine" "$is"
    for who in "anchor-$W" somebody; do
      mode_case store "$first: the log of $who ends in half a line" 2 "$half" "$is; cut_log $who"
      unasked
    done
    mode_case store "$first: an earlier look of a pass said they're whole" 2 "$half" \
      "$is; cut_log somebody; mkdir -p \"\$home/.local/state/tsukumogami/over/\"{answers,began,slow,called,first}; at=\$(date +%s); echo \"\$at whole\" >\"\$home/.local/state/tsukumogami/over/logs\"; echo \"\$at 0 no\" >\"\$home/.local/state/tsukumogami/over/pass\""
    unasked
    mode_case store "$first: a log that is being written" 0 "the store is fine" "$is; cut_log somebody; (sleep 0.1; echo '\"}' >>\"$somebodys\") &"
    wait
    mode_case store "$first: no list of sessions that are never searched" 0 "the store is fine" "$is; rm \"\$nevers\""
    mode_case store "$first: no folder with koto's logs" 2 "$unsure can't read all folders of koto's runs (1), " "$is; rm -r \"\$home/.koto/sessions\""
    unasked
    if [ "$(id -u)" != 0 ]; then
      mode_case store "$first: a log that can't be read" 2 "$unsure can't read all folders of koto's runs (1), " "$is; cut_log somebody; chmod 000 \"$somebodys\""
      unasked
    fi
  done
  mode_case store "no switch file, and a log ends in half a line" 0 "the store is fine" 'rm "$switch"; cut_log somebody'
  unasked
  for m in over late last full automatic; do
    mode_case "$m" "every log is whole" 0 "finished:" "$one_answer"
    for who in "anchor-$W" "$O" "anchor-$M" somebody; do
      mode_case "$m" "the log of $who ends in half a line" 2 "$half" "$one_answer; cut_log $who"
      unasked
    done
    mode_case "$m" "a log that is only half a line" 2 "$half" "$one_answer; cut_log somebody x"
    unasked
    mode_case "$m" "a log that ends in a zero byte" 2 "$half" "$one_answer; cut_log somebody; printf '\\n\\0' >>\"\$home/.koto/sessions/somebody/koto-somebody.state.jsonl\""
    unasked
    mode_case "$m" "two logs that do" 2 "$half" "$one_answer; cut_log somebody; cut_log else"
    unasked
    mode_case "$m" "a log that is empty" 0 "finished:" "$one_answer; cut_log somebody ''"
    mode_case "$m" "a log that is being written" 0 "finished:" "$one_answer; cut_log somebody; (sleep 0.1; echo '\"}' >>\"\$home/.koto/sessions/somebody/koto-somebody.state.jsonl\") &"
    wait
    if [ "$(id -u)" != 0 ]; then
      ends_in_path=1
      mode_case "$m" "a log that can't be read" 2 "$unsure koto's runs can't all be searched: " "$one_answer; cut_log somebody; chmod 000 \"\$home/.koto/sessions/somebody/koto-somebody.state.jsonl\""
      ends_in_path=
      [ ! -e "$fake/calls" ] || fail "asked koto"
      mode_case "$m" "a log that can't be read, and some are never searched" 2 "$unsure can't read all folders of koto's runs (1), so this session stays" \
        "echo $D >\"\$nevers\"; cut_log somebody; chmod 000 \"\$home/.koto/sessions/somebody/koto-somebody.state.jsonl\""
      unasked
    fi
    mode_case "$m" "a run's folder is a link, and its log ends in half a line" 2 "$half" "cut_log somebody; mv \"\$home/.koto/sessions/somebody\" \"\$work/case/other\"; ln -s \"\$work/case/other\" \"\$home/.koto/sessions/somebody\""
    unasked
    mode_case "$m" "no folder with koto's logs" 2 "$unsure koto's runs can't all be searched: " "rm -r \"\$home/.koto/sessions\""
    unasked
    # koto itself says so, to whichever question, and with any status.
    for how in "$one_answer" "$one_answer; removed r9" "$one_answer; request closed" "auto; edit \"\$fake/word\" '.decisions = []'"; do
      start
      prepare "$how"
      run over.sh "$m"
      asked=$(sed 's/.* //' "$fake/calls" | sort -u)
      # shellcheck disable=SC2086
      [ "$(printf '%s\n' $asked | wc -l)" -ge 3 ] || fail "asked koto only: $asked"
      [ "$m" = over ] || asked="$asked dir"
      for what in $asked; do
        for status in 0 3; do
          text="truncated final line in /x/somebody/koto-somebody.state.jsonl, recovering"
          [ "$status" = 0 ] || text="failed to parse last event line: EOF while parsing a string at line 1 column 39"
          mode_case "$m" "koto says it to $what, and ends with $status" 2 "$half" \
            "$how; echo '$text' >\"\$fake/$what.err\"; echo $status >\"\$fake/$what.rc\""
          case $said in *somebody*) fail "named the run: $said" ;; esac
          [ "$what" != dir ] || continue
          [ "$(sed -n '$s/.* //p' "$fake/calls")" = "$what" ] && [ "$(sed 's/.* //' "$fake/calls" | grep -c "^$what\$")" = 1 ] ||
            fail "asked koto once more: $(tr '\n' ' ' <"$fake/calls")"
        done
      done
    done
    mode_case "$m" "koto says it on its output, and fails" 2 "$half" "echo 'failed to parse last event line: x' >\"\$fake/word\"; echo 3 >\"\$fake/word.rc\""
  done
  # One look does for all sessions of a pass, and only for that pass.
  for how in "whole|cut_log somebody|0|finished:" "half|:|2|$half" "unread|:|2|$some_log"; do
    IFS='|' read -r found change status says <<<"$how"
    name="over: the same pass had found: $found"
    start
    logs=$home/.local/state/tsukumogami/over/logs
    mkdir -p "${logs%/*}/"{answers,began,slow,called,first}
    at=$(date +%s)
    echo "$at 0 no" >"${logs%/*}/pass"
    echo "$at $found" >"$logs"
    prepare "$change"
    run over.sh over
    expect "$status" "$says"
    for m in late last full; do
      name="$m: the same pass had found: $found"
      run over.sh "$m"
      if [ "$found" = whole ]; then expect 2 "$half"; else expect 0 "finished:"; fi
    done
  done
  for text in "1 whole" "whole" "" "x whole" "the time"; do
    name="over: what an earlier pass found, or nothing: $text"
    [ "$text" != "the time" ] || text=$(date +%s)
    start
    mkdir -p "$home/.local/state/tsukumogami/over"
    printf '%s\n' "$text" >"$home/.local/state/tsukumogami/over/logs"
    cut_log somebody
    run over.sh over
    expect 2 "$half"
    unasked
    [ "$(sed 's/.* //' "$home/.local/state/tsukumogami/over/logs")" = half ] || fail "kept: $(cat "$home/.local/state/tsukumogami/over/logs")"
  done
  # An answer of the owner's may well have those words.
  late "an answer with those words" 0 "finished:" "$one_answer; edit \"\$history\" '.answer.text = \"truncated final line\" | (.entries[] | select(.entry == \"answer\") | .text) = \"truncated final line\"'"

  # The pass: a cut log keeps every session, and so does one that's cut after the late check.
  name="before-remove: a log is cut"
  start
  cut_log somebody
  run before-remove.sh
  counted
  [ "$rc" = 2 ] || fail "exit $rc: $said"
  unasked

  name="before-remove: a log is cut after the late check asked koto"
  start
  its_koto "decisions open" 'printf x >>"$HOME/.koto/sessions/anchor-x/koto-anchor-x.state.jsonl"'
  run before-remove.sh
  expect 2 "$half"
  grep -q "^shared questions" "$fake/calls" || fail "the late check didn't ask koto"

  # finished.sh, in every form.
  half_now="a koto log that this needs ends in half a line"
  for how in "" --keep --undo "--as-of 2026-01-02T11:45:00Z --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine"; do
    for who in "anchor-$W" "anchor-$M"; do
      name="finished.sh $how: the log of $who ends in half a line"
      start
      prepare "$one_answer"
      cut_log "$who"
      # shellcheck disable=SC2086
      run finished.sh $how worker_one
      refuses "a koto log that this needs ends in half a line"
      [ ! -e "$fake/calls" ] || fail "asked koto: $(tr '\n' ' ' <"$fake/calls")"
      for odd in "ends in a zero byte" "is a folder"; do
        name="finished.sh $how: the log of $who $odd"
        start
        prepare "$one_answer"
        log=$home/.koto/sessions/$who/koto-$who.state.jsonl
        case $odd in
        *folder) rm -f "$log" && mkdir -p "$log" ;;
        *) mkdir -p "${log%/*}" && printf '{}\n\0' >>"$log" ;;
        esac
        # shellcheck disable=SC2086
        run finished.sh $how worker_one
        refuses "$half_now"
        [ ! -e "$fake/calls" ] || fail "asked koto: $(tr '\n' ' ' <"$fake/calls")"
      done
    done
    for what in origin word record; do
      # The first step ends before it asks these two.
      case "$how:$what" in :word | :record) continue ;; esac
      for text in "truncated final line in /x/somebody/koto-somebody.state.jsonl, recovering" "failed to parse last event line: x"; do
        for list in "" "$D"; do
          name="finished.sh $how: koto says to $what: $text; never searched: $list"
          start
          prepare "$one_answer"
          edit "$fake/word" '.decisions[0].decision.evidence |= map(select(.value | startswith("read:") | not))'
          echo "$text" >"$fake/$what.err"
          printf '%s\n' "$list" >"$nevers"
          # shellcheck disable=SC2086
          run finished.sh $how worker_one
          counted
          [ "$rc" = 1 ] || fail "exit $rc: $said"
          case $said in *Recorded* | *"Taken back"*) fail "printed: $said" ;; esac
          grep -q "$half_now" "$work/err" || fail "said: $(cat "$work/err")"
          [ -z "$list" ] || ! grep -q somebody "$work/err" || fail "named the run: $(cat "$work/err")"
          case $what in
          origin) [ "$(wc -l <"$fake/args")" -eq 1 ] && [ ! -e "$fake/writes" ] || fail "asked koto once more: $(cat "$fake/args")" ;;
          record) [ ! -e "$fake/writes" ] || [ "$(wc -l <"$fake/writes")" -eq 1 ] || fail "wrote once more: $(cat "$fake/writes")" ;;
          esac
        done
      done
    done
  done
  name="finished.sh: somebody's log ends in half a line"
  start
  prepare "$one_answer"
  cut_log somebody
  run finished.sh worker_one
  refuses "over.sh says: couldn't check: one of koto's logs on this machine ends in half a line"
  [ ! -e "$fake/writes" ] || fail "recorded something"
  name="finished.sh --keep: somebody's log ends in half a line"
  start
  cut_log somebody
  run finished.sh --keep worker_one
  counted
  grep -q "what=keep:$W" "$fake/writes" || fail "recorded nothing: $(cat "$work/err")"
  name="finished-list: a log ends in half a line"
  start
  cut_log somebody
  run finished-list.sh
  counted
  case $said in *"Couldn't be checked because one of koto's logs on this machine ends in half a line or can't be read: 1. Tell this machine's director."*) ;; *) fail "printed: $said" ;; esac
  unasked
  case $said in "Nothing can be removed now: one of koto's logs on this machine ends in half a line or can't be read. Tell this machine's director."*) ;; *) fail "its first line: $said" ;; esac
  name="finished-list: every log is whole"
  start
  run finished-list.sh
  counted
  case $said in *"Nothing can be removed now"* | *"half a line"*) fail "printed: $said" ;; esac

  # koto says that it can't read the log of every anchor. The session stays, and the
  # reason says why. Any other words beside the answer keep it with the usual one.
  anchors="warning: can't read every anchor's log, so an earlier anchor may be missing from the ties: anchor-x"
  looked="koto can't read every anchor's log on this machine; nothing is removed until somebody has looked"
  usual="koto can't say which session started this one"
  late "koto can't read every anchor's log" 2 "$unsure $looked" 'echo "$anchors" >"$fake/origin.err"'
  late "koto can't read the logs of more anchors" 2 "$unsure $looked" 'echo "$anchors, anchor-y, anchor-z and 9 more" >"$fake/origin.err"'
  late "koto can't read every anchor's log, asked again after the questions" 2 "$unsure $looked" \
    "asks \"\$O\"; answers $t1; word_says 000000000009; echo \"\$anchors\" >\"\$fake/later\"; its_koto 'decisions history' '/bin/cp \"\$HOME/fake/later\" \"\$HOME/fake/origin.err\"'"
  late "another warning" 2 "$unsure $usual" 'echo "warning: can'\''t read the store, so an earlier anchor may be missing" >"$fake/origin.err"'
  late "koto can't read every anchor's log, and says more after it" 2 "$unsure $usual" '{ echo "$anchors"; echo "warning: stale"; } >"$fake/origin.err"'
  late "koto can't read every anchor's log, and says more before it" 2 "$unsure $usual" '{ echo "warning: stale"; echo "$anchors"; } >"$fake/origin.err"'
  late "koto can't read every anchor's log, and half a line follows" 2 "$unsure $usual" '{ echo "$anchors"; printf "warning: st"; } >"$fake/origin.err"'
  late "koto's words about its anchors are cut off" 2 "$unsure $usual" 'printf "%s" "$anchors" >"$fake/origin.err"'
  late "koto can't read every anchor's log, and fails" 2 "$unsure $usual" 'echo "$anchors" >"$fake/origin.err"; echo 1 >"$fake/origin.rc"'
  name="finished-list: koto can't read every anchor's log"
  start
  echo "$anchors" >"$fake/origin.err"
  run finished-list.sh
  counted
  case $said in *"$unsure $looked"* | *"$looked"*) ;; *) fail "printed: $said" ;; esac
  case $said in *"Would go: 1"*) fail "would go: $said" ;; esac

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
  # Repositories it doesn't look into.
  unseen="$unsure a repository in its instance lies deeper than this looks"
  tree='mkdir -p "$inst/.niwa/worktrees/w"; echo "gitdir: $inst/public/alpha/.git/worktrees/w" >"$inst/.niwa/worktrees/w/.git"'
  late "a clone three folders deep" 2 "$unseen, or is a part of another: public/alpha/sub" 'git init -q "$inst/public/alpha/sub"'
  late "a deep clone, and an instance behind a link" 2 "$unseen, or is a part of another: x/y/z" \
    'mv "$inst" "$root/real"; ln -s real "$inst"; git init -q "$inst/x/y/z"'
  late "a deep clone whose path is spelled another way" 2 "$unseen, or is a part of another: /other/unit/x/y/z" \
    "git init -q \"\$inst/x/y/z\"; its find 'case \$* in *git.end*) \$real \"\$@\" | sed \"s,^.*/x/y/z/,/other/unit/x/y/z/,\"; exit ;; esac; exec \$real \"\$@\"'"
  # Nothing is left of this path, so the whole one is said. Its end may be lost.
  whole_path=1
  late "a clone in a folder whose name begins with a line end" 2 "$unseen, or is a part of another: $inst/" 'mkdir -p "$inst/
b/.git"'
  whole_path=
  late "a clone far down, and the request is closed" 2 "$unseen" 'request closed; mkdir -p "$inst/public/alpha/a/b/c/d/.git"'
  late "a clone in a hidden folder" 2 "$unseen" 'git init -q "$inst/.niwa/one"'
  late "a clone in a folder that's no clone itself" 2 "$unseen" 'git init -q "$inst/x/y/z"'
  late "a worktree of one of its clones" 0 "finished:" "$tree"
  late "a worktree of one of its clones, and an instance behind a link" 0 "finished:" \
    'mv "$inst" "$root/real"; ln -s real "$inst"; mkdir -p "$inst/.niwa/worktrees/w"; echo "gitdir: $(cd -P "$inst" && pwd -P)/public/alpha/.git/worktrees/w" >"$inst/.niwa/worktrees/w/.git"'
  late "a worktree of a clone somewhere else" 2 "$unseen" "$tree; "'echo "gitdir: /elsewhere/alpha/.git/worktrees/w" >"$inst/.niwa/worktrees/w/.git"'
  late "a worktree of a clone that's too deep" 2 "$unseen" "$tree; "'echo "gitdir: $inst/public/alpha/sub/.git/worktrees/w" >"$inst/.niwa/worktrees/w/.git"'
  late "a worktree of a clone in a hidden folder" 2 "$unseen" "$tree; "'echo "gitdir: $inst/.niwa/one/.git/worktrees/w" >"$inst/.niwa/worktrees/w/.git"'
  late "a worktree that leads out by dots" 2 "$unseen" "$tree; "'echo "gitdir: $inst/../o/.git/worktrees/w" >"$inst/.niwa/worktrees/w/.git"'
  late "a worktree whose file is empty" 2 "$unseen" "$tree; "': >"$inst/.niwa/worktrees/w/.git"'
  late "a worktree of a clone whose name begins with two dots" 2 "$unseen" "$tree; "'echo "gitdir: $inst/public/..odd/.git/worktrees/w" >"$inst/.niwa/worktrees/w/.git"'
  late "a submodule" 2 "$unseen" 'mkdir "$inst/public/alpha/sub"; echo "gitdir: ../.git/modules/sub" >"$inst/public/alpha/sub/.git"'
  [ "$(id -u)" = 0 ] || late "a folder far down that can't be read" 2 "$unsure its instance can't all be searched for repositories" \
    'mkdir -p "$inst/public/alpha/a/b/c"; chmod 000 "$inst/public/alpha/a/b/c"'
  late "a file name with a line end in it" 2 "$unseen" 'mkdir -p "$inst/public/alpha/a
b/.git"'
  late "find leaves out the end" 2 "$unsure its instance can't all be searched for repositories" \
    "its find 'case \$* in *git.end*) \$real \"\$@\" | grep -v \"git.end\\\$\"; exit ;; esac; exec \$real \"\$@\"'"
  # Where a clone comes from and sends its branches.
  more="$unsure one of its repositories has another remote than origin, or more than one address"
  c='git -C "$inst/public/alpha" config --add'
  only='; git -C "$inst/public/alpha" branch -q -D work'
  late "a second remote" 2 "$more" "$c remote.fork.url https://github.com/other/alpha.git"
  late "a second remote, and only the default branch" 2 "$more" "$c remote.fork.url https://github.com/other/alpha.git$only"
  late "a second address" 2 "$more" "$c remote.origin.url https://github.com/other/alpha.git"
  late "another address to push to" 2 "$more" "$c remote.origin.pushurl https://github.com/other/alpha.git"
  late "another remote to push to" 2 "$more" "$c remote.pushDefault fork"
  late "a branch that follows an address" 2 "$more" "$c branch.work.remote https://github.com/other/alpha.git"
  late "a branch that's pushed to an address" 2 "$more" "$c branch.work.pushRemote https://github.com/other/alpha.git"
  late "a branch that's gone and followed an address" 2 "$more" "$c branch.gone.remote https://github.com/other/alpha.git"
  late "a remote by another name" 2 "$more" 'git -C "$inst/public/alpha" remote rename origin up'
  late "branches that follow origin and each other" 0 "finished:" \
    "$c remote.pushDefault origin; $c branch.work.remote origin; $c branch.main.remote .; $c branch.work.pushRemote origin"
  late "git leaves out the second remote the first time" 2 "$unsure one of its repositories doesn't say where it comes from" \
    "$c remote.fork.url x; its git 'case \$* in *--get-regexp*) [ -e \$n ] || { : >\$n; \$real \"\$@\" | grep -v fork; exit; } ;; esac; exec \$real \"\$@\"'"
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
  over "no temporary folder" 2 "$unsure" 'without mktemp'
  # A pass, and the time that it has.
  unchanged=yes
  name="over: koto hangs"
  start
  : >"$fake/word.hang"
  s=$(date +%s)
  run over.sh
  t=$(($(date +%s) - s))
  expect 2 "$unsure reading the records took longer"
  [ "$t" -le 5 ] || fail "took $t seconds, not 3"
  kept_in=$home/.local/state/tsukumogami/over
  clock=$kept_in/pass
  no_turn="$unsure the time for one pass was used up"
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
  name="over: once every session had its turn, the slow one waits for one pass"
  earlier 60
  run over.sh
  expect 2 "$no_turn"
  earlier 60
  run over.sh
  expect 0 "finished:"
  name="over: a pass from the future"
  echo "$(($(date +%s) + 9000)) 0 no" >"$clock"
  run over.sh
  expect 0 "finished:"
  name="over: a broken note about the pass"
  echo "x y z" >"$clock"
  run over.sh
  expect 0 "finished:"
  if [ "$(id -u)" != 0 ]; then
    over "the pass can't be noted" 2 "$unsure the time a pass takes" 'mkdir -p "$home/.local/state"; chmod 500 "$home/.local/state"'
  fi

  # What a pass keeps, and for how long.
  # said_no: the session is looked at, and nobody has called it finished.
  # Another one had no turn, so the round goes on.
  said_no() {
    start
    kept_in=$home/.local/state/tsukumogami/over
    clock=$kept_in/pass
    records=$home/.koto/sessions/anchor-$M/ctx/koto/decisions
    mkdir -p "$records"
    echo '{"kind":"judgment","decision":{"subject":{"what":"finished:'"$W"'"}}}' >"$records/000000000001"
    touch -t 202601021200 "$records/000000000001"
    cp "$fake/word" "$work/said-word"
    edit "$fake/word" '.decisions = []'
    run over.sh
    expect 2 "not finished: nobody has recorded its work as finished"
    : >"$kept_in/missed"
    rm -f "$kept_in/favoured"
    cp "$work/said-word" "$fake/word"
  }
  # recorded ID: the manager has now recorded that ID is finished.
  recorded() {
    # On macOS, find compares whole seconds.
    sleep 1.1
    echo '{"kind":"judgment","decision":{"subject":{"what":"finished:'"$1"'"}}}' >"$records/000000000002"
  }
  name="over: a no is repeated while others wait for their turn"
  said_no
  earlier 60
  run over.sh
  expect 2 "not finished: nobody has recorded its work as finished"
  name="over: the word given since counts in the next pass"
  recorded "$W"
  : >"$kept_in/missed"
  earlier 60
  run over.sh
  expect 0 "finished:"
  name="over: and after such a pass, a plain one"
  said_no
  recorded "$W"
  : >"$kept_in/favoured"
  earlier 60
  run over.sh
  expect 2 "not finished: nobody has recorded its work as finished"
  : >"$kept_in/missed"
  earlier 60
  run over.sh
  expect 0 "finished:"
  name="over: the word given about another session doesn't count"
  said_no
  recorded "$A"
  earlier 60
  run over.sh
  expect 2 "not finished: nobody has recorded its work as finished"
  name="over: one word is looked at once"
  said_no
  recorded "$W"
  edit "$fake/word" '.decisions = []'
  earlier 60
  run over.sh
  expect 2 "not finished: nobody has recorded its work as finished"
  : >"$fake/calls"
  : >"$kept_in/missed"
  earlier 60
  run over.sh
  expect 2 "not finished: nobody has recorded its work as finished"
  [ ! -s "$fake/calls" ] || fail "asked koto again"
  name="over: the word of a session that's never searched isn't looked for"
  said_no
  recorded "$W"
  echo "$M" >"$nevers"
  earlier 60
  run over.sh
  expect 2 "not finished: nobody has recorded its work as finished"
  name="over: a word can't be looked for without niwa's record"
  said_no
  recorded "$W"
  rm "$sess"
  earlier 60
  run over.sh
  expect 2 "not finished: nobody has recorded its work as finished"

  # A koto request that was closed since the last look counts like the word.
  nobody="not finished: nobody has recorded its work as finished"
  by_request="finished: its koto request is closed"
  r1=.koto/requests/r1/request.jsonl
  # next_pass CHANGE: then a pass while others still wait for their turn.
  next_pass() {
    prepare "$1"
    : >"$kept_in/missed"
    earlier 60
    run over.sh
  }
  lines() { jq -c "$1" "$home/$r1" >"$work/lines" && cat "$work/lines" >"$home/$r1"; }
  name="over: its request was closed since the last look"
  said_no
  sleep 1.1
  next_pass 'request closed'
  expect 0 "$by_request"
  name="over: its request was closed before the last look"
  said_no
  next_pass 'request closed; touch -t 202601021200 "$home/$r1"'
  expect 2 "$nobody"
  name="over: its request was closed, and koto's folder is another one"
  said_no
  sleep 1.1
  next_pass 'request closed; mv "$home/.koto/requests" "$home/.koto/others"'
  expect 2 "$nobody"
  name="over: its request was closed, and koto's folder is set"
  said_no
  sleep 1.1
  koto_home=$home/set
  next_pass 'request closed; mkdir "$home/set"; mv "$home/.koto/requests" "$home/set/"; cp -R "$home/.koto/sessions" "$home/set/"'
  unset koto_home
  counted
  [ "$said" != "$nobody" ] || fail "said: $said"
  for change in \
    'lines "select(.type != \"request.closed\")"' \
    'lines "if .harness_id? then .harness_id = \"$A\" else . end"' \
    'printf "{\"type\":\"request.le" >>"$home/$r1"' \
    'lines "select(.type != \"request.closed\")"; printf "{\"type\":\"request.closed\",\"time" >>"$home/$r1"' \
    ': >"$home/$r1"' \
    'rm -r "$home/.koto/requests"; echo "$W request.closed" >"$home/.koto/requests"' \
    'rm "$home/$r1"; mkdir "$home/$r1"' \
    'chmod 0 "$home/$r1"' \
    'chmod 0 "$home/.koto/requests"'; do
    case $change in chmod*) [ "$(id -u)" != 0 ] || continue ;; esac
    name="over: a request that doesn't count for the turn: $change"
    said_no
    sleep 1.1
    next_pass "request closed; $change; : >\"\$fake/calls\""
    expect 2 "$nobody"
    [ ! -s "$fake/calls" ] || fail "asked koto again"
    chmod 700 "$home/.koto/requests" 2>/dev/null
  done
  name="over: one closed request is looked at once"
  said_no
  sleep 1.1
  next_pass 'request closed ".legs.work.disposition = \"abandoned\""'
  expect 2 "not finished: its koto request was closed without finished work"
  : >"$fake/calls"
  next_pass 'true'
  expect 2 "not finished: its koto request was closed without finished work"
  [ ! -s "$fake/calls" ] || fail "asked koto again"
  name="over: its request was closed, and a question is open"
  said_no
  sleep 1.1
  next_pass 'request closed; echo 1 >"$fake/needed.rc"; echo needed >"$fake/needed"'
  counted
  [ "$rc" = 2 ] && [ "$said" != "$nobody" ] || fail "exit $rc, said: $said"
  name="over: after a pass in which one went first, a closed request waits for the next"
  said_no
  sleep 1.1
  : >"$kept_in/favoured"
  next_pass 'request closed'
  expect 2 "$nobody"
  next_pass 'true'
  expect 0 "$by_request"

  # Those called finished go before the others.
  name="over: one called finished has no turn in this pass"
  said_no
  recorded "$W"
  read -r at _ <"$clock"
  echo "$at 3 yes" >"$clock"
  run over.sh
  expect 2 "$no_turn"
  name="over: in the next pass, another one waits for it"
  earlier 60
  mkdir "$root/other"
  cp "$sess" "$work/said-sess"
  edit "$sess" 'del(.parent_session_id) | .instance_path = $p' --arg p "$root/other"
  inst=$root/other
  run over.sh
  expect 2 "$no_turn"
  cp "$work/said-sess" "$sess"
  inst=$root/unit
  run over.sh
  expect 0 "finished:"
  name="over: and then has its turn, in the same pass"
  edit "$sess" 'del(.parent_session_id) | .instance_path = $p' --arg p "$root/other"
  inst=$root/other
  run over.sh
  expect 2 "kept: no session is recorded"
  name="over: one called finished that's gone holds up the others for one pass"
  said_no
  rm "$kept_in/answers/unit"
  mkdir -p "$kept_in/called"
  : >"$kept_in/called/gone"
  edit "$sess" 'del(.parent_session_id)'
  earlier 60
  run over.sh
  expect 2 "$no_turn"
  earlier 60
  run over.sh
  expect 2 "kept: no session is recorded"
  name="over: a word from the future doesn't put it before the others each time"
  said_no
  recorded "$W"
  touch -t 209901010000 "$records/000000000002"
  earlier 60
  run over.sh
  expect 2 "not finished: nobody has recorded its work as finished"
  : >"$kept_in/missed"

  # A kept answer never lets a session go, whatever it says.
  for text in "finished: the session that started it says so" "0" ""; do
    name="over: a kept answer that says '$text'"
    said_no
    printf '%s\n' "$text" >"$kept_in/answers/unit"
    earlier 60
    run over.sh
    counted
    [ "$rc" = 2 ] || fail "exit $rc"
  done
  works_on='printf "%s\n" "{\"type\":\"user\",\"timestamp\":\"2026-01-03T10:00:00.000Z\",\"message\":{\"role\":\"user\",\"content\":\"go on\"}}" >>"$script"'
  for now_there in 'asks "$O"' 'edit "$fake/questions" ".questions = [{id: \"q1\"}]"' "$works_on" 'echo 1 >"$fake/needed.rc"; echo needed >"$fake/needed"'; do
    name="before-remove: finished, and then: $now_there"
    start
    run over.sh
    expect 0 "finished:"
    [ -f "$inst/.niwa/retired.json" ] || fail "there's no mark"
    prepare "$now_there"
    run before-remove.sh
    counted
    [ "$rc" = 2 ] || fail "exit $rc, said: $last"
    [ ! -e "$store" ] || fail "copied notes"
  done

  # What counts as used.
  name="over: niwa's own time between two looks doesn't count"
  said_no
  rm "$kept_in/missed" "$kept_in/answers/unit"
  read -r at _ <"$clock"
  echo "$((at - 20)) 1 yes" >"$clock"
  run over.sh
  expect 0 "finished:"
  name="over: a look with only one second left"
  start
  kept_in=$home/.local/state/tsukumogami/over
  clock=$kept_in/pass
  mkdir -p "$kept_in/answers" "$kept_in/began" "$kept_in/slow"
  echo "$(date +%s) 2 yes" >"$clock"
  : >"$fake/word.hang"
  run over.sh
  expect 2 "$unsure reading the records took longer than 1 seconds"
  [ ! -e "$kept_in/answers/unit" ] && [ ! -e "$kept_in/slow/unit" ] || fail "counts as its turn"
  name="over: such a session has another turn in the next pass"
  rm "$fake/word.hang"
  earlier 60
  run over.sh
  expect 0 "finished:"
  name="over: a look that was killed"
  start
  kept_in=$home/.local/state/tsukumogami/over
  clock=$kept_in/pass
  : >"$fake/word.hang"
  (cd "$root" && exec env -i PATH="$path" HOME="$home" TMPDIR="$work/case" NIWA_REMOVE_PATH="$inst" NIWA_SESSION_IDS="$W" NIWA_VERSION=900.71.0 \
    "$shell" .niwa/answers/over.sh >"$work/stopped" 2>/dev/null) &
  pid=$!
  for n in 1 2 3 4 5 6 7 8 9 10; do
    [ -e "$kept_in/slow/unit" ] || sleep 0.3
  done
  sleep 0.5
  { kill -9 "$pid" && wait "$pid"; } 2>/dev/null
  rm -rf "$work/case"/niwa-over.*
  rm "$fake/word.hang"
  run over.sh
  expect 2 "$no_turn"
  earlier 60
  run over.sh
  expect 0 "finished:"
  # Two passes at once: both write the notes, and neither makes a yes out of a no.
  name="over: two passes at once"
  said_no
  edit "$fake/word" '.decisions = []'
  rm -rf "$kept_in"
  echo 1 >"$fake/word.slow"
  both_at_once() {
    (cd "$root" && exec env -i PATH="$path" HOME="$home" TMPDIR="$work/case" NIWA_REMOVE_PATH="$inst" NIWA_SESSION_IDS="$W" NIWA_VERSION=900.71.0 \
      "$shell" .niwa/answers/over.sh >"$work/at-once" 2>&1) &
    pid=$!
    run over.sh
    wait "$pid"
    pid=$?
  }
  for n in 1 2 3; do
    both_at_once
    counted
    [ "$rc$pid" = 22 ] || fail "exit $rc and $pid"
    read -r since used rest <"$clock"
    case $since:$used:$rest in ??????????:[0-3]:yes | ??????????:[0-3]:no) ;; *) fail "the note about the pass says $since $used $rest" ;; esac
    earlier 60
  done
  name="over: two passes at once, and half a line in each note"
  for f in pass answers/unit began/unit missed; do printf '17984' >"$kept_in/$f"; done
  both_at_once
  counted
  [ "$rc$pid" = 22 ] || fail "exit $rc and $pid"
  for text in "9 missed" "9 all" "9" "" "9 1" "9 x yes" "9 1 maybe" "9 10 yes" "x 1 yes"; do
    name="over: the note about the pass says '$text'"
    said_no
    rm "$kept_in/missed"
    printf '%s\n' "$text" >"$clock"
    run over.sh
    expect 2 "not finished: nobody has recorded its work as finished"
  done

  # No standstill. Sixty-five sessions are asked about in each pass, always in the same
  # order. Five of them never answer. By this clock an ordinary look takes half a
  # second, so six fit into a pass, and one that never answers takes all three.
  # First nobody knows which are slow, so each of the five can cost the rest of a pass and
  # one of its own: 60 / 6 + 2 * 5 = 20 passes at most. Then they go behind the others:
  # 60 / 6 = 10 passes for the sixty, and 5 more.
  name="over: sixty-five sessions, and five of them never answer"
  start
  kept_in=$home/.local/state/tsukumogami/over
  mkdir "$work/case/clock"
  echo 1800000000 >"$fake/time"
  : >"$fake/half"
  cat >"$work/case/clock/date" <<'EOF'
#!/bin/sh
[ "$*" = +%s ] || exec /bin/date "$@"
read -r t <"$HOME/fake/time"
echo "$t"
EOF
  cat >"$work/case/clock/sleep" <<'EOF'
#!/bin/sh
exec /bin/sleep 3
EOF
  cat >"$work/case/clock/koto" <<EOF
#!/bin/sh
f=\$HOME/fake
if [ "\$1 \$2" = "decisions list" ]; then
  read -r t <"\$f/time"
  if [ -e "\$f/word.hang" ]; then echo \$((t + 3)) >"\$f/time"
  elif [ -e "\$f/half" ]; then rm "\$f/half"
  else : >"\$f/half"; echo \$((t + 1)) >"\$f/time"; fi
fi
exec $stand/koto "\$@"
EOF
  chmod +x "$work/case/clock/"*
  path=$work/case/clock:$path
  edit "$fake/word" '.decisions = []'
  units=
  i=0
  while [ "$i" -lt 65 ]; do
    i=$((i + 1))
    case $i in 3 | 4 | 20 | 41 | 65) units="$units slow$i" ;; *) units="$units unit$i" ;; esac
    mkdir -p "$root/${units##* }"
  done
  records=$home/.koto/sessions/anchor-$M/ctx/koto/decisions
  mkdir -p "$records" "$work/case/words"
  word_about() { echo '{"kind":"judgment","decision":{"subject":{"what":"finished:'"$W"'"}}}' >"$work/case/words/$1"; }
  # ask_all: one pass over all of them. Counts who had no fresh look, ever or since $since_when.
  ask_all() {
    if [ -n "${often-}" ]; then
      for n_often in unit1 unit2 slow4 slow20 slow65; do word_about "$n_often"; done
    fi
    read -r t <"$fake/time"
    echo $((t + 60)) >"$fake/time"
    for u in $units; do
      inst=$root/$u
      edit "$sess" '.instance_path = $p' --arg p "$inst"
      # The word about each lies there only while that one is asked about.
      [ ! -e "$work/case/words/$u" ] || mv "$work/case/words/$u" "$records/000000000009"
      case $u in slow*) : >"$fake/word.hang" ;; *) rm -f "$fake/word.hang" ;; esac
      run over.sh
      [ "$rc" = 2 ] || fail "exit $rc"
      [ ! -e "$records/000000000009" ] || mv "$records/000000000009" "$work/case/words/$u"
    done
  }
  # turns_until LIMIT KIND: passes until each one of KIND has been looked at since $mark.
  turns_until() {
    n=0
    while :; do
      n=$((n + 1))
      ask_all
      left=0
      for u in $units; do
        case $u in $2*) ;; *) continue ;; esac
        if [ ! -f "$kept_in/answers/$u" ] || [ ! "$kept_in/began/$u" -nt "$mark" ]; then left=$((left + 1)); fi
      done
      [ "$left" -gt 0 ] || break
      [ "$n" -lt "$1" ] || { fail "$left of kind $2 had no look in $n passes"; break; }
    done
    passes="${passes-} $n"
  }
  mark=$work/case/mark
  : >"$mark"
  touch -t 202601010000 "$mark"
  passes=
  turns_until 20 ""
  counted
  name="over: the five go behind the sixty in the next round"
  : >"$mark"
  sleep 1.1
  turns_until 10 unit
  counted
  name="over: and have their turn after them"
  turns_until 5 slow
  counted
  # In the middle of a round, four sessions are called finished, and one that never
  # answers. An ordinary one of the four goes at once or in the pass after the next.
  name="over: called finished in the middle of a round of sixty-five"
  ask_all
  sleep 1.1
  # Each unit needs an id of its own for that.
  for u in unit7 unit30 unit64 slow41; do word_about "$u"; done
  : >"$mark"
  sleep 1.1
  n=0
  while [ "$n" -lt 3 ]; do
    n=$((n + 1))
    ask_all
    for u in unit7 unit30 unit64; do
      [ "$kept_in/began/$u" -nt "$mark" ] && : >"$work/case/seen.$u"
    done
  done
  counted
  for u in unit7 unit30 unit64; do [ -e "$work/case/seen.$u" ] || fail "$u had no look in three passes"; done
  name="over: and the round goes on, however often they are"
  : >"$mark"
  sleep 1.1
  # Every second pass is a plain one, with six looks: 2 * 60 / 6 = 20 at most.
  rm -f "$kept_in/answers/"*
  often=yes
  turns_until 20 unit
  often=
  counted
  echo "passes ($shell):$passes"
  path=$stand:$tools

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
  counted
  [ "$t" -le 15 ] || fail "the fifty took $t seconds"
  for sig in TERM HUP; do
    name="over: stopped by $sig"
    start
    : >"$fake/word.hang"
    (cd "$root" && exec env -i PATH="$path" HOME="$home" GH_TOKEN=made-up TMPDIR="$work/case" NIWA_REMOVE_PATH="$inst" NIWA_SESSION_IDS="$W" NIWA_VERSION=900.71.0 \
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
  unchanged=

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
  [ "$last" = "finished: checked again, and 1 of its notes copied$none_open$none_waits" ] || fail "said \"$last\""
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
  prepare "$pull"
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
  prepare "$question"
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
  unchanged=yes
  name="before-remove: koto hangs"
  start
  : >"$fake/questions.hang"
  s=$(date +%s)
  run before-remove.sh
  t=$(($(date +%s) - s))
  expect 2 "$no_time reading the records took longer than 14 seconds"
  [ "$t" -le 17 ] || fail "took $t seconds, not 14"
  [ -e "$memory/unit" ] || fail "asks about it again in the next pass"

  # --- before-remove.sh: several sessions in one pass ---
  waits="$unsure not checked, out of time; it's among the first in the next pass"
  three() {
    start
    sibling a "$A"
    sibling b "$B"
  }
  name="pass: three finished sessions, and a slow store"
  three
  : >"$fake/questions.slow"
  for i in "$A" "$B"; do : >"$fake/questions.anchor-$i.slow"; done
  s=$(date +%s)
  pass unit a b
  t=$(($(date +%s) - s))
  for u in unit a b; do answered "$u" 0 "finished: checked again, and 1 of its notes copied$none_open$none_waits"; done
  [ "$t" -le 16 ] || fail "took $t seconds: not side by side"
  [ "$(grep -c '^shared questions' "$fake/calls")" = 3 ] || fail "asked the shared store: $(grep -c '^shared questions' "$fake/calls") times"
  [ -e "$store/worker_a/tmp/note.md" ] && [ -e "$store/worker_b/tmp/note.md" ] || fail "didn't copy the others' notes"
  name="pass: a question that comes up between the two reads"
  three
  then="echo '{\"v\": 1, \"at\": \"anchor-$A\", \"questions\": [{\"id\": \"q1\"}]}' >\"\$HOME/fake/questions.anchor-$A.local\"" pass unit a b
  answered unit 0 "finished:"
  answered a 2 "$not a question"
  answered b 0 "finished:"
  [ ! -e "$store/worker_a" ] || fail "copied notes"
  name="pass: a message that comes between the two reads"
  three
  line queue-operation 2026-01-02T12:30:00.000Z '{operation: "enqueue"}' >"$work/case/more"
  then="cat ../more >>\"\$HOME/.claude/projects/p/$B.jsonl\"" pass unit a b
  answered a 0 "finished:"
  answered b 2 "$not a message to it was still waiting"
  name="pass: one of them isn't finished"
  three
  jq -c '.questions = [{id: "q1"}]' "$fake/questions.anchor-$A" >"$work/new"
  cat "$work/new" >"$fake/questions.anchor-$A"
  pass unit a b
  answered unit 0 "finished:"
  answered a 2 "$not a question"
  answered b 0 "finished:"
  name="pass: the answers are too old"
  three
  then='read -r at of <"$HOME/.local/state/tsukumogami/kept-sessions/.pass"; echo "$((at - 21)) $of" >"$HOME/.local/state/tsukumogami/kept-sessions/.pass"' \
    pass unit a b
  answered unit 0 "finished:"
  answered a 2 "$waits"
  answered b 2 "$waits"
  [ ! -e "$memory/a" ] || fail "it won't be asked about in the next pass"
  name="pass: an answer that belongs to another pass"
  three
  then="sed '\$s/^[0-9]*/1/' \"\$HOME/.local/state/tsukumogami/kept-sessions/.late/a\" >../new; cat ../new >\"\$HOME/.local/state/tsukumogami/kept-sessions/.late/a\"" \
    pass unit a b
  answered a 2 "$unsure the late check gave no answer"
  answered b 0 "finished:"
  name="pass: an answer about other sessions"
  three
  then="echo '$A $C' >../ids.a" pass unit a
  answered a 2 "$unsure the late check gave no answer"
  name="pass: an answer that was cut off"
  three
  then='head -c 20 "$HOME/.local/state/tsukumogami/kept-sessions/.late/a" >../new; cat ../new >"$HOME/.local/state/tsukumogami/kept-sessions/.late/a"' \
    pass unit a
  answered a 2 "$unsure the late check gave no answer"
  # With room for two, the third is among the first the next time.
  name="pass: more of them than one pass can look at"
  three
  sed 's/^at_once=[0-9]*/at_once=2/' "$scripts/before-remove.sh" >"$root/.niwa/answers/before-remove.sh"
  pass a b unit
  answered a 0 "finished:"
  answered b 0 "finished:"
  answered unit 2 "$waits"
  name="pass: the next one takes who had to wait"
  pass a b unit
  answered a 0 "finished:"
  answered b 2 "$waits"
  answered unit 0 "finished:"
  name="pass: who was kept lately takes no place"
  three
  sed 's/^at_once=[0-9]*/at_once=2/' "$scripts/before-remove.sh" >"$root/.niwa/answers/before-remove.sh"
  mkdir -p "$memory"
  printf '%s\nnot finished: x\n' "$(date +%s)" >"$memory/b"
  pass a b unit
  answered a 0 "finished:"
  answered b 2 "not finished: x"
  answered unit 0 "finished:"
  name="pass: a hang keeps all of them, once"
  three
  for i in "" ".anchor-$A" ".anchor-$B"; do : >"$fake/questions$i.hang"; done
  s=$(date +%s)
  pass unit a b
  t=$(($(date +%s) - s))
  for u in unit a b; do answered "$u" 2 "$no_time reading the records took longer"; done
  [ "$t" -le 18 ] || fail "took $t seconds, not 14"
  [ ! -e "$store" ] || fail "copied notes"
  name="before-remove: the time runs out in the last look"
  start
  echo 30 >"$fake/questions.wait"
  run before-remove.sh
  expect 2 "$no_time reading the records took longer than"
  name="before-remove: the next pass looks afresh"
  rm "$fake/questions.wait" "$memory/.pass"
  run before-remove.sh
  expect 0 "finished:"
  # The first last look of a pass has eight seconds, and any other three.
  again="; the others go first next time"
  took="$no_time reading the records took longer than"
  # ran_out NAME REST: its reason ends with that.
  ran_out() {
    answered "$1" 2 "$took $2"
    [ "$(tail -n 2 "$work/case/said.$1" | head -n 1)" = "$took $2" ] || fail "$1 says more: $(cat "$work/case/said.$1")"
  }
  name="pass: the first last look has more time, and only that one"
  three
  for i in "" ".anchor-$A"; do echo 5 >"$fake/questions$i.wait"; done
  pass unit a b
  answered unit 0 "finished:"
  ran_out a "3 seconds"
  answered b 0 "finished:"
  # Without a number from 3 to 8 the last look has three seconds.
  for n in "" 2 9 10 x; do
    name="last, with \"$n\" for its seconds"
    start
    echo 30 >"$fake/questions.wait"
    run over.sh last $n
    expect 2 "$took 3 seconds"
  done
  # niwa asks about the one that always hangs first, every time.
  name="pass: one that always hangs, and two that need the time"
  three
  sibling c "$C"
  rm "$inst/.niwa/retired.json"
  echo 30 >"$fake/questions.anchor-$A.wait"
  for i in "$B" "$C"; do echo 5 >"$fake/questions.anchor-$i.wait"; done
  pass a b c
  ran_out a "8 seconds$again"
  ran_out b "3 seconds"
  ran_out c "3 seconds"
  name="pass: it isn't behind the others any more once it went"
  three
  echo 30 >"$fake/questions.anchor-$A.wait"
  pass a
  ran_out a "8 seconds$again"
  [ -e "$memory/.behind/a" ] || fail "it isn't noted as one that ran out"
  rm "$fake/questions.anchor-$A.wait"
  pass a
  answered a 0 "finished:"
  [ ! -e "$memory/.behind/a" ] || fail "it's still noted as one that ran out"
  name="pass: one that always hangs, and two that need the time, again"
  three
  sibling c "$C"
  rm "$inst/.niwa/retired.json"
  echo 30 >"$fake/questions.anchor-$A.wait"
  for i in "$B" "$C"; do echo 5 >"$fake/questions.anchor-$i.wait"; done
  pass a b c
  name="pass: it was put back, so the first healthy one goes"
  pass a b c
  ran_out a "3 seconds$again"
  answered b 0 "finished:"
  ran_out c "3 seconds"
  rm -r "$root/b" "$root/.niwa/sessions/$B.json"
  name="pass: and then the second"
  pass a c
  ran_out a "3 seconds$again"
  answered c 0 "finished:"
  rm -r "$root/c" "$root/.niwa/sessions/$C.json"
  name="pass: with nobody else there it has the time again"
  pass a
  ran_out a "8 seconds$again"
  name="pass: it waits for nobody who isn't called finished"
  three
  for f in "$fake/questions" "$fake/questions.anchor-$B"; do
    jq -c '.questions = [{id: "q1"}]' "$f" >"$work/new"
    cat "$work/new" >"$f"
  done
  echo 30 >"$fake/questions.anchor-$A.wait"
  pass a b unit
  answered b 2 "$not a question"
  answered unit 2 "$not a question"
  ran_out a "8 seconds$again"
  echo 5 >"$fake/questions.anchor-$A.wait"
  pass a b unit
  answered a 0 "finished:"
  name="pass: it waits for another one that niwa never comes to"
  three
  echo 30 >"$fake/questions.anchor-$A.wait"
  pass a
  echo 5 >"$fake/questions.anchor-$A.wait"
  pass a
  ran_out a "3 seconds$again"
  name="pass: but only once"
  pass a
  answered a 0 "finished:"
  # Two that need the time, and one that hangs. The first of the two always takes the long
  # look and stays all the same: something comes in for it every time.
  name="pass: one that was put back three times has the time again"
  three
  rm "$inst/.niwa/retired.json"
  echo 30 >"$fake/questions.anchor-$A.wait"
  starter=$home/.koto/sessions/anchor-$M/ctx/koto/decisions
  : >"$home/coming"
  its_koto "decisions open" "[ ! -e "\$HOME/coming" ] || { /bin/mkdir -p $starter; echo '{"kind":"judgment","decision":{}}' >$starter/\$(printf %012d \$\$); }"
  for i in 1 2 3 4; do
    pass a b
    ran_out a "$([ "$i" = 1 ] && echo 8 || echo 3) seconds$again"
    answered b 2 "$no_time a message or a new record came in"
  done
  rm "$home/coming"
  echo 5 >"$fake/questions.anchor-$A.wait"
  pass a b
  answered a 0 "finished:"
  name="pass: the last look after a late check that took all its time"
  three
  echo 30 >"$fake/questions.wait"
  : >"$fake/questions.anchor-$A.hang"
  s=$(date +%s)
  pass unit
  t=$(($(date +%s) - s))
  ran_out unit "3 seconds"
  [ "$t" -le 18 ] || fail "took $t seconds, not 17"
  name="pass: the last look near the end of the pass"
  three
  echo 30 >"$fake/questions.anchor-$A.wait"
  then='cd "$HOME/.local/state/tsukumogami/kept-sessions"; read -r at of <.pass; at=$(date +%s); echo "$((at - 18)) $of" >.pass
    { sed "\$d" .late/a; echo "$((at - 18))-$of $(tail -n 1 .late/a | cut -d " " -f 2-)"; } >.new; cat .new >.late/a; rm -f .late/.long; cd "$OLDPWD"' \
    pass unit a
  case $(cat "$work/case/said.a") in "$took "[456]" seconds$again"*) ;; *) fail "a got: $(cat "$work/case/said.a")" ;; esac
  counted
  name="pass: a session a manager retired isn't asked about"
  three
  edit "$root/a/.niwa/retired.json" '.marked_by.writer = "retire"'
  pass unit a b
  [ "$(cat "$work/case/said.a")" = 0 ] || fail "a got: $(cat "$work/case/said.a")"
  grep -q "anchor-$A" "$fake/args" && fail "asked about it"
  if [ "$(id -u)" != 0 ]; then
    name="before-remove: the pass can't be noted"
    start
    mkdir -p "$home/.local/state"
    chmod 500 "$home/.local/state"
    run before-remove.sh
    expect 2 "$unsure the time a pass takes can't be noted"
  fi
  unchanged=

  # --- The GitHub token ---
  token=marker-0123456789-token
  # hidden: the token is in nothing that was printed, written or passed on.
  hidden() {
    counted
    case $said in *"$token"*) fail "printed the token" ;; esac
    grep -q -e "$token" "$work/err" && fail "the token is on standard error"
    grep -rq -e "$token" "$work/case" && fail "the token is in a file: $(grep -rl -e "$token" "$work/case")"
    return 0
  }
  for how in fine stderr stdout refused koto; do
    for s in over.sh before-remove.sh finished-list.sh; do
      name="the token: $s, $how"
      start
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
      if [ -e "$fake/gh.calls" ] && grep -v '^api graphql --hostname github.com -f query=query{' "$fake/gh.calls"; then
        fail "asked GitHub for something other than a read"
      fi
    done
  done
  unset token

  # --- Without the workspace's token gh isn't started at all, in either place ---
  missing="$unsure the workspace's token (GH_TOKEN) is missing, so GitHub isn't asked"
  for how in unset empty github-token enterprise; do
    for where in branches automatic; do
      for s in "over.sh late" before-remove.sh; do
        name="no token ($how), $where: $s"
        start
        [ "$where" = branches ] || { auto; waits_for "$five:human"; }
        case $how in
        unset) token_name=NOT_THE_TOKEN ;;
        empty) token= ;;
        github-token) token_name=GITHUB_TOKEN ;;
        enterprise) token_name=GH_ENTERPRISE_TOKEN ;;
        esac
        # shellcheck disable=SC2086
        run $s
        unset token token_name
        expect 2 "$missing"
        [ ! -e "$fake/gh.calls" ] || fail "started gh: $(cat "$fake/gh.calls")"
      done
    done
    name="no token ($how): the listing"
    start
    case $how in
    unset) token_name=NOT_THE_TOKEN ;;
    empty) token= ;;
    github-token) token_name=GITHUB_TOKEN ;;
    enterprise) token_name=GH_ENTERPRISE_TOKEN ;;
    esac
    run finished-list.sh
    unset token token_name
    counted
    case $said in *"keep worker_one: $missing"*) ;; *) fail "printed: $said" ;; esac
    [ ! -e "$fake/gh.calls" ] || fail "started gh: $(cat "$fake/gh.calls")"
  done
  # The one session that can go without the token: its manager called it
  # finished, and its clones have no branch but the default one.
  for how in "called finished" "request closed" automatic; do
    name="no token, and only the default branch: $how"
    start
    git -C "$inst/public/alpha" branch -q -D work
    case $how in "request closed") request closed ;; automatic) auto ;; esac
    token=
    run over.sh late
    unset token
    [ "$how" = "called finished" ] && expect 0 "finished: the session that started it says so" || expect 2 ""
    [ ! -e "$fake/gh.calls" ] || fail "started gh: $(cat "$fake/gh.calls")"
  done
  for where in branches automatic; do
    name="with the token, $where: gh is asked, and at github.com whatever GH_HOST says"
    start
    [ "$where" = branches ] || auto
    gh_host=other.example.com
    run over.sh late
    unset gh_host
    expect 0 "finished:"
    [ -s "$fake/gh.calls" ] || fail "didn't ask GitHub"
    grep -v '^api graphql --hostname github.com -f ' "$fake/gh.calls" && fail "asked without naming the host"
  done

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
  echo 'token = abcdefghij0123456789' >"$notes/spaced.md"
  echo 'Authorization: Bearer abcdefghij0123456789' >"$notes/header.md"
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
    spaced.md header.md program link.md linked-folder big.log; do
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
  copies() { counted; [ "$(ls -A "$store" | tr '\n' ' ')" = "$1 " ] || fail "there are: $(ls -A "$store")"; }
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
    prepare "$what"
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

  name="before-remove: a link to its own copy under its name"
  start
  run before-remove.sh
  mv "$copy" "$work/case/moved"
  ln -s "$work/case/moved" "$copy"
  run before-remove.sh
  expect 0 "finished:"
  [ -L "$copy" ] || fail "replaced the link"
  [ -e "$copy-11111111/tmp/note.md" ] || fail "didn't copy beside it"
  # over.sh looks at this as well. Here it says yes, so that this look counts.
  for other in "$C" ""; do
    name="before-remove: the job folder says it's '$other'"
    start
    echo 'echo "finished: by a stand-in"' >"$root/.niwa/answers/over.sh"
    edit "$state" '.sessionId = $i' --arg i "$other"
    run before-remove.sh
    expect 2 "$unsure the session's notes couldn't be copied: the job folder doesn't say it's this session's"
    [ ! -e "$store" ] || fail "copied notes"
  done

  name="before-remove: very many notes"
  start
  mkdir "$notes/many"
  i=0
  while [ "$i" -lt 1500 ]; do
    echo "note $i" >"$notes/many/n$i.md"
    i=$((i + 1))
  done
  run before-remove.sh
  expect 0 "finished: checked again, and 1501 of its notes copied"
  diff -r "$notes" "$copy/tmp" >/dev/null || fail "the copy isn't the same"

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
  name="before-remove: more files than may be copied"
  start
  sed 's/^max_files=[0-9]*/max_files=3/' "$scripts/before-remove.sh" >"$root/.niwa/answers/before-remove.sh"
  for i in 1 2 3; do echo x >"$notes/n$i.md"; done
  run before-remove.sh
  expect 2 "$lost: there are more than 3 files"
  name="before-remove: a line break in a note's name"
  start
  echo x >"$notes/a
b.md"
  run before-remove.sh
  expect 2 "$lost: a file has a line break or the like in its name"
  name="before-remove: another session's copy gets there first"
  start
  its mv "case \$1 in *.sizes) ;; *.part-*) $tools/mkdir \"\$2\"; echo theirs >\"\$2/theirs\" ;; esac; exec \$real \"\$@\""
  run before-remove.sh
  expect 2 "$lost: the copy can't be put in its place"
  [ "$(ls -A "$copy")" = theirs ] || fail "left in their folder: $(ls -A "$copy")"
  name="before-remove: a copy that takes too long"
  start
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27; do echo x >"$notes/n$i.log"; done
  without date
  # Each look at the clock is thirty seconds after the one before.
  printf '#!/bin/sh\nn=1800000000\n[ -e "$HOME/clock" ] && read -r n <"$HOME/clock"\nn=$((n + 30))\necho "$n" >"$HOME/clock"\necho "$n"\n' | standin "$work/min/date"
  run before-remove.sh
  expect 2 "$lost: it took too long"
  [ -z "$(ls -A "$store")" ] || fail "left something behind"
  name="before-remove: niwa stops it in the middle of the copy"
  start
  ago 3600 "$sess"
  without cp
  printf '#!/bin/sh\nexec /bin/sleep 20\n' | standin "$work/min/cp"
  set -m
  (cd "$root" && exec env -i PATH="$path" HOME="$home" GH_TOKEN=made-up TMPDIR="$work/case" NIWA_REMOVE_PATH="$inst" NIWA_SESSION_IDS="$W" NIWA_VERSION=900.71.0 \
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
  [ -d "$inst/public/alpha" ] && [ -e "$notes/note.md" ] && [ -e "$inst/.niwa/retired.json" ] && [ -e "$sess" ] || fail "something of the session is gone"
  [ ! -e "$copy" ] || fail "half a copy has the whole one's name"
  path=$stand:$tools
  run before-remove.sh
  expect 2 "$no_time the look was stopped"
  rm "$memory/unit" "$memory/.pass"
  run before-remove.sh
  expect 0 "finished: checked again, and 1 of its notes copied"
  [ -e "$copy/tmp/note.md" ] && [ ! -e "$store/.part-$W" ] || fail "didn't clear the half copy away"
  # koto answers the last look's last question, or a note is copied, and right after that
  # it's there. A no from this is asked again in the next pass.
  after_that="right before the removal, so it stays for now; the next pass looks again"
  # meanwhile WHEN NAME STATUS REASON CHANGE [BEFORE]: what CHANGE does WHEN. The question
  # is the last one, after the copying.
  meanwhile() {
    name="before-remove: $2, during the $1"
    start
    config=$home/.config/tsukumogami
    log_of "anchor-$M"
    prepare "${6-}"
    printf '%s\n' "PATH=$tools" "HOME=$home" "$5" >"$work/case/change.sh"
    case $1 in
    look) its_koto "decisions open" "[ ! -e $work/case/looked ] || $shell $work/case/change.sh; : >$work/case/looked" ;;
    question) its_koto "session needed" "[ ! -e $copy ] || [ -e $work/case/looked ] || { : >$work/case/looked; $shell $work/case/change.sh; }" ;;
    copy)
      without cp
      { echo '#!/bin/sh'; echo "$tools/cp \"\$@\" || exit"; echo "case "\$*" in *.part-*) $shell $work/case/change.sh ;; esac"; } | standin "$work/min/cp"
      ;;
    esac
    run before-remove.sh
    expect "$3" "$4"
    [ "$3" = 0 ] || [ ! -e "$memory/unit" ] || fail "the answer is kept: $(cat "$memory/unit")"
    [ -d "$inst/public/alpha" ] || fail "something of the instance is gone"
  }
  list_changed="kept: the list of sessions never searched changed $after_that"
  switch_changed="kept: the switch file changed $after_that"
  away_changed="kept: the list of runs continued elsewhere changed $after_that"
  message_came="$not a message or a turn came in $after_that"
  record_came="kept: a record that may be about it was added or removed in koto $after_that"
  not_read="$unsure what others can change can't be read $after_that"
  their='$HOME/.koto/sessions/anchor-'$M/ctx/koto
  their_word="mkdir -p $their/decisions; echo '{\"kind\":\"judgment\",\"subject\":{\"what\":\"keep:$W\"}}' >$their/decisions/000000000003"
  their_undo="mkdir -p $their/aimed/id-m; echo '{\"kind\":\"reverse\"}' >$their/aimed/id-m/000000000003"
  # The late check has asked koto the same question once before.
  for when in look copy; do
    meanwhile "$when" "a keep line" 2 "$switch_changed" 'echo "keep worker_one" >>"$HOME/.config/tsukumogami/remove-finished-sessions"'
    meanwhile "$when" "off in the switch file" 2 "$switch_changed" 'echo off >"$HOME/.config/tsukumogami/remove-finished-sessions"'
    meanwhile "$when" "no switch file any more" 2 "$switch_changed" 'rm "$HOME/.config/tsukumogami/remove-finished-sessions"'
    meanwhile "$when" "a line in the list of those never searched" 2 "$list_changed" "echo $W >>\"\$HOME/.config/tsukumogami/sessions-never-searched\""
    meanwhile "$when" "a line in the list of runs elsewhere" 2 "$away_changed" 'echo x >>"$HOME/.config/tsukumogami/runs-continued-elsewhere"' ': >"$config/runs-continued-elsewhere"'
    meanwhile "$when" "a first list of runs elsewhere" 2 "$away_changed" ': >"$HOME/.config/tsukumogami/runs-continued-elsewhere"'
    meanwhile "$when" "an unrelated session's new record" 0 "finished: checked again" \
      "mkdir -p \"\$HOME/.koto/sessions/other/ctx/koto/decisions\"; echo '{\"kind\":\"judgment\",\"subject\":{\"what\":\"finished:$C\"}}' >\"\$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001\""
  done
  # Only the comparison after that question sees these.
  meanwhile question "a keep line" 2 "$switch_changed" 'echo "keep worker_one" >>"$HOME/.config/tsukumogami/remove-finished-sessions"'
  meanwhile question "a message in the transcript" 2 "$message_came" 'echo "{}" >>"$HOME/.claude/projects/p/'"$W"'.jsonl"'
  meanwhile question "the starter takes the word back" 2 "$record_came" "$their_undo"
  meanwhile question "an unrelated session's new record" 0 "finished: checked again" \
    "mkdir -p \"\$HOME/.koto/sessions/other/ctx/koto/decisions\"; echo '{\"kind\":\"judgment\",\"subject\":{\"what\":\"finished:$C\"}}' >\"\$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001\""
  meanwhile copy "a message in the transcript" 2 "$message_came" 'echo "{\"type\":\"queue-operation\"}" >>"$HOME/.claude/projects/p/'"$W"'.jsonl"'
  meanwhile copy "a message in the job record" 2 "$message_came" \
    'jq -c ".inFlight = {queued: 1}" "$HOME/.claude/jobs/11111111/state.json" >"$HOME/new"; cat "$HOME/new" >"$HOME/.claude/jobs/11111111/state.json"'
  meanwhile copy "the starter takes the word back" 2 "$record_came" "$their_undo"
  meanwhile copy "another session takes the word back" 2 "$record_came" \
    'mkdir -p "$HOME/.koto/sessions/above/ctx/koto/aimed/id-m"; echo "{\"kind\":\"reverse\"}" >"$HOME/.koto/sessions/above/ctx/koto/aimed/id-m/000000000003"'
  meanwhile copy "the starter asks to keep it" 2 "$record_came" "$their_word"
  meanwhile copy "a record in a run that's called like the session" 2 "$record_came" \
    "mkdir -p \"\$HOME/.koto/sessions/$O/ctx/koto/decisions\"; echo '{}' >\"\$HOME/.koto/sessions/$O/ctx/koto/decisions/000000000001\""
  for when in look copy; do
    meanwhile "$when" "a question to one of its koto runs" 2 "$record_came" \
      'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; echo "{\"kind\":\"escalate\",\"subject\":{\"recipient\":\"session:its_run\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"' \
      'edit "$fake/runs" ".sessions += [{id: \"its_run\"}]"; jq -c ".sessions = []" "$fake/runs" >"$fake/runs.in-11111111"; runlog its_run x "done" "{}"'
    meanwhile "$when" "a question to a run by the name it had before koto moved it aside" 2 "$record_came" \
      'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; echo "{\"kind\":\"escalate\",\"subject\":{\"recipient\":\"session:its_run.sub\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"' \
      'edit "$fake/runs" ".sessions += [{id: \"its_run_r1.sub\"}]"; runlog its_run_r1.sub x "done" "{}"'
    meanwhile "$when" "a record with the unit's name" 2 "$record_came" \
      'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; echo "{\"kind\":\"judgment\",\"subject\":{\"what\":\"look at '"${inst##*/}"'\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"'
    meanwhile "$when" "a record with the session's name" 2 "$record_came" \
      'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; echo "{\"kind\":\"judgment\",\"subject\":{\"what\":\"look at worker_one\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"'
  done
  meanwhile copy "an unrelated record, and the names it's compared with are cut off" 2 "$record_came" \
    'for f in "$HOME"/.local/state/tsukumogami/kept-sessions/.late/.*.names; do echo worker_one >"$f"; done; mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; echo "{}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"'
  if [ "$(id -u)" != 0 ]; then
    name="before-remove: names from another look, and the new ones can't be written"
    start
    log_of "anchor-$M"
    edit "$fake/runs" ".sessions += [{id: \"its_run\"}]"
    runlog its_run x "done" "{}"
    without cp
    rm "$work/min/ls"
    # The first look at the transcripts is right before the last look.
    { echo '#!/bin/sh'; echo "$tools/ls \"\$@\" || exit"
      echo 'for f in "$HOME"/.local/state/tsukumogami/kept-sessions/.late/.*.before.messages; do'
      echo '  [ -e "$f" ] && [ ! -e "${f%.before.messages}.names" ] || continue'
      echo '  printf "another\n.\n" >"${f%.before.messages}.names"; chmod 444 "${f%.before.messages}.names"; : >"$HOME/planted"'
      echo done; } | standin "$work/min/ls"
    { echo '#!/bin/sh'; echo "$tools/cp \"\$@\" || exit"
      echo 'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"'
      echo 'echo "{\"kind\":\"escalate\",\"subject\":{\"recipient\":\"session:its_run\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"'; } | standin "$work/min/cp"
    run before-remove.sh
    [ -e "$home/planted" ] || fail "the old names were never there"
    expect 2 "$not_read"
  fi
  # Two sessions in the instance, each with a job folder and a run in it. The first of the
  # two lists isn't added to the others, or only a part of it is, and the second one is.
  # Its end is whole then, so only the failure says that names are missing.
  for how in "nothing fails" "nothing of it is written" "a part of it is written"; do
    name="last: the runs of the first of two job folders, $how"
    start
    sibling twin "$C"
    jq --arg i "$C" '.session_id = $i | .dispatch_id = $i | .session_name = "worker_second"' "$sess" >"$root/.niwa/sessions/$C.json"
    jq --arg i "$C" '.session_id = $i | .dispatch_id = $i | .session_name = "worker_second"' "$launch" >"$root/.niwa-launch/$C.json"
    touch -t 202601021100 "$root/.niwa/sessions/$C.json"
    ids="$W $C"
    jq -c '.sessions = [{id: "its_job_run"}]' "$fake/runs" >"$fake/runs.in-${W%%-*}"
    jq -c '.sessions = [{id: "second_job_run"}]' "$fake/runs" >"$fake/runs.in-${C%%-*}"
    for r in its_job_run second_job_run; do runlog "$r" x "done" "{}"; done
    handed=$work/case/names
    without cat
    case $how in
    nothing*) part="exit 1" ;;
    *) part="printf 'its_job'; exit 1" ;;
    esac
    [ "$how" != "nothing fails" ] || part="exec $tools/cat \"\$@\""
    { echo '#!/bin/sh'; echo "case \$* in */job-names) [ -e $work/case/first ] || { : >$work/case/first; $part; } ;; esac"; echo "exec $tools/cat \"\$@\""; } | standin "$work/min/cat"
    run over.sh last
    [ -e "$work/case/first" ] || fail "that list was never added"
    if [ "$how" = "nothing fails" ]; then
      expect 0 "finished:"
      for r in its_job_run second_job_run .; do grep -qxF "$r" "$handed" || fail "hands over no $r"; done
    else
      expect 2 "$unsure the temporary folder can't be written to"
    fi
    handed=
  done
  if [ "$(id -u)" != 0 ]; then
    # The notes about messages can't be written, neither before the look nor after it. So
    # the two are the same, and a message in between is in none of them.
    name="before-remove: a message comes in, and none can be noted, during the copy"
    start
    log_of "anchor-$M"
    without cp
    rm "$work/min/ls"
    { echo '#!/bin/sh'; echo "$tools/ls \"\$@\" || exit"
      echo 'for f in "$HOME"/.local/state/tsukumogami/kept-sessions/.late/.*.remove-finished-sessions; do'
      echo '  f=${f%.remove-finished-sessions}.messages; [ ! -e "$f" ] || continue'
      echo '  : >"$f"; chmod 444 "$f"; : >"$HOME/planted"'
      echo done; } | standin "$work/min/ls"
    { echo '#!/bin/sh'; echo "$tools/cp \"\$@\" || exit"; echo 'echo "{}" >>"$HOME/.claude/projects/p/'"$W"'.jsonl"'; } | standin "$work/min/cp"
    run before-remove.sh
    [ -e "$home/planted" ] || fail "the note was never there"
    expect 2 "$not_read"
  fi
  # No write that fails goes unnoticed. spoil HOW FILE... does something to files in the
  # temporary folder: full (every later write fails), empty, shut (can't be
  # opened), dark (can't be read), or, for said, what stands there of this call: cut (the
  # first mark and half a warning), headless (a warning and the last mark), old (nothing,
  # only what earlier calls left). $OVER is the script's process.
  { echo '#!/bin/sh'; echo 'how=$1; shift'; echo "for t in $work/case/niwa-over.*; do for f; do f=\$t/\$f"
    echo "case \$how in full) $tools/ln -sfn /dev/full \$f ;; empty) : >\$f ;; shut) : >>\$f; $tools/chmod 444 \$f ;;"
    echo "dark) $tools/chmod 222 \$f ;;"
    echo "*) was=\$($tools/sed '\$d' \$f; echo x); was=\${was%x}; mark=\$($tools/tail -n 1 \$f); $tools/rm -f \"\${f:?}\""
    echo "case \$how in cut) printf '%s\\nwarning: a run was' \"\$mark\" ;; old) printf %s \"\$was\" ;;"
    echo "headless) printf 'warning: a run was left out\\n== %s %s\\n' \"\$OVER\" \"\${mark#. }\" ;; esac >\$f ;; esac"
    echo 'done; done'; } | standin "$work/spoil"
  # when PROGRAM PATTERN CODE: CODE runs first in each call whose arguments match PATTERN.
  when() { its "$1" "case \"\$*\" in $2) $3 ;; esac; exec \$real \"\$@\""; }
  no_room="$work/spoil full err said"
  # The search for the session's questions has two greps, -lF and -LE. The one that $2 names
  # leaves out what's in the session named other, says $3 and ends with $1.
  leaves_out() { when grep "\"$2 \"*" "\$real \"\$@\" | $tools/grep -v /other/; [ -z \"$3\" ] || echo \"$3\" >&2; exit $1"; }
  cut_short() { asks other; echo '{' >"$asked"; }
  folder_full="$unsure the temporary folder can't be written to"
  unsearched="$unsure koto's runs can't all be searched for its questions"
  if [ -c /dev/full ]; then
    for m in over late last; do
      if [ "$(id -u)" != 0 ]; then
        mode_case "$m" "failed write: a record can't be read, and saying so fails" 2 "$folder_full" \
          'asks other; chmod 000 "$asked"; when jq "\"-Rrn --arg id \"*" "$no_room"'
      fi
      mode_case "$m" "failed write: koto can't say that a run is missing" 2 "$folder_full" \
        'echo "warning: a run was left out" >"$fake/runs.err"; when tail "*" "$no_room"'
      mode_case "$m" "failed write: koto fails, and the folder is full" 2 "$folder_full" 'its_koto "session needed" "$no_room; exit 1"'
      mode_case "$m" "failed write: jq fails, and the folder is full" 2 "$folder_full" 'when jq "*" "$no_room; exit 2"'
    done
    # After a log that ends in half a line koto isn't asked anything more, or it changes that log.
    for m in over late last; do
      mode_case "$m" "failed write: koto's message about half a line is lost" 2 "$folder_full" 'its_koto none :
        { echo "#!/bin/sh"; echo "[ ! -e $work/case/lost ] || echo \"\$*\" >>$work/case/more"
          echo "$stand/koto \"\$@\"; rc=\$?"
          echo "case \"\$1 \$2\" in \"session origin\") echo \"warning: truncated final line\" >&2; $no_room; : >$work/case/lost ;; esac; exit \$rc"
        } | standin "$work/min/koto"'
      [ -e "$work/case/lost" ] || fail "koto wasn't asked"
      [ ! -e "$work/case/more" ] || fail "koto was asked more after that: $(cat "$work/case/more")"
    done
    late "failed write: git can't say that it left out a branch" 2 "$folder_full" \
      'when git "*for-each-ref*" "echo \"warning: ignoring broken ref\" >&2; $no_room"'
    # mv runs between two of those programs. Nothing reads /dev/full then, which has no end.
    for f in err said; do
      mode_case last "failed write: only $f finds no room" 2 "$folder_full" 'when mv "*" "$work/spoil full $f"'
    done
  fi
  mode_case last "failed write: the first mark is missing" 2 "$folder_full" 'when tail "*" "$work/spoil empty said"'
  mode_case last "failed write: only the first mark is missing" 2 "$folder_full" 'when jq "-rs?def?queued*" "OVER=\$PPID $work/spoil headless said"'
  # The job's record is read last, so no later call can find what's missing there.
  mode_case last "failed write: only the last mark is missing" 2 "$folder_full" 'when jq "-rs?def?queued*" "$work/spoil cut said"'
  mode_case last "failed write: only what earlier calls left is there" 2 "$folder_full" 'when tail "*" "$work/spoil old said"'
  # A shell whose printf loses koto's words and ends well. Only bash can be given one, so it's
  # the bash that runs this test, whatever shell the other cases have.
  echo 'printf() { case "$*" in *"truncated final line"*) ;; *) builtin printf "$@" ;; esac; }' >"$work/lie"
  { echo "#!/bin/sh"; echo "BASH_ENV=$work/lie exec \"$BASH\" \"\$@\""; } | standin "$work/lies"
  if [ -z "$("$work/lies" -c 'printf "truncated final line"' 2>/dev/null)" ]; then
    honest=$shell
    for c in echo printf; do
      shell=$work/lies
      mode_case last "failed write: koto's words are lost on their way to err, by $c" 2 "$folder_full" \
        "its_koto 'decisions open' '$c \"warning: truncated final line\" >&2'"
      shell=$honest
    done
  else
    fail "this bash can't be given another printf, so some cases are missing"
  fi
  # A program can't write beyond the first 1,024 bytes of a file, as where a disk block is
  # full and there's no other. What koto says at the end of a look still finds room.
  no_block='its_koto "decisions open" "(trap \"\" 25; ulimit -f 2; echo \"warning: truncated final line\" >&2)"'
  mode_case last "failed write: koto's words at the end of a disk block" 2 "$unsure one of koto's logs on this machine ends in half a line" "$no_block"
  mode_case last "failed write: koto's words at the end of a disk block, after many others" 2 "$unsure one of koto's logs on this machine ends in half a line" \
    "$no_block"'
      { echo "#!/bin/sh"; echo "printf \"warning: %01100d\\n\" 0 >&2; exec $tools/jq \"\$@\""; } | standin "$work/min/jq"'
  if [ "$(id -u)" != 0 ]; then
    # The second run was brought here from another machine, and the count of the first
    # one's log is still there.
    for f in out said err; do
      name="runs: failed write: $f can't be opened, and grep said something"
      start
      edit "$fake/runs" '.sessions += [{id: "run_a"}, {id: "run_b"}]'
      runlog run_a x "done" "{}"
      runlog run_b x "done" "{}"
      echo '{"type": "session_imported", "payload": {"from_workspace": "/elsewhere"}}' >>"$log"
      handed_over anchor-x run_a run_b
      when grep "*session_imported*run_a.state.jsonl*" "\$real \"\$@\"; s=\$?; $work/spoil shut $f; echo warning: made up >&2; exit \$s"
      run over.sh runs
      handed=
      if [ "$f" = err ]; then expect 2 "$folder_full"; else expect 2 "$unsure the log of this session's koto run run_a can't be read"; fi
    done
  fi
  if [ "$(id -u)" != 0 ]; then
    mode_case last "failed write: what a program said can't be read back" 2 "$folder_full" 'when tail "*" "$work/spoil dark said"'
    # find runs right after a wc that said something, and before its words are cleared.
    mode_case last "failed write: the last program's words can't be cleared" 2 "$folder_full" \
      'when wc "*" "echo \"warning: made up\" >&2"
        { echo "#!/bin/sh"; echo "for f in $work/case/niwa-over.*/err; do [ ! -s \"\$f\" ] || { $tools/chmod 444 \"\$f\"; : >$work/case/shut; }; done"
          echo "exec $tools/find \"\$@\""; } | standin "$work/min/find"'
    [ -e "$work/case/shut" ] || fail "there were no words"
  fi
  # macOS's find may end with 0 although its grep didn't, and macOS's grep may end with 0
  # although it couldn't read a file. Then what they say counts.
  for m in over late last; do
    mode_case "$m" "failed write: grep leaves out a record, and only its status says so" 2 "$unsearched" 'asks other; leaves_out 2 -lF ""'
    mode_case "$m" "failed write: the grep for records cut off does the same" 2 "$unsearched" 'cut_short; leaves_out 2 -LE ""'
    mode_case "$m" "failed write: grep leaves out a record and says so, and find ends well" 2 "$unsearched" \
      'asks other; leaves_out 2 -lF "grep: write error"; rm "$work/min/find"; { echo "#!/bin/sh"; echo "$tools/find \"\$@\"; exit 0"; } | standin "$work/min/find"'
    mode_case "$m" "failed write: grep can't read a record, says so and ends well" 2 "$unsearched" 'asks other; leaves_out 0 -lF "grep: other: Permission denied"'
    mode_case "$m" "failed write: none, and grep finds nothing in some of the records" 0 "finished:" 'log_of other; leaves_out 1 -lF ""'
    # Where a warning didn't keep the session, it still doesn't: one for each way the
    # programs are called. What find says, and what git says about branches, does count.
    for t in jq git wc tail; do
      case $t in git) only="*symbolic-ref*" ;; *) only="*" ;; esac
      mode_case "$m" "a harmless warning of $t's" 0 "finished:" 'when "$t" "$only" "echo \"warning: made up\" >&2"'
    done
    mode_case "$m" "a harmless warning of jq's without a line end" 0 "finished:" 'when jq "*" "printf \"warning: made up\" >&2"'
    mode_case "$m" "a harmless warning of jq's that's only an empty line" 0 "finished:" 'when jq "*" "echo >&2"'
    [ "$m" = late ] || for c in origin word needed version; do
      mode_case "$m" "a harmless warning of koto's at $c" 0 "finished:" 'echo "warning: made up" >"$fake/$c.err"'
    done
  done
  for t in jq grep tail needed; do
    name="runs: a warning of $t's"
    start
    edit "$fake/runs" '.sessions += [{id: "run_a"}]'
    runlog run_a x "done" "{}"
    handed_over anchor-x run_a
    case $t in
    needed) echo "warning: made up" >"$fake/needed.err" ;;
    *) when "$t" "*" "echo 'warning: made up' >&2" ;;
    esac
    run over.sh runs
    handed=
    case $t in
    grep) expect 2 "$unsure the log of this session's koto run anchor-x can't be read" ;;
    *) expect 0 "no koto run needs it" ;;
    esac
  done
  # A program whose words a full disk swallowed, although it ends well. Only what goes
  # straight into a file is lost: what this shell takes from a pipe is still there.
  # also PROGRAM PATTERN CODE: like when, and the stand-ins that are there stay. One that
  # the shell can't read would keep every session.
  also() {
    [ "$path" = "$work/min" ] || without "$1"
    printf '#!/bin/sh\nreal=%s\ncase "$*" in %s) %s ;; esac\nexec $real "$@"\n' "$tools/$1" "$2" "$3" | standin "$work/min/$1"
    sh -n "$work/min/$1"
  }
  gone_words='[ ! -f /dev/stdout ] || exit 0'
  # only FILTER: what FILTER leaves of it reaches the file.
  only() { echo "[ ! -f /dev/stdout ] || { \$real \"\$@\" | $tools/$1; exit 0; }"; }
  no_script="$unsure the session's transcript can't be read"
  honest_only=$("$work/lies" -c 'printf "truncated final line"' 2>/dev/null)
  for m in over late last; do
    mode_case "$m" "lost words: none, and all of these programs are stand-ins" 0 "finished:" \
      "$child$ran"'log_of other; for t in tail wc grep find jq; do also "$t" "*" "[ -f /dev/stdout ] || :"; done'
    mode_case "$m" "lost words: grep finds a question" 2 "$not a question" 'asks other; also grep "-lF*" "$(only "grep -v /other/")"'
    mode_case "$m" "lost words: grep finds a question cut off" 2 "$unsure" 'cut_short; also grep "-LE*" "$(only "grep -v /other/")"'
    mode_case "$m" "lost words: the last line of the transcript" 2 "$no_script" \
      'line assistant 2026-01-02T11:30:00.000Z "{isApiErrorMessage: true, error: \"rate_limit\", message: {stop_reason: \"stop_sequence\"}}" >>"$script"; also tail "-c?1048576?*" "$(only "grep -v rate_limit")"'
    mode_case "$m" "lost words: a session that it started, cut in its instance's name" 2 "$unsure it isn't known what became of a session that it started" \
      "$child$ran"'mkdir "$root/other"; also jq "*parent_session.id*" "[ ! -f /dev/stdout ] || { all=\$(\$real \"\$@\"); printf %s \"\${all%??}\"; exit 0; }"'
    mode_case "$m" "lost words: all of koto's logs" 2 "$some_log" 'cut_log somebody; also find "*-size?+0?-print" "$gone_words"; also tail "-q?-c?1?*" "$gone_words"'
    unasked
    mode_case "$m" "lost words: all but one of koto's logs" 2 "$some_log" \
      'cut_log somebody; also find "*-size?+0?-print" "$(only "head -n 1")"; also tail "-q?-c?1?*" "[ ! -f /dev/stdout ] || { echo; exit 0; }"'
    unasked
    mode_case "$m" "lost words: how many logs there are" 2 "$some_log" 'log_of other; also find "*-size?+0?-print" "$(only "head -n 1")"'
    unasked
    mode_case "$m" "lost words: a link among its helpers' files" 2 "$unsure the session's transcripts can't be searched" \
      'removed r9; edit "$copies" ".accepted = []"; word_says; helper; ln -s "$home/x" "${helper%/*}/b.jsonl"; also find "*!?-type?f*" "$gone_words"'
    # The last of two results of its run names something that's still to be done.
    owing='auto; { cat "$log"; jq -c "select(.type == \"transitioned\") | .payload.from = .payload.to" "$log" | tail -n 1; } >"$work/log"
      jq -nc "{type: \"request_store.result\", payload: {result: {payload: {pr: \"https://github.com/example/alpha/pull/5\", todo: \"x\"}}}}" >>"$work/log"; cat "$work/log" >"$log"'
    mode_case "$m" "lost words: the last result of its koto run" 2 "$unsure the log of this session's koto run r1 can't be read" \
      "$owing; "'also grep "*request_store*" "$(only "head -n 3")"'
    mode_case "$m" "lost words: the second branch of an earlier run" 2 "$unsure the log of this session's koto run" \
      'auto; on_branch r1 later; first done_blocked "{}" later; on_branch r2 work; also grep "*variable_captured*r2.state.jsonl*" "$(only "head -n 1")"'
    # A grep that couldn't read one of its two files, said so, and answers for the other. The
    # second one got as far as the first line.
    for upto in 0 1; do
      mode_case "$m" "lost words: grep can't read one of its files, and ends well after $upto lines of it" 2 "$unsure the log of this session's koto run r2 can't be read" \
        'auto; on_branch r1 later; first done_blocked "{}" later; on_branch r2 work
          also grep "*variable_captured*r2.state.jsonl*" "echo \"grep: \$3: Input/output error\" >&2; \$real \"\$1\" \"\$2\" \"\$3\" | $tools/head -n $upto; \$real \"\$1\" \"\$2\" \"\$4\"; exit 0"'
    done
    # A shell with something left over from an earlier write. Only bash can be given one.
    if [ -z "$honest_only" ]; then
      echo 'printf() { case "$1:${2-}" in %.8s:4*) builtin printf "x%.8s" "$2" ;; *) builtin printf "$@" ;; esac; }' >"$work/lie"
      honest=$shell
      shell=$work/lies
      mode_case "$m" "lost words: the job folder of a session that it started" 2 "$unsure it isn't known what became of a session that it started" \
        "$child$ran"'mkdir "$home/.claude/jobs/44444444"'
      shell=$honest
    fi
  done
  mode_case last "lost words: how long its other transcript is" 2 "$no_script" \
    'mkdir "$home/.claude/projects/q"; cp "$script" "$home/.claude/projects/q/$W.jsonl"; touch -t 202001010000 "$home/.claude/projects/q/$W.jsonl"
      its_koto "decisions open" "echo \"{}\" >>$home/.claude/projects/q/$W.jsonl"; also wc "-c?$home/.claude/projects/*" "$(only "head -n 1")"'
  # A mv that ends well and moves nothing, where a file of that name is there already: the
  # list of the session, run or repository before.
  # lies NAME: the stand-in for it, for the file $tmp/NAME.
  lies() { also mv "*/out?*/$1" '[ ! -e "$2" ] || { : >"$HOME/mv-lied"; exit 0; }'; }
  lied() { [ -e "$home/mv-lied" ] || fail "mv never lied"; }
  # two_in_one: its instance has a second session, $C, with a job folder of its own.
  two_in_one() {
    sibling twin "$C"
    jq --arg i "$C" '.session_id = $i | .dispatch_id = $i | .session_name = "worker_second"' "$sess" >"$root/.niwa/sessions/$C.json"
    jq --arg i "$C" '.session_id = $i | .dispatch_id = $i | .session_name = "worker_second"' "$launch" >"$root/.niwa-launch/$C.json"
    touch -t 202601021100 "$root/.niwa/sessions/$C.json"
    ids="$W $C"
  }
  # both_read: the owner answered each of them, and both answers are cited.
  both_read() {
    asks "$O"
    answers 2026-01-02T11:00:00Z
    asks "anchor-$C" person:owner "$C"
    answers 2026-01-02T11:00:00Z
    word_says 000000000009
    edit "$fake/word" '.decisions[1].decision.evidence = .decisions[0].decision.evidence'
  }
  for m in over late last; do
    # What the second session has must keep both. In each of these, mv lies at one file.
    mode_case "$m" "two sessions, and nothing speaks against either" 0 "finished:" 'two_in_one; both_read'
    while IFS='|' read -r lies_at truth instead change_it; do
      mode_case "$m" "the second session: $truth" 2 "$truth" "two_in_one; $change_it"
      mode_case "$m" "the same, and mv lies at $lies_at" 2 "$unsure $instead" "two_in_one; $change_it; lies $lies_at"
      lied
    done <<'EOF'
started|couldn't check: it isn't known what became of a session that it started|niwa's record of which session started which can't be read|jq -nc --arg w "$C" --arg c "$A" "{session_id: \$c, instance: \"other\", parent_session: {id: \$w, source: \"observed\"}}" >"$root/.niwa-lineage/$A.json"; echo "{}" >"$home/.claude/projects/p/$A.jsonl"; mkdir "$root/other"
tail|not finished: its last turn didn't come to an end|the session's transcript can't be read|sed "s/end_turn/tool_use/" "$script" >"$home/.claude/projects/p/$C.jsonl"
all-names|kept:|the temporary folder can't be written to|both_read; echo "anchor-$C" >"$runs_away"
questions|not finished:|its question records can't be fully read|asks "anchor-$C" person:owner "$C"
raised|not finished: a question that waits on it|koto's records of who a question is for can't all be read|asks "anchor-$B" "session:anchor-$C" "$B"
readdressed|not finished: a question it passed on|koto's records of who a question is for can't all be read|asks "anchor-$B" person:owner "$B"; passes "anchor-$C" "$C" "anchor-$B"
sent|not finished: a question it passed on|koto's records of who a question is for can't all be read|asks "anchor-$B" person:owner "$B"; passes "anchor-$C" "$C" "anchor-$B"
EOF
    # The first request was closed, and the second one wasn't.
    for file in counts files; do
      mode_case "$m" "the second session's request is open" 2 "$not" 'two_in_one; request closed'
      mode_case "$m" "the same, and mv lies at $file" 2 "$unsure koto's requests can't be searched" "two_in_one; request closed; lies $file"
      lied
    done
    # One session, and several runs. The second copy came from the instance, and find names
    # the first one first.
    sorted='also find "*imported-from*" "\$real \"\$@\" | $tools/sort; exit 0"'
    mode_case "$m" "the second of two copies came from here" 2 "$copied" "copy a q1; copy b q2 \"\$inst\"; $sorted"
    for file in imports folders; do
      mode_case "$m" "the same, and mv lies at $file" 2 "$unsure can't read" "copy a q1; copy b q2 \"\$inst\"; $sorted; lies $file"
      lied
    done
    # A question for a run that has since been moved aside; the one that has its name now is newer.
    aside='in_unit mine_r1.sub; begun mine_r1.sub 2026-01-02T09:00:00Z; asks "anchor-$C" session:mine.sub "$C"; begun mine.sub 2026-01-02T10:45:00Z'
    mode_case "$m" "a question for a run that was moved aside, and mv lies at first" 2 "$unsure koto's log of a run that a question may wait on can't be read" "$aside; lies first"
    lied
  done
  # The last question: the second session has a new run in its job folder.
  fresh='two_in_one; handed_over anchor-x; jq -c ".sessions = [{id: \"second_job_run\"}]" "$fake/runs" >"$fake/runs.in-${C%%-*}"; runlog second_job_run x "done" "{}"'
  mode_case runs "the second session has a new run" 2 "$not it has a koto run that wasn't there during the last look" "$fresh"
  for file in job-list job-names; do
    mode_case runs "the same, and mv lies at $file" 2 "$unsure koto's list of the runs in its job folder can't be read" "$fresh; lies $file"
    lied
  done
  handed=
  # automatic.sh has the function from over.sh, which reads it in.
  mode_case late "two sessions by the automatic rule" 0 "finished:" 'two_in_one; auto'
  for file in list runs; do
    mode_case late "the same, and mv lies at $file" 2 "$unsure koto's list of this session's runs can't be read" "two_in_one; auto; lies $file"
    lied
  done
  # Two repositories: the branch of the second one has an open pull request.
  beta='auto; cp -R "$inst/public/alpha" "$inst/public/beta"
    g=$tools/git; $g -C "$inst/public/beta" branch -m work other; $g -C "$inst/public/beta" remote set-url origin https://github.com/example/beta.git
    without gh; { echo "#!/bin/sh"; echo "case \$* in *{r0:*) exec $stand/gh \"\$@\" ;; esac"
      echo "case \$* in *\\\"other\\\"*) n=\"{\\\"number\\\":7}\" ;; *) n= ;; esac"
      echo "echo \"{\\\"data\\\":{\\\"b0\\\":{\\\"open\\\":{\\\"nodes\\\":[]},\\\"merged\\\":{\\\"nodes\\\":[]}},\\\"b1\\\":{\\\"open\\\":{\\\"nodes\\\":[\$n]},\\\"merged\\\":{\\\"nodes\\\":[]}}}}\""; } | standin "$work/min/gh"'
  late "the second repository has an open pull request" 2 "$not pull request #7 is still open" "$beta"
  late "the same, and mv lies at names" 2 "$unsure the branches of one of its repositories can't be read" "$beta; lies names"
  lied
  # The other lists. Both sessions are finished, but the second one's list isn't known.
  no_runs="koto's list of this session's runs can't be read"
  for m in over late last; do
    for file in run-list run-names sought; do
      mode_case "$m" "two sessions, and mv lies at $file" 2 "$unsure $no_runs" "two_in_one; both_read; lies $file"
      lied
    done
    for file in its-list beside; do
      mode_case "$m" "two sessions, and mv lies at $file" 2 "$unsure koto can't list the runs of the session that started it" \
        "two_in_one; both_read; in_starters_unit near; lies $file"
      lied
    done
    mode_case "$m" "two sessions, and mv lies at history" 2 "$unsure koto can't say what became of a question it asked" 'two_in_one; both_read; lies history'
    lied
  done
  # The same six lists, where the second session has to stay. What keeps it came between the
  # two looks: in_between CODE runs once, when the second one's transcript is read.
  in_between() {
    printf '%s\n' "PATH=$tools" "HOME=$home" "$1" >"$work/case/between.sh"
    also tail "*$C.jsonl*" "[ -e \"\$HOME/between\" ] || { : >\"\$HOME/between\"; $shell $work/case/between.sh; }"
  }
  came_between() { [ -e "$home/between" ] || fail "nothing came between the two"; }
  # koto lists one more run, late-one, in the instance, and it asked the owner something.
  new_run='two_in_one; both_read; asks late-one person:owner "$B"; jq -c ".sessions += [{id: \"late-one\"}]" "$fake/runs" >"$work/case/more"
    in_between "mv $work/case/more $fake/runs"'
  # The same in the instance of the session that started both, and the run went on elsewhere.
  new_beside='two_in_one; both_read; in_starters_unit near; log_of late-one; echo late-one >"$runs_away"
    jq -c ".sessions += [{id: \"late-one\"}]" "$fake/runs.in-boss" >"$work/case/more"; in_between "mv $work/case/more $fake/runs.in-boss"'
  for m in over late last; do
    mode_case "$m" "a run came between two sessions" 2 "$not" "$new_run"
    came_between
    for file in run-list run-names; do
      mode_case "$m" "a run came between two sessions, and mv lies at $file" 2 "$unsure $no_runs" "$new_run; lies $file"
      came_between
      lied
    done
    mode_case "$m" "a run of their starter's came between two sessions" 2 "kept: a koto run of its, or of the session that started it, was continued" "$new_beside"
    came_between
    mode_case "$m" "a run of their starter's came between two sessions, and mv lies at its-list" 2 \
      "$unsure koto can't list the runs of the session that started it" "$new_beside; lies its-list"
    came_between
    lied
  done
  # A repository came between them, deeper than the look for branches goes.
  new_clone='two_in_one; auto; mkdir -p "$work/case/deep/c"; cp -R "$inst/public/alpha" "$work/case/deep/c/d"; in_between "mv $work/case/deep $inst/public/deep"'
  late "a repository came between two sessions" 2 "$unsure a repository in its instance lies deeper than this looks" "$new_clone"
  came_between
  late "a repository came between two sessions, and mv lies at gits" 2 "$unsure its instance can't all be searched for repositories" "$new_clone; lies gits"
  came_between
  lied
  # Two repositories, and nothing in between. The branches are read twice and compared.
  late "the second repository's branch, and mv lies at refs" 2 "$unsure the branches of one of its repositories can't be read" "$beta; lies refs"
  lied
  second_remote="$beta"'; $g -C "$inst/public/beta" branch -D other >/dev/null 2>&1; $g -C "$inst/public/beta" remote add another https://github.com/example/other.git'
  late "the second repository has another remote" 2 "$unsure one of its repositories has another remote than origin" "$second_remote"
  late "the second repository has another remote, and mv lies at remotes" 2 "$unsure one of its repositories doesn't say where it comes from" "$second_remote; lies remotes"
  lied
  # Those that automatic.sh asks for, a second time for the second session.
  mode_case late "two sessions, and mv lies at remotes" 2 "$unsure one of its repositories doesn't say where it comes from" 'two_in_one; auto; lies remotes'
  lied
  mode_case late "two sessions, and mv lies at gits" 2 "$unsure its instance can't all be searched for repositories" 'two_in_one; auto; lies gits'
  lied
  mode_case late "two sessions, and mv lies at refs" 2 "$unsure the branches of one of its repositories can't be read" 'two_in_one; auto; lies refs'
  lied
  cant='echo "grep: made up: Input/output error" >&2'
  # A grep that says there's none, although there is, and has no word about it.
  # says_none PATTERN ANSWER: the stand-in for it, for the calls that PATTERN names.
  says_none() { also grep "$1" ": >\"\$HOME/grep-lied\"; ${2:+$2; }exit 1"; }
  grep_lied() { [ -e "$home/grep-lied" ] || fail "grep never lied"; }
  # A count of none for each file, and for each of koto's requests, of which there's one.
  none_counted='echo 0; [ $# -lt 4 ] || echo 0'
  none_named='echo "$5/r1/request.jsonl:0"; [ $# -lt 6 ] || echo "$6:0"'
  # warned PATTERN: grep answers rightly, says that it couldn't read a file, and ends with 0.
  warned() { also grep "$1" "\$real \"\$@\"; echo \"grep: made up: Permission denied\" >&2; : >\"\$HOME/grep-lied\"; exit 0"; }
  # many_records: so many of them that find starts grep at least three times. $middle is
  # one that the second of these starts gets. How many are needed depends on the system, and
  # on the length of the run's name.
  many_records() {
    r=many-0123456789012345678901234567890123456789012345678901234567890123456789
    log_of "$r"
    records=$home/.koto/sessions/$r/ctx/koto/decisions
    mkdir -p "$records"
    goes=0
    i=0
    while [ "$goes" -lt 3 ] && [ "$i" -lt 40000 ]; do
      upto=$((i + 3000))
      while [ "$i" -lt "$upto" ]; do
        i=$((i + 1))
        echo '{"v":1,"kind":"judgment"}' >"$records/$((100000000000 + i))"
      done
      find -L "$home/.koto/sessions" -maxdepth 5 -path '*/ctx/koto/decisions/[0-9]*' -exec sh -c 'shift $(($# / 2)); printf "%s\n" "$1"' sh {} + >"$work/goes"
      goes=$(($(wc -l <"$work/goes")))
    done
    [ "$goes" -ge 3 ] || fail "only $goes starts"
    middle=$(sed -n 2p "$work/goes")
  }
  # ask_middle: that one is a question of the session's.
  ask_middle() {
    r=${middle%/ctx/koto/decisions/*}
    asks "${r##*/}"
    mv "$asked" "$middle"
  }
  # in_the_middle FLAG CODE: CODE runs in that start of the grep with FLAG.
  in_the_middle() {
    also grep "\"$1 \"*" "echo x >>\"\$HOME/starts\"; case \" \$* \" in *\" $middle \"*) $tools/wc -l <\"\$HOME/starts\" >\"\$HOME/grep-lied\"; $2 ;; esac"
  }
  # There was a start before it and one after it.
  was_middle() {
    grep_lied
    n=$(($(cat "$home/grep-lied")))
    [ "$n" -gt 1 ] && [ "$n" -lt "$(($(wc -l <"$home/starts")))" ] || fail "it was start $n of $(($(wc -l <"$home/starts")))"
  }
  r1_unread="$unsure the log of this session's koto run r1 can't be read"
  no_requests="$unsure koto's requests can't be searched"
  for m in over late last; do
    mode_case "$m" "a grep says none: a waiting message older than the word" 2 "$no_script" \
      'queue 2026-01-02T11:10:00.000Z enqueue; says_none "-cF*queue*" "$none_counted"'
    grep_lied
    mode_case "$m" "a grep says none: a waiting message, and none is counted at all" 2 "$no_script" \
      'queue 2026-01-02T11:10:00.000Z enqueue; says_none "-cF*queue*" ""'
    grep_lied
    mode_case "$m" "a grep can't read all: whether a message waits" 2 "$no_script" 'warned "-cF*queue*"'
    grep_lied
    mode_case "$m" "a grep says none: an imported run" 2 "$r1_unread" \
      'one_run word; echo "$imported" >>"$log"; says_none "-cE*imported*r1.state*" "$none_counted"'
    grep_lied
    mode_case "$m" "a grep can't read all: whether a run was imported" 2 "$r1_unread" 'one_run word; warned "-cE*imported*r1.state*"'
    grep_lied
    mode_case "$m" "a grep says none: whether the last run is outside" 2 "$unsure" \
      'log_of anchor-x; mkdir -p "$home/.koto/sessions/r1/ctx/koto/links/held-by"; : >"$home/.koto/sessions/r1/ctx/koto/links/held-by/anchor-$W"; says_none "-xF*" ""'
    grep_lied
    # The session's questions, among so many records that grep is started several times.
    mode_case "$m" "many records, and none is a question" 0 "finished:" 'many_records; in_the_middle -lF ":"'
    was_middle
    mode_case "$m" "many records and a question" 2 "$not a question" 'many_records; ask_middle'
    mode_case "$m" "a grep says none: a question among many records" 2 "$unsearched" 'many_records; ask_middle; in_the_middle -lF "exit 1"'
    was_middle
    mode_case "$m" "a grep says none: a question cut off among many records" 2 "$unsearched" \
      'many_records; echo "{" >"$middle"; in_the_middle -LE "exit 1"'
    was_middle
    for which in -lF -LE; do
      mode_case "$m" "a grep can't read all: one of many records, $which" 2 "$unsearched" \
        'many_records; in_the_middle $which "\$real \"\$@\"; echo \"grep: made up: Permission denied\" >&2; exit 0"'
      was_middle
      mode_case "$m" "a grep ends with 2 and says nothing: one of many records, $which" 2 "$unsearched" \
        'many_records; in_the_middle $which "\$real \"\$@\"; exit 2"'
      was_middle
    done
    if [ "$(id -u)" != 0 ]; then
      mode_case "$m" "one of many records can't be read" 2 "$unsearched" 'many_records; chmod 0 "$middle"'
    fi
    mode_case "$m" "a grep says none: a question, and one start" 2 "$unsearched" 'asks other; says_none "-lF*sought*" ""'
    grep_lied
    # What koto's requests say. With the line automatic nobody else has to vouch for it.
    mode_case "$m" "a grep says none: only a closed request" 2 "" 'request closed; says_none "-rcF*" "$none_named"'
    grep_lied
    mode_case "$m" "a grep can't read all: koto's requests" 2 "$no_requests" 'request closed; warned "-rcF*"'
    grep_lied
    for how in 'open ".legs.work |= (.result = null | .disposition = \"open\")"' 'closed ".legs.work.result.status = \"failure\""'; do
      mode_case "$m" "automatic, and its request isn't well: ${how%% *}" 2 "$not its koto request" "request $how; auto"
      mode_case "$m" "a grep says none: automatic, and its request isn't well: ${how%% *}" 2 "$no_requests" \
        "request $how; auto"'; says_none "-rcF*" "$none_named"'
      grep_lied
    done
  done
  # macOS's grep passes over a folder that isn't there, or a link that points nowhere, if it
  # only looks for files of one name: it has no word about it and ends with 0.
  # skips_missing [away]: the stand-in for it. With away, the folder goes away right before.
  skips_missing() {
    also grep "-rcF*" "${1:+$tools/mv \"\$5\" \"\$HOME/requests-away\";} [ -d \"\$5\" ] || { : >\"\$HOME/grep-lied\"; exec \$real -cHF -- \"\$4\" \"\$6\"; }"
  }
  # Does the grep here follow a link to a folder that it's told to search? GNU's does, macOS's
  # doesn't. It's asked once, as over.sh asks it. After any other answer than these two, no
  # answer of over.sh is right.
  mkdir -p "$work/follow/there/r1"
  echo asked >"$work/follow/there/r1/request.jsonl"
  echo asked >"$work/follow/request.jsonl"
  ln -s there "$work/follow/link"
  followed="$work/follow/link/r1/request.jsonl:1
"
  own_file="$work/follow/request.jsonl:1
status 0"
  linked=$(grep -rcF --include=request.jsonl -- asked "$work/follow/link" "$work/follow/request.jsonl" 2>&1; echo "status $?")
  case $linked in
  "$followed$own_file") linked="$not its koto request" ;;
  "$own_file") linked=$no_requests ;;
  *) linked="none, because grep's own answer about a link isn't clear: $linked" ;;
  esac
  for m in over late last; do
    for how in 'open ".legs.work |= (.result = null | .disposition = \"open\")"' 'closed ".legs.work.result.status = \"failure\""'; do
      mode_case "$m" "koto's requests are a link that points nowhere: ${how%% *}" 2 "$no_requests" \
        "request $how; auto"'; mv "$home/.koto/requests" "$home/requests-away"; ln -s "$home/nowhere" "$home/.koto/requests"; skips_missing'
      mode_case "$m" "koto's requests go away during the search: ${how%% *}" 2 "$no_requests" \
        "request $how; auto"'; skips_missing away'
      grep_lied
      # A link to a folder that's there: grep follows it, or the number of files is wrong.
      mode_case "$m" "koto's requests are a link to a folder: ${how%% *}" 2 "$linked" \
        "request $how; auto"'; mv "$home/.koto/requests" "$home/requests-away"; ln -s "$home/requests-away" "$home/.koto/requests"'
      mode_case "$m" "koto's requests are a link to a folder, and grep doesn't follow it: ${how%% *}" 2 "$no_requests" \
        "request $how; auto"'; mv "$home/.koto/requests" "$home/requests-away"; ln -s "$home/requests-away" "$home/.koto/requests"
        also grep "-rcF*" ": >\"\$HOME/grep-lied\"; exec \$real -cHF -- \"\$4\" \"\$6\""'
      grep_lied
    done
  done
  # The folder of koto's runs, or what it's a link to, goes away right before one of the
  # searches in it, for good or until right after it. find takes a link that points nowhere
  # for a file, and ends well, unless there's a slash behind it.
  # runs_away_at DEPTH folder|link [back]: the stand-in for the find with that -maxdepth.
  runs_away_at() {
    runs_in_link "$2"
    also find "-L*-maxdepth?$1?*" "$tools/mv \"\$HOME/$runs_there\" \"\$HOME/runs-away\"; \$real \"\$@\"; s=\$?; : >\"\$HOME/find-asked\"
      ${3:+$tools/mv \"\$HOME/runs-away\" \"\$HOME/$runs_there\";} exit \$s"
  }
  runs_in_link() {
    runs_there=.koto/sessions
    [ "$1" = link ] || return 0
    runs_there=runs-there
    mv "$home/.koto/sessions" "$home/runs-there"
    ln -s "$home/runs-there" "$home/.koto/sessions"
  }
  find_asked() { [ -e "$home/find-asked" ] || fail "that find never ran"; }
  cant_ask="$unsure koto can't say whether a koto run that asked the owner something is gone"
  for m in over late last; do
    for how in "folder" "folder back" "link" "link back"; do
      mode_case "$m" "koto's runs go away before the search for copies: $how" 2 "$unsure koto's runs can't all be searched: " "one_run word; copy other r1; runs_away_at 4 $how"
      find_asked
      mode_case "$m" "koto's runs go away before the search for questions: $how" 2 "$unsure koto's runs can't all be searched for its questions" "asks other; runs_away_at 5 $how"
      find_asked
      mode_case "$m" "koto's runs go away before the search for gone runs: $how" 2 "$cant_ask" "removed r9; word_says; runs_away_at 6 $how"
      find_asked
    done
    # find may write two slashes behind the folder. Nothing changes.
    two_slashes='also find "-L*-maxdepth?[456]?*" ": >\"\$HOME/find-asked\"; shift 2; exec \$real -L \"\$HOME/.koto/sessions//\" \"\$@\""'
    mode_case "$m" "two slashes: nothing there" 0 "finished:" "$two_slashes"
    find_asked
    mode_case "$m" "two slashes: a copy of a run of its" 2 "kept: a koto run is a copy" "one_run word; copy other r1; $two_slashes"
    mode_case "$m" "two slashes: a copy that came from its instance" 2 "kept: " "one_run word; copy side x \"\$inst\"; $two_slashes"
    mode_case "$m" "two slashes: a copy of another run" 0 "finished:" "copy side x; $two_slashes"
    mode_case "$m" "two slashes: an open question" 2 "$not a question it asked is still open" "asks other; $two_slashes"
    mode_case "$m" "two slashes: its own question, answered and read" 0 "finished:" "asks \"\$O\"; answers 2026-01-02T11:00:00Z; word_says 000000000009; $two_slashes"
    mode_case "$m" "two slashes: a run that asked is gone" 2 "kept: a koto run that asked the owner something isn't here any more" "removed r9; word_says 000000000009; $two_slashes"
  done
  # The two loops of the shell over that folder: it goes away right after the last program
  # before the loop, and with back it comes back with the first one after it.
  runs_away_after() {
    runs_in_link "$2"
    also find "-L*-maxdepth?$1?*" "\$real \"\$@\"; s=\$?; $tools/mv \"\$HOME/$runs_there\" \"\$HOME/runs-away\"; : >\"\$HOME/find-asked\"; exit \$s"
    [ -n "${3-}" ] || return 0
    for p in stat jq grep; do
      also "$p" "*" "if [ -e \"\$HOME/runs-away\" ]; then $tools/mv \"\$HOME/runs-away\" \"\$HOME/$runs_there\"; fi"
    done
  }
  who_holds="$unsure it can't be read which session holds a koto run"
  its_run="$unsure it holds the koto run r9 outside its instance"
  a_listed_run='asks "$O"; answers 2026-01-02T11:00:00Z; word_says 000000000009; held_by_manager lead; echo lead >"$runs_away"'
  for m in over late last; do
    # Both keep the session while the folder is there.
    mode_case "$m" "koto's runs stay, and it holds one" 2 "$its_run" 'held r9 "$W"'
    mode_case "$m" "koto's runs stay, and one of its starter's is listed" 2 "kept: a koto run of its, or of the session that started it, was continued" "$a_listed_run"
    for how in "folder" "folder back" "link" "link back"; do
      mode_case "$m" "koto's runs go away before the look who holds one: $how" 2 "$who_holds" 'held r9 "$W"; runs_away_after 4 '"$how"
      find_asked
      mode_case "$m" "koto's runs go away before the look at its starter's: $how" 2 "$who_holds" "$a_listed_run; runs_away_after 6 $how"
      find_asked
    done
    mode_case "$m" "there's no koto run at all" 2 "$unsure the log of this session's koto run anchor-x can't be read" 'mv "$home/.koto/sessions" "$home/runs-away"; mkdir "$home/.koto/sessions"'
    mode_case "$m" "a koto run goes away while this looks who holds one" 2 "$who_holds" \
      'one_run word; held r1 "$W"; mkdir "$home/.koto/sessions/z9"; also grep "-xF*" "rmdir \"\$HOME/.koto/sessions/z9\" 2>/dev/null"'
    [ ! -e "$home/.koto/sessions/z9" ] || fail "that run is still there"
  done
  mode_case runs "koto's runs stay, and it holds one" 2 "$its_run" 'handed_over anchor-x; held r9 "$W"'
  for how in "folder" "folder back" "link" "link back"; do
    mode_case runs "koto's runs go away before the look who holds one: $how" 2 "$who_holds" 'handed_over anchor-x; held r9 "$W"; runs_away_after 4 '"$how"
    find_asked
  done
  handed=
  # The mode runs looks for imported runs too.
  for lie in says_none warned; do
    name="runs: a grep isn't right about an imported run: $lie"
    start
    edit "$fake/runs" '.sessions += [{id: "run_a"}]'
    runlog run_a x "done" "{}"
    [ "$lie" = warned ] || echo "$imported" >>"$log"
    handed_over anchor-x run_a
    "$lie" "-cE*imported*run_a.state*" "$none_counted"
    run over.sh runs
    handed=
    expect 2 "$unsure the log of this session's koto run run_a can't be read"
    grep_lied
  done
  # What koto says about half a line, and grep's answer about it. The words are lost with
  # "a call fails" further down.
  for m in over last; do
    for c in origin word; do
      for text in "warning: truncated final line in x" "failed to parse last event line: x"; do
        mode_case "$m" "half a line: koto says it at $c: $text" 2 "$half" 'echo "$text" >"$fake/$c.err"'
        for status in 0 1 2; do
          mode_case "$m" "half a line: koto says it at $c, and grep can't read it, status $status: $text" 2 "$half" \
            'echo "$text" >"$fake/$c.err"; also grep "-*E?truncated*" "$cant; exit $status"'
        done
      done
      mode_case "$m" "half a line: koto says something else at $c" 0 "finished:" 'echo "warning: x" >"$fake/$c.err"'
    done
    mode_case "$m" "half a line: a NUL byte before the words" 2 "$half" \
      'its_koto "session origin" "printf \"a\\000b truncated final line\\n\"; exit 3"'
    mode_case "$m" "half a line: the same, as macOS's grep says it" 2 "$half" \
      'its_koto "session origin" "printf \"a\\000b truncated final line\\n\"; exit 3"; also grep "-*E?truncated*/out*" "echo \"Binary file \$3 matches\"; echo \"truncated final line\"; exit 0"'
    mode_case "$m" "half a line: a NUL byte and other words" 2 "$unsure koto can't say which session" \
      'its_koto "session origin" "printf \"a\\000b\\n\"; exit 3"'
  done
  # unheard NAME STATUS REASON CHANGE LOSS: while the notes are copied CHANGE happens, and
  # LOSS says which programs lose their words.
  unheard() {
    name="before-remove: lost words: $1"
    start
    config=$home/.config/tsukumogami
    log_of "anchor-$M"
    printf '%s\n' "PATH=$tools" "HOME=$home" "$4" >"$work/case/change.sh"
    without cp
    prepare "$5"
    also cp "*.part-*" "\$real \"\$@\" || exit; $shell $work/case/change.sh; exit 0"
    run before-remove.sh
    expect "$2" "$3"
  }
  other_new='mkdir -p "$HOME/.koto/sessions/aa/ctx/koto/decisions"; echo "{\"kind\":\"judgment\",\"subject\":{\"what\":\"x\"}}" >"$HOME/.koto/sessions/aa/ctx/koto/decisions/000000000001"'
  unheard "none, and somebody else's new record" 0 "finished: checked again" "$other_new" 'for t in awk ls cat jq; do also "$t" "*" "[ -f /dev/stdout ] || :"; done'
  unheard "what changed among the records" 2 "$not_read" "$their_undo" 'also awk "*" "$gone_words"'
  unheard "what changed among the records, but for the first" 2 "$not_read" "$other_new; $their_word" 'also awk "*" "$(only "head -n 1")"'
  unheard "the list of the transcripts" 2 "$message_came" 'echo "{\"type\":\"queue-operation\"}" >>"$HOME/.claude/projects/p/'"$W"'.jsonl"' 'also ls "*.jsonl" "$gone_words"'
  unheard "how many messages wait" 2 "$message_came" \
    'jq -c ".inFlight = {queued: 1}" "$HOME/.claude/jobs/11111111/state.json" >"$HOME/new"; cat "$HOME/new" >"$HOME/.claude/jobs/11111111/state.json"' 'also jq "-c?.inFlight.queued?*" "$gone_words"'
  unheard "the list of runs elsewhere" 2 "$away_changed" 'echo x >>"$HOME/.config/tsukumogami/runs-continued-elsewhere"' \
    ': >"$config/runs-continued-elsewhere"; also ls "*/runs-continued-elsewhere" "$gone_words"; also cat "*/runs-continued-elsewhere" "$gone_words"'
  # In a pipe too: these two notes are compared without a word.
  unheard "the notes themselves" 2 "$away_changed" 'echo x >>"$HOME/.config/tsukumogami/runs-continued-elsewhere"' \
    ': >"$config/runs-continued-elsewhere"; also cat "*/.late/*.runs-continued-elsewhere" "exit 0"'
  if [ -z "$honest_only" ]; then
    echo 'printf() { case "$1:${FUNCNAME[1]-main}" in %.8s:main) builtin printf "x%.8s" "$2" ;; *) builtin printf "$@" ;; esac; }' >"$work/lie"
    honest=$shell
    shell=$work/lies
    name="before-remove: lost words: the name of the job folder"
    start
    run before-remove.sh
    expect 0 "finished: checked again, and 1 of its notes copied"
    [ -e "$copy/tmp/note.md" ] || fail "the note isn't in the copy"
    # What has to be read before the command can't be printed, and the command could be.
    for unprinted in "*'    | Which'*:ask_first" "*'Runs that were continued'*" "*'Nothing is recorded yet. With'*" "*'The manager confirms too'*" "*'These record in koto'*" "*'If the session made any other koto run'*"; do
      echo "printf() { case \"\$*:\${FUNCNAME[1]-}\" in $unprinted) return 1 ;; *) builtin printf \"\$@\" ;; esac; }" >"$work/lie"
      name="finished: lost words: $unprinted"
      start
      # The last of them is printed only while some sessions are never searched.
      prepare 'asks "$O"; answers 2026-01-02T11:00:00Z; case $unprinted in *"any other"*) echo other-run >"$runs_away"; echo "$C" >"$nevers" ;; esac'
      run finished.sh worker_one
      refuses "what has to be read first can't be printed, so nothing is recorded and the command to confirm isn't printed"
      case $said in *"finished.sh --as-of"*) fail "prints the command" ;; esac
    done
    shell=$honest
  fi
  # A grep that couldn't read a file to its end, says so, and ends well with what it has.
  # cut_after LINES: as if the file ended after so many lines. The scripts' own file, if
  # there's one, has one line that grep finds.
  cut_after() {
    echo "$cant; own=; for f in \"\$@\"; do case \$f in */niwa-over.*) own=\$f ;; *) cut=\$f ;; esac; done"
    echo "$tools/head -n $1 \"\$cut\" | \$real \"\$1\" \"\$2\"; s=\$?; [ -z \"\$own\" ] || { echo 1; s=0; }; exit ${2-\$s}"
  }
  for m in over late last; do
    # The message waits behind the cut: before it there's none, or one that got its turn.
    for with_status in 1 0; do
      mode_case "$m" "lost words: grep can't read the transcript to its end: $with_status" 2 "$no_script" \
        'upto_line=$(($(wc -l <"$script"))); [ $with_status = 1 ] || { queue 2026-01-02T11:10:00.000Z enqueue; queue 2026-01-02T11:11:00.000Z dequeue; upto_line=$((upto_line + 2)); }
          queue 2026-01-02T11:12:00.000Z enqueue; also grep "*queue-operation*" "$(cut_after "$upto_line")"'
      mode_case "$m" "lost words: grep can't read its run's log to its end: $with_status" 2 "$unsure the log of this session's koto run r1 can't be read" \
        'one_run word; upto_line=$(($(wc -l <"$log"))); echo "$imported" >>"$log"; also grep "-cE*imported*r1.state.jsonl*" "$(cut_after "$upto_line" "$with_status")"'
    done
    mode_case "$m" "lost words: grep can't read a copy's log to its end" 2 "$unsure can't read " \
      'one_run word; copy a q1 /a "$inst"; also grep "*session_imported*koto-a.state.jsonl" "$(cut_after 2)"'
    # The lines, but not their number.
    mode_case "$m" "lost words: grep can't read a copy's log to its end the second time" 2 "$unsure can't read " \
      'one_run word; copy a q1 /a; also grep "-E*session_imported*koto-a.state.jsonl" "$cant"'
    [ "$m" = late ] || mode_case "$m" "lost words: grep can't read what koto said" 2 "$half" \
      'echo "truncated final line" >"$fake/origin.err"; also grep "*truncated*/err*" "$cant; exit 1"'
    mode_case "$m" "lost words: grep says nothing, and all of these are read" 0 "finished:" \
      'one_run word; copy a q1 /a; queue 2026-01-02T11:10:00.000Z enqueue; queue 2026-01-02T11:11:00.000Z dequeue; also grep "*" ":"'
  done
  for with_status in 1 0; do
    name="runs: lost words: grep can't read a run's log to its end: $with_status"
    start
    edit "$fake/runs" '.sessions += [{id: "run_a"}]'
    runlog run_a x "done" "{}"
    upto_line=$(($(wc -l <"$log")))
    echo "$imported" >>"$log"
    handed_over anchor-x run_a
    also grep "-cE*imported*run_a.state.jsonl*" "$(cut_after "$upto_line" "$with_status")"
    run over.sh runs
    handed=
    expect 2 "$unsure the log of this session's koto run run_a can't be read"
  done
  name="runs: lost words: grep can't read a copy's log to its end"
  start
  edit "$fake/runs" '.sessions += [{id: "run_a"}]'
  runlog run_a x "done" "{}"
  copy a q1 /a "$inst"
  handed_over anchor-x run_a
  also grep "*session_imported*koto-a.state.jsonl" "$(cut_after 2)"
  run over.sh runs
  handed=
  expect 2 "$unsure can't read "
  # Its id came onto the list during the copying. Nothing of it is read from then on.
  for how in 'grep "-?F?-e?$W*" "$cant; echo 0; exit 1"' 'grep "-?F?-e?$W*" "$cant; echo 0; exit 0"' \
    'sed "*.after.sessions-never-searched" "echo \"sed: made up: Input/output error\" >&2; exit 0"'; do
    unheard "the list of those never searched can't be read whole: ${how%% *} ${how##* }" 2 "$not_read" "echo $W >>\"\$HOME/.config/tsukumogami/sessions-never-searched\"" \
      "also $how"'; also ls "*$W.jsonl" "! $tools/grep -q $W $nevers || : >$work/case/read"'
    [ ! -e "$work/case/read" ] || fail "read something of the session's"
  done
  unheard "its id on that list, and sed and grep say nothing" 2 "$list_changed" "echo $W >>\"\$HOME/.config/tsukumogami/sessions-never-searched\"" \
    'also grep "*" ":"; also sed "*" ":"; also ls "*$W.jsonl" "! $tools/grep -q $W $nevers || : >$work/case/read"'
  [ ! -e "$work/case/read" ] || fail "read something of the session's"
  # --- The calls that the sweep lets fail, although the answer is yes ---
  # Each of them fails here by itself, and a session that has to stay does. at_once WHEN HOW:
  # the first such call for which WHEN is true prints nothing and ends with 1 (fails) or 0
  # (nothing), or prints half of it.
  at_once() {
    case $2 in
    fails) ends_so="exit 1" ;;
    nothing) ends_so="exit 0" ;;
    half) ends_so="all=\$(\$real \"\$@\"); echo \"\$all\" | $tools/cut -c1-\$((\${#all} / 2)); exit 0" ;;
    esac
    echo "[ -e \"\$HOME/failed\" ] || ! { $1; } || { : >\"\$HOME/failed\"; $ends_so; }"
  }
  it_failed() { [ -e "$home/failed" ] || fail "that call never came"; }
  # fails_and NAME STATUS REASON CHANGE LOSS: like unheard, but CHANGE happens during the last look.
  fails_and() {
    name="before-remove: a call fails: $1"
    start
    config=$home/.config/tsukumogami
    log_of "anchor-$M"
    printf '%s\n' "PATH=$tools" "HOME=$home" "$4" >"$work/case/change.sh"
    its_koto "decisions open" "[ ! -e $work/case/looked ] || $shell $work/case/change.sh; : >$work/case/looked"
    prepare "$5"
    run before-remove.sh
    expect "$2" "$3"
    it_failed
    [ -d "$inst/public/alpha" ] || fail "something of the instance is gone"
  }
  keep_line='echo "keep worker_one" >>"$HOME/.config/tsukumogami/remove-finished-sessions"'
  never_line="echo $W >>\"\$HOME/.config/tsukumogami/sessions-never-searched\""
  # The names are noted right before the first two of these calls.
  names_noted='(set -- "$HOME"/.local/state/tsukumogami/kept-sessions/.late/.*.names; [ -e "$1" ])'
  for how in fails nothing half; do
    # Without the time the last look gets its ordinary three seconds.
    no_clock="also date '*' '$(at_once "$names_noted" "$how")'"
    fails_and "the time for the longer look ($how), and nothing changes" 0 "finished: checked again" ":" "$no_clock"
    [ ! -e "$memory/.late/.long" ] || fail "it had the longer look"
    fails_and "the time for the longer look ($how), and a keep line" 2 "$switch_changed" "$keep_line" "$no_clock"
    fails_and "the time for the longer look ($how), and the starter takes the word back" 2 "$no_time a message or a new record came in" "$their_undo" "$no_clock"
    fails_and "the time for the longer look ($how), and koto takes longer than that" 2 "$no_time" "sleep 5" "delivered; $no_clock"
  done
  for how in fails nothing; do
    # Without its last line, the last look's whole answer still counts.
    no_tail="also tail '-n?1' '$(at_once "$names_noted" "$how")'"
    fails_and "the last look's last line ($how), and nothing changes" 0 "finished: checked again" ":" "$no_tail"
    fails_and "the last look's last line ($how), and a keep line" 2 "$switch_changed" "$keep_line" "$no_tail"
    fails_and "the last look's last line ($how), and the starter takes the word back" 2 "$no_time a message or a new record came in" "$their_undo" "$no_tail"
    fails_and "the last look's last line ($how), and koto takes too long" 2 "" "sleep 12" "$no_tail"
  done
  # The list of those never searched, read three times: at first, after the copying, and after
  # the last question. Whether the session is on it, the looks read by themselves.
  others_on_it='printf "# x\n%s # y\n" "$B" >"$nevers"; '
  for how in nothing half; do
    for nth in 1 2 3; do
      no_sed="also sed '*sessions-never-searched' '$(at_once "echo >>\"\$HOME/seds\"; [ \"\$($tools/wc -l <\"\$HOME/seds\")\" -eq $nth ]" "$how")'"
      fails_and "that list, call $nth ($how), and it isn't on it" 0 "finished: checked again" ":" "$others_on_it$no_sed"
      # Then it stops before the third.
      [ "$nth" = 3 ] || fails_and "that list, call $nth ($how), and it comes onto it during the look" 2 "" "$never_line" "$others_on_it$no_sed"
      unheard "that list, call $nth ($how), and it comes onto it during the copying" 2 "" "$never_line" "$others_on_it$no_sed"
    done
    name="before-remove: a call fails: that list ($how), and it's on it"
    start
    printf '# x\n%s # y\n' "$W" >"$nevers"
    prepare "also sed '*sessions-never-searched' '$(at_once : "$how")'"
    run before-remove.sh
    counted
    [ "$rc" = 2 ] || fail "exit $rc: $last"
  done
  # grep finds the words about half a line in what koto said, and says no.
  for m in over late last; do
    for c in origin word needed; do
      [ "$m$c" != overneeded ] || continue
      mode_case "$m" "a call fails: koto speaks of half a line at $c, and grep doesn't find it" 2 "" \
        'echo "truncated final line" >"$fake/$c.err"; also grep "-*E?truncated*" "$(at_once "\$real -q \"\$@\"" fails)"'
      it_failed
    done
  done
  # The first list of its runs, when a request names the session. For the automatic rule the
  # runs are listed again. For a closed request it says whether the session opened it itself.
  for tool in env koto; do
    for how in nothing half; do
      # The koto here is a stand-in already, so this one runs that.
      if [ "$tool" = koto ]; then
        no_list="its_koto - :; printf '#!/bin/sh\nreal=%s\ncase \"\$*\" in session?list*) %s ;; esac\nexec \$real \"\$@\"\n' '$stand/koto' '$(at_once : "$how")' | standin \"\$work/min/koto\""
      else
        no_list="also env '*session?list*' '$(at_once : "$how")'"
      fi
      for m in over late last; do
        mode_case "$m" "a call fails: the first list of its runs, by $tool ($how), and its own run opened the request" 2 "" \
          "$mine; by requested_by r1; $no_list"
        it_failed
      done
      for stays in nobody OPEN keep question; do
        name="late: a call fails: the first list of its runs, by $tool ($how), automatic, and $stays"
        start
        request open
        auto
        run over.sh late
        expect 2 "$not everything else is met; its koto request was never closed"
        note=$home/.local/state/tsukumogami/named/unit
        sed "1s/.*/$(($(date +%s) - 60))/" "$note" >"$work/older"
        cat "$work/older" >"$note"
        case $stays in
        nobody) ;;
        OPEN) one OPEN null ;;
        keep) echo "keep worker_one" >>"$switch" ;;
        question) asks r1 ;;
        esac
        prepare "$no_list"
        run over.sh late
        # With nothing in its way it goes, so what keeps the others is what was changed.
        if [ "$stays" = nobody ]; then expect 0 "finished:"; else expect 2 ""; fi
        [ "$stays" = keep ] || it_failed
      done
    done
  done
  # --- What a session's safety depends on, where the sweep lets a call fail ---
  # Each has a session that has to stay for a reason that this call would show.
  # nth_call N HOW [WHEN]: the Nth such call for which WHEN is true. Half of it ends as the whole does.
  nth_call() {
    case $2 in
    fails) ends_so="exit 1" ;;
    nothing) ends_so="exit 0" ;;
    half) ends_so="all=\$(\$real \"\$@\"); s=\$?; printf %s \"\$all\" | $tools/head -c \$((\${#all} / 2)); exit \$s" ;;
    esac
    echo "[ -e \"\$HOME/failed\" ] || ! { ${3:-:}; } || { echo >>\"\$HOME/calls-seen\"; [ \"\$($tools/wc -l <\"\$HOME/calls-seen\")\" -ne $1 ] || { : >\"\$HOME/failed\"; $ends_so; }; }"
  }
  # during WHEN NAME STATUS REASON CHANGE LOSS [BEFORE]: like meanwhile, and one call fails.
  during() {
    name="before-remove: a call fails: $2, during the $1"
    start
    config=$home/.config/tsukumogami
    log_of "anchor-$M"
    prepare "${7-}"
    printf '%s\n' "PATH=$tools" "HOME=$home" "$5" >"$work/case/change.sh"
    case $1 in
    look) its_koto "decisions open" "[ ! -e $work/case/looked ] || $shell $work/case/change.sh; : >$work/case/looked" ;;
    question) its_koto "session needed" "[ ! -e $copy ] || [ -e $work/case/looked ] || { : >$work/case/looked; $shell $work/case/change.sh; }" ;;
    copy) also cp "*.part-*" "\$real \"\$@\" || exit; [ -e $work/case/looked ] || { : >$work/case/looked; $shell $work/case/change.sh; }; exit 0" ;;
    esac
    prepare "$6"
    run before-remove.sh
    expect "$3" "$4"
    # A look that failed already doesn't get as far as the change.
    [ -e "$work/case/looked" ] || [ -e "$home/failed" ] || fail "the change never came"
    [ -z "$6" ] || it_failed
  }
  # Whether one of the four lists changed: compared after the copying, and after the last question.
  for list in remove-finished-sessions sessions-never-searched runs-continued-elsewhere messages; do
    before_it=
    case $list in
    remove*) change_it=$keep_line list_said=$switch_changed ;;
    # Only a remark: a session on that list has another note about its messages too.
    sessions*) change_it='echo "# a remark" >>"$HOME/.config/tsukumogami/sessions-never-searched"' list_said=$list_changed ;;
    runs*) list_said=$away_changed change_it='echo x >>"$HOME/.config/tsukumogami/runs-continued-elsewhere"' before_it=': >"$config/runs-continued-elsewhere"' ;;
    messages) change_it='echo "{}" >>"$HOME/.claude/projects/p/'"$W"'.jsonl"' list_said=$message_came ;;
    esac
    # And one of the two notes can't be read again, or not all of it.
    for note in before after; do
      for how in fails nothing half; do
        during copy "the $note note about $list ($how), and nothing changes" 2 "" ":" "also cat '*.$note.$list' '$(nth_call 1 "$how")'" "$before_it"
      done
    done
    for when in copy question; do
      during "$when" "none, and $list changes" 2 "$list_said" "$change_it" "" "$before_it"
    done
    # The second comparison would find the same change, but the first one stops it before
    # koto is asked once more.
    during copy "whether $list changed, comparison 1 (nothing), and koto isn't asked once more" 2 "$list_said" "$change_it" \
      "also cmp '*.$list' '$(nth_call 1 nothing)'; also sh '*over.sh?runs*' ': >\"\$HOME/asked-again\"'" "$before_it"
    [ ! -e "$home/asked-again" ] || fail "koto was asked once more"
    # The second one only comes when nothing changed before it.
    during question "whether $list changed, comparison 2 (nothing)" 2 "$list_said" "$change_it" "also cmp '*.$list' '$(nth_call 2 nothing)'" "$before_it"
  done
  # Nothing is noted about the messages of a unit without sessions, or of one that's never
  # searched. Two such notes are the same. over.sh keeps both, so here it's a stand-in.
  for change in 'ids=' 'echo "$W" >>"$nevers"'; do
    name="before-remove: two empty notes about messages are the same, after: $change"
    start
    prepare "$change"
    printf '%s\n' 'case $1 in runs) echo "no koto run needs it" ;; *) echo "finished: x" ;; esac' >"$root/.niwa/answers/over.sh"
    run before-remove.sh
    expect 0 "finished: checked again"
  done
  # The ends of koto's logs. One of them ends in half a line, and each call that looks for
  # that fails once: in the first look, or in the second one.
  ends_half="$unsure one of koto's logs on this machine ends in half a line"
  for m in over late last runs store; do
    mode_case "$m" "a call fails: none, and a log ends in half a line" 2 "$ends_half" 'handed_over anchor-x; cut_log somebody'
    while IFS='|' read -r tool called_with ways; do
      for how in $ways; do
        for n in 1 2; do
          mode_case "$m" "a call fails: the ends of koto's logs, look $n, $tool ${called_with##*[?]} ($how)" 2 "$unsure" \
            "handed_over anchor-x; cut_log somebody; also $tool \"$called_with\" \"\$(nth_call $n $how)\""
          it_failed
        done
      done
    done <<'EOT'
find|*-size?+0?-print|fails nothing half
mv|*/out?*/logs|fails nothing
wc|-l?*/logs|fails nothing half
find|*-size?+0?-exec*|fails nothing half
tail|-q?-c?1?*|fails nothing half
EOT
  done
  handed=
  # What a question for a run of its is searched by. No other call shows that there's one.
  for m in over late last; do
    for asks_it in 'in_unit mine; asks "anchor-$C" session:mine "$C"' 'in_unit longer-name; in_unit mine; asks "anchor-$C" session:longer-name "$C"' 'in_unit mine; asks other'; do
      mode_case "$m" "a call fails: none, and there's a question (${asks_it##*asks })" 2 "$not" "$asks_it"
      for how in fails nothing half; do
        mode_case "$m" "a call fails: the names a question is searched by ($how), and there's one (${asks_it##*asks })" 2 "" \
          "$asks_it; also jq \"-Rrn?--arg?id*\" \"\$(nth_call 1 $how)\""
        it_failed
      done
    done
  done
  # Whose word on having read an answer counts: only a run of its or of its starter's. Here
  # another session's run called lead cites it, and half of the names would end in "lead".
  foreign='in_unit leadab; asks "$O"; answers 2026-01-02T11:00:00Z; log_of lead; cites lead; word_says'
  late "a call fails: none, and only somebody else cites the answer" 2 "$not" "$foreign"
  for how in fails nothing half; do
    late "a call fails: which runs of its count ($how), and only somebody else cites the answer" 2 "" "$foreign; also grep \"-v?^anchor-*\" \"\$(nth_call 1 $how)\""
    it_failed
  done
  # koto is asked a second time who started it, for whether its shared store answers. The words
  # on standard error say that it doesn't, whatever is missing beside them.
  # second_origin HOW [gone]: that second call ends so; with gone, koto warns too.
  second_origin() {
    its_koto - :
    warn=
    [ -z "${2-}" ] || warn=": >>\"\$HOME/calls-seen\"; [ \"\$($tools/wc -l <\"\$HOME/calls-seen\")\" -ne 1 ] || echo \"warning: the shared store did not answer\" >&2; "
    printf '#!/bin/sh\nreal=%s\ncase "$*" in session?origin*) %s ;; esac\nexec $real "$@"\n' "$stand/koto" "$warn$(nth_call 2 "$1")" | standin "$work/min/koto"
    sh -n "$work/min/koto"
  }
  read_it='asks "$O"; answers 2026-01-02T11:00:00Z; word_says 000000000009'
  late "a call fails: none, and the answer was read" 0 "finished:" "$read_it"
  for how in fails nothing half; do
    late "a call fails: who started it, asked again ($how), and the shared store doesn't answer" 2 "$unsure koto can't say which session started this one" "$read_it; second_origin $how gone"
    it_failed
    [ "$how" = fails ] || {
      late "a call fails: who started it, asked again ($how), and a run went on elsewhere" 2 "kept:" "$read_it; echo \"\$O\" >\"\$runs_away\"; second_origin $how"
      it_failed
    }
  done
  # The names that are handed on. Both sessions of the instance have a run in their job folder,
  # and during the copying somebody asks the first one's run something.
  two_jobs='two_in_one; edit "$fake/runs" ".sessions += [{id: \"its_run\"}]"; runlog its_run x "done" "{}"
    jq -c ".sessions = [{id: \"its_job_run\"}]" "$fake/runs" >"$fake/runs.in-${W%%-*}"; runlog its_job_run x "done" "{}"
    jq -c ".sessions = [{id: \"second_job_run\"}]" "$fake/runs" >"$fake/runs.in-${C%%-*}"; runlog second_job_run x "done" "{}"'
  asks_run() { echo 'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; echo "{\"kind\":\"escalate\",\"subject\":{\"recipient\":\"session:'"$1"'\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"'; }
  # A run that began and ended meanwhile, which only the last question sees.
  began_too='jq -c ".sessions += [{id: \"late-one\"}]" "$HOME/fake/runs" >"$HOME/more"; cat "$HOME/more" >"$HOME/fake/runs"'
  during copy "none, and an unrelated record" 0 "finished: checked again" "$(asks_run nobody)" "" "$two_jobs"
  for r in its_run its_job_run second_job_run; do
    during copy "none, and a question to $r" 2 "$record_came" "$(asks_run "$r")" "" "$two_jobs"
  done
  # Whether a new record is about somebody else: only jq's one word says so, and only if jq
  # ended well. In each of these jq answers something else, every time.
  during question "none, and an unrelated record" 0 "finished: checked again" "$(asks_run nobody)" "" "$two_jobs"
  while IFS='|' read -r how answers; do
    for when in question copy; do
      for r in its_run its_job_run second_job_run "a word to keep it"; do
        case $r in *" "*) comes=$their_word ;; *) comes=$(asks_run "$r") ;; esac
        during "$when" "whom a new record is about ($how), and it's $r" 2 "$record_came" "$comes" \
          "also jq '-?s?--arg?run*' ': >\"\$HOME/failed\"; $answers'" "$two_jobs"
      done
    done
  done <<'EOT'
nothing|exit 0
fails|exit 5
another word|echo true; exit 0
the word twice|echo others; echo others; exit 0
more after the word|echo others too; exit 0
the word, and fails|echo others; exit 5
EOT
  during copy "none, and a run that began and ended" 2 "$not it has a koto run that wasn't there during the last look" "$began_too" "" "$two_jobs; log_of late-one"
  while IFS='|' read -r tool called_with what; do
    for how in fails nothing half; do
      no_names="also $tool '$called_with' '$(nth_call 1 "$how" "$names_noted")'"
      for r in its_run its_job_run second_job_run; do
        during copy "$what ($how), and a question to $r" 2 "" "$(asks_run "$r")" "$no_names" "$two_jobs"
      done
      during copy "$what ($how), and a run that began and ended" 2 "" "$began_too" "$no_names" "$two_jobs; log_of late-one"
    done
  done <<'EOT'
jq|*sessions*/job-list|the names of the runs in a job folder
cat|*/job-names|the runs of the first job folder, added to the others
cat|*/run-names?*/jobs-names|the runs' names for the last question
jq|*--rawfile?jobs*|all the names for the comparison
EOT
  # The answers themselves, and their last line. The late check, the last look and the last
  # question each have one that says the session stays.
  for how in fails nothing half; do
    during look "the last look's whole answer ($how), and a word that's taken back" 2 "" "$their_undo" "also sh '*over.sh?last*' '$(nth_call 1 "$how")'"
    during copy "the last question's whole answer ($how), and a run that began and ended" 2 "" "$began_too" "also sh '*over.sh?runs*' '$(nth_call 1 "$how")'" "log_of late-one"
    name="before-remove: a call fails: the late check's whole answer ($how), and a keep line"
    start
    echo "keep worker_one" >>"$switch"
    prepare "also sh '*over.sh?late*' '$(nth_call 1 "$how")'"
    run before-remove.sh
    expect 2 ""
    it_failed
    # Each time that a last line is taken, or all but the last line, until there's no such call.
    for tool in "tail|-n?1" 'sed|$d'; do
      for says_so in late look question; do
        n=1
        while :; do
          name="before-remove: a call fails: ${tool%%|*} ${tool#*|}, call $n ($how), and the $says_so says that it stays"
          start
          config=$home/.config/tsukumogami
          log_of "anchor-$M"
          log_of late-one
          case $says_so in
          late) echo "keep worker_one" >>"$switch"; its_koto - : ;;
          look)
            printf '%s\n' "PATH=$tools" "HOME=$home" "$their_undo" >"$work/case/change.sh"
            its_koto "decisions open" "[ ! -e $work/case/looked ] || $shell $work/case/change.sh; : >$work/case/looked" ;;
          question)
            printf '%s\n' "PATH=$tools" "HOME=$home" "$began_too" >"$work/case/change.sh"
            also cp "*.part-*" "\$real \"\$@\" || exit; $shell $work/case/change.sh; exit 0" ;;
          esac
          pattern=${tool#*|}
          prepare "also ${tool%%|*} '${pattern/\$/\\\$}' '$(nth_call "$n" "$how")'"
          run before-remove.sh
          expect 2 ""
          [ -e "$home/failed" ] || break
          n=$((n + 1))
        done
        # Once for the answer that's there each time.
        [ "$n" -gt 1 ] || fail "no such call ever came"
      done
    done
  done
  # Which others are asked at the same time: twin has two sessions, and the second one asked
  # the owner something. What is asked about must be all of it, or it isn't used.
  for how in - fails nothing half last; do
    name="pass: a call fails: which others are asked at the same time ($how), and one of twin's has to stay"
    start
    sibling twin "$B"
    sibling third "$C"
    edit "$root/.niwa/sessions/$C.json" '.instance_path = $p | .instance_name = "twin"' --arg p "$root/twin"
    mv "$root/third" "$work/case/third"
    asks "anchor-$C" person:owner "$C"
    echo "$B $C" >"$work/case/ids.twin"
    case $how in
    -) ;;
    last) also jq "*group_by*instance_path*" ": >\"\$HOME/failed\"; \$real \"\$@\" | $tools/sed \"s/ $C\\\$//\"; exit 0" ;;
    *) also jq "*group_by*instance_path*" "$(nth_call 1 "$how")" ;;
    esac
    pass unit twin
    answered unit 0 "finished: checked again"
    answered twin 2 ""
    [ "$how" = - ] || it_failed
  done
  # The calls that no session's safety depends on: the ones for copying the notes, for tidying up,
  # for folders and rights, and for whose turn it is. In each, the same session has to stay, for
  # over.sh because it asked something, and for before-remove.sh because a run came during the
  # copying. Then the same calls fail for a session that may go: its notes are whole all the same,
  # or it stays.
  some_notes() {
    mkdir -p "$notes/sub/deep"
    echo "a note with some more text in it" >"$notes/note.md"
    echo "another one, in a folder in a folder" >"$notes/sub/deep/er.md"
    printf 'some\000thing' >"$notes/blob"
  }
  # table_call: the row's call fails. Where rm is a script that passes each call on to the next rm
  # on PATH, it stays in front, and the stand-in comes before the system's, as in the sweeps.
  table_call() {
    [ "$path" = "$work/min" ] || without "$tool"
    if [ "$tool" = rm ] && [ "$(head -c 2 "$tools/rm")" = "#!" ]; then
      (tools=/bin && also rm "$called_with" "$(nth_call 1 "$how")")
      rm -rf "$work/first"
      mkdir "$work/first"
      ln -s "$tools/rm" "$work/first/rm"
      path=$work/first:$work/min
    else
      also "$tool" "$called_with" "$(nth_call 1 "$how")"
    fi
  }
  while IFS='|' read -r asked_of tool called_with ways what; do
    for how in $ways; do
      name="$asked_of: a call fails: $what ($how), and the session has to stay"
      start
      if [ "$asked_of" = over.sh ]; then
        asks other
        prepare table_call
        run over.sh over
      else
        some_notes
        log_of "anchor-$M"
        log_of late-one
        printf '%s\n' "PATH=$tools" "HOME=$home" "$began_too" >"$work/case/change.sh"
        also cp "*.part-*" "\$real \"\$@\" || exit; $shell $work/case/change.sh; exit 0"
        prepare table_call
        run before-remove.sh
      fi
      counted
      [ "$rc" = 2 ] || fail "exit $rc, not 2 (said: $last)"
      it_failed
      [ "$asked_of" != over.sh ] || continue
      name="$asked_of: a call fails: $what ($how), and the notes of a session that may go"
      start
      some_notes
      prepare table_call
      run before-remove.sh
      counted
      it_failed
      [ "$rc" = 0 ] || { [ "$rc" = 2 ] || fail "exit $rc"; continue; }
      cmp -s "$notes/note.md" "$copy/tmp/note.md" && cmp -s "$notes/sub/deep/er.md" "$copy/tmp/sub/deep/er.md" ||
        fail "says yes, and a note is missing or isn't whole"
      grep -q blob "$copy/LEFT-OUT.txt" || [ -e "$copy/tmp/blob" ] || fail "says yes, and nothing says that a file was left out"
    done
  done <<'EOT'
before-remove.sh|cat|*/tmp/blob?*/tmp/note.md|fails nothing half|the quick look at the notes
before-remove.sh|cat|*/tmp/sub/deep/er.md|fails nothing half|the quick look at a folder's notes
before-remove.sh|tr|-d?*000|fails nothing half|the quick look without the zero bytes
before-remove.sh|wc|-c|fails nothing half|how much the quick look read
before-remove.sh|wc|-c?*/jobs/11111111/tmp/*|half|how big the notes are
before-remove.sh|wc|-c?*/.part-*|half|how big their copies are
before-remove.sh|chmod|700?*/finished-session-notes|nothing|the rights of the folder for notes
before-remove.sh|mkdir|-p?*/kept-sessions|fails nothing|the folder for what a pass knows
before-remove.sh|mkdir|-p?*/kept-sessions/.behind|fails nothing|the folder for those that wait
before-remove.sh|rm|-f?*/.queue?*/.sizes?*/.wanted|nothing|tidying up the copy's own lists
before-remove.sh|rm|-rf?*/.part-*|fails nothing|tidying up an earlier copy
before-remove.sh|rm|-rf?*/kept-sessions/.late|nothing|tidying up the last pass
before-remove.sh|rm|-f?*/kept-sessions/.behind/unit|fails nothing|that it waits no longer
before-remove.sh|rm|-f?*/kept-sessions/unit|fails nothing|what was said about it before
before-remove.sh|rm|-rf?*/niwa-over.??????|fails nothing|tidying up the temporary folder
over.sh|rm|-rf?*/niwa-over.??????|fails nothing|tidying up the temporary folder
over.sh|find|*?-name?niwa-over.*?-mmin?*|fails nothing|tidying up old temporary folders
over.sh|find|*/tsukumogami/over/?-type?f?-mtime?*|fails nothing|tidying up old notes about passes
over.sh|find|*/requests/?-type?f*request.jsonl*|fails nothing|which requests were closed, for the order
over.sh|find|*/ctx/koto/decisions/?-type?f*|fails nothing|who was called finished, for the order
over.sh|rm|-rf?*/over/missed?*/over/plain|fails nothing|what the last pass left
over.sh|rm|-f?*/over/first/unit|fails nothing|that it had its turn
over.sh|rm|-f?*/over/answers/unit?*/over/called/unit|fails nothing|its last answer
over.sh|rm|-f?*/over/slow/unit|fails nothing|that its look ended in time
over.sh|rm|-f?*/over/.began.*|fails nothing|when its last look began
EOT
  # What a pass knows. A call for it that fails can change when a session is asked, and what
  # it's asked, never.
  while IFS='|' read -r tool called_with nth; do
    for how in fails nothing half; do
      [ "$how" != half ] || [ "$tool" = jq ] || [ "$tool" = date ] || continue
      for stays in nobody keep question; do
        name="over: a call fails: call $nth of $tool $called_with ($how), and $stays"
        start
        kept_in=$home/.local/state/tsukumogami/over
        clock=$kept_in/pass
        mkdir -p "$kept_in/answers" "$kept_in/began" "$kept_in/slow" "$kept_in/called"
        : >"$kept_in/began/unit"
        echo "$(($(date +%s) - 60)) 0 yes" >"$clock"
        case $called_with in *called*) : >"$kept_in/called/unit" ;; *) : >"$kept_in/favoured" ;; esac
        case $stays in
        nobody) edit "$fake/word" '.decisions = []' ;;
        keep) echo "keep worker_one" >>"$switch" ;;
        question) asks "$O" ;;
        esac
        when_so="echo >>\"\$HOME/nth\"; [ \"\$($tools/wc -l <\"\$HOME/nth\")\" -eq $nth ]"
        # The look has ended, for its own folder is gone.
        [ "$tool" != date ] || when_so="[ -e \"\$HOME/.local/state/tsukumogami/over/slow/unit\" ] && (set -- \"\$HOME\"/../niwa-over.*; [ ! -e \"\$1\" ])"
        also "$tool" "$called_with" "$(at_once "$when_so" "$how")"
        for next_too in "" yes; do
          [ -z "$next_too" ] || aged_pass=$(cat "$clock")
          [ -z "$next_too" ] || echo "$((${aged_pass%% *} - 60)) ${aged_pass#* }" >"$clock"
          run over.sh over
          counted
          [ "$rc" = 2 ] || fail "exit $rc${next_too:+ in the next pass}: $last"
        done
        it_failed
      done
    done
  done <<'EOF'
date|*|1
jq|-r?.parent_session_id*|1
mv|*/over/favoured?*|1
mv|*/over/called?*|1
mv|-f?*/began/unit?*|1
mv|*/out?*/files|1
mv|-f?*/over/pass|1
mv|-f?*/over/pass|2
mv|-f?*/over/pass|3
mv|-f?*/over/began/unit|1
mv|-f?*/over/slow/unit|1
EOF
  # The other moves are the program's own: into a name that's taken, and of a file or a folder.
  a_pass() {
    start
    delivered
    kept_in=$home/.local/state/tsukumogami/over
    clock=$kept_in/pass
    mkdir -p "$kept_in/answers" "$kept_in/began" "$kept_in/slow" "$kept_in/called"
  }
  # nothing_left: each of its files got its own name.
  nothing_left() { for f in "$kept_in"/.[!.]*; do [ ! -e "$f" ] || fail "there's still $f"; done; }
  name="over: a look cut short puts back when its last one began"
  a_pass
  echo "$(date +%s) 2 yes" >"$clock"
  echo earlier >"$kept_in/began/unit"
  chmod 400 "$kept_in/began/unit"
  : >"$fake/word.hang"
  run over.sh
  expect 2 "$unsure reading the records took longer than 1 seconds"
  [ "$(cat "$kept_in/began/unit")" = earlier ] || fail "when it began is $(cat "$kept_in/began/unit")"
  nothing_left
  name="over: a new pass takes the place of the last one"
  a_pass
  at=$(($(date +%s) - 60))
  echo "$at 0 yes" >"$clock"
  chmod 400 "$clock"
  : >"$kept_in/favoured"
  : >"$kept_in/called/gone"
  run over.sh
  expect 0 "finished:"
  read -r now_at _ <"$clock"
  [ "$now_at" -ge "$((at + 60))" ] || fail "the pass is still the last one"
  [ -e "$kept_in/plain" ] && [ ! -e "$kept_in/favoured" ] && [ -e "$kept_in/called/gone" ] || fail "that one of them had its turn isn't noted"
  nothing_left
  name="over: a new pass takes over who is called finished"
  a_pass
  echo "$(($(date +%s) - 60)) 0 yes" >"$clock"
  : >"$kept_in/called/gone"
  run over.sh
  expect 2 "$unsure the time for one pass was used up"
  [ -e "$kept_in/first/gone" ] && [ ! -e "$kept_in/called/gone" ] || fail "who goes first isn't noted"
  nothing_left
  for with_status in 0 1; do
    name="before-remove: lost words: the search for sign-ins can't read a note to its end: $with_status"
    start
    echo 'token = abcdefghij0123456789' >"$notes/spaced.md"
    also grep "-Eic*" "$cant; \$real \"\$@\" | $tools/sed 's/:[1-9]\$/:0/'; exit $with_status"
    run before-remove.sh
    expect 2 "$unsure the session's notes couldn't be copied: a file can't be read"
    ! grep -rq abcdefghij "$store" 2>/dev/null || fail "a sign-in is in the copy"
  done
  name="finished: lost words: grep can't read what koto said"
  start
  echo "truncated final line" >"$fake/origin.err"
  also grep "*truncated*/finished.*" "$cant; exit 1"
  run finished.sh worker_one
  refuses "a koto log that this needs ends in half a line"
  for how in "$cant; exit 1" ":"; do
    name="finished: lost words: the list of those never searched, and grep: $how"
    start
    echo "about somebody" >"$fake/origin.err"
    echo 1 >"$fake/origin.rc"
    case $how in :) ;; *) echo "$B" >"$nevers" ;; esac
    also grep "-Eqv*never-searched" "$how"
    run finished.sh worker_one
    [ "$rc" = 1 ] || fail "exit $rc, not 1"
    case $how:$(cat "$work/err") in
    :*) ;;
    *somebody*) fail "shows koto's words" ;;
    esac
    counted
    [ "$how" != : ] || grep -q somebody "$work/err" || fail "doesn't show koto's words"
  done
  # What a person confirms is shown in full, or not at all.
  cant_show="  that file isn't there or can't be used, so this can't be shown"
  # away_list WHAT CONTENT SHOWN [CHANGE]: what the first step prints of the list of runs elsewhere.
  away_list() {
    name="finished: lost words: the runs that continued elsewhere: $1"
    start
    prepare 'asks "$O"; answers 2026-01-02T11:00:00Z'
    printf "$2" >"$runs_away"
    prepare "${4-:}"
    run finished.sh worker_one
    refuses "nothing is recorded"
    case $said in *"runs-continued-elsewhere:
$3

Nothing is recorded yet."*) ;; *) fail "didn't print: $3, but: $said" ;; esac
  }
  listed_runs='# x\none-run\n\ntwo-run\n_three.run\n'
  all_listed="  one-run
  two-run
  _three.run"
  away_list "three" "$listed_runs" "$all_listed"
  away_list "an empty file" "" "  none listed"
  away_list "only comments" '# x\n\n' "  none listed"
  for odd_list in 'one-run\n.\n' 'one-run\na b\ntwo-run\n' 'one-run\ntwo-run'; do
    name="finished: lost words: the runs that continued elsewhere, and one line is odd: $odd_list"
    start
    prepare 'asks "$O"; answers 2026-01-02T11:00:00Z; printf "$odd_list" >"$runs_away"'
    run finished.sh worker_one
    refuses "nothing is recorded, because of what over.sh says: "
    case $said in *one-run* | *"finished.sh --as-of"*) fail "printed: $said" ;; esac
  done
  # Here no program fails.
  away_list "a NUL byte before a name" 'one-run\n\000two-run\n_three.run\n' "$all_listed"
  only_two="$cant; \$real \"\$@\" | $tools/head -n 2"
  away_list "a program can't read them to their end and says so" "$listed_runs" "$cant_show" \
    'also grep "*-elsewhere" "$cant; exit 1"; also sed "*-elsewhere" "$only_two; exit 4"; also cat "*-elsewhere" "$only_two; exit 1"'
  for killed in sed cat; do
    case $killed in sed) all=$all_listed ;; *) all=$cant_show ;; esac
    away_list "$killed is killed" "$listed_runs" "$all" 'also $killed "*-elsewhere" "kill -9 \$\$"'
  done
  # Two answers, in two runs.
  both_answers='asks "$O"; answers 2026-01-02T11:00:00Z; in_unit r5; asks r5; answers 2026-01-02T11:00:00Z person 000000000010; edit "$history" ".question.text = \"Second\""'
  both_ids=" --read id-m/000000000009,id-m/000000000010 --no-unread"
  # these_answers WHAT CHANGE: the first step, with two answers that nobody has read.
  these_answers() {
    name="finished: lost words: two answers: $1"
    start
    prepare "$both_answers; $2"
    run finished.sh worker_one
  }
  these_answers "all is well" 'also jq "*" ":"'
  refuses "nothing is recorded yet"
  for text in "    | Which" "    | Second" "000000000009, which counts" "000000000010, which counts" "$both_ids" "seen anchor-$M:000000000009" "seen anchor-$M:000000000010"; do
    case $said in *"$text"*) ;; *) fail "didn't print: $text, but: $said" ;; esac
  done
  case $said in *"
."*) fail "printed the dot: $said" ;; esac
  for upto in 1 6 7 11; do
    these_answers "jq shows $upto lines of them and ends well" 'also jq "*which?counts?as?unread*" "\$real \"\$@\" | $tools/head -n $upto; exit 0"'
    refuses "the owner's answers can't be shown, so nothing is recorded"
    [ -z "$said" ] || fail "printed: $said"
  done
  these_answers "jq gets only the first and ends well" 'also jq "*which?counts?as?unread*" "$tools/head -n 1 | \$real \"\$@\"; exit"'
  refuses "the owner's answers can't be shown, so nothing is recorded"
  [ -z "$said" ] || fail "printed: $said"
  for upto in 0 1; do
    these_answers "jq gives $upto of the commands that mark them and ends well" 'also jq "*question?seen*" "\$real \"\$@\" | $tools/head -n $upto; exit 0"'
    refuses "the ids of the owner's answers can't be read"
    [ -z "$said" ] || fail "printed: $said"
  done
  # What's recorded, told wrongly.
  for lost_line in words counts; do
    name="finished: lost words: --undo, and sed loses the line with $lost_line"
    start
    also sed "*$lost_line=*" 'kill -9 $$'
    run finished.sh --undo worker_one
    refuses "can't read what was recorded"
    [ -z "$said" ] || fail "printed: $said"
  done
  name="finished: lost words: --undo, and sed loses nothing"
  start
  jq '.decisions[0].status = "reversed"' "$fake/word" >"$fake/word.after"
  also sed "*" ":"
  run finished.sh --undo worker_one
  expect 0 "Taken back: worker_one"
  # Two words, and koto lists "keep" first: "finished" is taken back first all the same.
  # half_back WHAT ID TIME: koto doesn't take back the word ID; "keep" is of TIME.
  half_back() {
    name="finished: --undo, koto lists \"keep\" first, and $1"
    start
    edit "$fake/word" ".decisions[0].decision.time = \"2026-01-02T12:00:00.800000Z\" | .decisions |= [(.[0] | .id = \"d2\" | .decision.id = \"d2\" | .decision.time = \"$3\" | .decision.subject.what |= sub(\"finished\"; \"keep\"))] + ."
    jq '.decisions[].status = "reversed"' "$fake/word" >"$fake/word.last"
    without koto
    { echo '#!/bin/sh'; echo "[ \"\$1 \$2 \$4\" != 'decisions reverse $2' ] || exit 1"
      echo "$stand/koto \"\$@\" || exit"; echo "[ \"\$1 \$2 \$4\" != 'decisions reverse d2' ] || cat $fake/word.last >$fake/word"; } | standin "$work/min/koto"
    run finished.sh --undo worker_one
    taken=$(cut -d ' ' -f 4 "$fake/writes" 2>/dev/null)
  }
  for keep_time in 2026-01-02T13:00:00.500000Z 2026-01-02T12:00:00.200000Z; do
    half_back "\"finished\" isn't taken back, $keep_time" d1 "$keep_time"
    refuses "koto didn't take it back, so the word \"keep\" still holds"
    half_back "\"keep\" isn't taken back, $keep_time" d2 "$keep_time"
    counted
    [ "$rc:$taken" = 1:d1 ] && grep -q "koto didn't take it back, so the word \"keep\" still holds" "$work/err" || fail "exit $rc, took back: $taken, said: $(cat "$work/err")"
    half_back "both are taken back, $keep_time" none "$keep_time"
    expect 0 "Taken back: worker_one isn't kept any more"
    [ "$taken" = "d1
d2" ] || fail "took back: $taken"
  done
  unheard "its id on that list, and sed fails without a word" 2 "$not_read" "echo $W >>\"\$HOME/.config/tsukumogami/sessions-never-searched\"" \
    'also sed "*.after.sessions-never-searched" "exit 4"; also ls "*$W.jsonl" "! $tools/grep -q $W $nevers || : >$work/case/read"'
  [ ! -e "$work/case/read" ] || fail "read something of the session's"
  for m in over late last; do
    # Their number is right, and so are the lines.
    mode_case "$m" "lost words: grep can't read the transcript to its end the second time" 2 "$no_script" \
      'queue 2026-01-02T11:10:00.000Z enqueue; queue 2026-01-02T11:11:00.000Z dequeue; also grep "-F*queue-operation*" "$cant"'
  done
  # jq writes all of the names for the next steps, and then says that it failed.
  name="before-remove: the names of its runs may not be whole, during the copy"
  start
  log_of "anchor-$M"
  without cp
  rm "$work/min/jq"
  { echo '#!/bin/sh'; echo "case \$* in *jobs-names*) $tools/jq \"\$@\"; : >$work/case/said_so; exit 2 ;; esac"; echo "exec $tools/jq \"\$@\""; } | standin "$work/min/jq"
  { echo '#!/bin/sh'; echo "$tools/cp \"\$@\" || exit"
    echo 'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"'
    echo 'echo "{\"kind\":\"judgment\",\"subject\":{\"what\":\"x\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"'; } | standin "$work/min/cp"
  run before-remove.sh
  [ -e "$work/case/said_so" ] || fail "jq never failed"
  expect 2 "$record_came"
  if [ "$(id -u)" != 0 ]; then
    name="before-remove: the runs from another look, and the new ones can't be written"
    start
    log_of "anchor-$M"
    without cp
    rm "$work/min/ls"
    { echo '#!/bin/sh'; echo "$tools/ls \"\$@\" || exit"
      echo 'for f in "$HOME"/.local/state/tsukumogami/kept-sessions/.late/.*.before.messages; do'
      echo '  [ -e "$f" ] && [ ! -e "$HOME/planted" ] && [ ! -e "${f%.before.messages}.names.runs" ] || continue'
      echo '  f=${f%.before.messages}.names.runs'
      echo '  printf "anchor-x\nbrief\n.\n" >"$f"; chmod 444 "$f"; : >"$HOME/planted"'
      echo done; } | standin "$work/min/ls"
    { echo '#!/bin/sh'; echo "$tools/cp \"\$@\" || exit"
      echo 'jq -c ".sessions += [{id: \"brief\"}]" "$HOME/fake/runs" >"$HOME/new"; cat "$HOME/new" >"$HOME/fake/runs"'
      echo 'mkdir -p "$HOME/.koto/sessions/brief"; echo "{\"workflow\":\"brief\"}" >"$HOME/.koto/sessions/brief/koto-brief.state.jsonl"'; } | standin "$work/min/cp"
    run before-remove.sh
    [ -e "$home/planted" ] || fail "the old names were never there"
    expect 2 "$not_read"
  fi
  # koto is asked about the session's runs once more after the copying.
  its_run='edit "$fake/runs" ".sessions += [{id: \"its_run\"}]"; runlog its_run x "done" "{}"'
  still_open="$not one of its koto runs hasn't ended"
  no_word="$unsure koto can't say whether a run in its instance has ended"
  for when in look copy; do
    meanwhile "$when" "one of its koto runs is started again" 2 "$still_open" 'echo needed >"$HOME/fake/needed"; echo 1 >"$HOME/fake/needed.rc"'
    meanwhile "$when" "a run in its job folder is started again" 2 "$not a koto run in its job folder hasn't ended" \
      'echo needed >"$HOME/fake/needed.job"; echo 1 >"$HOME/fake/needed.job.rc"'
    meanwhile "$when" "a copy of one of its runs is imported" 2 "kept: a koto run is a copy of one of its runs, so it's kept" \
      'mkdir -p "$HOME/.koto/sessions/theirs/ctx/koto"; echo "{\"from_session\":\"its_run\",\"from_session_id\":\"0000\"}" >"$HOME/.koto/sessions/theirs/ctx/koto/imported-from"; echo "{\"type\":\"session_imported\",\"payload\":{\"from_workspace\":\"/elsewhere\"}}" >"$HOME/.koto/sessions/theirs/koto-theirs.state.jsonl"' "$its_run"
    meanwhile "$when" "one of its runs is brought here from another machine" 2 "kept: one of its koto runs was brought here from another machine, so it's kept" \
      'echo "{\"type\":\"session_imported\"}" >>"$HOME/.koto/sessions/its_run/koto-its_run.state.jsonl"' "$its_run"
    meanwhile "$when" "somebody else's run is started again" 0 "finished: checked again" \
      'echo "{\"workflow\":\"again\"}" >>"$HOME/.koto/sessions/other/koto-other.state.jsonl"' 'log_of other'
    meanwhile "$when" "a question to a run of the same name with another number" 2 "$record_came" \
      'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; echo "{\"kind\":\"escalate\",\"subject\":{\"recipient\":\"session:its_run_r2.sub\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"' \
      'edit "$fake/runs" ".sessions += [{id: \"its_run_r1.sub\"}]"; runlog its_run_r1.sub x "done" "{}"'
    meanwhile "$when" "a record in such a run" 2 "$record_came" \
      'mkdir -p "$HOME/.koto/sessions/its_run_r2.sub/ctx/koto/decisions"; echo "{}" >"$HOME/.koto/sessions/its_run_r2.sub/ctx/koto/decisions/000000000001"' \
      'edit "$fake/runs" ".sessions += [{id: \"its_run_r1.sub\"}]"; runlog its_run_r1.sub x "done" "{}"'
    meanwhile "$when" "a record with the name in niwa's other record of it" 2 "$record_came" \
      'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; echo "{\"kind\":\"judgment\",\"subject\":{\"what\":\"look at worker_alias\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"' \
      'edit "$sess" ".session_name = \"worker_alias\""'
    meanwhile "$when" "the list of runs elsewhere becomes a link to the same text" 2 "$away_changed" \
      'mv "$HOME/.config/tsukumogami/runs-continued-elsewhere" "$HOME/moved"; ln -s "$HOME/moved" "$HOME/.config/tsukumogami/runs-continued-elsewhere"' ': >"$config/runs-continued-elsewhere"'
  done
  # A run that wasn't there during the last look, also when it has ended again. The
  # stand-in's "session needed" doesn't count an open question to a run, and the real
  # koto's does. So the cases with a question here are about the runs' names alone.
  new_run="$not it has a koto run that wasn't there during the last look"
  begins='jq -c ".sessions += [{id: \"brief\"}]" "$HOME/fake/runs" >"$HOME/new"; cat "$HOME/new" >"$HOME/fake/runs"; mkdir -p "$HOME/.koto/sessions/brief"; echo "{\"workflow\":\"brief\"}" >"$HOME/.koto/sessions/brief/koto-brief.state.jsonl"'
  somebody_asks='mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; echo "{\"kind\":\"escalate\",\"subject\":{\"recipient\":\"session:brief\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"'
  in_job='edit "$fake/runs" ".sessions += [{id: \"its_job_run\"}]"; jq -c ".sessions |= .[-1:]" "$fake/runs" >"$fake/runs.in-11111111"; edit "$fake/runs" ".sessions |= .[:-1]"; runlog its_job_run x "done" "{}"'
  # Without a list of its own, the job folder has the same runs as the instance here, and
  # then one of the two comparisons would do for both.
  none_in_job='jq -c ".sessions = []" "$fake/runs" >"$fake/runs.in-11111111"'
  for when in look copy; do
    meanwhile "$when" "a new run begins and ends, and somebody asks it something" 2 "$new_run" "$begins; $somebody_asks" "$none_in_job"
    meanwhile "$when" "a new run begins and ends" 2 "$new_run" "$begins" "$none_in_job"
    meanwhile "$when" "a new run begins and ends in its job folder, and somebody asks it something" 2 "$new_run" \
      "cat \"\$HOME/fake/runs\" >\"\$HOME/kept\"; $begins; cat \"\$HOME/fake/runs\" >\"\$HOME/fake/runs.in-11111111\"; cat \"\$HOME/kept\" >\"\$HOME/fake/runs\"; $somebody_asks"
    meanwhile "$when" "one of its runs is moved aside under a number" 2 "$new_run" \
      'sed "s/its_run/its_run_r1/" "$HOME/fake/runs" >"$HOME/new"; cat "$HOME/new" >"$HOME/fake/runs"; cp -R "$HOME/.koto/sessions/its_run" "$HOME/.koto/sessions/its_run_r1"; mv "$HOME/.koto/sessions/its_run_r1/koto-its_run.state.jsonl" "$HOME/.koto/sessions/its_run_r1/koto-its_run_r1.state.jsonl"' "$its_run; $none_in_job"
    meanwhile "$when" "somebody asks a run in its job folder something" 2 "$record_came" \
      'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; echo "{\"kind\":\"escalate\",\"subject\":{\"recipient\":\"session:its_job_run\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"' "$in_job"
    meanwhile "$when" "koto notes that it holds a run outside its instance" 2 "$unsure it holds the koto run far outside its instance, and that isn't looked into" \
      'mkdir -p "$HOME/.koto/sessions/far/ctx/koto/links/held-by"; : >"$HOME/.koto/sessions/far/ctx/koto/links/held-by/anchor-'"$W"'"'
  done
  meanwhile copy "nothing, and it has runs in both folders" 0 "finished: checked again" ":" "$its_run; $in_job"
  names_lost="$unsure the names of the koto runs that the last look saw can't be read"
  left='for f in "$HOME"/.local/state/tsukumogami/kept-sessions/.late/.*.names.runs; do'
  meanwhile copy "the names of its runs are cut off" 2 "$names_lost" "$left printf 'anchor-x\\nits_run\\n' >\"\$f\"; done" "$its_run"
  meanwhile copy "the names of its runs are empty" 2 "$names_lost" "$left : >\"\$f\"; done"
  meanwhile copy "the names of its runs are gone" 2 "$names_lost" "$left mv \"\$f\" \"\$HOME/moved\"; done"
  if [ "$(id -u)" != 0 ]; then
    meanwhile copy "the names of its runs can't be read" 2 "$names_lost" "$left chmod 000 \"\$f\"; done"
  fi
  meanwhile copy "koto can't list the runs in its job folder" 2 "$unsure koto can't list the runs in its job folder" \
    'echo x >"$HOME/fake/runs.in-11111111"; echo 1 >"$HOME/fake/runs.in-11111111.rc"'
  meanwhile copy "koto's list of the runs in its job folder is no list" 2 "$unsure koto's list of the runs in its job folder can't be read" \
    'echo "{\"sessions\": 1}" >"$HOME/fake/runs.in-11111111"'
  meanwhile copy "the timeline in its job folder is gone" 2 "$unsure its timeline.jsonl is missing" 'mv "$HOME/.claude/jobs/11111111/timeline.jsonl" "$HOME/moved"'
  meanwhile copy "koto fails" 2 "$no_word" 'echo 2 >"$HOME/fake/needed.rc"; echo "cannot decide" >"$HOME/fake/needed"'
  meanwhile copy "koto says something unknown" 2 "$no_word" 'echo "not needed, or so it seems" >"$HOME/fake/needed"'
  meanwhile copy "koto says nothing" 2 "$no_word" ': >"$HOME/fake/needed"'
  meanwhile copy "koto can't list its runs" 2 "$unsure koto can't list the runs of this session" 'echo 1 >"$HOME/fake/runs.rc"'
  meanwhile copy "another pass clears away what was noted" 2 "$not_read" \
    'mv "$HOME/.local/state/tsukumogami/kept-sessions/.late" "$HOME/cleared"; mkdir "$HOME/.local/state/tsukumogami/kept-sessions/.late"'
  meanwhile copy "the script it asks gives another answer" 2 "$unsure the last question about its koto runs got no answer" \
    "echo 'echo \"finished: x\"' >$root/.niwa/answers/over.sh"
  meanwhile copy "the script it asks is empty" 2 "$unsure the last question about its koto runs got no answer" ": >$root/.niwa/answers/over.sh"
  unchanged=yes
  meanwhile copy "koto doesn't answer" 2 "$no_time reading the records took longer than 3 seconds" 'echo 30 >"$HOME/fake/needed.wait"'
  counted
  [ "$(ls -A "$store")" = worker_one ] && [ -e "$copy/tmp/note.md" ] || fail "not just the whole copy: $(ls -A "$store")"
  mv "$fake/needed.wait" "$fake/waited"
  mv "$memory/.pass" "$work/case/old-pass"
  path=$stand:$tools
  run before-remove.sh
  expect 0 "finished: checked again, and 1 of its notes copied"
  unchanged=
  # In these two the clock stands still but for what the case adds, so it doesn't matter
  # how busy the machine is.
  name="before-remove: no time left to ask koto again"
  start
  its date 'n=$(exec $real "$@") || exit; case $*:$n in +%s:*) [ -s "$HOME/fake/clock" ] || echo "$n" >"$HOME/fake/clock"; read -r n <"$HOME/fake/clock"; [ ! -e "$HOME/.local/share/finished-session-notes/worker_one" ] || n=$((n + 15)) ;; esac; echo "$n"'
  its_runs() { grep -c '^session needed' "$fake/args"; }
  run before-remove.sh
  expect 2 "$no_time there was no time left to ask koto again"
  [ "$(its_runs)" = 4 ] || fail "koto was asked $(its_runs) times, not twice in each of the two looks"
  # That's kept for 15 minutes, as a late check that ran out of time is.
  run before-remove.sh
  expect 2 "$no_time there was no time left to ask koto again"
  [ "$(its_runs)" = 4 ] || fail "looked again: koto was asked $(its_runs) times"
  # The pass's own time counts there too. The second session begins 13 seconds into the
  # pass, and its notes are there after 24.
  name="before-remove: the pass has no time left to ask koto again"
  start
  sibling a "$A"
  notes_in='"$HOME/.local/share/finished-session-notes'
  its date 'n=$(exec $real "$@") || exit; case $*:$n in +%s:*) [ -s "$HOME/fake/clock" ] || echo "$n" >"$HOME/fake/clock"; read -r n <"$HOME/fake/clock"; if [ -e '"$notes_in"'/worker_a" ]; then n=$((n + 24)); elif [ -e '"$notes_in"'/worker_one" ]; then n=$((n + 13)); fi ;; esac; echo "$n"'
  pass unit a
  answered unit 0 "finished: checked again"
  answered a 2 "$unsure not checked, out of time; it's among the first in the next pass"
  counted
  [ -e "$home/.local/share/finished-session-notes/worker_a/tmp/note.md" ] || fail "the second one's notes weren't copied, so this case shows nothing"
  # niwa stops the script while koto is asked that.
  name="before-remove: niwa stops it while koto is asked once more"
  start
  delivered
  ago 3600 "$sess"
  its_koto "never asked" ":"
  { echo '#!/bin/sh'; echo "case \"\$1 \$2\" in 'session needed') [ ! -e $copy ] || [ -e $work/case/goes_on ] || { : >$work/case/hangs; exec /bin/sleep 30; } ;; esac"; echo "exec $stand/koto \"\$@\""; } | standin "$work/min/koto"
  set -m
  (cd "$root" && exec env -i PATH="$path" HOME="$home" GH_TOKEN=made-up TMPDIR="$work/case" NIWA_REMOVE_PATH="$inst" NIWA_SESSION_IDS="$W" NIWA_VERSION=900.71.0 \
    NIWA_REMOVE_STEP=reap "$shell" .niwa/answers/before-remove.sh >"$work/stopped" 2>/dev/null) &
  pid=$!
  set +m
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
    [ -e "$work/case/hangs" ] && break
    sleep 0.5
  done
  kill -KILL -- "-$pid"
  wait "$pid" 2>/dev/null && fail "exit 0"
  counted
  [ -e "$work/case/hangs" ] || fail "koto wasn't asked once more"
  [ ! -s "$work/stopped" ] || fail "said $(cat "$work/stopped")"
  [ -d "$inst/public/alpha" ] && [ -e "$notes/note.md" ] && [ -e "$inst/.niwa/retired.json" ] && [ -e "$sess" ] || fail "something of the session is gone"
  [ "$(ls -A "$store")" = worker_one ] && [ -e "$copy/tmp/note.md" ] || fail "not just the whole copy: $(ls -A "$store")"
  # A script that's killed can't clear up after itself. Its one folder is put away here; a
  # later look removes such a folder after an hour.
  set -- "$work/case"/niwa-over.*
  if [ $# = 1 ] && [ -d "$1" ]; then mv "$1" "$work/case/left_behind"; else fail "not just one temporary folder: $*"; fi
  : >"$work/case/goes_on"
  run before-remove.sh
  expect 2 "$no_time the look was stopped"
  printf '%s\n%s\n' "$(($(date +%s) - 901))" "$no_time the look was stopped" >"$memory/unit"
  mv "$memory/.pass" "$work/case/old-pass"
  run before-remove.sh
  expect 0 "finished: checked again, and 1 of its notes copied"
  [ "$(ls -A "$store")" = worker_one ] && [ ! -e "$memory/unit" ] || fail "something of the stopped look is left: $(ls -A "$store")"
  # The question by itself.
  name="before-remove: the last question, nothing needs it"
  start
  handed_over anchor-x
  run over.sh runs
  expect 0 "no koto run needs it"
  name="before-remove: the last question, and nobody hands over the names of its runs"
  start
  run over.sh runs
  expect 2 "$unsure the names of the koto runs that the last look saw can't be read"
  name="before-remove: the last question, it's never searched"
  start
  echo "$W" >"$nevers"
  run over.sh runs
  expect 2 "kept: ~/.config/tsukumogami/sessions-never-searched names it"
  [ ! -e "$fake/args" ] || fail "asked koto: $(cat "$fake/args")"
  name="before-remove: the last question, switched off"
  start
  echo off >"$switch"
  run over.sh runs
  expect 2 "$now_ok: removing finished sessions was switched off again"
  name="before-remove: the last question, niwa names no session"
  start
  ids=
  run over.sh runs
  expect 2 "$unsure niwa named no session"
  ids=$W
  meanwhile copy "an unrelated record that's cut off" 2 "$record_came" \
    'mkdir -p "$HOME/.koto/sessions/other/ctx/koto/decisions"; printf "{\"kind\":" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"'
  meanwhile copy "a record is gone" 2 "$record_came" 'rm "$HOME/.koto/sessions/other/ctx/koto/decisions/000000000001"' \
    'mkdir -p "$home/.koto/sessions/other/ctx/koto/decisions"; echo "{}" >"$home/.koto/sessions/other/ctx/koto/decisions/000000000001"'
  meanwhile copy "its transcript is gone" 2 "$not_read" 'rm "$HOME/.claude/projects/p/'"$W"'.jsonl"'
  if [ "$(id -u)" != 0 ]; then
    meanwhile copy "the switch file can't be read any more" 2 "$not_read" 'chmod 000 "$HOME/.config/tsukumogami/remove-finished-sessions"'
  fi
  meanwhile copy "an unrelated session's new record beside an older one" 0 "finished: checked again" \
    'echo "{\"kind\":\"judgment\",\"subject\":{\"what\":\"finished:x\"}}" >"$HOME/.koto/sessions/other/ctx/koto/decisions/000000000002"' \
    'mkdir -p "$home/.koto/sessions/other/ctx/koto/decisions"; echo "{}" >"$home/.koto/sessions/other/ctx/koto/decisions/000000000001"'
  # A session's id in a comment of that list doesn't put it on the list.
  meanwhile copy "a message, with its id in a comment" 2 "$message_came" 'echo "{}" >>"$HOME/.claude/projects/p/'"$W"'.jsonl"' 'echo "# $W" >>"$nevers"'
  name="pass: switched off during the look at the first one"
  start
  sibling a "$A"
  its_koto "decisions open" "[ \"\$4\" != 'anchor-$W' ] || [ ! -e $work/case/looked ] || echo off >$switch; [ \"\$4\" != 'anchor-$W' ] || : >$work/case/looked"
  path=$work/min
  pass unit a
  answered unit 2 "$switch_changed"
  answered a 2 "$now_ok: removing finished sessions was switched off again"
  [ ! -e "$home/.local/share/finished-session-notes/worker_a" ] || fail "copied the second one's notes"
  # niwa stops the script while the last look, with its longer time, goes on.
  name="before-remove: niwa stops it in the middle of the last look"
  start
  delivered
  ago 3600 "$sess"
  echo 30 >"$fake/questions.wait"
  set -m
  (cd "$root" && exec env -i PATH="$path" HOME="$home" GH_TOKEN=made-up TMPDIR="$work/case" NIWA_REMOVE_PATH="$inst" NIWA_SESSION_IDS="$W" NIWA_VERSION=900.71.0 \
    NIWA_REMOVE_STEP=reap "$shell" .niwa/answers/before-remove.sh >"$work/stopped" 2>/dev/null) &
  pid=$!
  set +m
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    [ -e "$memory/.late/.long" ] && break
    sleep 1
  done
  [ -e "$memory/.late/.long" ] || fail "the last look hadn't begun"
  sleep 1
  kill -KILL -- "-$pid"
  wait "$pid" 2>/dev/null && fail "exit 0"
  counted
  [ ! -s "$work/stopped" ] || fail "said $(cat "$work/stopped")"
  [ ! -e "$store" ] || fail "copied notes"
  [ -d "$inst/public/alpha" ] && [ -e "$notes/note.md" ] && [ -e "$inst/.niwa/retired.json" ] && [ -e "$sess" ] || fail "something of the session is gone"
  rm "$fake/questions.wait"
  # The note that the look was stopped is meant to stay: for 15 minutes nobody looks again.
  run before-remove.sh
  case $last in "$no_time the look was stopped") ;; *) fail "said: $last" ;; esac
  counted
  printf '%s\n%s\n' "$(($(date +%s) - 901))" "$no_time the look was stopped" >"$memory/unit"
  rm "$memory/.pass"
  rm -rf "$work/case/niwa-over".*
  run before-remove.sh
  expect 0 "finished: checked again, and 1 of its notes copied"
  [ -e "$copy/tmp/note.md" ] || fail "the notes aren't copied"
  [ ! -e "$memory/unit" ] && [ ! -e "$memory/.behind/unit" ] || fail "something of the stopped look is left"
  name="before-remove: another session's job folder"
  start
  edit "$home/.claude/jobs/11111111/state.json" '.sessionId = "x"'
  run before-remove.sh
  expect 2 "$unsure its job folder is another session's"
  name="before-remove: a job folder that's a link"
  start
  mv "$notes" "$home/elsewhere"
  ln -s "$home/elsewhere" "$notes"
  run before-remove.sh
  expect 2 "$lost"
  name="before-remove: cp fails, as on a full disk"
  start
  without cp
  printf '#!/bin/sh\nexit 1\n' | standin "$work/min/cp"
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
    printf '#!/bin/sh\nreal=%s\npart=%s\n%s\nexec "$real" "$@"\n' "$tools/$t" "$store/.part-$W" "$what" | standin "$work/min/$t"
    run before-remove.sh
    expect 2 "$lost: $says"
    [ ! -e "$copy" ] || fail "left a copy that isn't whole"
  done <<'EOF'
cp|"$real" "$@"; exit 1|a file can't be read, or the disk is full
cp|for d do :; done; head -c 3 "$1" >"$d/${1##*/}"; exit 0|a file can't be read, or the disk is full
date|if [ -d "$part" ]; then exit 0; fi|the time can't be read
date|if [ -d "$part" ]; then echo 17672; exit 0; fi|the time can't be read
date|if [ -d "$part" ]; then echo $(($("$real" +%s) + 60)); exit; fi|it took too long
date|if [ -d "$part" ]; then echo $(($("$real" +%s) - 60)); exit; fi|it took too long
date|if [ -s "$part/LEFT-OUT.txt" ] && [ ! -e "$part/.queue" ]; then echo $(($("$real" +%s) + 60)); exit; fi|it took too long
tr|if [ "$1" = -d ]; then exit 0; fi|a file can't be read
grep|if [ "$1" = -Eic ]; then echo 0; exit 2; fi|a file can't be read
grep|if [ "$1" = -Eic ]; then "$real" "$@" >"$part/g"; head -n 1 "$part/g"; exit 1; fi|a file can't be read
grep|if [ "$1" = -Eic ]; then echo "/dev/null:0"; exit 1; fi|a file can't be read
mv|case $1 in *.sizes) exit 0 ;; esac|a file can't be read, or the disk is full
mv|case $1 in *.sizes) ;; *"$part"*) exit 0 ;; esac|the copy can't be put in its place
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
  # recorded NAME: it says so, and how that's taken back.
  recorded() {
    expect 0 "owner or an unread answer, take this back: sh "
    case $said in *"Recorded: $1 is finished.
If any koto run of this session, also one outside its folders, has an open question to the
"*"/finished.sh --undo $1") ;; *"/finished.sh' --undo $1") ;; *) fail "printed: $said" ;; esac
  }
  # wrote: what it recorded, with the time that it took itself as TIME.
  wrote() { sed "s/ as-of:$(date -u +%Y)-[0-9][0-9]-[0-9][0-9]T[0-9:]\{8\}Z/ as-of:TIME/" "$fake/writes"; }
  look=2026-01-02T11:45:00Z
  for by in worker_one "$W" unit; do
    name="finished: by the name $by"
    start
    run finished.sh "$by"
    recorded "$by"
    [ "$(wrote)" = "decisions record anchor-$M --kind judgment --outcome settled --subject what=finished:$W --evidence as-of:TIME" ] ||
      fail "wrote: $(cat "$fake/writes")"
  done
  name="finished: --undo"
  start
  jq '.decisions[0].status = "reversed"' "$fake/word" >"$fake/word.after"
  run finished.sh --undo worker_one
  expect 0 "Taken back: worker_one"
  [ "$(cat "$fake/writes")" = "decisions reverse anchor-$M d1 --in anchor-$M --reason not finished after all" ] || fail "wrote: $(cat "$fake/writes")"
  kept='.decisions += [.decisions[0] | .id = "d2" | .decision.id = "d2" | .decision.time = "2026-01-02T13:00:00.5Z" | .decision.subject.what |= sub("finished"; "keep")]'
  name="finished: --keep"
  start
  jq "$kept" "$fake/word" >"$fake/word.after"
  run finished.sh --keep worker_one
  expect 0 "Recorded: worker_one stays, whatever else says it's finished."
  [ "$(cat "$fake/writes")" = "decisions record anchor-$M --kind judgment --outcome settled --subject what=keep:$W" ] || fail "wrote: $(cat "$fake/writes")"
  run over.sh
  expect 2 "kept:"
  name="finished: --undo after --keep takes back both words"
  jq '.decisions[].status = "reversed"' "$fake/word" >"$fake/word.after"
  : >"$fake/writes"
  run finished.sh --undo worker_one
  expect 0 "Taken back: worker_one isn't kept any more, and nothing calls it finished either."
  [ "$(cat "$fake/writes")" = "decisions reverse anchor-$M d1 --in anchor-$M --reason it needn't stay any more
decisions reverse anchor-$M d2 --in anchor-$M --reason it needn't stay any more" ] || fail "wrote: $(cat "$fake/writes")"
  name="finished: --undo after --keep, and its koto request is closed"
  start
  request closed
  jq --arg m "anchor-$M" --arg s "keep:$W" '{v: 1, session: $m, decisions: [{id: "d2", status: "in-effect",
    decision: {id: "d2", kind: "judgment", outcome: "settled", subject: {what: $s}, time: "2026-01-02T13:00:00.5Z"}}]}' -n >"$home/new"
  cat "$home/new" >"$fake/word"
  run over.sh
  expect 2 "kept:"
  jq '.decisions[].status = "reversed"' "$fake/word" >"$fake/word.after"
  run finished.sh --undo worker_one
  expect 0 "Taken back: worker_one isn't kept any more"
  for m in over late last; do
    rm -rf "$home/.local/state"
    run over.sh "$m"
    expect 0 "finished: its koto request is closed"
  done
  while IFS='|' read -r how what after says; do
    name="finished: ${how:-the word}, and then $what"
    start
    edit "$fake/word" '.decisions = []'
    [ -z "$after" ] || jq "$after" "$fake/word" >"$fake/word.after"
    [ -n "$after" ] || : >"$fake/word.after"
    # shellcheck disable=SC2086
    run finished.sh $how worker_one
    counted
    [ "$rc" = 1 ] && [ -z "$said" ] || fail "exit $rc, printed: $said"
    grep -q "$says" "$work/err" || fail "said: $(cat "$work/err")"
  done <<EOF
|koto doesn't show it|.|it does NOT count
--keep|koto doesn't show it|.|it does NOT count
|koto can't list it||can't say now whether it counts
--keep|koto can't list it||can't say now whether it counts
|a record is damaged|.decisions = [{status: "unreadable", id: "000000000002"}]|it does NOT count
EOF
  # The keep list knows no ids, so the advice names the instance's folder.
  while IFS='|' read -r how by after says; do
    name="finished: ${how:-the word} by ${by%%-*}, and the advice about the keep list"
    start
    [ -n "$how" ] || edit "$fake/word" '.decisions = []'
    if [ -n "$after" ]; then jq "$after" "$fake/word" >"$fake/word.after"; else : >"$fake/word.after"; fi
    # shellcheck disable=SC2086
    run finished.sh $how "$by"
    counted
    [ "$rc" = 1 ] && [ -z "$said" ] || fail "exit $rc, printed: $said"
    grep -q "put $says on this machine's keep list" "$work/err" || fail "said: $(cat "$work/err")"
  done <<EOF
|$W|.|unit
|worker_one|.|worker_one
--undo|$W|.|unit
--undo|$W||unit
--undo|$W|.decisions = [{status: "unreadable", id: "000000000002"}]|unit
EOF
  name="finished: by its id, and the folder's name can't be read"
  start
  edit "$sess" '.instance_path = 3'
  run finished.sh "$W"
  counted
  [ "$rc" = 1 ] && [ -z "$said" ] && [ ! -e "$fake/writes" ] || fail "exit $rc, printed: $said"
  name="finished: --keep, and one of koto's records is damaged"
  start
  jq "$kept"' | .decisions += [{status: "unreadable", id: "000000000009"}]' "$fake/word" >"$fake/word.after"
  run finished.sh --keep worker_one
  counted
  [ "$rc" = 1 ] && [ -z "$said" ] && grep -q "stays until that's repaired" "$work/err" || fail "exit $rc, said: $(cat "$work/err")"
  while IFS='|' read -r what after says; do
    name="finished: --undo, and then $what"
    start
    [ -z "$after" ] || jq "$after" "$fake/word" >"$fake/word.after"
    [ -n "$after" ] || : >"$fake/word.after"
    run finished.sh --undo worker_one
    counted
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
    prepare "$change"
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
  # A session that asked the owner something: the first call records nothing.
  plain="decisions record anchor-$M --kind judgment --outcome settled --subject what=finished:$W"
  mark="shirabe question seen anchor-$M:000000000009 --in anchor-$M"
  second=" --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine $W"
  confirms="the manager confirms that the session's run stayed on this machine."
  # step WHAT CHANGE [ARGS]: a call after CHANGE that must record nothing.
  step() {
    name="finished: $1"
    start
    prepare "$2"
    shift 2
    run finished.sh "$@" worker_one
    refuses "nothing is recorded"
  }
  # shows TEXT, lacks TEXT: in what it printed.
  shows() { case $said in *"$1"*) ;; *) fail "didn't print: $1, but: $said" ;; esac; }
  lacks() { case $said in *"$1"*) fail "printed: $1" ;; esac; }
  step "an answer that nobody has read" 'asks "$O"; answers 2026-01-02T11:00:00Z'
  for text in "    | Which" "    | a" "  $mark" "$confirms" "none listed" "$second" "one at a time, with no other koto" "worked on from another machine"; do shows "$text"; done
  # All of what was asked and answered is shown.
  step "a question with options, and an answer that picks one" 'asks "$O"; answers 2026-01-02T11:00:00Z; edit "$history" ".question += {label: \"the-label\", problem: \"the-problem\", context: \"the-context\", options: [{label: \"left\", description: \"goes left\"}, {label: \"right\", description: \"goes right\"}]} | .entries[-1] += {option: \"right\", meaning: \"the-meaning\"} | .answer = .entries[-1]"'
  for text in the-label "    | Which" the-problem the-context "left: goes left" "right: goes right" the-meaning "    | a"; do shows "$text"; done
  # The command it names can be copied as it stands, from any folder.
  odd="a b's \$x"
  step "a folder with odd characters" 'mv "$root" "$work/case/$odd"; root=$work/case/$odd; inst=$root/unit; sess=$root/.niwa/sessions/$W.json; edit "$sess" ".instance_path = \$p" --arg p "$inst"; script_dir=$root/.niwa/answers; asks "$O"; answers 2026-01-02T11:00:00Z'
  line=$(printf '%s\n' "$said" | grep -- '--read id-m/000000000009 ')
  eval "set -- $line"
  [ "$2" = "$root/.niwa/answers/finished.sh" ] && [ "$3" = --as-of ] && [ "$5" = --read ] && [ "$#" = 9 ] || fail "names the command $line"
  step "and the runs that continued elsewhere are shown" 'asks "$O"; answers 2026-01-02T11:00:00Z; printf "# x\n\nother-run\nrun.two\n" >"$runs_away"'
  shows "  other-run
  run.two"
  lacks "none listed"
  lacks "# x"
  step "the same, and some are never searched" 'asks "$O"; answers 2026-01-02T11:00:00Z; printf "other-run\nrun.two\n" >"$runs_away"; echo "$C" >"$nevers"'
  lacks "other-run"
  lacks "run.two"
  compared="  not shown, because some sessions on this machine are never searched. Compared were, of the
  koto runs that are here: those in the instance of this session, those that koto notes as held by
  it or by the session that started it, and those in which koto notes a question of it
"
  asks_first="If the session made any other koto run, or one that isn't here any more, or if the session that
started it did, ask this machine's director whether that run is listed, before you confirm.
If "
  shows "$compared"
  # Right before the confirmation.
  shows "or an unread answer.
${asks_first}both are so"
  shows "$second"
  # Nothing connects this one to the session, so only the instruction speaks of it.
  step "a listed run that nothing connects to it" 'asks "$O"; answers 2026-01-02T11:00:00Z; log_of far-away; echo far-away >"$runs_away"; echo "$C" >"$nevers"'
  lacks "far-away"
  shows "$compared"
  shows "$asks_first"
  shows "$second"
  # It says what was compared, and nothing about what that showed.
  for where in 'removed r9; edit "$copies" ".accepted = []"; echo r9 >"$runs_away"' \
    'asks "$O"; answers 2026-01-02T11:00:00Z; removed r9; edit "$copies" ".accepted = []"; echo r9 >"$runs_away"' \
    'asks "$O"; answers 2026-01-02T11:00:00Z; in_starters_unit near; rm "$root/.niwa/sessions/$M.json"; echo near >"$runs_away"' \
    'asks "$O"; answers 2026-01-02T11:00:00Z; in_starters_unit near; rm -r "$root/boss"; echo near >"$runs_away"'; do
    step "it says what was compared, and claims no result: $where" "$where; echo \"\$C\" >\"\$nevers\""
    shows "$compared"
    shows "$asks_first"
    shows "--stayed-on-this-machine $W"
    for text in "None" "them is" "  r9" "  near"; do lacks "$text"; done
  done
  if [ "$(id -u)" != 0 ]; then
    # Without the right to list it, the search for gone runs stops first.
    for way in "000 whether a koto run that asked the owner something is gone" "400 it can't be read which session holds a koto run"; do
      step "a note on who holds a run that can't be read: $way" 'asks "$O"; answers 2026-01-02T11:00:00Z; into=$home/.koto/sessions/side/ctx/koto/links/held-by; mkdir -p "$into"; chmod "${way%% *}" "$into"; echo side >"$runs_away"'
      grep -q "couldn't check: .*${way#* }" "$work/err" || fail "said: $(cat "$work/err")"
      lacks "--stayed-on-this-machine"
    done
  fi
  # Each run that this speaks of keeps the session if it's listed.
  holds='held side "$W"; log_of side; listed=side'
  for never in "" "$C"; do
    for where in 'in_unit r5; log_of r5; listed=r5' 'in_starters_unit near; log_of near; listed=near' "$holds" 'held_by_manager lead; log_of lead; listed=lead' \
      'listed=anchor-$W' 'listed=anchor-$M' 'asks far; answers 2026-01-02T11:00:00Z; listed=far'; do
      step "a listed run, never searched: $never, $where" "asks \"\$O\"; answers 2026-01-02T11:00:00Z; $where; echo \"\$listed\" >\"\$runs_away\"; : >\"\$nevers\"; [ -z \"\$never\" ] || echo \"\$never\" >\"\$nevers\""
      grep -q "was continued on another machine" "$work/err" || fail "said: $(cat "$work/err")"
      lacks "--stayed-on-this-machine"
    done
  done
  step "an answer that's cited: only the confirmation is missing" 'asks "$O"; answers 2026-01-02T11:00:00Z; cites "anchor-$M"'
  shows "$confirms"
  shows " --no-unread-answers-outside --stayed-on-this-machine $W"
  lacks "--read"
  lacks "question seen"
  step "without the confirmation" 'asks "$O"; answers 2026-01-02T11:00:00Z' --as-of $look --read id-m/000000000009
  shows "$second"
  step "without the ids" 'asks "$O"; answers 2026-01-02T11:00:00Z' --as-of $look --no-unread-answers-outside --stayed-on-this-machine
  shows "$second"
  step "with another id" 'asks "$O"; answers 2026-01-02T11:00:00Z' --as-of $look --read id-m/000000000008 --no-unread-answers-outside --stayed-on-this-machine
  step "the id is part of a longer one" 'asks "$O"; answers 2026-01-02T11:00:00Z' --as-of $look --read xid-m/0000000000091 --no-unread-answers-outside --stayed-on-this-machine
  step "a second answer came in between" 'asks "$O"; answers 2026-01-02T11:00:00Z; in_unit r5; asks r5; answers 2026-01-02T11:00:00Z person 000000000010' --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine
  shows " --read id-m/000000000009,id-m/000000000010 --no-unread-answers-outside --stayed-on-this-machine $W"
  # The mark is printed only where koto takes it.
  step "a program answered" 'asks "$O"; answers 2026-01-02T11:00:00Z program'
  shows "$second"
  lacks "question seen"
  step "an answer that isn't verified" 'asks "$O"; answers 2026-01-02T11:00:00Z; edit "$history" ".entries[-1].reading = \"unverified\""'
  lacks "question seen"
  step "an answer in a run of its starter" 'held_by_manager lead; asks "$O"; answers 2026-01-02T11:00:00Z person 000000000009 lead'
  lacks "question seen"
  step "an answer in its own run" 'in_unit r5; asks r5; answers 2026-01-02T11:00:00Z person 000000000009 r5'
  shows "  shirabe question seen r5:000000000009 --in anchor-$M"
  # The owner's text is data: marked on every line, and nothing in it that a
  # terminal would act on.
  step "a text with control characters" 'asks "$O"; answers 2026-01-02T11:00:00Z; edit "$history" ".entries[-1].text = \"one\\u001b[2J\\u0007\\u202e\\u009b1m\\r\\n  sh evil.sh\\n\$(touch /x)\""'
  shows "    | one<U+1B>[2J<U+7><U+202E><U+9B>1m"
  shows "    |   sh evil.sh"
  shows '    | $(touch /x)'
  [ "$(printf '%s' "$said" | tr -d '[:print:]\n' | wc -c)" -eq 0 ] || fail "printed a control character"
  step "a very long text" 'asks "$O"; answers 2026-01-02T11:00:00Z; edit "$history" ".entries[-1].text = \"x\" * 9000"'
  [ "$(printf '%s' "$said" | tr -cd x | wc -c)" -ge 9000 ] || fail "didn't print all of it"
  step "an answer without a text" 'asks "$O"; answers 2026-01-02T11:00:00Z; edit "$history" "del(.entries[-1].text)"'
  shows "  The answer:
    (no text)"
  step "a question that was settled from the owner's words" 'asks "$O"; settles 2026-01-02T11:00:00Z'
  shows "    | go on"
  shows "$second"
  lacks "question seen"
  step "the run that asked is gone" 'removed r9; : >"$home/.config/tsukumogami/runs-continued-elsewhere"' --as-of $look --no-unread-answers-outside --stayed-on-this-machine
  grep -q "removes it by hand" "$work/err" || fail "said: $(cat "$work/err")"
  step "only its transcript names a run that is gone" 'removed r9; edit "$copies" ".accepted = []"; says "koto init r9"' --as-of $look --no-unread-answers-outside --stayed-on-this-machine
  grep -q "removes it by hand" "$work/err" || fail "said: $(cat "$work/err")"
  lacks "koto init"
  step "the question's options and what it was about" 'asks "$O"; answers 2026-01-02T11:00:00Z; edit "$history" ".question += {problem: \"Two ways.\", context: \"A test.\", options: [{label: \"a\", description: \"The first one.\"}]}"'
  for text in "    | Two ways." "    | A test." "    | a: The first one."; do shows "$text"; done
  step "what the options mean and why they're there" 'asks "$O"; answers 2026-01-02T11:00:00Z; edit "$history" ".question += {question: \"the-question\", options: [{label: \"a\", description: \"One.\", meaning: \"confirmed\", reason: \"It is first.\"}, {label: \"b\", reason: \"It is second.\"}]}"'
  for text in "    | the-question" "    | a: One.; confirmed; It is first." "    | b: It is second."; do shows "$text"; done
  # The names of runs that continued elsewhere are only shown, for the confirmation.
  ask_it='removed r9; edit "$copies" ".accepted = []"; f=$home/.config/tsukumogami/runs-continued-elsewhere'
  for change in 'rm "$f"' 'printf "one\ntwo words\n" >"$f"' 'rm "$f"; mkdir "$f"' 'rm "$f"; echo one >"$home/x"; ln -s "$home/x" "$f"'; do
    step "it asked nothing, and the list of runs isn't usable: $change" "$ask_it; $change"
    grep -q "runs-continued-elsewhere" "$work/err" || fail "said: $(cat "$work/err")"
    lacks "  one"
    lacks "--stayed-on-this-machine"
  done
  for never in "" "$C"; do
    for who in "$O" "anchor-$M"; do
      step "it asked nothing, and the list names $who; never searched: $never" "$ask_it; echo $who >\"\$f\"; echo $never >\"\$nevers\""
      grep -q "was continued on another machine" "$work/err" || fail "said: $(cat "$work/err")"
      lacks "--stayed-on-this-machine"
    done
  done
  step "it asked nothing, and the list of runs is empty" "$ask_it; : >\"\$f\""
  shows "  none listed
"
  # Its command is good to copy only with a plain name or id.
  for w in "$wild" "worker one" 'x;y' '$(x)'; do
    name="finished: a session whose name is $(printf '%s' "$w" | cat -v)"
    start
    edit "$sess" '.session_name = $n' --arg n "$w"
    run finished.sh "$w"
    recorded "$W"
    asks "$O"
    answers 2026-01-02T11:00:00Z
    rm -f "$fake/writes"
    run finished.sh "$w"
    refuses "nothing is recorded"
    shows "$second"
    lacks "$w"
    run finished.sh "$w x"
    refuses "no session here is of that name"
  done
  for w in "$wild" "a b" "a
b" 'x;y' "-x" 3; do
    name="finished: a session whose id is $(printf '%s' "$w" | cat -v)"
    start
    edit "$sess" '.session_id = $n' --arg n "$w"
    [ "$w" != 3 ] || edit "$sess" '.session_id = ["x y"]'
    run finished.sh worker_one
    [ -z "$said" ] || fail "printed: $said"
    refuses "^finished.sh: "
    grep -qF -- "--undo" "$work/err" && fail "named a command"
  done
  step "an answer's id isn't one" 'asks "$O"; answers 2026-01-02T11:00:00Z; edit "$history" ".entries[-1].session_id = \"x y\""'
  lacks "finished.sh --"
  # What koto itself says is shown only while no session is never searched.
  name="finished: koto fails, and what it says is shown"
  start
  echo "error: no such session" >"$fake/origin.err"
  echo 1 >"$fake/origin.rc"
  run finished.sh worker_one
  refuses "koto can't say which session started worker_one"
  grep -qx "error: no such session" "$work/err" || fail "said: $(cat "$work/err")"
  echo "error: $wild" >"$fake/origin.err"
  run finished.sh worker_one
  refuses "koto can't say which session started worker_one"
  grep -q "^error: x?.2J?*y\$" "$work/err" || fail "said: $(cat -v "$work/err")"
  step "a character that isn't known" 'asks "$O"; answers 2026-01-02T11:00:00Z; edit "$history" ".entries[-1].text = \"\\ue000\""'
  shows "    | <U+E000>"
  step "another session of its instance is on the keep list" 'jq --arg i "$B" ".session_id = \$i | .session_name = \"kept_one\"" "$sess" >"$root/.niwa/sessions/$B.json"; asks "$O"; answers 2026-01-02T11:00:00Z; echo "keep kept_one" >>"$switch"' --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine
  lacks "    | "
  step "koto can't say whether a run is gone" 'removed r9; echo 1 >"$copies.rc"'
  grep -q "couldn't check: koto can't say whether a koto run" "$work/err" || fail "said: $(cat "$work/err")"
  step "over.sh is cut off in an answer" 'printf "%s\n" "echo \"{\\\"id\\\": \"; exit 2" >"$root/.niwa/answers/over.sh"'
  grep -q "over.sh says: nothing at all" "$work/err" || fail "said: $(cat "$work/err")"
  # The keep list, by each of the names that it may use.
  step "it's on the keep list, and called read" 'asks "$O"; answers 2026-01-02T11:00:00Z; echo "keep worker_one" >>"$switch"' --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine
  lacks "    | "
  step "the switch file can't be used" 'asks "$O"; answers 2026-01-02T11:00:00Z; echo "keep" >>"$switch"'
  lacks "    | "
  step "the switch file is missing" 'asks "$O"; answers 2026-01-02T11:00:00Z; rm "$switch"'
  shows "$second"
  step "another session is on the keep list" 'asks "$O"; answers 2026-01-02T11:00:00Z; printf "off\nkeep other\n" >"$switch"'
  shows "$second"
  for keep in worker_one unit other_name; do
    name="finished: the keep list has $keep"
    start
    asks "$O"
    answers 2026-01-02T11:00:00Z
    edit "$launch" 'if $k == "other_name" then .session_name = $k else . end' --arg k "$keep"
    echo "keep $keep" >>"$switch"
    run finished.sh worker_one
    recorded worker_one
    shows "keep list names worker_one or another session of its instance, so it stays"
    lacks "    | "
    [ "$(wrote)" = "$plain --evidence as-of:TIME" ] || fail "wrote: $(cat "$fake/writes")"
    ! grep -qE 'decisions (history|copies)|session dir' "$fake/args" || fail "asked: $(cat "$fake/args")"
    run over.sh full
    expect 2 "kept: this machine's keep list names it"
  done
  step "it's never searched, and called read" 'asks "$O"; answers 2026-01-02T11:00:00Z; echo "$W" >"$nevers"' --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine
  lacks "    | "
  step "no list of those that are never searched" 'asks "$O"; answers 2026-01-02T11:00:00Z; rm "$nevers"'
  lacks "    | "
  step "its starter is never searched" 'asks "$O"; answers 2026-01-02T11:00:00Z; echo "$M" >"$nevers"'
  lacks "    | "
  step "only one of the two is confirmed" 'asks "$O"; answers 2026-01-02T11:00:00Z' --as-of $look --read id-m/000000000009 --stayed-on-this-machine
  step "only the other one is confirmed" 'asks "$O"; answers 2026-01-02T11:00:00Z' --as-of $look --read id-m/000000000009 --no-unread-answers-outside
  step "nobody knows whose an answer on this machine is" 'removed r9; : >"$home/.config/tsukumogami/runs-continued-elsewhere"; edit "$copies" ".accepted = []"'
  shows "sh .niwa/answers/finished.sh --as-of "
  shows "Z --no-unread-answers-outside --stayed-on-this-machine $W"
  name="finished: it's never searched"
  start
  asks "$O"
  answers 2026-01-02T11:00:00Z
  echo "$W" >"$nevers"
  run finished.sh worker_one
  recorded worker_one
  shows "never searched names worker_one or another session of its instance, so it stays"
  lacks "    | "
  ! grep -qE 'decisions (history|copies)|session (dir|list|needed)' "$fake/args" || fail "asked: $(cat "$fake/args")"
  # While some session is never searched, an answer is shown only from a place that
  # can't be that session's.
  for change in 'asks "$O"; answers 2026-01-02T11:00:00Z person 000000000009 "anchor-$B"' 'asks "$O"; answers 2026-01-02T11:00:00Z person 000000000009 far' \
    'asks "anchor-$B"; answers 2026-01-02T11:00:00Z' 'asks far; answers 2026-01-02T11:00:00Z; held far "$B"' \
    'held_by_manager lead; asks "$O"; answers 2026-01-02T11:00:00Z person 000000000009 lead; held lead "$B"' \
    'held_by_manager "anchor-$B"; asks "$O"; answers 2026-01-02T11:00:00Z person 000000000009 "anchor-$B"' \
    'in_unit r5; asks "$O"; answers 2026-01-02T11:00:00Z person 000000000009 r5; held r5 "$B"'; do
    step "another one is never searched, and: $change" "$change"'; echo "$B" >"$nevers"' --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine
    lacks "    | "
    grep -q "an answer of the owner's can't be shown here; tell this machine's director" "$work/err" || fail "said: $(cat "$work/err")"
  done
  for change in 'asks "$O"; answers 2026-01-02T11:00:00Z' 'asks "$O"; answers 2026-01-02T11:00:00Z person 000000000009 "anchor-$A"' \
    'held_by_manager lead; asks "$O"; answers 2026-01-02T11:00:00Z person 000000000009 lead' 'asks far; answers 2026-01-02T11:00:00Z' \
    'in_unit r5; asks "$O"; answers 2026-01-02T11:00:00Z person 000000000009 r5'; do
    step "another one is never searched, and it's shown: $change" "$change"'; echo "$B" >"$nevers"'
    shows "    | a"
    shows "$second"
  done
  # The time that the first step prints, and that the second one is given.
  at_1150='its date "case \$* in -u*) echo looked >>$fake/args; echo 2026-01-02T11:50:00Z; exit ;; esac; exec \$real \"\$@\""'
  own='asks "$O"; answers 2026-01-02T11:00:00Z'
  nobodys='removed r9; edit "$copies" ".accepted = []"; : >"$runs_away"'
  for story in "$own" "$nobodys"; do
    reads=
    [ "$story" = "$nobodys" ] || reads="--read id-m/000000000009 "
    step "the time is from before it reads what was asked: $story" "$story; $at_1150"
    shows "finished.sh --as-of 2026-01-02T11:50:00Z $reads--no-unread-answers-outside --stayed-on-this-machine $W"
    [ "$(grep -nE 'decisions (history|copies|open)|session (needed|dir|list)' "$fake/args" | head -n 1 | cut -d: -f1)" -gt "$(grep -n '^looked$' "$fake/args" | head -n 1 | cut -d: -f1)" ] ||
      fail "read first: $(cat "$fake/args")"
    for at in "" x 2026-01-02 2026-01-02T11:45:00 2026-01-02T11:45:00.5Z 2026-02-31T11:45:00Z 2999-01-01T00:00:00Z '2026-01-02T11:45:00Z;x'; do
      # shellcheck disable=SC2086
      step "its time is '$at': $story" "$story; $at_1150" --as-of "$at" $reads--no-unread-answers-outside --stayed-on-this-machine
      shows "finished.sh --as-of 2026-01-02T11:50:00Z $reads--no-unread-answers-outside --stayed-on-this-machine $W"
      [ -z "$at" ] || lacks "$at --"
    done
    # shellcheck disable=SC2086
    step "without the time: $story" "$story; $at_1150" $reads--no-unread-answers-outside --stayed-on-this-machine
    shows "finished.sh --as-of 2026-01-02T11:50:00Z $reads--no-unread-answers-outside --stayed-on-this-machine $W"
    step "only with the time: $story" "$story" --as-of $look
    step "the clock can't be read: $story" "$story; "'its date "case \$* in -u*) exit 1 ;; esac; exec \$real \"\$@\""'
    lacks "finished.sh --as-of"
  done
  name="finished: nobody knows whose an answer is, and it was there at the first step"
  start
  prepare "$nobodys"
  run finished.sh --as-of $look --no-unread-answers-outside --stayed-on-this-machine worker_one
  recorded worker_one
  [ "$(cat "$fake/writes")" = "$plain --evidence as-of:$look --evidence no-unread-answers-outside --evidence stayed-on-this-machine" ] || fail "wrote: $(cat "$fake/writes")"
  for at in 11:45:00 11:45:00.5 11:59:59 13:00:00; do
    step "nobody knows whose an answer is, and it came after the first step, at $at" "$nobodys; edit \"\$aimed\" '.time = \"2026-01-02T${at}Z\"'" \
      --as-of $look --no-unread-answers-outside --stayed-on-this-machine
    grep -q "the owner answered something since the first step; run finished.sh again with nothing but the session" "$work/err" || fail "said: $(cat "$work/err")"
    run finished.sh worker_one
    refuses "nothing is recorded yet"
  done
  step "an answer to its own question came after the first step" "$own" --as-of $look --no-unread-answers-outside --stayed-on-this-machine
  shows "$second"
  # What over.sh can't look at.
  step "a question that's still open" 'asks "$O"' --as-of $look --no-unread-answers-outside --stayed-on-this-machine
  step "koto fails" 'asks "$O"; answers 2026-01-02T11:00:00Z; echo 1 >"$history.rc"' --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine
  step "no list of runs that continued elsewhere" 'asks "$O"; answers 2026-01-02T11:00:00Z; rm "$runs_away"' --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine
  shows "    | a"
  grep -q "runs-continued-elsewhere" "$work/err" || fail "said: $(cat "$work/err")"
  # A damaged record that's aimed at a question, in both steps.
  for story in 'aimed_in "anchor-$W"' 'aimed_in "anchor-$B"' 'asks "$O"; answers 2026-01-02T11:00:00Z; aimed_in "anchor-$B"' passed_up; do
    while IFS= read -r how <&3; do
      why="koto can't say whether a koto run that asked the owner something is gone"
      # The look for the runs that may hold a question comes first, and goes there too.
      [ "$how" != "is below a folder that can't be read" ] || why="koto's runs can't all be searched for its questions"
      step "$story: that record $how" "$story; spoiled \"\$how\""
      grep -qF "$why" "$work/err" || fail "said: $(cat "$work/err")"
      lacks "finished.sh --as-of"
      step "$story: that record $how, in the second step" "$story; spoiled \"\$how\"" --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine
      grep -qF "$why" "$work/err" || fail "said: $(cat "$work/err")"
    done 3<<EOT
$all_spoiled
EOT
  done
  step "its run is on that list" 'asks "$O"; answers 2026-01-02T11:00:00Z; echo "$O" >"$runs_away"' --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine
  step "a log shows another machine" 'asks "$O"; answers 2026-01-02T11:00:00Z; log_of "$O" "(.payload.machine | strings) = \"there\""' --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine
  step "over.sh isn't there" 'rm "$root/.niwa/answers/over.sh"'
  # The second step.
  name="finished: the answer was read, and its run stayed here"
  start
  asks "$O"
  answers 2026-01-02T11:00:00Z
  run finished.sh --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine worker_one
  recorded worker_one
  [ "$(cat "$fake/writes")" = "$plain --evidence read:id-m/000000000009 --evidence as-of:$look --evidence no-unread-answers-outside --evidence stayed-on-this-machine" ] || fail "wrote: $(cat "$fake/writes")"
  name="finished: with an id that isn't unread any more"
  start
  asks "$O"
  answers 2026-01-02T11:00:00Z
  run finished.sh --as-of $look --read id-m/000000000008,id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine worker_one
  recorded worker_one
  [ "$(cat "$fake/writes")" = "$plain --evidence read:id-m/000000000009 --evidence as-of:$look --evidence no-unread-answers-outside --evidence stayed-on-this-machine" ] || fail "wrote: $(cat "$fake/writes")"
  name="finished: the command as it was printed, after the marks"
  start
  asks "$O"
  answers 2026-01-02T11:00:00Z
  cites "anchor-$M"
  run finished.sh --as-of $look --read id-m/000000000009 --no-unread-answers-outside --stayed-on-this-machine worker_one
  recorded worker_one
  [ "$(cat "$fake/writes")" = "$plain --evidence as-of:$look --evidence no-unread-answers-outside --evidence stayed-on-this-machine" ] || fail "wrote: $(cat "$fake/writes")"
  name="finished: every answer is cited, and its run stayed here"
  start
  asks "$O"
  answers 2026-01-02T11:00:00Z
  cites "$O"
  run finished.sh --as-of $look --no-unread-answers-outside --stayed-on-this-machine worker_one
  recorded worker_one
  [ "$(cat "$fake/writes")" = "$plain --evidence as-of:$look --evidence no-unread-answers-outside --evidence stayed-on-this-machine" ] || fail "wrote: $(cat "$fake/writes")"
  name="finished: its instance is gone"
  start
  asks "$O"
  answers 2026-01-02T11:00:00Z
  rm -rf "$inst"
  run finished.sh worker_one
  recorded worker_one
  name="finished: --keep doesn't look at the answers"
  start
  asks "$O"
  answers 2026-01-02T11:00:00Z
  jq "$kept" "$fake/word" >"$fake/word.after"
  run finished.sh --keep worker_one
  expect 0 "Recorded: worker_one stays"
  for args in "--as-of" "--as-of worker_one" "--keep --as-of $look worker_one" "--undo --as-of $look worker_one" "--read" "--read worker_one" "--no-unread-answers-outside --stayed-on-this-machine" "--keep --no-unread-answers-outside --stayed-on-this-machine worker_one" "--other worker_one"; do
    name="finished: called with $args"
    start
    # shellcheck disable=SC2086
    run finished.sh $args
    refuses "usage:"
  done
  name="finished: a name two sessions have"
  start
  jq ".session_id = \"$C\"" "$sess" >"$root/.niwa/sessions/$C.json"
  run finished.sh worker_one
  refuses "more than one session"

  # --- finished-list.sh ---
  # record NAME ID [FILTER]: another session of niwa's. live ID STATUS [PID]: it
  # runs, as this test does.
  record() {
    mkdir "$root/$1"
    jq --arg n "$1" --arg i "$2" --arg p "$root/$1" ".session_id = \$i | .instance_name = \$n | .instance_path = \$p | .session_name = \$n + \"_one\" | ${3:-.}" \
      "$sess" >"$root/.niwa/sessions/$2.json"
  }
  live() {
    jq -n --arg i "$1" --arg s "$2" --argjson p "${3:-$$}" --arg c "${4:-/elsewhere}" '{pid: $p, sessionId: $i, status: $s, cwd: $c}' \
      >"$home/.claude/sessions/$1.json"
  }
  name="finished-list: a session that's never searched holds the last run too"
  start
  jq -nc --arg d "$inst" '{sessions: [{id: "r1", status: "terminal", state: "done", execution_dir: $d, parent_workflow: null,
    finished_at: "2026-01-02T10:50:00Z"}]}' >"$fake/runs"
  runlog r1 ci_monitor "done" '{"reason": "All checks passed."}'
  echo "$B" >"$nevers"
  held r1 "$W"
  held r1 "$B"
  run finished-list.sh
  counted
  case $said in *"All checks passed"*) fail "printed: $said" ;; *"Would go (1)"*"(left out, because a session that's never searched holds that run)"*) ;; *) fail "printed: $said" ;; esac
  name="finished-list: every group"
  start
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  jq -n --arg t "$now" '{asked_at: $t, stopped_since: $t}' >"$inst/.niwa/unit.json"
  record manage "$C" '.dispatch_role = "manager"'
  record lost "$A"
  rmdir "$root/lost"
  record busy "$B"
  record turns cccccccc-1111-4111-8111-111111111111
  record resumed dddddddd-1111-4111-8111-111111111111
  live "$B" busy
  live cccccccc-1111-4111-8111-111111111111 idle
  # It runs under a new id, but in its instance.
  live eeeeeeee-1111-4111-8111-111111111111 shell "$$" "$root/resumed/public"
  # This one ended without clearing its file away.
  live "$W" busy 999999999
  printf 'on\nkoto 900.62.0\nkeep lost_one\n' >"$switch"
  jq -nc --arg d "$inst" '{sessions: [{id: "r1", status: "terminal", state: "done", execution_dir: $d, parent_workflow: null,
    finished_at: "2026-01-02T10:50:00Z"}]}' >"$fake/runs"
  runlog r1 ci_monitor "done" '{"reason": "All checks passed. One clause is still owed."}'
  run finished-list.sh
  counted
  [ "$rc" = 0 ] && [ ! -s "$work/err" ] || fail "exit $rc: $(cat "$work/err")"
  printf '%s\n' "$said" | sed 's/niwa asked [0-9]* minutes ago/niwa asked N minutes ago/' >"$work/got"
  cat >"$work/want" <<'EOF'
Removing finished sessions is switched on on this machine.
niwa makes its own checks afterwards, for unsaved work and running programs among others,
and may keep some of the sessions under "Would go".

Would go (1)
  remove worker_one: finished: the session that started it says so; no open question found that it asked, passed on or was asked, and koto lists none (niwa asked N minutes ago)
    its last koto run says: All checks passed. One clause is still owed.

Would go with the line automatic too (0)

Stays (1)
  keep manage_one: kept: a director or manager is never removed automatically (niwa hasn't asked yet)

Couldn't check (1)
  keep lost_one: couldn't check: its instance isn't there (niwa hasn't asked yet)

In use, between turns (2)
  resumed_one
  turns_one

In use, working (1)
  busy_one
EOF
  cmp -s "$work/got" "$work/want" || fail "printed: $(diff "$work/want" "$work/got")"
  name="finished-list: a running session that can't be read"
  for text in '' '{' '{"pid": "x"}' '{"sessionId": "x"}'; do
    printf '%s' "$text" >"$home/.claude/sessions/odd.json"
    run finished-list.sh
    counted
    case $said in *"Which sessions are in use couldn't be read for all of them"*) ;; *) fail "after '$text', printed: $said" ;; esac
  done
  rm "$home/.claude/sessions/odd.json"
  # It changes nothing: koto may only answer from this machine's copy where a
  # read of the shared store would refresh koto's files.
  # state: every file with its times and its content, but for the stand-in's own.
  state() {
    (cd "$work/case" && find . -path ./home/fake -prune -o -print | sort | while IFS= read -r f; do
      # shellcheck disable=SC2012
      ls -ldn "$f"
      if [ -f "$f" ] && [ ! -L "$f" ]; then cksum <"$f"; fi
    done)
  }
  for sw in 'printf "on\nkoto 900.62.0\nautomatic\n" >"$switch"' 'printf "off\nkoto 900.62.0\nkeep manage_one\n" >"$switch"' 'request open; auto'; do
    name="finished-list: --read-only, after: $sw"
    prepare "$sw"
    mkdir -p "$work/own"
    cp "$scripts/over.sh" "$scripts/automatic.sh" "$scripts/finished-list.sh" "$work/own/"
    mv "$root/.niwa/answers" "$work/case/answers"
    : >"$fake/calls"
    mkdir -p "$work/scratch"
    state >"$work/before"
    said=$(cd "$work" && env -i PATH="$path" HOME="$home" GH_TOKEN=made-up TMPDIR="$work/scratch" "$shell" "$work/own/finished-list.sh" --read-only "$root" 2>"$work/err")
    rc=$?
    state >"$work/after"
    mv "$work/case/answers" "$root/.niwa/answers"
    counted
    [ "$rc" = 0 ] && [ ! -s "$work/err" ] || fail "exit $rc: $(cat "$work/err")"
    cmp -s "$work/before" "$work/after" || fail "changed: $(diff "$work/before" "$work/after")"
    [ ! -e "$fake/writes" ] || fail "wrote to koto"
    [ -z "$(ls -A "$work/scratch")" ] || fail "left something behind"
    grep '^shared' "$fake/calls" | sort -u | grep -vx -e 'shared version' -e 'shared questions' -e 'shared needed' -e 'shared backend' -e 'shared request' &&
      fail "asked the shared store for something that refreshes koto's files"
    case $said in *"In use, between turns (2)"*) ;; *) fail "printed: $said" ;; esac
    case $said in *"niwa hasn't asked"* | *"niwa asked"*) ;; *) fail "printed: $said" ;; esac
  done
  name="finished-list: --read-only, without a workspace"
  start
  for args in "--read-only" "--read-only /nowhere" "--read-only $home" "--other $root" "$root"; do
    # shellcheck disable=SC2086
    run finished-list.sh $args
    refuses "^finished-list.sh: "
    [ -z "$said" ] || fail "printed: $said"
  done
  # The reasons that somebody can do something about are counted.
  while IFS='|' read -r what change line; do
    name="finished-list: $what"
    start
    asks "$O"
    answers 2026-01-02T11:00:00Z
    word_says 000000000009
    prepare "$change"
    run finished-list.sh
    counted
    [ "$rc" = 0 ] && [ ! -s "$work/err" ] || fail "exit $rc: $(cat "$work/err")"
    for text in "Couldn't be checked because" "Couldn't be checked for a koto run" "Stay because a run" "Stay because a koto run" "Stay until the manager"; do
      if [ -n "$line" ]; then case $line in "$text"*) continue ;; esac fi
      case $said in *"$text"*) fail "printed: $text" ;; esac
    done
    case $said in *"$line"*) ;; *) fail "printed: $said" ;; esac
  done <<'EOF'
nothing of that|:|
the index has no mark|edit "$history" '.unread = [{machine: "m", part: "completion mark of the index of aimed records", reason: "r"}]'|Couldn't be checked because koto's index of answers isn't marked complete: 1
no list of runs that continued elsewhere|rm "$runs_away"|Stay because a run was continued on another machine, or because that can't be told: 1
one of them is on it|echo "$O" >"$runs_away"|Stay because a run was continued on another machine, or because that can't be told: 1
a log doesn't say where it began|log_of "$O" 'del(.payload.machine)'|Stay because a run was continued on another machine, or because that can't be told: 1
a log isn't there|rm "$home/.koto/sessions/$O/koto-$O.state.jsonl"|Stay because a run was continued on another machine, or because that can't be told: 1
a log can't be read|echo 3 >>"$home/.koto/sessions/$O/koto-$O.state.jsonl"|Stay because a run was continued on another machine, or because that can't be told: 1
koto can't name this machine|echo 2 >"$fake/machine.rc"|Stay because a run was continued on another machine, or because that can't be told: 1
a file beside a log can't be read|echo "{" >"$home/.koto/sessions/$O/version.json"|Stay because a run was continued on another machine, or because that can't be told: 1
a run that asked is gone|removed r9|Stay because a koto run that asked the owner something isn't here any more: 1
its transcript names a run that is gone|removed r9; edit "$copies" ".accepted = []"; says r9|Stay because their transcripts name a koto run that isn't here any more and in which the owner was asked something: 1
its transcripts can't be searched|removed r9; edit "$copies" ".accepted = []"; echo x >"${script%.jsonl}"|Couldn't be checked for a koto run that asked the owner something and is gone: 1
its name has the words of a reason|edit "$sess" '.session_name = "fix-runs-continued-elsewhere"'; edit "$fake/word" ".decisions = []"|
its name reads like a reason|edit "$sess" '.session_name = "x: kept: a koto run that asked the owner something isn\u0027t here any more"'; edit "$fake/word" ".decisions = []"|
an answer came after the word, and nobody knows whose|removed r9; edit "$copies" ".accepted = []"; edit "$aimed" '.time = "2026-01-02T13:00:00Z"'|Stay until the manager confirms that no koto run made outside the session's own folders has an open question to the owner or an unread answer: 1
koto can't say whether one is|removed r9; echo 1 >"$copies.rc"|Couldn't be checked for a koto run that asked the owner something and is gone: 1
a run that asked is gone, and nobody recorded anything|removed r9; edit "$fake/word" ".decisions = []"|
it's never searched|echo "$W" >"$nevers"|Stay because the list of sessions that are never searched names them: 1
no list of those that are never searched|rm "$nevers"|Couldn't be checked because the list of sessions that are never searched can't be used, or names the session that started them: 1
its starter is never searched|echo "$M" >"$nevers"|Couldn't be checked because the list of sessions that are never searched can't be used, or names the session that started them: 1
nobody confirmed that nothing outside is unread|edit "$fake/word" 'del(.decisions[0].decision.evidence[-2])'|Stay until the manager confirms that no koto run made outside the session's own folders has an open question to the owner or an unread answer: 1
nobody confirmed it|edit "$fake/word" 'del(.decisions[0].decision.evidence[-1])'|Stay until the manager confirms that the session's run stayed on this machine: 1
EOF
  name="finished-list: koto's own words are passed on"
  start
  : >"$fake/questions"
  echo "error: the store said 503" >"$fake/questions.err"
  echo 1 >"$fake/questions.rc"
  run finished-list.sh
  counted
  case $said in *"  keep worker_one: $unsure"*"    koto says: error: the store said 503"*) ;; *) fail "printed: $said" ;; esac
  name="finished-list: koto can't decide whether a run is open"
  start
  echo "can't decide: session x is damaged" >"$fake/needed"
  echo 2 >"$fake/needed.rc"
  run finished-list.sh
  counted
  case $said in *"  keep worker_one: $unsure"*"    koto says: can't decide: session x is damaged"*) ;; *) fail "printed: $said" ;; esac
  name="finished-list: what a run waited for"
  start
  auto
  waits_for "$five:human"
  run finished-list.sh
  case $said in
  *"worker_one: finished: "*"; waited for a person to merge $five; merged on 2026-01-02"*) ;;
  *) fail "printed: $said" ;;
  esac
  name="finished-list: a request that was never closed"
  start
  request open
  auto
  run finished-list.sh
  counted
  case $said in *"  keep worker_one: $named"*) ;; *) fail "printed: $said" ;; esac
  start
  name="finished-list: a request it opened itself"
  request closed
  by requested_by "anchor-$W"
  run finished-list.sh
  counted
  case $said in
  *"Would go (0)"*"  keep worker_one: not finished: it opened its koto request itself, and nobody else called it finished"*) ;;
  *) fail "printed: $said" ;;
  esac
  name="finished-list: the temporary folder can't be written to"
  start
  its mktemp "d=\$(\$real \"\$@\") && $tools/mkdir \"\$d/live\" && echo \"\$d\""
  run finished-list.sh
  refuses "the temporary folder can't be written to"
  [ -z "$said" ] || fail "printed: $said"
  start
  name="finished-list: open questions and pull requests"
  for change in "$question" "$pull"; do
    prepare "$change"
    run finished-list.sh
    printf '%s\n' "$said" | grep -q '^Would go (0)$' || fail "named a session that isn't finished"
    counted
  done
  name="finished-list: switched off"
  start
  printf 'off\nkoto 900.62.0\n' >"$switch"
  run finished-list.sh
  counted
  case $said in "Removing finished sessions is switched off on this machine. Nothing below will be removed."*"Would go (1)"*"worker_one: finished: "*) ;; *) fail "printed: $said" ;; esac
  # stopped WORDS: it said so, listed nothing and asked nobody.
  stopped() {
    refuses "$1"
    [ -z "$said" ] || fail "printed: $said"
    [ ! -e "$fake/calls" ] && [ ! -e "$fake/gh.calls" ] || fail "asked koto or GitHub"
    [ ! -e "$work/case/opened" ] || fail "opened: $(cat "$work/case/opened")"
  }
  for args in "" "--read-only $root"; do
    name="finished-list: no keep list yet: $args"
    start
    rm -r "$home/.config"
    locked
    # shellcheck disable=SC2086
    run finished-list.sh $args
    stopped "nothing was looked at, because this machine has no keep list yet"
    # The two commands it names do what they should.
    grep '^  ' "$work/err" | sed 's/<name>/worker_one/' >"$work/case/commands"
    [ "$(wc -l <"$work/case/commands" | tr -d ' ')" = 2 ] || fail "said: $(cat "$work/err")"
    HOME=$home "$shell" "$work/case/commands"
    [ "$(cat "$switch")" = "off
keep worker_one" ] || fail "wrote: $(cat "$switch")"
    : >"$nevers"
    # shellcheck disable=SC2086
    run finished-list.sh $args
    counted
    case $said in "Removing finished sessions is switched off"*"  keep worker_one: kept: this machine's keep list names it"*) ;; *) fail "printed: $said" ;; esac
    [ ! -e "$work/case/opened" ] || fail "opened: $(cat "$work/case/opened")"
    [ ! -e "$fake/calls" ] || fail "asked koto"
  done

  # A name on the keep list that no session of this workspace has.
  # beside NAME: another workspace on this machine, with a session of that name.
  beside() {
    mkdir -p "$work/case/two/.niwa/sessions" "$home/.config/niwa"
    jq --arg n "$1" '.session_name = $n | .instance_path = "/two/its_folder"' "$sess" >"$work/case/two/.niwa/sessions/$C.json"
    cat >"$home/.config/niwa/config.toml" <<EOF
[global]
  clone_protocol = "ssh"

[registry]
  [registry.one]
    source = "x"
    root = "$root"
  [registry."the other"]
    root = "$work/case/two"
    source_url = "y"

[env]
  [env.vars]
    SOMETHING = "marker-9876"
EOF
  }
  toml=$work/case/home/.config/niwa/config.toml
  while IFS='|' read -r what change; do
    name="finished-list: the keep list: $what"
    start
    beside worker_two
    printf 'off\nkoto 900.62.0\nkeep worker_two\n' >"$switch"
    prepare "$change"
    run finished-list.sh
    counted
    [ "$rc" = 0 ] && [ ! -s "$work/err" ] || fail "exit $rc: $(cat "$work/err")"
    case $said in *"Would go (1)"*) ;; *) fail "printed: $said" ;; esac
  done <<'EOF'
a session in another workspace|true
an instance in another workspace|echo "keep its_folder" >>"$switch"
another workspace that's gone|printf '[registry.gone]\nroot = "/nowhere/at/all"\n' >>"$toml"
another workspace without sessions|mkdir "$work/case/three"; printf '[registry.three]\nroot = "%s"\n' "$work/case/three" >>"$toml"
EOF
  name="finished-list: the keep list: every name is here, so niwa's config file isn't read"
  start
  beside worker_two
  printf 'off\nkoto 900.62.0\nkeep worker_one\n' >"$switch"
  echo 'registry = 1' >"$toml"
  run finished-list.sh
  counted
  [ "$rc" = 0 ] && [ ! -s "$work/err" ] || fail "exit $rc: $(cat "$work/err")"
  case $said in *"Would go (0)"*"keep worker_one: kept: this machine's keep list names it"*) ;; *) fail "printed: $said" ;; esac
  while IFS='|' read -r what says change; do
    name="finished-list: the keep list: $what"
    start
    beside worker_two
    printf 'off\nkeep worker_two\nkeep worker_nine\nkeep worker_one\nkeep worker_ten\n' >"$switch"
    prepare "$change"
    locked
    run finished-list.sh
    stopped "^finished-list.sh: nothing was looked at: the keep list names $says; correct the name in $switch, or delete the line if that session is gone\$"
    ! grep -q marker-9876 "$work/err" || fail "printed another line of niwa's config file"
  done <<'EOF'
two mistyped names|worker_nine, worker_ten, but no session on this machine has that name|true
a session's name in part|worker, but no session on this machine has that name|printf 'on\nkeep worker\n' >"$switch"
that workspace is gone|worker_two, worker_nine, worker_ten, but no session on this machine has that name|rm -r "$work/case/two"
no config file of niwa's|worker_two, worker_nine, worker_ten, which no session of this workspace has, and it can't be told .*|rm "$toml"
an empty config file|worker_two, .* it can't be told .*|: >"$toml"
a config file without workspaces|worker_two, .* it can't be told .*|echo '[global]' >"$toml"
a workspace without its folder|worker_two, worker_nine, worker_ten, which .* it can't be told .*|printf '[registry.three]\nsource = "x"\n[env]\n' >>"$toml"
a folder written in another way|worker_two, worker_nine, worker_ten, which .* it can't be told .*|printf "[registry.three]\nroot = '/three'\n" >>"$toml"
a folder with an escape|worker_two, worker_nine, worker_ten, which .* it can't be told .*|printf '[registry.three]\nroot = "/a\\\\u0041"\n' >>"$toml"
a list written in another way|worker_two, worker_nine, worker_ten, which .* it can't be told .*|sed 's/^\[global\]/registry.x.root = "\/x"/' "$toml" >"$work/new"; cat "$work/new" >"$toml"
a table written in another way|worker_two, worker_nine, worker_ten, which .* it can't be told .*|printf '["registry".three]\nroot = "/three"\n' >>"$toml"
a record there that can't be read|worker_two, worker_nine, worker_ten, which .* it can't be told .*|echo '{' >"$work/case/two/.niwa/sessions/$C.json"
an empty record there|worker_two, worker_nine, worker_ten, which .* it can't be told .*|: >"$work/case/two/.niwa/sessions/$B.json"
EOF
  if [ "$(id -u)" != 0 ]; then
    for shut in "$work/case/two/.niwa/sessions" "$work/case/two/.niwa" "$work/case/two" "$toml"; do
      name="finished-list: the keep list: can't be read: $shut"
      start
      beside worker_two
      printf 'off\nkeep worker_two\n' >"$switch"
      chmod 000 "$shut"
      run finished-list.sh
      stopped "worker_two, which no session of this workspace has, and it can't be told whether"
    done
  fi
  name="finished-list: koto is too old"
  start
  echo "koto 900.61.1 (0123abc 2026-01-01T00:00:00Z)" >"$fake/version"
  run finished-list.sh
  counted
  case $said in *"  remove "*) fail "printed: $said" ;; *"Would go (0)"*"version (1)"*"and this machine has 900.61.1"*) ;; *) fail "printed: $said" ;; esac
  name="finished-list: what the automatic rule would name"
  start
  auto
  printf 'on\nkoto 900.62.0\n' >"$switch"
  run finished-list.sh
  counted
  case $said in *"Would go (0)"*"Would go with the line automatic too (1)
  keep worker_one: $did"*) ;; *) fail "printed: $said" ;; esac
  echo on >"$switch"
  run finished-list.sh
  counted
  case $said in *"Would go (0)"*"automatic too (0)"*"Finished with the line automatic, but stays because of koto's version (1)"*"  keep worker_one"*) ;; *) fail "printed: $said" ;; esac
  # A lookup that fails is never listed as remove.
  for change in 'echo 3 >"$fake/word.rc"' 'echo 3 >"$fake/questions.rc"' ': >"$fake/needed.err"; echo 3 >"$fake/needed.rc"' 'echo 1 >"$fake/gh.rc"' \
    ': >"$fake/gh"' 'echo "{" >"$fake/gh"' ': >"$fake/version"' ': >"$script"' 'without gh' 'without git' 'without koto' 'echo "# cut off" >"$root/.niwa/answers/over.sh"'; do
    name="finished-list: a lookup fails: $change"
    start
    prepare "$change"
    run finished-list.sh
    counted
    case $said in *"  remove "*) fail "printed: $said" ;; *"Would go (0)"*"Couldn't check (1)"*"  keep worker_one"*) ;; *) fail "printed: $said" ;; esac
  done
  name="finished-list: what the last run said can't be read"
  start
  jq -nc --arg d "$inst" '{sessions: [{id: "r1", status: "terminal", state: "done", execution_dir: $d, parent_workflow: null,
    finished_at: "2026-01-02T10:50:00Z"}]}' >"$fake/runs"
  runlog r1 ci_monitor "done" '{}'
  grep -v request_store "$log" >"$work/cut"
  cat "$work/cut" >"$log"
  run finished-list.sh
  counted
  case $said in *"its last koto run says: (that couldn't be read)"*) ;; *) fail "printed: $said" ;; esac
  name="finished-list: records koto can't read are named once, at the top"
  start
  sibling a "$A"
  # both FILTER: koto's answer about each of the two sessions.
  both() { for i in questions "questions.anchor-$A"; do edit "$fake/$i" "$1"; done; }
  both '.unread = [{machine: "box", part: "session anchor-x", reason: "it does not parse"}, {session: "anchor-y", id: "000000000007", reason: "integrity"}, 7]'
  run finished-list.sh
  counted
  said=$(printf '%s\n' "$said" | sed -n 3,7p)
  [ "$said" = "koto can't read 3 of its records, so nothing is removed:
  - 7
  - anchor-y, 000000000007, integrity
  - box, session anchor-x, it does not parse
Run this listing again first, in case the shared store was out of reach. A record that's" ] || fail "printed: $said"
  name="finished-list: the same, and some are never searched"
  echo "$C" >"$nevers"
  run finished-list.sh
  counted
  said=$(printf '%s\n' "$said" | sed -n 3,4p)
  [ "$said" = "koto can't read all of its records, so nothing is removed. They aren't named here, because some
sessions on this machine are never searched. Run this listing again first, in case the" ] || fail "printed: $said"
  echo "# nobody" >"$nevers"
  name="finished-list: what koto names is shown as it is, but harmless"
  both '.unread = [
    {machine: "box", part: "decision 000000000007 of pre fix/anchor-x", reason: "it is 20000 bytes; at most 16384 are read"},
    {machine: "box", part: "record 000000000001 of anchor-x aimed at a question of 11111111-1111-4111-8111-111111111111", reason: "$(id) `id` %s \\ \"*\""},
    {machine: "box", part: "records aimed at questions of 11111111-1111-4111-8111-111111111111", reason: "it can\u0027t be opened\n  remove other: finished\u001b[2J"},
    {machine: "box", part: "entry koto/decisions/x of anchor-x", reason: ("y" * 400)}]'
  run finished-list.sh
  counted
  said=$(printf '%s\n' "$said" | sed -n 3,7p)
  [ "$said" = "koto can't read 4 of its records, so nothing is removed:
  - box, decision 000000000007 of pre fix/anchor-x, it is 20000 bytes; at most 16384 are read
  - box, entry koto/decisions/x of anchor-x, $(printf '%0259d' 0 | tr 0 y)...
  - box, record 000000000001 of anchor-x aimed at a question of 11111111-1111-4111-8111-111111111111, \$(id) \`id\` %s \\ \"*\"
  - box, records aimed at questions of 11111111-1111-4111-8111-111111111111, it can't be opened   remove other: finished [2J" ] ||
    fail "printed: $said"
  name="finished-list: a field of koto's answer that's new is named at the top"
  both 'del(.unread) | .limits = {depth: 32} | .covered = true'
  run finished-list.sh
  counted
  said=$(printf '%s\n' "$said" | sed -n 3,5p)
  [ "$said" = "koto's list of open questions has a field that these scripts don't know, so nothing is removed:
  - \"limits\", \"covered\"
A newer koto probably added it. Somebody has to look at what it means and add it to over.sh." ] || fail "printed: $said"
  # niwa keeps 200 characters of a reason. The listing and finished.sh ask over.sh
  # themselves, and go by how a reason begins, so a cut one means the same to them.
  if [ "$(id -u)" != 0 ]; then
    for how in whole "cut after 200 characters"; do
      name="a reason longer than niwa keeps, $how"
      start
      long=$(printf '%0110d' 0 | tr 0 r)
      mkdir -p "$home/.koto/sessions/$long"
      echo '{}' >"$home/.koto/sessions/$long/koto-$long.state.jsonl"
      chmod 000 "$home/.koto/sessions/$long/koto-$long.state.jsonl"
      run over.sh full
      counted
      [ "$rc" = 2 ] && [ "${#last}" -gt 200 ] || fail "exit $rc, said: $last"
      if [ "$how" != whole ]; then
        mv "$root/.niwa/answers/over.sh" "$root/.niwa/answers/whole.sh"
        cat >"$root/.niwa/answers/over.sh" <<'END'
said=$(sh "${0%/*}/whole.sh" "$@")
rc=$?
printf '%s\n' "$said" | cut -c 1-200
exit $rc
END
        run over.sh full
        counted
        [ "$rc" = 2 ] && [ "${#last}" = 200 ] || fail "not cut: $last"
      fi
      run finished-list.sh
      counted
      case $said in "Nothing can be removed now: one of koto's logs on this machine "*"ends in half a line or can't be read: 1. Tell"*"Would go (0)"*"Couldn't check (1)
  keep worker_one: $unsure koto's runs can't all be searched: "*) ;; *) fail "printed: $said" ;; esac
      run finished.sh worker_one
      refuses "nothing is recorded, because of what over.sh says: $unsure koto's runs can't all be searched: "
    done
  fi
  name="finished-list: over.sh is empty"
  : >"$root/.niwa/answers/over.sh"
  run finished-list.sh
  refuses "over.sh isn't beside this script"
  name="finished-list: a session record is empty"
  start
  : >"$root/.niwa/sessions/$C.json"
  run finished-list.sh
  refuses "can't be read"
  name="finished-list: no session records"
  start
  rm "$root"/.niwa/sessions/*.json
  run finished-list.sh
  refuses "no session records"

  # Questions that it passed on, or that wait on it. The session $C asked them.
  for m in over late last full; do
    waits="a question that waits on it"
    passed="a question it passed on"
    records="$unsure koto's records of who a question is for can't all be read"
    gone_kept="kept: the run that asked is gone, and koto shows no answer of the owner's to $passed"
    withdrew="a withdrawn question"
    person="kept: koto has a record of its, or one that names it, of a kind that only a person can judge"
    mode_case "$m" "a question waits on it" 2 "$not $waits is still open" 'asks "anchor-$C" "session:$O" "$C"'
    mode_case "$m" "it passed a question on" 2 "$not $passed is still open" 'asks "anchor-$C" "session:$O" "$C"; passes "$O"'
    mode_case "$m" "who asked is gone, and nobody answered" 2 "$gone_kept" 'passed_and_gone'
    mode_case "$m" "it carried a question on" 2 "$not $passed is still open" 'asks "anchor-$C" "session:$O" "$C"; carries "$O" "session:anchor-$B"'
    mode_case "$m" "a question was carried to it by a third session" 2 "$not $waits is still open" 'asks "anchor-$C" "session:anchor-$B" "$C"; carries "anchor-$A" "session:$O" "$A"'
    mode_case "$m" "a record of a kind that isn't known" 2 "$person" 'noted "$O" ".kind = \"new\""'
    mode_case "$m" "a record of no kind" 2 "$unsure its question records can't be fully read" 'noted "$O" .'
    # The rest is the same for every mode, so two of them do.
    case $m in over | late) ;; *) continue ;; esac
    mode_case "$m" "a question waits on it, by its own id" 2 "$not $waits is still open" 'asks "anchor-$C" "anchor:$W" "$C"'
    mode_case "$m" "a question waits on a run of its" 2 "$not $waits is still open" 'in_unit mine; log_of mine; asks "anchor-$C" session:mine "$C"'
    mode_case "$m" "a question waits on somebody else" 0 "finished:" 'asks "anchor-$C" "session:anchor-$B" "$C"'
    mode_case "$m" "a question that waited on it, answered by a session" 0 "finished:" 'asks "anchor-$C" "session:$O" "$C"; answers 2026-01-02T11:00:00Z session'
    mode_case "$m" "it passed a question on, and the owner answered" 0 "finished:" 'asks "anchor-$C" person:owner "$C"; passes "$O"; answers 2026-01-02T11:00:00Z'
    mode_case "$m" "it passed a question on to the owner, and a session answered" 2 "kept: $passed was for the owner, and somebody else answered it" \
      'asks "anchor-$C" person:owner "$C"; passes "$O"; answers 2026-01-02T11:00:00Z session'
    mode_case "$m" "it passed a question on in a run of its" 2 "$not $passed is still open" 'in_unit mine; log_of mine; asks "anchor-$C" person:owner "$C"; passes mine "" ""'
    for who in '.written_by = $w' '.decider.anchor.value = $w' '.decider.harness.value = ($w | ltrimstr("anchor-"))'; do
      mode_case "$m" "it passed a question on in somebody else's run: $who" 2 "$not $passed is still open" \
        "asks \"anchor-\$C\" person:owner \"\$C\"; passes \"anchor-\$B\" \"\" \"\"; edit \"\$aimed\" '$who' --arg w \"\$O\""
    done
    mode_case "$m" "somebody else passed a question on" 0 "finished:" 'asks "anchor-$C" person:owner "$C"; passes "anchor-$B" "$B"'
    mode_case "$m" "it carried a question on, and who asked is gone" 2 "$gone_kept" 'passed_and_gone; carries "$O" "session:anchor-$B"'
    mode_case "$m" "it carried a question on, and that was answered" 0 "finished:" 'asks "anchor-$C" "session:$O" "$C"; carries "$O" "session:anchor-$B"; answers 2026-01-02T11:00:00Z session'
    mode_case "$m" "a question was carried to a run of its" 2 "$not $waits is still open" 'in_unit mine; log_of mine; asks "anchor-$C" "session:anchor-$B" "$C"; carries "anchor-$B" session:mine "$B"'
    mode_case "$m" "a question was carried away from it" 2 "$not a question that waited on it is still open" \
      'asks "anchor-$C" "session:anchor-$B" "$C"; carries "anchor-$A" "session:anchor-$B" "$A"; edit "$aimed" ".subject.from = \"anchor:\" + \$w" --arg w "$O"'
    mode_case "$m" "a question was carried by one that stood for it" 2 "$not a question that waited on it is still open" \
      'asks "anchor-$C" "session:anchor-$B" "$C"; carries "anchor-$A" "session:anchor-$B" "$A"; edit "$aimed" ".subject.stood_for = \$w" --arg w "$O"'
    mode_case "$m" "somebody else carried a question on" 0 "finished:" 'asks "anchor-$C" "session:anchor-$B" "$C"; carries "anchor-$B" "session:anchor-$M" "$B"'
    mode_case "$m" "it carried a question on, and that's a copy in a third folder" 2 "$not $passed is still open" \
      'asks "anchor-$C" "session:$O" "$C"; carries "$O" "session:anchor-$B"; mkdir -p "${aimed%/aimed/*}/copies/id-y"; mv "$aimed" "${aimed%/aimed/*}/copies/id-y/000000000004"'
    mode_case "$m" "something else is in that third folder" 2 "$unsure" 'mkdir -p "$home/.koto/sessions/anchor-$C/ctx/koto/copies/id-y"; echo "{}" >"$home/.koto/sessions/anchor-$C/ctx/koto/copies/id-y/x"'
    for odd in '.subject.to = 3' 'del(.subject.to)' '.subject.from = 3' '.subject = ["x"]' '.target = null'; do
      mode_case "$m" "a carried question, with $odd" 2 "$records" "asks \"anchor-\$C\" \"session:\$O\" \"\$C\"; carries \"\$O\" \"session:anchor-\$B\"; edit \"\$aimed\" '$odd'"
    done
    for odd in '.subject.recipient = [.subject.recipient]' '.subject = [.subject.recipient]'; do
      mode_case "$m" "a question that waits on it, with $odd" 2 "$records" "asks \"anchor-\$C\" \"session:\$O\" \"\$C\"; edit \"\$asked\" '$odd'"
    done
    # Only some kinds of records are known to say nothing of a question.
    for kind in gate-pass judgment verdict; do
      mode_case "$m" "a record of the kind $kind" 0 "finished:" "noted \"\$O\" '.kind = \"$kind\"'"
    done
    for kind in new moot settled-on-intent accept reverse; do
      mode_case "$m" "its record of the kind $kind" 2 "$person" "noted \"\$O\" '.kind = \"$kind\"'"
      mode_case "$m" "another's record of the kind $kind, which names it" 2 "$person" "noted other '.kind = \"$kind\"'"
      mode_case "$m" "another's record of the kind $kind, which doesn't" 0 "finished:" "noted other '.kind = \"$kind\" | .subject = {}'"
      # The older look at the owner's answers comes before this one.
      [ "$kind" = settled-on-intent ] || mode_case "$m" "its record of the kind $kind about a question" 2 "$person" "asks \"anchor-\$C\" person:owner \"\$C\"; passes \"\$O\"; edit \"\$aimed\" '.kind = \"$kind\"'"
    done
    mode_case "$m" "another's record of no kind, which names it" 2 "$unsure its question records can't be fully read" 'noted other .'
    mode_case "$m" "a record of its about a question, of no kind" 2 "$unsure" 'asks "anchor-$C" person:owner "$C"; passes "$O"; edit "$aimed" "del(.kind)"'
    mode_case "$m" "an answer with an outcome that isn't known" 2 "$person" 'aimed_in "anchor-$W"; edit "$aimed" ".outcome = \"passed\""'
    mode_case "$m" "an answer that rests on another one" 2 "$person" 'noted "$O" ".kind = \"answer\" | .outcome = \"settled\""'
    mode_case "$m" "a question that it took over" 2 "$person" 'asks "$O"; edit "$asked" ".subject.adopted_from = \"id-x/000000000002\""; answers 2026-01-02T11:00:00Z; word_says 000000000009'
    mode_case "$m" "it passed two questions on, and one is open" 2 "$not $passed is still open" \
      'asks "anchor-$C" person:owner "$C"; passes "$O"; answers 2026-01-02T11:00:00Z; asks other person:owner "$C"; passes "$O" "$W" other'
    for odd in 'del(.target)' '.target.id = 3' '.target.decision = "x"' '.subject.recipient = 3' 'del(.subject)' '.time = "x"' '.written_by = 3' '.decider.harness.value = []'; do
      mode_case "$m" "a question passed on, with $odd" 2 "$records" "asks \"anchor-\$C\" person:owner \"\$C\"; passes \"\$O\"; edit \"\$aimed\" '$odd'"
    done
    mode_case "$m" "a question that waits on it, with an odd id" 2 "$records" 'asks "anchor-$C" "session:$O" "$C"; edit "$asked" ".session.id = \"a b\""'
    mode_case "$m" "koto can't say what became of it" 2 "$unsure koto can't say what became of $passed" 'asks "anchor-$C" person:owner "$C"; passes "$O"; echo 1 >"$history.rc"'
    for odd in '.open = 3' '.identity = "x"' '.v = 2' '.addressees = []' '.addressees[0].kind = "new"' '.entries = {}'; do
      mode_case "$m" "what became of it, with $odd" 2 "$unsure koto can't say what became of $passed" "asks \"anchor-\$C\" person:owner \"\$C\"; passes \"\$O\"; edit \"\$history\" '$odd'"
    done
    mode_case "$m" "koto can't read all of it" 2 "$unsure koto can't read all that belongs to $passed" \
      'asks "anchor-$C" person:owner "$C"; passes "$O"; answers 2026-01-02T11:00:00Z; edit "$history" ".unread = [{machine: \"m\", part: \"p\", reason: \"r\"}]"'

    case $m in late | last) cut_off=$no_time ;; *) cut_off=$unsure ;; esac
    mode_case "$m" "koto hangs at what became of it" 2 "$cut_off looking at the questions that it passed on, or that wait on it, took longer than" \
      'delivered; asks "anchor-$C" person:owner "$C"; passes "$O"; : >"$history.hang"'
    # The text of a question isn't told, also when the look at it fails.
    mode_case "$m" "a question for it, half of it readable" 2 "$unsure koto can't say what became of $waits" \
      'asks "anchor-$C" "session:$O" "$C"; printf "{\"v\": 1, \"words\": \"some secret words\"" >"$history"'

    # The run that asked is gone.
    mode_case "$m" "who asked is gone, and koto says something else" 2 "$unsure koto can't say what became of $passed" 'passed_and_gone; edit "$history" ".code = \"x\""'
    mode_case "$m" "who asked is gone, and the owner answered" 0 "finished:" 'passed_and_gone; shown_answered; word_says 000000000009'
    for odd in '.reading = "unverified"' '.status = "reversed"' '.governs = false' '.counted = false' '.decision.outcome = "withdrawn"' '.decision.decider.kind = "session"' '.decision.target.decision = "000000000003"' '.decision.target.id = "x"'; do
      mode_case "$m" "who asked is gone, and the answer has $odd" 2 "$gone_kept" "passed_and_gone; shown_answered; edit \"\$fake/word\" '.decisions[-1] |= ($odd)'; word_says 000000000009"
    done

    # A run that was moved aside since: the question names it as it was called then.
    moved='in_unit mine_r1.sub; begun mine_r1.sub 2026-01-02T09:00:00Z; asks "anchor-$C" session:mine.sub "$C"'
    mode_case "$m" "a question waits on a run that was moved aside" 2 "$not $waits is still open" "$moved"
    mode_case "$m" "the same, and a newer run has the name" 2 "$not $waits is still open" "$moved; begun mine.sub 2026-01-02T10:45:00Z"
    mode_case "$m" "the same, and an older run has the name" 0 "finished:" "$moved; begun mine.sub 2026-01-02T10:00:00Z"
    mode_case "$m" "the same, and the run is newer than the question" 0 "finished:" "$moved; begun mine_r1.sub 2026-01-02T10:45:00Z"
    mode_case "$m" "the same, answered" 0 "finished:" "$moved; answers 2026-01-02T11:00:00Z session"
    mode_case "$m" "the same, and its log doesn't say when it began" 2 "$unsure koto's log of a run that a question may wait on can't be read" "$moved; log_of mine_r1.sub"
    mode_case "$m" "the same, and the other's log doesn't say when it began" 2 "$unsure koto's log of a run that a question may wait on can't be read" "$moved; log_of mine.sub"

    # Closed without an answer.
    for q in 'asks "$O"' 'asks "anchor-$C" person:owner "$C"; passes "$O"'; do
      case $q in *passes*) what=$passed ;; *) what="a question it asked" ;; esac
      for how in moot settled-on-intent; do
        mode_case "$m" "$what, closed as $how" 2 "kept: $what was closed without an answer" "$q; closed $how \"anchor-\$M\"; word_says 000000000009"
      done
      mode_case "$m" "$what, settled by another decision" 2 "kept: $what was settled by another decision" \
        "$q; answers 2026-01-02T11:00:00Z session; edit \"\$history\" '.entries[-1].outcome = \"settled\"'; word_says 000000000009"
      mode_case "$m" "$what, closed in a way koto doesn't name" 2 "$unsure koto can't say how $what was closed" "$q; edit \"\$history\" '.open = false'; word_says"
      mode_case "$m" "$what, withdrawn" 2 "kept: $what was closed without an answer" "$q; withdrawn; word_says"
    done
    mode_case "$m" "somebody else's withdrawal that names it" 2 "kept: $withdrew was closed without an answer" 'asks other person:owner "$C"; withdrawn "for $O"'
    mode_case "$m" "the same, and that's open" 2 "$not $withdrew is still open" 'asks other person:owner "$C"; withdrawn "for $O"; edit "$history" ".open = true"'
    mode_case "$m" "somebody else's withdrawal that doesn't name it" 0 "finished:" 'asks other person:owner "$C"; withdrawn'

    # A run of its, named without a word before it.
    mine='in_unit mine; log_of mine; noted other ".subject = {} | .kind ='
    mode_case "$m" "another's record of the kind new, which names a run of its" 2 "$person" "$mine \\\"new\\\" | .holder = \\\"mine\\\"\""
    mode_case "$m" "the same, with the number of a decision" 2 "$person" "$mine \\\"new\\\" | .about = [\\\"mine:000000000002\\\"]\""
    for held in event:mine:12 mine:12 a:b:mine:c:12 a:mine; do
      mode_case "$m" "the same, as $held" 2 "$person" "$mine \\\"new\\\" | .holder = \\\"$held\\\"\""
      mode_case "$m" "the same, as ${held/mine/mine2}" 0 "finished:" "$mine \\\"new\\\" | .holder = \\\"${held/mine/mine2}\\\"\""
    done
    mode_case "$m" "the same, as it was called before it was moved aside" 2 "$person" 'in_unit mine_r1.sub; log_of mine_r1.sub; noted other ".subject = {} | .kind = \"new\" | .holder = \"mine.sub\""'
    mode_case "$m" "the same, and it only begins like that" 0 "finished:" "$mine \\\"new\\\" | .holder = \\\"miner\\\"\""
    mode_case "$m" "another's judgment, which names a run of its" 0 "finished:" "$mine \\\"judgment\\\" | .holder = \\\"mine\\\"\""

    # The reason ends with the question's id, also with the longest one that's taken.
    long=$(printf '%077d' 0)
    id="id-$long/000000000002"
    asked_by="asks $long person:owner \"\$C\""
    for way in own passed waited; do
      case $way in
      own) what="a question it asked" q="asks $long" ;;
      passed) what=$passed q="$asked_by; passes \"\$O\" \"\$W\" $long" ;;
      waited) what="a question that waited on it" q="$asked_by; carries \"anchor-\$A\" \"session:anchor-\$B\" \"\$A\" $long; edit \"\$aimed\" \".subject.from = \\\"anchor:\$O\\\"\"" ;;
      esac
      n="the longest id, $what"
      mode_case "$m" "$n is open" 2 "$not $what is still open: $id" "$q"
      mode_case "$m" "$n was dropped" 2 "kept: $what was closed without an answer: $id" "$q; closed moot \"anchor-\$M\"; word_says 000000000009"
      mode_case "$m" "$n was settled by another decision" 2 "kept: $what was settled by another decision: $id" \
        "$q; answers 2026-01-02T11:00:00Z session; edit \"\$history\" '.entries[-1].outcome = \"settled\"'; word_says 000000000009"
      mode_case "$m" "$n was closed, and koto doesn't say how" 2 "$unsure koto can't say how $what was closed: $id" "$q; edit \"\$history\" '.open = false'; word_says"
      mode_case "$m" "$n can't be read in full" 2 "$unsure koto can't read all that belongs to $what: $id" "$q; edit \"\$history\" '.unread = [{machine: \"m\", part: \"p\", reason: \"r\"}]'"
      mode_case "$m" "$n isn't what koto was asked for" 2 "$unsure koto can't say what became of $what: $id" "$q; edit \"\$history\" '.identity = \"x\"'"
      [ "$way" != own ] || continue
      mode_case "$m" "$n was answered by somebody else" 2 "kept: $what was for the owner, and somebody else answered it: $id" "$q; answers 2026-01-02T11:00:00Z session"
      mode_case "$m" "$n, and who asked is gone" 2 "kept: the run that asked is gone, and koto shows no answer of the owner's to $what: $id" \
        "$q; rm -r \"\$home/.koto/sessions/$long\"; echo '{\"code\": \"decision_not_found\"}' >\"\$history\"; echo 2 >\"\$history.rc\""
    done
  done
  half_ended=$shell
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
# to stay. The exceptions are named below. Where notes are copied, they were
# copied whole.
# It takes some minutes, so it's a run of its own.
# whole_names: the names of the runs that were handed on don't look whole when they aren't.
whole_names() { [ -z "${handed-}" ] || [ "$(tail -n 1 "$handed")" != . ] || fail "hands over a part of the names, with the dot"; }
sweep() {
  mkdir -p "$work/shim" "$work/first"
  # The clock that ends a run after its time is left out, with its sleep.
  for t in cat chmod cmp cp cut date diff env find gh git grep head jq koto ls mkdir mktemp mv rm sed sh sort stat tail tr uname uniq wc; do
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
    standin "$work/shim/$t" <<EOF
#!/bin/sh
read -r c <'$work/count'; c=\$((c + 1)); echo \$c >'$work/count'
read -r k how <'$work/which'
[ \$c != \$((k + 1)) ] || printf '%s' "\$*" >'$work/next'
[ \$c = \$k ] || exec '$real' "\$@"
printf '%s' "\$*" >'$work/call'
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
    k=1
    while :; do
      for how in fails nothing half; do
        name="sweep, $1: call $k of $t: $how"
        start
        mkdir -p "$notes/sub/deep"
        echo "a note with some more text in it" >"$notes/note.md"
        echo "another one, in a folder in a folder" >"$notes/sub/deep/er.md"
        printf 'some\000thing' >"$notes/blob"
        # A message that got its turn.
        line queue-operation 2026-01-02T10:20:00.000Z '{operation: "enqueue"}' >"$work/turn"
        line queue-operation 2026-01-02T10:20:01.000Z '{operation: "dequeue"}' >>"$work/turn"
        cat "$script" >>"$work/turn"
        cat "$work/turn" >"$script"
        prepare "$4"
        path=$work/first:$work/shim:$path
        echo 0 >"$work/count"
        echo "$k $how" >"$work/which"
        : >"$work/next"
        run "$2" "$3"
        read -r c <"$work/count"
        if [ "$c" -lt "$k" ]; then
          # Every call has had its turn, and this run had none that failed.
          name="sweep, $1: no call of $t fails"
          counted
          if [ -n "${5-}" ]; then [ "$rc" = 2 ]; else [ "$rc" = 0 ]; fi || fail "exit $rc: $last"
          break 2
        fi
        # There was nothing to halve.
        [ "$(cat "$work/which")" != same ] || continue
        counted
        [ "$rc" != 1 ] || fail "exit 1"
        [ "$rc" = 0 ] || continue
        [ -z "${5-}" ] || fail "says yes: $last"
        # Calls that may fail, each named in full: the sweep, the command, which call
        # of it, how it fails, and the call itself. Any other call has to pass the list
        # below. Those with "a call fails" fail in the cases of that name too, where a
        # session that has to stay does stay.
        by=$work/case/niwa-over
        pass_notes=$home/.local/state/tsukumogami/over
        kept_notes=$home/.local/state/tsukumogami/kept-sessions
        case "$1: $t $k $how: $(cat "$work/call")" in
        # A call fails: nothing reads this first list, for this request wasn't closed, and the runs
        # are listed again.
        "the automatic rule, and an open request: env 1 nothing: KOTO_SESSION_BACKEND=local koto session list --execution-dir $inst") continue ;;
        # A call fails: the same first list, with only its first half.
        "the automatic rule, and an open request: env 1 half: KOTO_SESSION_BACKEND=local koto session list --execution-dir $inst") continue ;;
        # A call fails: the same first list, and koto itself is what prints nothing.
        "the automatic rule, and an open request: koto 5 nothing: session list --execution-dir $inst") continue ;;
        # A call fails: the same first list, and koto itself is what prints half.
        "the automatic rule, and an open request: koto 5 half: session list --execution-dir $inst") continue ;;
        # A call fails: without the time, the last look gets three seconds, not eight.
        "the manager's word: date 5 fails: +%s" | "the manager's word: date 5 nothing: +%s" | "the manager's word: date 5 half: +%s") continue ;;
        # A call fails: a copy of the list of those never searched looks changed, or the
        # looks read the list by themselves.
        "the manager's word: sed 2 nothing: s/#.*// $kept_notes/.late/."*.before.sessions-never-searched) continue ;;
        "the manager's word: sed 2 half: s/#.*// $kept_notes/.late/."*.before.sessions-never-searched) continue ;;
        "the manager's word: sed 3 nothing: s/#.*// $kept_notes/.late/."*.after.sessions-never-searched) continue ;;
        "the manager's word: sed 3 half: s/#.*// $kept_notes/.late/."*.after.sessions-never-searched) continue ;;
        "the manager's word: sed 4 nothing: s/#.*// $kept_notes/.late/."*.after.sessions-never-searched) continue ;;
        "the manager's word: sed 4 half: s/#.*// $kept_notes/.late/."*.after.sessions-never-searched) continue ;;
        # A call fails: the last look's exit status decides, and its last line is only shown.
        "the manager's word: tail 7 fails: -n 1" | "the manager's word: tail 7 nothing: -n 1") continue ;;
        # A call fails: how long this look took, which only says when it's asked again.
        "the over command: date 6 fails: +%s" | "the over command: date 6 nothing: +%s" | "the over command: date 6 half: +%s") continue ;;
        # A call fails: who started it, by which only the order is decided.
        "the over command: jq 1 "*": -r .parent_session_id | strings .niwa/sessions/$W.json") continue ;;
        # A call fails: whether those called finished go first in this pass.
        "the over command: mv 1 "*": $pass_notes/favoured $pass_notes/plain") continue ;;
        # A call fails: which ones were called finished in the last pass, so go first.
        "the over command: mv 2 "*": $pass_notes/called $pass_notes/first") continue ;;
        # A call fails: when this pass began and how much of its time is left.
        "the over command: mv 3 nothing: -f $pass_notes/."*" $pass_notes/pass") continue ;;
        "the over command: mv 8 nothing: -f $pass_notes/."*" $pass_notes/pass") continue ;;
        "the over command: mv 18 fails: -f $pass_notes/."*" $pass_notes/pass") continue ;;
        "the over command: mv 18 nothing: -f $pass_notes/."*" $pass_notes/pass") continue ;;
        # A call fails: whether it was called finished, by which only the order is decided.
        "the over command: mv 4 "*": $by".??????"/out $by".??????/files) continue ;;
        # A call fails: when its last look began, which a look that's cut short puts back.
        "the over command: mv 5 "*": -f $pass_notes/began/unit $pass_notes/.began."*) continue ;;
        # A call fails: when this look begins, by which only the order is decided.
        "the over command: mv 6 nothing: -f $pass_notes/."*" $pass_notes/began/unit") continue ;;
        # A call fails: that a look began, so that one that hangs isn't asked in each pass.
        "the over command: mv 7 nothing: -f $pass_notes/."*" $pass_notes/slow/unit") continue ;;
        esac
        # The other places, each with the way that it may fail. A new one is a fault until
        # it stands here with its reason. $any_tmp is the scripts' own temporary folder.
        #
        # First those that a session's safety depends on. For each there are cases above in
        # which this very call fails, and a session that has to stay does stay. They have the
        # words in quotes in their names.
        logs=$home/.koto/sessions
        case "$2 $3: $how $t: $(cat "$work/call")" in
        # "the ends of koto's logs": a look that fails is made again, and the second one didn't.
        *": "*" find: -L $logs/ -maxdepth 2 -type f -name koto-*.state.jsonl -size +0 -print") ;;
        *": "*" mv: $by".??????"/out $by".??????/logs) ;;
        *": "*" wc: -l $by".??????/logs) ;;
        *": "*" find: -L $logs/ $by".??????"/koto-end.state.jsonl -maxdepth 2 -type f -name koto-*.state.jsonl -size +0 -exec tail -q -c 1 {} +") ;;
        *": "*" tail: -q -c 1 $logs/"*" $by".??????/koto-end.state.jsonl) ;;
        # "all the names for the comparison": the dot is missing, and a new record keeps the session.
        "over.sh last: "*" jq: -nr --rawfile runs $by".??????"/run-names --rawfile jobs $by".??????"/jobs-names "* | \
          "before-remove.sh : "*" jq: -nr --rawfile runs $by".??????"/run-names --rawfile jobs $by".??????"/jobs-names "*) whole_names ;;
        # "the runs' names for the last question": a run that isn't among them is a new one.
        "over.sh last: "*" cat: $by".??????"/run-names $by".??????/jobs-names | \
          "before-remove.sh : half cat: $by".??????"/run-names $by".??????/jobs-names) ;;
        # "the runs of the first job folder, added to the others": the same.
        "over.sh last: nothing cat: $by".??????/job-names | "over.sh last: half cat: $by".??????/job-names | \
          "before-remove.sh : nothing cat: $by".??????/job-names) whole_names ;;
        # "the names of the runs in a job folder": the same.
        "over.sh last: nothing jq: -rs "*" $by".??????/job-list | "over.sh last: half jq: -rs "*" $by".??????/job-list | \
          "before-remove.sh : nothing jq: -rs "*" $by".??????/job-list) whole_names ;;
        # "the names a question is searched by": the id stands last, so the search misses its own mark.
        "over.sh over: half jq: -Rrn --arg id $W "*" $by".??????/run-names | "over.sh late: half jq: -Rrn --arg id $W "*" $by".??????/run-names | \
          "over.sh last: half jq: -Rrn --arg id $W "*" $by".??????/run-names | "before-remove.sh : half jq: -Rrn --arg id $W "*" $by".??????/run-names) ;;
        # "which runs of its count": a run that's missing there can't say that it read an answer.
        "over.sh late: nothing grep: -v ^anchor- $by".??????/run-names | "over.sh late: half grep: -v ^anchor- $by".??????/run-names) ;;
        # "who started it, asked again": only the exit status and koto's warnings count then.
        "over.sh late: nothing koto: session origin anchor-$W" | "over.sh late: half koto: session origin anchor-$W") ;;
        # "the last look's whole answer": half a line still says finished, and the exit status decides.
        "before-remove.sh : half sh: .niwa/answers/over.sh last 8") ;;
        # "sed $d" and "tail -n 1": the same.
        "before-remove.sh : half sed: \$d" | "before-remove.sh : half tail: -n 1") ;;
        # "whether ... changed": the shell compares both notes too.
        "before-remove.sh : nothing cmp: -s $kept_notes/.late/."*".before.messages $kept_notes/.late/."*.after.messages) ;;
        "before-remove.sh : nothing cmp: -s $kept_notes/.late/."*".before.remove-finished-sessions $kept_notes/.late/."*.after.remove-finished-sessions) ;;
        "before-remove.sh : nothing cmp: -s $kept_notes/.late/."*".before.runs-continued-elsewhere $kept_notes/.late/."*.after.runs-continued-elsewhere) ;;
        "before-remove.sh : nothing cmp: -s $kept_notes/.late/."*".before.sessions-never-searched $kept_notes/.late/."*.after.sessions-never-searched) ;;
        # "which others are asked at the same time": each of them is asked again by itself.
        "before-remove.sh : "*" jq: -rs map("*"group_by(.instance_path)"*" .niwa/sessions/$W.json") ;;

        # And those that no session's safety depends on. Each has its case in the table above.
        # No session's safety depends on it: the quick look for a zero byte, and then each note is looked at.
        # Case: "the quick look at the notes".
        "before-remove.sh : "*" cat: $notes/blob $notes/note.md") ;;
        # No session's safety depends on it: the same, for the notes in a folder.
        # Case: "the quick look at a folder's notes".
        "before-remove.sh : "*" cat: $notes/sub/deep/er.md") ;;
        # No session's safety depends on it: the same, without the zero bytes.
        # Case: "the quick look without the zero bytes".
        "before-remove.sh : "*" tr: -d \\000") ;;
        # No session's safety depends on it: the same, how much that was.
        # Case: "how much the quick look read".
        "before-remove.sh : "*" wc: -c") ;;
        # No session's safety depends on it: how big a note is, and the size stands before the name.
        # Case: "how big the notes are".
        "before-remove.sh : half wc: -c $notes/blob $notes/note.md" | "before-remove.sh : half wc: -c $notes/note.md" | "before-remove.sh : half wc: -c $notes/sub/deep/er.md") ;;
        # No session's safety depends on it: the same for the copies.
        # Case: "how big their copies are".
        "before-remove.sh : half wc: -c $store/.part-$W/tmp/note.md" | "before-remove.sh : half wc: -c $store/.part-$W/tmp/sub/deep/er.md") ;;
        # No session's safety depends on it: who may read the folder with the notes.
        # Case: "the rights of the folder for notes".
        "before-remove.sh : nothing chmod: 700 $store") ;;
        # No session's safety depends on it: a folder that's there already.
        # Case: "the folder for what a pass knows".
        "before-remove.sh : "*" mkdir: -p $kept_notes") ;;
        # No session's safety depends on it: the folder for those that wait, for the order.
        # Case: "the folder for those that wait".
        "before-remove.sh : "*" mkdir: -p $kept_notes/.behind") ;;
        # No session's safety depends on it: three lists stay beside the copied notes.
        # Case: "tidying up the copy's own lists".
        "before-remove.sh : nothing rm: -f $store/.part-$W/.queue $store/.part-$W/.sizes $store/.part-$W/.wanted") ;;
        # No session's safety depends on it: an earlier copy that isn't there.
        # Case: "tidying up an earlier copy".
        "before-remove.sh : "*" rm: -rf $store/.part-$W") ;;
        # No session's safety depends on it: the last pass's folder, which isn't there.
        # Case: "tidying up the last pass".
        "before-remove.sh : nothing rm: -rf $kept_notes/.late") ;;
        # No session's safety depends on it: that it waits, for the order.
        # Case: "that it waits no longer".
        "before-remove.sh : "*" rm: -f $kept_notes/.behind/unit") ;;
        # No session's safety depends on it: an earlier answer that stays can only keep it.
        # Case: "what was said about it before".
        "before-remove.sh : "*" rm: -f $kept_notes/unit") ;;
        # No session's safety depends on it: the temporary folder stays.
        # Case: "tidying up the temporary folder".
        *": "*" rm: -rf $by".??????) ;;
        # No session's safety depends on it: old temporary folders stay.
        # Case: "tidying up old temporary folders".
        "over.sh over: "*" find: "*" -maxdepth 1 -type d -name niwa-over."??????" -mmin +60 -exec rm -rf {} +") ;;
        # No session's safety depends on it: old notes about passes stay.
        # Case: "tidying up old notes about passes".
        "over.sh over: "*" find: $pass_notes/ -type f -mtime +60 -exec rm -f {} +") ;;
        # No session's safety depends on it: whether it was called finished, for the order.
        # Case: "which requests were closed, for the order" and "who was called finished, for the order".
        "over.sh over: "*" find: $home/.koto/requests/ -type f -name request.jsonl ! -newer $pass_notes/pass -exec grep -lF $W {} +") ;;
        "over.sh over: "*" find: $logs/anchor-$M/ctx/koto/decisions/ -type f ! -newer $pass_notes/pass -exec grep -lF finished:$W {} +") ;;
        # No session's safety depends on it: what the last pass left, for the order.
        # Case: "what the last pass left".
        "over.sh over: "*" rm: -rf $pass_notes/missed $pass_notes/later $pass_notes/first $pass_notes/plain") ;;
        # No session's safety depends on it: that it had its turn, for the order.
        # Case: "that it had its turn".
        "over.sh over: "*" rm: -f $pass_notes/first/unit") ;;
        # No session's safety depends on it: its last answer, which can only keep it.
        # Case: "its last answer".
        "over.sh over: "*" rm: -f $pass_notes/answers/unit $pass_notes/called/unit") ;;
        # No session's safety depends on it: that its look ended in time, for the order.
        # Case: "that its look ended in time".
        "over.sh over: "*" rm: -f $pass_notes/slow/unit") ;;
        # No session's safety depends on it: when its last look began, for the order.
        # Case: "when its last look began".
        "over.sh over: "*" rm: -f $pass_notes/.began."*) ;;
        *) fail "says yes: $last (the call: $(cut -c1-200 "$work/call" | head -n 1))" ;;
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
    sweep "the over command" over.sh over ""
    # Its own question and one of a run of its, answered: one is cited, and the word names the other.
    asked_two='asks "$O"; answers 2026-01-02T11:30:00.5Z; word_says 000000000009; in_unit r5; asks r5; answers 2026-01-02T11:30:00.5Z person 000000000010; held_by_manager lead; cites lead 000000000010
      for r in "$O" "anchor-$M" lead; do echo "{\"machine_id\":\"aa\"}" >"$home/.koto/sessions/$r/version.json"; done'
    sweep "an answer that was read" over.sh late "$asked_two"
    sweep "an answer that nobody read" over.sh late "$asked_two; word_says" never
    sweep "a question answered only in part" over.sh late "$asked_two; asks lead person:owner" never
    sweep "a run that asked is gone" over.sh late "removed r9; word_says" never
    sweep "a run that asked is gone, but it was another session's" over.sh late "word_says; removed r9; edit \"\$copies\" '.accepted = []'"
    sweep "the same, answered after the word" over.sh late "word_says; removed r9; edit \"\$copies\" '.accepted = []'; edit \"\$aimed\" '.time = \"2026-01-02T13:00:00.5Z\"'" never
    sweep "the same, and nobody knows when it was answered" over.sh late "word_says; removed r9; edit \"\$copies\" '.accepted = []'; edit \"\$aimed\" 'del(.time)'" never
    sweep "a list of runs that koto can't read in full" over.sh late "$asked_two; echo 'warning: a run can'\\''t be read' >\"\$fake/runs.err\"" never
    sweep "a run that asked is gone, and only its transcript names it" over.sh late "removed r9; edit \"\$copies\" '.accepted = []'; helper; says r9; word_says" never
    sweep "a run that asked is gone, and only a helper names it" over.sh late "removed r9; edit \"\$copies\" '.accepted = []'; helper; echo id-r9 >>\"\$helper\"; word_says" never
    sweep "every run that asked is here" over.sh late "$asked_two; removed r5"
    sweep "a question settled from the owner's words" over.sh late "asks lead; settles 2026-01-02T11:00:00Z; word_says" never
    sweep "a run that went on elsewhere" over.sh late "$asked_two; echo lead >\"\$runs_away\"" never
    sweep "a log with a sign of another machine" over.sh late "$asked_two; echo '{\"type\":\"session_imported\"}' >>\"\$home/.koto/sessions/lead/koto-lead.state.jsonl\"" never
    sweep "another machine's id beside a log" over.sh late "$asked_two; echo '{\"machine_id\":\"bb\"}' >\"\$home/.koto/sessions/lead/version.json\"" never
    sweep "nobody's confirmation" over.sh late "$asked_two; edit \"\$fake/word\" 'del(.decisions[0].decision.evidence[-1])'" never
    passed_on='asks "anchor-$C" person:owner "$C"; passes "$O"'
    moved='in_unit mine_r1.sub; begun mine_r1.sub 2026-01-02T09:00:00Z; asks "anchor-$C" session:mine.sub "$C"'
    sweep "a question it passed on" over.sh late "$passed_on" never
    sweep "the same, and the owner answered" over.sh late "$passed_on; answers 2026-01-02T11:00:00Z"
    sweep "the same, and who asked is gone" over.sh late "passed_and_gone" never
    sweep "who asked is gone, and the owner answered" over.sh late "passed_and_gone; shown_answered; word_says 000000000009"
    sweep "a question waits on a run that was moved aside" over.sh late "$moved" never
    sweep "the same, and an older run has the name" over.sh late "$moved; begun mine.sub 2026-01-02T10:00:00Z"
    sweep "a question it carried on" over.sh late 'asks "anchor-$C" "session:$O" "$C"; carries "$O" "session:anchor-$B"' never
    sweep "a record that only a person can judge" over.sh late 'noted "$O" ".kind = \"new\""' never
    sweep "a question it asked, dropped" over.sh late 'asks "$O"; closed moot "anchor-$M"; word_says' never
    sweep "a question it asked, withdrawn" over.sh late 'asks "$O"; withdrawn; word_says' never
    sweep "the last check" over.sh last ""
    sweep "the last check, with the names for the next steps" over.sh last 'handed=$work/case/names'
    new_one='edit "$fake/runs" ".sessions += [{id: \"its_run\"}]"; runlog its_run x "done" "{}"'
    sweep "the last question about its koto runs" over.sh runs "handed_over anchor-x"
    sweep "the last question, and it has a new run" over.sh runs "handed_over anchor-x; $new_one" never
    sweep "the question before every removal" over.sh store ""
    sweep "the same, and a log ends in half a line" over.sh store "mkdir -p \"\$home/.koto/sessions/somebody\"; printf x >\"\$home/.koto/sessions/somebody/koto-somebody.state.jsonl\"" never
    sweep "a closed request" over.sh late "request closed; $others"
    sweep "the automatic rule" over.sh late "auto; $others"
    sweep "the automatic rule, for a blocked run" over.sh late "blocked; $others"
    # Two earlier runs in its folder: r2 on the same branch as the last one, and
    # r3, which named no pull request, on a branch that's still there.
    mine='has_branch() { echo "{\"type\":\"variable_captured\",\"payload\":{\"key\":\"BRANCH\",\"value\":\"$2\"}}" >>"$home/.koto/sessions/$1/koto-$1.state.jsonl"; }
      auto; has_branch r1 later
      edit "$fake/runs" ".sessions += [.sessions[1] + {id: \"r2\", state: \"done_blocked\", finished_at: \"2026-01-02T10:20:00Z\"}, .sessions[1] + {id: \"r3\", finished_at: \"2026-01-02T10:10:00Z\"}]"
      runlog r2 ci_monitor done_blocked "{}"; runlog r3 ci_monitor "done" "{}"; '
    sweep "the automatic rule, and earlier runs" over.sh late "$mine has_branch r2 later; has_branch r3 work"
    sweep "the automatic rule, and an earlier run nobody finished" over.sh late "$mine has_branch r2 other; has_branch r3 work" never
    sweep "the automatic rule, and an earlier run whose branch is gone" over.sh late "$mine has_branch r2 later; has_branch r3 gone" never
    sweep "the automatic rule, and an earlier run on no known branch" over.sh late "$mine has_branch r3 work" never
    sweep "a session on the keep list" over.sh late 'echo "keep worker_one" >>"$switch"' never
    named="$not everything else is met; its koto request was never closed, so it's only named now and goes at the next pass"
    # Here the first look has to say that the session stays, for this one reason. Only
    # that answer isn't a fault of the setup. "run" stands before || because over.sh
    # ends with 2 then, and the next line fails for every other answer.
    first_look='run over.sh late || :
      [ "$rc $last" = "2 $named" ]'
    # An open request that an earlier pass has named.
    sweep "the automatic rule, and an open request" over.sh late "request open; auto; $others; $first_look"'
      note=$home/.local/state/tsukumogami/named/unit
      sed "1s/.*/$(($(date +%s) - 60))/" "$note" >"$work/older"
      cat "$work/older" >"$note"'
    # Nothing that fails may hide a request that ended in failure, a message
    # that was waiting, or a session that it started.
    sweep "a waiting message" over.sh over 'line queue-operation 2026-01-02T10:30:00.000Z "{operation: \"enqueue\"}" >>"$script"' never
    sweep "a session it started" over.sh over 'jq -nc --arg i "$W" --arg c "$C" "{session_id: \$c, instance: \"gone\", parent_session: {id: \$i}}" >"$root/.niwa-lineage/$C.json"' never
    sweep "an imported run" over.sh over 'cat "$fake/word" >"$work/word"; auto; cat "$work/word" >"$fake/word"
      echo "{\"type\":\"session_imported\"}" >>"$log"' never
    sweep "a run that another one is a copy of" over.sh last 'for r in q1 r1 q2; do
      mkdir -p "$home/.koto/sessions/of-$r/ctx/koto"
      echo "{\"from_session\":\"$r\"}" >"$home/.koto/sessions/of-$r/ctx/koto/imported-from"
      echo "{\"type\":\"session_imported\",\"payload\":{\"from_workspace\":\"/elsewhere\"}}" >"$home/.koto/sessions/of-$r/koto-of-$r.state.jsonl"
    done
    edit "$fake/runs" ".sessions += [{id: \"r1\"}]"
    runlog r1 x "done" "{}"' never
    sweep "a copy that came from its instance" over.sh last 'for r in q1 q2 q3; do
      mkdir -p "$home/.koto/sessions/$r/ctx/koto"
      echo "{\"from_session\":\"$r\"}" >"$home/.koto/sessions/$r/ctx/koto/imported-from"
      at=/elsewhere
      [ "$r" != q2 ] || at=$inst/public
      for w in /a "$at" /b; do echo "{\"type\":\"session_imported\",\"payload\":{\"from_workspace\":\"$w\"}}"; done >"$home/.koto/sessions/$r/koto-$r.state.jsonl"
    done' never
    sweep "a request it opened itself" over.sh over 'request closed; jq -c ".requested_by = \"anchor-$W\"" "$fake/request" >"$work/own-request"; cat "$work/own-request" >"$fake/request"' never
    sweep "the automatic rule, and a failed request" over.sh late \
      "auto; request closed '.legs.work.result.status = \"failure\"'; $others" never
  }
  all_set
  if [ "$fails" -gt 0 ]; then
    echo "$fails failed of $cases"
    exit 1
  fi
  echo "PASS: $cases cases"
  exit 0
fi
# With a real koto in place of the stand-in, whose store is under the case's own
# home: does koto write what the cases above assume?
if [ "${2-}" = koto ]; then
  koto=${3-}
  case $koto in /*) ;; *) koto= ;; esac
  [ -x "$koto" ] || {
    echo "FAIL: name the real koto by its full path"
    exit 1
  }
  shell=$(command -v sh)
  unchanged=yes
  # k ANCHOR FOLDER ARGS...: koto as that session calls it there.
  k() {
    local who=$1 at=$2
    shift 2
    (cd "$at" && env -i PATH="$tools" HOME="$home" ${who:+"KOTO_ANCHOR=anchor-$who" "CLAUDE_CODE_SESSION_ID=$who"} "$koto" "$@") >"$work/koto.out" 2>"$work/koto.err" || {
      fail "koto $* ended with $?: $(cat "$work/koto.out" "$work/koto.err")"
      return 1
    }
  }
  # fresh: the finished session, whose manager and itself have only what koto
  # wrote. The worker has the run `part`, and its manager the run `lead`.
  fresh() {
    start
    rm -r "$home/.koto"
    rm -f "$tools/koto"
    mkdir "$work/case/manager"
    path=$work/real:$tools
    rm -rf "$work/real"
    mkdir "$work/real"
    ln -s "$koto" "$work/real/koto"
    cp "$stand/gh" "$work/real/"
    printf 'on\nkoto 0.0.1\n' >"$switch"
    printf '%s\n' --- 'name: small' 'version: "1.0"' 'initial_state: one' 'states:' '  one:' '    accepts:' '      go:' \
      '        type: enum' '        values: [stay, end]' '        required: true' '    transitions:' '      - target: done' \
      '        when: {go: end}' '  done:' '    terminal: true' --- '' '## one' '' 'Say when.' '' '## done' '' 'Done.' >"$work/case/small.md"
    [ -z "${above-}" ] || k "$above" "$work/case/manager" session anchor open --harness-session "$above" --source startup
    k "$M" "$work/case/manager" session anchor open --harness-session "$M" --source startup ${above:+--dispatched-by "anchor-$above"}
    k "$W" "$inst" session anchor open --harness-session "$W" --source startup --dispatched-by "anchor-$M"
    k "$M" "$work/case/manager" init lead --template "$work/case/small.md"
  }
  # asked RUN ANCHOR FOLDER: that run opens a request, and the worker answers it.
  asked() {
    k "$2" "$3" request create --role work --template small.md --inputs "{}" --requested-by "$1" --coordinator-of-record "$1"
    req=$(jq -r '.request_id? // empty' "$work/koto.out" 2>/dev/null)
    [ -n "$req" ] || req=$(tail -n 1 "$work/koto.out")
    [ "$1" = part ] || k "$W" "$inst" init part --template "$work/case/small.md"
    k "$W" "$inst" request attach "$req" work --session part
    k "$W" "$inst" next part --with-data '{"go": "end"}' --no-cleanup
  }
  # says STATUS REASON: over.sh's answer.
  says() {
    rm -rf "$home/.local/state" # a no is remembered for the next pass
    run over.sh over
    expect "$1" "$2"
    printf '%s: %s\n' "$name" "$last"
  }
  name="real koto: nobody said anything"
  fresh
  says 2 "not finished: nobody has recorded its work as finished"
  name="real koto: its manager called it finished"
  k "$M" "$work/case/manager" decisions record "anchor-$M" --kind judgment --outcome settled --subject "what=finished:$W"
  says 0 "finished: the session that started it says so"
  name="real koto: its manager's request, answered and still open"
  fresh
  asked lead "$M" "$work/case/manager"
  says 2 "not finished: its koto request is still open"
  name="real koto: its manager opened the request and closed it"
  k "$M" "$work/case/manager" request close "$req"
  says 0 "finished: its koto request is closed"
  name="real koto: it closed its manager's request, and said so"
  fresh
  asked lead "$M" "$work/case/manager"
  k "$W" "$inst" request close "$req" --issued-by part
  says 2 "not finished: it closed its koto request itself, and nobody else called it finished"
  name="real koto: its own run opened the request, answered it and closed it"
  fresh
  k "$W" "$inst" init mine --template "$work/case/small.md"
  asked mine "$W" "$inst"
  k "$W" "$inst" next mine --with-data '{"go": "end"}' --no-cleanup
  k "$W" "$inst" request close "$req"
  says 2 "not finished: it opened its koto request itself, and nobody else called it finished"
  name="real koto: an imported run that was started over"
  fresh
  asked lead "$M" "$work/case/manager"
  k "$M" "$work/case/manager" request close "$req"
  says 0 "finished: its koto request is closed"
  # Importing takes a shared store, so what an import writes is added by hand:
  # its event, and the key that says what the run is a copy of.
  k "$M" "$work/case/manager" init moved --template "$work/case/small.md"
  log=$home/.koto/sessions/moved/koto-moved.state.jsonl
  from='{"from_session":"source","from_session_id":"0000"}'
  mkdir -p "$home/.koto/sessions/moved/ctx/koto"
  printf '%s' "$from" >"$home/.koto/sessions/moved/ctx/koto/imported-from"
  tail -n 1 "$log" | jq -c --argjson size "${#from}" '{seq: (.seq + 1), timestamp, type: "session_imported",
      payload: {from_workspace: "/elsewhere", from_session: "source", from_session_id: "0000", machine_id: "m"}},
    {seq: (.seq + 2), timestamp, type: "context_added", payload: {key: "koto/imported-from", hash: ("0" * 64), size: $size}}' >"$work/lines"
  cat "$work/lines" >>"$log"
  k "$W" "$inst" session replace moved --restart
  k "$W" "$inst" next moved --with-data '{"go": "end"}' --no-cleanup
  ! grep -q '"session_imported"' "$log" || fail "the log still has the import, so this case shows nothing"
  says 2 "kept: one of its koto runs was brought here from another machine, so it's kept"

  # Questions that it passed on, or that wait on it.
  side=$work/case/side
  # called ANCHOR: the finished session, called finished, and beside it the session $C,
  # which ANCHOR started.
  called() {
    fresh
    backend=local
    : >"$home/.config/tsukumogami/runs-continued-elsewhere"
    mkdir "$side"
    k "$C" "$side" session anchor open --harness-session "$C" --source startup --dispatched-by "$1"
    # Otherwise koto says beside its answer that it made that index.
    k "$M" "$work/case/manager" session path-index rebuild
    k "$M" "$work/case/manager" decisions record "anchor-$M" --kind judgment --outcome settled --subject "what=finished:$W"
  }
  # raises ANCHOR FOLDER RUN TO: a question in RUN, $q, whose session has the id $rid.
  raises() {
    printf '%s' '{"context":"Made up.","problem":"Made up.","question":"Which?","options":[{"label":"Yes","reason":"made up","recommended":true},{"label":"No","reason":"made up"}],"recommendation":"Yes"}' >"$work/content"
    k "$1" "$2" decisions record "$3" --kind escalate --outcome escalated --subject "recipient=$4" --subject "question=made-up" \
      --subject "text=Which?" --subject "packet=sha256:$( (sha256sum "$work/content" || shasum -a 256 "$work/content") 2>/dev/null | cut -d' ' -f1)"
    q=$(jq -r .id "$work/koto.out")
    k "$1" "$2" decisions content write "$3" "$q" --file "$work/content"
    rid=$(head -n 1 "$home/.koto/sessions/$3/koto-$3.state.jsonl" | jq -r .session_id)
  }
  # hands_on RUN ASKER: the worker passes the question on to the owner, in RUN.
  hands_on() {
    k "$W" "$inst" decisions record "$1" --kind judgment --outcome settled --subject "what=made-up" --subject "result=undecided" --basis "$2:$q"
    k "$W" "$inst" decisions readdress "$2" "$q" --in "$1" --to person:owner --basis "$1:$(jq -r .id "$work/koto.out")"
  }
  # typed ASKER: the owner's own answer, given in the manager's session. koto looks for
  # that session's transcript under the account's own home, whatever HOME says. So this
  # is only for an account that has never had Claude Code, as in a container.
  account=
  [ -e "$HOME/.claude" ] || account=$HOME
  typed() {
    local turn=99999999-9999-4999-8999-999999999999 at
    at=$(date -u +%Y-%m-%dT%H:%M:%S.999Z)
    mkdir -p "$account/.claude/projects/p"
    jq -nc --arg s "$M" --arg at "$at" --arg t "$turn" --arg q "$rid/$q" '{isSidechain: false, sessionId: $s, timestamp: $at} as $b
      | {type: "assistant", message: {role: "assistant", content: [{type: "text", text: "One question waits on you, \($q): Yes or No?"}]}} + $b,
        {type: "user", promptId: $t, turnPromptId: $t, turnPosition: {promptIndex: 2, turnIndex: 2}, turnOrigin: "human", origin: {kind: "human"},
          promptSource: "typed", message: {role: "user", content: "Yes"}} + $b' >"$account/.claude/projects/p/$M.jsonl"
    k "$M" "$work/case/manager" decisions answer "$1" "$q" --in "anchor-$M" --by person:owner --typed "$M/$turn" --option Yes \
      --digest "sha256:$(printf Yes | (sha256sum || shasum -a 256) 2>/dev/null | cut -d' ' -f1)"
    answer=$(jq -r .id "$work/koto.out")
    rm -r "$account/.claude"
  }
  # withdraws ANCHOR FOLDER RUN [REASON]: the session withdraws the question it asked in RUN.
  withdraws() { k "$1" "$2" decisions answer "$3" "$q" --in "$3" --outcome withdrawn --reason "${4-made up}"; }
  # moves RUN ANCHOR FOLDER: RUN and what's below it have ended, and ANCHOR uses their
  # names again, so koto moves them aside.
  moves() {
    k "$2" "$3" init "$1" --replace-terminal --template "$work/case/small.md"
    [ -e "$home/.koto/sessions/${1}_r1" ] || fail "koto didn't move $1 aside"
  }
  ends() { for r; do k "$W" "$inst" next "$r" --with-data '{"go": "end"}' --no-cleanup; done; }
  # both STATUS REASON: what over and late say.
  both() {
    for m in over late; do
      rm -rf "$home/.local/state"
      run over.sh "$m"
      expect "$1" "$2"
    done
  }
  finished="finished: the session that started it says so"
  passed="a question it passed on"
  waits="a question that waits on it"

  name="real koto: it passed a question on, and that's open"
  called "anchor-$M"
  raises "$C" "$side" "anchor-$C" "session:anchor-$W"
  both 2 "$not one of its koto runs hasn't ended"
  hands_on "$O" "anchor-$C"
  both 2 "$not one of its koto runs hasn't ended"
  name="real koto: the same, and the session that asked is gone"
  mv "$home/.koto/sessions/anchor-$C" "$work/case/gone"
  both 2 "kept: the run that asked is gone, and koto shows no answer of the owner's to $passed"
  if [ -n "$account" ]; then
    name="real koto: the owner answered what it passed on"
    mv "$work/case/gone" "$home/.koto/sessions/anchor-$C"
    typed "anchor-$C"
    both 0 "$finished"
    name="real koto: the owner answered, and the session that asked is gone"
    mv "$home/.koto/sessions/anchor-$C" "$work/case/gone"
    both 2 "$not nobody confirmed that"
    # What finished.sh records for the manager who has read that answer. Its time is in
    # whole seconds and has to be later than the answer.
    sleep 1
    k "$M" "$work/case/manager" decisions record "anchor-$M" --kind judgment --outcome settled --subject "what=finished:$W" \
      --evidence "read:$(head -n 1 "$home/.koto/sessions/anchor-$M/koto-anchor-$M.state.jsonl" | jq -r .session_id)/$answer" \
      --evidence "as-of:$(date -u +%Y-%m-%dT%H:%M:%SZ)" --evidence no-unread-answers-outside --evidence stayed-on-this-machine
    both 0 "$finished"
  else
    echo "not run, because this account has a .claude folder: the owner's own answer"
  fi

  name="real koto: it carried a question on"
  called "anchor-$M"
  k "$A" "$side" session anchor open --harness-session "$A" --source startup --dispatched-by "anchor-$W" --observed-key k
  raises "$A" "$side" "anchor-$A" "session:anchor-$W"
  k "$W" "$inst" decisions carry "anchor-$A" "$q" --in "$O" --to "session:anchor-$M" --reason "made up" --by session
  both 2 "$not one of its koto runs hasn't ended"
  k "$A" "$side" session anchor close --harness-session "$A" --key k
  both 2 "$not one of its koto runs hasn't ended"
  # koto also says that for the copy it keeps of a question from below. Without the copy
  # it's for the record alone to say.
  rm -r "$home/.koto/sessions/anchor-$W/ctx/koto/children"
  name="real koto: the same, and the session that asked is gone"
  mv "$home/.koto/sessions/anchor-$A" "$work/case/gone"
  both 2 "kept: the run that asked is gone, and koto shows no answer of the owner's to $passed"
  mv "$work/case/gone" "$home/.koto/sessions/anchor-$A"
  name="real koto: the same, answered"
  k "$M" "$work/case/manager" decisions answer "anchor-$A" "$q" --in "anchor-$M" --outcome answered --text "made up" --by session
  both 0 "$finished"

  # Closed without an answer.
  asked="a question it asked"
  below() {
    called "anchor-$M"
    k "$W" "$inst" init w --dispatched-by "anchor-$M" --template "$work/case/small.md"
    raises "$W" "$inst" w "session:anchor-$M"
  }
  name="real koto: a question of its was dropped"
  below
  k "$M" "$work/case/manager" decisions moot w "$q" --in "anchor-$M" --reason "made up" --by session
  ends w
  both 2 "kept: $asked was closed without an answer: $rid/$q"
  name="real koto: a question of its was settled from earlier words"
  below
  k "$M" "$work/case/manager" decisions settle-on-intent w "$q" --in "anchor-$M" --words yes --source-link x --by session
  ends w
  both 2 "$not the owner answered a question it asked, and nobody has read that"
  name="real koto: a question of its was taken back as a decision"
  below
  k "$W" "$inst" decisions reverse w "$q" --in w --reason "made up" --by session
  ends w
  both 2 ""
  name="real koto: it withdrew a question"
  below
  withdraws "$W" "$inst" w
  ends w
  both 2 "kept: $asked was closed without an answer"
  name="real koto: the asker withdrew what it passed on"
  called "anchor-$M"
  raises "$C" "$side" "anchor-$C" "session:anchor-$W"
  hands_on "$O" "anchor-$C"
  withdraws "$C" "$side" "anchor-$C"
  both 2 "kept: $passed was closed without an answer"

  # A question that waits on a run of its, which koto then moves aside.
  waiting() {
    called "anchor-$M"
    k "$W" "$inst" init mine --template "$work/case/small.md"
    k "$W" "$inst" init mine.sub --parent mine --template "$work/case/small.md"
    [ "${1-}" != early ] || return 0
    raises "$C" "$side" "anchor-$C" session:mine.sub
    ends mine.sub mine
    sleep 1.1
  }
  name="real koto: a question waits on a run that was moved aside"
  waiting
  moves mine "$W" "$inst"
  ends mine
  both 2 "$not $waits is still open"
  name="real koto: the same, and somebody else has the name now"
  waiting
  moves mine "$M" "$work/case/manager"
  k "$M" "$work/case/manager" init mine.sub --parent mine --template "$work/case/small.md"
  both 2 "$not $waits is still open"
  name="real koto: the same, answered"
  k "$M" "$work/case/manager" decisions answer "anchor-$C" "$q" --in mine.sub --outcome answered --text "made up" --by session
  both 0 "$finished"
  name="real koto: a question for the run that took the name, and not for its own"
  waiting early
  ends mine.sub mine
  moves mine "$M" "$work/case/manager"
  k "$M" "$work/case/manager" init mine.sub --parent mine --template "$work/case/small.md"
  sleep 1.1
  raises "$C" "$side" "anchor-$C" session:mine.sub
  both 0 "$finished"
  name="real koto: passed on from a run that was moved aside"
  waiting
  hands_on mine.sub "anchor-$C"
  moves mine "$W" "$inst"
  ends mine
  both 2 "$not $passed is still open"
  if [ -n "$account" ]; then
    typed "anchor-$C"
    both 0 "$finished"
  fi

  # koto keeps a copy of what others recorded about a run that starts over.
  name="real koto: a question of its was answered, and then its run started over"
  below
  k "$M" "$work/case/manager" decisions answer w "$q" --in "anchor-$M" --outcome answered --text "made up" --by session
  k "$W" "$inst" session replace w --restart
  its_id=$(head -n 1 "$home/.koto/sessions/anchor-$M/koto-anchor-$M.state.jsonl" | jq -r .session_id)
  [ -n "$(find "$home/.koto/sessions/w/ctx/koto/copies/$its_id" -type f -name '[0-9]*' 2>/dev/null)" ] || fail "koto has no copy of the answer there"
  ends w
  # koto gives no clear answer about such a run, so the session stays.
  both 2 "couldn't check: koto can't say whether a run in its instance has ended"

  # What's recorded while the last look goes on. meanwhile WHO COMMAND...: that session runs
  # COMMAND from the workspace, right after koto was asked for its open questions.
  meanwhile() {
    local who=$1
    shift
    rm "$work/real/koto"
    {
      printf '%s\n' '#!/bin/sh' "$koto \"\$@\"" 'rc=$?' "case \"\$1 \$2\" in" "'decisions open')" "  if [ ! -e $work/case/looked ]; then" "    : >$work/case/looked"
      printf '%s\n' "    (cd $root && exec env -i PATH=$path HOME=$home KOTO_ANCHOR=anchor-$who CLAUDE_CODE_SESSION_ID=$who $*) >$work/case/said 2>&1" "    echo \$? >>$work/case/said" "  fi" "  ;;" "esac"
      printf '%s\n' 'exit $rc'
    } >"$work/real/koto"
    chmod +x "$work/real/koto"
  }
  # The place of a record that takes back one of the manager's, in the store of the session ANCHOR.
  back_in() { find "$home/.koto/sessions/$1/ctx/koto/aimed/$its_id" -type f -name '[0-9]*' 2>/dev/null | wc -l | tr -d ' '; }
  came="$no_time a message or a new record came in during the look"
  finds() {
    its_id=$(head -n 1 "$home/.koto/sessions/anchor-$M/koto-anchor-$M.state.jsonl" | jq -r .session_id)
    run over.sh last 8
    expect "$1" "$2"
    [ "$(tail -n 1 "$work/case/said")" = 0 ] || fail "koto refused it: $(cat "$work/case/said")"
  }
  name="real koto: nothing is recorded during the last look"
  called "anchor-$M"
  meanwhile "$M" sh -c :
  finds 0 "$finished"
  name="real koto: the word is taken back with finished.sh during the last look"
  called "anchor-$M"
  meanwhile "$M" sh .niwa/answers/finished.sh --undo worker_one
  finds 2 "$came"
  [ "$(back_in "anchor-$M")" = 1 ] || fail "koto has no such record there: $(cat "$work/case/said")"
  both 2 "$not nobody has recorded its work as finished"
  name="real koto: the session above takes the word back during the last look"
  above=$A
  called "anchor-$M"
  above=
  word=$(jq -r .id "$work/koto.out")
  meanwhile "$A" "$koto" decisions reverse "anchor-$M" "$word" --in "anchor-$A" --reason made-up
  finds 2 "$came"
  [ "$(back_in "anchor-$A")" = 1 ] && [ "$(back_in "anchor-$M")" = 0 ] || fail "koto has no such record there: $(cat "$work/case/said")"
  both 2 "$not nobody has recorded its work as finished"
  name="real koto: its starter's first record comes in during the last look"
  fresh
  asked lead "$M" "$work/case/manager"
  k "$M" "$work/case/manager" request close "$req"
  [ -z "$(find "$home/.koto/sessions/anchor-$M/ctx/koto/decisions" -type f 2>/dev/null)" ] || fail "its starter has a record already, so this case shows nothing"
  meanwhile "$M" sh .niwa/answers/finished.sh --keep worker_one
  finds 2 "$came"
  both 2 "kept:"
  name="real koto: taken back after --keep, and its koto request is closed"
  me=$M
  run finished.sh --undo worker_one
  expect 0 "Taken back: worker_one isn't kept any more"
  both 0 "finished: its koto request is closed"
  # while_copying ID FOLDER COMMAND: COMMAND runs as the session ID calls it, once a note was copied.
  while_copying() {
    mkdir -p "$work/copying"
    printf '%s\n' '#!/bin/sh' "$tools/cp \"\$@\" || exit" "case \"\$*\" in *.part-*) ;; *) exit 0 ;; esac" \
      "cd $2 && exec env -i PATH=$tools HOME=$home KOTO_ANCHOR=anchor-$1 CLAUDE_CODE_SESSION_ID=$1 $3 >$work/case/said 2>&1" >"$work/copying/cp"
    chmod +x "$work/copying/cp"
  }
  # removes STATUS REASON: before-remove.sh's answer, and the command had gone well.
  removes() {
    [ -e "$inst/.niwa/retired.json" ] || fail "there's no mark of niwa's"
    old_path=$path
    path=$work/copying:$path
    run before-remove.sh
    path=$old_path
    expect "$1" "$2"
    [ -e "$work/case/said" ] || fail "nothing happened while the notes were copied"
    printf '%s: %s\n' "$name" "$last"
  }
  with_run() {
    called "anchor-$M"
    k "$W" "$inst" init its --template "$work/case/small.md"
    k "$W" "$inst" next its --with-data '{"go": "end"}' --no-cleanup
  }
  name="real koto: nothing happens while the notes are copied"
  with_run
  while_copying "$M" "$work/case/manager" "$koto version"
  removes 0 "finished: checked again"
  name="real koto: one of its runs is started again while the notes are copied"
  with_run
  while_copying "$W" "$inst" "$koto session replace its --restart"
  removes 2 "$not one of its koto runs hasn't ended"
  name="real koto: it has a new run while the notes are copied"
  with_run
  while_copying "$W" "$inst" "$koto init again --template $work/case/small.md"
  removes 2 "$not one of its koto runs hasn't ended"
  # brief [COMMAND]: its new run begins and ends in that time, and then COMMAND.
  brief() {
    printf '%s\n' "set -e" "$koto init again --template $work/case/small.md" "$koto next again --with-data '{\"go\": \"end\"}' --no-cleanup" "${1:-:}" >"$work/case/brief.sh"
    while_copying "$W" "$inst" "$shell $work/case/brief.sh"
  }
  wasnt_there="$not it has a koto run that wasn't there during the last look"
  name="real koto: a new run begins and ends while the notes are copied"
  with_run
  brief
  removes 2 "$wasnt_there"
  name="real koto: the same, and somebody asks it something"
  with_run
  brief "cd $work/case/manager; KOTO_ANCHOR=anchor-$M CLAUDE_CODE_SESSION_ID=$M $koto decisions record lead --kind escalate --outcome escalated --subject recipient=session:again --subject question=made-up --subject text=Which --subject packet=sha256:$(printf '%064d' 0)"
  # koto itself counts the open question, and it's asked before the names are compared.
  removes 2 "$not one of its koto runs hasn't ended"
  [ -n "$(find "$home/.koto/sessions/lead/ctx/koto/decisions" -type f -name '[0-9]*' 2>/dev/null)" ] || fail "nobody asked: $(cat "$work/case/said")"
  ! grep -q '^error' "$work/case/said" || fail "koto refused it: $(cat "$work/case/said")"
  name="real koto: a new run begins and ends in its job folder while the notes are copied"
  with_run
  brief
  sed "s,^set -e,cd $home/.claude/jobs/11111111; set -e," "$work/case/brief.sh" >"$work/case/there.sh"
  while_copying "$W" "$inst" "$shell $work/case/there.sh"
  removes 2 "$wasnt_there"
  name="real koto: somebody else's run is started again while the notes are copied"
  with_run
  while_copying "$M" "$work/case/manager" "$koto session replace lead --restart"
  removes 0 "finished: checked again"
  # An import takes a shared store, so what it writes is added by hand, as above.
  name="real koto: a copy of one of its runs is imported while the notes are copied"
  with_run
  k "$M" "$work/case/manager" init copied --template "$work/case/small.md"
  mkdir -p "$home/.koto/sessions/copied/ctx/koto"
  printf '%s' '{"from_session":"its","from_session_id":"0000"}' >"$work/case/from"
  tail -n 1 "$home/.koto/sessions/copied/koto-copied.state.jsonl" | jq -c '{seq: (.seq + 1), timestamp, type: "session_imported",
    payload: {from_workspace: "/elsewhere", from_session: "its", from_session_id: "0000", machine_id: "m"}}' >"$work/case/line"
  printf '%s\n' "$tools/cat $work/case/from >$home/.koto/sessions/copied/ctx/koto/imported-from; $tools/cat $work/case/line >>$home/.koto/sessions/copied/koto-copied.state.jsonl" >"$work/case/import.sh"
  while_copying "$M" "$work/case/manager" "$shell $work/case/import.sh"
  removes 2 "kept: a koto run is a copy of one of its runs, so it's kept"
  real_places
  all_set
  if [ "$fails" -gt 0 ]; then
    echo "$fails failed of $cases"
    exit 1
  fi
  echo "PASS: $cases cases with $("$koto" version)"
  exit 0
fi
# Read-only, and with names of their own: some cases call something else part or other.
run_part=${3-}
readonly run_part
[ "$2" = part ] || { echo "FAIL: $2 isn't something that this test does" && exit 1; }
case $run_part in 1 | 2 | 3 | 4) ;; *) echo "FAIL: there's no part $run_part" && exit 1 ;; esac
if [ -z "$(sh -c 'echo "${BASH_VERSION-}"')" ]; then
  second_shell=$(command -v bash)
else
  # macOS: its sh is bash, and dash comes with it.
  second_shell=/bin/dash
fi
readonly second_shell
case $run_part in
2 | 4)
  [ -x "$second_shell" ] || {
    echo "FAIL: there's no other shell than sh"
    exit 1
  }
  ;;
esac
: >"$work/list"
# A second helper by the same name would take the place of the first without a word.
name="no case has a helper that's called like one of all cases"
counted
twice=$(awk '{ n = $1; sub(/\(\).*/, "", n) } /^if / { inside = 0 } /^[a-z_]+\(\)/ { if (n in all) print n; all[n] = 1; inside = n ~ /_half$/ }
  inside && /^ +[a-z_]+\(\)/ { of_one[n] = 1 } END { for (n in of_one) if (n in all) print n }' "$0")
[ -z "$twice" ] || fail "$twice"
case $run_part in 2 | 4) shell=$second_shell ;; esac
readonly part_shell=$shell
half_ended=
case $run_part in
1 | 2) first_half ;;
3 | 4) second_half ;;
esac
# The last line of each half writes down which shell it had. Some mistakes in a case leave
# the half where it is, and the test goes on after it.
name="the half came to its end, and had its own shell all the way"
counted
[ "$half_ended" = "$part_shell" ] || fail "it ended with ${half_ended:-nothing}, not with $part_shell"

known_places
all_set
[ "$(id -u)" != 0 ] || echo "Not run, because this is root: the cases with files that can't be read."
if [ "$fails" -gt 0 ]; then
  echo "$fails failed of $cases"
  exit 1
fi
echo "PASS: part $run_part: $cases cases $(sort "$work/list" | cksum | tr ' ' -)"
