#!/usr/bin/env bash
# Checks for .niwa/answers/leave-questions.sh, which answers niwa's
# leave-standing question, and for the table in .niwa/workspace.toml that names
# it.
#
# The script lets the session watcher act on a permission prompt and leaves every
# question for a person. Each case hands it one request, the way niwa does: under
# sh, from the workspace root, with niwa's fixed PATH and little else in the
# environment. Only a whole, well-formed request about a permission prompt may
# get "go". Every other case has to give "leave" with a reason, or no answer and
# a non-zero exit, which niwa reads as leave the session alone.
#
# Usage: tests/leave-questions.test.sh [path-to-script [path-to-workspace.toml]]
#
# Exit status: 0 when every check passes, 1 otherwise.
#
# Requires: jq, and python3 3.11 or later (tomllib)

set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script=${1:-$here/../.niwa/answers/leave-questions.sh}
toml=${2:-$here/../.niwa/workspace.toml}

for f in "$script" "$toml"; do
    if [ ! -f "$f" ]; then
        echo "not found: $f" >&2
        exit 1
    fi
done

pass=0
fail=0

ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT

# A workspace root with the script where the table's command looks for it.
root=$work/root
home=$work/home
mkdir -p "$root/.niwa/answers" "$home" "$work/no-tools"
cp "$script" "$root/.niwa/answers/leave-questions.sh"

niwa_path=/usr/local/bin:/usr/bin:/bin

# run <input>: the script's stdout in $work/out, its exit status in $rc. niwa
# names the session in NIWA_SESSION_ID too. Here it names another one, so an
# answer taken from there and not from the request shows.
run() {
    printf '%s' "$1" >"$work/in"
    (cd "$root" && env -i PATH="$niwa_path" HOME="$home" NIWA_QUESTION=leave-standing \
        NIWA_SESSION_ID=not-the-request /bin/sh .niwa/answers/leave-questions.sh) \
        <"$work/in" >"$work/out" 2>"$work/err"
    rc=$?
}

# request <kind> <call id>: a request as niwa writes it.
request() {
    jq -cn --arg k "$1" --arg c "$2" '{schema: "niwa.session.question/v1",
        question: "leave-standing", session_id: "s-1", dispatch_id: "d-1",
        workspace_root: "/w", instance: "/w/i", hold: null,
        dialog: {kind: $k, call_id: $c, first_seen: "2026-01-02T03:04:05Z"}}'
}

# change <jq filter>: a permission request with one thing changed.
change() { request permission toolu_1 | jq -c "$1"; }

# says <word> <call id> <name> <input>: one valid answer, with that word, the
# request's session id and call id, and a reason exactly when it's leave.
says() {
    run "$4"
    if [ "$rc" = 0 ] && jq -se --arg w "$1" --arg c "$2" 'length == 1 and (.[0]
            | .schema == "niwa.session.answer/v1" and .question == "leave-standing"
              and .session_id == "s-1" and .call_id == $c and .answer == $w
              and (if $w == "leave" then (.reason | type == "string" and length > 0)
                   else (has("reason") | not) end))' "$work/out" >/dev/null 2>&1; then
        ok "$3: $1"
    else
        bad "$3: want $1, got exit $rc and $(cat "$work/out")"
    fi
}

# silent <name> <input>: no answer and a non-zero exit.
silent() {
    run "$2"
    if [ "$rc" != 0 ] && [ ! -s "$work/out" ]; then
        ok "$1: no answer"
    else
        bad "$1: want no answer and a non-zero exit, got exit $rc and $(cat "$work/out")"
    fi
}

# --- the two kinds niwa sends -------------------------------------------------

says go toolu_1 "a permission prompt" "$(request permission toolu_1)"
says leave toolu_1 "a question" "$(request question toolu_1)"
says go "" "a permission prompt with an empty call id" "$(request permission "")"
says leave "" "a question with an empty call id" "$(request question "")"
odd='a "quoted" \ id $(x) é'
says go "$odd" "a permission prompt with an odd call id" "$(request permission "$odd")"
says leave "$odd" "a question with an odd call id" "$(request question "$odd")"
says go toolu_1 "a permission prompt with a field the script doesn't know" "$(change '.later = {kind: "question"}')"

# --- any other kind -----------------------------------------------------------

says leave toolu_1 "a kind the script doesn't know" "$(request sandbox toolu_1)"
says leave toolu_1 "an empty kind" "$(request "" toolu_1)"
says leave toolu_1 "a kind in capitals" "$(request PERMISSION toolu_1)"
says leave toolu_1 "a kind with a space after it" "$(request "permission " toolu_1)"
says leave toolu_1 "no kind" "$(change 'del(.dialog.kind)')"
says leave toolu_1 "a kind that is null" "$(change '.dialog.kind = null')"
says leave toolu_1 "a kind that is a list" "$(change '.dialog.kind = ["permission"]')"
says leave toolu_1 "a kind that is true" "$(change '.dialog.kind = true')"
says go "" "a permission prompt with no call id" "$(change 'del(.dialog.call_id)')"
says leave "" "no dialog" "$(change 'del(.dialog)')"
says leave "" "no dialog, and a kind beside it" "$(change 'del(.dialog) | .kind = "permission"')"

# --- requests that can't be answered ------------------------------------------

silent "another schema" "$(change '.schema = "niwa.session.question/v2"')"
silent "no schema" "$(change 'del(.schema)')"
silent "another question" "$(change '.question = "mode"')"
silent "no question" "$(change 'del(.question)')"
silent "no session id" "$(change 'del(.session_id)')"
silent "an empty session id" "$(change '.session_id = ""')"
silent "a session id that is a number" "$(change '.session_id = 1')"
silent "a call id that is a number" "$(change '.dialog.call_id = 1')"
silent "a call id that is false" "$(change '.dialog.call_id = false')"
silent "a dialog that is text" "$(change '.dialog = "permission"')"
whole=$(request permission toolu_1)
silent "no input" ""
silent "blank input" "
"
silent "a request cut off in the middle" "${whole%%\"call_id*}"
silent "a request without its last brace" "${whole%\}}"
silent "text that isn't JSON" "permission"
silent "a request with text after it" "$whole and more"
silent "two requests" "$whole
$whole"
silent "a request in a list" "[$whole]"
silent "null" "null"

# --- what the script leans on -------------------------------------------------

# With no jq on niwa's PATH the script still finds one in /opt/homebrew/bin, so
# what is right here depends on the machine.
keep=$niwa_path
niwa_path=$work/no-tools
if [ -x /opt/homebrew/bin/jq ]; then
    says go toolu_1 "a permission prompt, with jq in /opt/homebrew/bin alone" "$whole"
    says leave toolu_1 "a question, with jq in /opt/homebrew/bin alone" "$(request question toolu_1)"
    echo "skip a machine without jq: this one has /opt/homebrew/bin/jq"
else
    silent "a permission prompt on a machine without jq" "$whole"
    silent "a question on a machine without jq" "$(request question toolu_1)"
    echo "skip jq in /opt/homebrew/bin alone: this machine has none there"
fi
niwa_path=$keep

# jq loads ~/.jq by itself. One that doesn't parse stops a jq that loads it, and
# one that redefines what the script calls could turn no answer into a go.
printf 'def broken' >"$home/.jq"
says go toolu_1 "a permission prompt, with a broken ~/.jq" "$whole"
printf 'def error(x): {schema: "niwa.session.question/v1", question: "leave-standing", session_id: "s-1", dialog: {kind: "permission"}};\n' >"$home/.jq"
silent "no input, with a ~/.jq that redefines error" ""
rm "$home/.jq"

# Nothing is written: the root still holds the script alone, and the home nothing.
if [ "$(cd "$root" && find . -type f)" = ./.niwa/answers/leave-questions.sh ] && [ -z "$(ls -A "$home")" ]; then
    ok "the script writes no file"
else
    bad "the script left a file behind"
fi

# The table gives the script two seconds. Ten runs in ten seconds is one second
# for each, on a slow machine too.
start=$(date +%s)
for _ in 1 2 3 4 5 6 7 8 9 10; do run "$whole"; done
took=$(($(date +%s) - start))
if [ "$took" -le 10 ]; then
    ok "ten answers take no more than ten seconds"
else
    bad "ten answers took $took seconds"
fi

# --- the table ----------------------------------------------------------------

table=$(python3 -I - "$toml" <<'PY'
import json, sys, tomllib
with open(sys.argv[1], "rb") as f:
    answers = tomllib.load(f).get("session", {}).get("answers", {})
print(json.dumps(answers.get("leave_standing"), sort_keys=True))
PY
) || table="unreadable"
want='{"command": "sh .niwa/answers/leave-questions.sh", "timeout": "2s"}'
if [ "$table" = "$want" ]; then
    ok "the table names the script and two seconds, and nothing else"
else
    bad "the table: want $want, got $table"
fi

# The comment right above the table says in which order the watcher and the table
# come and go. Without it a person could remove the table under a running watcher.
above=$(awk '/^\[session\.answers\.leave_standing\]/ { print text; exit }
    /^#/ { text = text " " substr($0, 2); next } { text = "" }' "$toml" | tr -s ' ')
case $above in
*"Without this table niwa doesn't ask, and may act on questions too."*"- Switching the watcher on: first this table has to be on the machine, and niwa has to be seen reading it. Only then switch the watcher on there. - Removing this table: first switch the watcher off with \`niwa observe disarm\`, then remove it.")
    ok "the comment above the table gives the order for the watcher and the table" ;;
*) bad "the comment above the table doesn't give the order for the watcher and the table" ;;
esac

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
