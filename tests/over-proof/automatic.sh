# shellcheck shell=sh disable=SC2154
# (SC2154: over.sh sets the variables read here.)
# .niwa/answers/automatic.sh: calls a session finished without anybody's word.
# over.sh reads this file only when the switch file has the line `automatic`,
# and uses its functions; it isn't a command of its own.
#
# It reads the koto runs that were opened inside the session's instance:
#
#   - every one of them has ended;
#   - in each folder, the last run ended as done, or as done_blocked and the
#     pull request of the branch checked out there merged afterwards. The
#     default branch and a pull request from a fork don't count. An
#     earlier run in the same folder is settled by that one;
#   - the very last run has a pull request, and it was merged;
#   - no pull request of any of these runs is open;
#   - for six hours no run ended, none of these pull requests was merged, and
#     nothing was written in the session.
#
# It can't tell a finished session from one whose next task nobody has written
# down yet. The keep list is for those.

idle_secs=21600

# ended_by_itself: the part this machine's own records answer. Leaves what to
# ask GitHub in $tmp/ask, one line for each folder: last or other, when its run
# ended, repository, then # and a pull request's number, or a branch.
ended_by_itself() {
  ask_koto session list --execution-dir "$inst" || unsure "koto can't list the runs of this session"
  # shellcheck disable=SC2016
  word jq -rs '
    if length != 1 or (.[0].sessions | type) != "array" then error("odd") else .[0].sessions end
    | map(select(.kind != "anchor" and .kind != "anchor-close"))
    | if any(.[]; ([.id, .state, .status, .execution_dir] | any(.[]; type != "string" or test("[[:cntrl:]]")))
        or (.id | test("^[A-Za-z0-9._-]+$") | not)) then error("odd") else . end
    | (map(select(.status != "terminal")) | first) as $open
    | if length == 0 then "none"
      elif $open != null then "open \($open.id)" else "ended" end' "$tmp/out" ||
    unsure "koto's list of this session's runs can't be read"
  case $out in
  none) unfinished "nobody has recorded its work as finished, and it has no koto run" ;;
  "open "*) unfinished "its koto run ${out#open } hasn't ended" ;;
  esac
  mv "$tmp/out" "$tmp/list" || unsure "koto's list of this session's runs can't be read"
  # The last run in each folder, the very last one first.
  run jq -r "$jq_time"'
    [.sessions[] | select(.kind != "anchor" and .kind != "anchor-close" and .parent_workflow == null)
      | . + {t: (.finished_at | t)}]
    | if length == 0 then error("odd") else group_by(.execution_dir) end
    | map(max_by(.t)) | sort_by(-.t) | .[] | .id, .state, .finished_at, .execution_dir' "$tmp/list" ||
    unsure "koto's list of this session's runs can't be read"
  mv "$tmp/out" "$tmp/runs" || unsure "koto's list of this session's runs can't be read"
  word jq '[.sessions[] | select(.kind != "anchor" and .kind != "anchor-close" and .parent_workflow == null) | .execution_dir]
    | unique | length' "$tmp/list" || unsure "koto's list of this session's runs can't be read"
  folders=$out

  true >"$tmp/ask" || unsure "the temporary folder can't be written to"
  which=last
  latest=
  looked=0
  asks=0
  while IFS= read -r name && IFS= read -r state && IFS= read -r ended_at && IFS= read -r dir; do
    latest=${latest:-$ended_at}
    looked=$((looked + 1))
    case $state in
    done)
      ask_koto status "$name" || unsure "koto can't read this session's run $name"
      word jq -rs 'if length != 1 or (.[0].result.payload | type) != "object" then error("odd") else .[0].result.payload.pr end
        | if . == null or . == "" then "none"
          elif type == "string" and test("^https://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/pull/[0-9]+$")
          then ltrimstr("https://github.com/") | sub("/pull/"; "\t#") else error("odd") end' "$tmp/out" ||
        unsure "koto can't read this session's run $name"
      if [ "$out" = none ]; then
        [ "$which" != last ] || unfinished "its last koto run opened no pull request"
      else
        printf '%s\t%s\t%s\n' "$which" "$ended_at" "$out" >>"$tmp/ask" ||
          unsure "the temporary folder can't be written to"
        asks=$((asks + 1))
      fi
      ;;
    done_blocked)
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
      word git --git-dir="$g" config --local --get remote.origin.url ||
        unsure "one of its repositories doesn't say where it comes from"
      slug_of "$out"
      printf '%s\t%s\t%s\t%s\n' "$which" "$ended_at" "$slug" "$branch" >>"$tmp/ask" ||
        unsure "the temporary folder can't be written to"
      asks=$((asks + 1))
      ;;
    *) unfinished "its koto run $name ended as $state" ;;
    esac
    which=other
  done <"$tmp/runs"
  [ "$looked" = "$folders" ] && [ "$asks" -gt 0 ] || unsure "koto's list of this session's runs can't be read"
  rested "$latest"
  rested "$active"
}

# rested TIME: TIME is at least six hours ago.
rested() {
  # shellcheck disable=SC2016
  word jq -nr --arg a "$1" --argjson n "$idle_secs" "$jq_time"'if now - ($a | t) >= $n then "yes" else "no" end' ||
    unsure "a recorded time can't be read"
  [ "$out" = yes ] || unfinished "its last work was less than six hours ago"
}

# merged_since: what GitHub knows about the lines of $tmp/ask.
merged_since() {
  [ "$asks" -le 40 ] || unsure "it has more koto runs than can be looked up at once"
  # shellcheck disable=SC2016
  word jq -nRr --argjson n "$asks" '[inputs | split("\t")] | if length != $n or any(.[]; length != 4) then error("odd") else to_entries end
    | "query{" + (map((.value[2] | split("/")) as $r
        | "r\(.key):repository(owner:\($r[0] | @json),name:\($r[1] | @json)){"
        + (if .value[3] | startswith("#") then "one:pullRequest(number:\(.value[3][1:])){state mergedAt}"
           else "merged:pullRequests(headRefName:\(.value[3] | @json),states:MERGED,first:20,"
             + "orderBy:{field:UPDATED_AT,direction:DESC}){nodes{state mergedAt isCrossRepository}}" end) + "}") | join(" ")) + "}"' \
    "$tmp/ask" || unsure "its pull requests can't be looked up"
  run gh api graphql -f "query=$out" || unsure "GitHub can't be asked about its pull requests"
  # For a branch, only a merge after its run ended counts. For a pull request
  # the run named itself, any merge does.
  # shellcheck disable=SC2016
  word jq -rs --rawfile ask "$tmp/ask" "$jq_time"'
    ($ask | split("\n") | map(select(. != "") | split("\t"))) as $ask
    | if length != 1 or .[0].errors != null or (.[0].data | type) != "object" then error("odd") else .[0].data end
    | . as $data
    | [$ask | to_entries[] | .value as $a | $data["r\(.key)"]
        | if ($a[3] | startswith("#")) then
            .one | if .state == "MERGED" then {t: (.mergedAt | t)} elif .state == "CLOSED" then {no: "closed"}
              elif .state == "OPEN" then {no: "open"} else error("odd") end
          else .merged.nodes | if type != "array" then error("odd") else . end
            | map(if .isCrossRepository | type != "boolean" then error("odd") else . end | select(.isCrossRepository | not))
            | map(if .state == "MERGED" then .mergedAt | t else error("odd") end | select(. > ($a[1] | t)))
            | if length > 0 then {t: max} else {no: "unmerged"} end end
        | . + {last: ($a[0] == "last")}]
    | if any(.[]; .no == "open") then "open"
      elif any(.[]; .no == "unmerged" or (.last and .no != null)) then "unmerged"
      else [.[].t | values] | max | todate end' "$tmp/out" ||
    unsure "GitHub's answer about its pull requests can't be read"
  case $out in
  open) unfinished "a pull request of one of its koto runs is still open" ;;
  unmerged) unfinished "a koto run ended without a merged pull request" ;;
  esac
  rested "$out"
}

# The end of automatic.sh.
