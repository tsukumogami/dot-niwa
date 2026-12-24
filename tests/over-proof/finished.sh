#!/bin/sh
# .niwa/answers/finished.sh [--undo] <session name or id>
#
# For a session that dispatched another one: records that the other one's work
# is finished, or with --undo takes that back. It writes one decision into the
# caller's own koto anchor, which over.sh reads. It removes nothing, and it
# isn't enough for a removal by itself: docs/finished-sessions.md says what
# else has to hold.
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

# shellcheck disable=SC2016
ids=$(jq -rs --arg n "$1" '.[] | select(.session_id == $n or .session_name == $n or .instance_name == $n) | .session_id' \
  .niwa/sessions/*.json) || stop "niwa's session records can't be read"
[ -n "$ids" ] || stop "no session here is called $1"
[ "$(printf '%s\n' "$ids" | wc -l)" -eq 1 ] || stop "more than one session is called $1; give its id"

origin=$(koto session origin "anchor-$ids") || stop "koto can't say which session started $1"
dispatcher=$(printf '%s' "$origin" | jq -r '.origin | select(.state == "dispatched") | .dispatcher // empty')
[ -n "$dispatcher" ] || stop "koto has no record of which session started $1"
[ "$dispatcher" = "anchor-${CLAUDE_CODE_SESSION_ID-}" ] ||
  stop "only the session that started $1 can say this, and this isn't it"

if [ -z "$undo" ]; then
  koto decisions record "$dispatcher" --kind judgment --outcome settled --subject "what=finished:$ids" >/dev/null ||
    stop "koto didn't record it"
  echo "Recorded: $1 is finished. To take it back: sh $0 --undo $1"
  exit 0
fi

list=$(koto decisions list "$dispatcher" --format v1 --kind judgment --subject "what=finished:$ids") ||
  stop "koto can't read what was recorded"
said=$(printf '%s' "$list" | jq -r '.decisions[] | select(.status == "in-effect") | .decision.id') ||
  stop "koto can't read what was recorded"
[ -n "$said" ] || stop "nothing is recorded for $1"
for d in $said; do
  koto decisions reverse "$dispatcher" "$d" --in "$dispatcher" --reason "not finished after all" >/dev/null ||
    stop "koto didn't take it back"
done
echo "Taken back: $1 isn't called finished any more."
