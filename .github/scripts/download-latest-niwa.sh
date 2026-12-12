#!/usr/bin/env bash
# Downloads the latest published niwa release into a directory, checked
# against that release's own checksums.txt.
#
# The niwa-flags and config-load jobs both get niwa from here, so this is the
# one place that decides which niwa CI runs. It tracks the latest release on
# purpose: CI applies niwa's newest rules, and there is no version to bump.
# A hard-coded sha256 can't follow a moving release, so the binary is checked
# against the checksums.txt published with the same release. That catches a
# corrupt or partial download and a swapped asset, but not a release whose
# binary and checksums.txt were both replaced; the old pinned sha256 did. The
# old pin also kept CI no newer than the hosts' niwa; tracking the latest
# release drops that on purpose, so a rule a newer niwa adds fails CI before
# the hosts upgrade. The resolved version is printed to the job log.
#
# The latest release is read with `gh release view`, which needs GH_TOKEN
# (the job's github.token) in the environment.
#
# Usage: .github/scripts/download-latest-niwa.sh <dest-dir> [asset]
#   Writes <dest-dir>/niwa. The asset defaults to niwa-linux-amd64.
#
# Exit status: 0 when niwa is downloaded and its checksum matches, non-zero
# when the release can't be resolved, a download fails, the asset has no
# line in checksums.txt, or the checksum doesn't match.

set -euo pipefail

repo=tsukumogami/niwa
dest=${1:?usage: download-latest-niwa.sh <dest-dir> [asset]}
asset=${2:-niwa-linux-amd64}

tag=$(gh release view -R "$repo" --json tagName -q .tagName)
if [ -z "$tag" ]; then
    echo "could not resolve the latest $repo release" >&2
    exit 1
fi
echo "niwa release: $tag"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

gh release download "$tag" -R "$repo" -D "$work" -p "$asset" -p checksums.txt

# Keep only the asset's own line, so sha256sum checks that one file and a
# missing line fails instead of passing on an empty list.
if ! grep -E "^[0-9a-f]{64}  ${asset}\$" "$work/checksums.txt" > "$work/asset.sha256"; then
    echo "checksums.txt for $tag has no line for $asset" >&2
    exit 1
fi
(cd "$work" && sha256sum -c asset.sha256)

mkdir -p "$dest"
install -m 0755 "$work/$asset" "$dest/niwa"
"$dest/niwa" --version
