#!/bin/sh
# .niwa/answers/over.sh [over|late|last|full|automatic|store]: is a stopped
# session's work over, so that niwa may remove it?
#
#   over  (the default) niwa's [session.over] question, asked in every removal
#         pass, so before every `niwa dispatch`. Reads only what this machine
#         holds, because niwa hands this command no credentials.
#   late  asked by before-remove.sh once in a pass for each session this
#         command marked. Asks everything again, through koto's configured
#         store, and also the two things that need credentials: open questions
#         and pull requests.
#   last  asked by before-remove.sh right before niwa removes a session that
#         late called finished: what over asks, and open questions, once more
#         and from this machine's own copy, which takes a moment.
#   full  the same as late, also while removal is switched off, for
#         finished-list.sh. niwa never runs it.
#   automatic
#         the same as full, as if the switch file had the line `automatic`.
#   store asked by [session.before_remove] before every removal, by hand too, and
#         before koto is asked anything. Looks at no session: only whether the
#         switch file asks for koto's shared store and that store isn't set.
#         It says "the store is fine" and ends with 0, or keeps everything.
#
# Input: NIWA_REMOVE_PATH (the instance) and NIWA_SESSION_IDS, from the
# workspace root, and NIWA_VERSION, by which niwa says which one asks. over, late
# and last keep every session unless it's $oldest_niwa or later; the others,
# which niwa doesn't ask in a pass, don't look at it.
# The answer is the exit status; the last line on standard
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
# The switch is the file ~/.config/tsukumogami/remove-finished-sessions. Its
# first line is `on` or `off`; each further line is `koto <version>`, the oldest
# koto that may be used, without which nothing is removed, and which can't allow
# one before $oldest_koto; `automatic`, which
# also turns automatic.sh on; `store shared`, which says that koto keeps this
# machine's sessions in a shared store; or `keep <session name>`. Any other line
# makes the answer 2 for every session. No file means off too. While it's off,
# over, late and last answer 2 before they look at any session. Without the
# file, full and automatic do so as well, because it holds the keep list: a
# session on that list isn't opened in any mode, only niwa's own records of it
# are read.
# docs/finished-sessions.md describes all of this.
#
# Needs jq and koto, and for late and full git and gh. Runs under any POSIX
# sh, macOS's included.
# In braces, so that sh reads all of it first and a file cut off does nothing.
{
set -u
LC_ALL=C
export LC_ALL
PATH="$PATH:$HOME/.tsuku/tools/current:$HOME/.tsuku/bin"

# How long a finished session rests before it may go. Every such number is here
# and nowhere else.
# shellcheck disable=SC2034 # automatic.sh uses it
idle_hours=6     # since its last run, turn, message or merge, for automatic.sh
# shellcheck disable=SC2034 # automatic.sh uses it
request_hours=24 # the same, when its koto request was answered but never closed
quiet_minutes=10 # its own files have been unchanged for this long
# The first niwa release that passes its version. Named here and nowhere else.
oldest_niwa=0.72.0
# The first koto release with every fix that this needs. The switch file can ask
# for a later one. Named here and nowhere else.
oldest_koto=0.63.0

mode=${1:-over}
case $mode in
over | last | store) limit=3 ;;
late) limit=14 ;; # koto's shared store alone can take six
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
answering=
switched=
auto=
[ "$mode" != automatic ] || auto=yes
tmp=
child=
dog=

# finish STATUS REASON: the one way out. A no is remembered for the next pass;
# a yes never is.
finish() {
  trap '' TERM HUP INT
  [ -z "$dog" ] || kill "$dog" 2>/dev/null
  [ -z "$tmp" ] || rm -rf "$tmp"
  if [ -n "$answering" ] && [ "$1" != 0 ]; then
    { mkdir -p "$state/answers" && printf '%s\n' "$2" >"$state/answers/$unit"; } 2>/dev/null
  fi
  printf '%s\n' "$2"
  exit "$1"
}
unsure() { finish 2 "couldn't check: $1"; }
unfinished() { finish 2 "not finished: $1"; }
kept() { finish 2 "kept: $1"; }

# The time ran out, here or in niwa, or a person stopped it.
timed_out() {
  trap '' TERM HUP INT
  exec 2>/dev/null
  [ -z "$child" ] || kill -9 "$child" 2>/dev/null
  unsure "reading the records took longer than $limit seconds"
}
trap timed_out TERM HUP INT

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
# line FILE: its only line, in $out. Fails if there's none, more than one, or
# one without a line end, which may be half of it.
line() {
  out=
  more=
  { IFS= read -r out && ! IFS= read -r more; } 2>/dev/null <"$1" && [ -n "$out" ] && [ -z "$more" ]
}
# word COMMAND...: run, and exactly one non-empty line of output, in $out.
# $tmp/out stays as it was, so COMMAND can read it.
word() {
  out=
  to=word
  run "$@"
  rc=$?
  to=out
  [ "$rc" = 0 ] && line "$tmp/word"
}

# --- The switch ---

# plain_version TEXT: three numbers with dots between them, and no more.
plain_version() {
  case $1 in
  *[!0-9.]* | *.*.*.* | .* | *. | *..* | *[0-9][0-9][0-9][0-9][0-9][0-9]*) return 1 ;;
  *.*.*) ;;
  *) return 1 ;;
  esac
}
# older A B: A comes before B, both being plain versions.
older() {
  a=$1.
  b=$2.
  while [ -n "$b" ]; do
    [ "${a%%.*}" -le "${b%%.*}" ] || return 1
    [ "${a%%.*}" -ge "${b%%.*}" ] || return 0
    a=${a#*.}
    b=${b#*.}
  done
  return 1
}

# bad_switch WHAT: the file can't be used. Before a removal by hand this is what
# niwa shows, so it names the file.
# shellcheck disable=SC2088  # printed like this
bad_switch() { unsure "~/.config/tsukumogami/remove-finished-sessions can't be used: $1"; }

keeps=
koto_needs=
shared=
if [ -L "$switch" ] || [ -e "$switch" ]; then
  [ ! -L "$switch" ] && [ -f "$switch" ] && [ -r "$switch" ] ||
    bad_switch "it isn't a file this account can read"
  n=0
  line=
  while IFS= read -r line; do
    n=$((n + 1))
    if [ "$n" = 1 ]; then
      case $line in on | off) switched=$line ;; *) bad_switch "line 1 isn't on or off" ;; esac
      continue
    fi
    case $line in
    automatic)
      auto=yes
      continue
      ;;
    "store shared")
      shared=yes
      continue
      ;;
    "koto "*)
      [ -z "$koto_needs" ] || bad_switch "it names more than one koto version"
      koto_needs=${line#koto }
      plain_version "$koto_needs" || bad_switch "line $n isn't koto and three numbers"
      continue
      ;;
    esac
    name=${line#keep }
    case $line in "keep "?*) ;; *) name= ;; esac
    case $name in
    '' | *[!A-Za-z0-9._+-]*) bad_switch "line $n isn't one that belongs there" ;;
    esac
    keeps="$keeps $name"
  done <"$switch"
  [ -z "$line" ] || bad_switch "its last line has no line end, so it may be cut off"
  [ "$n" -gt 0 ] || bad_switch "it's empty"
elif [ -e "${switch%/*}" ] && [ ! -x "${switch%/*}" ]; then
  bad_switch "its folder can't be read"
fi
# KOTO_SESSION_BACKEND alone picks the store. Without it koto reads this
# machine's own copy, and can say that a run isn't needed although the shared
# store would have kept it. When any other setting of the store is missing, koto
# says so itself. With KOTO_HOME set, koto doesn't take the store from the
# environment. A file of koto's own that names the store isn't looked at. niwa
# gives the question over none of the store's settings, so it isn't checked there.
if [ -n "$shared" ] && [ "$mode" != over ]; then
  [ "${KOTO_SESSION_BACKEND-}" = cloud ] && [ -z "${KOTO_HOME-}" ] || unsure "koto's shared store isn't set here"
fi
[ "$mode" != store ] || finish 0 "the store is fine"
case $switched:$mode in
on:* | off:full | off:automatic) ;;
# It was on when the session was marked and has been switched off since.
*:late | *:last) finish 2 "not switched on here: removing finished sessions was switched off again" ;;
*:over) finish 2 "not switched on here: removing finished sessions is switched off" ;;
*) unsure "there's no file with this machine's keep list" ;;
esac

# niwa drops a NIWA_VERSION from its own surroundings, and it refuses a
# configuration that lists the name. So one that's missing means a niwa from
# before it passed its version. A build that isn't a release has no plain number.
case $mode in
over | late | last)
  asks=${NIWA_VERSION-}
  if ! plain_version "$asks" || older "$asks" "$oldest_niwa"; then
    case $asks in
    '') asks="this one doesn't say its version, so it's older" ;;
    *[[:cntrl:]]* | ?????????????????????????????????????????*) asks="this one's version can't be read" ;;
    *) asks="this one says it's $asks" ;;
    esac
    kept "nothing is removed unless niwa $oldest_niwa or later asks, and $asks"
  fi
  ;;
esac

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
  case $now in *[!0-9]*) unsure "the time can't be read" ;; ??????????) ;; *) unsure "the time can't be read" ;; esac
  case $since in '' | *[!0-9]* | ???????????*) since=0 ;; esac
  if [ "$now" -lt "$since" ] || [ $((now - since)) -ge "$pass_gap" ]; then
    [ "$missed" = missed ] || rm -rf "$state/answers"
    since=$now
    # What a run left behind that was killed before it could clean up.
    find "${tmp%/*}/" -maxdepth 1 -type d -name 'niwa-over.??????' -mmin +60 -exec rm -rf {} + 2>/dev/null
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

# In the modes over and last koto reads this machine's own copy, which needs no
# credentials. Otherwise it reads its configured store, and anything on its
# standard error fails the read: koto answers from the local copy with only a
# warning there when the shared store doesn't answer. finished-list.sh shows
# those words. With $FINISHED_LIST_LOCAL, the reads that would refresh koto's
# own files on this machine use its copy.
ask_koto() {
  here=
  case $mode in over | last) here=yes ;; esac
  case "${FINISHED_LIST_LOCAL-}:$1 $2" in "yes:session origin" | "yes:session list" | "yes:decisions list") here=yes ;; esac
  if [ -n "$here" ]; then
    run env KOTO_SESSION_BACKEND=local koto "$@"
    return
  fi
  run koto "$@" && [ ! -s "$tmp/err" ] && return
  pass_on "$tmp/err"
  return 1
}
# pass_on FILE: koto's own words, for finished-list.sh. Never with a sign-in.
pass_on() {
  [ -s "$1" ] && [ -n "${FINISHED_LIST_UNREAD-}" ] || return 0
  words=$(tr '[:cntrl:]' ' ' 2>/dev/null <"$1")
  for secret in "${GH_TOKEN-}" "${GITHUB_TOKEN-}" "${KOTO_SESSION_CLOUD_ACCESS_KEY-}" "${KOTO_SESSION_CLOUD_SECRET_KEY-}"; do
    [ -n "$secret" ] || continue
    case $words in *"$secret"*) words="(left out, because a sign-in is in it)" ;; esac
  done
  printf '%.300s\n' "$words" 2>/dev/null >>"$FINISHED_LIST_UNREAD.koto"
}

uuid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'

# store_matches ID: koto must resolve the store the session was recorded in.
# Without its settings it reads a local store and reports success.
store_matches() {
  ask_koto session dir "anchor-$1" || unsure "koto has no record of this session"
  line "$tmp/out" || unsure "koto has no record of this session"
  dir=$out
  head -n 1 "$dir/koto-anchor-$1.state.jsonl" >"$tmp/head" 2>/dev/null ||
    unsure "koto's record of this session can't be read"
  word jq -r '.origin.store.kind // empty' "$tmp/head" || unsure "koto doesn't say where this session is stored"
  recorded=$out
  records=$dir/ctx/koto/decisions
  [ "$mode" != last ] || return 0
  ask_koto config get session.backend || unsure "koto doesn't say which store it uses"
  line "$tmp/out" && [ "$out" = "$recorded" ] ||
    unsure "koto here isn't set up for the store this session is in"
}

# unread FILTER REASON: koto's answer in $tmp/out was refused. When it names
# something koto couldn't read, that's said, and otherwise REASON. FILTER picks
# those entries. finished-list.sh shows them, from $FINISHED_LIST_UNREAD.
unread() {
  to=unread
  run jq -rs "$1"' | ((if type == "object" then [.machine, .session, .part, .record, .id, .reason, .detail] | map(strings) | join(", ")
      elif type == "string" then . else "" end) as $words | if $words == "" then tojson else $words end)
    | gsub("[[:cntrl:]]+"; " ") | if length > 300 then .[:300] + "..." else . end' "$tmp/out" || true
  to=out
  [ -s "$tmp/unread" ] || unsure "$2"
  [ -z "${FINISHED_LIST_UNREAD-}" ] || cat "$tmp/unread" 2>/dev/null >>"$FINISHED_LIST_UNREAD"
  unsure "koto can't read all of its records, and one of them may say that the work goes on"
}

# --- When the session was last given something to do ---

# For jq: a UTC time as seconds.
jq_time='def t: if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$")
  then sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 else error("not a time") end; '

# For jq: a result names nothing that somebody still has to do. Only fields
# made for that are read, never the wording of another.
jq_owed='def nothing_owed: all(.waiting, .question, .next; IN(null, false, "", [], {})); '

# last_prompt ID: how the session's last turn ended, in $ended, when it did, in
# $active, and the time of the last thing it was told, in $told. The end of the
# transcript is enough: when the last prompt lies further back, $told is the
# last turn's own time, which is later and so only ever keeps more. A message
# from another session is marked isMeta, as a skill's text is, but like every
# prompt it's labelled with where it came from. A message that was still waiting
# when the session stopped is there only as an enqueue. How many were waiting is
# left in $waiting, from the whole transcript.
last_prompt() {
  found=
  for f in "$HOME"/.claude/projects "$HOME"/.claude/projects/*/; do
    [ -r "$f" ] && [ -x "$f" ] || unsure "one of the folders with transcripts can't be read"
  done
  for f in "$HOME"/.claude/projects/*/"$1.jsonl"; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    [ -f "$f" ] && [ ! -L "$f" ] || unsure "the session's transcript isn't a plain file"
    if [ -z "$found" ] || [ "$f" -nt "$found" ]; then found=$f; fi
  done
  [ -n "$found" ] || unsure "the session's transcript wasn't found"
  run tail -c 1048576 "$found" || unsure "the session's transcript can't be read"
  mv "$tmp/out" "$tmp/tail" || unsure "the session's transcript can't be read"
  word wc -c "$tmp/tail" || unsure "the session's transcript can't be read"
  # Only the first line may be half a one, where the end begins inside it.
  half=false
  [ $((${out%%/*})) -lt 1048576 ] || half=true
  # shellcheck disable=SC2016
  word jq -nRr --argjson half "$half" '
    def text: (.message.content | type) as $t
      | $t == "string" or ($t == "array" and (.message.content | any(.type? != "tool_result")));
    [inputs] | [to_entries[] | select(.value != "") | .key as $k | .value
      | if $k == 0 and $half then fromjson? else fromjson end | objects | select(.isSidechain != true)] as $all
    | [$all[] | select(.type == "user" or .type == "assistant")] as $turns
    | [$all[] | select((.type == "user" and text
          and (.isMeta != true or .turnOrigin != null or .promptSource != null or .origin.kind? != null))
        or (.type == "attachment" and .attachment.type? == "queued_command")
        or (.type == "queue-operation" and .operation == "enqueue"))] as $prompts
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
  # How many lines there are first: a search that failed can look like none.
  run grep -cF '"queue-operation"' "$found" || [ "$rc" = 1 ] || unsure "the session's transcript can't be read"
  line "$tmp/out" || unsure "the session's transcript can't be read"
  waiting=$out
  [ "$waiting" != 0 ] || return 0
  run grep -F '"queue-operation"' "$found" || unsure "the session's transcript can't be read"
  word jq -rs --argjson n "$waiting" 'if length != $n then error("odd") else . end | reduce (.[] | select(.type? == "queue-operation") | .operation) as $o (0;
      if $o == "enqueue" then . + 1 elif $o == "popAll" then 0
      elif $o == "dequeue" or $o == "remove" then ([. - 1, 0] | max) else error("odd") end)' "$tmp/out" ||
    unsure "the session's transcript can't be read"
  waiting=$out
}

# list_runs: the koto runs in the instance, as koto lists them, in
# $tmp/run-list. Only this machine's files are read.
list_runs() {
  run env KOTO_SESSION_BACKEND=local koto session list --execution-dir "$inst" ||
    unsure "koto can't list the runs of this session"
  mv "$tmp/out" "$tmp/run-list" || unsure "koto's list of this session's runs can't be read"
}

# none_imported: no koto run in the instance was brought here from another
# machine. Such a run keeps the session, whoever called it finished. One that
# was started over since says so only in the first line of its log.
none_imported() {
  list_runs
  # The names, and a dot after the last one: without it, some may be missing.
  run jq -rs '
    if length != 1 or (.[0].sessions | type) != "array" then error("odd") else .[0].sessions end
    | (.[] | .id
      | if type == "string" and test("^[A-Za-z0-9_-][A-Za-z0-9._-]*$") then . else error("odd") end), "."' "$tmp/run-list" ||
    unsure "koto's list of this session's runs can't be read"
  mv "$tmp/out" "$tmp/run-names" || unsure "koto's list of this session's runs can't be read"
  name=
  while IFS= read -r name && [ "$name" != . ]; do
    log=${KOTO_HOME:-$HOME/.koto}/sessions/$name/koto-$name.state.jsonl
    [ -f "$log" ] && [ ! -L "$log" ] || unsure "the log of this session's koto run $name can't be read"
    # grep ends with 1 when it counts none, and then it still prints the 0.
    run grep -cE '"type": ?"session_imported"|"kind": ?"imported"' "$log" || [ "$rc" = 1 ] ||
      unsure "the log of this session's koto run $name can't be read"
    line "$tmp/out" || unsure "the log of this session's koto run $name can't be read"
    [ "$out" = 0 ] ||
      kept "one of its koto runs was brought here from another machine, so it's kept"
  done <"$tmp/run-names"
  [ "$name" = . ] || unsure "koto's list of this session's runs can't be read"
}

# none_copied: no koto run on this machine says that it's a copy of one of this
# session's runs, or that it came from this instance. Only the copy says so, in a
# small file of its own, so that file is looked for in every run, whoever's it
# is. Only where the copy came from is read, the name and the folder, and that's
# never printed. What can't be read may name this session. Comes after
# none_imported, which leaves this session's runs in $tmp/run-list.
none_copied() {
  # The file in $tmp comes last: without it, some may be missing.
  end=$tmp/imported-from.end
  { true >"$end"; } 2>/dev/null || unsure "the temporary folder can't be written to"
  run find -L "${KOTO_HOME:-$HOME/.koto}/sessions" "$end" -maxdepth 4 \
    \( -path '*/ctx/koto/imported-from' -o -name imported-from.end \) -print || {
    IFS= read -r why 2>/dev/null <"$tmp/err" || why=
    unsure "koto's runs can't all be searched: $why"
  }
  set --
  file=
  while IFS= read -r file && [ "$file" != "$end" ]; do set -- "$@" "$file"; done <"$tmp/out"
  [ "$file" = "$end" ] || unsure "koto's runs can't all be searched for copies of this session's"
  [ $# -gt 0 ] || return 0
  copied_from $# "$@" || {
    for file; do copied_from 1 "$file" || unsure "can't read $file"; done
    unsure "it can't be read which koto runs are copies of others"
  }
  [ "$out" = no ] || kept "a koto run is a copy of one of its runs, so it's kept"
  # A copy that kept the name took the run's place, so koto's list no longer has
  # the run here. The folder it came from still says so.
  word real_path "$inst" || unsure "its instance can't be opened"
  real_inst=$out
  for file; do came_from_here "${file%/ctx/koto/imported-from}"; done
}
# copied_from N FILE...: whether one of these N files names a run of this
# session, as yes or no in $out. Fails if one of them can't be read.
copied_from() {
  n=$1
  shift
  # shellcheck disable=SC2016
  word jq -rs --argjson n "$n" --slurpfile list "$tmp/run-list" '
    if length != $n or any(.[]; type != "object" or (.from_session | type) != "string" or .from_session == "") then error("odd") else . end
    | if any(.[]; .from_session | IN($list[0].sessions[].id)) then "yes" else "no" end' "$@" &&
    case $out in yes | no) ;; *) return 1 ;; esac
}
# came_from_here RUN: keeps the session if the koto run in this folder was
# imported from the instance or a folder in it. Its log says from which, once
# for each import.
came_from_here() {
  log=$1/koto-${1##*/}.state.jsonl
  [ -f "$log" ] && [ ! -L "$log" ] || unsure "can't read $log"
  word grep -cE '"type": ?"session_imported"' "$log" || unsure "can't read $log"
  n=$out
  run grep -E '"type": ?"session_imported"' "$log" || unsure "can't read $log"
  mv "$tmp/out" "$tmp/imports" || unsure "can't read $log"
  # The folders, and a dot after the last one: without it, some may be missing.
  # shellcheck disable=SC2016
  run jq -rs --argjson n "$n" '
    if length != $n or any(.[]; .type != "session_imported" or (.payload.from_workspace | type) != "string") then error("odd") else . end
    | (.[].payload.from_workspace | if startswith("/") and (test("[[:cntrl:]]") | not) then . else error("odd") end), "."' "$tmp/imports" ||
    unsure "can't read $log"
  mv "$tmp/out" "$tmp/folders" || unsure "can't read $log"
  from=
  while IFS= read -r from && [ "$from" != . ]; do
    ! in_instance "$from" || kept "a koto run is a copy of one of its runs, so it's kept"
    # A folder that's gone can only be compared as it was written down.
    [ -d "$from" ] || continue
    word real_path "$from" || unsure "can't open the folder named in $log"
    ! in_instance "$out" || kept "a koto run is a copy of one of its runs, so it's kept"
  done <"$tmp/folders"
  [ "$from" = . ] || unsure "can't read $log"
}
# none_elsewhere ID: koto has no note that the session holds a run outside its
# instance. koto writes that note into a run, but newer versions leave it out for
# a run that was opened outside the folder the session started in, so such a run
# mostly isn't seen. What a run with the note is worth isn't looked into: it keeps
# the session. Comes after none_imported, which leaves the names of the runs in the
# instance in $tmp/run-names.
none_elsewhere() {
  for f in "${KOTO_HOME:-$HOME/.koto}"/sessions/*/ctx/koto/links/held-by/; do
    [ -d "$f" ] || continue
    [ -r "$f" ] && [ -x "$f" ] || unsure "it can't be read which session holds a koto run"
    [ -e "${f}anchor-$1" ] || [ -L "${f}anchor-$1" ] || continue
    name=${f%/ctx/koto/links/held-by/}
    name=${name##*/}
    case $name in anchor-*) continue ;; esac
    run grep -xF -e "$name" "$tmp/run-names" && line "$tmp/out" && [ "$out" = "$name" ] ||
      unsure "it holds the koto run $name outside its instance, and that isn't looked into"
  done
}
# in_instance FOLDER: it's the instance or below it, by whole names.
in_instance() { case $1/ in "$inst"/* | "$real_inst"/*) ;; *) return 1 ;; esac; }

# after TIME WHAT WAY: WHAT happened at TIME, a UTC time, and that's later than
# all that the session did: the last prompt or message, the end of its last turn,
# and the last change of Claude Code's record of it. The times are cut to whole
# seconds, and one may have been rounded up, so equal seconds keep the session,
# and so does the next one. WAY is what somebody can do about it.
after() {
  # shellcheck disable=SC2016
  word jq -nr --arg a "$1" --arg b "$told" --arg c "$active" --arg d "$rec_time" "$jq_time"'
    ($a | t) as $at | if $at > now then error("odd") elif $at > ([$b, $c, $d | t] | max) + 1 then "yes" else "no" end' ||
    unsure "a recorded time can't be read"
  [ "$out" = yes ] || unfinished "something happened after $2: read everything since your last answer, stop it, then $3"
}

# job_files ID: its job folder, in $job, can be opened, and the files that record
# what the session did are there. A file that's missing keeps the session: a
# stopped session normally has all three.
job_files() {
  job=$HOME/.claude/jobs/$(printf '%.8s' "$1")
  # A folder that can't be opened isn't one that's missing.
  for f in "$HOME/.claude" "$HOME/.claude/jobs" "$job"; do
    [ ! -e "$f" ] || [ -x "$f" ] || unsure "its job folder can't be read"
  done
  for f in "$job/state.json" "$job/timeline.jsonl" ".niwa/sessions/$1.json"; do
    [ -f "$f" ] && [ ! -L "$f" ] || unsure "its ${f##*/} is missing, so this never removes it; clean it up by hand"
  done
}

# nothing_open ID: Claude Code's record of the session shows nothing that waits for
# a person. A session with something open stays, whatever was said about it. Leaves
# in $rec_state "done" or "other", and in $rec_time when the record last changed.
# That's updatedAt, not the file's own time: the file is written again at times
# without a change.
nothing_open() {
  job_files "$1"
  # shellcheck disable=SC2016
  word jq -rs "$jq_time"'
    def text: if type == "string" and . != "" then . else error("odd") end;
    if length != 1 then error("odd") else .[0] end
    | (.state | text) as $state | (.tempo | text) as $tempo
    | if (.updatedAt | t) > now then error("odd") else . end
    | if $state == "blocked" or $tempo == "blocked" or any(.needs, .needsAsk, .block; IN(null, false, "", [], {}) | not) then "open"
      elif $state == "done" then "done \(.updatedAt)" else "other \(.updatedAt)" end' "$job/state.json" ||
    unsure "its job folder can't be read: state.json isn't as expected"
  [ "$out" != open ] || unfinished "its last turn ended with something open for a person; answer it, or clean the session up by hand"
  rec_state=${out%% *}
  rec_time=${out#* }
  # A stop can clear the question from state.json. The timeline still has it: a
  # stop writes no entry there. It's open when it's the last entry, and also when
  # no turn has ended since: waking the session writes entries before its next turn
  # begins. A turn's end counts as later under the same rule as in after.
  # shellcheck disable=SC2016
  word jq -Rnr --arg a "$active" "$jq_time"'
    [inputs | fromjson | if type == "object" and (.state | type) == "string" and .state != "" then . else error("odd") end]
    | if length == 0 then error("odd")
      elif .[-1].state == "blocked" then "blocked"
      elif any([.[] | select(.state == "blocked") | .at | t][]; . + 1 >= ($a | t)) then "blocked"
      else "other" end' "$job/timeline.jsonl" ||
    unsure "its job folder can't be read: timeline.jsonl isn't as expected"
  [ "$out" != blocked ] ||
    unfinished "it stood at a question when it was stopped: wake it, answer, let the turn end, then stop it and record finished"
}

# ended_well: for the line automatic only, where nobody's word says that nothing is
# open. Claude Code's record has to show it, and all three of these hold:
#   - both of its files say that the last turn ended as done;
#   - state.json changed after the end of that turn, so it isn't about an earlier one;
#   - nothing was open since the last prompt. When that prompt lies too far back in
#     the transcript, $told is the turn's own end, and this can't be told.
ended_well() {
  # shellcheck disable=SC2016
  word jq -rs --arg s "$rec_state" --arg r "$rec_time" --arg a "$active" --arg p "$told" "$jq_time"'
    if length == 0 or any(.[]; type != "object" or (.state | type) != "string") then error("odd") else . end
    | (.[-1].state == "done" and $s == "done") as $done
    | (($r | t) > ($a | t)) as $new
    | ($p != $a and all(.[] | select(.state == "blocked") | .at | t; . < ($p | t))) as $clear
    | if $done and $new and $clear then "yes" else "no" end' "$job/timeline.jsonl" ||
    unsure "its job folder can't be read: timeline.jsonl isn't as expected"
  [ "$out" = yes ] ||
    unfinished "nobody called it finished, and Claude Code's record doesn't show that its last turn ended with nothing open"
}

# --- Is the work recorded as finished? ---

# said_finished ID: the session that dispatched it recorded, in its own koto
# anchor, that it's finished (finished.sh), and hasn't taken that back. It can
# record there too that it wants to keep the session, and then nothing else
# counts until it takes that back or says later that the work is finished.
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
  ask_koto decisions list "$dispatcher" --format v1 --kind judgment ||
    unsure "koto can't read what the session that started this one recorded"
  # koto lists a damaged record as "unreadable", whatever was asked for. It may
  # be the one that takes the word back, and then the word still counts there.
  # shellcheck disable=SC2016
  word jq -rs --arg d "$dispatcher" --arg w "$1" "$jq_time"'
    if length != 1 or .[0].session != $d or (.[0].decisions | type) != "array" then error("odd") else . end
    | [.[0].decisions[]
       | if (.status | type) != "string" or .status == "unreadable" or (.decision | type) != "object" then error("odd") else . end
       | select(.status == "in-effect")
       | .decision | select(.kind == "judgment" and .outcome == "settled")
       | .subject.what as $s | select($s == "finished:" + $w or $s == "keep:" + $w)
       | {keep: ($s == "keep:" + $w), time, t: (.time | t)}]
    | (map(select(.keep)) | max_by(.t)) as $k | (map(select(.keep | not)) | max_by(.t)) as $f
    | if $k != null and ($f == null or $k.t >= $f.t) then "keep \($k.time[:16])" else $f.time // "none" end' "$tmp/out" ||
    unread '.[0] | .decisions? | arrays | .[] | select(.status? == "unreadable" or (.decision? | type) != "object")' \
      "koto can't read what the session that started this one recorded"
  case $out in
  none) return 1 ;;
  "keep "*) asked_to_keep "${out#keep }" ;;
  esac
  after "$out" "it was called finished" "record finished again"
}

# asked_to_keep TIME: names who asked for it. When that session is gone, only a
# person can end it.
asked_to_keep() {
  by=.niwa/sessions/${dispatcher#anchor-}.json
  if [ -e "$by" ]; then
    word jq -r '(.session_name // .instance_name // "") | if test("^[A-Za-z0-9._+-]{1,80}$") then . else error("odd") end' "$by" ||
      out="the session that started it"
    kept "$out put it on its keep list at $1 UTC"
  fi
  kept "the session that started it put it on its keep list at $1 UTC and is gone since, so a person has to clean it up"
}

# request_closed ID: every koto request the session worked on is closed as
# resolved, and the session's parts in it ended with finished work. koto keeps
# requests on this machine only.
#
# koto calls a part a success when its run was cancelled, paused or stopped
# early too, so the end states that count are listed here. A request that was
# closed as blocked, or given up after the work was done, doesn't count either,
# and neither does one that only the session itself vouches for: see own_request.
# It leaves the reason in $undecided, because automatic.sh may still find the
# work merged. The same goes, only with the line automatic, for a request that
# is still open although the session answered every part of its own with
# finished work and named nothing as still owed. When it did is left in
# $answered. Any other end keeps the session.
request_closed() {
  requests=${KOTO_HOME:-$HOME/.koto}/requests
  [ -r "${requests%/*}" ] && [ -x "${requests%/*}" ] || unsure "koto's folder can't be read"
  [ -e "$requests" ] || [ -L "$requests" ] || return 1
  # It says for each file how many lines name the session. A list that lacks a
  # file could hide an open request.
  run grep -rcF --include=request.jsonl -- "$1" "$requests"
  found=$?
  # macOS's grep can end with 0 although it couldn't read one of the files.
  [ ! -s "$tmp/err" ] || unsure "koto's requests can't be searched"
  case $found in 0 | 1) ;; *) unsure "koto's requests can't be searched" ;; esac
  mv "$tmp/out" "$tmp/counts" || unsure "koto's requests can't be searched"
  id=$1
  set -- "$requests"/*/request.jsonl
  [ -e "$1" ] || [ -L "$1" ] || shift
  # First how many name it, then which.
  # shellcheck disable=SC2016
  run jq -Rrs --argjson n "$#" 'if . == "" then [] elif endswith("\n") then .[:-1] | split("\n") else error("odd") end
    | if length != $n or any(.[]; test("/request\\.jsonl:[0-9]+$") | not) then error("odd") else . end
    | [.[] | select(endswith(":0") | not) | sub(":[0-9]+$"; "")] | length, .[]' "$tmp/counts" ||
    unsure "koto's requests can't be searched"
  mv "$tmp/out" "$tmp/files" || unsure "koto's requests can't be searched"
  set -- "$id"
  hits=
  read -r hits <"$tmp/files"
  [ -n "$hits" ] || unsure "koto's requests can't be searched"
  [ "$hits" != 0 ] || return 1
  list_runs
  closed=
  undecided=
  file=
  looked=-1
  while IFS= read -r file; do
    looked=$((looked + 1))
    [ "$looked" != 0 ] || continue
    [ -f "$file" ] || unsure "koto's requests can't be searched"
    req=${file%/request.jsonl}
    req=${req##*/}
    run koto request get "$req" || unsure "koto can't read one of this session's requests"
    # shellcheck disable=SC2016
    word jq -rs --arg id "$1" "$jq_owed"'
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
        elif $s == "open" then
          if all($ends[]; . == "good") and all($mine[].result.payload // {}; type == "object" and nothing_owed)
          then "answered \([$mine[].name] | tojson)" else "open" end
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
    "answered "*)
      [ -n "$auto" ] || unfinished "its koto request is still open"
      # shellcheck disable=SC2016
      word jq -rs --argjson mine "${out#answered }" --arg before "$answered" "$jq_time"'
        [.[] | select(.type? == "request.leg_result" and (.payload.leg_name as $l | $mine | index([$l]) != null))
          | {l: .payload.leg_name, at: .timestamp, t: (.timestamp | t)}]
        | if (map(.l) | unique | length) != ($mine | length) then error("odd") else . end
        | . + ($before | if . == "" then [] else [{at: ., t: t}] end) | max_by(.t).at' "$file" ||
        unsure "koto doesn't say when this session answered its request"
      answered=$out
      undecided="its koto request is still open"
      continue
      ;;
    esac
    ! own_request "$file" || continue
    word jq -rs '[.[] | select(.type? == "request.closed") | .timestamp] | last // error("none")' "$file" ||
      unsure "koto doesn't say when this session's request was closed"
    after "$out" "its koto request was closed" "record finished"
    closed=yes
  done <"$tmp/files"
  [ "$looked" = "$hits" ] || unsure "koto's requests can't be searched"
  [ -n "$closed" ] && [ -z "$undecided" ]
}

# own_request FILE: nobody but the session itself vouches for this closed
# request, whose answer from koto is in $tmp/out: it opened the request, or
# closed it, or nobody can say whose run opened it. Leaves the reason in
# $undecided. koto records who closed one only if they gave their name.
own_request() {
  # shellcheck disable=SC2016
  word jq -rs --arg ids "$ids" --slurpfile list "$tmp/run-list" '
    (($list[0].sessions | map(.id)) + ([$ids | splits("[[:space:]]+") | ., "anchor-" + .])) as $own
    | .[0] as $r | [.[1:][] | select(.type? == "request.closed") | .payload.issued_by? // empty] as $closers
    | if any($r.requested_by, $r.coordinator_of_record; type != "string" or . == "") then error("odd")
      elif any($r.requested_by, $r.coordinator_of_record; IN($own[])) then "opened"
      elif any($closers[]; IN($own[])) then "closed"
      elif $r.requested_by | test("^[A-Za-z0-9_-][A-Za-z0-9._-]*$") then "by " + $r.requested_by
      else "unknown" end' "$tmp/out" "$1" || unsure "koto can't read one of this session's requests"
  opener=${out#by }
  case $out in
  "by "*)
    opener=${KOTO_HOME:-$HOME/.koto}/sessions/$opener
    out=other
    [ -f "$opener/koto-${opener##*/}.state.jsonl" ] || out=unknown
    # koto notes in a run which session holds it, wherever the run is.
    for own in $ids; do
      [ ! -e "$opener/ctx/koto/links/held-by/anchor-$own" ] || out=opened
    done
    ;;
  esac
  case $out in
  other) return 1 ;;
  opened | closed) undecided="it $out its koto request itself, and nobody else called it finished" ;;
  unknown) undecided="it can't be told who opened its koto request, and nobody else called it finished" ;;
  *) unsure "koto can't read one of this session's requests" ;;
  esac
}

# quiet ID: the files that record what the session did have been unchanged for
# $quiet_minutes minutes, so that a scheduled copy of these files can finish. A
# removal deletes them. A time that lies ahead keeps the session.
quiet() {
  job_files "$1"
  for f in "$job/state.json" "$job/timeline.jsonl" ".niwa/sessions/$1.json"; do
    # Linux's stat, then macOS's. Each refuses the other's options.
    word stat -c %Y "$f" || word stat -f %m "$f" || unsure "when its files last changed can't be read"
    case $out in '' | *[!0-9]* | ???????????*) unsure "when its files last changed can't be read" ;; esac
    [ $(($(date +%s) - out)) -ge $((quiet_minutes * 60)) ] ||
      unfinished "its files changed in the last $quiet_minutes minutes; it stays so that a scheduled copy of them can finish"
  done
  # After a resume the job goes on as another session, whose work nothing here
  # has looked at.
  word jq -rs --arg id "$1" 'if length != 1 then error("odd") else .[0] end
    | if .sessionId == $id and (.resumeSessionId // "" | IN("", $id)) then "same" else "other" end' "$job/state.json" ||
    unsure "its job folder can't be read"
  [ "$out" = same ] || unsure "its job folder is another session's, or it went on under another id"
}

# nothing_mounted: nothing is mounted at or below the instance or the job
# folder. niwa tells another file system by its device number, which a folder of
# the same file system that's mounted there shares, so it would delete what's in
# it, although that lives elsewhere. macOS has no such list and no such mounts.
nothing_mounted() {
  word uname -s || unsure "it can't be told which system this is"
  [ "$out" != Darwin ] || return 0
  word real_path "$inst" || unsure "its instance can't be opened"
  real_inst=$out
  word real_path "$job" || unsure "its job folder can't be opened"
  # The fifth field is where something is mounted. The kernel writes a space, a
  # tab, a line end and a backslash in it as three octal digits.
  # shellcheck disable=SC2016
  word jq -Rrs --arg a "$real_inst" --arg b "$out" '
    # The path inside FOLDER, or the whole one if nothing is left of it.
    def rest($folder): .[($folder | length) + 1:] as $rest | if $rest == "" then . else $rest end;
    if endswith("\n") then .[:-1] | split("\n") else error("odd") end
    | map(split(" ")[4] // "" | if startswith("/") then . else error("odd") end
        | gsub("\\\\(?<o>[0-7]{3})"; [.o | explode | map(. - 48) | .[0] * 64 + .[1] * 8 + .[2]] | implode))
    | map(if . == $a then "unmount its instance, which is a mounted folder"
        elif . == $b then "unmount its job folder, which is a mounted folder"
        elif startswith($a + "/") then "unmount what is mounted in its instance at \(rest($a))"
        elif startswith($b + "/") then "unmount what is mounted in its job folder at \(rest($b))"
        else empty end)
    | .[0] // "none" | gsub("[[:cntrl:]]"; "?") | .[:170]' /proc/self/mountinfo ||
    unsure "the list of what's mounted on this machine can't be read"
  [ "$out" = none ] || kept "$out"
}
# real_path FOLDER: where it really is, with no link in it.
real_path() { cd -P "$1" >/dev/null && pwd -P; }

# --- Open questions and pull requests: not in over mode ---

no_questions() {
  # The session's own questions are among these files. This sees one that koto
  # can't read, but not a question another session asked. koto reads no link and
  # nothing larger than 16 KiB.
  set -- "$1" "$records"/[0-9]*
  if [ -e "$records" ]; then
    [ -r "$records" ] && [ -x "$records" ] || unsure "its question records can't be fully read"
    if [ -e "$2" ]; then
      asker=$1
      shift
      for f in "$@"; do
        [ -f "$f" ] && [ ! -L "$f" ] && word wc -c "$f" && [ $((${out%%/*})) -le 16384 ] ||
          unsure "its question records can't be fully read"
      done
      # shellcheck disable=SC2016
      word jq -rn --argjson n "$#" '[inputs | if type != "object" or (.kind | type) != "string" then error("odd") else 1 end]
        | if length != $n then error("odd") else "whole" end' "$@" || unsure "its question records can't be fully read"
      set -- "$asker"
    fi
  fi
  # Anything koto couldn't read keeps the session, whichever session it's
  # filed under: it may hold a question for this one. So does a field of the
  # answer that this doesn't know, unless it's empty. finished-list.sh names it,
  # from $FINISHED_LIST_UNREAD.fields, because it stops every removal.
  ask_koto decisions open --at "anchor-$1" --deadline-secs "$((limit / 2 + 1))" || unsure "koto can't list the open questions"
  # shellcheck disable=SC2016
  word jq -rs --arg a "anchor-$1" '
    if length != 1 or .[0].v != 1 or .[0].at != $a or (.[0].questions | type) != "array"
      or any(.[0] | del(.v, .at, .questions) | .[]; IN(null, false, 0, "", [], {}) | not)
      then error("odd") else .[0].questions | length end' "$tmp/out" || {
    if word jq -rs '.[0] | objects | del(.v, .at, .questions, .unread) | to_entries
      | map(select(.value | IN(null, false, 0, "", [], {}) | not) | .key | tojson) | select(length > 0) | join(", ") | .[:200]' "$tmp/out"; then
      [ -z "${FINISHED_LIST_UNREAD-}" ] || printf '%s\n' "$out" 2>/dev/null >>"$FINISHED_LIST_UNREAD.fields"
      unsure "koto's list of open questions has a field that these scripts don't know: $out"
    fi
    unread '.[0] | objects | .unread | if type == "array" then .[] else values end' "koto can't list the open questions"
  }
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

# default_branch GITDIR: the clone's default branch in $default. When it isn't
# known, a merge of that branch could be taken for the session's own.
default_branch() {
  read_git "$1" symbolic-ref -q refs/remotes/origin/HEAD && line "$tmp/out" ||
    unsure "the default branch of one of its repositories isn't known"
  default=${out#refs/remotes/origin/}
}

# one_origin GITDIR: the clone comes from one place and sends its branches there.
# A pull request opened anywhere else isn't looked up, so any other remote, a
# second address and a branch that follows an address of its own keep the
# session. Read twice, because a list cut off at the end of a line looks whole.
one_origin() {
  set -- "$1" '^(remote\..*\.(url|pushurl)|remote\.pushdefault|branch\..*\.(remote|pushremote))$'
  run git config --file "$1/config" --get-regexp "$2" || unsure "one of its repositories doesn't say where it comes from"
  mv "$tmp/out" "$tmp/remotes" || unsure "one of its repositories doesn't say where it comes from"
  run git config --file "$1/config" --get-regexp "$2" && [ "$(cat "$tmp/remotes")" = "$(cat "$tmp/out")" ] ||
    unsure "one of its repositories doesn't say where it comes from"
  word jq -Rrs 'if endswith("\n") then .[:-1] | split("\n") else error("odd") end
    | map(select(test("^(remote\\.pushdefault|branch\\.[^ ]*\\.(remote|pushremote)) (origin|\\.)$") | not))
    | if length == 1 and (.[0] | startswith("remote.origin.url ")) then "one" else "more" end' "$tmp/remotes" ||
    unsure "one of its repositories doesn't say where it comes from"
  [ "$out" = one ] || unsure "one of its repositories has another remote than origin, or more than one address, and those aren't looked into"
}

# none_deeper: every repository in the instance is one that pull_requests looks
# into, or a worktree of one of them, which has its branches there. Any other
# one, a submodule too, keeps the session.
none_deeper() {
  # The file in $tmp comes last: without it, some may be missing.
  end=$tmp/git.end
  { true >"$end"; } 2>/dev/null || unsure "the temporary folder can't be written to"
  run find -H "$inst" "$end" \( -name .git -prune -o -name git.end \) -print ||
    unsure "its instance can't all be searched for repositories"
  mv "$tmp/out" "$tmp/gits" || unsure "its instance can't all be searched for repositories"
  word real_path "$inst" || unsure "its instance can't be opened"
  real_inst=$out
  g=
  while IFS= read -r g && [ "$g" != "$end" ]; do
    known=${g#"$inst"/}
    case $known in .git | */.git) known=${known%.git} ;; *) known=a/b/c/ ;; esac
    # Anywhere else pull_requests looks into it.
    case $known in */*/*/* | .*/*/* | ..* | */..*) ;; *) continue ;; esac
    if [ -f "$g" ] && [ ! -L "$g" ] && line "$g"; then
      case $out in "gitdir: /"*) of=${out#gitdir: } ;; *) of= ;; esac
      # The folder of the clone that it's a worktree of.
      clone=${of%/.git/worktrees/*}
      if [ -n "$of" ] && [ "$clone" != "$of" ] && in_instance "$clone"; then
        clone=${clone#"$inst"}
        clone=${clone#"$real_inst"}
        case $clone in */*/*/* | /.*/* | */..* | */. | */./*) ;; *) continue ;; esac
      fi
    fi
    # niwa keeps 200 characters of a reason, so only the path in the instance.
    g=${g%/.git}
    known=${g#"$inst"/}
    unsure "a repository in its instance lies deeper than this looks, or is a part of another: ${known:-$g}"
  done <"$tmp/gits"
  [ "$g" = "$end" ] || unsure "its instance can't all be searched for repositories"
}

# branches GITDIR: its branches and what each one follows, in $tmp/out.
branches() {
  read_git "$1" for-each-ref --format='%(refname:lstrip=2)%09%(upstream:remoteref)' refs/heads ||
    unsure "the branches of one of its repositories can't be read"
  # git leaves out a branch it can't read, says so, and ends well.
  [ ! -s "$tmp/err" ] || unsure "the branches of one of its repositories can't be read"
}

# ask_github QUERY: only with the workspace's token. Without GH_TOKEN gh would
# use GITHUB_TOKEN or its own sign-in, and with GH_HOST set it would ask another
# host with that host's sign-in, so gh isn't started without the token and the
# host is named.
ask_github() {
  [ -n "${GH_TOKEN-}" ] || unsure "the workspace's token (GH_TOKEN) is missing, so GitHub isn't asked about its pull requests"
  run gh api graphql --hostname github.com -f "query=$1" || unsure "GitHub can't be asked about its pull requests"
}

# pull_requests: looks up the pull requests of every branch in the instance's
# clones except each clone's default branch. Stops unless none is open. The
# number of branches with a merged one is left in $merged; one that came from
# somebody's fork isn't this session's and doesn't count there. A step that
# fails must never look like a clone without branches.
pull_requests() {
  for tool in git gh; do
    command -v "$tool" >/dev/null 2>&1 || unsure "$tool isn't installed, or niwa can't find it"
  done
  true >"$tmp/pairs" || unsure "the temporary folder can't be written to"
  none_deeper
  clones=0
  pairs=0
  # A folder that can't be looked into would hide its clones. The names with a
  # dot are for repositories like .github.
  for g in "$inst" "$inst"/*/ "$inst"/.[!.]*/ "$inst"/*/*/ "$inst"/*/.[!.]*/; do
    [ -e "$g" ] || [ -L "${g%/}" ] || continue
    [ -r "$g" ] && [ -x "$g" ] || unsure "one of the folders in its instance can't be read"
  done
  for g in "$inst"/.git "$inst"/*/.git "$inst"/.[!.]*/.git "$inst"/*/*/.git "$inst"/*/.[!.]*/.git; do
    [ -e "$g" ] || [ -L "$g" ] || continue
    [ -d "$g" ] && [ ! -L "$g" ] || unsure "one of its repositories isn't a clone of its own"
    clones=$((clones + 1))
    one_origin "$g"
    # Twice, because a list cut off at the end of a line looks whole.
    branches "$g"
    mv "$tmp/out" "$tmp/refs" || unsure "the branches of one of its repositories can't be read"
    branches "$g"
    [ "$(cat "$tmp/refs")" = "$(cat "$tmp/out")" ] || unsure "the branches of one of its repositories can't be read"
    default_branch "$g"
    # First how many there are, then their names. No branch at all is odd.
    # shellcheck disable=SC2016
    run jq -Rrs --arg d "$default" 'if endswith("\n") then .[:-1] | split("\n") else error("odd") end
      | [.[] | split("\t") | if length == 2 then .[] else error("odd") end | ltrimstr("refs/heads/") | select(. != "" and . != $d)]
      | unique | if any(.[]; test("\ufffd")) then error("odd") else length, .[] end' "$tmp/refs" ||
      unsure "the branches of one of its repositories can't be read"
    mv "$tmp/out" "$tmp/names" || unsure "the branches of one of its repositories can't be read"
    n=
    read -r n <"$tmp/names"
    [ -n "$n" ] || unsure "the branches of one of its repositories can't be read"
    [ "$n" != 0 ] || continue
    word git config --file "$g/config" --get remote.origin.url ||
      unsure "one of its repositories doesn't say where it comes from"
    slug_of "$out"
    # shellcheck disable=SC2016
    run jq -Rrs --arg s "$slug" --argjson n "$n" 'if endswith("\n") then .[:-1] | split("\n") else error("odd") end
      | if length != $n + 1 then error("odd") else .[1:][] | $s + "\t" + . end' \
      "$tmp/names" || unsure "its branches can't be looked up"
    cat "$tmp/out" >>"$tmp/pairs" || unsure "the temporary folder can't be written to"
    pairs=$((pairs + n))
  done
  [ "$clones" -gt 0 ] || unsure "no repository was found in its instance"
  merged=0
  [ "$pairs" != 0 ] || return 0
  # shellcheck disable=SC2016
  word jq -Rrs --argjson n "$pairs" 'if endswith("\n") then .[:-1] | split("\n") else error("odd") end
    | if length != $n then error("odd") else unique | length end' "$tmp/pairs" ||
    unsure "its branches can't be looked up"
  count=$out
  [ "$count" -le 80 ] || unsure "it has more branches than can be looked up at once"
  word jq -nRr '[inputs | split("\t")] | unique | to_entries
    | "query{" + (map((.value[0] | split("/")) as $r
        | "b\(.key):repository(owner:\($r[0] | @json),name:\($r[1] | @json)){"
        + "open:pullRequests(headRefName:\(.value[1] | @json),states:OPEN,first:1){nodes{number}}"
        + "merged:pullRequests(headRefName:\(.value[1] | @json),states:MERGED,first:20){nodes{isCrossRepository}}}") | join(" ")) + "}"' \
    "$tmp/pairs" || unsure "its branches can't be looked up"
  ask_github "$out"
  # shellcheck disable=SC2016
  word jq -rs --argjson n "$count" '
    if length != 1 or .[0].errors != null or (.[0].data | type) != "object" or (.[0].data | length) != $n
    then error("odd") else [.[0].data[]] end
    | if all(.[]; (.open.nodes | type) == "array" and all(.open.nodes[]; .number | type == "number") and (.merged.nodes | type) == "array"
        and all(.merged.nodes[]; .isCrossRepository | type == "boolean"))
      then . else error("odd") end
    | ([.[].open.nodes[].number] | first) as $o
    | if $o != null then "open \($o)" else "merged \([.[] | select(any(.merged.nodes[]; .isCrossRepository | not))] | length)" end' "$tmp/out" ||
    unsure "GitHub's answer about its pull requests can't be read"
  case $out in
  "open "*) unfinished "pull request #${out#open } is still open" ;;
  esac
  merged=${out#merged }
}

# koto_is_new: nothing is removed by a koto that says nothing about a question
# it can't read, neither in its list of open questions (koto#1231) nor when it's
# asked whether it needs the path (koto#1233). A line in the switch file has to
# name the oldest koto; $oldest_koto counts when that's later. Asked last, so
# that finished-list.sh can tell which sessions only wait for this.
koto_is_new() {
  [ -n "$koto_needs" ] ||
    kept "finished, but nothing is removed until the switch file names the koto version this needs; docs/finished-sessions.md says which fixes it has to hold"
  ! older "$koto_needs" "$oldest_koto" || koto_needs=$oldest_koto
  run koto version && line "$tmp/out" || unsure "koto's version can't be read"
  case $out in "koto "*" ("*")") ;; *) unsure "koto's version can't be read" ;; esac
  has=${out#koto }
  has=${has%% (*}
  old=${has%%-*}
  plain_version "$old" || unsure "koto's version can't be read"
  ! older "$old" "$koto_needs" || too_old
  # Something behind the numbers, such as -rc.1, comes before the release.
  if [ "$has" != "$old" ] && ! older "$koto_needs" "$old"; then too_old; fi
}
too_old() {
  kept "finished, but removing it needs koto $koto_needs or later, and this machine has $has"
}

# started_none ID: no session that it started exists any more. niwa's session
# record goes with a session, but its record of who started whom stays. A
# session counts as gone only when it's known to have run here, by its
# transcript, and its record, instance and job folder are all gone.
started_none() {
  child_of=$1
  set -- .niwa/sessions/*.json
  # shellcheck disable=SC2016
  word jq -rs --arg id "$child_of" --argjson n "$#" 'if length != $n or any(.[]; type != "object") then error("odd") else . end
    | [.[] | select(.parent_session_id == $id)] | length' "$@" ||
    unsure "niwa's session records can't be read"
  [ "$out" = 0 ] || kept "it started other sessions itself, and one of them is still here"
  set -- .niwa-lineage/*.json
  # First how many, then each one's id and instance.
  # shellcheck disable=SC2016
  run jq -rn --arg id "$child_of" --arg u "$uuid" --argjson n "$#" '[inputs | if type != "object" then error("odd") else . end]
    | if length != $n then error("odd") else map(select(.parent_session.id? == $id)) end
    | length, (.[] | if (.session_id | type == "string" and test($u)) and (.instance | type == "string" and test("^[A-Za-z0-9_+-][A-Za-z0-9._+-]*$"))
        then .session_id, .instance else "", "" end)' "$@" ||
    unsure "niwa's record of which session started which can't be read"
  mv "$tmp/out" "$tmp/started" || unsure "niwa's record of which session started which can't be read"
  count=
  read -r count <"$tmp/started"
  case $count in '' | *[!0-9]*) unsure "niwa's record of which session started which can't be read" ;; esac
  looked=-1
  while IFS= read -r c; do
    looked=$((looked + 1))
    [ "$looked" != 0 ] || continue
    unit_of=
    IFS= read -r unit_of
    [ -n "$c" ] && [ -n "$unit_of" ] || unsure "it isn't known what became of a session that it started"
    ran=
    for f in "$HOME"/.claude/projects/*/"$c.jsonl"; do [ ! -f "$f" ] || ran=yes; done
    for f in ".niwa/sessions/$c.json" "$unit_of" "$HOME/.claude/jobs/$(printf '%.8s' "$c")"; do
      if [ -e "$f" ] || [ -L "$f" ]; then ran=; fi
    done
    [ -n "$ran" ] || unsure "it isn't known what became of a session that it started"
  done <"$tmp/started"
  [ "$looked" = "$count" ] || unsure "niwa's record of which session started which can't be read"
}

# named: for a session whose koto request was never closed. The first late check
# that finds everything met only names it; one in a later pass lets it go, if
# nothing happened to the session since. What was seen, in $seen, is kept in a
# small file. Only the late check writes it.
named() {
  file=${state%/*}/named/${inst##*/}
  when=
  what=
  if [ -f "$file" ] && [ ! -L "$file" ]; then { IFS= read -r when && IFS= read -r what; } 2>/dev/null <"$file"; fi
  now=$(date +%s)
  case $now in *[!0-9]*) unsure "the time can't be read" ;; ??????????) ;; *) unsure "the time can't be read" ;; esac
  case $when in '' | *[!0-9]* | ???????????*) when=$now what= ;; esac
  [ "$when" -le "$now" ] || what=
  if [ "$what" = "$seen" ] && [ $((now - when)) -ge "$pass_gap" ]; then return 0; fi
  if [ "$mode" = late ] && [ "$what" != "$seen" ]; then
    { mkdir -p "${file%/*}" && printf '%s\n%s\n' "$now" "$seen" >"$file"; } 2>/dev/null ||
      unsure "it can't be noted that it was named once"
  fi
  unfinished "everything else is met; its koto request was never closed, so it's only named now and goes at the next pass"
}

# --- One session ---

# who ID: who started the session, and as what, and whether the keep list names
# it. Reads niwa's records only, never a file of the session's own.
who() {
  id=$1
  [ "$(printf '%s\n' "$id" | grep -E "$uuid")" = "$id" ] || unsure "niwa named a session by something that isn't an id"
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
      elif (.dispatch_id | type == "string" and test($u))
        then .dispatch_id + " " + (.session_name // "" | if test("^[A-Za-z0-9._+-]*$") then . else error("odd") end)
      else error("odd") end' ".niwa/sessions/$id.json" || unsure "niwa's record of this session can't be read"
  case $out in
  person) kept "niwa's dispatch didn't start this session, so a person may have" ;;
  noparent) kept "no session is recorded as having started this one, so a person may have" ;;
  coordinator) kept "a director or manager is never removed automatically" ;;
  esac
  also_named=${out#* }
  launch=.niwa-launch/${out%% *}.json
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
  starter=${out%% *}
  case $starter in
  person) kept "a person started this session" ;;
  coordinator) kept "a director or manager is never removed automatically" ;;
  esac
  if [ -n "$keeps" ]; then
    [ -n "$sname" ] || unsure "this session's name isn't recorded, so the keep list can't be checked"
    for k in $keeps; do
      case $k in "$sname" | "$also_named" | "${inst##*/}") kept "this machine's keep list names it" ;; esac
    done
  fi
  case $starter in
  nobody) unsure "it isn't recorded who started this session" ;;
  norole) unsure "niwa recorded an unknown role for this session" ;;
  esac
}

# not_needed FOLDER REASON WHERE: koto says that no run there is still going.
not_needed() {
  ask_koto session needed "$1" || [ "$rc" != 0 ] ||
    unsure "koto can't say whether a run in $3 has ended"
  case $rc in
  # Without those words it's no clear no. Versions before 0.61 say nothing.
  0) { line "$tmp/out" && [ "$out" = "not needed" ]; } ||
    unsure "koto can't say whether a run in $3 has ended" ;;
  1) unfinished "$2" ;;
  *)
    pass_on "$tmp/out"
    unsure "koto can't say whether a run in $3 has ended"
    ;;
  esac
}

# check ID: returns only when nothing speaks against removing the session.
# How it was found finished is left in $how.
check() {
  id=$1
  started_none "$id"

  # How it stopped.
  last_prompt "$id"
  case $ended in
  limit) kept "a usage limit stopped it, so its work may not be done" ;;
  clean) ;;
  error) unfinished "its last turn ended in an error" ;;
  cut) unfinished "its last turn didn't come to an end" ;;
  *) unsure "the end of the session's transcript can't be read" ;;
  esac
  [ "$waiting" = 0 ] || unfinished "a message to it was still waiting when it stopped"
  nothing_open "$id"

  ended_runs=
  undecided=
  answered=
  [ "$mode" = over ] || store_matches "$id"
  if said_finished "$id"; then
    how="the session that started it says so"
  elif request_closed "$id"; then
    how="its koto request is closed"
  elif [ -n "$auto" ]; then
    ended_well
    [ -r "${0%/*}/automatic.sh" ] || unsure "automatic.sh isn't beside this script"
    # A file that was cut off would leave out a check.
    [ "$(tail -n 1 "${0%/*}/automatic.sh")" = "# The end of automatic.sh." ] || unsure "automatic.sh isn't whole"
    # shellcheck source=/dev/null
    . "${0%/*}/automatic.sh"
    ended_by_itself || unsure "automatic.sh can't be used"
    how="its koto runs ended, and its pull request was merged"
    [ -z "$answered" ] || how="$how; its koto request was never closed"
    ended_runs=yes
  else
    unfinished "${undecided:-nobody has recorded its work as finished}"
  fi
  # niwa asks koto this too, before it removes anything, and a yes keeps the
  # session. Asked here, such a session isn't marked in the first place. over and
  # last ask about this machine's copy; late asks koto as it's set up, so a shared
  # store is asked as well.
  not_needed "$inst" "one of its koto runs hasn't ended" "its instance"
  none_imported
  none_copied
  none_elsewhere "$id"
  quiet "$id"
  # niwa asks about the instance only. After quiet, which goes on only with a job
  # folder that's there and can be read: koto can't decide about any other.
  not_needed "$job" "a koto run in its job folder hasn't ended" "its job folder"
  nothing_mounted
  [ "$mode" != over ] || return 0
  no_questions "$id"
  [ "$mode" != last ] || return 0
  pull_requests
  # shellcheck disable=SC2154 # automatic.sh sets $waited, and the last three below.
  if [ -n "$ended_runs" ]; then
    merged_since || unsure "automatic.sh can't be used"
    how=$how$waited
  fi
  # shellcheck disable=SC2154
  [ -z "$answered" ] || seen="$seen$id $active $told $answered $latest $merged_at $ran_here;"
  if [ "$how" = "its koto request is closed" ] && [ "$merged" = 0 ]; then
    unfinished "its koto request is closed, but no pull request of its branches was merged"
  fi
}

how=
seen=
# All of an instance's sessions first: one that the keep list names keeps the
# others too, before any of them is opened.
for id in $ids; do who "$id"; done
for id in $ids; do check "$id"; done
[ -n "$how" ] || unsure "niwa named no session"
koto_is_new
[ -z "$seen" ] || named
finish 0 "finished: $how"
}
