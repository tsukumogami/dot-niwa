# Removing finished sessions

A dispatched session that has done its work stays on disk, with its own clones
of every repository, until somebody removes it. This workspace can let niwa
remove such sessions by itself. It's off until somebody switches it on, on each
machine separately.

Two things to know first:

- **No record tells a worker that waits for its next task from one that's
  finished.** If you plan to use a session again, put its name on the keep
  list.
- **Whoever merges a worker's pull request sees to it that the worker's koto run
  is ended.** A session with an open run is never removed, so this habit is what
  makes the rest work.

## Switching it on

The machine needs niwa 0.69.0 or later (`niwa version`). Older versions remove a
session holding a commit that only git's logs remember, for example one left
behind by `git reset`. The scripts don't check the version.

The switch is one file on the machine:
`~/.config/tsukumogami/remove-finished-sessions`. Without it, nothing is removed
by this. An example:

```
on
koto 0.62.0
keep worker_two
```

- The first line is the word `on`.
- `koto <version>` is the oldest koto that may be used here. Without this line,
  or with an older koto on the machine, nothing is removed. koto up to 0.61.1
  says nothing about a question it can't read, neither in its list of open
  questions ([koto#1231](https://github.com/tsukumogami/koto/issues/1231)) nor
  when it's asked whether a path is still needed
  ([koto#1233](https://github.com/tsukumogami/koto/issues/1233)). So write the
  first release whose notes name both fixes; the version above is only an
  example. It's three numbers, and a pre-release counts as older than its
  release.
- `keep <session name>` keeps that session, whatever else is recorded about it.
  Write the exact name, one session on each line. The keep list wins over
  everything.
- `automatic`, on a line of its own, lets a session count as finished without
  anybody's word. See [the automatic rule](#the-automatic-rule). Before you add
  it, look at a fresh listing with the keep list in place.

If the file can't be read, or holds a line that isn't one of these, no session
is removed, and the listing says which line it is. The last line needs its line
end too, because without one it may be cut off. To switch it off, delete the
file.

## Looking before anything goes

```
sh <workspace>/.niwa/answers/finished-list.sh
```

This prints every stopped session with `remove` or `keep` and the reason, and it
changes nothing. It works with the switch off too. The sessions come in four
groups: would go; finished, but stays because of koto's version; stays; and
couldn't check, which also means keep. Under a session that is finished, it
shows the end of what the last koto run gave as its result. Read that: a run can
end well and still say that something is owed, and no script can judge it.

If koto says that it can't read some of its records, the listing names each of
them at the top. One damaged record can keep every session on the machine, since
it may hold a question for any of them. After an update of koto, the listing may
name a new field in koto's answer there. Nothing is removed then until somebody
has looked at what the field means and added it to `over.sh`.

The listing asks koto and GitHub, so run it from a session or terminal that is
signed in to both. It takes about a second for each session. niwa makes its own
checks afterwards and may keep some of the sessions marked `remove`. A name on
the keep list that matches no session is reported at the end, because it may be
a typing mistake.

`niwa list` shows the answer niwa itself got the last time it asked.

## Calling a session finished

The session that started a worker can say that the worker is finished:

```
sh <workspace>/.niwa/answers/finished.sh worker_one
sh <workspace>/.niwa/answers/finished.sh --undo worker_one
```

The first records it, the second takes it back. Recording removes nothing by
itself. Any message sent to the worker afterwards cancels it, since the worker
may have more to do.

The word isn't enough while a koto run in the worker's instance is open. End the
run, or give it up with `koto cancel <run>`.

## What counts as finished

A session is removed only if all of this was read and holds:

1. Another session started it as a worker. A session a person opened, a manager,
   a director, a coordinator, and a session that started others itself all stay.
2. It isn't on the keep list.
3. It has stopped, and its last turn came to a normal end. A session that a
   usage limit or an error stopped stays.
4. Its work is recorded as finished, in one of these ways:
   - the session that started it said so, and it was told nothing since;
   - every koto request it worked on is closed as resolved, its part in each
     ended with finished work, and it was told nothing since;
   - with `automatic` on, the rule below.
5. None of its koto runs is open.
6. No question it raised, and none waiting for its answer, is open. A session is
   kept when its question records can't be fully read.
7. No branch in its repositories has an open pull request. If git doesn't know a
   clone's default branch, the session stays. If it counts as
   finished because of a koto request, at least one has a merged one. A pull
   request that came from a fork doesn't count as merged work.
8. Its own files have been unchanged for 10 minutes, so that a scheduled copy of
   these files can finish. They are `state.json` and `timeline.jsonl` in its job
   folder, which a removal deletes, and niwa's record of the session. One of the
   next passes takes the session. If one of the files is missing, or its time
   can't be read or lies in the future, the session stays.
9. Its notes were copied. See [notes](#notes).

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

### The automatic rule

With the line `automatic`, a session also counts as finished when its records
show it by themselves:

- Every koto run in its instance has ended. In each folder the last run counts,
  and it ended as `done`, or as `done_blocked` with the pull request of the
  branch checked out there merged after the run ended. The clone's default
  branch doesn't count for that, nor does a pull request from a fork. A
  cancelled run, or one with any other end, keeps the session.
- The last run has a pull request, and it was merged. A run without one keeps
  the session: koto's result has no field that says a run delivers none.
- None of these pull requests is open.
- For six hours no run ended, none of these pull requests was merged, and the
  session did nothing.

It's a file of its own, `.niwa/answers/automatic.sh`. Without the line, it isn't
read.

## How it runs

niwa asks in two steps, because it hands credentials only to the second:

1. **The over command**, `.niwa/answers/over.sh`, is asked about each stopped
   session in every removal pass, so before every `niwa dispatch`. It reads only
   what the machine holds. A yes marks the session for removal.
2. **The late check**, `.niwa/answers/before-remove.sh`, runs right before niwa
   would remove a session marked that way. It asks everything again, now through
   koto's shared store, and reads the open questions and the pull requests. So
   the first step alone may call a session finished that has an open question or
   pull request, or whose manager took the word back on another machine. The
   late check then keeps it.

The late check doesn't touch other removals. A person's or a manager's
`niwa cleanup`, `niwa destroy` and `niwa retire` work as before, with the switch
on too. Before each of them, as before the late check, niwa asks
`koto session needed`, which looks at the open questions as well. If koto needs
the session or can't decide, it stays.

### How long a dispatch waits

`niwa dispatch` waits for the whole pass, so each part has a limit:

- All questions to the over command in one pass share 3 seconds. A session that
  misses out stays and is looked at in one of the next passes. Until each has
  had its turn, the others repeat their last answer.
- The late check of one session gives up after 14 seconds, or 18 with the notes,
  and niwa stops it after 20. With koto's shared store it took about 10 seconds,
  most of it for the list of open questions. Eight seconds after the first late
  check of a pass, no other one starts. A session the late check kept isn't
  looked at again for 15 minutes.
- niwa ends the checks of a pass after 30 seconds, whatever hangs. The late
  checks are included.

Those 30 seconds don't cover a deletion that's under way: niwa finishes it, and
the dispatch waits. On a Linux machine with a fast disk, deleting an instance of
1.2 GB and 76,000 files took about 1.1 seconds. Its files had just been written;
a slow disk, or one that has to read everything first, wasn't measured. If a
deletion is cut off half-way, niwa still lists the instance, and the next pass
finishes it. The notes are copied before anything is deleted.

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
the copy fails, takes too long, or would hold more than 2,000 files or 50 MiB,
the session stays.

Notes are copied only for sessions this command marked. A session that somebody
removes by hand goes without a copy, as before.

## Limits

- **A rested worker looks finished** to the automatic rule, as said at the top.
- **After `niwa retask`**, and after any resume, niwa keeps a session for 72
  hours, because it can't tell who resumed it
  ([niwa#1819](https://github.com/tsukumogami/niwa/issues/1819)).
- **Test repositories in a job folder** can keep a session. niwa counts a commit
  that was never pushed as work to be saved, in a throwaway repository too.
- **An unpushed commit that changes nothing**, as `git commit --allow-empty`
  makes, doesn't keep a session.
- **A program that works outside the instance** doesn't keep a session, even if
  it has one of the instance's files open or works in the job folder. It isn't
  ended.
- **Some open pull requests aren't seen.** Pull requests are looked up by the
  names of the branches in the instance's clones. One isn't found if its branch
  was deleted there, or was pushed under another name without git's record of
  it. The same goes for one opened from a fork's clone into the original
  repository, and for one from a clone in the job folder.
- **A branch name that was used before** can mislead the check for a merged pull
  request when a session counts as finished because of a koto request: an older
  one with the same name counts too. The automatic rule looks at the time as
  well.
- **A session without a record of who started it** stays.
- **A session without a job folder**, or with `state.json` or `timeline.jsonl`
  missing from it, is never removed by this. That can also happen when a removal
  broke off while it was deleting the job folder; the notes are copied by then.
  The listing says so. Clean such a session up by hand.
- **A changed workspace config** makes sessions wait 10 minutes more. When
  `niwa dispatch` takes the change over, niwa writes its session records anew.
- **A koto run or request that only another machine knows** isn't seen.
- **A question that was open when its koto run was imported** isn't seen: koto
  doesn't list it any more after `koto session import`. Withdraw it before the
  import and raise it again afterwards.
- **A take-back whose record is missing altogether** isn't noticed: koto still
  counts the word then, and says nothing about it. So `finished.sh --undo` looks
  again after it has written, and says so if the word still counts.
- **A removal can leave a job folder behind** when the session's own entry was
  already gone ([niwa#1822](https://github.com/tsukumogami/niwa/issues/1822)).
  The listing doesn't show such folders, and nothing here deletes them.
- **A session stopped with `niwa stop`** is a stopped session like any other
  here. niwa holds it down until a person's turn, `niwa retask` or
  `niwa resume`, but that doesn't keep it on disk. Use the keep list for that.
