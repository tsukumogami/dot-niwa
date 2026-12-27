#!/bin/sh
# .niwa/answers/finished-list.sh [--read-only <workspace>]: which of this
# machine's stopped sessions would be removed as finished, which stay, and which
# couldn't be checked, for both settings of the switch file, `on` and
# `automatic`.
#
# Removes nothing. Run it before switching removal on, in a session or a
# terminal that has koto's settings and the workspace's GH_TOKEN: it asks what over.sh
# asks right before a removal, open questions and pull requests included.
#
# The switch file has to be there first, with `off` as its first line, because it
# holds the keep list: a session on that list isn't opened. The file
# sessions-never-searched beside it has to be there too; over.sh says what isn't
# opened of a session that it names. A name on the keep list that no
# session on this machine has may be a typing error, so the listing stops before
# it opens any. For that it looks at the names in niwa's records of every
# workspace that niwa's own config file lists.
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
  printf 'finished-list.sh: %s\n' "$1" >&2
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

switch=$HOME/.config/tsukumogami/remove-finished-sessions
if [ ! -e "$switch" ] && [ ! -L "$switch" ]; then
  # shellcheck disable=SC2016
  stop 'nothing was looked at, because this machine has no keep list yet; write it with these two commands, with one line "keep <name>" for each session that nobody may open:
  mkdir -p ~/.config/tsukumogami
  printf "off\nkeep <name>\n" >~/.config/tsukumogami/remove-finished-sessions
It says off, so nothing is removed. Without such a session, leave the keep line out.
The director writes two more lists beside it; docs/finished-sessions.md says how.'
fi

# One session for each instance: its path, its sessions' ids and the name to
# show. niwa isn't asked, because most of its commands start its watcher.
set -- .niwa/sessions/*.json
[ -e "$1" ] || stop "niwa has no session records here"
# shellcheck disable=SC2016
jq -rs --argjson n "$#" '
  if length != $n or any(.[]; type != "object" or (.instance_path | type) != "string" or (.session_id | type) != "string")
    then error("odd") else group_by(.instance_path) end
  | length, (.[] | (.[0].instance_path | rtrimstr("/")), (map(.session_id) | join(" ")), (.[0] | .session_name // .instance_name // "a session without a name"
      | tostring | gsub("[\\p{Cf}\\p{Co}\\p{Cn}\\p{Zl}\\p{Zp}]"; "?")))
  | if type == "string" and test("[[:cntrl:]]") then error("odd") else . end' "$@" >"$tmp/units" ||
  stop "niwa's session records can't be read"
units=
read -r units <"$tmp/units"

# names FOLDER: adds the names of a workspace's sessions to $tmp/names, from
# niwa's records of them. A workspace that's gone, or has no records, has none.
names() {
  [ -e "$1/.niwa/sessions" ] || {
    # Not there, or in a folder that can't be read?
    up=$1/.niwa/sessions
    while [ ! -e "$up" ] && [ -n "$up" ]; do up=${up%/*}; done
    [ -x "${up:-/}" ]
    return
  }
  [ -r "$1/.niwa/sessions" ] && [ -x "$1/.niwa/sessions" ] || return 1
  set -- "$1"/.niwa/sessions/*.json
  [ -e "$1" ] || return 0
  jq -rs --argjson n "$#" 'if length != $n then error("odd") else .[] end
    | (.session_name // empty), (.instance_path | rtrimstr("/") | sub(".*/"; ""))' "$@" >>"$tmp/names" 2>/dev/null
}
# unmatched: the names of the keep list that no session found so far has.
unmatched() {
  while IFS= read -r k; do
    grep -qxF -e "$k" "$tmp/names" || printf '%s\n' "$k"
  done <"$tmp/keeps" >"$tmp/missing" || stop "the temporary folder can't be written to"
}
# A line that over.sh can't read stops it for every session, before it opens one.
if [ -f "$switch" ] && [ -r "$switch" ]; then
  sed -n 's/^keep \([A-Za-z0-9._+-]\{1,\}\)$/\1/p' "$switch" >"$tmp/keeps" && true >"$tmp/names" || stop "the keep list can't be read"
  names . || stop "niwa's session records can't be read"
  unmatched
  if [ -s "$tmp/missing" ]; then
    # The keep list is the machine's, so the name may belong to another
    # workspace. That config file can hold more than paths: only those are kept.
    elsewhere=known
    config=${XDG_CONFIG_HOME:-$HOME/.config}/niwa/config.toml
    # shellcheck disable=SC2016
    jq -Rnr 'reduce inputs as $l ({n: 0, roots: []};
        if $l | test("^\\s*\\[") then
          .in = ($l | test("^\\s*\\[registry\\.([A-Za-z0-9_-]+|\"[^\"\\\\]*\")\\]\\s*$"))
          | if .in then .n += 1
            elif ($l | test("registry")) and ($l | test("^\\s*\\[registry\\]\\s*$") | not) then error("odd") else . end
        elif .in and ($l | test("^\\s*root\\s*=")) then
          .roots += [($l | capture("^\\s*root\\s*=\\s*\"(?<p>/[^\"\\\\]*)\"\\s*$") | .p) // error("odd")]
        elif $l | test("^\\s*[\"\u0027]?registry") then error("odd") else . end)
      | if .n == 0 or .n != (.roots | length) then error("odd") else .roots[] end' <"$config" >"$tmp/roots" 2>/dev/null || elsewhere=
    while [ -n "$elsewhere" ] && IFS= read -r root; do
      names "$root" || elsewhere=
    done <"$tmp/roots"
    unmatched
    list=$(tr '\n' ' ' <"$tmp/missing" | sed 's/ $//; s/ /, /g')
    fix="correct the name in $switch, or delete the line if that session is gone"
    [ -z "$list" ] || [ -n "$elsewhere" ] ||
      stop "nothing was looked at: the keep list names $list, which no session of this workspace has, and it can't be told whether one in another workspace on this machine has it; $fix"
    [ -z "$list" ] || stop "nothing was looked at: the keep list names $list, but no session on this machine has that name; $fix"
  fi
fi

# Claude Code keeps one file for each running session. A session that runs is in
# use, also between two turns, and niwa never removes it.
in_use=known
{ true >"$tmp/live"; } 2>/dev/null || stop "the temporary folder can't be written to"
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
  # A run that a session on the list of those never searched holds isn't opened.
  for f in $(sed -n 's/^\([0-9a-f-]\{36\}\).*$/\1/p' "$HOME/.config/tsukumogami/sessions-never-searched" 2>/dev/null); do
    f=${KOTO_HOME:-$HOME/.koto}/sessions/$last/ctx/koto/links/held-by/anchor-$f
    if [ -e "$f" ] || [ -L "$f" ]; then
      echo "(left out, because a session that's never searched holds that run)"
      return 0
    fi
  done
  grep -E '"type": ?"request_store\.result"' "${KOTO_HOME:-$HOME/.koto}/sessions/$last/koto-$last.state.jsonl" >"$tmp/result" 2>/dev/null &&
    jq -rs 'last | .payload.result.payload.reason // "" | tostring
      | gsub("[\\p{C}\\p{Zl}\\p{Zp}]+"; " ") | if length > 200 then "..." + .[-200:] else . end' "$tmp/result" 2>/dev/null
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
for f in unread unread.fields unread.koto reasons go goauto wait waitauto stay unsure working between; do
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
  # Only what's counted below: not what the line automatic would change.
  case $group in stay | unsure) printf '%s\n' "$reason" >>"$tmp/reasons" || stop "the temporary folder can't be written to" ;; esac
done <"$tmp/units"
[ "$shown" = "$units" ] || stop "niwa has records of $units instances, but only $shown could be looked at"

first=
{ [ ! -f "$switch" ] || read -r first <"$switch"; } 2>/dev/null
# count TEXT...: how many sessions below stay for one of these reasons.
count() {
  printf '%s\n' "$@" >"$tmp/texts"
  grep -cF -f "$tmp/texts" "$tmp/reasons"
}
bad_logs=$(count "one of koto's logs on this machine ends in half a line" "koto's logs on this machine can't all be read" \
  "couldn't check: koto's runs can't all be searched: " "couldn't check: can't read all folders of koto's runs (")
[ "$bad_logs" = 0 ] || [ -s "$tmp/go" ] || [ -s "$tmp/goauto" ] ||
  echo "Nothing can be removed now: one of koto's logs on this machine ends in half a line or can't be read. Tell this machine's director."
case $first in
off) echo "Removing finished sessions is switched off on this machine. Nothing below will be removed." ;;
on) echo "Removing finished sessions is switched on on this machine." ;;
*) echo "$switch, which switches removal on, can't be used, so nothing will be removed." ;;
esac
[ -s "$tmp/go" ] && what="some sessions below stay" || what="nothing is removed"
if [ -s "$tmp/unread.fields" ]; then
  echo
  echo "koto's list of open questions has a field that these scripts don't know, so $what:"
  sort -u "$tmp/unread.fields" | sed 's/^/  - /'
  echo "A newer koto probably added it. Somebody has to look at what it means and add it to over.sh."
  echo
fi
if grep -qx unnamed "$tmp/unread" 2>/dev/null; then
  echo
  echo "koto can't read all of its records, so $what. They aren't named here, because some"
  echo "sessions on this machine are never searched. Run this listing again first, in case the"
  echo "shared store was out of reach. If it still says this, tell this machine's director. A"
  echo "session that such a record may concern stays until koto can read it."
  echo
elif [ -s "$tmp/unread" ]; then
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
[ "$in_use" = known ] || echo "Which sessions are in use couldn't be read for all of them, so some below may be in use."

group() {
  echo
  echo "$1 ($(grep -c '^  [^ ]' "$2"))"
  cat "$2"
}
n=$(count "couldn't check: koto's index of answers isn't marked complete")
[ "$n" = 0 ] || printf '\n%s\n' "Couldn't be checked because koto's index of answers isn't marked complete: $n"
[ "$bad_logs" = 0 ] || printf '\n%s\n' "Couldn't be checked because one of koto's logs on this machine ends in half a line or can't be read: $bad_logs. Tell this machine's director."
n=$(count "was continued on another machine" "runs-continued-elsewhere" "koto's logs don't say on which machine" "so it can't be told where it ran" \
  "koto's logs of its runs, or of the session that started it, can't be read" "koto can't say what this machine is called" "a version.json of koto's, beside the log of a run,")
[ "$n" = 0 ] || printf '\n%s\n' "Stay because a run was continued on another machine, or because that can't be told: $n"
n=$(count "kept: ~/.config/tsukumogami/sessions-never-searched names it")
[ "$n" = 0 ] || printf '\n%s\n' "Stay because the list of sessions that are never searched names them: $n"
n=$(count "couldn't check: ~/.config/tsukumogami/sessions-never-searched")
[ "$n" = 0 ] || printf '\n%s\n' "Couldn't be checked because the list of sessions that are never searched can't be used, or names the session that started them: $n"
n=$(count "nobody confirmed that no koto run it made outside its own folders has an open question to the owner or an unread answer")
[ "$n" = 0 ] || printf '\n%s\n' "Stay until the manager confirms that no koto run made outside the session's own folders has an open question to the owner or an unread answer: $n"
n=$(count "nobody confirmed that its koto run stayed on this machine")
[ "$n" = 0 ] || printf '\n%s\n' "Stay until the manager confirms that the session's run stayed on this machine: $n"
n=$(count "kept: a koto run that asked the owner something isn't here any more")
[ "$n" = 0 ] || printf '\n%s\n' "Stay because a koto run that asked the owner something isn't here any more: $n"
n=$(count "kept: its transcripts name a koto run that isn't here any more and in which the owner was asked something")
[ "$n" = 0 ] || printf '\n%s\n' "Stay because their transcripts name a koto run that isn't here any more and in which the owner was asked something: $n"
n=$(count "koto can't say whether a koto run that asked the owner something is gone" \
  "the session's transcripts can't be searched for a koto run that asked the owner something")
[ "$n" = 0 ] || printf '\n%s\n' "Couldn't be checked for a koto run that asked the owner something and is gone: $n"
group "Would go" "$tmp/go"
group "Would go with the line automatic too" "$tmp/goauto"
[ ! -s "$tmp/wait" ] || group "Finished, but stays because of koto's version" "$tmp/wait"
[ ! -s "$tmp/waitauto" ] || group "Finished with the line automatic, but stays because of koto's version" "$tmp/waitauto"
group "Stays" "$tmp/stay"
group "Couldn't check" "$tmp/unsure"
group "In use, between turns" "$tmp/between"
group "In use, working" "$tmp/working"
}
