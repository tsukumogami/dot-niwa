# Removing finished sessions

A dispatched session that has done its work stays on disk, with its own clones
of every repository, until somebody removes it. This workspace can let niwa
remove such sessions by itself. It's off until somebody switches it on, on each
machine separately.

Two things to know first:

- **No record tells a worker that waits for its next task from one that's
  finished.** Its run has ended, its pull request is merged, and it's silent.
  **A manager who tells a finished worker to wait records a keep word for it in
  the same step:**

  ```
  sh <workspace>/.niwa/answers/finished.sh --keep worker_one-1a2b3c4d
  ```

- **Whoever merges a worker's pull request sees to it that the worker's koto run
  is ended.** The clean-up never removes a session with an open run, so this
  habit is what makes the rest work.

## Switching it on

**Every machine that uses koto's shared store needs niwa v0.71.0 or later**
before its workspace fetches this configuration, whether the switch is on or not.
[An older one](#without-the-workspaces-token) keeps instances there that somebody
wants to remove by hand. With koto's local store, an older one only warns.

**The clean-up itself needs niwa v0.72.0 or later**, on every machine. It's
`oldest_niwa` at the top of `.niwa/answers/over.sh`. niwa says its version when it
asks. If it says none, or an older one, or one that isn't a plain release number,
such as a build of one's own has, the session stays, and `niwa list` shows the
version as the reason. Look at `niwa version` yourself before you write `on`.
Removals by hand don't look at the version.

The switch is one file on the machine:
`~/.config/tsukumogami/remove-finished-sessions`. It holds the machine's keep
list as well, so write it with `off` first, name the sessions that nobody may
open, and [look at the listing](#looking-before-anything-goes):

```
mkdir -p ~/.config/tsukumogami
printf 'off\nkeep worker_two-5e6f7a8b\n' >~/.config/tsukumogami/remove-finished-sessions
```

Write the [two lists beside it](#two-lists-beside-the-switch-file) as well before
you look at the listing. When all three are right, change the first line. Only the
machine's director, or the person it belongs to, edits this file. A manager who
wants a session kept [records a keep word](#calling-a-session-finished), or asks
the director for a line in the keep list. The whole form:

```
on
koto <version>
store shared
keep worker_two-5e6f7a8b
```

- The first line is `on` or `off`. With `off`, nothing is removed and no session
  is looked at when niwa asks. The other lines are read all the same, for the
  listing.
- `koto <version>` is the oldest koto that may be used here. Without this line,
  or with an older koto on the machine, nothing is removed. The scripts need at
  least v0.63.0. A lower number here doesn't change that, and a higher one counts.
  That release holds the changes in koto that they rely on:
  [koto#1233](https://github.com/tsukumogami/koto/issues/1233),
  [koto#1236](https://github.com/tsukumogami/koto/pull/1236) and
  [koto#1265](https://github.com/tsukumogami/koto/pull/1265). The version is three
  numbers, and a pre-release counts as older than its release.
- `keep <session name>` keeps that session, whatever else is recorded about it.
  Write the exact name, one session on each line. The keep list wins over
  everything, and it counts with `off` too. The scripts open neither the
  transcript of such a session nor its job folder or its instance, only niwa's
  own records of it, and in each koto run on the machine, whether it's noted as
  this session's, and what says where it was copied from. That is in a small
  file, `ctx/koto/imported-from`, and in the import's line in the run's log. Both
  are looked for in every koto run on the machine, those of kept sessions
  included. The scripts read only where such a run came from: the name and the
  folder. They print neither of a kept session. For a session that isn't kept,
  they also search koto's decision records of every run on the machine for that
  session's id, to find the questions it asked, and read which questions the
  answers there belong to. They read whom each question on the machine is for as
  well, and who passed it on. koto itself goes through all of its records when it's
  asked something, those of kept sessions included. The logs of a kept session's
  koto runs are read as well when that session started the one being looked at.
- `store shared`, on a line of its own, says that koto keeps this machine's
  sessions in a shared store. Only the director writes it, and only on such a
  machine. See [koto's store settings](#kotos-store-settings).
- `automatic`, on a line of its own, lets a session count as finished without
  anybody's word. See [the automatic rule](#the-automatic-rule). It stays off
  until all of these are done:
  1. Every manager on the machine has gone through its resting workers, and has
     recorded its keep word for each one that still owes something. That goes on
     for as long as `automatic` is on. See
     [workers that still owe something](#workers-that-still-owe-something).
  2. The director has read a fresh listing with the keep list in place.
  3. The director has said that the line may be used on this machine. For now,
     leave it out on every machine.

### Two lists beside the switch file

The machine's director writes two more files in `~/.config/tsukumogami`. The
scripts read them and never create or change them. Write both before you look at
the listing:

- `sessions-never-searched` names the sessions that are never searched, by their
  full session ids. Such a session stays, and nothing of it is opened when it is
  looked at: not its transcript, not those of its helpers, not its job folder and
  not the logs of its koto runs. A session that one of them started stays too, as
  one that couldn't be checked. Of a listed session, only its name is printed. When
  another session is looked at, these are still read, those of a listed session
  included:
  - koto's decision records of every run on the machine;
  - the last byte of every koto log on the machine, to see that it ends in a whole
    line;
  - in the log of a run that was brought here from another machine, the lines
    about that import;
  - the logs of the koto runs in the instance of the session that started the
    one being looked at.
- `runs-continued-elsewhere` names the koto runs that were continued on another
  machine. See [when the session asked the owner](#when-the-session-asked-the-owner).

If there's nobody and nothing to name, make them as empty files:

```
touch ~/.config/tsukumogami/sessions-never-searched ~/.config/tsukumogami/runs-continued-elsewhere
```

Each holds one name on each line. Empty lines don't count, and `#` begins a
comment: on a line of its own in both, and after the id in the first as well. The
last line needs its line end. Without the first file, or if it's a link, can't be
read or has any other line, the clean-up removes no session, `finished.sh` records
no "finished", and the reason names the file. Neither list matters to a removal by
hand.

### When the file can't be used

If the switch file can't be read, or holds a line that isn't one of the above,
nothing is removed, **not by hand either**: `niwa cleanup`, `niwa destroy`,
`niwa reset` and `niwa retire` keep the instance. Only `--force` with destroy or
reset goes past this check, and past all the others of these scripts, so correct
the file instead. The reason names the file and what's wrong with it:

```
couldn't check: ~/.config/tsukumogami/remove-finished-sessions can't be used: line 3 isn't one that belongs there
```

The last line needs its line end too, because without one it may be cut off. Ask
the director to correct the line, or do it yourself if the machine is yours, and
run the removal again. If the reason says that `over.sh` is missing or gave no
answer, run `niwa apply` in the workspace so that it gets its files back.

A removal by hand looks only at the form of the lines. A name on the keep list
doesn't hold it, whether that session still exists or is the one being removed.
A machine without the file removes by hand as it did before there was one, as
long as `over.sh` is there.

To switch it off, write `off` in the first line. Without the file it's off as
well, but deleting it throws the keep list away.

### koto's store settings

A removal needs koto's store settings: before each one, by hand too, niwa asks
koto whether a run still needs the instance, and koto has to look in the store
where the run is. If the settings are missing, koto looks at the machine's own
copy instead.

With the line `store shared`, nothing is removed while those settings are
missing, not by hand either, and with `off` in the first line too. The reason is
"couldn't check: koto's shared store isn't set here". It means that
`KOTO_SESSION_BACKEND` isn't `cloud`, or that `KOTO_HOME` is set, which makes
koto use the machine's own copy. niwa takes both from the workspace's
configuration. Where that doesn't name the store, it takes them from the
environment of the command that removes, so run it from a session or terminal
that has koto's settings. If the environment has some of the settings, but not
as the configuration gives them, niwa doesn't ask these scripts at all, keeps the
instance, and says which names differ. Write the line on every machine with a
shared store.

On a machine with the shared store, write `store shared` before you write `on`,
never after. niwa v0.71.0 and later give a removal koto's settings from the
workspace's configuration, also one started by hand without them. Where no part of
that configuration names the store, this line keeps the instance.

## Looking before anything goes

```
sh <workspace>/.niwa/answers/finished-list.sh
```

This prints every session of the workspace with the reason why it would go or
stay, and it changes nothing. It works with `off` too, but not without the file,
because it would then open sessions that belong on the keep list. The groups:

- **Would go**, with the switch file as it is.
- **Would go with the line automatic too.**
- **Finished, but stays because of koto's version**, for both settings. Shown
  only if there are any.
- **Stays**, with what keeps it. If the line `automatic` would give another
  reason, that one follows.
- **Couldn't check**, which also means that it stays. If koto gave a reason, it
  follows in koto's own words.
- **In use, between turns**, and **in use, working**. These sessions run, so
  niwa leaves them alone. A session that waits for a message has no turn going,
  but it hasn't stopped.

Before the groups, the listing counts the sessions that stay for one of these
reasons, each on a line of its own, if there are any:

- koto's index of answers isn't marked complete.
- A koto log on the machine ends in half a line or can't be read.
- A run was continued on another machine, or that can't be told.
- The list of sessions that are never searched names them.
- That list can't be used, or names the session that started them.
- The manager hasn't [confirmed](#when-the-session-asked-the-owner) that no koto
  run made outside the session's own folders has an open question to the owner or
  an unread answer.
- The manager hasn't confirmed that the session's run stayed on this machine.
- A koto run that asked the owner something isn't here any more.
- Their transcripts name such a run.
- It couldn't be checked whether there is such a run.

Under a session that is finished, it shows the end of what the last koto run
gave as its result. Read that: a run can end well and still say that something
is owed. Judging it is the manager's.

If koto says that it can't read some of its records, the listing names each of
them at the top. While a session on the machine is never searched, it only says that
there are some: tell the machine's director then. One damaged record can keep every
session on the machine, since
it may hold a question for any of them. After an update of koto, the listing may
name a new field in koto's answer there. Nothing is removed then until somebody
has looked at what the field means and added it to `over.sh`.

One more file can stop every removal on the machine: the log of a koto run that
was copied from another one. If its line about the import is missing or can't be
read, every session that would otherwise go is under "Couldn't check", with the
full path of that log. Nothing is removed until somebody has looked at it.

koto may also say that it can't read the log of every session's anchor on the
machine. Then every session that would otherwise go is under "Couldn't check" with
that reason, and nothing is removed until somebody has looked. The listing with
`--read-only`, below, doesn't show this case.

A koto log that ends in half a line stops every removal too. The scripts look at
the end of each log before they ask koto anything, and look once more if one
isn't whole, since it may just be being written. If it still isn't, or a log
can't be read, every session is under "Couldn't check" and koto isn't asked. On
a machine with the switch file, niwa asks the same before every other removal,
by hand too, so nothing is removed then, even with `off` in the first line. Only
`--force` with destroy or reset goes past this check. Tell the machine's
director, and run no koto command on the session you're looking at, or on your
own, until they say so. `finished.sh` looks at the logs of the worker and of the
manager in the same way, and stops before it asks koto. A "finished" isn't
recorded while any log on the machine is like that, unless one of the two lists
beside the switch file names the session, which stays then; `--keep` still works
if those two logs are whole.

The listing asks koto and GitHub, so run it from a session or terminal that has
koto's settings and the workspace's `GH_TOKEN`. niwa makes its own checks
afterwards and may keep some of the sessions under "Would go". `niwa list` shows
the answer niwa itself got the last time it asked. While removal is off, it shows
no reasons; the listing does.

### Without the workspace's token

To see whether pull requests are merged, the scripts read GitHub with the
workspace's `GH_TOKEN`, and never with another sign-in: not with `GITHUB_TOKEN`,
and not with the one `gh` may have on the machine. If the token is missing, they
don't start `gh`. A session with pull requests to look up is then under "Couldn't
check", with the missing token as the reason.

That goes for these scripts only. niwa's own check before a removal takes a token
from the environment, `GITHUB_TOKEN` or `GH_TOKEN`, and if neither is set it can
use this machine's `gh` sign-in, as it does today.

For a removal, niwa takes the token's value from the workspace's configuration,
your personal one, or a vault that one of them names. A token that's only
exported in the shell doesn't count there. The listing isn't started by niwa: it
uses the `GH_TOKEN` it finds, so run it with the workspace's.

**On a machine without `GH_TOKEN`, the clean-up by itself removes little or
nothing, and the listing says why; removals by hand work.** Only a session that
its manager called finished, and whose clones have no branch but the default one,
can still go.

The token and the two keys of koto's shared store are on the list
`optional_secrets` of `[session.before_remove]`. niwa runs the command without
one of them only where this machine's configuration gives it no value at all; if
there should be a value and niwa can't get it, or if the instance was given one
earlier, the session stays, and niwa says which name it was and why. A niwa
before v0.71.0 doesn't know that list. It warns about it and passes none of
them, so the clean-up removes as little as without a token, and on a machine
whose koto uses a shared store, removals by hand keep nearly every instance:
koto's own record of a session is enough for that.

### A name on the keep list that no session has

If the keep list has a name that no session on the machine has, the listing
names it and stops before it opens anything, because it may be a typing mistake.
Correct the name, or delete the line if the session is gone. Whoever removes a kept
session by hand removes the session first, then deletes its line in the same turn,
and prints a fresh listing after that. For this check the listing reads
the session names in every workspace that niwa's config file lists, and it stops
as well if it can't. Removals don't stop for such a name: otherwise one kept
session that somebody cleaned up by hand would end them all, unnoticed.

### A second workspace

The clean-up only runs in a workspace whose own configuration sets it up. If a
second workspace on the machine uses the same configuration, name its sessions to
keep as well before you switch it on: the switch file counts for both. The
listing then reads niwa's own config file to find that workspace. If you may not
open that file, stop there and ask your director.

### The first session that would go

The first listing on a machine that has a session under "Would go" is the one to
read most carefully. Compare each of those sessions with what you know about it
before you write `on`.

### Before this is installed

The listing can also be tried on a machine that doesn't have these files yet.
Put `over.sh`, `automatic.sh` and `finished-list.sh` into one folder anywhere,
and run:

```
sh <folder>/finished-list.sh --read-only <workspace>
```

It needs the switch file with `off` and the keep list, and the two lists beside
it, like the listing above. It writes nothing on the machine but temporary files
that it removes again. koto refreshes its own files on some reads, so those are
answered from the machine's own copy instead.

## Calling a session finished

The session that started a worker calls it finished, and from then on sends it no
more messages. The order counts: **Read everything the worker wrote since you
last answered it, stop the session, look once more, and only then record
'finished' or close its request.**

```
cd <workspace>
niwa stop worker_one-1a2b3c4d
sh <workspace>/.niwa/answers/finished.sh worker_one-1a2b3c4d
```

`<workspace>` is the workspace's root folder. The name is the whole one that
`niwa list` shows, with the ending niwa put after the name from the dispatch. The
same goes for names in the switch file.

To take the word back:

```
sh <workspace>/.niwa/answers/finished.sh --undo worker_one-1a2b3c4d
```

Recording it removes nothing by itself. **Anything that happens to the worker
afterwards undoes the word**, a message to it or one more turn for example. Stopping
it only then can undo the word too, so stop first and record after. If it was the
other way round, record it once more. When the word is undone, the listing says
"something happened after it was called finished: read everything since your last
answer, stop it, then record finished again". If the word comes within a second or
two of the stop, it doesn't count either; record it once more.

**Read first.** If the worker wrote a question or left something undecided,
answer it first. Don't stop the worker, don't record "finished" and don't close
its request before that. What a worker wrote is yours to judge. The
last report alone isn't enough, because a question can stand in an earlier one.
After the stop, look once more whether anything new came in while you were
reading, and only then record or close.

**Stop first, then record.** The word has to be later than everything the session
did. Without the stop, Claude Code can change its own record of the session hours
later, when it ends the program, and the word doesn't count any more.

To keep a worker that looks finished, because more work is coming:

```
sh <workspace>/.niwa/answers/finished.sh --keep worker_one-1a2b3c4d
```

That beats everything that calls the session finished, `automatic` included. To
keep a session that was already reported finished, the session that started it
records `--keep` on the machine the session runs on. A later message to the
worker doesn't end it. Only `--undo` does, or a later "finished" from the same
session. The listing says who asked for it and when. `--undo` takes back what is
recorded about this one worker, both words if there are both, and nothing else.
It doesn't keep the worker: one whose koto request is closed still counts as
finished. So after a `--keep`, run `--undo` only when the worker may go.

Only the session that started the worker can record these. A session that took
over from it can't. If the one that started the worker is gone for good, a person
cleans the worker up by hand.

Each time the script looks again whether koto now shows the word, and says so if
it doesn't. A line `keep <name>` in the switch file does the same as `--keep` for
every session, but only on that machine, and only the director or a person writes
there.

The word "finished" isn't enough while a koto run of the worker is open in its
instance or its job folder. End the run, or give it up with `koto cancel <run>`.
Before you call a worker finished, make sure that its runs outside the instance
are ended or cancelled as well. If you don't know whether it has any, ask the
worker before you stop it.

### When the session asked the owner

If a session ever asked the owner something in koto, `finished.sh` mostly takes
two steps. The first call then records nothing. It shows each of the owner's
answers that counts as unread, in full and with its question, and then prints
the command for the second step:

```
sh <workspace>/.niwa/answers/finished.sh --as-of <time of the first step> --read <ids of the answers> --no-unread-answers-outside --stayed-on-this-machine <session's id>
```

Read the answers, and make sure that what they ask for is done. Make sure that
none of the session's koto runs, those outside its own folders included, has an
open question to the owner or an unread answer. Then run that command as it's
printed. It covers the owner's answers up to the time in it, which is when the
first step began. If a new answer has come in since, it records nothing: it shows
the unread answers again, or asks you to begin with the first step again. If every
answer has been read already, there's no `--read` in it, but the second step is
still needed for two confirmations:

- The manager confirms that the session's run stayed on this machine.
- The manager confirms that no koto run that the session made outside its own
  folders has an open question to the owner or an unread answer.

If you can't confirm both, or don't know, don't run it. The session then stays.
After the second step, `finished.sh` prints the command that takes the word back.
Run it if you find such a question or answer later.

When the session stays whatever you confirm, the first step says why and prints no
command for the second. That's so when a koto run that asked the owner something
isn't here any more, when a run was continued on another machine, and when
something couldn't be read.

An answer counts as read when a koto decision cites it, or when the word
"finished" names it. The decision has to be recorded in the session's own koto
records, in those of the session that started it, or in a koto run that koto notes
as belonging to one of them. An answer that isn't named and isn't cited keeps the
session, also one that arrives after the word. Then call the session finished
again. A word recorded before `finished.sh` had this second step names no answers
and confirms nothing, so record it again as well. A question that was settled from
what the owner had said before counts like one that the owner answered.

Where it can, the first step also prints a `shirabe question seen` command for an
answer. It records in koto that the answer was seen. Run these commands one at a
time, with no other koto command of that session running, and not on a run that
was worked on from another machine.

A closed koto request doesn't show that anybody read an answer, and neither does
the automatic rule. A session that asked the owner something goes only with the
word "finished" from the second step.

`finished.sh` first asks koto who started the session, and only that session can
go on. If the keep list or the [list of sessions that are never
searched](#two-lists-beside-the-switch-file) then names the session, or another
one of its instance, `finished.sh` says so. It records the word, but shows no
answers and takes no confirmation. If the session comes
off the list later, call it finished again. If the second list names the session
that started it, or can't be used, nothing is recorded. And if an answer or its
question may stand in the koto records of a session on that list, or in a run that
such a session holds too, it isn't shown, and nothing is recorded either.

A session also stays when a koto run in which it asked the owner something isn't
here any more. The word "finished" doesn't change that. Read what the owner
answered, in koto's records or by asking them, and then remove the session by hand
with `niwa cleanup <name>`. For this the scripts search the session's transcript
and those of its helpers, and print nothing of them.

A session whose run was continued on another machine is kept. koto's own records
are read for that. The machine's director also keeps a list of such runs, in
`~/.config/tsukumogami/runs-continued-elsewhere`, beside the switch file. It holds
one koto session name on each line. Empty lines and lines that begin with `#`
don't count, and an empty file means that there are none. The first step shows
the names, unless a session on the machine is never searched. Then it says which koto
runs were compared with the list. If the session made any other run, or one that isn't
here any more, or if the session that started it did, the manager asks the machine's
director whether that run is listed, before confirming. If the session, the
one that started it, or one of the runs that are compared is listed, the session stays,
whatever the manager confirms. Without this file, or if
it can't be read or has any other line, every session that ever asked the owner
something stays, and so does one for which `finished.sh` would ask for the second
confirmation. The reason names the file. The scripts never create or
change it.

A session that never asked the owner anything mostly needs none of this. When
`finished.sh` asks for the second confirmation, give it in the same way. Each
answer of the owner's in a run that isn't here any more has to be from before the
first step. If one comes in afterwards, call the session finished again. If koto
can't say when it was given, the session stays.

### Workers that still owe something

A worker whose last run ended as `done` can still owe something. Say its result
reads "done", and its text says that one of the two clauses it was to check hasn't
been checked. Only its manager knows that the worker isn't finished.

So before the director adds `automatic` to the switch file, every manager goes
through its resting workers, and records its keep word for each one that still
owes something:

```
sh <workspace>/.niwa/answers/finished.sh --keep worker_one-1a2b3c4d
```

One round isn't enough. For as long as `automatic` is on, a manager does the same
whenever one of its workers comes to rest and still owes something, workers
started later included. Only the session that started a worker can record its
keep word. If that session is gone, ask the director for a line `keep <name>` in
the switch file.

With `on` alone, a worker counts as finished only after somebody else called it
finished or closed its koto request as resolved. What was recorded or closed
before the switch went on counts at once, so look at the sessions under "Would
go" first. And don't close a request as resolved while the worker still owes
something, or record your keep word first. Before closing one, keep to the order
under [calling a session finished](#calling-a-session-finished).

## What counts as finished

These are the conditions on which the clean-up lets a session go:

1. Another session started it as a worker. A session a person opened, a manager,
   a director and a coordinator all stay. So does a session that started others
   itself, as long as one of them still exists, or if it isn't known what became
   of one.
2. It isn't on the keep list, and the session that started it didn't ask to keep
   it.
3. It has stopped, and its last turn came to a normal end. A session that a
   usage limit or an error stopped stays, and so does one that stopped while a
   message to it was still waiting. Claude Code's own record of the session, in
   its job folder, must not show anything open for a person: `state` or `tempo`
   that says `blocked`, or something in `needs`, `needsAsk` or `block`. Then it
   stays, whatever was said about it. Answer it, or clean it up by hand.
   It stays too while that record counts a waiting message, in `inFlight.queued`.
   It also stays when the last entry of `timeline.jsonl` there says `blocked`: it
   stood at a question when it was stopped. The same goes for a `blocked` entry
   anywhere in that file, if no turn has ended since: a session that is woken adds
   entries before its next turn begins. The end of the turn has to be more than a
   second later than the entry. Wake the session with `niwa retask`, answer, let
   the turn end, then stop it and record "finished". An entry that can't be read,
   or a `blocked` one without a time, keeps the session too.
4. Its work is recorded as finished, in one of these ways:
   - the session that started it said so, and nothing happened to it since;
   - every koto request it worked on is closed as resolved, its part in each
     ended with finished work, and nothing happened to it since. If the session
     itself opened or closed one of them, or if it isn't known any more who
     opened one, it doesn't count as finished this way;
   - with `automatic` on, the rule below.

   "Since" is one rule for both. The word, or the closing of the request, has to
   be later than the last prompt or message, than the end of the last turn, and
   than the last change of Claude Code's record of the session, `updatedAt` in
   `state.json`. The same second isn't later, nor is the next one, because a
   time may have been rounded. What Claude Code writes into the transcript by
   itself after the last turn doesn't count. Requests are mostly closed before
   the worker's last turn has ended, so a closed request is seldom enough, and
   the manager records "finished" as well. If one of these times is missing,
   can't be read or lies in the future, the session stays.

   With `automatic`, nobody's word says that nothing is open, so Claude Code's
   record has to show it. All of this has to hold: `state.json` and the last
   entry of `timeline.jsonl` both say `done`; `updatedAt` is later than the end
   of the last turn; and no entry since the last prompt says `blocked`.
   Otherwise the session stays until its manager calls it finished.
5. No koto run in its instance or its job folder is open, and none in the
   instance was brought here from another machine. An ended run in the job
   folder normally doesn't keep the session. A run that it holds anywhere else
   keeps it, ended or not. See [a run held elsewhere](#a-run-held-elsewhere). End
   or cancel every run of the session, wherever it is, before you call it finished.
   No koto run on this machine is a copy of one of them either, or was imported
   from the session's instance. If a file that says where a run was copied from
   can't be read, no session is removed, and the listing names that file.
6. No question it raised, and none waiting for its answer, is open. The same goes
   for a question that it passed on, to the owner or to another session. If the run
   that asked such a question is gone, the session stays unless koto shows the
   owner's answer. A question that waits on a run of the session counts under the
   name the run had when it was asked, too. A question that was closed without an
   answer, or by a decision that rests on another one, keeps the session. So does
   any koto record of the session, or one that names it, of a kind that the scripts
   don't know to be harmless. A reason that comes from one question ends with that
   question's id. It's the first one found, so look again once it's dealt with. A
   session is kept when its question records can't be fully read. If it ever asked the owner
   something, all of this has to hold too: every answer has been read; the koto
   runs it asked in are still here; no run of its, or of the session that started
   it, was continued on another machine; and the manager has confirmed that the
   session's own run stayed on this one, and that no run it made outside its own
   folders has an open question to the owner or an unread answer. For a session
   that asked nothing, give only what `finished.sh` asks for. A reason that lets a
   session go names these looks at its end, and only those that were made.
   See [when the session asked the owner](#when-the-session-asked-the-owner).
7. No branch in its clones has an open pull request. Each clone's default branch
   is left out; [the limits](#limits) say what to look at yourself. If git
   doesn't know a clone's default branch, the session stays. It stays as well if
   one of these is in its instance, because the scripts don't look into it:
   - a clone more than two folders deep, a clone inside a hidden folder, or a
     submodule. A worktree of one of the instance's own clones is fine there,
     below `.niwa/worktrees` for example;
   - a worktree in a place where a clone would be looked into, directly beside
     its clone for example;
   - a clone with a remote other than `origin`, with more than one address, or
     with a branch that's sent to an address of its own;
   - a clone without any remote.

   For a session that counts as finished because of a koto request, at least one
   branch needs a merged pull request, and one that came from a fork doesn't
   count.
8. Its own files have been unchanged for 10 minutes, so that a scheduled copy of
   these files can finish. They are `state.json` and `timeline.jsonl` in its job
   folder, which a removal deletes, and niwa's record of the session. One of the
   next passes takes the session. If one of the files is missing, or its time
   can't be read or lies in the future, the session stays. The same goes for a
   job folder that belongs to another session, or that went on under another id.
9. Nothing is mounted at or below its instance or its job folder. niwa can't
   always tell such a folder from an ordinary one, and what's in it lives
   elsewhere. Unmount it first; the listing says where it is. On macOS, look
   yourself.
10. Its notes were copied. See [notes](#notes).

Then niwa's own checks follow, as for every removal. niwa keeps a session with
uncommitted or untracked files, stashes, commits that exist nowhere else (the
ones only git's logs remember included), a running program, a keep mark, or a
person's activity in the last 72 hours. None of these checks is changed or
skipped here, and nothing is ever forced.

Whatever can't be read means keep: a missing tool, an empty or half answer, an
error, or time running out.

A koto request that was closed as blocked, or given up after the work was done,
isn't enough by itself. One that ended in failure, or whose run was cancelled,
paused or stopped early, keeps the session, with `automatic` on too.

### A run held elsewhere

The listing says "it holds the koto run ... outside its instance, and that isn't
looked into". Such a session stays until somebody removes it by hand. That's for
the manager that started it, in this order:

1. Look whether that run is done.
2. Look whether the session has an open question, an open pull request, an open
   koto run in its job folder, or something mounted in its folders. Go on only if
   the run is done and there's none of these. Unmount what's mounted first.
3. Save the notes that are still needed from the session's job folder.
4. Run `niwa cleanup <name>`. It copies no notes.

### The automatic rule

This rule stays off until all of its conditions are met. They're listed with its
line, `automatic`, under [switching it on](#switching-it-on).

With the line `automatic`, a session also counts as finished when its records
show it by themselves:

- Every koto run in its instance has ended. One that's a part of another run
  ended as `done` or `done_already_complete`. The last one in each folder ended as
  `done`, or as `done_blocked` in the way described below. If it was cancelled,
  or ended in any other way, the session stays.
- An earlier run in the same folder is settled by a later one there on the same
  branch. koto notes a run's branch once the run has one. An earlier run that
  isn't settled counts only if it ended as `done`:
  - if it named a pull request, that one mustn't be open;
  - if it named none, koto must have noted its branch, and that must still be
    there, so that its pull requests can be looked up.

  One that ended in any other way keeps the session, `done_blocked` included,
  also when its pull request was merged. Its folder has moved on since, so nobody
  can say any more whether that was all of its work.
- No result of these runs names something that somebody still has to do, unless
  a later run on the same branch settled it. The fields `waiting`, `question`
  and `next` are read for that, and any of them that's filled keeps the session.
  There's one exception: a run that only waited for a person to merge its own
  pull request. Then `waiting` holds that pull request's full address and
  `:human`, and nothing else. This counts as settled once the pull request is
  merged; closed isn't enough. The listing then says "waited for a person to
  merge", with the address and the day of the merge.
- The last run has a pull request, and it was merged. A run without one keeps
  the session: koto's result has no field that says a run delivers none.
- No pull request that any of these runs named is open, settled or not.
- For six hours no run ended, none of these pull requests was merged, the
  session did nothing, and nobody told it anything. A message it never answered
  keeps it, however old. The six hours alone aren't enough: the session must have
  stopped too, which [takes longer](#when-a-finished-session-goes).

When the last run in a folder ended as `done_blocked`, it counts if it was
stopped while it verified its change or waited for the checks, and somebody then
merged exactly what it had made. That's the pull request its result names or, if
it names none, one of the branch checked out in the run's folder. It was merged
after the run began, and its last commit is the last commit in that folder. A
commit made after that keeps the session. The session also stays if the clone's
default branch is checked out there, and a pull request from a fork doesn't
count.

**A koto request that nobody closed** keeps a session under every other rule.
With `automatic`, it no longer does once all of this holds as well:

- The session answered every part of the request that was its own, and each
  answer says that the work is done. Blocked, failed, missing or unreadable
  keeps the session.
- No answer names something as still owed, in the same three fields. The
  exception for a merge doesn't apply here.
- 24 hours have passed since the answer and since everything the six hours look
  at.
- An earlier pass has already named it. The first pass that finds all of this
  only says so, and a later one may take the session. If anything happened to
  the session in between, it's named afresh. The listing says from when on the
  session may go, so there's a day to have it kept.

Read such an answer within the 24 hours. If it says "done" and mentions that a part
is still owed, record a keep word.

The automatic rule is a file of its own, `.niwa/answers/automatic.sh`. Without
the line, it isn't read. The hours are at the top of `over.sh`, and nowhere else.

### When a finished session goes

A finished session goes at the first new dispatch or `niwa create` after Claude
Code has ended its program. That's usually 8 hours after its last turn, sooner
when the machine is short of memory. Any new message starts the 8 hours again. A
session that's pinned, open in a terminal, or still has a monitor, a scheduled
wake-up or a subagent running stays until that ends.

How long it waits after that depends on how it came to count as finished. A
session whose request is closed, or that its manager called finished, can go
within minutes once its program has ended. With the line `automatic`, a session
that nobody called finished goes too, but only after six quiet hours, or 24 when
its koto request was never closed. Every other condition above still holds.

About 8 hours was measured on two machines with the Claude Code version of
December 2026; a later version may change it.

A manager who knows that a worker is finished doesn't wait for that: [stop it and
record "finished"](#calling-a-session-finished). The quiet hours still apply.

## How it runs

niwa asks in two steps, because it hands credentials only to the second:

1. **The over command**, `.niwa/answers/over.sh`, is asked about each stopped
   session in every removal pass, so before every `niwa dispatch`. It reads only
   what the machine holds. A yes marks the session for removal.
2. **The late check**, `.niwa/answers/before-remove.sh`, runs right before niwa
   would remove a session marked that way. It asks everything again, now through
   koto's shared store, and reads the open questions and the pull requests. If one
   is open, or the manager took the word back on another machine, the session
   stays.

The shared store takes seconds to answer. So the first late check of a pass asks
about all marked sessions side by side, ten at most, and the others use its
answers. Such an answer counts only in the same pass, for the same session, and
for 20 seconds. Before each removal, the machine's own records are asked once
more, open questions and waiting messages included. At the end of that look, it
checks whether a message, a new record of the starter's or one that takes a word
back came in meanwhile, and if so, the session stays until the next pass. Both
checks have to say that the work is over.

Then the notes are copied. After that koto is asked once more whether one of the
session's runs needs it or wasn't there during the look, even if that run has
ended again. And things are compared with how they were before the look: the
switch file, the two lists beside it, the session's messages, and the records in
koto's store that may be about the session. If there's such a run, or something
changed or can't be read, the session stays until the next pass. Otherwise niwa
makes its own checks and removes the session.

What follows from that for whoever works with these sessions:

- Record a keep word before the session is called finished, and take the word
  "finished" back on the machine where the session is.
- Open or reopen a pull request of a session's branch before you call the session
  finished, not after.
- Put nothing into the instance of a session that has stopped: it's deleted with
  the rest. Send no question or message to a session that you called finished;
  take the word back first.

Copying the notes takes a second or two mostly, and never more than 18 seconds,
because the whole check gives up after that and the session stays.

The late check doesn't touch other removals. A person's or a manager's
`niwa cleanup`, `niwa destroy` and `niwa retire` work as before, with the switch
on too, unless [the switch file can't be used](#when-the-file-cant-be-used),
[koto's shared store isn't set](#kotos-store-settings), or a koto log ends in half a
line or can't be read. Before each of them, as
before the late check, niwa asks `koto session needed`, which looks at the open
questions as well. If koto needs the session or can't decide, it stays. An open
run doesn't hold a session that has ended in a removal by hand, as before; an
open question does.

### How long a dispatch waits

`niwa dispatch` waits for the whole pass, so each part has a limit:

- The looks of the over command in one pass share 3 seconds, counted by the time
  the looks themselves take. A session that misses out stays and is looked at in
  one of the next passes. Until each has had its turn, the others repeat their
  last answer. One whose look took too long waits until the others have had
  theirs.
- A session that has just been recorded as finished goes first, in the next pass
  or the one after it. So does one whose koto request was just closed. After a
  pass that began with such sessions comes one in the usual order, so they can't
  hold up the rest.
- The late check of all sessions together gives up after 14 seconds. One
  session's check, its notes included, gives up after 18, and niwa stops it
  after 20.
- The look right before a removal has up to 8 seconds for the first session of a
  pass and 3 for each of the others. It gets more than 3 only as far as it's over
  by the 17th second of that session's check. A look that starts late still has 3
  seconds. A session whose longer look ran out of time goes behind the
  others: each of them has the longer look once before it has it again, and it's put
  back for three passes at most. Its reason ends with "the others go first next
  time".
- A session whose look right before the removal never ends costs up to 8 seconds in
  every pass. niwa's lines for the pass name it with the reason below, not the
  listing. Before you switch the clean-up on, measure on that machine how long this
  look takes.
- If the look right before a removal doesn't end in time, the reason begins with
  "not finished in time right before the removal, so it stays for now". Either
  the time ran out, or a message or a new record came in during the look; the
  reason says which. The next pass looks again.
- If the comparison after the copying finds a change, the reason says what
  changed and ends with "right before the removal, so it stays for now; the next
  pass looks again". When the switch file says `off` by then, no other session
  goes in that pass either.
- A late check that ran out of time keeps its session for 15 minutes, as any
  other late check that keeps one does. So does a check that niwa stopped during
  the look or while the notes were copied: its reason ends with "the look was
  stopped". And so does one whose copying went on into its 15th second: then
  there's no time left to ask koto again. That last question has 3 seconds.
  Without an answer in them the session stays, and the next pass looks again. On
  a machine where that question or the copying always takes too long, such a
  session stays and has to be removed by hand.
- 24 seconds after the first late check of a pass, nothing is begun any more. A
  session that gets no turn is listed as "not checked, out of time" and is among
  the first in the next pass. One that the late check kept isn't looked at again
  for 15 minutes, so the same few can't take up every pass.
- niwa ends the checks of a pass after 30 seconds, whatever hangs. The late
  checks are included.
- If koto's shared store is slow or doesn't answer, the sessions stay, the
  dispatch goes on after these limits, and the listing says what couldn't be
  read.

Those 30 seconds don't cover a deletion that's under way: niwa finishes it, and
the dispatch waits. On a Linux machine with a fast disk, deleting an instance of
1.2 GB and 76,000 files took about 1.1 seconds. Its files had just been written;
a slow disk, or one that has to read everything first, wasn't measured. If a
deletion is cut off half-way, niwa still lists the instance, and the next pass
finishes it. The late check copies the notes before it lets niwa delete anything.

## Notes

Before a session goes, the loose text files in its job folder,
`~/.claude/jobs/<id>/tmp`, are copied to
`~/.local/share/finished-session-notes/<session name>/`. Only this account can
read them, and nothing changes or deletes a copy again. If the session is looked
at once more and its notes have changed, the new copy goes beside the first,
with the session's id added to the name.

Left out are links, repositories, hidden folders, builds and caches, files that
aren't text, files over 1 MiB, and anything that looks like settings, an
environment file or a sign-in. `LEFT-OUT.txt` in the copy names each of them. If
the copy fails, takes too long, or would hold more than 10,000 files or 50 MiB,
the session stays.

Notes are copied only for sessions this command marked. A session that somebody
removes by hand goes without a copy, as before.

## Limits

- **Don't refresh the workspace's configuration by hand** (`niwa apply`) while a
  removal is running.
- **A rested worker may still owe something.** Record a keep word for it, as said at
  the top.
- **Read everything the worker wrote** since you last answered it, stop the session,
  look once more, and only then record 'finished' or close its request. A worker
  that has a question for its manager or the owner asks it through koto.
- **A worker that was stopped in the middle of a turn** stays, with or without the
  word, because nobody knows what it left half done. Wake it with
  `niwa retask`, let it finish its turn, and then stop it and record "finished".
  Or a person cleans it up by hand.
- **Start sessions only through niwa, on the machine where they run,** and look at a
  session on its own machine.
- **After `niwa retask`**, and after any resume, niwa keeps a session for 72
  hours, because it can't tell who resumed it
  ([niwa#1819](https://github.com/tsukumogami/niwa/issues/1819)).
- **Test repositories in a job folder** can keep a session. niwa counts a commit
  that was never pushed as work to be saved, in a throwaway repository too.
- **Push every commit that has to stay,** one that changes nothing included.
- **End a program that works outside the instance yourself.** A removal doesn't end
  it.
- **A koto run opened outside the instance and the job folder** is the manager's
  to look after: end or cancel it before you call the worker finished. Its own log
  and its folder stay. Leave the line `automatic` out.
- **A slow shared store** keeps sessions. The check right before a removal gives
  up after 14 seconds, and the session stays until a later pass.
- **Keep a branch in its clone, under the name it was pushed with,** while its pull
  request is open. Before you call a session finished, look yourself after a pull
  request that it opened in any other way: from a clone's default branch, from a
  branch pushed under another name or to another address, or from a fork, a bare
  repository or a clone in its job folder.
- **Use a new branch name for new work.** The check for a merged pull request goes
  by the name.
- **A session without a record of who started it** stays.
- **A session without a job folder**, or with `state.json` or `timeline.jsonl`
  missing from it, is never removed by this. That can also happen when a removal
  broke off while it was deleting the job folder; the notes are copied by then.
  The listing says so. Clean such a session up by hand.
- **A changed workspace config** makes sessions wait 10 minutes more. When
  `niwa dispatch` takes the change over, niwa writes its session records anew.
- **Only the session that made a koto request closes it,** and only the session
  that started a worker calls it finished, with `finished.sh`. A worker does
  neither for itself.
- **On macOS, a `requests` folder of koto's that is itself a link** keeps every
  session that its manager hasn't called finished, as soon as any request is in
  it. A closed koto request isn't enough there, and neither is the line
  `automatic`.
- **What a nested koto run still owes belongs into the worker's own result.**
- **A worker that also opened a koto request of its own** stays with `on` alone,
  even if the request it got from its manager is closed as resolved. It goes only
  after the session that started it has called it finished.
- **Leave the logs of a session's koto runs where they are** until the session is
  gone.
- **`finished.sh --undo` looks again after it has written,** and says so if the
  word still counts.
- **A removal can leave a job folder behind** when the session's own entry was
  already gone ([niwa#1822](https://github.com/tsukumogami/niwa/issues/1822)).
  Nothing here deletes it.
- **A session stopped with `niwa stop`** is a stopped session like any other
  here. niwa holds it down until a person's turn, `niwa retask` or
  `niwa resume`, but that doesn't keep it on disk. Without a new word from its
  manager, or a request closed later, it stays, but record a keep word if it has
  to.
- **Damaged questions.** While the switch is `on`, look once a day whether all of
  koto's records on the machine can be read. If one can't, tell this machine's
  director, who sets the switch to `off`. Look before a removal by hand as well.
