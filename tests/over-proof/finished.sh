#!/bin/sh
# .niwa/answers/finished.sh [--keep|--undo] <session name or id>
# .niwa/answers/finished.sh --as-of <time> [--read <ids>] --no-unread-answers-outside --stayed-on-this-machine <session name or id>
#
# For a session that dispatched another one: records that the other one's work
# is finished; or, with --keep, that it's to stay although it looks finished,
# because more work is coming; or, with --undo, takes back whichever of the two
# is recorded. Each is a decision in the caller's own koto anchor, which over.sh
# reads. It removes nothing, and "finished" isn't enough for a removal by
# itself: docs/finished-sessions.md says what else has to hold.
#
# For a session that ever asked the owner something, "finished" takes two steps.
# The first records nothing: it shows each answer of the owner's that counts as
# unread, and prints the command for the second. That one names the answers that
# were read, by their ids, and confirms that the session's run stayed on this
# machine, and that no run it made outside its own folders has an open question to
# the owner or an unread answer. It names the time at which the first step began too:
# the word covers no answer that's later. All of it is recorded with the word and is
# good for that word only. The answers aren't shown when this machine's keep list or
# its list of sessions that are never searched names the session or another one of its
# instance, and it stays. They aren't either once its instance is gone, because
# nothing is left to remove.
#
# While the second of those lists names any session, koto's own error messages aren't
# shown: they can quote a record.
#
# --keep wins until --undo, or until the same session says "finished" later. A
# message to the kept session doesn't end it.
# In braces, so that sh reads all of it first and a file cut off does nothing.
{
set -u
LC_ALL=C
export LC_ALL

# koto_said: koto's and jq's own words so far, if they're shown. They can quote
# anything, so only plain characters of them reach the terminal.
said=
shown=
koto_said() {
  [ -n "$said" ] || return 0
  [ -z "$shown" ] || tr -c '\n\40-\176' '?' <"$said" >&2
  rm -f "$said"
  said=
}
stop() {
  koto_said
  printf 'finished.sh: %s\n' "$1" >&2
  exit 1
}

say=finished
case ${1-} in
--keep)
  say=keep
  shift
  ;;
--undo)
  say=
  shift
  ;;
esac
read=
stayed=
outside=
as_of=
while [ "$say" = finished ] && [ $# -gt 1 ]; do
  case $1 in
  --read)
    read=$2
    shift
    ;;
  --as-of)
    as_of=$2
    shift
    ;;
  --stayed-on-this-machine) stayed=yes ;;
  --no-unread-answers-outside) outside=yes ;;
  *) break ;;
  esac
  shift
done
[ $# = 1 ] && [ -n "$1" ] && [ "${1#--}" = "$1" ] || stop "usage: sh finished.sh [--keep|--undo] <session name or id>, or with the options that it prints"
cd "${0%/*}/../.." 2>/dev/null && [ -d .niwa/sessions ] || stop "niwa's session records aren't beside this script"
for tool in jq koto; do command -v "$tool" >/dev/null 2>&1 || stop "$tool isn't installed"; done

# Where koto's own words go, as 3.
nevers=$HOME/.config/tsukumogami/sessions-never-searched
shown=
if [ -f "$nevers" ] && [ -r "$nevers" ]; then
  # grep may say that it can't read all of it, and still end with 1.
  grep_said=$(grep -Eqv '^[[:space:]]*(#.*)?$' "$nevers" 2>&1)
  [ $? != 1 ] || [ -n "$grep_said" ] || shown=yes
fi
said=$(mktemp "${TMPDIR:-/tmp}/finished.XXXXXX" 2>/dev/null) && [ -n "$said" ] || stop "no temporary file could be made"
trap koto_said EXIT
trap 'exit 1' HUP INT TERM
exec 3>"$said" || stop "the temporary file can't be written to"

# whole_log RUN: its koto log ends in a line end, or isn't there. Only the last byte
# is read. A log may just be being written, so there's a second look.
whole_log() {
  log=${KOTO_HOME:-$HOME/.koto}/sessions/$1/koto-$1.state.jsonl
  for wait in 0.3 ''; do
    [ -e "$log" ] || return 0
    if [ -f "$log" ] && [ -r "$log" ]; then
      [ -s "$log" ] || return 0
      # A line end counts as one line, and any other byte as none.
      ends=$(tail -c 1 "$log" 2>/dev/null | wc -l) || ends=0
      [ "$((ends))" != 1 ] || return 0
    fi
    [ -z "$wait" ] || sleep "$wait"
  done
  stop "$half"
}
half="a koto log that this needs ends in half a line or can't be read, so koto isn't asked anything more. Run no other koto command on this session or the one that started it, and tell this machine's director"
# ask_koto ...: koto, unless it says that a log ends in half a line. Then it has
# answered nothing, whatever its status.
ask_koto() {
  koto "$@" 2>&3
  koto_rc=$?
  grep_said=$(grep -E 'truncated final line|failed to parse last event line' "$said" 2>&1 >/dev/null)
  [ $? = 1 ] && [ -z "$grep_said" ] || return 9
  return "$koto_rc"
}
# refused REASON: koto didn't do it. Half a line in a log is a reason of its own.
refused() {
  [ "$koto_status" != 9 ] || stop "$1: $half"
  stop "$1"
}

# Names go to the terminal and into the commands to copy only when they're plain.
# Otherwise the session's id does, and no command is printed without a proper one.
plain() { case $1 in '' | -* | *[!A-Za-z0-9._+-]*) return 1 ;; esac; }
who=$1
plain "$who" && what="called $who" || what="of that name"
set -- .niwa/sessions/*.json
# shellcheck disable=SC2016
id=$(jq -rs --arg n "$who" --argjson count "$#" 'if length != $count or any(.[]; type != "object") then error("odd") else .[] end | select(.session_id == $n or .session_name == $n or .instance_name == $n) | .session_id' \
  "$@") || stop "niwa's session records can't be read"
[ -n "$id" ] || stop "no session here is $what"
[ "$(printf '%s\n' "$id" | wc -l)" -eq 1 ] || stop "more than one session here is $what; give its id"
plain "$id" || stop "niwa's record of that session has no proper id, so nothing is recorded and no command is printed"
plain "$who" || who=$id

# The keep list knows names, not ids, and the folder's name is one that only this
# session has.
listed=$who
if [ "$who" = "$id" ]; then
  listed=$(jq -r '.instance_path | rtrimstr("/") | split("/") | last | select(test("^[A-Za-z0-9._+-]+\\z"))' ".niwa/sessions/$id.json") &&
    [ -n "$listed" ] || stop "niwa's record of $who can't be read"
fi

whole_log "anchor-$id"
case ${CLAUDE_CODE_SESSION_ID-} in '' | *[!A-Za-z0-9-]*) ;; *) whole_log "anchor-$CLAUDE_CODE_SESSION_ID" ;; esac
origin=$(ask_koto session origin "anchor-$id")
koto_status=$?
[ "$koto_status" = 0 ] || refused "koto can't say which session started $who"
dispatcher=$(printf '%s' "$origin" | jq -r '.origin | select(.state == "dispatched") | .dispatcher // empty' 2>&3)
[ -n "$dispatcher" ] || stop "koto has no record of which session started $who"
[ "$dispatcher" = "anchor-${CLAUDE_CODE_SESSION_ID-}" ] ||
  stop "only the session that started $who can say this, and this isn't it"

# recorded: the ids of the words in effect, in $words; the one that counts,
# "finished", "keep" or nothing, in $counts; and in $whole whether koto could
# read every record. It lists a damaged one as "unreadable". Fails too if there's a
# word that counts and no id, or an id and none that counts: then one of them got lost.
# In $words each "finished" comes before the first "keep", whatever koto's order is. They're
# taken back in this order, and if that stops halfway, no "finished" is left without its "keep".
recorded() {
  words=
  counts=
  whole=
  list=$(ask_koto decisions list "$dispatcher" --format v1 --kind judgment)
  koto_status=$?
  [ "$koto_status" = 0 ] || return 1
  # shellcheck disable=SC2016
  list=$(printf '%s' "$list" | jq -rs --arg d "$dispatcher" --arg w "$id" '
    if length != 1 or .[0].session != $d or (.[0].decisions | type) != "array" then error("odd") else .[0].decisions end
    | all(.[]; (.status | type) == "string" and .status != "unreadable" and (.decision | type) == "object") as $whole
    | [.[] | select(.status == "in-effect") | .decision | objects | select(.kind == "judgment" and .outcome == "settled")
        | .subject.what as $s | select($s == "finished:" + $w or $s == "keep:" + $w)
        | {id, keep: ($s == "keep:" + $w), t: (.time | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)}]
    | (map(select(.keep)) | max_by(.t)) as $k | (map(select(.keep | not)) | max_by(.t)) as $f
    | "whole=\($whole)",
      "counts=" + (if $k != null and ($f == null or $k.t >= $f.t) then "keep" elif $f != null then "finished" else "" end),
      "words=" + (sort_by(.keep) | map(.id) | if any(.[]; test("^[A-Za-z0-9-]+\\z") | not) then error("odd") else join(" ") end),
      "end"' 2>&3) || return 1
  whole=$(printf '%s\n' "$list" | sed -n 's/^whole=//p')
  counts=$(printf '%s\n' "$list" | sed -n 's/^counts=//p')
  words=$(printf '%s\n' "$list" | sed -n 's/^words=//p')
  [ "$(printf '%s\n' "$list" | tail -n 1)" = end ] && [ -n "$whole" ] && [ "${counts:+x}" = "${words:+x}" ]
}

# show_answers: what the session asked and what the owner answered, from the lines
# of JSON in $answers. All of it is somebody's text, so it's printed as data: each
# line is marked, and characters that a terminal would act on are printed as their
# numbers. It's shown in full, because whoever confirms has to have seen all of it: a dot
# at the end says that nothing is missing, and that these are the answers of $open.
show_answers() {
  # shellcheck disable=SC2016
  printf '%s\n' "$answers" | jq -rs --arg ids "$open" '
    def hex: if . < 16 then "0123456789ABCDEF"[.:. + 1] else (. / 16 | floor | hex) + (. % 16 | hex) end;
    def lines: gsub("\r\n?"; "\n") | gsub("\n{2,}"; "\n") | split("\n")
      | map(gsub("\t"; " ") | gsub("(?<c>[\\p{C}\\p{Zl}\\p{Zp}])"; "<U+\(.c | explode[0] | hex)>"));
    def shown: map(strings | select(. != "")) | if . == [] then "    (no text)" else .[] | lines[] | "    | " + . end;
    (.[] | "", "The owner'"'"'s answer \(.session_id)/\(.id), which counts as unread.",
      "  The question:", (.question | shown),
      "  The answer:", ([.option, .meaning, .text] | shown)),
    if (map("\(.session_id)/\(.id)") | sort | join(",")) == $ids then "." else error("odd") end' 2>&3
}

# without_dot TEXT: TEXT without its last line, which has to be a dot. A text that was cut
# off has none, and in the owner's words every line is marked.
nl='
'
without_dot() { case $1 in .) ;; *"$nl.") printf '%s\n' "${1%"$nl."}" ;; *) return 1 ;; esac; }

# is_time TIME: it's a UTC time as this script prints it, and it isn't in the future.
is_time() {
  # shellcheck disable=SC2016
  jq -ne --arg t "$1" '($t | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z")) and ($t | fromdateiso8601 | . <= now and todateiso8601 == $t)' >/dev/null 2>&1
}

# ask_first: the first step, and the check of what the second one was given. Sets
# $evidence to what goes into the word, or stops with nothing recorded.
ask_first() {
  look=$(NIWA_REMOVE_PATH=$1 NIWA_SESSION_IDS=$id FINISHED_AS_OF=$as_of sh .niwa/answers/over.sh unread </dev/null 2>/dev/null)
  rc=$?
  last=$(printf '%s\n' "$look" | tail -n 1)
  # Cut off, it may end with half of an answer, which isn't a reason.
  case $last in "it never asked the owner" | "looked at all its questions" | "not finished: "* | "couldn't check: "* | "kept: "*) ;; *) last= ;; esac
  answers=$(printf '%s\n' "$look" | sed '$d')
  [ "$rc:$last" != "0:it never asked the owner" ] || [ -n "$answers" ] || return 0
  case "$rc:$last" in
  "2:kept: this machine's keep list names it") by="this machine's keep list" ;;
  "2:kept: ~/.config/tsukumogami/sessions-never-searched names it") by="this machine's list of sessions that are never searched" ;;
  *) by= ;;
  esac
  if [ -n "$by" ] && [ -z "$answers" ]; then
    [ -z "$given" ] || stop "nothing is recorded: $by names $who or another session of its instance, so its answers aren't shown, and nobody can say here that they were read"
    echo "$by names $who or another session of its instance, so it stays, and what the owner may have answered isn't shown."
    return 0
  fi
  if [ -n "$answers" ]; then
    # In the commands below there are only ids and names of koto sessions.
    open=$(printf '%s\n' "$answers" | jq -rs 'map("\(.session_id)/\(.id)" | if test("^[A-Za-z0-9-]{1,80}/[0-9]{12}\\z") then . else error("odd") end) | sort | join(",")' 2>&3) &&
      marks=$(printf '%s\n' "$answers" | jq -rs --arg d "$dispatcher" '(.[] | select(.mark) | "\(.session):\(.id)"
        | if test("^[A-Za-z0-9_-][A-Za-z0-9._-]*:[0-9]{12}\\z") and ($d | test("^anchor-[A-Za-z0-9-]+\\z")) then "  shirabe question seen \(.) --in \($d)" else error("odd") end), "."' 2>&3) &&
      marks=$(without_dot "$marks") ||
      stop "the ids of the owner's answers can't be read, so nothing is recorded and no command is printed"
    show=$(show_answers) && show=$(without_dot "$show") || stop "the owner's answers can't be shown, so nothing is recorded"
  else
    show=
    open=
    marks=
  fi
  case "$rc:$last" in
  "0:looked at all its questions" | "0:it never asked the owner") ;;
  *)
    [ -z "$show" ] || printf '%s\n' "$show" ""
    case $last in
    "kept: a koto run that asked the owner something isn't here any more") what="a koto run in which $who asked the owner something isn't here any more" ;;
    "kept: its transcripts name a koto run that isn't here any more"*) what="the transcripts of $who name a koto run that isn't here any more and in which the owner was asked something" ;;
    *) what= ;;
    esac
    [ -z "$what" ] || stop "nothing is recorded: $what, so the answer can't be shown. It stays until somebody has read that answer and removes it by hand"
    stop "nothing is recorded, because of what over.sh says: ${last:-nothing at all}"
    ;;
  esac
  # Those that were marked in between aren't unread any more, so only the ones that
  # still are have to be among the ids given, and only they are recorded.
  # shellcheck disable=SC2016
  left=$(jq -nr --arg open "$open" --arg given "$read" '($open | split(",")) - ($given | split(",")) | length') || left=
  case $left in '' | *[!0-9]*) stop "the ids can't be read, so nothing is recorded" ;; esac
  if [ "$left" = 0 ] && [ -n "$stayed" ] && [ -n "$outside" ] && [ -n "$as_of" ]; then
    evidence=$(printf '%s' "$open" | tr ',' ' ')
    return 0
  fi
  # Whoever runs the command has to have seen all that comes before it.
  unseen="what has to be read first can't be printed, so nothing is recorded and the command to confirm isn't printed"
  [ -z "$show" ] || printf '%s\n' "$show" || stop "$unseen"
  if [ -n "$marks" ]; then
    printf '\nThese record in koto that an answer was seen. Run them one at a time, with no other koto\ncommand of that session running, and not on a run that was worked on from another machine:\n%s\n' "$marks" || stop "$unseen"
  fi
  # over.sh needs this file only for a session that asked something.
  unusable="  that file isn't there or can't be used, so this can't be shown"
  names=$unusable
  ask=
  list=$HOME/.config/tsukumogami/runs-continued-elsewhere
  if [ -f "$list" ] && [ ! -L "$list" ] && [ -r "$list" ]; then
    # All of it or nothing: the dot stands in a line of its own only if cat read the file
    # to its end, and if that's a line end. The lines are judged as over.sh judges them.
    { text=$(cat "$list" && echo .); } 2>/dev/null
    case $text in . | *"$nl.") names= ;; *) text=. ;; esac
    while [ "$text" != . ]; do
      line=${text%%"$nl"*}
      text=${text#*"$nl"}
      case $line in
      '' | '#'*) ;;
      [!A-Za-z0-9_-]* | *[!A-Za-z0-9._-]*)
        names=$unusable
        break
        ;;
      *) names="$names${names:+$nl}  $line" ;;
      esac
    done
  fi
  case $names in
  "$unusable") ;;
  '') names="  none listed" ;;
  *)
    # One of them may be a run of a session that's never searched.
    [ -n "$shown" ] || ask="If the session made any other koto run, or one that isn't here any more, or if the session that
started it did, ask this machine's director whether that run is listed, before you confirm.
"
    [ -n "$shown" ] || names="  not shown, because some sessions on this machine are never searched. Compared were, of the
  koto runs that are here: those in the instance of this session, those that koto notes as held by
  it or by the session that started it, and those in which koto notes a question of it"
    ;;
  esac
  printf '\nRuns that were continued on another machine, from ~/.config/tsukumogami/runs-continued-elsewhere:\n%s\n' "$names" &&
    printf '\nNothing is recorded yet. With the command below,\nthe manager confirms that the session'"'"'s run stayed on this machine.\n' &&
    printf 'The manager confirms too that none of its runs outside its folders has an open question\nto the owner or an unread answer.\n' &&
    { [ -z "$ask" ] || printf '%s' "$ask"; } || stop "$unseen"
  [ -n "$open" ] && what="If both are so, and you've read what's above" || what="If both are so"
  printf '%s, run it as it stands here. Otherwise the session stays:\n  sh %s --as-of %s %s--no-unread-answers-outside --stayed-on-this-machine %s\n' "$what" "$self" "$began" "${open:+--read $open }" "$id"
  [ -z "$given" ] || stop "nothing is recorded, because the command doesn't have the ids of the answers above, the time of the first step, or both confirmations"
  stop "nothing is recorded yet"
}

# This script, quoted for the commands that it prints.
self=$0
case $self in *[!A-Za-z0-9/._-]*) self="'$(printf '%s' "$self" | sed "s/'/'\\\\''/g")'" ;; esac

if [ -n "$say" ]; then
  evidence=
  if [ "$say" = finished ]; then
    # From before any answer is read: one given while this looks counts as later.
    began=$(date -u +%Y-%m-%dT%H:%M:%SZ) && is_time "$began" || stop "the time can't be read, so nothing is recorded"
    given=$read$stayed$outside$as_of
    is_time "$as_of" || as_of=
    printf '%s\n' "$id" | grep -Eqx '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}' || stop "niwa's record of $who has no proper id"
    path=$(jq -r '.instance_path | strings' ".niwa/sessions/$id.json") && [ -n "$path" ] || stop "niwa's record of $who can't be read"
    # Without its instance nothing is left to remove.
    if [ -e "$path" ] || [ -L "$path" ]; then
      ask_first "$path"
    fi
    # The word of a single step covers what there was when it began.
    [ -n "$given" ] || as_of=$began
  fi
  set -- "$dispatcher" --kind judgment --outcome settled --subject "what=$say:$id"
  for answer in $evidence; do set -- "$@" --evidence "read:$answer"; done
  [ -z "$as_of" ] || set -- "$@" --evidence "as-of:$as_of"
  [ -z "$outside" ] || set -- "$@" --evidence no-unread-answers-outside
  [ -z "$stayed" ] || set -- "$@" --evidence stayed-on-this-machine
  ask_koto decisions record "$@" >/dev/null
  koto_status=$?
  [ "$koto_status" != 9 ] || stop "it can't be told whether koto recorded it. Ask your director to put $listed on this machine's keep list: $half"
  [ "$koto_status" = 0 ] || stop "koto didn't record it"
  # What counts is what koto shows now.
  again="Run this again, and until it works, ask your director to put $listed on this machine's keep list"
  recorded || {
    [ "$koto_status" != 9 ] || again="Ask your director to put $listed on this machine's keep list: $half"
    stop "koto recorded it, but can't say now whether it counts. $again"
  }
  [ "$counts" = "$say" ] || stop "it does NOT count: koto doesn't show it as the latest word about $who. $again"
  [ "$whole" = true ] || stop "koto recorded it, but can't read all of its records, so $who stays until that's repaired"
  if [ "$say" = keep ]; then
    echo "Recorded: $who stays, whatever else says it's finished. To take it back: sh $self --undo $who"
  else
    echo "Recorded: $who is finished."
    echo "If any koto run of this session, also one outside its folders, has an open question to the"
    echo "owner or an unread answer, take this back: sh $self --undo $who"
  fi
  exit 0
fi

recorded || refused "koto can't read what was recorded"
if [ -z "$words" ]; then
  [ "$whole" = true ] || stop "koto can't read what was recorded"
  stop "nothing is recorded for $who"
fi
had=$counts
still=
if [ "$had" = keep ]; then
  reason="it needn't stay any more"
  still=", so the word \"keep\" still holds"
else
  reason="not finished after all"
fi
for d in $words; do
  ask_koto decisions reverse "$dispatcher" "$d" --in "$dispatcher" --reason "$reason" >/dev/null
  koto_status=$?
  [ "$koto_status" != 9 ] || stop "it can't be told whether koto took it back. Ask your director to put $listed on this machine's keep list: $half"
  [ "$koto_status" = 0 ] || stop "koto didn't take it back$still"
done
# What counts is what koto shows now.
recorded || {
  [ "$koto_status" != 9 ] || stop "koto took it back, but can't say now whether it's really gone. Ask your director to put $listed on this machine's keep list: $half"
  stop "koto took it back, but can't say now whether it's really gone. Run this again, and until it works, ask your director to put $listed on this machine's keep list"
}
[ -z "$words" ] || stop "it is NOT taken back: koto still counts $who as $counts. Run this again, and until it works, ask your director to put $listed on this machine's keep list"
[ "$whole" = true ] || stop "koto can't read all of its records, so it can't be told whether it's really gone. Ask your director to put $listed on this machine's keep list"
if [ "$had" = keep ]; then
  echo "Taken back: $who isn't kept any more, and nothing calls it finished either."
else
  echo "Taken back: $who isn't called finished any more."
fi
}
