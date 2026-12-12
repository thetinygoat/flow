#!/bin/sh
# Prints what GhosttyKit is built from: the ghostty commit checked out in
# Vendor/ghostty, marked dirty when that tree has local changes.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/Vendor/ghostty"
if [ ! -e .git ]; then
  echo "ghostty submodule is empty, run: git submodule update --init" >&2
  exit 1
fi
commit="$(git rev-parse HEAD)"
changes="$(git status --porcelain)"
if [ -n "$changes" ]; then
  echo "ghostty $commit dirty"
else
  echo "ghostty $commit"
fi
