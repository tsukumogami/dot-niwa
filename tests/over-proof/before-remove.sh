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
#      included.
#   2. The loose text files in the session's job folder, under tmp, are copied
#      to ~/.local/share/finished-session-notes/<session name>/, readable by
#      this account only. LEFT-OUT.txt there names what wasn't copied: links,
#      repositories, builds, binaries, large files, and whatever looks like
#      settings or a sign-in. A copy that fails, runs out of time or has too
#      much to copy keeps the session.
#
# docs/finished-sessions.md describes all of this.
set -u
LC_ALL=C
export LC_ALL
PATH="$PATH:$HOME/.tsuku/tools/current:$HOME/.tsuku/bin"
umask 077

keep_secs=900      # how long a session kept here isn't asked about again
all_secs=16        # for everything here; niwa stops this script after 20
start_secs=8       # this long into a pass, no other session is looked at
pass_gap=35        # seconds after which a look belongs to a new pass
max_file=1048576   # bytes in one file
max_total=52428800 # bytes in one session's copy
max_files=2000
started=$(date +%s)

keep() {
  printf '%s\n' "$1"
  exit 2
}

[ "${NIWA_REMOVE_STEP-}" = reap ] || exit 0
[ "${NIWA_REMOVE_SESSIONS_ENDED-}" != 1 ] || exit 0
inst=${NIWA_REMOVE_PATH-}
inst=${inst%/}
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
# stays kept for a while with the same reason. A yes is never remembered.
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
# A dispatch waits for the whole pass, removals included. So of several finished
# sessions only the first few go in one pass, and the rest in the next.
since=
[ ! -f "$memory/.pass" ] || read -r since 2>/dev/null <"$memory/.pass"
case $since in '' | *[!0-9]* | ???????????*) since=0 ;; esac
if [ "$started" -lt "$since" ] || [ $((started - since)) -ge "$pass_gap" ]; then
  { mkdir -p "$memory" && echo "$started" >"$memory/.pass"; } 2>/dev/null ||
    keep "couldn't check: the time a pass takes can't be noted"
elif [ $((started - since)) -ge "$start_secs" ]; then
  keep "couldn't check: the time for one pass was used up; it's looked at in one of the next"
fi
# In place while this runs, for a run niwa has to stop.
remember "couldn't check: the last look before removing it didn't finish in time"

if ! why=$(sh "${0%/*}/over.sh" late </dev/null 2>/dev/null); then
  why=$(printf '%s\n' "$why" | tail -n 1)
  why=${why:-"couldn't check: the late check gave no reason"}
  remember "$why"
  keep "$why"
fi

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

# copy_folder DIR REL: copies the loose text files of DIR, REL being its path
# in the copy, "" or ending in a slash. Folders to go into are added to $queue.
copy_folder() {
  made=
  for f in "$1"/* "$1"/.[!.]* "$1"/..?*; do
    seen=$((seen + 1))
    if [ $((seen % 25)) = 0 ] && [ $(($(date +%s) - started)) -ge "$all_secs" ]; then
      failed "it took too long"
    fi
    base=${f##*/}
    rel=$2$base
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
    size=$(wc -c 2>/dev/null <"$f" | tr -d ' ')
    case $size in '' | *[!0-9]*) failed "a file can't be read" ;; esac
    if [ "$size" -gt "$max_file" ]; then
      skip "larger than $max_file bytes" "$rel"
      continue
    fi
    # A text file has no zero byte.
    if [ "$(tr -d '\000' 2>/dev/null <"$f" | wc -c | tr -d ' ')" != "$size" ]; then
      skip "not a text file" "$rel"
      continue
    fi
    grep -Eiq -e 'gh[pousr]_[a-z0-9]{20}|github_pat_|sk-ant-|AKIA[A-Z0-9]{12}|PRIVATE KEY-----' \
      -e '(secret|token|password|access_key|api_key)[a-z_]*["'\'']?[=:]["'\'' ]*[a-z0-9+/_-]{16}' "$f" 2>/dev/null
    case $? in
    0)
      skip "seems to hold a sign-in" "$rel"
      continue
      ;;
    1) ;;
    *) failed "a file can't be read" ;;
    esac
    files=$((files + 1))
    total=$((total + size))
    if [ "$files" -gt "$max_files" ] || [ "$total" -gt "$max_total" ]; then
      failed "there are more than $max_files files or $max_total bytes"
    fi
    if [ -z "$made" ]; then
      mkdir -p "$part/tmp/$2" 2>/dev/null || failed "the disk may be full"
      made=yes
    fi
    cp "$f" "$part/tmp/$rel" 2>/dev/null || failed "a file can't be read, or the disk is full"
  done
}

for id in ${NIWA_SESSION_IDS-}; do
  short=$(printf '%.8s' "$id")
  job=$HOME/.claude/jobs/$short
  if [ ! -e "$job" ] && [ ! -L "$job" ]; then continue; fi
  [ -d "$job" ] && [ ! -L "$job" ] || failed "the job folder isn't a folder"
  [ "$(jq -r '.sessionId // ""' "$job/state.json" 2>/dev/null)" = "$id" ] ||
    failed "the job folder doesn't say it's this session's"
  if [ ! -e "$job/tmp" ] && [ ! -L "$job/tmp" ]; then continue; fi
  [ -d "$job/tmp" ] && [ ! -L "$job/tmp" ] && [ -r "$job/tmp" ] && [ -x "$job/tmp" ] ||
    failed "the job folder's tmp can't be read"

  # Its place is the session's name. A copy somebody else made under that name,
  # or one of an earlier session, stays: this one then gets its id added.
  name=$(jq -r '.session_name // .instance_name // ""' ".niwa/sessions/$id.json" 2>/dev/null)
  case $name in '' | .* | *[!A-Za-z0-9._+-]*) failed "the session's name isn't recorded" ;; esac
  first="Notes of session $id"
  for place in "$store/$name" "$store/$name-$short" ""; do
    [ -n "$place" ] || failed "another copy is in its place"
    if [ ! -e "$place" ] && [ ! -L "$place" ]; then break; fi
    if [ ! -L "$place" ] && [ "$(head -n 1 "$place/LEFT-OUT.txt" 2>/dev/null)" = "$first" ]; then break; fi
  done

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
  : 2>/dev/null >"$queue" || failed "the disk may be full"
  copy_folder "$job/tmp" ""
  # The queue grows while it's read, so folders inside folders get their turn.
  while IFS= read -r dir; do copy_folder "$job/tmp/$dir" "$dir/"; done <"$queue"
  # Only a whole copy gets the name. One of this session's own from an earlier
  # pass gives way to it.
  rm -f "$queue" && rm -rf "$place" 2>/dev/null
  if [ -e "$place" ] || ! mv "$part" "$place" 2>/dev/null; then failed "the copy can't be put in its place"; fi
  part=
done

rm -f "$memory/$unit"
echo "finished: checked again, and $files of its notes copied"
