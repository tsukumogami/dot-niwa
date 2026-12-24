#!/bin/sh
# .niwa/answers/over.sh [over|late|full|automatic]: is a stopped session's work
# over, so that niwa may remove it?
#
#   over  (the default) niwa's [session.over] question, asked in every removal
#         pass, so before every `niwa dispatch`. Reads only what this machine
#         holds, because niwa hands this command no credentials.
#   late  asked by before-remove.sh right before niwa removes a session this
#         command marked. Asks everything again, through koto's configured
#         store, and also the two things that need credentials: open questions
#         and pull requests.
#   full  the same as late whether or not removal is switched on, for
#         finished-list.sh. niwa never runs it.
#   automatic
#         the same as full, as if the switch file had the line `automatic`.
#
# Input: NIWA_REMOVE_PATH (the instance) and NIWA_SESSION_IDS, from the
# workspace root. The answer is the exit status; the last line on standard
# output is the reason, which `niwa list` shows:
#
#   0  finished: ...
#   2  not finished: ...    or  kept: ...   (a kind that's never removed)
#      couldn't check: ...  or  not switched on here: ...
#
# Never 1, niwa's status for "not over": after a 1 niwa refuses a later
# `niwa retire`, and a manager may always retire a worker. Every path to 0
# passes every check, and there is one of them, at the end of this file.
#
# The switch is the file ~/.config/tsukumogami/remove-finished-sessions. No
# file means off. Its first line is `on`; each further line is `automatic`,
# which also turns automatic.sh on, or `keep <session name>`. Any other line
# makes the answer 2 for every session.
# docs/finished-sessions.md describes all of this.
#
# Needs jq and koto, and for late and full git and gh. Runs under any POSIX
# sh, macOS's included.
set -u
LC_ALL=C
export LC_ALL
PATH="$PATH:$HOME/.tsuku/tools/current:$HOME/.tsuku/bin"

mode=${1:-over}
case $mode in
over) limit=3 ;;
late) limit=10 ;;
full | automatic) limit=40 ;;
*)
  echo "couldn't check: over.sh was started with an unknown word"
  exit 2
  ;;
esac
inst=${NIWA_REMOVE_PATH-}
ids=${NIWA_SESSION_IDS-}
switch=$HOME/.config/tsukumogami/remove-finished-sessions
state=$HOME/.local/state/tsukumogami/over
pass_secs=3 # for all the questions of one pass together
pass_gap=35 # seconds after which a question belongs to a new pass
quiet_secs=600 # this long a session's own files must have been unchanged
answering=
switched=off
auto=
[ "$mode" != automatic ] || auto=yes
tmp=
child=
dog=

# finish STATUS REASON: the one way out. A no is remembered for the next pass;
# a yes never is.
finish() {
  trap '' TERM
  [ -z "$dog" ] || kill "$dog" 2>/dev/null
  [ -z "$tmp" ] || rm -rf "$tmp"
  if [ -n "$answering" ] && [ "$1" != 0 ]; then
    { mkdir -p "$state/answers" && printf '%s\n' "$2" >"$state/answers/$unit"; } 2>/dev/null
  fi
  if [ "$mode" = over ] && [ "$switched" = off ]; then
    printf 'not switched on here: %s\n' "$2"
    exit 2
  fi
  printf '%s\n' "$2"
  exit "$1"
}
unsure() { finish 2 "couldn't check: $1"; }
unfinished() { finish 2 "not finished: $1"; }
kept() { finish 2 "kept: $1"; }

# The time ran out, here or in niwa.
timed_out() {
  trap '' TERM
  exec 2>/dev/null
  [ -z "$child" ] || kill -9 "$child" 2>/dev/null
  unsure "reading the records took longer than $limit seconds"
}
trap timed_out TERM

# run COMMAND...: runs it with its output in $tmp/out and $tmp/err. In the
# background, because a shell acts on a signal only between foreground
# commands.
to=out
run() {
  "$@" >"$tmp/$to" 2>"$tmp/err" </dev/null &
  child=$!
  wait "$child"
  rc=$?
  child=
  return "$rc"
}
# word COMMAND...: run, and exactly one non-empty line of output, in $out.
# $tmp/out stays as it was, so COMMAND can read it.
word() {
  out=
  to=word
  run "$@"
  rc=$?
  to=out
  [ "$rc" = 0 ] && out=$(cat "$tmp/word") && [ -n "$out" ] && [ "$(wc -l <"$tmp/word")" -eq 1 ]
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/niwa-over.XXXXXX" 2>/dev/null) || {
  tmp=
  unsure "no temporary folder could be made"
}
main=$$
# watch: stops this script after $limit seconds from now.
watch() {
  [ -z "$dog" ] || kill "$dog" 2>/dev/null
  (
    sleep "$limit" &
    nap=$!
    trap 'kill "$nap" 2>/dev/null; exit 0' TERM
    wait "$nap"
    kill -TERM "$main" 2>/dev/null
  ) >/dev/null 2>&1 </dev/null &
  dog=$!
}
watch

# --- The switch ---

keeps=
if [ -L "$switch" ] || [ -e "$switch" ]; then
  [ ! -L "$switch" ] && [ -f "$switch" ] && [ -r "$switch" ] ||
    unsure "the file that switches removal on isn't a file this account can read"
  n=0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    if [ "$n" = 1 ]; then
      [ "$line" = on ] || unsure "line 1 of the file that switches removal on isn't the word on"
      continue
    fi
    if [ "$line" = automatic ]; then
      auto=yes
      continue
    fi
    name=${line#keep }
    case $line in "keep "?*) ;; *) name= ;; esac
    case $name in
    '' | *[!A-Za-z0-9._+-]*) unsure "line $n of the file that switches removal on can't be read" ;;
    esac
    keeps="$keeps $name"
  done <"$switch"
  [ "$n" -gt 0 ] || unsure "the file that switches removal on is empty"
  switched=on
elif [ -e "${switch%/*}" ] && [ ! -x "${switch%/*}" ]; then
  unsure "the folder of the file that switches removal on can't be read"
elif [ "$mode" = late ]; then
  # It was on when the session was marked and has been switched off since.
  finish 2 "not switched on here: removing finished sessions was switched off again"
fi

# --- The time one pass may take ---

# niwa asks about its stopped sessions one after the other, and a dispatch
# waits for all of them. So the questions of one pass share $pass_secs seconds,
# and a session that comes after that isn't looked at. In the next pass, those
# that were looked at repeat their answer, which takes no time, until every
# session has had its turn. Then all of them are looked at afresh.
if [ "$mode" = over ]; then
  unit=${inst%/}
  unit=${unit##*/}
  case $unit in
  '' | .* | *[!A-Za-z0-9._+-]*) unsure "the instance has an unexpected name" ;;
  esac
  since=
  missed=
  [ ! -f "$state/pass" ] || read -r since missed 2>/dev/null <"$state/pass"
  now=$(date +%s)
  case $since in '' | *[!0-9]* | ???????????*) since=0 ;; esac
  if [ "$now" -lt "$since" ] || [ $((now - since)) -ge "$pass_gap" ]; then
    [ "$missed" = missed ] || rm -rf "$state/answers"
    since=$now
    { mkdir -p "$state" && echo "$since all" >"$state/pass"; } 2>/dev/null ||
      unsure "the time a pass takes can't be noted"
  fi
  if [ -f "$state/answers/$unit" ]; then
    why=
    read -r why 2>/dev/null <"$state/answers/$unit"
    finish 2 "${why:-"couldn't check: its last answer can't be read"}"
  fi
  if [ $((now - since)) -ge "$pass_secs" ]; then
    echo "$since missed" 2>/dev/null >"$state/pass"
    unsure "the time for one pass was used up; it's looked at in one of the next"
  fi
  answering=yes
  limit=$((pass_secs - now + since))
  [ "$limit" = "$pass_secs" ] || watch
fi

for tool in jq koto; do
  command -v "$tool" >/dev/null 2>&1 || unsure "$tool isn't installed, or niwa can't find it"
done
case $inst in /*) ;; *) unsure "niwa named no instance" ;; esac
inst=${inst%/}
[ -d .niwa/sessions ] || unsure "niwa's session records aren't here"

# --- What koto is asked, and in which store ---

# In over mode koto reads this machine's own copy, which needs no credentials.
# Otherwise it reads its configured store, and anything on its standard error
# fails the read: koto answers from the local copy with only a warning there
# when the shared store doesn't answer.
ask_koto() {
  if [ "$mode" = over ]; then
    run env KOTO_SESSION_BACKEND=local koto "$@"
  else
    run koto "$@" && [ ! -s "$tmp/err" ]
  fi
}

uuid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'

# store_matches ID: koto must resolve the store the session was recorded in.
# Without its settings it reads a local store and reports success.
store_matches() {
  ask_koto session dir "anchor-$1" || unsure "koto has no record of this session"
  dir=$(cat "$tmp/out")
  head -n 1 "$dir/koto-anchor-$1.state.jsonl" >"$tmp/head" 2>/dev/null ||
    unsure "koto's record of this session can't be read"
  word jq -r '.origin.store.kind // empty' "$tmp/head" || unsure "koto doesn't say where this session is stored"
  recorded=$out
  ask_koto config get session.backend || unsure "koto doesn't say which store it uses"
  [ "$(cat "$tmp/out")" = "$recorded" ] ||
    unsure "koto here isn't set up for the store this session is in"
}

# --- When the session was last given something to do ---

# For jq: a UTC time as seconds.
jq_time='def t: if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$")
  then sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 else error("not a time") end; '

# last_prompt ID: how the session's last turn ended, in $ended, when it did, in
# $active, and the time of the last thing it was told, in $told. The end of the
# transcript is enough: when the last prompt lies further back, $told is the
# last turn's own time, which is later and so only ever keeps more.
last_prompt() {
  found=
  for f in "$HOME"/.claude/projects/*/"$1.jsonl"; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    if [ -z "$found" ] || [ "$f" -nt "$found" ]; then found=$f; fi
  done
  [ -n "$found" ] || unsure "the session's transcript wasn't found"
  run tail -c 1048576 "$found" || unsure "the session's transcript can't be read"
  mv "$tmp/out" "$tmp/tail" || unsure "the session's transcript can't be read"
  # shellcheck disable=SC2016
  word jq -nRr '
    def text: (.message.content | type) as $t
      | $t == "string" or ($t == "array" and (.message.content | any(.type? != "tool_result")));
    [inputs | fromjson? | objects | select(.isSidechain != true)] as $all
    | [$all[] | select(.type == "user" or .type == "assistant")] as $turns
    | [$all[] | select((.type == "user" and .isMeta != true and text)
        or (.type == "attachment" and .attachment.type? == "queued_command"))] as $prompts
    | ($turns | last) as $end
    | (if $end == null then "none"
       elif $end.type == "assistant" and $end.isApiErrorMessage == true
         then (if $end.error == "rate_limit" then "limit" else "error" end)
       elif $end.type == "assistant" and $end.message.stop_reason == "end_turn" then "clean"
       else "cut" end)
      + " " + ($end.timestamp // "none" | tostring)
      + " " + ((($prompts | last) // $end).timestamp // "none" | tostring)' "$tmp/tail" ||
    unsure "the session's transcript can't be read"
  ended=${out%% *}
  told=${out##* }
  active=${out#* }
  active=${active% *}
}

# after TIME: TIME is a UTC time, and later than the last prompt.
after() {
  # shellcheck disable=SC2016
  word jq -nr --arg a "$1" --arg b "$told" "$jq_time"'
    if ($a | t) > ($b | t) then "yes" else "no" end' ||
    unsure "a recorded time can't be read"
  [ "$out" = yes ]
}

# --- Is the work recorded as finished? ---

# said_finished ID: the session that dispatched it recorded, in its own koto
# anchor, that it's finished (finished.sh), and hasn't taken that back.
said_finished() {
  ask_koto session origin "anchor-$1" || unsure "koto can't say which session started this one"
  # shellcheck disable=SC2016
  word jq -rs --arg a "anchor-$1" '
    if length != 1 or .[0].session != $a then error("odd") else .[0].origin end
    | if .state == "dispatched" and .dispatcher_kind == "anchor"
          and (.dispatcher | type == "string" and test("^anchor-[0-9a-z-]+$")) then .dispatcher
      elif .state == "none" or .state == "unrecorded" then "none"
      else error("odd") end' "$tmp/out" || unsure "koto can't say which session started this one"
  [ "$out" != none ] || return 1
  dispatcher=$out
  ask_koto decisions list "$dispatcher" --format v1 --kind judgment --subject "what=finished:$1" ||
    unsure "koto can't read what the session that started this one recorded"
  # shellcheck disable=SC2016
  word jq -rs --arg d "$dispatcher" --arg w "finished:$1" '
    if length != 1 or .[0].session != $d or (.[0].decisions | type) != "array" then error("odd") else . end
    | [.[0].decisions[]
       | if (.status | type) != "string" then error("odd") else . end
       | select(.status == "in-effect")
       | .decision | select(.kind == "judgment" and .outcome == "settled" and .subject.what == $w)
       | .time | if type == "string" then . else error("odd") end]
    | max // "none"' "$tmp/out" ||
    unsure "koto can't read what the session that started this one recorded"
  [ "$out" != none ] || return 1
  after "$out" || unfinished "it was given more to do after it was called finished"
}

# request_closed ID: every koto request the session worked on is closed as
# resolved, and the session's parts in it ended with finished work. koto keeps
# requests on this machine only.
#
# koto calls a part a success when its run was cancelled, paused or stopped
# early too, so the end states that count are listed here. A request that was
# closed as blocked, or given up after the work was done, doesn't count either.
# It leaves the reason in $undecided, because automatic.sh may still find the
# work merged. Any other end keeps the session.
request_closed() {
  requests=${KOTO_HOME:-$HOME/.koto}/requests
  [ -d "$requests" ] || return 1
  run grep -rlF --include=request.jsonl -- "$1" "$requests"
  case $? in
  0) ;;
  1) return 1 ;;
  *) unsure "koto's requests can't be searched" ;;
  esac
  mv "$tmp/out" "$tmp/files" || unsure "koto's requests can't be searched"
  closed=
  undecided=
  while IFS= read -r file; do
    req=${file%/request.jsonl}
    req=${req##*/}
    run koto request get "$req" || unsure "koto can't read one of this session's requests"
    # shellcheck disable=SC2016
    word jq -rs --arg id "$1" '
      if length != 1 or (.[0].legs | type) != "object" then error("odd") else .[0] end
      | .request_state as $s
      | [.legs[] | select(.bound_by.harness_id? == $id or .promoted_by.harness_id? == $id)] as $mine
      | .close_disposition as $c
      | [$mine[] | (.result.payload.outcome? // "none") as $o
          | .result_final_state as $f
          | if .disposition != "resolved" or .result_source != "promoted" then "bad"
            elif .result.status == "success" and ($o | IN("none", "pr_ready", "ready-awaiting-merge", "merged"))
              and ($f | IN("done", "merged", "ready_awaiting_merge")) then "good"
            elif .result.status == "success" and $o == "scoped" and ($f | IN("done_full_run", "done_republished"))
              then "planned"
            elif .result.status == "failure" and $f == "done_blocked"
              and ($o | IN("none", "blocked", "ready-awaiting-merge")) then "blocked"
            else "bad" end] as $ends
      | if ($mine | length) == 0 then "other"
        elif $s == "open" then "open"
        elif $s != "closed" or ($c | type) != "string" then error("odd")
        elif any($ends[]; . == "bad") or all($ends[]; . == "planned") then "bad"
        elif any($ends[]; . == "blocked") then "blocked"
        elif $c != "all_resolved" then "abandoned"
        else "closed" end' "$tmp/out" || unsure "koto can't read one of this session's requests"
    case $out in
    other) continue ;;
    open) unfinished "its koto request is still open" ;;
    bad) unfinished "its koto request was closed without finished work" ;;
    blocked | abandoned)
      undecided="its koto request was closed as $out"
      continue
      ;;
    esac
    word jq -rs '[.[] | select(.type? == "request.closed") | .timestamp] | last // error("none")' "$file" ||
      unsure "koto doesn't say when this session's request was closed"
    after "$out" || unfinished "it was given more to do after its koto request was closed"
    closed=yes
  done <"$tmp/files"
  [ -n "$closed" ] && [ -z "$undecided" ]
}

# quiet ID: the files that record what the session did have been unchanged for
# ten minutes, so that a scheduled copy of these files can finish. A removal
# deletes them. A file that's missing keeps the session: a stopped session
# normally has all three. So does a time that lies ahead.
quiet() {
  job=$HOME/.claude/jobs/$(printf '%.8s' "$1")
  for f in "$job/state.json" "$job/timeline.jsonl" ".niwa/sessions/$1.json"; do
    [ -f "$f" ] && [ ! -L "$f" ] || unsure "its ${f##*/} is missing, so this never removes it; clean it up by hand"
    # Linux's stat, then macOS's. Each refuses the other's options.
    word stat -c %Y "$f" || word stat -f %m "$f" || unsure "when its files last changed can't be read"
    case $out in '' | *[!0-9]* | ???????????*) unsure "when its files last changed can't be read" ;; esac
    [ $(($(date +%s) - out)) -ge "$quiet_secs" ] ||
      unfinished "its files changed in the last 10 minutes; it stays so that a scheduled copy of them can finish"
  done
}

# --- Open questions and pull requests: late and full only ---

no_questions() {
  ask_koto decisions open --at "anchor-$1" --deadline-secs 8 || unsure "koto can't list the open questions"
  # shellcheck disable=SC2016
  word jq -rs --arg a "anchor-$1" '
    if length != 1 or .[0].at != $a or (.[0].questions | type) != "array"
      or ((.[0].unread // []) | length) > 0 then error("odd") else .[0].questions | length end' "$tmp/out" ||
    unsure "koto can't list the open questions"
  [ "$out" = 0 ] || unfinished "a question it raised, or one waiting on it, is still open"
}

# read_git GITDIR ARGS...: reads a clone's own files. No hook, no monitor, no
# lock, and no configuration of this account.
read_git() {
  gd=$1
  shift
  run env GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0 \
    git --git-dir="$gd" -c core.fsmonitor=false -c core.hooksPath=/dev/null "$@"
}

# slug_of URL: the GitHub repository it names, in $slug.
slug_of() {
  slug=${1%.git}
  case $slug in
  git@github.com:*) slug=${slug#git@github.com:} ;;
  ssh://git@github.com/*) slug=${slug#ssh://git@github.com/} ;;
  https://github.com/*) slug=${slug#https://github.com/} ;;
  *) slug= ;;
  esac
  case $slug in
  '' | */*/* | *[!A-Za-z0-9._/-]* | /* | */) unsure "one of its repositories isn't on GitHub" ;;
  */*) ;;
  *) unsure "one of its repositories isn't on GitHub" ;;
  esac
}

# pull_requests: looks up the pull requests of every branch in the instance's
# clones except each clone's default branch. Stops unless none is open. The
# number of branches with a merged one is left in $merged.
pull_requests() {
  for tool in git gh; do
    command -v "$tool" >/dev/null 2>&1 || unsure "$tool isn't installed, or niwa can't find it"
  done
  : >"$tmp/pairs"
  clones=0
  for g in "$inst"/*/.git "$inst"/*/*/.git; do
    [ -d "$g" ] && [ ! -L "$g" ] || continue
    clones=$((clones + 1))
    read_git "$g" for-each-ref --format='%(refname:lstrip=2)%09%(upstream:remoteref)' refs/heads ||
      unsure "the branches of one of its repositories can't be read"
    mv "$tmp/out" "$tmp/refs" || unsure "the branches of one of its repositories can't be read"
    default=
    if read_git "$g" symbolic-ref -q refs/remotes/origin/HEAD; then
      default=$(sed 's,^refs/remotes/origin/,,' "$tmp/out")
    fi
    tr '\t' '\n' <"$tmp/refs" | sed 's,^refs/heads/,,' | grep -vxF -e "${default:-/}" -e '' | sort -u >"$tmp/names"
    [ -s "$tmp/names" ] || continue
    word git config --file "$g/config" --get remote.origin.url ||
      unsure "one of its repositories doesn't say where it comes from"
    slug_of "$out"
    while IFS= read -r branch; do printf '%s\t%s\n' "$slug" "$branch"; done <"$tmp/names" >>"$tmp/pairs"
  done
  [ "$clones" -gt 0 ] || unsure "no repository was found in its instance"
  merged=0
  [ -s "$tmp/pairs" ] || return 0
  count=$(sort -u "$tmp/pairs" | wc -l | tr -d ' ')
  [ "$count" -le 80 ] || unsure "it has more branches than can be looked up at once"
  word jq -nRr '[inputs | split("\t")] | unique | to_entries
    | "query{" + (map((.value[0] | split("/")) as $r
        | "b\(.key):repository(owner:\($r[0] | @json),name:\($r[1] | @json)){"
        + "open:pullRequests(headRefName:\(.value[1] | @json),states:OPEN,first:1){nodes{number}}"
        + "merged:pullRequests(headRefName:\(.value[1] | @json),states:MERGED,first:1){totalCount}}") | join(" ")) + "}"' \
    "$tmp/pairs" || unsure "its branches can't be looked up"
  run gh api graphql -f "query=$out" || unsure "GitHub can't be asked about its pull requests"
  # shellcheck disable=SC2016
  word jq -rs --argjson n "$count" '
    if length != 1 or .[0].errors != null or (.[0].data | type) != "object" or (.[0].data | length) != $n
    then error("odd") else [.[0].data[]] end
    | if all(.[]; (.open.nodes | type) == "array" and (.merged.totalCount | type) == "number")
      then . else error("odd") end
    | ([.[].open.nodes[].number] | first) as $o
    | if $o != null then "open \($o)" else "merged \([.[] | select(.merged.totalCount > 0)] | length)" end' "$tmp/out" ||
    unsure "GitHub's answer about its pull requests can't be read"
  case $out in
  "open "*) unfinished "pull request #${out#open } is still open" ;;
  esac
  merged=${out#merged }
}

# --- One session ---

# check ID: returns only when nothing speaks against removing the session.
# How it was found finished is left in $how.
check() {
  id=$1
  printf '%s\n' "$id" | grep -Eq "$uuid" || unsure "niwa named a session by something that isn't an id"

  # Who started it, and as what.
  # shellcheck disable=SC2016
  word jq -rs --arg id "$id" --arg p "$inst" --arg u "$uuid" '
    if length != 1 or (.[0] | type) != "object" then error("odd") else .[0] end
    | if .session_id != $id or (.instance_path | type) != "string" or (.instance_path | rtrimstr("/")) != $p
        or (.ephemeral | type) != "boolean" then error("odd")
      elif .origin != "dispatch" or .ephemeral != true then "person"
      elif .dispatch_role == "director" or .dispatch_role == "manager"
        or ((.dispatch_profile // "") | test("^(coordinator|manager|director)")) then "coordinator"
      elif (.parent_session_id // "") == "" then "noparent"
      elif (.dispatch_role // "worker") != "worker" or (.parent_session_id | type != "string" or (test($u) | not))
        then error("odd")
      elif (.dispatch_id | type == "string" and test($u)) then .dispatch_id
      else error("odd") end' ".niwa/sessions/$id.json" || unsure "niwa's record of this session can't be read"
  case $out in
  person) kept "niwa's dispatch didn't start this session, so a person may have" ;;
  noparent) kept "no session is recorded as having started this one, so a person may have" ;;
  coordinator) kept "a director or manager is never removed automatically" ;;
  esac
  launch=.niwa-launch/$out.json
  # shellcheck disable=SC2016
  word jq -rs --arg id "$id" '
    if length != 1 or .[0].schema != "niwa.launch/v1" or .[0].session_id != $id then error("odd") else .[0] end
    | (.session_name // "" | if test("^[A-Za-z0-9._+-]*$") then . else "" end) as $n
    | (if .attribution.kind == "person" then "person"
       elif .dispatch_role == "director" or .dispatch_role == "manager" then "coordinator"
       elif .attribution.kind != "agent" then "nobody"
       elif (.dispatch_role // "worker") != "worker" then "norole"
       else "worker" end) + " " + $n' "$launch" || unsure "niwa's record of how this session was started can't be read"
  sname=${out#* }
  case ${out%% *} in
  person) kept "a person started this session" ;;
  coordinator) kept "a director or manager is never removed automatically" ;;
  nobody) unsure "it isn't recorded who started this session" ;;
  norole) unsure "niwa recorded an unknown role for this session" ;;
  esac
  if [ -n "$keeps" ]; then
    [ -n "$sname" ] || unsure "this session's name isn't recorded, so the keep list can't be checked"
    for k in $keeps; do
      if [ "$k" = "$sname" ] || [ "$k" = "${inst##*/}" ]; then kept "this machine's keep list names it"; fi
    done
  fi
  # shellcheck disable=SC2016
  word jq -rs --arg id "$id" '[.[] | select(.parent_session_id == $id)] | length' .niwa/sessions/*.json ||
    unsure "niwa's session records can't be read"
  [ "$out" = 0 ] || kept "it started other sessions itself"
  # Their records go with them, but niwa's record of who started whom stays.
  run grep -lE -e '"parent_session": *\{[^}]*"id": *"'"$id"'"' -r .niwa-lineage
  case $? in
  0) kept "it started other sessions itself" ;;
  1) ;;
  *) unsure "niwa's record of which session started which can't be read" ;;
  esac

  # How it stopped.
  last_prompt "$id"
  case $ended in
  limit) kept "a usage limit stopped it, so its work may not be done" ;;
  clean) ;;
  error) unfinished "its last turn ended in an error" ;;
  cut) unfinished "its last turn didn't come to an end" ;;
  *) unsure "the end of the session's transcript can't be read" ;;
  esac

  ended_runs=
  undecided=
  [ "$mode" = over ] || store_matches "$id"
  if said_finished "$id"; then
    how="the session that started it says so"
  elif request_closed "$id"; then
    how="its koto request is closed"
  elif [ -n "$auto" ]; then
    [ -r "${0%/*}/automatic.sh" ] || unsure "automatic.sh isn't beside this script"
    # shellcheck source=/dev/null
    . "${0%/*}/automatic.sh"
    ended_by_itself
    how="its koto runs ended, and its pull request was merged"
    ended_runs=yes
  else
    unfinished "${undecided:-nobody has recorded its work as finished}"
  fi
  # niwa asks koto this too, before it removes anything, and a yes keeps the
  # session. Asked here, such a session isn't marked in the first place. koto
  # answers from this machine's files, whichever store it uses.
  ask_koto session needed "$inst"
  case $rc in
  0) ;;
  1) unfinished "one of its koto runs hasn't ended" ;;
  *) unsure "koto can't say whether a run in its instance has ended" ;;
  esac
  quiet "$id"
  [ "$mode" != over ] || return 0
  no_questions "$id"
  pull_requests
  [ -z "$ended_runs" ] || merged_since
  if [ "$how" = "its koto request is closed" ] && [ "$merged" = 0 ]; then
    unfinished "its koto request is closed, but no pull request of its branches was merged"
  fi
}

how=
for id in $ids; do check "$id"; done
[ -n "$how" ] || unsure "niwa named no session"
finish 0 "finished: $how"
