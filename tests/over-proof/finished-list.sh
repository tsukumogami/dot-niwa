#!/bin/sh
# .niwa/answers/finished-list.sh [--read-only <workspace>]: which of this
# machine's stopped sessions would be removed as finished, which stay, and which
# couldn't be checked, for both settings of the switch file, `on` and
# `automatic`.
#
# Removes nothing. Run it before switching removal on, in a session or a
# terminal that has koto's settings and a GitHub sign-in: it asks what over.sh
# asks right before a removal, open questions and pull requests included.
#
# With --read-only it leaves this machine as it was: some of koto's reads
# refresh koto's own files, so those use this machine's copy instead. It then
# needs none of this workspace's files but over.sh and automatic.sh beside it,
# so it can run from any folder before the rest is installed.
# In braces, so that sh reads all of it first and a file cut off does nothing.
{
set -u
LC_ALL=C
export LC_ALL
PATH="$PATH:$HOME/.tsuku/tools/current:$HOME/.tsuku/bin"

stop() {
  echo "finished-list.sh: $1" >&2
  exit 1
}

here=$(cd "${0%/*}" 2>/dev/null && pwd) && [ -n "$here" ] || stop "the folder of this script can't be read"
over=$here/over.sh
FINISHED_LIST_LOCAL=
case $#:${1-} in
0:) cd "$here/../.." 2>/dev/null && [ -d .niwa/sessions ] || stop "niwa's session records aren't beside this script" ;;
2:--read-only)
  FINISHED_LIST_LOCAL=yes
  cd "$2" 2>/dev/null && [ -d .niwa/sessions ] || stop "$2 isn't a workspace: it has no niwa session records"
  ;;
*) stop "usage: sh finished-list.sh [--read-only <workspace>]" ;;
esac
export FINISHED_LIST_LOCAL
command -v jq >/dev/null 2>&1 || stop "jq isn't installed"
[ -s "$over" ] || stop "over.sh isn't beside this script"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/finished-list.XXXXXX") || stop "no temporary folder could be made"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' TERM INT HUP

# One session for each instance: its path, its sessions' ids and the name to
# show. niwa isn't asked, because most of its commands start its watcher.
set -- .niwa/sessions/*.json
[ -e "$1" ] || stop "niwa has no session records here"
# shellcheck disable=SC2016
jq -rs --argjson n "$#" '
  if length != $n or any(.[]; type != "object" or (.instance_path | type) != "string" or (.session_id | type) != "string")
    then error("odd") else group_by(.instance_path) end
  | length, (.[] | (.[0].instance_path | rtrimstr("/")), (map(.session_id) | join(" ")), (.[0] | .session_name // .instance_name // "a session without a name"))
  | if type == "string" and test("[[:cntrl:]]") then error("odd") else . end' "$@" >"$tmp/units" ||
  stop "niwa's session records can't be read"
units=
read -r units <"$tmp/units"

# Claude Code keeps one file for each running session. A session that runs is in
# use, also between two turns, and niwa never removes it.
in_use=known
: >"$tmp/live"
for f in "$HOME"/.claude/sessions/*.json; do
  [ -e "$f" ] || continue
  out=$(jq -r '[(.pid | tostring), .sessionId, (.status // "unknown"), (.cwd // "")] | if any(.[]; type != "string" or test("[[:cntrl:]]")) then error("odd") else join("\t") end' "$f" 2>/dev/null) &&
    [ -n "$out" ] || {
    in_use=unknown
    continue
  }
  pid=${out%%"	"*}
  case $pid in '' | *[!0-9]*) in_use=unknown ;; *) ! kill -0 "$pid" 2>/dev/null || printf '%s\n' "$out" >>"$tmp/live" ;; esac
done
[ -r "$HOME/.claude/sessions" ] || in_use=unknown

# running PATH IDS: what a session of this instance is doing, in $doing.
running() {
  doing=
  while IFS="	" read -r _ sid status cwd; do
    case " $2 " in *" $sid "*) ;; *) case $cwd/ in "$1"/*) ;; *) continue ;; esac ;; esac
    [ "$status" = busy ] && doing=working && return
    doing=between
  done <"$tmp/live"
}

# ask MODE: over.sh's answer about one instance, in $group and $reason, and in
# $koto what koto itself said when it couldn't answer.
ask() {
  true >"$tmp/unread.koto"
  reason=$(NIWA_REMOVE_PATH=$path NIWA_SESSION_IDS=$ids sh "$over" "$1" 2>/dev/null </dev/null)
  rc=$?
  reason=$(printf '%s\n' "$reason" | tail -n 1)
  case $rc:$reason in
  "0:finished: "*) group=go ;;
  "2:kept: finished, but "*) group="wait" ;;
  "2:not finished:"* | "2:kept:"*) group=stay ;;
  *) group=unsure ;;
  esac
  koto=$(grep . "$tmp/unread.koto" 2>/dev/null | sort -u | tr '\n' ' ' | cut -c 1-400)
}

# last_words PATH: the end of what the instance's last koto run gave as its
# reason, on one line. Fails when that can't be read.
last_words() {
  KOTO_SESSION_BACKEND=local koto session list --execution-dir "$1" >"$tmp/runs" 2>/dev/null </dev/null &&
    last=$(jq -rs 'if length != 1 then error("odd") else .[0] end | [.sessions[]
      | select(.kind == null and .parent_workflow == null and .status == "terminal")]
      | max_by(.finished_at) | .id // "none"' "$tmp/runs" 2>/dev/null) && [ -n "$last" ] || return 1
  [ "$last" != none ] || return 0
  grep -E '"type": ?"request_store\.result"' "${KOTO_HOME:-$HOME/.koto}/sessions/$last/koto-$last.state.jsonl" >"$tmp/result" 2>/dev/null &&
    jq -rs 'last | .payload.result.payload.reason // "" | tostring
      | gsub("[[:cntrl:]]+"; " ") | if length > 200 then "..." + .[-200:] else . end' "$tmp/result" 2>/dev/null
}

# asked_when PATH: how long ago niwa itself last asked about it.
asked_when() {
  [ -f "$1/.niwa/unit.json" ] || {
    echo "niwa hasn't asked yet"
    return
  }
  jq -rs 'def ago: (now - (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)) / 60 | floor
      | if . < 0 then "just now" elif . < 120 then "\(.) minutes ago" elif . < 2880 then "\(. / 60 | floor) hours ago"
        else "\(. / 1440 | floor) days ago" end;
    if .[0].asked_at == null then "niwa hasn'"'"'t asked yet" else "niwa asked \(.[0].asked_at | ago)" end' "$1/.niwa/unit.json" 2>/dev/null ||
    echo "when niwa asked can't be read"
}

FINISHED_LIST_UNREAD=$tmp/unread
export FINISHED_LIST_UNREAD
for f in unread unread.fields unread.koto go goauto wait waitauto stay unsure working between; do
  true >"$tmp/$f" || stop "the temporary folder can't be written to"
done
shown=0
skipped=
while IFS= read -r path; do
  # The first line is the number of instances.
  [ -n "$skipped" ] || {
    skipped=yes
    continue
  }
  IFS= read -r ids && IFS= read -r name || break
  shown=$((shown + 1))
  running "$path" "$ids"
  if [ -n "$doing" ]; then
    printf '  %s\n' "$name" >>"$tmp/$doing" || stop "the temporary folder can't be written to"
    continue
  fi
  also=
  if [ -d "$path" ]; then
    ask full
    case $group:$reason in
    "stay:not finished: nobody has recorded its work as finished" | "stay:not finished: its koto request was closed as "* | \
      "stay:not finished: its koto request is still open")
      first=$reason
      ask automatic
      case $group in
      go | wait) group=${group}auto ;;
      *)
        [ "$reason" = "$first" ] || also="; with the line automatic: ${reason:-no reason was given}"
        group=stay
        reason=$first
        ;;
      esac
      ;;
    esac
  else
    group=unsure
    reason="couldn't check: its instance isn't there"
    koto=
  fi
  # A finished run's own words may say that something is still owed. No script
  # can judge that, so they're shown.
  says=
  case $group in
  stay | unsure) verdict=keep ;;
  *)
    [ "$group" != go ] && verdict=keep || verdict=remove
    says=$(last_words "$path") || says="(that couldn't be read)"
    ;;
  esac
  {
    printf '  %s %s: %s (%s)\n' "$verdict" "$name" "${reason:-no reason was given}$also" "$(asked_when "$path")"
    [ -z "$says" ] || printf '    its last koto run says: %s\n' "$says"
    [ -z "$koto" ] || printf '    koto says: %s\n' "$koto"
  } >>"$tmp/$group" || stop "the temporary folder can't be written to"
done <"$tmp/units"
[ "$shown" = "$units" ] || stop "niwa has records of $units instances, but only $shown could be looked at"

switch=$HOME/.config/tsukumogami/remove-finished-sessions
if [ ! -e "$switch" ] && [ ! -L "$switch" ]; then
  echo "Removing finished sessions is switched off on this machine. Nothing below will be removed."
elif [ -f "$switch" ] && [ "$(head -n 1 "$switch" 2>/dev/null)" = on ]; then
  echo "Removing finished sessions is switched on on this machine."
else
  echo "The file that switches removal on can't be read, so nothing will be removed."
fi
[ -s "$tmp/go" ] && what="some sessions below stay" || what="nothing is removed"
if [ -s "$tmp/unread.fields" ]; then
  echo
  echo "koto's list of open questions has a field that these scripts don't know, so $what:"
  sort -u "$tmp/unread.fields" | sed 's/^/  - /'
  echo "A newer koto probably added it. Somebody has to look at what it means and add it to over.sh."
  echo
fi
if [ -s "$tmp/unread" ]; then
  sort -u "$tmp/unread" >"$tmp/records"
  echo
  echo "koto can't read $(($(wc -l <"$tmp/records"))) of its records, so $what:"
  sed 's/^/  - /' "$tmp/records"
  echo "Run this listing again first, in case the shared store was out of reach. A record that's"
  echo "still named then is damaged: put back its file from the machine that wrote it, or from a"
  echo "backup. A session it may concern stays until koto can read it."
  echo
fi
echo "niwa makes its own checks afterwards, for unsaved work and running programs among others,"
echo "and may keep some of the sessions under \"Would go\"."
echo "Questions raised on another machine, and sessions started there, aren't seen here."
[ "$in_use" = known ] || echo "Which sessions are in use couldn't be read for all of them, so some below may be in use."

group() {
  echo
  echo "$1 ($(grep -c '^  [^ ]' "$2"))"
  cat "$2"
}
group "Would go" "$tmp/go"
group "Would go with the line automatic too" "$tmp/goauto"
[ ! -s "$tmp/wait" ] || group "Finished, but stays because of koto's version" "$tmp/wait"
[ ! -s "$tmp/waitauto" ] || group "Finished with the line automatic, but stays because of koto's version" "$tmp/waitauto"
group "Stays" "$tmp/stay"
group "Couldn't check" "$tmp/unsure"
group "In use, between turns" "$tmp/between"
group "In use, working" "$tmp/working"

# A name in the keep list that matches no session is probably a typing error.
if [ -f "$switch" ] && [ -r "$switch" ]; then
  # shellcheck disable=SC2016
  jq -r '.session_name // empty, .instance_name // empty' .niwa/sessions/*.json >"$tmp/names" 2>/dev/null
  sed -n 's/^keep //p' "$switch" | while IFS= read -r k; do
    grep -qxF -e "$k" "$tmp/names" || printf '\nThe keep list names %s, but no session here has that name.\n' "$k"
  done
fi
}
