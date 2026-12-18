#!/bin/sh
# .niwa/answers/mode.sh: answers niwa's mode question ([session.answers.mode])
# from koto's session mode read, or tells niwa to use its own record when koto
# isn't installed.
#
# niwa runs this from the workspace root with a niwa.session.question/v1
# request on stdin. The request carries niwa's own mode record (mode, origin,
# setter, time, label) and the latest activity a person typed; both go to
# `koto session mode get` as the caller's values. A dispatch made with
# --interactive arrives as origin launch, which starts koto's launch lease
# from the dispatch time on the first read.
#
# Answers:
#   koto not on PATH       -> own-record (niwa's record decides, no error)
#   koto exits non-zero    -> exit 1 (niwa records can't tell and keeps)
#   koto answers           -> interactive or auto, basis = koto's `because`,
#                             holder = the lease holder when because is lease
#
# Needs jq, a niwa with the own-record answer and answer secrets, and koto
# with `session mode get`.
set -eu
# niwa runs answer commands with a fixed PATH (/usr/local/bin:/usr/bin:/bin);
# koto installs through tsuku, so look there too.
PATH="$HOME/.tsuku/tools/current:$HOME/.tsuku/bin:$PATH"
req=$(cat)
field() { printf '%s' "$req" | jq -r "$1"; }
session=$(field .session_id)
call=$(field '.dialog.call_id // ""')
answer() {
  jq -cn --arg s "$session" --arg c "$call" --arg a "$1" --arg b "$2" --arg h "$3" \
    '{schema:"niwa.session.answer/v1",question:"mode",session_id:$s,call_id:$c,answer:$a}
     + (if $b == "" then {} else {basis:$b} end) + (if $h == "" then {} else {holder:$h} end)'
}
if ! command -v koto >/dev/null 2>&1; then
  answer own-record "" ""
  exit 0
fi
set -- koto session mode get "$session"
if [ "$(field '.record != null')" = true ]; then
  by=$(field .record.set_by)
  [ "$by" = unknown ] && by=agent
  set -- "$@" --caller-mode "$(field .record.mode)" --caller-origin "$(field .record.origin)" \
    --caller-by "$by" --caller-at "$(field .record.set_at)" --caller-label "$(field .record.label)"
fi
if [ "$(field '.activity != null')" = true ]; then
  set -- "$@" --caller-active-at "$(field .activity.at)" --caller-active-label "$(field .activity.label)"
fi
out=$("$@") || exit 1
word=$(printf '%s' "$out" | jq -r 'if .interactive then "interactive" else "auto" end')
basis=$(printf '%s' "$out" | jq -r '.because // ""')
holder=$(printf '%s' "$out" | jq -r 'if .because == "lease" then .leases[0].holder // "" else "" end')
answer "$word" "$basis" "$holder"
