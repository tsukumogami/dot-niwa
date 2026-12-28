#!/bin/sh
# .niwa/answers/over.sh [over|late|last|runs|full|automatic|unread|store]: is a stopped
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
#         and from this machine's own copy, which takes a moment. A number
#         from 3 to 8 after it is how many seconds it has, and without one 3.
#   runs  asked by before-remove.sh after last, once the notes are copied: only
#         what last asked about koto's runs, afresh and from this machine's own
#         copy. No run needs the instance or the job folder, none is there that
#         last didn't see, none was brought here from another machine, none is a
#         copy of one of them, and the session holds none outside its instance. It
#         then says "no koto run needs it" with 0. It has 3 seconds.
#   full  the same as late, also while removal is switched off, for
#         finished-list.sh. niwa never runs it.
#   automatic
#         the same as full, as if the switch file had the line `automatic`.
#   unread
#         asked by finished.sh before a manager's word is recorded. Looks only at
#         the questions the session asked, also while removal is switched off or
#         there's no switch file, and prints each answer of the owner's that counts
#         as unread, as one line of JSON, before the last line. That one is "it
#         never asked the owner" or "looked at all its questions" with 0, or a
#         reason with 2. A session that the keep list names isn't looked at.
#   store asked by [session.before_remove] before every removal, by hand too, and
#         before koto is asked anything. Looks at no session: only whether the
#         switch file asks for koto's shared store and that store isn't set, and,
#         where there's a switch file, whether every koto log ends in a line end.
#         It says "the store is fine" and ends with 0, or keeps everything.
#
# Input: NIWA_REMOVE_PATH (the instance) and NIWA_SESSION_IDS, from the
# workspace root, and NIWA_VERSION, by which niwa says which one asks. over, late,
# last and runs keep every session unless it's $oldest_niwa or later; the others,
# which niwa doesn't ask in a pass, don't look at it.
# The answer is the exit status; the last line on standard
# output is the reason, which `niwa list` shows:
#
#   0  finished: ...
#   2  not finished: ...    or  kept: ...   (a kind that's never removed)
#      couldn't check: ...  or  not switched on here: ...
#
# Never 1, niwa's status for "not over": after a 1 niwa refuses a later
# `niwa retire`, and a manager may always retire a worker. In the modes that niwa
# asks about a session, every path to 0 passes every check, and there is one of
# them, at the end of this file. Only runs, which niwa never asks for, has a 0 of
# its own after fewer checks, with other words.
#
# The switch is the file ~/.config/tsukumogami/remove-finished-sessions. Its
# first line is `on` or `off`; each further line is `koto <version>`, the oldest
# koto that may be used, without which nothing is removed, and which can't allow
# one before $oldest_koto; `automatic`, which
# also turns automatic.sh on; `store shared`, which says that koto keeps this
# machine's sessions in a shared store; or `keep <session name>`. Any other line
# makes the answer 2 for every session. No file means off too. While it's off,
# over, late, last and runs answer 2 before they look at any session. Without the
# file, full and automatic do so as well, because it holds the keep list: a
# session on that list isn't opened in any mode, only niwa's own records of it
# are read.
#
# The file ~/.config/tsukumogami/sessions-never-searched beside it has one full
# session id on each line; # starts a comment. A session named there stays, and so
# does one that it started. When such a session is looked at, only niwa's records of
# it are read, and no transcript of it or its helpers is ever opened. When another
# session is looked at, koto's decision records of every run are still read, the
# import lines in the log of an imported run, and the logs of the runs in the instance
# of the session that started that one. Nothing of what they say about a listed
# session is printed. Without the file every session stays. No script writes it.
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
over | store | runs) limit=3 ;;
last) case ${2-} in [3-8]) limit=$2 ;; *) limit=3 ;; esac ;;
late) limit=14 ;; # koto's shared store alone can take six
full | automatic | unread) limit=40 ;;
*)
  echo "couldn't check: over.sh was started with an unknown word"
  exit 2
  ;;
esac
inst=${NIWA_REMOVE_PATH-}
ids=${NIWA_SESSION_IDS-}
switch=$HOME/.config/tsukumogami/remove-finished-sessions
state=$HOME/.local/state/tsukumogami/over
pass_secs=3 # for all the looks of one pass together
pass_gap=35 # seconds after which a question belongs to a new pass
answering=
cut=
switched=
auto=
[ "$mode" != automatic ] || auto=yes
tmp=
child=
dog=
nevers=
slow= # what to say when the time runs out, if that needs words of its own

# finish STATUS REASON: the one way out. A no is remembered for the next passes;
# a yes never is. A reason can hold a name that somebody chose, so it's printed as
# one line, with a question mark for each byte that isn't a plain character. A run
# that a session on the list of those never searched holds too isn't named.
finish() {
  trap '' TERM HUP INT
  why=$2
  case $nevers:$why in
  ?*:*"run "*)
    n=${why#*run }
    n=${n%%[ ,]*}
    ! held_by_never "$n" || why=${why%%run *}run${why#*run "$n"}
    ;;
  esac
  case $why in
  *[!\ -~]*)
    why=$(printf '%s' "$why" | tr -c '\40-\176' '?' 2>/dev/null) || why=
    case $why in '' | *[!\ -~]*) why="couldn't check: the reason holds characters that can't be shown" ;; esac
    ;;
  esac
  [ -z "$dog" ] || kill "$dog" 2>/dev/null
  [ -z "$tmp" ] || rm -rf "$tmp"
  [ -z "$answering" ] || had_turn "$1"
  printf '%s\n' "$why"
  exit "$1"
}
# mv: the program of that name, and it fails if what $tmp/out held is still there. Some
# lists have the same name for each session, run or repository. If a mv ended well and
# moved nothing, the list of the one before would be taken for this one's. automatic.sh
# relies on it too.
mv() { command mv "$@" && { [ "$1" != "$tmp/out" ] || { [ ! -e "$tmp/out" ] && [ ! -L "$tmp/out" ]; }; }; }
# note NAME TEXT: writes $state/NAME in one step, for two passes can run at once.
note() { { printf '%s\n' "$2" >"$state/.$$" && mv -f "$state/.$$" "$state/$1"; } 2>/dev/null; }

# no_turn: this session is looked at in one of the next passes, and before the others
# if it was called finished.
no_turn() {
  note "$turn" ""
  [ -z "$called" ] || note "called/$unit" ""
}

# had_turn STATUS: notes how long this session's look took and what came of it. One
# that was cut short with less than all of a pass's seconds gets another turn.
had_turn() {
  took=$(date +%s)
  case $took in '' | *[!0-9]* | ???????????*) took=$pass_secs ;; *) took=$((took - started)) ;; esac
  [ "$took" -ge 0 ] && [ "$took" -le "$limit" ] || took=$limit
  note pass "$since $((pass_secs - limit + took)) $behind"
  if [ -n "$cut" ] && [ "$limit$took" != "$pass_secs$pass_secs" ]; then
    rm -f "$state/began/$unit"
    [ ! -e "$state/.began.$$" ] || mv "$state/.began.$$" "$state/began/$unit"
    [ "$turn" = later ] || rm -f "$state/slow/$unit"
    no_turn
    return
  fi 2>/dev/null
  [ -n "$cut" ] || rm -f "$state/slow/$unit"
  rm -f "$state/.began.$$"
  [ "$1" = 0 ] || note "answers/$unit" "$why"
}

unsure() { finish 2 "couldn't check: $1"; }
unfinished() { finish 2 "not finished: $1"; }
kept() { finish 2 "kept: $1"; }

# The time ran out, here or in niwa, or a person stopped it.
timed_out() {
  trap '' TERM HUP INT
  exec 2>/dev/null
  [ -z "$child" ] || kill -9 "$child" 2>/dev/null
  cut=yes
  why=${slow:-reading the records took longer than $limit seconds}
  # Right before a removal it has words of its own: nothing was found, the time ran out.
  case $mode in late | last | runs) finish 2 "not finished in time right before the removal, so it stays for now: $why" ;; esac
  unsure "$why"
}
trap timed_out TERM HUP INT

# run COMMAND...: runs it with its output in $tmp/out and what it said on standard
# error in $tmp/err. In the background, because a shell acts on a signal only
# between foreground commands. An empty $tmp/err means that it said nothing, and one
# whose words were lost on a full disk can still end well. So they go into $tmp/said
# first, between two marks of this one call, and without both of them this doesn't come
# back. Both files are opened before it starts. $tmp/said only grows, because emptying
# it can wait for the disk. It's begun anew after any words and every 24 calls, so that
# the first mark stands early in a disk block and the words have room behind it. Words
# go unnoticed if they're nothing but a NUL byte, without a line end, or if they found no
# room and the last mark did: on a disk that copies what it changes, when there's room
# again right after them, or on one that keeps very small files in the file's own entry.
to=out
calls=0
in_said=24
run() {
  rc=
  calls=$((calls + 1))
  last_mark="== $$ $calls"
  [ "$in_said" -lt 24 ] || { true >"$tmp/said" && in_said=0; } 2>/dev/null ||
    unsure "the temporary folder can't be written to"
  in_said=$((in_said + 1))
  {
    echo ". $calls" >&4 && {
      "$@" >&3 2>&4 3>&- 4>&- </dev/null &
      child=$!
      wait "$child"
      rc=$?
      child=
    } && echo "$last_mark" >&4
  } 2>/dev/null 3>"$tmp/$to" 4>>"$tmp/said" && [ -n "$rc" ] && heard ||
    unsure "the temporary folder can't be written to"
  return "$rc"
}
# silent: $tmp/err is there and holds nothing.
silent() {
  [ -f "$tmp/err" ] && [ ! -s "$tmp/err" ]
}
# heard: what's between the two marks of this call, in $tmp/err. Fails without both.
heard() {
  silent || { true >"$tmp/err" && silent; } 2>/dev/null || return 1
  heard=
  {
    until [ "$heard" = ". $calls" ]; do
      IFS= read -r heard || return 1
    done
    while IFS= read -r heard; do
      [ "$heard" != "$last_mark" ] || return 0
      in_said=24
      case $heard in *"$last_mark")
        printf '%s' "${heard%"$last_mark"}" >>"$tmp/err" && [ -s "$tmp/err" ]
        return
        ;;
      esac
      printf '%s\n' "$heard" >>"$tmp/err" && [ -s "$tmp/err" ] || return 1
    done
    return 1
  } 2>/dev/null <"$tmp/said"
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

# --- Koto's logs ---

sessions=${KOTO_HOME:-$HOME/.koto}/sessions

# unreadable N WHAT REASON: these can't be read. While that list names a session, they
# may be that session's, so only what they are and how many is said. The mode store
# doesn't read that list, so there it's always so.
unreadable() {
  [ -n "$nevers" ] || [ "$mode" = store ] || unsure "$3"
  unsure "can't read $2 ($1), so this session stays; tell this machine's director"
}

half_said="one of koto's logs on this machine ends in half a line, so koto isn't asked anything; tell this machine's director"

# whole_logs: every koto log on this machine ends in a line end. koto isn't asked
# before that's known. Only the
# last byte of each is read, and none that ends so is named. A log may just be being written, so
# there's a second look. In the mode over, one answer does for all sessions of a pass, for as
# long as that takes; every other mode looks for itself.
logs_whole=
whole_logs() {
  logs_whole=yes
  odd_logs=
  logs_pass=
  logs_look=
  if [ "$mode" = over ] && [ -f "$state/logs" ]; then
    read -r logs_pass odd_logs 2>/dev/null <"$state/logs" || logs_pass=
  fi
  if [ "$mode" != over ] || [ "$logs_pass" != "$since" ] || [ -z "$odd_logs" ]; then
    logs_look=yes
    logs_end || { run sleep 0.3 && logs_end; } || true
    [ "$mode" != over ] || { echo "$since $odd_logs" >"$state/logs"; } 2>/dev/null || true
  fi
  case $odd_logs in
  whole) return 0 ;;
  half) unsure "$half_said" ;;
  esac
  # What find or tail said, if they just looked.
  why=
  n=0
  [ "$logs_look" != yes ] || while IFS= read -r line; do
    n=$((n + 1))
    [ "$n" != 1 ] || why=$line
  done 2>/dev/null <"$tmp/err"
  [ -z "$why" ] || unreadable "$n" "all folders of koto's runs" "koto's runs can't all be searched: $why"
  unsure "koto's logs on this machine can't all be read, so koto isn't asked anything; tell this machine's director"
}
# logs_end: one look at them. Leaves whole, half or unread in $odd_logs.
logs_end() {
  odd_logs=unread
  # The last one read is this, which ends in a dot: without that dot, some may be missing.
  logs_dot=$tmp/koto-end.state.jsonl
  { printf . >"$logs_dot"; } 2>/dev/null || unsure "the temporary folder can't be written to"
  run find -L "$sessions/" -maxdepth 2 -type f -name 'koto-*.state.jsonl' -size +0 -print && mv "$tmp/out" "$tmp/logs" &&
    run wc -l "$tmp/logs" && read -r logs_n _ <"$tmp/out" || return 1
  case $logs_n in '' | *[!0-9]*) return 1 ;; esac
  run find -L "$sessions/" "$logs_dot" -maxdepth 2 -type f -name 'koto-*.state.jsonl' -size +0 -exec tail -q -c 1 {} + || return 1
  # As many line ends as logs, and then the dot.
  logs_last=
  while IFS= read -r logs_byte || { logs_last=$logs_byte && false; }; do
    [ -z "$logs_byte" ] || break
    logs_n=$((logs_n - 1))
  done <"$tmp/out" || return 1
  case $logs_byte in *.) ;; '') return 1 ;; esac
  odd_logs=half
  [ "$logs_last" = . ] && [ "$logs_n" -le 0 ] || return 1
  # More of them than a moment before: either answer may lack some.
  odd_logs=unread
  [ "$logs_n" = 0 ] || return 1
  odd_logs=whole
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
# environment. niwa gives the question over none of the store's settings, so this
# is for the other modes.
if [ -n "$shared" ] && [ "$mode" != over ]; then
  [ "${KOTO_SESSION_BACKEND-}" = cloud ] && [ -z "${KOTO_HOME-}" ] || unsure "koto's shared store isn't set here"
fi
[ "$mode" != store ] || [ -n "$switched" ] || finish 0 "the store is fine"
case $switched:$mode in
on:* | off:full | off:automatic | *:unread | *:store) ;;
# It was on when the session was marked and has been switched off since.
*:late | *:last | *:runs) finish 2 "not switched on here: removing finished sessions was switched off again" ;;
*:over) finish 2 "not switched on here: removing finished sessions is switched off" ;;
*) unsure "there's no file with this machine's keep list" ;;
esac

# niwa drops a NIWA_VERSION from its own surroundings, and it refuses a
# configuration that lists the name. So one that's missing means a niwa from
# before it passed its version. A build that isn't a release has no plain number.
case $mode in
over | late | last | runs)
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
if [ "$mode" = store ]; then
  whole_logs
  finish 0 "the store is fine"
fi

for tool in jq koto; do
  command -v "$tool" >/dev/null 2>&1 || unsure "$tool isn't installed, or niwa can't find it"
done
case $inst in /*) ;; *) unsure "niwa named no instance" ;; esac
inst=${inst%/}
[ -d .niwa/sessions ] || unsure "niwa's session records aren't here"

# --- The sessions that are never searched ---

# shellcheck disable=SC2088  # printed like this
never="~/.config/tsukumogami/sessions-never-searched"
nevers=
list=$HOME/.config/tsukumogami/sessions-never-searched
[ -f "$list" ] && [ ! -L "$list" ] && [ -r "$list" ] || unsure "$never isn't a file this account can read"
n=0
line=
while IFS= read -r line; do
  n=$((n + 1))
  line=${line%%#*}
  line=${line%"${line##*[! 	]}"}
  [ -n "$line" ] || continue
  # 8-4-4-4-12, and nothing but lower-case hexadecimal digits.
  case $line in
  *[!0-9a-f-]* | *-*-*-*-*-*) line=odd ;;
  ????????-????-????-????-????????????) ;;
  *) line=odd ;;
  esac
  [ "$line" != odd ] || unsure "$never can't be used: line $n doesn't hold a full session id"
  nevers="$nevers $line"
  line=
done <"$list" || unsure "$never isn't a file this account can read"
[ -z "$line" ] || unsure "$never can't be used: its last line has no line end, so it may be cut off"
# held_by_never RUN: a session that's never searched holds it, by koto's note, or it's
# that session's anchor.
held_by_never() {
  for f in $nevers; do
    [ "$1" != "anchor-$f" ] || return 0
    f=$sessions/$1/ctx/koto/links/held-by/anchor-$f
    if [ -e "$f" ] || [ -L "$f" ]; then return 0; fi
  done
  return 1
}
# never_named ID: ID is on that list.
never_named() { case "$nevers " in *" $1 "*) return 0 ;; esac; return 1; }
# never_starter ID: the same for the session that started this one.
never_starter() { ! never_named "$1" || unsure "$never names the session that started this one, so its koto runs can't be looked at"; }

# --- What koto is asked, and in which store ---

# half_line FILE...: one of these outputs of koto's says that a log ends in half a
# line, or they can't be searched. grep gets a line of our own as well, the last one. Only
# exactly that line as its answer means that there's none in the FILEs.
half_line() {
  own_line='truncated final line'
  grep_said=$(printf '%s\n' "$own_line" | grep -hE 'truncated final line|failed to parse last event line' "$@" - 2>&1)
  [ "$grep_said" != "$own_line" ]
}
# run_koto ENVIRONMENT... koto ...: run, once the logs are known to be whole. A koto
# that then still speaks of half a line has answered nothing, whatever its status.
run_koto() {
  [ -n "$logs_whole" ] || whole_logs
  run "$@"
  koto_rc=$rc
  [ ! -s "$tmp/err" ] || ! half_line "$tmp/err" || unsure "$half_said"
  [ "$koto_rc" = 0 ] || [ ! -s "$tmp/out" ] || ! half_line "$tmp/out" || unsure "$half_said"
  rc=$koto_rc
  return "$rc"
}

# In the modes over, last and runs koto reads this machine's own copy, which needs no
# credentials. Otherwise it reads its configured store, and anything on its
# standard error fails the read: koto answers from the local copy with only a
# warning there when the shared store doesn't answer. finished-list.sh shows
# those words. With $FINISHED_LIST_LOCAL, the reads that would refresh koto's
# own files on this machine use its copy. For koto's list of runs, any warning fails
# the read, in every mode.
ask_koto() {
  here=
  case $mode in over | last | runs) here=yes ;; esac
  case "${FINISHED_LIST_LOCAL-}:$1 $2" in "yes:session origin" | "yes:session list" | "yes:decisions list") here=yes ;; esac
  if [ -n "$here" ]; then
    run_koto env KOTO_SESSION_BACKEND=local koto "$@" && { [ "$1 $2" != "session list" ] || [ ! -s "$tmp/err" ]; }
    return
  fi
  run_koto koto "$@" && [ ! -s "$tmp/err" ] && return
  pass_on "$tmp/err"
  return 1
}
# no_origin: koto's answer about who started this session doesn't count. When all it
# said beside the answer is that it can't read every anchor's log, the reason says so.
no_origin() {
  if [ "$koto_rc" = 0 ] && line "$tmp/err"; then
    case $out in "warning: can't read every anchor's log, so an earlier anchor may be missing from the ties: "?*)
      unsure "koto can't read every anchor's log on this machine; nothing is removed until somebody has looked"
      ;;
    esac
  fi
  unsure "koto can't say which session started this one"
}
# runs_in FOLDER: koto's list of the runs in it, from this machine's files.
runs_in() { run_koto env KOTO_SESSION_BACKEND=local koto session list --execution-dir "$1" && [ ! -s "$tmp/err" ]; }
# pass_on FILE: koto's own words, for finished-list.sh. Never with a sign-in, and not
# at all while the list of sessions that are never searched names one: they can quote
# a record.
pass_on() {
  [ -s "$1" ] && [ -n "${FINISHED_LIST_UNREAD-}" ] || return 0
  words=$(tr '[:cntrl:]' ' ' 2>/dev/null <"$1" | tr -c '\40-\176' '?' 2>/dev/null)
  [ -z "$nevers" ] || words="(left out, because some sessions on this machine are never searched)"
  for secret in "${GH_TOKEN-}" "${GITHUB_TOKEN-}" "${KOTO_SESSION_CLOUD_ACCESS_KEY-}" "${KOTO_SESSION_CLOUD_SECRET_KEY-}"; do
    [ -n "$secret" ] || continue
    case $words in *"$secret"*) words="(left out, because a sign-in is in it)" ;; esac
  done
  printf '%.300s\n' "$words" 2>/dev/null >>"$FINISHED_LIST_UNREAD.koto"
}

newline='
'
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
# those entries. finished-list.sh shows them, from $FINISHED_LIST_UNREAD. They name runs,
# and koto's reason can quote a record, so while the list of sessions that are never
# searched names one, each is only the word unnamed.
unread() {
  to=unread
  # shellcheck disable=SC2016
  run jq -rs --arg nevers "$nevers" "$1"' | (if $nevers != "" then "unnamed"
    else (if type == "object" then [.machine, .session, .part, .record, .id, .reason, .detail] | map(strings) | join(", ")
      elif type == "string" then . else "" end) as $words | if $words == "" then tojson else $words end end)
    | gsub("[\\p{C}\\p{Zl}\\p{Zp}]+"; " ") | if length > 300 then .[:300] + "..." else . end' "$tmp/out" || true
  to=out
  [ -s "$tmp/unread" ] || unsure "$2"
  [ -z "${FINISHED_LIST_UNREAD-}" ] || cat "$tmp/unread" 2>/dev/null >>"$FINISHED_LIST_UNREAD"
  unsure "koto can't read all of its records, and one of them may say that the work goes on"
}

# --- When the session was last given something to do ---

# For jq: a UTC time as seconds.
jq_time='def t: if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z\\z")
  then sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 else error("not a time") end; '

# For jq: how many messages wait, by Claude Code's record. An older one doesn't say.
jq_queued='def queued: (if .inFlight == null then null elif .inFlight | type == "object" then .inFlight.queued else error("odd") end)
  | if . == null then 0 elif type == "number" and . >= 0 then . else error("odd") end; '
# For jq: what koto couldn't read of a question's history. With this machine's own copy
# it always says that it didn't ask the shared store.
jq_unread='def unread_parts($here): (if has("unread") then .unread else [] end)
  | if type != "array" or any(.[]; type != "object" or keys != ["machine", "part", "reason"] or any(.[]; type != "string")) then error("odd") else . end
  | map(select(($here and .machine == "machine not known" and (.part | startswith("records aimed at questions of "))
      and .reason == "the store is local here, so the bucket, which may hold more of them, wasn\u0027t asked") | not)); '

# For jq: a result names nothing that somebody still has to do. Only fields
# made for that are read, never the wording of another.
jq_owed='def nothing_owed: all(.waiting, .question, .next; IN(null, false, "", [], {})); '

# lines_with OPTION PATTERN FILE: how many lines of FILE have PATTERN, in $out. OPTION is F
# or E, for grep. grep searches a file of our own too, the last one, with one such line. Its
# answer counts only if it found that one and had nothing to say: a "none" may be wrong.
lines_with() {
  { printf '%s\n' '"queue-operation"' '"type":"session_imported"' >"$tmp/counted"; } 2>/dev/null ||
    unsure "the temporary folder can't be written to"
  run grep "-c${1}h" "$2" "$3" "$tmp/counted" && silent || return 1
  out=
  ours=
  more=
  { IFS= read -r out && IFS= read -r ours && ! IFS= read -r more; } 2>/dev/null <"$tmp/out" &&
    [ "$ours" = 1 ] && [ -z "$more" ] || return 1
  case $out in '' | *[!0-9]*) return 1 ;; esac
}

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
  # As much of it as there is: a full disk may have swallowed some, and tail ends well.
  out=
  more=
  run wc -c "$tmp/tail" "$found" && { read -r out _ && read -r more _; } <"$tmp/out" || unsure "the session's transcript can't be read"
  case $out:$more in :* | *: | *[!0-9:]*) unsure "the session's transcript can't be read" ;; esac
  [ "$out" = "$more" ] || { [ "$out" = 1048576 ] && [ "$more" -gt "$out" ]; } || unsure "the session's transcript can't be read"
  # Only the first line may be half a one, where the end begins inside it.
  half=false
  [ "$out" -lt 1048576 ] || half=true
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
  # How many lines there are first: a search that failed can look like none. grep may also
  # end well although it couldn't read all of a file, and then it says so.
  lines_with F '"queue-operation"' "$found" || unsure "the session's transcript can't be read"
  waiting=$out
  [ "$waiting" != 0 ] || return 0
  run grep -F '"queue-operation"' "$found" && silent || unsure "the session's transcript can't be read"
  word jq -rs --argjson n "$waiting" 'if length != $n then error("odd") else . end | reduce (.[] | select(.type? == "queue-operation") | .operation) as $o (0;
      if $o == "enqueue" then . + 1 elif $o == "popAll" then 0
      elif $o == "dequeue" or $o == "remove" then ([. - 1, 0] | max) else error("odd") end)' "$tmp/out" ||
    unsure "the session's transcript can't be read"
  waiting=$out
}

# list_runs: the koto runs in the instance, as koto lists them, in
# $tmp/run-list. Only this machine's files are read.
list_runs() {
  runs_in "$inst" || unsure "koto can't list the runs of this session"
  mv "$tmp/out" "$tmp/run-list" || unsure "koto's list of this session's runs can't be read"
}

# names_in FILE: the names in a list of koto's, in $tmp/out, and a dot after the
# last one: without it, some may be missing.
names_in() {
  run jq -rs '
    if length != 1 or (.[0].sessions | type) != "array" then error("odd") else .[0].sessions end
    | (.[] | .id
      | if type == "string" and test("^[A-Za-z0-9_-][A-Za-z0-9._-]*\\z") then . else error("odd") end), "."' "$1"
}

# run_names: the names of the koto runs in the instance, in $tmp/run-names.
run_names() {
  list_runs
  names_in "$tmp/run-list" && mv "$tmp/out" "$tmp/run-names" || unsure "koto's list of this session's runs can't be read"
}

# For jq: the names in such a file, which is whole only with the dot at its end.
jq_names='def names: if . == ".\n" or endswith("\n.\n") then split("\n") | map(select(. != "" and . != ".")) else error("odd") end; '
# job_names: the names of the koto runs in its job folder, in $tmp/job-names.
job_names() {
  runs_in "$job" || unsure "koto can't list the runs in its job folder"
  mv "$tmp/out" "$tmp/job-list" && names_in "$tmp/job-list" && mv "$tmp/out" "$tmp/job-names" ||
    unsure "koto's list of the runs in its job folder can't be read"
}
# known FILE: the last look saw each koto run named in FILE. It left their names, as they
# are, in $FINISHED_NAMES.runs. A run that koto moved aside since has a new name. A run
# that wasn't there can have ended again, and still somebody may have asked it something.
known() {
  # shellcheck disable=SC2016
  word jq -nr --rawfile was "${FINISHED_NAMES-}.runs" --rawfile is "$1" "$jq_names"'
    if ($is | names) - ($was | names) == [] then "known" else "new" end' ||
    unsure "the names of the koto runs that the last look saw can't be read"
  [ "$out" = known ] || unfinished "it has a koto run that wasn't there during the last look"
}

# none_imported: no koto run in the instance was brought here from another
# machine. Such a run keeps the session, whoever called it finished. One that
# was started over since says so only in the first line of its log.
none_imported() {
  run_names
  name=
  while IFS= read -r name && [ "$name" != . ]; do
    log=${KOTO_HOME:-$HOME/.koto}/sessions/$name/koto-$name.state.jsonl
    [ -f "$log" ] && [ ! -L "$log" ] || unsure "the log of this session's koto run $name can't be read"
    lines_with E '"type": ?"session_imported"|"kind": ?"imported"' "$log" ||
      unsure "the log of this session's koto run $name can't be read"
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
  # The file in $tmp comes last: without it, some may be missing. The slash behind the
  # folder makes find fail if that's a link which points nowhere, here and further down.
  end=$tmp/imported-from.end
  { true >"$end"; } 2>/dev/null || unsure "the temporary folder can't be written to"
  run find -L "${KOTO_HOME:-$HOME/.koto}/sessions/" "$end" -maxdepth 4 \
    \( -path '*/ctx/koto/imported-from' -o -name imported-from.end \) -print || {
    IFS= read -r why 2>/dev/null <"$tmp/err" || why=
    n=0
    { while IFS= read -r line; do n=$((n + 1)); done <"$tmp/err"; } 2>/dev/null
    unreadable "$n" "all folders of koto's runs" "koto's runs can't all be searched: $why"
  }
  set --
  file=
  while IFS= read -r file && [ "$file" != "$end" ]; do set -- "$@" "$file"; done <"$tmp/out"
  [ "$file" = "$end" ] || unsure "koto's runs can't all be searched for copies of this session's"
  [ $# -gt 0 ] || return 0
  copied_from $# "$@" || {
    bad=0
    for file; do
      copied_from 1 "$file" && continue
      bad=$((bad + 1))
      [ "$bad" != 1 ] || which=$file
      # One is enough where its name is said.
      [ -n "$nevers" ] || break
    done
    [ "$bad" = 0 ] || unreadable "$bad" "koto's notes on which run another one is a copy of" "can't read $which"
    unsure "it can't be read which koto runs are copies of others"
  }
  [ "$out" = no ] || kept "a koto run is a copy of one of its runs, so it's kept"
  # The folder that a copy came from says so too.
  word real_path "$inst" || unsure "its instance can't be opened"
  real_inst=$out
  bad=0
  for file; do
    came_from_here "${file%/ctx/koto/imported-from}" && continue
    bad=$((bad + 1))
    [ "$bad" != 1 ] || which=$why
    [ -n "$nevers" ] || break
  done
  [ "$bad" = 0 ] || unreadable "$bad" "koto's logs of imported runs, or the folders that they name" "$which"
}
# copied_from N FILE...: whether one of these N files names a run of this
# session, as yes or no in $out. Fails if one of them can't be read.
copied_from() {
  n=$1
  shift
  # shellcheck disable=SC2016
  word jq -rn --argjson n "$n" --slurpfile list "$tmp/run-list" '
    [inputs | {of: ., in: input_filename}]
    | if length != $n or (map(.in) | unique | length) != $n then error("odd") else map(.of) end
    | if any(.[]; type != "object" or (.from_session | type) != "string" or .from_session == "") then error("odd") else . end
    | if any(.[]; .from_session | IN($list[0].sessions[].id)) then "yes" else "no" end' "$@" &&
    case $out in yes | no) ;; *) return 1 ;; esac
}
# came_from_here RUN: keeps the session if the koto run in this folder was
# imported from the instance or a folder in it. Its log says from which, once
# for each import. Fails when that can't be read, and says so in $why.
came_from_here() {
  log=$1/koto-${1##*/}.state.jsonl
  why="can't read $log"
  [ -f "$log" ] && [ ! -L "$log" ] || return 1
  word grep -cE '"type": ?"session_imported"' "$log" && silent || return 1
  n=$out
  run grep -E '"type": ?"session_imported"' "$log" && silent || return 1
  mv "$tmp/out" "$tmp/imports" || return 1
  # The folders, and a dot after the last one: without it, some may be missing.
  # shellcheck disable=SC2016
  run jq -rs --argjson n "$n" '
    if length != $n or any(.[]; .type != "session_imported" or (.payload.from_workspace | type) != "string") then error("odd") else . end
    | (.[].payload.from_workspace | if startswith("/") and (test("[[:cntrl:]]") | not) then . else error("odd") end), "."' "$tmp/imports" ||
    return 1
  mv "$tmp/out" "$tmp/folders" || return 1
  from=
  while IFS= read -r from && [ "$from" != . ]; do
    ! in_instance "$from" || kept "a koto run is a copy of one of its runs, so it's kept"
    # A folder that's gone can only be compared as it was written down.
    [ -d "$from" ] || continue
    word real_path "$from" || {
      why="can't open the folder named in $log"
      return 1
    }
    ! in_instance "$out" || kept "a koto run is a copy of one of its runs, so it's kept"
  done <"$tmp/folders"
  [ "$from" = . ]
}
# none_elsewhere ID: koto has no note that the session holds a run outside its
# instance. What a run with the note is worth isn't looked into: it keeps the
# session. Comes after none_imported, which leaves the names of the runs in the
# instance in $tmp/run-names.
none_elsewhere() {
  for f in "${KOTO_HOME:-$HOME/.koto}"/sessions/*/; do
    [ -d "$f" ] || unsure "it can't be read which session holds a koto run"
    f=${f}ctx/koto/links/held-by/
    [ -d "$f" ] || continue
    [ -r "$f" ] && [ -x "$f" ] || unsure "it can't be read which session holds a koto run"
    [ -e "${f}anchor-$1" ] || [ -L "${f}anchor-$1" ] || continue
    name=${f%/ctx/koto/links/held-by/}
    name=${name##*/}
    case $name in anchor-*) continue ;; esac
    run grep -xF -e "$name" "$tmp/run-names" && line "$tmp/out" && [ "$out" = "$name" ] && continue
    ! held_by_never "$name" ||
      unsure "it holds a koto run outside its instance, and that isn't looked into; tell this machine's director"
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
  word jq -rs "$jq_time$jq_queued"'
    def text: if type == "string" and . != "" then . else error("odd") end;
    if length != 1 then error("odd") else .[0] end
    | (.state | text) as $state | (.tempo | text) as $tempo
    | if (.updatedAt | t) > now then error("odd") else . end
    | if $state == "blocked" or $tempo == "blocked" or any(.needs, .needsAsk, .block; IN(null, false, "", [], {}) | not) then "open"
      elif queued > 0 then "waiting"
      elif $state == "done" then "done \(.updatedAt)" else "other \(.updatedAt)" end' "$job/state.json" ||
    unsure "its job folder can't be read: state.json isn't as expected"
  [ "$out" != open ] || unfinished "its last turn ended with something open for a person; answer it, or clean the session up by hand"
  [ "$out" != waiting ] || unfinished "a message is still waiting for this session"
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

# waits_now ID: whether Claude Code's record counts a message that waits for it.
waits_now() {
  job_files "$1"
  word jq -rs "$jq_queued"'if length != 1 then error("odd") else .[0] end | if queued > 0 then "yes" else "no" end' "$job/state.json" ||
    unsure "its job folder can't be read: state.json isn't as expected"
  [ "$out" = yes ]
}

# --- Is the work recorded as finished? ---

# What can still change while the last look goes on, although it's read early: a
# message to the session, and the word of its starter. At its end only this is
# looked at again. No file times: some systems compare them in whole seconds.
#
# messages_of ID: how long the session's transcripts are, in $there. They only grow.
messages_of() {
  set -- "$HOME"/.claude/projects/*/"$1.jsonl"
  run wc -c "$@" || unsure "the session's transcript can't be read"
  there=
  n=0
  while read -r out; do
    there="$there$out/"
    n=$((n + 1))
  done <"$tmp/out"
  # A line for each, and one more with the sum if there are several.
  [ $# = 1 ] || n=$((n - 1))
  [ "$n" = $# ] || unsure "the session's transcript can't be read"
}
# words_of STARTER: the names of its records, in $there, and of every record that's
# aimed at another one. koto never changes a record. To ask to keep the session adds one
# of the first kind. To take a word back adds one of the second, in the store of whoever
# takes it back, and that needn't be the starter.
words_of() {
  there=$(printf '%s\n' "$sessions/$1/ctx/koto/decisions/"* "$sessions"/*/ctx/koto/aimed/*/*)
}
# nothing_new: neither of the two has changed since the look read them.
nothing_new() {
  for id in $ids; do
    was=
    IFS= read -r was 2>/dev/null <"$tmp/messages.$id"
    messages_of "$id"
    [ -n "$there" ] && [ "$there" = "$was" ] || came_in
    ! waits_now "$id" || came_in
    [ -f "$tmp/words.$id" ] || continue
    was=
    { IFS= read -r from && was=$(cat); } 2>/dev/null <"$tmp/words.$id"
    words_of "$from"
    [ -n "$there" ] && [ "$there" = "$was" ] || came_in
  done
}
# hand_names: what koto's records may call these sessions, in the file that
# before-remove.sh asks for: their names, and those of the runs in the instance and the
# job folders, also as they were before koto moved a run aside. A dot after the last one,
# only when everything before it worked: without it, some may be missing. In the file
# beside it, .runs, are only the runs' names.
hand_names() {
  [ -n "${FINISHED_NAMES-}" ] || return 0
  # shellcheck disable=SC2086
  { printf '%s\n' $names && jq -nr --rawfile runs "$tmp/run-names" --rawfile jobs "$tmp/jobs-names" "$jq_plain$jq_names"'
    ($runs, $jobs | names[] | ., plain), "."'; } 2>/dev/null >"$FINISHED_NAMES" || echo >"$FINISHED_NAMES"
  cat "$tmp/run-names" "$tmp/jobs-names" 2>/dev/null >"$FINISHED_NAMES.runs"
}
came_in() { finish 2 "not finished in time right before the removal, so it stays for now: a message or a new record came in during the look"; }

# said_finished ID: the session that dispatched it recorded, in its own koto
# anchor, that it's finished (finished.sh), and hasn't taken that back. It can
# record there too that it wants to keep the session, and then nothing else
# counts until it takes that back or says later that the work is finished.
# finished.sh puts into the word which of the owner's answers were read, and
# whether the manager confirmed that the session's run stayed on this machine, and
# that no run it made outside its own folders has an open question to the owner or
# an unread answer. The last one is good only with the time up to which it covers
# answers, from before finished.sh first looked. Only the latest word counts. They're
# left in $named, $confirmed, $outside and $as_of, and the word's own time in $worded.
said_finished() {
  ask_koto session origin "anchor-$1" || no_origin
  # shellcheck disable=SC2016
  word jq -rs --arg a "anchor-$1" '
    if length != 1 or .[0].session != $a then error("odd") else .[0].origin end
    | if .state == "dispatched" and .dispatcher_kind == "anchor"
          and (.dispatcher | type == "string" and test("^anchor-[0-9a-z-]+\\z")) then .dispatcher
      elif .state == "none" or .state == "unrecorded" then "none"
      else error("odd") end' "$tmp/out" || unsure "koto can't say which session started this one"
  [ "$out" != none ] || return 1
  dispatcher=$out
  never_starter "${dispatcher#anchor-}"
  if [ "$mode" = last ]; then
    words_of "$dispatcher"
    printf '%s\n%s\n' "$dispatcher" "$there" >"$tmp/words.$1" || unsure "the temporary folder can't be written to"
  fi
  ask_koto decisions list "$dispatcher" --format v1 --kind judgment ||
    unsure "koto can't read what the session that started this one recorded"
  # koto lists a damaged record as "unreadable", whatever was asked for. It may
  # be the one that takes the word back, and then the word still counts there.
  # shellcheck disable=SC2016
  word jq -rs --arg d "$dispatcher" --arg w "$1" "$jq_time"'
    def pointers: (.evidence // []) | if type != "array" or any(.[]; type != "object" or (.kind | type) != "string" or (.value | type) != "string")
      then error("odd") else map(select(.kind == "pointer") | .value) end;
    def answers: map(select(startswith("read:")) | .[5:] | if test("^[A-Za-z0-9-]{1,80}/[0-9]{12}\\z") then . else error("odd") end) | join(",");
    def as_of($word): map(select(startswith("as-of:")) | .[6:])
      | if . == [] then "none" elif length == 1 and (.[0] | t) <= ($word | t) then .[0] else error("odd") end;
    if length != 1 or .[0].session != $d or (.[0].decisions | type) != "array" then error("odd") else . end
    | [.[0].decisions[]
       | if (.status | type) != "string" or .status == "unreadable" or (.decision | type) != "object" then error("odd") else . end
       | select(.status == "in-effect")
       | .decision
       | if any(.kind, .outcome; type != "string") or (.subject | type) != "object" or (.subject.what | type | IN("string", "null") | not) then error("odd") else . end
       | select(.kind == "judgment" and .outcome == "settled")
       | .subject.what as $s | select($s == "finished:" + $w or $s == "keep:" + $w)
       | {keep: ($s == "keep:" + $w), time, evidence, t: (.time | t)}]
    | (map(select(.keep)) | max_by(.t)) as $k | (map(select(.keep | not)) | max_by(.t)) as $f
    | if $k != null and ($f == null or $k.t >= $f.t) then "keep \($k.time[:16])"
      elif $f == null then "none"
      else ($f | pointers) as $p | def said($x): if any($p[]; . == $x) then "yes" else "no" end;
        "\($f.time) \(said("stayed-on-this-machine")) \(said("no-unread-answers-outside")) \($p | as_of($f.time)) \($p | answers)" end' "$tmp/out" ||
    unread '.[0] | .decisions? | arrays | .[] | select(.status? == "unreadable" or (.decision? | type) != "object")' \
      "koto can't read what the session that started this one recorded"
  case $out in
  none) return 1 ;;
  "keep "*) asked_to_keep "${out#keep }" ;;
  esac
  named=${out##* }
  confirmed=${out#* }
  outside=${confirmed#* }
  as_of=${outside#* }
  as_of=${as_of%% *}
  outside=${outside%% *}
  confirmed=${confirmed%% *}
  [ "$as_of" != none ] || outside=no
  worded=${out%% *}
  after "$worded" "it was called finished" "record finished again"
}

# asked_to_keep TIME: names who asked for it. When that session is gone, only a
# person can end it.
asked_to_keep() {
  by=.niwa/sessions/${dispatcher#anchor-}.json
  if [ -e "$by" ]; then
    word jq -r '(.session_name // .instance_name // "") | if test("^[A-Za-z0-9._+-]{1,80}\\z") then . else error("odd") end' "$by" ||
      out="the session that started it"
    kept "$out put it on its keep list at $1 UTC"
  fi
  kept "the session that started it put it on its keep list at $1 UTC and is gone since, so a person has to clean it up"
}

# requests_there: the folder of koto's requests is there and can be searched.
requests_there() { [ -d "$requests" ] && [ -r "$requests" ] && [ -x "$requests" ]; }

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
  # file could hide an open request. The last file is our own, and names it once.
  { printf '%s\n' "$1" >"$tmp/request.jsonl"; } 2>/dev/null || unsure "the temporary folder can't be written to"
  # macOS's grep can end with 0 although it couldn't read one of the files. With --include
  # it also passes over a folder that isn't there, or a link that points nowhere, without a
  # word. So the folder has to be there before the search and after it.
  requests_there && run grep -rcF --include=request.jsonl -- "$1" "$requests" "$tmp/request.jsonl" && silent && requests_there ||
    unsure "koto's requests can't be searched"
  mv "$tmp/out" "$tmp/counts" || unsure "koto's requests can't be searched"
  id=$1
  set -- "$requests"/*/request.jsonl
  [ -e "$1" ] || [ -L "$1" ] || shift
  # First how many name it, then which.
  # shellcheck disable=SC2016
  run jq -Rrs --argjson n "$#" --arg ours "$tmp/request.jsonl:1" 'if endswith("\n") then .[:-1] | split("\n") else error("odd") end
    | if .[-1] == $ours then .[:-1] else error("odd") end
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
    run_koto koto request get "$req" || unsure "koto can't read one of this session's requests"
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
      elif $r.requested_by | test("^[A-Za-z0-9_-][A-Za-z0-9._-]*\\z") then "by " + $r.requested_by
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

# --- What the owner answered ---

# For jq: what may be named by this name. koto moves a run that ended aside when its
# name is used again, and adds _r and a number to that part of the name.
jq_plain='def plain: split(".") | map(sub("(_r[0-9]+|~[0-9]+)+\\z"; "")) | join("."); '

# This looks at the questions that were answered. An answer counts as read when a
# decision cites it, made by the session itself or by the one that started it, or
# when the manager's word names it. Every answer counts, also one that a later one took the place of, and
# also a question that was settled from what the owner had said before.

# owner_answers ID: the session has no question open and no answer of the owner's
# unread, and, if it ever asked the owner, its run stayed on this machine. Comes
# after run_names and said_finished.
owner_answers() {
  asked_owner=
  unplaced=
  questions "$1"
  gone_runs "$1"
  q=
  { IFS= read -r q <"$tmp/questions"; } 2>/dev/null || unsure "koto's runs can't all be searched for its questions"
  [ "$q" != . ] || [ -n "$unplaced" ] || return 0
  starter_runs "$1"
  # Whose decisions count, and which runs have to have stayed here.
  { grep -v '^anchor-' "$tmp/run-names" && printf '%s\n' "anchor-$1" && lines_of "$tmp/held"; } >"$tmp/readers" &&
    { lines_of "$tmp/run-names" "$tmp/mine" "$tmp/held" "$tmp/beside" && printf '%s\n' "anchor-$1"; } >"$tmp/whose" ||
    unsure "the temporary folder can't be written to"
  showable >"$tmp/showable" || unsure "the temporary folder can't be written to"
  q=
  hidden="an answer of the owner's can't be shown here; tell this machine's director"
  while IFS=' ' read -r q asker && [ "$q" != . ]; do
    printf '%s\n' "$asker" >>"$tmp/whose" || unsure "the temporary folder can't be written to"
    [ "$mode" != unread ] || ! held_by_never "$asker" || unsure "$hidden"
    answers_to "$q" "$1"
  done <"$tmp/questions"
  [ "$q" = . ] || unsure "koto's runs can't all be searched for its questions"
  # This asks koto's shared store too, and fails when it can't be reached.
  case $mode in
  over | last) ;;
  *) ask_koto session origin "anchor-$1" || no_origin ;;
  esac
  [ -z "$asked_owner$unplaced" ] || none_outside
  [ -n "$asked_owner$unplaced" ] || return 0
  [ -z "$asked_owner" ] || [ "$confirmed" = yes ] || [ "$mode" = unread ] ||
    unfinished "nobody confirmed that its koto run stayed on this machine; finished.sh asks for that"
  # Each name once, and a dot after the last one: without it, some may be missing.
  run jq -Rrs 'split("\n") | map(select(. != "" and . != ".")) | unique[], "."' "$tmp/whose" && mv "$tmp/out" "$tmp/all-names" ||
    unsure "the temporary folder can't be written to"
  none_listed
  [ -z "$asked_owner" ] || no_other_machine
}

# none_outside: the manager confirmed it. Asked of a session that asked the owner, and
# when $tmp/gone has answers. The time up to which the word covers answers has to be
# later than each of those, and one whose time can't be read keeps the session. In the
# mode unread, $as_of is the time that finished.sh was given, or empty.
none_outside() {
  if [ -n "$unplaced" ]; then
    # shellcheck disable=SC2016
    word jq -nr --arg as_of "$as_of" --rawfile gone "$tmp/gone" "$jq_time"'
      [$gone | split("\n")[] | select(. != "" and . != ".") | split(" ")[2] | t] as $at
      | if $at == [] then error("odd") elif ($as_of | IN("", "none") | not) and ($as_of | t) > ($at | max) then "later" else "not later" end' ||
      unsure "koto can't say when the owner answered a question whose koto run isn't here any more"
    [ "$out" = later ] || [ "$mode" != unread ] || [ -z "$as_of" ] ||
      unfinished "the owner answered something since the first step; run finished.sh again with nothing but the session"
    [ "$out" = later ] || [ "$outside" != yes ] || [ "$mode" = unread ] ||
      unfinished "nobody confirmed that no koto run it made outside its own folders has an open question to the owner or an unread answer, not since the owner's last answer; finished.sh asks"
  fi
  [ "$outside" = yes ] || [ "$mode" = unread ] ||
    unfinished "nobody confirmed that no koto run it made outside its own folders has an open question to the owner or an unread answer; finished.sh asks for that"
}

# lines_of FILE...: their lines, read by the shell itself, so that none is missing
# without a word.
lines_of() {
  for f in "$@"; do
    while IFS= read -r line; do
      printf '%s\n' "$line" || return 1
    done <"$f" || return 1
  done
}

# found_all N: what find printed, without $end, in $tmp/list. $end has to be there N
# times, and the shell itself looks, so that no missing line goes unnoticed.
found_all() {
  n=0
  while IFS= read -r f; do
    if [ "$f" = "$end" ]; then n=$((n + 1)); else printf '%s\n' "$f" || return 1; fi
  done <"$tmp/out" >"$tmp/list" && [ "$n" = "$1" ]
}

# questions ID: every question the session asked, as <session id>/<question id> and
# the name of the run it's in, in $tmp/questions, with a dot after the last one. Its
# own are those in its anchor and in the runs in its instance, and any other that
# koto's record says it asked. A record that was cut off may have lost that, so one
# anywhere keeps the session.
questions() {
  # These files in $tmp come last: without them, some may be missing.
  end=$tmp/decisions.end
  last_one=$tmp/end.json
  { printf '%s\n' "$1" >"$end" && echo '{"kind":"end","type":"end"}' >"$last_one"; } 2>/dev/null ||
    unsure "the temporary folder can't be written to"
  # What a question for a run of its may name: the first part of the run's name, without
  # what koto adds to one it moves aside. The ID comes last, and only it finds $end.
  # shellcheck disable=SC2016
  run jq -Rrn --arg id "$1" "$jq_plain"'([inputs | select(. != "" and . != ".") | split(".")[0] | plain | "\"\(.)", ":\(.)"] | unique[]), $id' \
    "$tmp/run-names" && mv "$tmp/out" "$tmp/sought" || unsure "koto's list of this session's runs can't be read"
  # The first grep finds what names it or may be for a run of its, and the second those
  # without the brace at their end; both find $end. When there are many files, find starts
  # each of them several times. So every start gets $end too, as its last file, and fails
  # if that isn't the end of its answer. With -L, grep may end with 1 although it found some,
  # and with more when it couldn't read or write something. What it finds is written by the
  # shell: grep may end well although a full disk swallowed it.
  # shellcheck disable=SC2016
  run find -L "$sessions/" "$end" -maxdepth 5 \( -path '*/ctx/koto/decisions/[0-9]*[0-9]' -o -path '*/ctx/koto/decisions/[0-9]*.json' -o -name decisions.end \) \
    -exec sh -c 'end=$1; shift; l=$(grep -lF -f "$0" "$@" "$end") || [ $? = 1 ] || exit
      case $l in *"$end") printf %s "${l%"$end"}" ;; *) exit 1 ;; esac' "$tmp/sought" "$end" {} + \
    -exec sh -c 'end=$1; shift; l=$(grep -LE "$0" "$@" "$end") || [ $? = 1 ] || exit
      case $l in *"$end") printf %s "${l%"$end"}" ;; *) exit 1 ;; esac' '\}[[:space:]]*$' "$end" {} + &&
    [ ! -s "$tmp/err" ] && found_all 2 || unsure "koto's runs can't all be searched for its questions"
  id=$1
  name=anchor-$id
  while [ "$name" != . ]; do
    f=$sessions/$name/ctx/koto/decisions
    [ ! -e "$f" ] || { [ -r "$f" ] && [ -x "$f" ]; } || unsure "its question records can't be fully read"
    for f in "$f"/[0-9]*[0-9] "$f"/[0-9]*.json; do
      if [ -e "$f" ] || [ -L "$f" ]; then
        printf '%s\n' "$f" >>"$tmp/list" || unsure "the temporary folder can't be written to"
      fi
    done
    IFS= read -r name || unsure "koto's list of this session's runs can't be read"
  done <"$tmp/run-names"
  printf '%s\n' "$last_one" >>"$tmp/list" || unsure "the temporary folder can't be written to"
  set -f
  IFS=$newline
  # shellcheck disable=SC2046 # one argument for each line
  set -- $(cat "$tmp/list")
  unset IFS
  set +f
  # Who asked is in written_by, or in the decider.
  # shellcheck disable=SC2016
  run jq -rn --arg id "$id" --argjson n "$#" --rawfile names "$tmp/run-names" --rawfile files "$tmp/list" '
    ("anchor-" + $id) as $a | ($names | split("\n")) as $own
    | [inputs | if type != "object" or (.kind | type) != "string" then error("odd") else . end
        | {q: ., in: input_filename, run: (input_filename | sub("/ctx/koto/decisions/[^/]*$"; "") | sub(".*/"; ""))}]
    # One record in each file: none that holds two makes up for an empty one.
    | if length != $n or (map(.in) | sort) != ($files | split("\n") | map(select(. != "")) | sort) or .[-1].q.kind != "end" then error("odd") else . end
    | [.[] | select(.q.kind == "escalate" and ((.run | IN($a, $own[])) or (.q | tojson | contains($id))))
        | if (.q.decider | type) != "object" or any(.q.decider.anchor, .q.decider.harness; type | IN("object", "null") | not)
            or any(.q.written_by, .q.decider.anchor.value, .q.decider.harness.value; type | IN("string", "null") | not)
            or (.q.session | type) != "object" or any(.q.id, .q.session.id; type != "string") then error("odd") else . end
        | select((.run | IN($a, $own[])) or .q.written_by == $a or .q.decider.anchor.value == $a or .q.decider.harness.value == $id)
        | "\(.q.session.id)/\(.q.id) \(.run)"
        | if test("^[A-Za-z0-9-]{1,80}/[0-9]{12} [A-Za-z0-9_-][A-Za-z0-9._-]*\\z") then . else error("odd") end]
    | unique[], "."' "$@" && mv "$tmp/out" "$tmp/questions" || unsure "its question records can't be fully read"
  sent_in raised "$id" "$@"
}

# sent_in NAME ID FILE...: in $tmp/NAME, what these records say of whom a question is
# for. A line for each: the question, when that was, how, and whom it's for, with a dot
# after the last line. How is "passed" if the session ID passed the question on, to
# anybody, "for" and "from" if it's for a session or a run, or was until then, and
# "back" if the ID has to do with the question being withdrawn. "stop" is a record of
# the session, or one that names it, that says something else. The last FILE is $last_one.
sent_in() {
  [ "$mode" != unread ] || return 0
  what=$1
  id=$2
  shift 2
  # shellcheck disable=SC2016
  run jq -rn --arg id "$id" --argjson n "$#" --rawfile names "$tmp/run-names" --rawfile asked "$tmp/questions" "$jq_plain"'
    def odd: error("odd");
    def words: type == "string";
    ("anchor-" + $id) as $a | ($names | split("\n") | map(select(. != "" and . != "."))) as $own | ($own | map(plain)) as $called
    | ($asked | split("\n") | map(split("/")[0] // "" | select(. != "" and . != "."))) as $ids
    | [inputs | if type != "object" then odd else . end
        | {q: ., run: (input_filename | sub("/ctx/koto/(decisions|aimed|copies)/.*"; "") | sub(".*/"; ""))}]
    | if length != $n or .[-1].q.kind != "end" then odd else .[:-1] end
    | [.[] | .q as $q | $q.kind as $kind
        | ((.run | IN($a, $own[])) or $q.written_by == $a
            or any($q.decider | objects | (.anchor | objects | .value == $a), (.harness | objects | .value == $id); .)) as $by
        | ($by or ($q | tojson | contains($id)) or any($q.target | objects | .id; IN($ids[]))
            or any($q | .. | strings | select(test("^(session|anchor):")) | sub("^[a-z]+:"; "") | plain; IN($called[]))) as $its
        # A question that this moved: whose it is, and whether the session did that.
        | def aimed: if any($q.target.id, $q.target.decision, $q.time; words | not) then odd else "\($q.target.id)/\($q.target.decision) \($q.time)" end;
        def moved: if any($q.written_by, $q.decider.anchor.value, $q.decider.harness.value; type | IN("string", "null") | not) then odd
          else aimed | if $by then "\(.) passed id:-" else empty end end;
        def held(how; to): to | if words | not then odd elif test("^(session|anchor):") then "\($q | aimed) \(how) \(.)" else empty end;
        if $kind == "escalate" then
          (if ($q.subject | type) != "object" then odd else $q.subject end) as $s
          | (if $its and $s.adopted_from != null then "- - stop id:-" else empty end),
            ($s.recipient | if . == null then empty elif words | not then odd elif test("^(session|anchor):") then "\($q.session.id)/\($q.id) \($q.time) for \(.)" else empty end)
        elif $kind == "readdress" then moved, held("for"; $q.subject.recipient)
        elif $kind == "carried" then
          moved, held("for"; $q.subject.to), held("from"; $q.subject.from), (if $its then "\(aimed) from anchor:\($a)" else empty end)
        elif $kind == "answer" and $q.outcome == "withdrawn" then (if $its then "\(aimed) back id:-" else empty end)
        # None of these says whom a question is for. Any other kind may, one that is
        # new included.
        elif ($kind | IN("gate-pass", "judgment", "verdict")) or ($kind == "answer" and $q.outcome == "answered") then empty
        # koto writes the name of a run in other ways too: alone, or between colons at any place.
        elif $its or any($q | .. | strings, (objects | keys[]) | split(":")[] | plain; IN($called[])) then "- - stop id:-" else empty end
        | if test("^([A-Za-z0-9-]{1,80}/[0-9]{12} [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z (for|from|passed|back)|- - stop) [a-z]+:[^ \\p{C}]+\\z") then . else odd end]
    | unique[], "."' "$@" && mv "$tmp/out" "$tmp/$what" ||
    unsure "koto's records of who a question is for can't all be read"
}

# gone_runs ID: no koto run in which the session asked the owner something was
# removed. koto keeps the answer with whoever answered, and a copy of the question
# with the session's starter. An answer without its question leads to that copy,
# which says whose question it was. Otherwise the session's transcripts are searched
# for that run. Comes after questions. The manager's word doesn't change what this
# says. The answers are left in $tmp/gone, each with the time it was given.
gone_runs() {
  what="koto can't say whether a koto run that asked the owner something is gone"
  slow="$what: that took longer than $limit seconds"
  run find -L "$sessions/" "$end" -maxdepth 6 \( -path '*/ctx/koto/aimed/*/[0-9]*[0-9]' -o -path '*/ctx/koto/aimed/*/[0-9]*.json' \
    -o -path '*/ctx/koto/copies/*' ! -type d ! -name '*.lock' -o -name decisions.end \) -print &&
    [ ! -s "$tmp/err" ] && found_all 1 || unsure "$what"
  if [ ! -s "$tmp/list" ]; then
    echo . >"$tmp/readdressed" || unsure "the temporary folder can't be written to"
    slow=
    return 0
  fi
  printf '%s\n' "$last_one" >>"$tmp/list" || unsure "the temporary folder can't be written to"
  set -f
  IFS=$newline
  # shellcheck disable=SC2046 # one argument for each line
  set -- "$1" $(cat "$tmp/list")
  unset IFS
  set +f
  asker=$1
  shift
  # The questions that the owner answered, with the names of their runs.
  # shellcheck disable=SC2016
  run jq -rn --argjson n "$#" '
    [inputs | if type != "object" or (.kind | type) != "string" then error("odd") else . end
        | {a: ., in: input_filename, of: (input_filename | sub("/[^/]*\\z"; "") | sub(".*/"; ""))}
        # A copy lies under the id of whoever made the record.
        | if .in | test("/ctx/koto/copies/[^/]*/[^/]*\\z") then .of = (.a.target | if type == "object" and (.id | type) == "string" then .id else error("odd") end) else . end]
    | if length != $n or (map(.in) | unique | length) != $n or .[-1].a.kind != "end" then error("odd") else .[:-1] end
    | [.[] | select(.a.kind == "settled-on-intent" or (.a.kind == "answer"
          and (.a.decider | if type == "object" and (.kind | type) == "string" then .kind != "session" else error("odd") end)))
        | if (.a.subject | type) != "object" or any(.a.subject.id, .a.subject.session; type != "string") then error("odd") else . end
        | "\(.of)/\(.a.subject.id) \(.a.subject.session) \(.a.time | if type == "string" and test("^[0-9TZ:.-]+\\z") then . else "?" end)"
        | if test("^[A-Za-z0-9-]{1,80}/[0-9]{12} [A-Za-z0-9_-][A-Za-z0-9._-]* [^ ]+\\z") then . else error("odd") end]
    | unique[], "."' "$@" && mv "$tmp/out" "$tmp/answered" || unsure "$what"
  sent_in readdressed "$asker" "$@"
  what="koto can't say whether a koto run that asked the owner something is gone"
  q=
  { true >"$tmp/list"; } 2>/dev/null || unsure "the temporary folder can't be written to"
  while IFS=' ' read -r q name _ && [ "$q" != . ]; do
    f=$sessions/$name/ctx/koto/decisions/${q#*/}
    [ -e "$f" ] || f=$f.json
    [ ! -e "$f" ] || printf '%s\n' "$f" >>"$tmp/list" || unsure "the temporary folder can't be written to"
  done <"$tmp/answered"
  [ "$q" = . ] || unsure "$what"
  printf '%s\n' "$last_one" >>"$tmp/list" || unsure "the temporary folder can't be written to"
  set -f
  IFS=$newline
  # shellcheck disable=SC2046 # one argument for each line
  set -- $(cat "$tmp/list")
  unset IFS
  set +f
  # Those whose question isn't in its run any more. Another run may have the name.
  # shellcheck disable=SC2016
  run jq -rn --argjson n "$#" --rawfile answered "$tmp/answered" --rawfile files "$tmp/list" '
    [inputs | {q: ., in: input_filename} | if .q.kind == "end" then . elif (.q | type) != "object" or (.q.session | type) != "object"
        or any(.q.kind, .q.id, .q.session.id; type != "string") then error("odd") else . end]
    | if length != $n or (map(.in) | sort) != ($files | split("\n") | map(select(. != "")) | sort) or .[-1].q.kind != "end" then error("odd") else .[:-1] end
    | map(.q | {key: "\(.session.id)/\(.id)", value: 1}) | from_entries as $here
    | ($answered | split("\n")[] | select(. != "" and . != ".") | select($here[split(" ")[0]] == null)), "."' "$@" &&
    mv "$tmp/out" "$tmp/gone" || unsure "$what"
  q=
  { IFS= read -r q <"$tmp/gone"; } 2>/dev/null || unsure "$what"
  if [ "$q" = . ]; then
    slow=
    return 0
  fi
  [ -n "$dispatcher" ] || unsure "$what"
  ask_koto decisions copies --in "$dispatcher" --child "anchor-$asker" --json || unsure "$what"
  # shellcheck disable=SC2016
  word jq -rs --arg d "$dispatcher" --rawfile gone "$tmp/gone" '
    if length != 1 then error("odd") else .[0] end
    | if type != "object" or .v != 1 or .session != $d or any(.accepted, .conflicting, .unlinked, .unread, .unreadable, .invalid, .missing; type != "array")
        or any(.conflicting, .unlinked, .unread, .unreadable, .invalid, .missing; . != [])
        or any(.accepted[]; type != "object" or (.source | IN("copy", "original") | not) or (.identity | type) != "string"
          or (.record | type) != "object" or (.record.kind | type) != "string"
          or (.record.kind == "escalate" and ((.record.subject | type) != "object" or (.record.subject.recipient | type) != "string"))) then error("odd") else . end
    | ($gone | split("\n") | map(split(" ")[0] // "")) as $gone
    | if any(.accepted[]; .source == "copy" and .record.kind == "escalate"
        and ((.record.subject.recipient | startswith("session:") | not) or (.identity | IN($gone[])))) then "gone" else "none" end' "$tmp/out" ||
    unsure "$what"
  [ "$out" = none ] || kept "a koto run that asked the owner something isn't here any more"
  in_transcripts "$asker"
  slow=
}

# in_transcripts ID: no transcript of the session or its helpers has the name or the
# id of a run in $tmp/gone. A name that's part of a longer one counts too. grep only
# says in which files it found one, and nothing of what's in them is kept.
in_transcripts() {
  what="the session's transcripts can't be searched for a koto run that asked the owner something"
  slow="$what: that took longer than $limit seconds"
  for f in "$HOME"/.claude/projects "$HOME"/.claude/projects/*/; do
    [ -r "$f" ] && [ -x "$f" ] || unsure "$what"
  done
  asker=$1
  set --
  for f in "$HOME"/.claude/projects/*/"$asker.jsonl"; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    [ -f "$f" ] && [ ! -L "$f" ] || unsure "$what"
    set -- "$@" "$f"
  done
  [ $# -gt 0 ] || unsure "$what"
  for f in "$HOME"/.claude/projects/*/"$asker"; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    [ -d "$f" ] && [ ! -L "$f" ] || unsure "$what"
    # grep would pass over anything else in there. Only the file that's always found may be
    # in the answer.
    run find "$f" "$last_one" \( ! -type f ! -type d -o -path "$last_one" \) -print && line "$tmp/out" &&
      [ "$out" = "$last_one" ] && [ ! -s "$tmp/err" ] || unsure "$what"
    set -- "$@" "$f"
  done
  # What to look for, in a file. The last file searched always has the last text, so
  # without its name in the answer the search wasn't whole.
  q=
  while IFS=' ' read -r q name _ && [ "$q" != . ]; do
    printf '%s\n%s\n' "$name" "${q%/*}" || break
  done <"$tmp/gone" >"$tmp/wanted"
  [ "$q" = . ] && lines_of "$last_one" >>"$tmp/wanted" || unsure "$what"
  run grep -rlF -f "$tmp/wanted" -- "$@" "$last_one" && [ ! -s "$tmp/err" ] || unsure "$what"
  q=
  { IFS= read -r q <"$tmp/out"; } 2>/dev/null || unsure "$what"
  [ "$q" = "$last_one" ] ||
    kept "its transcripts name a koto run that isn't here any more and in which the owner was asked something"
  unplaced=yes
}

# showable: the runs among $tmp/readers that no session on the never-searched list
# holds, so an answer in one of them may be shown. answers_to looks at the anchors.
showable() {
  while IFS= read -r name; do
    case $name in anchor-* | . | '') continue ;; esac
    held_by_never "$name" || printf '%s\n' "$name" || return 1
  done <"$tmp/readers"
}

# starter_runs ID: the anchor of the session that started this one and the runs that
# koto notes as held by it, in $tmp/held; the runs in that session's own instance, in
# $tmp/beside; and the runs that koto notes as held by the session ID, in $tmp/mine.
starter_runs() {
  { true >"$tmp/held" && true >"$tmp/beside" && true >"$tmp/mine"; } 2>/dev/null || unsure "the temporary folder can't be written to"
  [ -z "$dispatcher" ] || printf '%s\n' "$dispatcher" >"$tmp/held" || unsure "the temporary folder can't be written to"
  for f in "$sessions"/*/; do
    [ -d "$f" ] || unsure "it can't be read which session holds a koto run"
    f=${f}ctx/koto/links/held-by/
    [ -d "$f" ] || continue
    [ -r "$f" ] && [ -x "$f" ] || unsure "it can't be read which session holds a koto run"
    name=${f%/ctx/koto/links/held-by/}
    name=${name##*/}
    if [ -e "${f}anchor-$1" ] || [ -L "${f}anchor-$1" ]; then
      case $name in '' | .* | *[!A-Za-z0-9._-]*) unsure "a koto run that it holds has an unexpected name" ;; esac
      printf '%s\n' "$name" >>"$tmp/mine" || unsure "the temporary folder can't be written to"
    fi
    [ -n "$dispatcher" ] && { [ -e "$f$dispatcher" ] || [ -L "$f$dispatcher" ]; } || continue
    case $name in '' | .* | *[!A-Za-z0-9._-]*) unsure "a koto run of the session that started it has an unexpected name" ;; esac
    printf '%s\n' "$name" >>"$tmp/held" || unsure "the temporary folder can't be written to"
  done
  [ -n "$dispatcher" ] || return 0
  by=.niwa/sessions/${dispatcher#anchor-}.json
  [ -e "$by" ] || [ -L "$by" ] || return 0
  word jq -rs 'if length != 1 then error("odd") else .[0].instance_path end
    | if type == "string" and startswith("/") then . else error("odd") end' "$by" ||
    unsure "niwa's record of the session that started it can't be read"
  [ -d "$out" ] || return 0
  runs_in "$out" && mv "$tmp/out" "$tmp/its-list" &&
    names_in "$tmp/its-list" && mv "$tmp/out" "$tmp/beside" && [ "$(tail -n 1 "$tmp/beside")" = . ] ||
    unsure "koto can't list the runs of the session that started it"
}

# answers_to QUESTION ID: koto's history of one question. Stops if it's open, or if
# an answer of the owner's is unread; in the mode unread, prints that one instead.
# While the list of sessions that are never searched names one, that needs the answer
# to be in a run of the session or its starter that no session on it holds, or in the
# anchor of one not on it. What koto names there as unread keeps the session too. The
# modes over and last ask for this machine's copy, and koto names that in an entry of
# its own, which is expected then.
answers_to() {
  ask_koto decisions history "$1" && mv "$tmp/out" "$tmp/history" || unsure "koto can't say what became of a question it asked: $1"
  [ -n "$here" ] && here=true || here=false
  # shellcheck disable=SC2016
  run jq -crs --arg q "$1" --argjson here "$here" --arg nevers "$nevers" --arg named "$named" --arg d "$dispatcher" --rawfile readers "$tmp/readers" --rawfile showable "$tmp/showable" "$jq_time$jq_unread"'
    def odd: error("odd");
    def id: type == "string" and test("^[0-9]{12}\\z");
    def name: type == "string" and test("^[A-Za-z0-9_-][A-Za-z0-9._-]*\\z");
    def places: (.id | id) and (.session | name) and (.session_id | type == "string" and test("^[A-Za-z0-9-]{1,80}\\z")) and (.time | t | type == "number");
    def words: type | IN("string", "null");
    if length != 1 then odd else .[0] end
    | if type != "object" or .v != 1 or .identity != $q or (.open | type) != "boolean" or (.question | type) != "object"
        or (.addressees | type) != "array" or any(.addressees[]; type != "object" or (.kind | type) != "string")
        or (.entries | type) != "array" or any(.entries[]; type != "object"
          # Nothing is known about any other kind of entry.
          or (.entry | IN("raise", "answer", "pass-up", "attempt", "citing", "carried", "moot", "settled-on-intent", "unreadable") | not)) then odd else . end
    | unread_parts($here) as $u
    | [.entries[] | select(.entry == "answer")] as $answers
    | [.entries[] | select(.entry == "settled-on-intent")] as $settled
    | if any($answers[]; (places | not) or (.counted | type) != "boolean" or (.governs | type) != "boolean" or (.decider | type) != "object" or (.decider.kind | type) != "string"
          or any(.text, .option, .meaning; words | not))
        or any($settled[]; (places | not) or (.words | words | not))
        or ($settled | map([.session, .id]) | unique | length) != ($settled | length)
        or ($answers | map([.session, .id]) | unique | length) != ($answers | length)
        or ($answers | map([.session_id, .id]) | unique | length) != ($answers | length) then odd else . end
    | [$answers[] | select(.governs)] as $now
    | if .answer == null then (if $now != [] then odd else . end)
      elif ($now | length) != 1 or .open or .answer.id != $now[0].id or .answer.session != $now[0].session then odd else . end
    | [.entries[] | select(.entry == "citing")] as $citing
    | if any($citing[]; (.session | name | not) or (.cites | type) != "array" or any(.cites[]; type != "object" or (.session | name | not) or (.id | id | not)))
      then odd else . end
    | ($readers | split("\n")) as $readers | ($showable | split("\n")) as $showable | ($named | split(",")) as $named
    | [$citing[] | select(.session | IN($readers[])) | .cites[] | [.session, .id]] as $cited
    | if any($u[]; .part == "completion mark of the index of aimed records") then "index"
      elif $u != [] or any(.entries[]; .entry == "unreadable") then "unreadable"
      elif .open then "open"
      else
        (.question | [.label?, .question?, .text?, .problem?, .context?,
          (.options? | arrays[] | objects | "\(.label // ""): " + ([.description, .meaning, .reason] | map(strings | select(. != "")) | join("; ")))]) as $asked
        | ($nevers | split(" ") | map(select(. != "") | "anchor-" + .)) as $never
        | (($answers[] | select(.decider.kind != "session")), ($settled[] | {session, session_id, id, time, text: .words, governs: false})
          | select([.session, .id] | IN($cited[]) | not)
          | select("\(.session_id)/\(.id)" | IN($named[]) | not)
          # Whether the starter can mark it as seen: koto takes that for the answer of
          # a person, in effect, that is in the anchor of the starter or below it.
          | (.governs and .decider.kind == "person" and .reading == "verified"
            and (.session | IN($d, $readers[:($readers | index($d)) // 0][]))) as $mark
          | if $never == [] or (.session | IN($showable[]) or (startswith("anchor-") and (IN($never[]) | not)))
            then {session, session_id, id, time, text, option, meaning, question: $asked, mark: $mark} else "hidden" end),
        # Not the owner: only sessions were asked, and only sessions answered.
        if (.addressees | length) > 0 and all(.addressees[]; .kind == "session") and all($answers[]; .decider.kind == "session") and $settled == []
          then "session" else "owner" end
      end' "$tmp/history" || unsure "koto can't say what became of a question it asked: $1"
  asked=
  while IFS= read -r asked; do
    case $asked in "{"* | hidden) ;; *) break ;; esac
    [ "$asked" != hidden ] || unsure "$hidden"
    [ "$mode" = unread ] || unfinished "the owner answered a question it asked, and nobody has read that; finished.sh shows the answer"
    printf '%s\n' "$asked"
  done <"$tmp/out"
  case $mode:$asked in unread:*) ;; *:session | *:owner) stands "$1" "a question it asked" ;; esac
  case $asked in
  session) ;;
  owner) asked_owner=yes ;;
  open) unfinished "a question it asked is still open: $1" ;;
  index) unsure "koto's index of answers isn't marked complete" ;;
  unreadable) unsure "koto can't read all that belongs to a question it asked: $1" ;;
  *) unsure "koto can't say what became of a question it asked: $1" ;;
  esac
}

# --- Questions that it passed on, or that wait on it ---

# What the reason says about the looks on questions, once each was made: this after
# the last of them, and what no_questions adds. It stands last, because niwa cuts a
# long reason there.
found_none="; no open question found that it asked, passed on or was asked"
looked=

# passed_on ID: no question that the session passed on is open, and none that waits on
# it or on a run of its. koto is asked about each of them, and only about those. Comes
# after owner_answers, which looks at the questions it asked itself.
passed_on() {
  slow="looking at the questions that it passed on, or that wait on it, took longer than $limit seconds"
  what="koto's records of who a question is for can't all be read"
  # A run that has exactly that name counts as the one that's meant. One that may have
  # had it is looked at more closely.
  # shellcheck disable=SC2016
  run jq -nr --arg a "anchor-$1" --rawfile raised "$tmp/raised" --rawfile sent "$tmp/readdressed" --rawfile names "$tmp/run-names" \
    --rawfile asked "$tmp/questions" "$jq_plain"'
    def whole: if test("(^|\n)\\.\n\\z") then split("\n")[:-2] else error("odd") end;
    ($names | whole + [$a] | unique) as $own | ($asked | whole | map(split(" ")[0])) as $asked
    | ($raised | whole) + ($sent | whole) | map(split(" ") | {q: .[0], at: .[1], how: .[2], to: .[3]})
    | [.[] | select(.q | IN($asked[]) | not)
        | if .how | IN("stop", "passed", "back") then "\(.q) \(.how)"
          elif .how | IN("for", "from") | not then empty
          else (.to | sub("^[a-z]+:"; "")) as $to | .at as $at | "\(.q) \(.how)" as $q
            | if $to | IN($own[], $a[7:]) then $q
              else $own[] | select(startswith("anchor-") | not) | select(plain == ($to | plain)) | "\($q) \($at) \($to) \(.)" end end]
    | unique | sort_by(split(" ")[1] as $how | ["stop", "passed", "for", "from", "back"] | index($how)) | .[], "."' && mv "$tmp/out" "$tmp/sent" || unsure "$what"
  seen_questions=" "
  q=
  while IFS=' ' read -r q how_so at whom name && [ "$q" != . ]; do
    [ "$how_so" != stop ] || kept "koto has a record of its, or one that names it, of a kind that only a person can judge"
    case $seen_questions in *" $q "*) continue ;; esac
    [ -z "$name" ] || meant "$at" "$whom" "$name" || continue
    seen_questions="$seen_questions$q "
    case $how_so in
    passed) settled "$q" "a question it passed on" ;;
    from) settled "$q" "a question that waited on it" ;;
    back) settled "$q" "a withdrawn question" ;;
    *) settled "$q" "a question that waits on it" ;;
    esac
  done <"$tmp/sent"
  [ "$q" = . ] || unsure "$what"
  slow=
  looked=$found_none
}

# born RUN: when it began, in $out. Fails if there's no such run.
born() {
  f=$sessions/$1/koto-$1.state.jsonl
  [ -e "$f" ] || [ -L "$f" ] || return 1
  run head -n 1 "$f" && mv "$tmp/out" "$tmp/first" &&
    word jq -r 'if (.created_at | type) == "string" and (.created_at | test("^[0-9TZ:.-]+\\z")) then .created_at else error("odd") end' "$tmp/first" ||
    unsure "koto's log of a run that a question may wait on can't be read"
}
# meant TIME NAME RUN: a question from that TIME is for NAME, and RUN, whose name only
# begins like that, may be the one that's meant. It isn't when it began later, or when
# another run has exactly that name and is older than the question.
meant() {
  holder=
  ! born "$2" || holder=$out
  born "$3" || unsure "koto's log of a run that a question may wait on can't be read"
  # shellcheck disable=SC2016
  word jq -nr --arg at "$1" --arg holder "$holder" --arg run "$out" "$jq_time"'
    if ($holder != "" and ($holder | t) < ($at | t)) or ($run | t) > ($at | t) then "no" else "yes" end' ||
    unsure "koto's log of a run that a question may wait on can't be read"
  [ "$out" = yes ]
}

# settled QUESTION WHAT: it was answered, by whoever it was for in the end. WHAT is how
# the reason names it, and the question's id comes after that.
settled() {
  if ! ask_koto decisions history "$1"; then
    word jq -rs 'if length == 1 and (.[0] | type) == "object" and .[0].code == "decision_not_found" then "gone" else error("odd") end' "$tmp/out" ||
      unsure "koto can't say what became of $2: $1"
    answered_since "$1" "$2"
    return
  fi
  mv "$tmp/out" "$tmp/history" || unsure "the temporary folder can't be written to"
  [ -n "$here" ] && here=true || here=false
  # shellcheck disable=SC2016
  word jq -rs --arg q "$1" --argjson here "$here" "$jq_unread"'
    if length != 1 then error("odd") else .[0] end
    | if type != "object" or .v != 1 or .identity != $q or (.open | type) != "boolean"
        or any(.addressees, .entries; type != "array") or .addressees == [] or any(.addressees[], .entries[]; type != "object")
        or any(.addressees[]; .kind | IN("session", "anchor", "person") | not) then error("odd") else . end
    | unread_parts($here) as $u
    | [.entries[] | select(.entry == "answer" and .governs == true)] as $now
    | if $u != [] or any(.entries[]; .entry == "unreadable") then "unreadable"
      elif .open then "open"
      elif .closed_by == null and ($now | length) == 1 and $now[0].outcome == "answered" and $now[0].decider.kind == "session"
        and any(.addressees[]; .kind == "person") then "other"
      else "closed" end' "$tmp/history" || unsure "koto can't say what became of $2: $1"
  case $out in
  closed) stands "$1" "$2" ;;
  open) unfinished "$2 is still open: $1" ;;
  other) kept "$2 was for the owner, and somebody else answered it: $1" ;;
  *) unsure "koto can't read all that belongs to $2: $1" ;;
  esac
}

# stands QUESTION WHAT: the closed question in $tmp/history was answered, and the answer
# doesn't depend on anything else. Any other end keeps the session.
stands() {
  # shellcheck disable=SC2016
  word jq -r '[.entries[] | select(.entry == "answer" and .governs == true)] as $now
    | if .closed_by != null then "closed"
      elif ($now | length) != 1 or $now[0].counted != true or ($now[0].decider | type) != "object" or ($now[0].decider.kind | type) != "string" then error("odd")
      elif $now[0].outcome | IN("answered", "withdrawn", "settled") then $now[0].outcome else error("odd") end' "$tmp/history" ||
    unsure "koto can't say how $2 was closed: $1"
  case $out in
  answered) ;;
  settled) kept "$2 was settled by another decision: $1" ;;
  *) kept "$2 was closed without an answer: $1" ;;
  esac
}

# answered_since QUESTION WHAT: the run that asked isn't here any more, and koto itself
# still shows an answer of the owner's to exactly this question, checked and in effect.
# It's kept with the session in which the owner gave it.
answered_since() {
  for f in "$sessions"/*/ctx/koto/aimed/"${1%/*}"/[0-9]*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    case $f in *.lock) continue ;; esac
    # shellcheck disable=SC2016
    word jq -rs --arg d "${1#*/}" 'if length != 1 then error("odd") else .[0] end
      | if .kind == "answer" and .decider.kind == "person" and .target.decision == $d then "yes" else "no" end' "$f" ||
      unsure "koto's records of who a question is for can't all be read"
    [ "$out" = yes ] || continue
    name=${f%/ctx/koto/aimed/*}
    name=${name##*/}
    ask_koto decisions list "$name" --format v1 || unsure "koto can't say what became of $2: $1"
    # shellcheck disable=SC2016
    word jq -rs --arg s "$name" --arg q "$1" 'if length != 1 or .[0].v != 1 or .[0].session != $s or (.[0].decisions | type) != "array" then error("odd") else .[0] end
      | if any(.decisions[]; .decision.kind == "answer" and .decision.outcome == "answered" and .decision.decider.kind == "person"
          and "\(.decision.target.id)/\(.decision.target.decision)" == $q
          and .counted == true and .governs == true and .reading == "verified" and .status == "in-effect") then "yes" else "no" end' "$tmp/out" ||
      unsure "koto can't say what became of $2: $1"
    [ "$out" != yes ] || return 0
  done
  kept "the run that asked is gone, and koto shows no answer of the owner's to $2: $1"
}

# --- Whether its run stayed on this machine ---

# These two look at the runs whose names are in $tmp/all-names: the session's own and
# those of the session that started it.
elsewhere="a koto run of its, or of the session that started it, was continued on another machine"

# none_listed: the file with the runs that were continued on another machine names
# none of them. Without the file that isn't known. Nothing here ever writes it.
none_listed() {
  list=$HOME/.config/tsukumogami/runs-continued-elsewhere
  # shellcheck disable=SC2088  # printed like this
  shown="~/.config/tsukumogami/runs-continued-elsewhere"
  [ -f "$list" ] && [ ! -L "$list" ] && [ -r "$list" ] || unsure "$shown isn't a file this account can read"
  listed=
  n=0
  line=
  while IFS= read -r line; do
    n=$((n + 1))
    case $line in
    '' | '#'*) ;;
    [!A-Za-z0-9_-]* | *[!A-Za-z0-9._-]*) unsure "$shown can't be used: line $n isn't the name of a koto session" ;;
    *) listed="$listed $line" ;;
    esac
  done <"$list" || unsure "$shown isn't a file this account can read"
  [ -z "$line" ] || unsure "$shown can't be used: its last line has no line end, so it may be cut off"
  name=
  while IFS= read -r name && [ "$name" != . ]; do
    case "$listed " in *" $name "*) kept "$elsewhere, as $shown says" ;; esac
  done <"$tmp/all-names"
  [ "$name" = . ] || unsure "the temporary folder can't be written to"
}

# no_other_machine: their logs, and the files that koto keeps beside them, show no
# sign of another machine. A log that's missing or can't be read, or that doesn't
# say where the run began, keeps the session.
no_other_machine() {
  # The name koto gives this machine, as koto finds it.
  me=
  if run_koto env KOTO_SESSION_BACKEND=local koto config get machine.name; then
    line "$tmp/out" && me=$out
  elif [ "$rc" = 1 ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ]; then
    me='?'
  fi
  word uname -n || me=
  # shellcheck disable=SC2016
  [ -n "$me" ] && word jq -nr --arg set "$me" --arg env "${KOTO_MACHINE_NAME-}" --arg host "$out" '
    def valid: test("^[A-Za-z0-9._-]{1,64}\\z") and . != "unknown";
    if ($env | valid) then $env elif $set != "?" then (if ($set | valid) then $set else error("odd") end)
    else $host | split(".")[0] // "" | gsub("[^A-Za-z0-9._-]"; "-") | .[:64] | if IN("", "unknown") then "unknown-host" else . end end
    | {me: ., host: $host} | tojson' || unsure "koto can't say what this machine is called"
  me=$out
  { true >"$tmp/list" && true >"$tmp/beside-logs"; } 2>/dev/null || unsure "the temporary folder can't be written to"
  bad=0
  name=
  while IFS= read -r name && [ "$name" != . ]; do
    # Of a run that a session on the list of those never searched holds too, the log
    # is only read if the run is in the instance of this session or of its starter.
    if held_by_never "$name" && ! grep -Fqx -e "$name" "$tmp/run-names" "$tmp/beside" 2>/dev/null; then
      bad=$((bad + 1))
      continue
    fi
    f=$sessions/$name/koto-$name.state.jsonl
    if [ ! -f "$f" ] || [ -L "$f" ] || [ ! -r "$f" ]; then
      # While the list of those never searched names a session, they're counted.
      [ -n "$nevers" ] ||
        unsure "the log of the koto run $name can't be read, so it can't be told where it ran"
      bad=$((bad + 1))
      continue
    fi
    printf '%s\n' "$f" >>"$tmp/list" || unsure "the temporary folder can't be written to"
    f=${f%/*}/version.json
    if [ -e "$f" ] || [ -L "$f" ]; then
      printf '%s\n' "$f" >>"$tmp/beside-logs" || unsure "the temporary folder can't be written to"
    fi
  done <"$tmp/all-names"
  [ "$bad" = 0 ] || unsure "can't read koto's logs of some runs ($bad), so it can't be told where it ran; tell this machine's director"
  [ "$name" = . ] && printf '%s\n' "$last_one" >>"$tmp/list" && printf '%s\n' "$last_one" >>"$tmp/beside-logs" ||
    unsure "the temporary folder can't be written to"
  set -f
  IFS=$newline
  # shellcheck disable=SC2046 # one argument for each line
  set -- $(cat "$tmp/list")
  unset IFS
  set +f
  # shellcheck disable=SC2016
  word jq -nr --argjson n "$#" --argjson at "$me" '
    def where($here): if type != "string" or . == "" then "unknown" elif . == $here then null else "sign" end;
    reduce inputs as $e ({began: {}, sign: false};
      input_filename as $f
      | if ($e | type) != "object" or .whole then error("odd")
        elif $e == {kind: "end", type: "end"} then .whole = true
        elif $e.type == null then (if $e.schema_version == null then error("odd") else . end)
        else
          (if $e.type == "workflow_initialized" then $e.payload.machine | where($at.me)
           elif $e.type == "session_imported" then "sign"
           elif $e.type == "background_started" then $e.payload.machine | where($at.me)
           elif $e.type == "session_superseded" then $e.payload.actor.host | where($at.host)
           else null end) as $w
          | if $w == "sign" then .sign = true elif $w == "unknown" then .unknown = true else . end
          | if $e.type == "workflow_initialized" then .began[$f] = true else . end
        end)
    | if .whole != true then error("odd") elif .sign then "sign" elif .unknown or (.began | length) != $n - 1 then "unknown" else "none" end' "$@" ||
    unsure "koto's logs of its runs, or of the session that started it, can't be read"
  case $out in
  none) ;;
  sign) kept "$elsewhere, as koto's log shows" ;;
  *) unsure "koto's logs don't say on which machine all of its runs, or its starter's, began" ;;
  esac
  # The files beside the logs name the machine by an id, which is never printed.
  # They're only compared with each other.
  set -f
  IFS=$newline
  # shellcheck disable=SC2046 # one argument for each line
  set -- $(cat "$tmp/beside-logs")
  unset IFS
  set +f
  [ "$*" != "$last_one" ] || return 0
  # shellcheck disable=SC2016
  word jq -nr --argjson n "$#" '[inputs]
    | if length != $n or .[-1] != {kind: "end", type: "end"} then error("odd") else .[:-1] end
    | map(.machine_id | if type == "string" and . != "" then . else error("odd") end)
    | if unique | length == 1 then "same" else "other" end' "$@" ||
    unsure "a version.json of koto's, beside the log of a run, can't be read"
  [ "$out" = same ] || kept "$elsewhere, as koto's files beside the logs show"
}

# --- Open questions and pull requests: not in over mode ---

no_questions() {
  # The session's own questions are among these files, and this finds one that koto
  # can't read.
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
      [ -z "${FINISHED_LIST_UNREAD-}" ] || printf '%s\n' "$out" | tr -c '\n\40-\176' '?' 2>/dev/null >>"$FINISHED_LIST_UNREAD.fields"
      unsure "koto's list of open questions has a field that these scripts don't know: $out"
    fi
    unread '.[0] | objects | .unread | if type == "array" then .[] else values end' "koto can't list the open questions"
  }
  [ "$out" = 0 ] || unfinished "a question it raised, or one waiting on it, is still open"
  [ -z "$looked" ] || looked="$looked, and koto lists none"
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
# Any other remote, a second address and a branch that follows an address of its
# own keep the session. Read twice, because a list cut off at the end of a line
# looks whole.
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

# koto_is_new: nothing is removed by a koto older than this needs. A line in the
# switch file has to name the oldest koto; $oldest_koto counts when that's later.
# Asked last, so that finished-list.sh can tell which sessions only wait for this.
koto_is_new() {
  [ -n "$koto_needs" ] ||
    kept "finished, but nothing is removed until the switch file names the koto version this needs; docs/finished-sessions.md says which fixes it has to hold"
  ! older "$koto_needs" "$oldest_koto" || koto_needs=$oldest_koto
  run_koto koto version && line "$tmp/out" || unsure "koto's version can't be read"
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
    | length, (.[] | if (.session_id | type == "string" and test($u)) and (.instance | type == "string" and test("^[A-Za-z0-9_+-][A-Za-z0-9._+-]*\\z"))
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
    IFS= read -r unit_of || unsure "it isn't known what became of a session that it started"
    [ -n "$c" ] && [ -n "$unit_of" ] || unsure "it isn't known what became of a session that it started"
    ran=
    # The shell cuts it off itself, so nothing that an earlier write left over gets in between.
    short=${c%"${c#????????}"}
    [ "${#short}" = 8 ] || unsure "it isn't known what became of a session that it started"
    for f in "$HOME"/.claude/projects/*/"$c.jsonl"; do [ ! -f "$f" ] || ran=yes; done
    for f in ".niwa/sessions/$c.json" "$unit_of" "$HOME/.claude/jobs/$short"; do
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
  ! never_named "$id" || kept "$never names it"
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
        then .dispatch_id + " " + (.session_name // "" | if test("^[A-Za-z0-9._+-]*\\z") then . else error("odd") end)
      else error("odd") end' ".niwa/sessions/$id.json" || unsure "niwa's record of this session can't be read"
  case $out in
  person) kept "niwa's dispatch didn't start this session, so a person may have" ;;
  noparent) kept "no session is recorded as having started this one, so a person may have" ;;
  coordinator) kept "a director or manager is never removed automatically" ;;
  esac
  also_named=${out#* }
  by=${out%% *}
  # shellcheck disable=SC2016
  word jq -rs '.[0].parent_session_id' ".niwa/sessions/$id.json" || unsure "niwa's record of this session can't be read"
  never_starter "$out"
  out=$by
  launch=.niwa-launch/${out%% *}.json
  # shellcheck disable=SC2016
  word jq -rs --arg id "$id" '
    if length != 1 or .[0].schema != "niwa.launch/v1" or .[0].session_id != $id then error("odd") else .[0] end
    | (.session_name // "" | if test("^[A-Za-z0-9._+-]*\\z") then . else "" end) as $n
    | (if .attribution.kind == "person" then "person"
       elif .dispatch_role == "director" or .dispatch_role == "manager" then "coordinator"
       elif .attribution.kind != "agent" then "nobody"
       elif (.dispatch_role // "worker") != "worker" then "norole"
       else "worker" end) + " " + $n' "$launch" || unsure "niwa's record of how this session was started can't be read"
  sname=${out#* }
  names="$names $sname $also_named"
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
  # Without those words it's no clear no.
  0) { line "$tmp/out" && [ "$out" = "not needed" ]; } ||
    unsure "koto can't say whether a run in $3 has ended" ;;
  1) unfinished "$2" ;;
  *)
    pass_on "$tmp/out"
    unsure "koto can't say whether a run in $3 has ended"
    ;;
  esac
}

# runs_again: the mode runs. The answer has words of its own: it's no yes to a removal.
runs_again() {
  [ -n "$ids" ] || unsure "niwa named no session"
  for id in $ids; do ! never_named "$id" || kept "$never names it"; done
  not_needed "$inst" "one of its koto runs hasn't ended" "its instance"
  none_imported
  known "$tmp/run-names"
  none_copied
  for id in $ids; do
    none_elsewhere "$id"
    job_files "$id"
    not_needed "$job" "a koto run in its job folder hasn't ended" "its job folder"
    job_names
    known "$tmp/job-names"
  done
  finish 0 "no koto run needs it"
}
[ "$mode" != runs ] || runs_again

# check ID: returns only when nothing speaks against removing the session.
# How it was found finished is left in $how.
check() {
  id=$1
  if [ "$mode" = last ]; then
    messages_of "$id"
    printf '%s\n' "$there" >"$tmp/messages.$id" || unsure "the temporary folder can't be written to"
  fi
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

  looked=
  ended_runs=
  undecided=
  answered=
  dispatcher=
  named=
  confirmed=
  outside=
  as_of=
  worded=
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
  if [ "$mode" = last ]; then
    job_names
    cat "$tmp/job-names" 2>/dev/null >>"$tmp/jobs-names" ||
      unsure "the temporary folder can't be written to"
  fi
  nothing_mounted
  owner_answers "$id"
  passed_on "$id"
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

# not_kept ID: neither list names it. Reads niwa's records only, like who.
not_kept() {
  ! never_named "$1" || kept "$never names it"
  [ -n "$keeps" ] || return 0
  # shellcheck disable=SC2016
  word jq -rs --arg id "$1" --arg keeps "$keeps" --arg folder "${inst##*/}" --arg u "$uuid" '
    if length != 1 or (.[0] | type) != "object" or .[0].session_id != $id then error("odd") else .[0] end
    | ($keeps | split(" ") | map(select(. != ""))) as $keeps
    | if any($folder, .session_name, .instance_name; IN($keeps[])) then "kept"
      elif .dispatch_id | type == "string" and test($u) then .dispatch_id else "none" end' ".niwa/sessions/$1.json" ||
    unsure "niwa's record of this session can't be read"
  launch=.niwa-launch/$out.json
  if [ "$out" != kept ] && { [ -e "$launch" ] || [ -L "$launch" ]; }; then
    # shellcheck disable=SC2016
    word jq -rs --arg keeps "$keeps" '
      if length != 1 or (.[0] | type) != "object" then error("odd") else .[0].session_name end
      | if IN($keeps | split(" ")[] | select(. != "")) then "kept" else "none" end' "$launch" ||
      unsure "niwa's record of how this session was started can't be read"
  fi
  [ "$out" != kept ] || kept "this machine's keep list names it"
}

# show_unread ID: the mode unread. The word counts for nothing here.
show_unread() {
  [ "$(printf '%s\n' "$1" | grep -E "$uuid")" = "$1" ] || unsure "the session is named by something that isn't an id"
  dispatcher=anchor-${CLAUDE_CODE_SESSION_ID-}
  never_starter "${CLAUDE_CODE_SESSION_ID-}"
  named=
  confirmed=
  outside=
  as_of=${FINISHED_AS_OF-}
  not_kept "$1"
  # Another session of this instance may be on one of the lists.
  asker=$1
  if [ -n "$keeps$nevers" ]; then
    set -- .niwa/sessions/*.json
    # shellcheck disable=SC2016
    word jq -rs --arg p "$inst" --arg u "$uuid" --argjson n "$#" 'if length != $n or any(.[]; type != "object") then error("odd") else . end
      | [.[] | select(.instance_path | strings | rtrimstr("/") == $p) | .session_id | if type == "string" and test($u) then . else error("odd") end] | "ids: " + join(" ")' "$@" ||
      unsure "niwa's session records can't be read"
    for f in ${out#ids: }; do not_kept "$f"; done
  fi
  set -- "$asker"
  store_matches "$1"
  run_names
  owner_answers "$1"
  [ -n "$asked_owner$unplaced" ] || finish 0 "it never asked the owner"
  finish 0 "looked at all its questions"
}
[ "$mode" != unread ] || show_unread "$ids"

# --- The time one pass may take ---

# niwa asks about its stopped sessions one after the other, and a dispatch waits for
# all of them. So the looks of one pass share $pass_secs seconds. Only their own time
# counts, not what niwa does between them. A session that gets no turn is looked at
# in one of the next passes. Until every session has had one, those that were looked
# at repeat their answer, which takes nothing from the others. Then all of them are
# looked at afresh. One whose look took all the seconds goes behind the others. One that
# was called finished since its last look goes before them, once for each time. After a
# pass in which one did, there's a plain one, where nobody does.
#
# In $state: pass holds when the pass began, the seconds used so far, and whether the
# slow ones wait in it. missed and later say that a session got no turn, later for a
# slow one. answers/ holds what was said, began/ when each look began, and slow/ whose
# look took all the seconds. called/ holds those called finished that got no turn in
# this pass, and first/ those of the last one: until they had theirs, the others wait.
# favoured says that one of them had its turn, and plain that this is a plain pass.

# called_since: the session that started this one recorded it as finished after the
# last look began, or one of its koto requests was closed since. Only a record that
# names this very session counts, and none that's from the future.
called_since() {
  set -- ! -newer "$state/pass"
  [ ! -f "$state/began/$unit" ] || set -- "$@" -newer "$state/began/$unit"
  for id in $ids; do
    case $id in *[!0-9a-f-]*) return 1 ;; esac
    ! never_named "$id" || return 1
    run find "${KOTO_HOME:-$HOME/.koto}/requests/" -type f -name request.jsonl "$@" -exec grep -lF "$id" {} +
    mv "$tmp/out" "$tmp/files" || return 1
    while IFS= read -r file; do
      ! run jq -es 'any(.[]; .type? == "request.closed")' "$file" || return 0
    done <"$tmp/files"
    word jq -r '.parent_session_id | strings' ".niwa/sessions/$id.json" || return 1
    case $out in '' | *[!0-9a-f-]*) continue ;; esac
    ! never_named "$out" || continue
    run find "$sessions/anchor-$out/ctx/koto/decisions/" -type f "$@" -exec grep -lF "finished:$id" {} +
    [ ! -s "$tmp/out" ] || return 0
  done
  return 1
}

if [ "$mode" = over ]; then
  unit=${inst##*/}
  case $unit in
  '' | .* | *[!A-Za-z0-9._+-]*) unsure "the instance has an unexpected name" ;;
  esac
  since=
  used=
  behind=
  [ ! -f "$state/pass" ] || read -r since used behind 2>/dev/null <"$state/pass"
  now=$(date +%s)
  case $now in *[!0-9]*) unsure "the time can't be read" ;; ??????????) ;; *) unsure "the time can't be read" ;; esac
  case $since in *[!0-9]* | ???????????*) since= ;; esac
  case $used:$behind in [0-9]:yes | [0-9]:no) ;; *) since= ;; esac
  if [ -z "$since" ] || [ "$now" -lt "$since" ] || [ $((now - since)) -ge "$pass_gap" ]; then
    behind=yes
    if [ -n "$since" ] && [ ! -e "$state/missed" ]; then
      if [ -e "$state/later" ]; then behind=no; else rm -rf "$state/answers"; fi
    fi
    rm -rf "$state/missed" "$state/later" "$state/first" "$state/plain"
    mv "$state/favoured" "$state/plain" 2>/dev/null || mv "$state/called" "$state/first" 2>/dev/null
    since=$now
    used=0
    # What a run left behind that was killed before it could clean up.
    find "${tmp%/*}/" -maxdepth 1 -type d -name 'niwa-over.??????' -mmin +60 -exec rm -rf {} + 2>/dev/null
    { mkdir -p "$state/answers" "$state/began" "$state/slow" "$state/called" "$state/first" && note pass "$since $used $behind"; } 2>/dev/null ||
      unsure "the time a pass takes can't be noted"
    find "$state/" -type f -mtime +60 -exec rm -f {} + 2>/dev/null
  fi
  called=
  if [ ! -e "$state/slow/$unit" ] && called_since; then
    if [ -e "$state/plain" ]; then note "called/$unit" ""; else called=yes; fi
  fi
  rm -f "$state/first/$unit"
  if [ -f "$state/answers/$unit" ] && [ -z "$called" ]; then
    why=
    read -r why 2>/dev/null <"$state/answers/$unit"
    finish 2 "${why:-"couldn't check: its last answer can't be read"}"
  fi
  turn=missed
  [ ! -e "$state/slow/$unit" ] || turn=later
  wait=
  if [ -z "$called" ]; then
    [ "$turn$behind" != lateryes ] || wait=yes
    for f in "$state/first/"*; do [ ! -e "$f" ] || wait=yes; done
  fi
  if [ "$used" -ge "$pass_secs" ] || [ -n "$wait" ]; then
    no_turn
    unsure "the time for one pass was used up; it's looked at in one of the next"
  fi
  # Until the look ends, it counts as a slow one that used all the seconds. So one
  # that's killed takes the turn of the others in this pass only.
  limit=$((pass_secs - used))
  rm -f "$state/answers/$unit" "$state/called/$unit"
  [ -z "$called" ] || note favoured ""
  mv -f "$state/began/$unit" "$state/.began.$$" 2>/dev/null
  { note "began/$unit" "$now" && note "slow/$unit" "" && note pass "$since $pass_secs $behind"; } || unsure "the time a pass takes can't be noted"
  started=$(date +%s)
  case $started in *[!0-9]*) unsure "the time can't be read" ;; ??????????) ;; *) unsure "the time can't be read" ;; esac
  answering=yes
  watch
fi

how=
seen=
names=
# All of an instance's sessions first: one that the keep list names keeps the
# others too, before any of them is opened.
for id in $ids; do who "$id"; done
for id in $ids; do check "$id"; done
[ -n "$how" ] || unsure "niwa named no session"
koto_is_new
[ -z "$seen" ] || named
[ "$mode" != last ] || { nothing_new; hand_names; }
finish 0 "finished: $how$looked"
}
