#!/bin/sh
# .niwa/answers/leave-questions.sh: answers niwa's leave-standing question
# ([session.answers.leave_standing]). The session watcher may act on a
# permission prompt. Every dialog niwa reports as a question is left for a
# person.
#
# niwa runs this from the workspace root with a niwa.session.question/v1
# request on stdin. Only the request's dialog.kind decides:
#   permission     -> go
#   question       -> leave
#   anything else  -> leave
# A request this can't answer (no JSON or more than one value, another schema or
# question, no session id, a dialog or call id of the wrong type) ends with a
# non-zero exit and no answer, and so does a machine with no jq there. niwa then
# leaves the session alone.
#
# niwa names one kind for a dialog. It can say permission while a question is
# open too, and nothing in the request shows that here.
#
# The call id is given back as it came. It may be empty, and nothing is decided
# from it.
#
# It reads its stdin and nothing else. Needs jq on niwa's fixed PATH
# (/usr/local/bin:/usr/bin:/bin) or in /opt/homebrew/bin, where Homebrew puts it
# on a Mac.
set -eu
PATH=$PATH:/opt/homebrew/bin
# jq would load ~/.jq, whose definitions could change the answer.
HOME=/dev/null
export HOME
# -s takes all of stdin before anything is printed, so input that is cut off or
# has something after the request gives no answer.
exec jq -cs '
  if length != 1 then error("expected one request") else .[0] end
  | if type != "object" then error("the request is not an object") else . end
  | if .schema != "niwa.session.question/v1" then error("unknown schema") else . end
  | if .question != "leave-standing" then error("not the leave-standing question") else . end
  | if (.session_id | type) != "string" or .session_id == "" then error("no session id") else . end
  | .session_id as $session
  | .dialog.kind as $kind
  | .dialog.call_id as $call
  | if $call != null and ($call | type) != "string" then error("the call id is not text") else . end
  | {schema: "niwa.session.answer/v1", question: "leave-standing",
     session_id: $session, call_id: ($call // "")}
    + if $kind == "permission" then {answer: "go"}
      elif $kind == "question" then {answer: "leave", reason: "only a person answers a question"}
      else {answer: "leave", reason: "not a permission prompt, so it is left for a person"}
      end
'
