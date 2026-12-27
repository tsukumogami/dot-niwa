#!/bin/sh
# .niwa/answers/finished.sh [--keep|--undo] <session name or id>
# .niwa/answers/finished.sh [--read <ids>] --no-unread-answers-outside --stayed-on-this-machine <session name or id>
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
# machine, and that no run it made outside its own folders has an unread answer. All
# of it is recorded with the word and is good for that word only. The answers aren't
# shown when this machine's keep list or its list of sessions that are never searched
# names the session or another one of its instance, and it stays. They aren't either
# once its instance is gone, because nothing is left to remove.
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

stop() {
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
while [ "$say" = finished ] && [ $# -gt 1 ]; do
  case $1 in
  --read)
    read=$2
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
exec 3>/dev/null
if [ -f "$nevers" ] && [ -r "$nevers" ]; then
  grep -Eqv '^[[:space:]]*(#.*)?$' "$nevers" 2>/dev/null
  [ $? != 1 ] || exec 3>&2
fi

who=$1
set -- .niwa/sessions/*.json
# shellcheck disable=SC2016
id=$(jq -rs --arg n "$who" --argjson count "$#" 'if length != $count or any(.[]; type != "object") then error("odd") else .[] end | select(.session_id == $n or .session_name == $n or .instance_name == $n) | .session_id' \
  "$@") || stop "niwa's session records can't be read"
[ -n "$id" ] || stop "no session here is called $who"
[ "$(printf '%s\n' "$id" | wc -l)" -eq 1 ] || stop "more than one session is called $who; give its id"

# The keep list knows names, not ids, and the folder's name is one that only this
# session has.
listed=$who
if [ "$who" = "$id" ]; then
  listed=$(jq -r '.instance_path | rtrimstr("/") | split("/") | last | select(test("^[A-Za-z0-9._+-]+$"))' ".niwa/sessions/$id.json") &&
    [ -n "$listed" ] || stop "niwa's record of $who can't be read"
fi

origin=$(koto session origin "anchor-$id" 2>&3) || stop "koto can't say which session started $who"
dispatcher=$(printf '%s' "$origin" | jq -r '.origin | select(.state == "dispatched") | .dispatcher // empty' 2>&3)
[ -n "$dispatcher" ] || stop "koto has no record of which session started $who"
[ "$dispatcher" = "anchor-${CLAUDE_CODE_SESSION_ID-}" ] ||
  stop "only the session that started $who can say this, and this isn't it"

# recorded: the ids of the words in effect, in $words; the one that counts,
# "finished", "keep" or nothing, in $counts; and in $whole whether koto could
# read every record. It lists a damaged one as "unreadable".
recorded() {
  words=
  counts=
  whole=
  list=$(koto decisions list "$dispatcher" --format v1 --kind judgment 2>&3) || return 1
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
      "words=" + (map(.id) | if any(.[]; test("^[A-Za-z0-9-]+$") | not) then error("odd") else join(" ") end),
      "end"' 2>&3) || return 1
  whole=$(printf '%s\n' "$list" | sed -n 's/^whole=//p')
  counts=$(printf '%s\n' "$list" | sed -n 's/^counts=//p')
  words=$(printf '%s\n' "$list" | sed -n 's/^words=//p')
  [ "$(printf '%s\n' "$list" | tail -n 1)" = end ] && [ -n "$whole" ]
}

# show_answers: what the session asked and what the owner answered, from the lines
# of JSON in $answers. All of it is somebody's text, so it's printed as data: each
# line is marked, and characters that a terminal would act on are printed as their
# numbers. It's shown in full, because whoever confirms has to have seen all of it.
show_answers() {
  printf '%s\n' "$answers" | jq -r '
    def hex: if . < 16 then "0123456789ABCDEF"[.:. + 1] else (. / 16 | floor | hex) + (. % 16 | hex) end;
    def lines: gsub("\r\n?"; "\n") | gsub("\n{2,}"; "\n") | split("\n")
      | map(gsub("\t"; " ") | gsub("(?<c>[\\p{C}\\p{Zl}\\p{Zp}])"; "<U+\(.c | explode[0] | hex)>"));
    def shown: map(strings | select(. != "")) | if . == [] then "    (no text)" else .[] | lines[] | "    | " + . end;
    "", "The owner'"'"'s answer \(.session_id)/\(.id), which counts as unread.",
    "  The question:", (.question | shown),
    "  The answer:", ([.option, .meaning, .text] | shown)' 2>&3
}

# ask_first: the first step, and the check of what the second one was given. Sets
# $evidence to what goes into the word, or stops with nothing recorded.
ask_first() {
  look=$(NIWA_REMOVE_PATH=$1 NIWA_SESSION_IDS=$id sh .niwa/answers/over.sh unread </dev/null 2>/dev/null)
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
    [ -z "$read$stayed$outside" ] || stop "nothing is recorded: $by names $who or another session of its instance, so its answers aren't shown, and nobody can say here that they were read"
    echo "$by names $who or another session of its instance, so it stays, and what the owner may have answered isn't shown."
    return 0
  fi
  if [ -n "$answers" ]; then
    show=$(show_answers) || stop "the owner's answers can't be shown, so nothing is recorded"
    # In the commands below there are only ids and names of koto sessions.
    open=$(printf '%s\n' "$answers" | jq -rs 'map("\(.session_id)/\(.id)" | if test("^[A-Za-z0-9-]{1,80}/[0-9]{12}$") then . else error("odd") end) | sort | join(",")' 2>&3) &&
      marks=$(printf '%s\n' "$answers" | jq -r --arg d "$dispatcher" 'select(.mark) | "\(.session):\(.id)"
        | if test("^[A-Za-z0-9_-][A-Za-z0-9._-]*:[0-9]{12}$") then "  shirabe question seen \(.) --in \($d)" else error("odd") end' 2>&3) ||
      stop "the ids of the owner's answers can't be read, so nothing is recorded"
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
  if [ "$left" = 0 ] && [ -n "$stayed" ] && [ -n "$outside" ]; then
    evidence=$(printf '%s' "$open" | tr ',' ' ')
    return 0
  fi
  [ -z "$show" ] || printf '%s\n' "$show"
  if [ -n "$marks" ]; then
    printf '\nThese record in koto that an answer was seen. Run them one at a time, with no other koto\ncommand of that session running, and not on a run that was worked on from another machine:\n%s\n' "$marks"
  fi
  # over.sh needs this file only for a session that asked something.
  names=
  list=$HOME/.config/tsukumogami/runs-continued-elsewhere
  if [ -f "$list" ] && [ ! -L "$list" ] && [ -r "$list" ]; then
    grep -Eqv '^(#.*|[A-Za-z0-9_-][A-Za-z0-9._-]*)?$' "$list" 2>/dev/null
    [ $? = 1 ] && names=$(sed -n 's/^\([A-Za-z0-9_-][A-Za-z0-9._-]*\)$/  \1/p' "$list" 2>/dev/null; echo "  .") || names=
  fi
  case $names in
  '') names="  that file isn't there or can't be used, so this can't be shown" ;;
  "  .") names="  none listed" ;;
  *) names=${names%?  .} ;;
  esac
  printf '\nRuns that were continued on another machine, from ~/.config/tsukumogami/runs-continued-elsewhere:\n%s\n' "$names"
  printf '\nNothing is recorded yet. With the command below,\nthe manager confirms that the session'"'"'s run stayed on this machine.\n'
  printf 'The manager confirms too that no koto run that the session made outside its own folders\nstill has an unread answer of the owner'"'"'s.\n'
  [ -n "$open" ] && what="If both are so, and you've read what's above" || what="If both are so"
  printf '%s, run it as it stands here. Otherwise the session stays:\n  sh %s %s--no-unread-answers-outside --stayed-on-this-machine %s\n' "$what" "$self" "${open:+--read $open }" "$id"
  [ -z "$read$stayed$outside" ] || stop "nothing is recorded, because the command doesn't have the ids of the answers above, or not both confirmations"
  stop "nothing is recorded yet"
}

# This script, quoted for the commands that it prints.
self=$0
case $self in *[!A-Za-z0-9/._-]*) self="'$(printf '%s' "$self" | sed "s/'/'\\\\''/g")'" ;; esac

if [ -n "$say" ]; then
  evidence=
  if [ "$say" = finished ]; then
    printf '%s\n' "$id" | grep -Eqx '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}' || stop "niwa's record of $who has no proper id"
    path=$(jq -r '.instance_path | strings' ".niwa/sessions/$id.json") && [ -n "$path" ] || stop "niwa's record of $who can't be read"
    # Without its instance nothing is left to remove.
    if [ -e "$path" ] || [ -L "$path" ]; then
      ask_first "$path"
    fi
  fi
  set -- "$dispatcher" --kind judgment --outcome settled --subject "what=$say:$id"
  for answer in $evidence; do set -- "$@" --evidence "read:$answer"; done
  [ -z "$outside" ] || set -- "$@" --evidence no-unread-answers-outside
  [ -z "$stayed" ] || set -- "$@" --evidence stayed-on-this-machine
  koto decisions record "$@" >/dev/null 2>&3 || stop "koto didn't record it"
  # koto can say that it wrote something and still not count it.
  again="Run this again, and until it works, ask your director to put $listed on this machine's keep list"
  recorded || stop "koto recorded it, but can't say now whether it counts. $again"
  [ "$counts" = "$say" ] || stop "it does NOT count: koto doesn't show it as the latest word about $who. $again"
  [ "$whole" = true ] || stop "koto recorded it, but can't read all of its records, so $who stays until that's repaired"
  if [ "$say" = keep ]; then
    echo "Recorded: $who stays, whatever else says it's finished. To take it back: sh $self --undo $who"
  else
    echo "Recorded: $who is finished. To take it back: sh $self --undo $who"
  fi
  exit 0
fi

recorded || stop "koto can't read what was recorded"
if [ -z "$words" ]; then
  [ "$whole" = true ] || stop "koto can't read what was recorded"
  stop "nothing is recorded for $who"
fi
had=$counts
[ "$had" = keep ] && reason="it needn't stay any more" || reason="not finished after all"
for d in $words; do
  koto decisions reverse "$dispatcher" "$d" --in "$dispatcher" --reason "$reason" >/dev/null 2>&3 ||
    stop "koto didn't take it back"
done
# koto can say that it wrote the take-back and still count the word.
recorded || stop "koto took it back, but can't say now whether it's really gone. Run this again, and until it works, ask your director to put $listed on this machine's keep list"
[ -z "$words" ] || stop "it is NOT taken back: koto still counts $who as $counts. Run this again, and until it works, ask your director to put $listed on this machine's keep list"
[ "$whole" = true ] || stop "koto can't read all of its records, so it can't be told whether it's really gone. Ask your director to put $listed on this machine's keep list"
if [ "$had" = keep ]; then
  echo "Taken back: $who isn't kept any more, and nothing calls it finished either."
else
  echo "Taken back: $who isn't called finished any more."
fi
}
