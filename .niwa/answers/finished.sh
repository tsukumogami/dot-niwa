#!/bin/sh
# .niwa/answers/finished.sh [--keep|--undo] <session name or id>
#
# For a session that dispatched another one: records that the other one's work
# is finished; or, with --keep, that it's to stay although it looks finished,
# because more work is coming; or, with --undo, takes back whichever of the two
# is recorded. Each is a decision in the caller's own koto anchor, which over.sh
# reads. It removes nothing, and "finished" isn't enough for a removal by
# itself: docs/finished-sessions.md says what else has to hold.
#
# --keep wins until --undo, or until the same session says "finished" later. A
# message to the kept session doesn't end it.
# In braces, so that sh reads all of it first and a file cut off does nothing.
{
set -u
LC_ALL=C
export LC_ALL

stop() {
  echo "finished.sh: $1" >&2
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
[ $# = 1 ] && [ -n "$1" ] || stop "usage: sh finished.sh [--keep|--undo] <session name or id>"
cd "${0%/*}/../.." 2>/dev/null && [ -d .niwa/sessions ] || stop "niwa's session records aren't beside this script"
for tool in jq koto; do command -v "$tool" >/dev/null 2>&1 || stop "$tool isn't installed"; done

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

origin=$(koto session origin "anchor-$id") || stop "koto can't say which session started $who"
dispatcher=$(printf '%s' "$origin" | jq -r '.origin | select(.state == "dispatched") | .dispatcher // empty')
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
  list=$(koto decisions list "$dispatcher" --format v1 --kind judgment) || return 1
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
      "end"') || return 1
  whole=$(printf '%s\n' "$list" | sed -n 's/^whole=//p')
  counts=$(printf '%s\n' "$list" | sed -n 's/^counts=//p')
  words=$(printf '%s\n' "$list" | sed -n 's/^words=//p')
  [ "$(printf '%s\n' "$list" | tail -n 1)" = end ] && [ -n "$whole" ]
}

if [ -n "$say" ]; then
  koto decisions record "$dispatcher" --kind judgment --outcome settled --subject "what=$say:$id" >/dev/null ||
    stop "koto didn't record it"
  # koto can say that it wrote something and still not count it.
  again="Run this again, and until it works, ask your director to put $listed on this machine's keep list"
  recorded || stop "koto recorded it, but can't say now whether it counts. $again"
  [ "$counts" = "$say" ] || stop "it does NOT count: koto doesn't show it as the latest word about $who. $again"
  [ "$whole" = true ] || stop "koto recorded it, but can't read all of its records, so $who stays until that's repaired"
  if [ "$say" = keep ]; then
    echo "Recorded: $who stays, whatever else says it's finished. To take it back: sh $0 --undo $who"
  else
    echo "Recorded: $who is finished. To take it back: sh $0 --undo $who"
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
  koto decisions reverse "$dispatcher" "$d" --in "$dispatcher" --reason "$reason" >/dev/null ||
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
