#!/usr/bin/env bash
# Whether the parts of tests/over.test.sh ran every case once: over-parts.sh <last
# line of part 1> <last line of part 2>. Both run the same cases, each under a shell
# of its own, so the number and the sum over the names have to be the same.
set -u
[ $# = 2 ] || {
  echo "FAIL: it takes the last line of each part"
  exit 1
}
for said; do
  [[ $said =~ ^PASS:\ [1-9][0-9]*\ cases\ [0-9]+-[0-9]+$ ]] || {
    echo "FAIL: a part didn't pass, or didn't say so: ${said:-nothing}"
    exit 1
  }
done
[ "$1" = "$2" ] || {
  echo "FAIL: the parts didn't run the same cases: $1 | $2"
  exit 1
}
echo "Both parts passed with the same cases: ${1#PASS: }"
