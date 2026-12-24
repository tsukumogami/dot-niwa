#!/bin/sh
# .niwa/answers/finished-list.sh: which of this machine's stopped sessions
# would be removed as finished, which stay, and which couldn't be checked.
#
# Changes nothing. Run it before switching removal on, in a session or a
# terminal that has koto's settings and a GitHub sign-in: it asks what over.sh
# asks right before a removal, open questions and pull requests included.
set -u
LC_ALL=C
export LC_ALL

stop() {
  echo "finished-list.sh: $1" >&2
  exit 1
}

cd "${0%/*}/../.." 2>/dev/null && [ -d .niwa/sessions ] || stop "niwa's session records aren't beside this script"
over=${0%/*}/over.sh
case $over in /*) ;; *) over=.niwa/answers/over.sh ;; esac
for tool in jq niwa; do command -v "$tool" >/dev/null 2>&1 || stop "$tool isn't installed"; done
tmp=$(mktemp -d "${TMPDIR:-/tmp}/finished-list.XXXXXX") || stop "no temporary folder could be made"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' TERM INT HUP

niwa list --json >"$tmp/list" 2>/dev/null || stop "niwa list failed"
# One line per stopped instance: its path, its sessions' ids, the name to show,
# and how long ago niwa itself last asked.
# shellcheck disable=SC2016
jq -rs --slurpfile list "$tmp/list" '
  def ago: (now - (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)) / 60 | floor
    | if . < 0 then "just now" elif . < 120 then "\(.) minutes ago" elif . < 2880 then "\(. / 60 | floor) hours ago"
      else "\(. / 1440 | floor) days ago" end;
  . as $sessions
  | if ($list | length) != 1 or ($list[0] | type) != "array" then error("odd") else $list[0][] end
  | select(.unit.stopped_since? != null)
  | .name as $name
  | [$sessions[] | select(.instance_name == $name)] as $own
  | [.path, ($own | map(.session_id) | join(" ")), (.session_name // .name),
     (if .unit.asked_at? == null then "niwa hasn'"'"'t asked yet" else "niwa asked \(.unit.asked_at | ago)" end)]
  | if any(.[]; test("[[:cntrl:]]")) then error("odd") else .[] end' .niwa/sessions/*.json >"$tmp/stopped" ||
  stop "niwa's listing or its session records can't be read"

# ask MODE: over.sh's answer about one instance, in $group and $reason.
ask() {
  reason=$(NIWA_REMOVE_PATH=$path NIWA_SESSION_IDS=$ids sh "$over" "$1" 2>/dev/null </dev/null)
  rc=$?
  reason=$(printf '%s\n' "$reason" | tail -n 1)
  case $rc:$reason in
  0:*) group=go ;;
  "2:not finished:"* | "2:kept:"*) group=stay ;;
  *) group=unsure ;;
  esac
}

# last_words PATH: the end of what the instance's last koto run gave as its
# reason, on one line.
last_words() {
  last=$(koto session list --execution-dir "$1" 2>/dev/null </dev/null | jq -r '[.sessions[]
    | select(.kind == null and .parent_workflow == null and .status == "terminal")] | max_by(.finished_at) | .id // empty' 2>/dev/null)
  [ -n "$last" ] || return 0
  koto status "$last" 2>/dev/null </dev/null | jq -r '.result.payload.reason // "" | tostring | gsub("[[:cntrl:]]+"; " ")
    | if length > 200 then "..." + .[-200:] else . end' 2>/dev/null
}

: >"$tmp/go"
: >"$tmp/stay"
: >"$tmp/unsure"
while IFS= read -r path && IFS= read -r ids && IFS= read -r name && IFS= read -r asked; do
  ask full
  also=
  case $group:$reason in
  "stay:not finished: nobody has recorded its work as finished" | "stay:not finished: its koto request was closed as "*)
    first=$reason
    ask automatic
    [ "$group" != go ] || also="; with the line automatic it would go"
    group=stay
    reason=$first
    ;;
  esac
  # A finished run's own words may say that something is still owed. No script
  # can judge that, so they're shown.
  says=
  if [ "$group" = go ] || [ -n "$also" ]; then says=$(last_words "$path"); fi
  {
    [ "$group" = go ] && verdict=remove || verdict=keep
    printf '  %s %s: %s (%s)\n' "$verdict" "$name" "${reason:-no reason was given}$also" "$asked"
    [ -z "$says" ] || printf '    its last koto run says: %s\n' "$says"
  } >>"$tmp/$group"
done <"$tmp/stopped"

switch=$HOME/.config/tsukumogami/remove-finished-sessions
if [ ! -e "$switch" ] && [ ! -L "$switch" ]; then
  echo "Removing finished sessions is switched off on this machine. Nothing below will be removed."
elif [ -f "$switch" ] && [ "$(head -n 1 "$switch" 2>/dev/null)" = on ]; then
  echo "Removing finished sessions is switched on on this machine."
else
  echo "The file that switches removal on can't be read, so nothing will be removed."
fi
echo "niwa makes its own checks afterwards, for unsaved work and running programs among others,"
echo "and may keep some of the sessions under \"Would go\"."

group() {
  echo
  echo "$1 ($(grep -c '^  [^ ]' "$2"))"
  cat "$2"
}
group "Would go" "$tmp/go"
group "Stays" "$tmp/stay"
group "Couldn't check" "$tmp/unsure"

# A name in the keep list that matches no session is probably a typing error.
if [ -f "$switch" ] && [ -r "$switch" ]; then
  # shellcheck disable=SC2016
  jq -r '.session_name // empty, .instance_name // empty' .niwa/sessions/*.json >"$tmp/names" 2>/dev/null
  sed -n 's/^keep //p' "$switch" | while IFS= read -r k; do
    grep -qxF -e "$k" "$tmp/names" || printf '\nThe keep list names %s, but no session here has that name.\n' "$k"
  done
fi
