#!/usr/bin/env bash
# Whether the four parts of tests/over.test.sh ran every case: over-parts.sh <last line
# of part 1> <of part 2> <of part 3> <of part 4>. Parts 1 and 2 are the first half of the
# cases, each under a shell of its own, and parts 3 and 4 the second half. Each line has
# to be its own part's, and in each half the number and the sum over the names have to
# be the same under both shells.
set -u
[ $# = 4 ] || {
  echo "FAIL: it takes the last line of each of the four parts"
  exit 1
}
part=0
for said; do
  part=$((part + 1))
  [[ $said =~ ^PASS:\ part\ $part:\ [1-9][0-9]*\ cases\ [0-9]+-[0-9]+$ ]] || {
    echo "FAIL: part $part didn't pass, or didn't say so: ${said:-nothing}"
    exit 1
  }
done
[ "${1#*: *: }" = "${2#*: *: }" ] || {
  echo "FAIL: the shells didn't run the same cases in the first half: $1 | $2"
  exit 1
}
[ "${3#*: *: }" = "${4#*: *: }" ] || {
  echo "FAIL: the shells didn't run the same cases in the second half: $3 | $4"
  exit 1
}
[ "${1#*: *: }" != "${3#*: *: }" ] || {
  echo "FAIL: both halves ran the same cases: $1 | $3"
  exit 1
}
echo "All four parts passed, with the same cases under both shells: ${1#*: *: }, and ${3#*: *: }"
