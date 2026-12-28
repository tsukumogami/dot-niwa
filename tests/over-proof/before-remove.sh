#!/bin/sh
# .niwa/answers/before-remove.sh: the last look before niwa removes a session
# that over.sh called finished, and the copy of its notes.
#
# [session.before_remove] runs this for the step `reap`, once koto has said it
# doesn't need the path. Exit 0 lets niwa remove the instance; anything else
# keeps it, and the last line on standard output is the reason.
#
# It acts only on a session niwa marked because over.sh said so. A session a
# manager marked with `niwa retire`, and one whose session is already gone, go
# as they did before this script existed.
#
# For a session it does act on:
#
#   1. over.sh late asks everything again, open questions and pull requests
#      included. The first call in a pass does that for all the sessions that
#      are marked, side by side, because koto's shared store takes seconds to
#      answer and a dispatch waits for the pass.
#   2. Right before the removal, over.sh last asks once more what this machine's
#      own records can answer. Both have to say that the work is over. What others
#      can change meanwhile is noted before that look and compared at the very end:
#      the files beside the switch file, messages to the session, and koto's records.
#   3. The loose text files in the session's job folder, under tmp, are copied
#      to ~/.local/share/finished-session-notes/<session name>/, readable by
#      this account only. LEFT-OUT.txt there names what wasn't copied: links,
#      repositories, builds, binaries, large files, and whatever looks like
#      settings or a sign-in. A copy that fails, runs out of time or has too
#      much to copy keeps the session.
#   4. over.sh runs asks koto once more whether one of its runs needs the session,
#      because one can have been started, started again or copied meanwhile. The
#      comparison comes before that and once more after it, as the very last thing.
#
# docs/finished-sessions.md describes all of this.
# In braces, so that sh reads all of it first and a file cut off does nothing.
{
set -u
LC_ALL=C
export LC_ALL
PATH="$PATH:$HOME/.tsuku/tools/current:$HOME/.tsuku/bin"
umask 077

keep_secs=900      # how long a session kept here isn't asked about again
all_secs=18        # for everything here; niwa stops this script after 20
late_secs=20       # an answer of the late check counts this long, from the pass's start
last_secs=24       # this long after the first call of a pass nothing is begun any more.
                   # niwa's pass has 30, and over.sh had some of them before
look_secs=8        # for the first last look of a pass; any other has three
runs_secs=3        # the last question to koto has this long, and isn't begun if it couldn't
                   # be over by all_secs
look_end=17        # if that look gets more than three, it's over this long after this
                   # script began
pass_gap=35        # seconds after which a call belongs to a new pass
at_once=10         # how many sessions the late check looks at in one pass
max_file=1048576   # bytes in one file
max_total=52428800 # bytes in one session's copy
max_files=10000
started=$(date +%s)

keep() {
  printf '%s\n' "$1"
  exit 2
}

[ "${NIWA_REMOVE_STEP-}" = reap ] || exit 0
[ "${NIWA_REMOVE_SESSIONS_ENDED-}" != 1 ] || exit 0
inst=${NIWA_REMOVE_PATH-}
inst=${inst%/}
case $inst in /*) ;; *) keep "couldn't check: niwa named no instance" ;; esac
case $started in *[!0-9]*) keep "couldn't check: the time can't be read" ;; ??????????) ;; *) keep "couldn't check: the time can't be read" ;; esac
# A folder it can't look into would hide the mark. One that's gone is no reason
# to stop: an earlier removal was cut off, and niwa finishes it.
if [ -e "$inst" ] && [ ! -x "$inst" ] || { [ -e "$inst/.niwa" ] && [ ! -x "$inst/.niwa" ]; }; then
  keep "couldn't check: the instance's folder can't be read"
fi
mark=$inst/.niwa/retired.json
[ -e "$mark" ] || [ -L "$mark" ] || exit 0
command -v jq >/dev/null 2>&1 || keep "couldn't check: jq isn't installed, or niwa can't find it"
writer=$(jq -rs 'if length == 1 then .[0].marked_by.writer // "" else "" end' "$mark" 2>/dev/null)
case $writer in
retire) exit 0 ;;
over) ;;
*) keep "couldn't check: niwa's mark doesn't say what marked this session" ;;
esac

# --- Was it kept a moment ago? ---

# niwa asks about a marked session again in every pass, so before every
# `niwa dispatch`, and the late check takes seconds. So a session kept here
# stays kept for a while with the same reason. A yes is never remembered, and
# neither is a last look that wasn't finished in time: that found nothing.
unit=${inst##*/}
case $unit in
'' | .* | *[!A-Za-z0-9._+-]*) keep "couldn't check: the instance has an unexpected name" ;;
esac
memory=$HOME/.local/state/tsukumogami/kept-sessions
remember() {
  mkdir -p "$memory" 2>/dev/null && printf '%s\n%s\n' "$started" "$1" 2>/dev/null >"$memory/$unit"
}
if [ -f "$memory/$unit" ]; then
  when=
  why=
  { IFS= read -r when && IFS= read -r why; } 2>/dev/null <"$memory/$unit"
  case $when in
  '' | *[!0-9]* | ???????????*) ;;
  *)
    if [ -n "$why" ] && [ "$started" -ge "$when" ] && [ $((started - when)) -lt "$keep_secs" ]; then keep "$why"; fi
    ;;
  esac
fi

# --- What the late check said, asked once in a pass for all of them ---

# A pass is known by when it began and by niwa's process, which started this
# script. An answer from another pass is never used.
late=$memory/.late
# Whose longer look ran out of time. The first last look of a pass gets more time than
# the others, and one that always hangs mustn't have it every time. So each has it
# once before anybody has it again, or is put back three times at most.
behind=$memory/.behind
later() {
  printf '%s\n' "$unit" 2>/dev/null >>"$memory/.waiting"
  rm -f "$memory/$unit"
  keep "couldn't check: not checked, out of time; it's among the first in the next pass"
}
# in_order IDS: the same ids, in one order.
in_order() { printf '%s\n' $1 | sort | tr '\n' ' '; }

# ask_late UNIT PATH IDS: starts the late check. The answer is its own words and
# then a line with the pass, the exit status and the ids.
ask_late() {
  (
    NIWA_REMOVE_PATH=$2 NIWA_SESSION_IDS=$3 sh "${0%/*}/over.sh" late </dev/null >"$late/$1" 2>/dev/null
    printf '%s %s %s\n' "$pass" "$?" "$(in_order "$3")" >>"$late/$1"
  ) 2>/dev/null &
}
# choose UNIT PATH IDS: it's among those asked about.
choose() {
  printf '%s\n%s\n%s\n' "$1" "$2" "$3" 2>/dev/null >>"$late/.chosen"
  chosen="$chosen$1 "
  n=$((n + 1))
}

# kept_lately UNIT: it was kept a moment ago, so it isn't looked at again.
kept_lately() {
  when=
  [ ! -f "$memory/$1" ] || read -r when 2>/dev/null <"$memory/$1"
  case $when in '' | *[!0-9]* | ???????????*) return 1 ;; esac
  [ "$started" -ge "$when" ] && [ $((started - when)) -lt "$keep_secs" ]
}

# consider UNIT PATH IDS: chooses it unless there's a reason not to.
consider() {
  case $1 in '' | .* | *[!A-Za-z0-9._+-]*) return 0 ;; esac
  case $chosen in *" $1 "*) return 0 ;; esac
  [ "$n" -lt "$at_once" ] && [ -n "$3" ] && [ -f "$2/.niwa/retired.json" ] && ! kept_lately "$1" || return 0
  [ "$(jq -rs 'if length == 1 then .[0].marked_by.writer // "" else "" end' "$2/.niwa/retired.json" 2>/dev/null)" = over ] ||
    return 0
  choose "$1" "$2" "$3"
}

since=
from=
[ ! -f "$memory/.pass" ] || read -r since from 2>/dev/null <"$memory/.pass"
case $since in '' | *[!0-9]* | ???????????*) since=0 ;; esac
if [ "$from" != "$PPID" ] || [ "$started" -lt "$since" ] || [ $((started - since)) -ge "$pass_gap" ]; then
  since=$started
  pass=$since-$PPID
  # Somebody was put back, but nobody took the longer look instead.
  if [ -e "$late/.back" ] && [ ! -e "$late/.long" ]; then rm -rf "$behind"; fi
  { mkdir -p "$memory" && rm -rf "$late" && mkdir "$late" && echo "$since $PPID" >"$memory/.pass"; } 2>/dev/null ||
    keep "couldn't check: the time a pass takes can't be noted"
  # In place while this runs, for a run niwa has to stop.
  remember "not finished in time right before the removal, so it stays for now: the look was stopped"
  chosen=" "
  n=0
  choose "$unit" "$inst" "${NIWA_SESSION_IDS-}"
  # Then the ones that had no turn the last time, and then the others. When
  # niwa's records can't be read, it's only this one.
  waiting=" "
  if [ -f "$memory/.waiting" ]; then
    while IFS= read -r u; do waiting="$waiting$u "; done 2>/dev/null <"$memory/.waiting"
    rm -f "$memory/.waiting"
  fi
  if jq -rs 'map(select((.instance_path | type) == "string" and (.session_id | type) == "string"))
      | group_by(.instance_path) | .[] | [(.[0].instance_path | rtrimstr("/")), (map(.session_id) | join(" "))]
      | select(any(.[]; test("[[:cntrl:]]")) | not) | .[]' .niwa/sessions/*.json 2>/dev/null >"$late/.marked"; then
    while IFS= read -r path && IFS= read -r ids; do
      case $waiting in *" ${path##*/} "*) consider "${path##*/}" "$path" "$ids" ;; esac
    done <"$late/.marked"
    while IFS= read -r path && IFS= read -r ids; do
      consider "${path##*/}" "$path" "$ids"
    done <"$late/.marked"
  fi
  while IFS= read -r u && IFS= read -r path && IFS= read -r ids; do ask_late "$u" "$path" "$ids"; done 2>/dev/null <"$late/.chosen"
  wait
else
  pass=$since-$PPID
  [ $((started - since)) -lt "$late_secs" ] && [ -f "$late/$unit" ] || later
  remember "not finished in time right before the removal, so it stays for now: the look was stopped"
fi

# judge STATUS WORDS WHO: goes on only when they say that the work is over. A
# script that was cut off can end well too, but it doesn't say this.
judge() {
  why=$(printf '%s\n' "$2" | tail -n 1)
  case $1:$why in
  "0:finished: "*) return ;;
  0:*) why="couldn't check: $3 gave no answer" ;;
  *:) why="couldn't check: $3 gave no reason" ;;
  esac
  remember "$why"
  keep "$why"
}
answer=$(cat "$late/$unit" 2>/dev/null)
# The last line belongs to this pass and these ids, and only the line before it
# is the answer.
note=$(printf '%s\n' "$answer" | tail -n 1)
rc=${note#"$pass "}
rc=${rc%% *}
case $rc in
'' | *[!0-9]*) rc=none ;;
*) [ "$note" = "$pass $rc $(in_order "${NIWA_SESSION_IDS-}")" ] || rc=none ;;
esac
[ "$rc" != none ] || judge 0 "" "the late check"
judge "$rc" "$(printf '%s\n' "$answer" | sed '$d')" "the late check"

# others_first: another session that this pass still has to look at, and that the late
# check called finished, hasn't had the longer look yet.
others_first() {
  while IFS= read -r u && IFS= read -r path && IFS= read -r ids; do
    [ "$u" != "$unit" ] && [ ! -e "$behind/$u" ] && grep -q '^finished: ' "$late/$u" 2>/dev/null && return 0
  done 2>/dev/null <"$late/.chosen"
  return 1
}
# longer: this one has the longer look, as long as there's time. Noted before it begins.
longer() {
  [ ! -e "$late/.long" ] || return 1
  if [ -e "$behind/$unit" ]; then
    others_first || rm -rf "$behind"
    # One line for each time it was put back, after the first one. The fourth pass is
    # its own again, whatever the others do.
    if [ -e "$behind/$unit" ] && [ "$(wc -l <"$behind/$unit")" -le 3 ]; then
      echo "$started" >>"$behind/$unit" && echo "$unit" >"$late/.back"
      return 1
    fi
  fi
  now=$(date +%s)
  case $now in *[!0-9]*) return 1 ;; ??????????) ;; *) return 1 ;; esac
  [ "$now" -ge "$started" ] || return 1
  # Nor does it go on after the time when the pass begins nothing any more.
  left=$((look_end - (now - started)))
  [ $((last_secs - (now - since))) -ge "$left" ] || left=$((last_secs - (now - since)))
  [ "$left" -ge "$look_secs" ] || look_secs=$left
  [ "$look_secs" -gt 3 ] || return 1
  mkdir -p "$behind" && echo "$started" >"$behind/$unit" && echo "$unit" >"$late/.long"
}

# --- What others can change from here on ---

config=$HOME/.config/tsukumogami
sessions=${KOTO_HOME:-$HOME/.koto}/sessions
# told COMMAND...: what it says, and then a dot, both written by this shell. A program may
# end well although a full disk swallowed its words, and the shell doesn't.
told() { told=$("$@" && echo .) && [ "$told" != . ] && printf '%s\n' "$told"; }
# short_id ID: its first eight characters, which name its job folder, in $short. The shell
# cuts them off itself, so nothing that an earlier write left over gets in between.
short_id() {
  short=${1%"${1#????????}"}
  [ "${#short}" = 8 ]
}
# noted WHEN: what counts, as it is now, in files that begin with $late/.$$.WHEN. Fails
# if something can't be read. Of koto's records only the names: koto never changes one.
noted() {
  to=$late/.$$.$1
  for f in remove-finished-sessions sessions-never-searched runs-continued-elsewhere; do
    if [ ! -e "$config/$f" ] && [ ! -L "$config/$f" ]; then
      echo "not there"
    else
      told ls -nd "$config/$f" && { [ ! -s "$config/$f" ] || told cat "$config/$f"; } || return 1
    fi >"$to.$f" || return 1
  done
  for id in ${NIWA_SESSION_IDS-}; do
    # Without that list, or with the session on it, nothing of it is opened. The last
    # look then keeps it. The next line is a second safeguard that no test covers: the
    # loop above has just written that file.
    [ -r "$to.sessions-never-searched" ] || return 1
    # Any word of sed's or grep's beside the number means that it can't be read whole,
    # and a sed that failed without a word gets one here.
    named=$({ { sed 's/#.*//' "$to.sessions-never-searched" || echo "sed failed" >&2; } | grep -cF -e "$id" -e "not there"; } 2>&1)
    case $named in
    0) ;;
    '' | *[!0-9]*) return 1 ;;
    *) continue ;;
    esac
    short_id "$id" && told ls -nd "$HOME"/.claude/projects/*/"$id.jsonl" &&
      told jq -c '.inFlight.queued' "$HOME/.claude/jobs/$short/state.json" || return 1
  done >"$to.messages" || return 1
  printf '%s\n' "$sessions"/*/ctx/koto/aimed/*/* "$sessions"/*/ctx/koto/decisions/* >"$to.records"
}
# same WHAT: it's as it was, and both notes about it can be read.
same() {
  { cmp -s "$late/.$$.before.$1" "$late/.$$.after.$1" && a=$(cat "$late/.$$.before.$1" && echo .) && b=$(cat "$late/.$$.after.$1" && echo .) && [ "$a" = "$b" ]; } 2>/dev/null
}
# about_others: if something changed in koto's records, it's only new ones, none of them
# aimed at another record, and none that names the unit, one of its sessions or one of
# its koto runs, or can't be read. Otherwise the unit stays, and the next pass looks again.
# A short name may be part of another word, and then it stays too. The last look left the
# names in $late/.$$.names, and those of the runs also in $late/.$$.names.runs, which the
# last question reads. The number that koto gives a run it moves aside is taken off here as
# over.sh takes it off. Ends with 2 if it can't be told what changed: awk may end well
# although a full disk swallowed its answer, so the last line has to be a dot, which is no
# record's line. And only the word "others" says that a record isn't about the unit: that jq
# ended well doesn't show that it read it.
about_others() {
  awk 'NR == FNR { was[$0]; next } $0 in was { delete was[$0]; next } { print "> " $0 } END { for (n in was) print "< " n; print "." }' \
    "$late/.$$.before.records" "$late/.$$.after.records" >"$late/.$$.changes" 2>/dev/null || return 2
  line=
  while IFS= read -r line && [ "$line" != . ]; do
    case $line in
    "<"*'/*') continue ;; # there was none
    "> "*/ctx/koto/decisions/*) line=${line#"> "} ;;
    *) return 1 ;;
    esac
    # shellcheck disable=SC2016
    run=${line%/ctx/koto/decisions/*}
    about=$(jq -rs --arg run "${run##*/}" --arg its "$unit ${NIWA_SESSION_IDS-}" --rawfile names "$late/.$$.names" '
      if length == 1 and (.[0] | type == "object") and ($names | endswith("\n.\n"))
      and ((tojson + "\n" + $run | . + "\n" + gsub("(_r[0-9]+|~[0-9]+)+(?![A-Za-z0-9_-])"; "")) as $t | all(($its | splits(" +")), ($names | splits("\n"));
        . == "" or . == "." or (. as $n | $t | contains($n) | not)))
      then "others" else "the unit" end' "$line") && [ "$about" = others ] || return 1
  done <"$late/.$$.changes" >/dev/null 2>&1
  [ "$line" = . ] || return 2
}
# changed WHAT: this pass doesn't remove it. The next one looks again.
changed() {
  rm -f "$memory/$unit"
  keep "$1 right before the removal, so it stays for now; the next pass looks again"
}
unread="couldn't check: what others can change can't be read"
# still_so: nothing of it has changed since.
still_so() {
  { noted after; } 2>/dev/null || changed "$unread"
  # Another pass may have cleared them away.
  for f in remove-finished-sessions sessions-never-searched runs-continued-elsewhere messages records; do
    [ -r "$late/.$$.before.$f" ] || changed "$unread"
  done
  same remove-finished-sessions || changed "kept: the switch file changed"
  same sessions-never-searched || changed "kept: the list of sessions never searched changed"
  same runs-continued-elsewhere || changed "kept: the list of runs continued elsewhere changed"
  same messages || changed "not finished: a message or a turn came in"
  about_others
  case $? in
  0) ;;
  2) changed "$unread" ;;
  *) changed "kept: a record that may be about it was added or removed in koto" ;;
  esac
}
# Names from another look don't count.
{ noted before && echo >"$late/.$$.names" && echo >"$late/.$$.names.runs"; } 2>/dev/null
noted=$?
longer 2>/dev/null || look_secs=3

# Something may have been asked or written since.
answer=$(FINISHED_NAMES=$late/.$$.names sh "${0%/*}/over.sh" last "$look_secs" </dev/null 2>/dev/null)
rc=$?
why=$(printf '%s\n' "$answer" | tail -n 1)
case $rc:$why in
"2:not finished in time right before the removal, "*)
  rm -f "$memory/$unit"
  # Only one whose time ran out waits for the others, not one that something came in for.
  case $why in *"took longer than "*) ;; *) rm -f "$behind/$unit" ;; esac
  [ ! -e "$behind/$unit" ] || why="$why; the others go first next time"
  keep "$why"
  ;;
esac
rm -f "$behind/$unit"
judge "$rc" "$answer" "the last check"
[ "$noted" = 0 ] || changed "$unread"
# What it said about its looks on questions, which the last line here repeats.
looked=
case $why in *"; no open question "*) looked="; no open question ${why##*"; no open question "}" ;; esac

# --- The notes ---

part=
failed() {
  [ -z "$part" ] || rm -rf "$part"
  why="couldn't check: the session's notes couldn't be copied: $1"
  remember "$why"
  keep "$why"
}

store=$HOME/.local/share/finished-session-notes
files=0
total=0
queued=0
ended=
walked=0
seen=0

# skip REASON FILE: names a file or folder that wasn't copied.
skip() { printf '%s: %s\n' "$2" "$1" 2>/dev/null >>"$part/LEFT-OUT.txt" || failed "the disk may be full"; }

# whole_folder DIR: why a folder stays out as a whole, in $why.
whole_folder() {
  why=
  case ${1##*/} in
  .*) why="a hidden folder" ;;
  node_modules | target | build | dist | vendor | cache | Cache | __pycache__ | venv) why="a build or a cache" ;;
  esac
  [ -z "$why" ] || return 0
  if [ -e "$1/.git" ] || { [ -f "$1/HEAD" ] && [ -d "$1/objects" ]; }; then
    why="a repository"
  elif [ -e "$1/.claude" ] || [ -e "$1/.koto" ] || [ -e "$1/.niwa" ] || [ -e "$1/.config" ] || [ -e "$1/.ssh" ]; then
    why="a scratch home or workspace"
  fi
  [ -n "$why" ]
}

in_time() {
  now=$(date +%s)
  case $now in *[!0-9]*) failed "the time can't be read" ;; ??????????) ;; *) failed "the time can't be read" ;; esac
  [ "$now" -ge "$started" ] && [ $((now - started)) -lt "$all_secs" ] || failed "it took too long"
  if [ $((now - since)) -ge "$last_secs" ]; then
    rm -rf "$part"
    later
  fi
}

# sizes_of FILE...: each one's size, in $part/.sizes, one a line.
sizes_of() {
  wc -c "$@" 2>/dev/null >"$part/.sizes" || failed "a file can't be read, or the disk is full"
}
# whole: the block that read them came to its end. A list that can't be opened
# would leave the block out.
whole() {
  [ -n "$ended" ] || failed "a file can't be read, or the disk is full"
  ended=
}
# size_of: the next one of them.
size_of() {
  size=
  read -r size _ <&3
  case $size in '' | *[!0-9]*) failed "a file can't be read" ;; esac
}

# copy_files REL FILE...: copies some files of one folder. Each program is
# started once for all of them, because a session can have thousands of notes.
copy_files() {
  to=$part/tmp/$1
  rel=$1
  shift
  in_time
  sizes_of "$@"
  sum=0
  {
    for f in "$@"; do
      shift
      size_of
      if [ "$size" -gt "$max_file" ]; then
        skip "larger than $max_file bytes" "$rel${f##*/}"
      else
        set -- "$@" "$f"
        sum=$((sum + size))
      fi
    done
    ended=yes
  } 3<"$part/.sizes"
  whole
  [ $# != 0 ] || return 0
  if [ $((files + $#)) -gt "$max_files" ] || [ $((total + sum)) -gt "$max_total" ]; then
    failed "there are more than $max_files files or $max_total bytes"
  fi

  # A text file has no zero byte. Together they have none when nothing is lost
  # without them; otherwise each one is looked at.
  others=$(cat "$@" 2>/dev/null | tr -d '\000' 2>/dev/null | wc -c)
  others=${others##* }
  if [ "$others" != "$sum" ]; then
    in_time
    sizes_of "$@"
    {
      for f in "$@"; do
        shift
        size_of
        zeros=$(tr -dc '\000' 2>/dev/null <"$f" | wc -c)
        others=$(tr -d '\000' 2>/dev/null <"$f" | wc -c)
        zeros=${zeros##* }
        others=${others##* }
        case $zeros:$others in :* | *: | *[!0-9:]*) failed "a file can't be read" ;; esac
        [ $((zeros + others)) = "$size" ] || failed "a file can't be read"
        if [ "$zeros" != 0 ]; then
          skip "not a text file" "$rel${f##*/}"
          sum=$((sum - size))
        else
          set -- "$@" "$f"
        fi
      done
      ended=yes
    } 3<"$part/.sizes"
    whole
    [ $# != 0 ] || return 0
    in_time
  fi

  # How many lines of each look like a sign-in. /dev/null makes grep name the
  # file when it's only one. Any word of its own means that one can't be read whole.
  unread_note=$(grep -Eic -e 'gh[pousr]_[a-z0-9]{20}|github_pat_|sk-ant-|AKIA[A-Z0-9]{12}|PRIVATE KEY-----' \
    -e '(secret|token|password|access_key|api_key)[a-z_]*["'\'']?[[:blank:]]*[=:]["'\''[:blank:]]*[a-z0-9+/_-]{16}' \
    -e 'bearer[[:blank:]]+[a-z0-9._~+/=-]{16}' "$@" /dev/null 2>&1 >"$part/.sizes")
  case $?:$unread_note in 0: | 1:) ;; *) failed "a file can't be read" ;; esac
  {
    for f in "$@"; do
      shift
      hits=
      IFS= read -r hits <&3
      case $hits in
      "$f:0") set -- "$@" "$f" ;;
      "$f:"[1-9]*) skip "seems to hold a sign-in" "$rel${f##*/}" ;;
      *) failed "a file can't be read" ;;
      esac
    done
    IFS= read -r hits <&3
    [ "$hits" = "/dev/null:0" ] || failed "a file can't be read"
    ended=yes
  } 3<"$part/.sizes"
  whole
  [ $# != 0 ] || return 0

  mkdir -p "$to" 2>/dev/null || failed "the disk may be full"
  cp "$@" "$to" 2>/dev/null || failed "a file can't be read, or the disk is full"
  # Each copy has to be as large as its file.
  sizes_of "$@"
  mv "$part/.sizes" "$part/.wanted" 2>/dev/null || failed "the disk may be full"
  files=$((files + $#))
  for f in "$@"; do
    shift
    set -- "$@" "$to${f##*/}"
  done
  sizes_of "$@"
  [ -r "$part/.wanted" ] || failed "a file can't be read, or the disk is full"
  {
    for f in "$@"; do
      size_of
      wanted=
      read -r wanted _ <&4
      [ "$size" = "$wanted" ] || failed "a file can't be read, or the disk is full"
      total=$((total + size))
    done
    ended=yes
  } 3<"$part/.sizes" 4<"$part/.wanted"
  whole
}

# copy_folder DIR REL: copies the loose text files of DIR, REL being its path
# in the copy, "" or ending in a slash. Folders to go into are added to $queue.
copy_folder() {
  dir=$1
  under=$2
  set --
  for f in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
    seen=$((seen + 1))
    [ $((seen % 200)) != 0 ] || in_time
    base=${f##*/}
    rel=$under$base
    case $rel in
    *[[:cntrl:]]*) failed "a file has a line break or the like in its name" ;;
    esac
    if [ -L "$f" ]; then
      skip "a link" "$rel"
      continue
    fi
    [ -e "$f" ] || continue
    if [ -d "$f" ]; then
      if whole_folder "$f"; then
        skip "$why" "$rel/"
      else
        { [ -r "$f" ] && [ -x "$f" ]; } || failed "a folder can't be read"
        printf '%s\n' "$rel" 2>/dev/null >>"$queue" || failed "the disk may be full"
        queued=$((queued + 1))
      fi
      continue
    fi
    [ -f "$f" ] || {
      skip "not a plain file" "$rel"
      continue
    }
    case $base in
    .* | *.env | *.env.* | env | *[Ss]ettings* | *[Cc]redential* | *[Ss]ecret* | *[Tt]oken* | *[Pp]assword* | *[Cc]ookie* | auth.* | \
      hosts.yml | id_rsa* | id_ed25519* | id_ecdsa* | *.key | *.pem | *.p12 | *.pfx)
      skip "may hold settings or a sign-in" "$rel"
      continue
      ;;
    esac
    [ -r "$f" ] || failed "a file can't be read"
    set -- "$@" "$f"
    if [ $# = 100 ]; then
      copy_files "$under" "$@"
      set --
    fi
  done
  [ $# = 0 ] || copy_files "$under" "$@"
}

# held PLACE: the finished copy at PLACE has each file of the new one, unchanged.
# diff has to say so for every file. It may have more files than the new one:
# a removal that broke off can have deleted some of the notes since.
held() {
  same=$(LC_ALL=C diff -rqs "$part" "$1" 2>/dev/null | LC_ALL=C grep -c '^Files .* are identical$')
  [ "$same" = "$((files - before + 1))" ]
}

for id in ${NIWA_SESSION_IDS-}; do
  before=$files
  short_id "$id" || failed "its id is too short to name its job folder"
  job=$HOME/.claude/jobs/$short
  if [ ! -e "$job" ] && [ ! -L "$job" ]; then continue; fi
  [ -d "$job" ] && [ ! -L "$job" ] || failed "the job folder isn't a folder"
  [ "$(jq -r '.sessionId // ""' "$job/state.json" 2>/dev/null)" = "$id" ] ||
    failed "the job folder doesn't say it's this session's"
  if [ ! -e "$job/tmp" ] && [ ! -L "$job/tmp" ]; then continue; fi
  [ -d "$job/tmp" ] && [ ! -L "$job/tmp" ] && [ -r "$job/tmp" ] && [ -x "$job/tmp" ] ||
    failed "the job folder's tmp can't be read"

  name=$(jq -r '(.session_name // .instance_name // "") + ":"' ".niwa/sessions/$id.json" 2>/dev/null)
  case $name in *:) name=${name%:} ;; *) name= ;; esac
  case $name in '' | .* | *[!A-Za-z0-9._+-]*) failed "the session's name isn't recorded" ;; esac
  first="Notes of session $id"

  if ! { mkdir -p "$store" && chmod 700 "$store"; } 2>/dev/null; then failed "the folder for them can't be made"; fi
  part=$store/.part-$id
  rm -rf "$part" 2>/dev/null
  mkdir "$part" 2>/dev/null || {
    part=
    failed "the folder for them can't be made"
  }
  {
    echo "$first"
    echo
    echo "Left out of this copy, with the reason. A folder is named once, without what's in it."
    echo
  } 2>/dev/null >"$part/LEFT-OUT.txt" || failed "the disk may be full"
  queue=$part/.queue
  true 2>/dev/null >"$queue" || failed "the disk may be full"
  copy_folder "$job/tmp" ""
  # The queue grows while it's read, so folders inside folders get their turn.
  while IFS= read -r next; do
    walked=$((walked + 1))
    copy_folder "$job/tmp/$next" "$next/"
  done <"$queue"
  [ "$walked" = "$queued" ] || failed "not every folder was looked at"
  in_time
  rm -f "$queue" "$part/.sizes" "$part/.wanted" 2>/dev/null || failed "the copy can't be put in its place"
  # Only a whole copy gets a name: the session's, or with its id added if that's
  # taken. A copy that's there already is never changed or replaced. If it's
  # this session's own and holds the same, it counts, and the new one goes.
  for place in "$name" "$name-$short" "$name-$short-2" "$name-$short-3" "$name-$short-4" "$name-$short-5" ""; do
    [ -n "$place" ] || failed "there are too many copies already"
    place=$store/$place
    if [ ! -e "$place" ] && [ ! -L "$place" ]; then break; fi
    in_time
    if [ ! -L "$place" ] && [ "$(head -n 1 "$place/LEFT-OUT.txt" 2>/dev/null)" = "$first" ] && held "$place"; then
      rm -rf "$part" 2>/dev/null
      part=
      break
    fi
  done
  in_time
  [ -n "$part" ] || continue
  mv "$part" "$place" 2>/dev/null || failed "the copy can't be put in its place"
  # Another session's copy got there a moment before, so mv put this one inside.
  if [ -e "$place/${part##*/}" ]; then
    rm -rf "${place:?}/${part##*/}"
    failed "the copy can't be put in its place"
  fi
  [ "$(head -n 1 "$place/LEFT-OUT.txt" 2>/dev/null)" = "$first" ] || failed "the copy can't be put in its place"
  part=
done

# --- Once more, right before the removal ---

still_so
in_time
if [ $((now - started)) -ge $((all_secs - runs_secs)) ]; then
  why="not finished in time right before the removal, so it stays for now: there was no time left to ask koto again"
  remember "$why"
  keep "$why"
fi
answer=$(FINISHED_NAMES=$late/.$$.names sh "${0%/*}/over.sh" runs </dev/null 2>/dev/null)
rc=$?
why=$(printf '%s\n' "$answer" | tail -n 1)
case $rc:$why in
"0:no koto run needs it") ;;
*)
  case $rc:$why in 0:* | *:) why="couldn't check: the last question about its koto runs got no answer" ;; esac
  rm -f "${memory:?}/${unit:?}"
  keep "$why"
  ;;
esac
still_so
rm -f "$memory/$unit"
echo "finished: checked again, and $files of its notes copied$looked"
}
