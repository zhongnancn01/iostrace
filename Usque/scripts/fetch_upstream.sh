#!/usr/bin/env bash
# Check out the pinned usque-app source into $1 and apply iOS patches.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dest="${1:?usage: fetch_upstream.sh <dest>}"
# shellcheck disable=SC1091
eval "$(sed 's/#.*//' "$here/upstream.env")"
if [[ ! -d "$dest/.git" ]]; then
  git init -q "$dest"
  git -C "$dest" remote add origin "$USQUE_REPO"
fi
git -C "$dest" fetch -q --depth 1 origin "$USQUE_COMMIT"
git -C "$dest" checkout -q --force --detach FETCH_HEAD
shopt -s nullglob
for patch in "$here"/patches/*.patch; do
  echo "Applying $(basename "$patch")"
  git -C "$dest" apply --whitespace=nowarn "$patch"
done
echo "usque-app $(git -C "$dest" rev-parse --short HEAD) ready at $dest"
