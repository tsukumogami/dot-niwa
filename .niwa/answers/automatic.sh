# shellcheck shell=sh disable=SC2154
# (SC2154: over.sh sets the variables read here.)
# .niwa/answers/automatic.sh: calls a session finished without anybody's word.
# over.sh reads this file only when the switch file has the line `automatic`,
# and uses its functions; it isn't a command of its own.
#
# It reads the koto runs that were opened inside the session's instance:
#
#   - every one of them has ended, and one that's a part of another run ended as
#     done or done_already_complete;
#   - in each folder, the last run ended as done, or as done_blocked and its
#     pull request was merged, as below;
#   - an earlier run in the same folder is settled by a later one there on the
#     same branch. Otherwise it counts only if it ended as done, and its pull
#     request or its branch is still there to be asked about. Any other end keeps
#     the session, also when its pull request was merged: its folder has moved
#     on, so nobody can say whether that was all of its work. The branch is the
#     one in koto's record of the run. A run whose branch koto didn't record
#     matches no other;
#   - no result of these runs names something that somebody still has to do,
#     unless a later run settled it. A run that only waits for a person to merge
#     its own pull request is settled once that's merged; closed isn't enough;
#   - the very last run has a pull request, and it was merged;
#   - no pull request that any of the runs named is open;
#   - for some hours no run ended, none of these pull requests was merged, and
#     nothing was written in the session. over.sh has the numbers.
#
# A blocked run counts only when it stopped while it verified the change or
# waited for its checks, and somebody then merged exactly what it had made: a
# pull request of the branch checked out in its folder, merged after the run
# began, whose last commit is the last commit there. A commit made later keeps
# the session. The default branch and a pull request from a fork don't count.
#
# It can't tell a finished session from one whose next task nobody has written
# down yet. The keep list is for those.

# The states a run can be blocked from and still have finished its change.
# Anything else, and a state that isn't known here, keeps the session.
checking="verification verification_plan verification_ready verification_deferred ci_monitor ci_pass_counting"

# in_log PATTERN: the lines of $log that have it, in $tmp/out, and one more as the last,
# which jq_whole looks for and takes away: grep may end well although a full disk swallowed
# its answer. macOS's grep can end with 0 although it couldn't read one of the files.
in_log() {
  { echo '{"type":"transitioned","end":{"type":"variable_captured"}}' >"$tmp/log.end"; } 2>/dev/null ||
    unsure "the temporary folder can't be written to"
  run grep -hE "$1" "$log" "$tmp/log.end" && [ ! -s "$tmp/err" ]
}
jq_whole='def whole: if .[-1].end.type? == "variable_captured" then .[:-1] else error("odd") end; '

# last_result NAME STATE: reads the end of a run from its own log, where koto
# keeps it: the pull request it names, or none, in $named_pr, the state it was in
# before the end, in $before, and in $waits whether it still waits for a person
# to merge that same pull request: `waiting` is its address and ":human", and
# nothing else, however often. Any other entry there is something it still owes.
last_result() {
  log=${KOTO_HOME:-$HOME/.koto}/sessions/$1/koto-$1.state.jsonl
  [ -f "$log" ] && [ ! -L "$log" ] || unsure "the log of this session's koto run $1 can't be read"
  in_log '"type": ?"(transitioned|directed_transition|rewound|request_store\.result)"' ||
    unsure "the log of this session's koto run $1 can't be read"
  # The end the log gives has to be the one koto listed, and the result has to
  # come after it. release_issue only gives the issue back.
  # shellcheck disable=SC2016
  word jq -rs --arg s "$2" "$jq_owed$jq_whole"'
    whole | to_entries as $e
    | [$e[] | select(.value.type | IN("transitioned", "directed_transition", "rewound"))] as $moves
    | ($e | map(select(.value.type == "request_store.result")) | last) as $r
    | ($moves | last) as $end
    | if $end == null or $r == null or $end.value.payload.to != $s or $r.key < $end.key
        or ($r.value.payload.result.payload | type) != "object" then error("odd") else $r.value.payload.result.payload end
    | . as $p
    | (if $end.value.payload.from == "release_issue"
       then ($moves[-2].value | if .payload.to == "release_issue" then . else error("odd") end) else $end.value end) as $b
    | (if $p.pr == null or $p.pr == "" then "none"
       elif ($p.pr | type) == "string" and ($p.pr | test("^https://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/pull/[0-9]+$"))
       then $p.pr | ltrimstr("https://github.com/") | sub("/pull/"; "#") else error("odd") end)
      + " " + (if $b.type == "transitioned" and ($b.payload.from | type == "string" and test("^[a-z0-9_]+$")) then $b.payload.from else "unknown" end)
      + " " + (if $p | nothing_owed then "no"
         elif ($p.pr | type) == "string" and $p.pr != "" and ($p.waiting | type) == "string" and ($p | del(.waiting) | nothing_owed)
           and ($p.waiting | split(",") | all(.[]; . == $p.pr + ":human")) then "waits"
         else "something" end)' "$tmp/out" ||
    unsure "the log of this session's koto run $1 can't be read"
  named_pr=${out%% *}
  before=${out#* }
  before=${before% *}
  waits=${out##* }
}
# owes_nothing NAME: goes on only when the result just read names nothing.
owes_nothing() {
  case $waits in no | waits) ;; *) unfinished "the result of its koto run $1 names something that's still to be done" ;; esac
}

# branch_of NAME: the branch the run worked on, from koto's record of it, in
# $on_branch. Empty when koto recorded none, or more than one.
branch_of() {
  log=${KOTO_HOME:-$HOME/.koto}/sessions/$1/koto-$1.state.jsonl
  on_branch=
  in_log '"type": ?"variable_captured"' || unsure "the log of this session's koto run $1 can't be read"
  word jq -rs "$jq_whole"'[whole[] | select(.type == "variable_captured" and .payload.key == "BRANCH") | .payload.value | select(. != "")] | unique
    | if length == 1 and (.[0] | type == "string" and test("^[A-Za-z0-9._/+@#=-]+$")) then "on " + .[0] else "unknown" end' "$tmp/out" ||
    unsure "the log of this session's koto run $1 can't be read"
  case $out in "on "*) on_branch=${out#on } ;; esac
}

# earlier_run: a run that isn't the last one in its folder.
earlier_run() {
  last_result "$name" "$ending"
  settled=no
  if [ -n "$on_branch" ]; then
    # shellcheck disable=SC2016
    word jq -Rrs --arg l "$dir	$on_branch" 'if split("\n") | any(.[]; . == $l) then "yes" else "no" end' "$tmp/later" ||
      unsure "koto's list of this session's runs can't be read"
    settled=$out
  fi
  if [ "$settled" = yes ]; then
    waits=no
    [ "$named_pr" = none ] || ask_about named "${named_pr%"#"*}" "#${named_pr#*"#"}" none
    return 0
  fi
  owes_nothing "$name"
  if [ "$ending" = "done" ] && [ "$named_pr" != none ]; then
    ask_about named "${named_pr%"#"*}" "#${named_pr#*"#"}" none
    return 0
  fi
  [ -n "$on_branch" ] || unsure "koto didn't record the branch of its earlier run $name, which ended as $ending"
  [ "$ending" = "done" ] || unfinished "its earlier koto run $name ended as $ending, and no later run on its branch finished that"
  # over.sh asks about the branches that are there.
  word git -C "$dir" rev-parse --absolute-git-dir || unsure "the folder of its koto run $name can't be read"
  if ! read_git "$out" rev-parse --verify "refs/heads/$on_branch" || ! line "$tmp/out"; then
    unsure "its earlier koto run $name named no pull request, and its branch is gone"
  fi
}

# ask_about KIND REPOSITORY PLACE COMMIT: one more line for merged_since.
ask_about() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$which" "$1" "$began" "$2" "$3" "$4" "$waits" >>"$tmp/ask" ||
    unsure "the temporary folder can't be written to"
  asks=$((asks + 1))
}

# ended_by_itself: the part this machine's own records answer. Leaves what to
# ask GitHub in $tmp/ask, one line for each run that needs it: last or other;
# done or blocked for the last run of a folder, and named for an earlier one,
# whose pull request only mustn't be open; when the run began, repository, # and
# a pull request's number or a branch, the run's last commit or none, and whether
# it waits for the merge.
ended_by_itself() {
  ask_koto session list --execution-dir "$inst" || unsure "koto can't list the runs of this session"
  # shellcheck disable=SC2016
  word jq -rs '
    if length != 1 or (.[0].sessions | type) != "array" then error("odd") else .[0].sessions end
    | map(select(.kind != "anchor" and .kind != "anchor-close"))
    | if any(.[]; ([.id, .state, .status, .execution_dir] | any(.[]; type != "string" or test("[[:cntrl:]]")))
        or (.id | test("^[A-Za-z0-9_-][A-Za-z0-9._-]*$") | not)) then error("odd") else . end
    | (map(select(.status != "terminal")) | first) as $open
    | (map(select(.parent_workflow != null and (.state | IN("done", "done_already_complete") | not))) | first) as $bad
    | if length == 0 then "none"
      elif $open != null then "open \($open.id)" elif $bad != null then "part \($bad.id) \($bad.state)" else "ended" end' "$tmp/out" ||
    unsure "koto's list of this session's runs can't be read"
  case $out in
  none) unfinished "nobody has recorded its work as finished, and it has no koto run" ;;
  "open "*) unfinished "its koto run ${out#open } hasn't ended" ;;
  "part "*)
    out=${out#part }
    unfinished "its koto run ${out%% *}, a part of another run, ended as ${out#* }"
    ;;
  esac
  mv "$tmp/out" "$tmp/list" || unsure "koto's list of this session's runs can't be read"
  # Every run, the last one first, and which place it has in its folder.
  run jq -r "$jq_time"'
    [.sessions[] | select(.kind != "anchor" and .kind != "anchor-close" and .parent_workflow == null)
      | . + {t: (.finished_at | t), b: (.created_at | t)}]
    | if length == 0 then error("odd") else group_by(.execution_dir) end
    | map(sort_by(-.t) | length as $n | to_entries
        | map(.value + {place: (if $n == 1 then "only" elif .key == 0 then "last" else "earlier" end)}))
    | add | sort_by(-.t) | .[] | .id, .state, .created_at, .finished_at, .execution_dir, .place' "$tmp/list" ||
    unsure "koto's list of this session's runs can't be read"
  mv "$tmp/out" "$tmp/runs" || unsure "koto's list of this session's runs can't be read"
  word jq '[.sessions[] | select(.kind != "anchor" and .kind != "anchor-close" and .parent_workflow == null)] | length' "$tmp/list" ||
    unsure "koto's list of this session's runs can't be read"
  ran_here=$out

  { true >"$tmp/ask" && true >"$tmp/later"; } || unsure "the temporary folder can't be written to"
  which=last
  latest=
  merged_at=
  looked=0
  asks=0
  while IFS= read -r name && IFS= read -r ending && IFS= read -r began && IFS= read -r ended_at && IFS= read -r dir && IFS= read -r place; do
    latest=${latest:-$ended_at}
    looked=$((looked + 1))
    [ "$place" = only ] || branch_of "$name"
    case $place:$ending in
    earlier:*) earlier_run ;;
    *:done)
      last_result "$name" "$ending"
      owes_nothing "$name"
      if [ "$named_pr" = none ]; then
        [ "$which" != last ] || unfinished "its last koto run opened no pull request"
      else
        ask_about "done" "${named_pr%"#"*}" "#${named_pr#*"#"}" none
      fi
      ;;
    *:done_blocked)
      last_result "$name" "$ending"
      owes_nothing "$name"
      case " $checking " in
      *" $before "*) ;;
      *) unfinished "its koto run $name was blocked before its change was checked" ;;
      esac
      word git -C "$dir" rev-parse --absolute-git-dir || unsure "the folder of its koto run $name can't be read"
      g=$out
      if ! read_git "$g" symbolic-ref -q --short HEAD || ! line "$tmp/out"; then
        unsure "its koto run $name can't be matched with a pull request"
      fi
      branch=$out
      default_branch "$g"
      if [ "$branch" = "$default" ]; then
        unsure "its koto run $name can't be matched with a pull request"
      fi
      if ! read_git "$g" rev-parse --verify HEAD || ! line "$tmp/out"; then
        unsure "its koto run $name can't be matched with a pull request"
      fi
      commit=$out
      if [ "$named_pr" != none ]; then
        ask_about blocked "${named_pr%"#"*}" "#${named_pr#*"#"}" "$commit"
      else
        word git --git-dir="$g" config --local --get remote.origin.url ||
          unsure "one of its repositories doesn't say where it comes from"
        slug_of "$out"
        ask_about blocked "$slug" "$branch" "$commit"
      fi
      ;;
    *) unfinished "its koto run $name ended as $ending" ;;
    esac
    which=other
    [ "$place" != only ] && [ -n "$on_branch" ] || continue
    printf '%s\t%s\n' "$dir" "$on_branch" >>"$tmp/later" || unsure "the temporary folder can't be written to"
  done <"$tmp/runs"
  [ "$looked" = "$ran_here" ] && [ "$asks" -gt 0 ] || unsure "koto's list of this session's runs can't be read"
  rested "$latest"
}

# rested TIME: nothing happened for long enough, neither at TIME nor in the
# session itself. A message it hasn't answered keeps it, however old. For a
# request nobody closed it takes longer. The reason says when it's over.
rested() {
  hours=$idle_hours
  [ -z "$answered" ] || hours=$request_hours
  # shellcheck disable=SC2016
  word jq -nr --arg a "$1" --arg b "$active" --arg c "$told" --arg d "$answered" --argjson h "$hours" "$jq_time"'
    ([$a, $b, $c, $d] | map(select(. != "") | t) | max + $h * 3600) as $due
    | if ($c | t) > ($b | t) then "unanswered" elif now >= $due then "yes" else $due | strftime("%Y-%m-%d %H:%M UTC") end' ||
    unsure "a recorded time can't be read"
  case $out in
  yes) ;;
  unanswered) unfinished "it was told something after its last turn" ;;
  *)
    [ -z "$answered" ] || unfinished "its koto request was never closed; if nothing else happens it may go from $out on"
    unfinished "its last work was less than $hours hours ago; it may go from $out on"
    ;;
  esac
}

# merged_since: what GitHub knows about the lines of $tmp/ask. Leaves the time of
# the last merge in $merged_at, and in $waited what a run waited for.
merged_since() {
  [ "$asks" -le 40 ] || unsure "it has more koto runs than can be looked up at once"
  # shellcheck disable=SC2016
  word jq -nRr --argjson n "$asks" '[inputs | split("\t")] | if length != $n or any(.[]; length != 7) then error("odd") else to_entries end
    | "query{" + (map((.value[3] | split("/")) as $r
        | "r\(.key):repository(owner:\($r[0] | @json),name:\($r[1] | @json)){"
        + (if .value[4] | startswith("#") then "one:pullRequest(number:\(.value[4][1:])){state mergedAt headRefOid isCrossRepository}"
           else "merged:pullRequests(headRefName:\(.value[4] | @json),states:MERGED,first:20,"
             + "orderBy:{field:UPDATED_AT,direction:DESC}){nodes{state mergedAt headRefOid isCrossRepository}}" end) + "}") | join(" ")) + "}"' \
    "$tmp/ask" || unsure "its pull requests can't be looked up"
  ask_github "$out"
  # For a finished run, the pull request it named counts whenever it was merged.
  # For a blocked one, only a merge of its own last commit after it began does.
  # shellcheck disable=SC2016
  word jq -rs --rawfile ask "$tmp/ask" "$jq_time"'
    ($ask | split("\n") | map(select(. != "") | split("\t"))) as $ask
    | if length != 1 or .[0].errors != null or (.[0].data | type) != "object" then error("odd") else .[0].data end
    | . as $data
    | [$ask | to_entries[] | .value as $a | $data["r\(.key)"]
        | (if ($a[4] | startswith("#")) then [.one] else .merged.nodes end)
        | if type != "array" then error("odd") else . end
        | map(if (.isCrossRepository | type) != "boolean" or (.headRefOid | type) != "string" or (.state | IN("MERGED", "CLOSED", "OPEN") | not)
            then error("odd") else . end)
        | if any(.[]; .state == "OPEN") then {no: "open"} else
            map(select(.state == "MERGED") | .mergedAt |= t)
            | if $a[1] == "blocked" then
                map(select(.headRefOid == $a[5] and (.isCrossRepository | not) and .mergedAt > ($a[2] | t))) else . end
            | if length > 0 then {t: (map(.mergedAt) | max)} elif $a[1] == "blocked" then {no: "unmerged"}
              elif $a[6] == "no" then {no: "closed"} else {no: "waits"} end end
        | . + {last: ($a[0] == "last")}
        | if .t != null and $a[6] != "no" then
            .w = "; waited for a person to merge https://github.com/\($a[3])/pull/\($a[4][1:]); merged on \(.t | strftime("%Y-%m-%d"))" else . end]
    | if any(.[]; .no == "open") then "open"
      elif any(.[]; .no == "waits") then "waits"
      elif any(.[]; .no == "unmerged" or (.last and .no != null)) then "unmerged"
      else ([.[].t | values] | max | todate) + ([.[].w | values] | unique | join("")) end' "$tmp/out" ||
    unsure "GitHub's answer about its pull requests can't be read"
  case $out in
  open) unfinished "a pull request of one of its koto runs is still open" ;;
  unmerged) unfinished "a koto run ended without a merged pull request of its last commit" ;;
  waits) unfinished "a koto run waited for a person to merge its pull request, and that was closed instead" ;;
  esac
  merged_at=${out%%;*}
  # shellcheck disable=SC2034 # over.sh reads it.
  waited=${out#"$merged_at"}
  rested "$merged_at"
}

# The end of automatic.sh.
