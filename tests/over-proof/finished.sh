#!/bin/sh
# .niwa/answers/finished.sh [--undo] <session name or id>
#
# For a session that dispatched another one: records that the other one's work
# is finished, or with --undo takes that back. It writes one decision into the
# caller's own koto anchor, which over.sh reads. It removes nothing, and it
# isn't enough for a removal by itself: docs/finished-sessions.md says what
# else has to hold.
# In braces, so that sh reads all of it first and a file cut off does nothing.
{
set -u
LC_ALL=C
export LC_ALL

stop() {
  echo "finished.sh: $1" >&2
  exit 1
}

undo=
if [ "${1-}" = --undo ]; then
  undo=yes
  shift
fi
[ $# = 1 ] && [ -n "$1" ] || stop "usage: sh finished.sh [--undo] <session name or id>"
cd "${0%/*}/../.." 2>/dev/null && [ -d .niwa/sessions ] || stop "niwa's session records aren't beside this script"
for tool in jq koto; do command -v "$tool" >/dev/null 2>&1 || stop "$tool isn't installed"; done

who=$1
set -- .niwa/sessions/*.json
# shellcheck disable=SC2016
ids=$(jq -rs --arg n "$who" --argjson count "$#" 'if length != $count or any(.[]; type != "object") then error("odd") else .[] end | select(.session_id == $n or .session_name == $n or .instance_name == $n) | .session_id' \
  "$@") || stop "niwa's session records can't be read"
[ -n "$ids" ] || stop "no session here is called $who"
[ "$(printf '%s\n' "$ids" | wc -l)" -eq 1 ] || stop "more than one session is called $who; give its id"

origin=$(koto session origin "anchor-$ids") || stop "koto can't say which session started $who"
dispatcher=$(printf '%s' "$origin" | jq -r '.origin | select(.state == "dispatched") | .dispatcher // empty')
[ -n "$dispatcher" ] || stop "koto has no record of which session started $who"
[ "$dispatcher" = "anchor-${CLAUDE_CODE_SESSION_ID-}" ] ||
  stop "only the session that started $who can say this, and this isn't it"

if [ -z "$undo" ]; then
  koto decisions record "$dispatcher" --kind judgment --outcome settled --subject "what=finished:$ids" >/dev/null ||
    stop "koto didn't record it"
  echo "Recorded: $who is finished. To take it back: sh $0 --undo $who"
  exit 0
fi

# recorded: the words that are in effect, in $said, and in $whole whether koto
# could read every record. It lists a damaged one as "unreadable".
recorded() {
  list=$(koto decisions list "$dispatcher" --format v1 --kind judgment --subject "what=finished:$ids") &&
    whole=$(printf '%s' "$list" | jq -rs 'if length != 1 or (.[0].decisions | type) != "array" then error("odd") else .[0].decisions end
      | all(.[]; (.status | type) == "string" and .status != "unreadable" and (.decision | type) == "object")') &&
    [ -n "$whole" ] && said=$(printf '%s' "$list" | jq -r '.decisions[] | select(.status == "in-effect") | .decision.id')
}
recorded || stop "koto can't read what was recorded"
if [ -z "$said" ]; then
  [ "$whole" = true ] || stop "koto can't read what was recorded"
  stop "nothing is recorded for $who"
fi
for d in $said; do
  koto decisions reverse "$dispatcher" "$d" --in "$dispatcher" --reason "not finished after all" >/dev/null ||
    stop "koto didn't take it back"
done
# koto can say that it wrote the take-back and still count the word.
recorded || stop "koto took it back, but can't say now whether it's really gone. Run this again, and put $who on the keep list until it works"
[ -z "$said" ] || stop "it is NOT taken back: koto still counts $who as finished. Run this again, and put $who on the keep list until it works"
[ "$whole" = true ] || stop "koto can't read all of its records, so it can't be told whether it's really gone. Put $who on the keep list"
echo "Taken back: $who isn't called finished any more."
}
