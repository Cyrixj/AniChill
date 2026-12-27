#!/bin/sh
# Replaces one folder on the ci-outputs branch with fresh build output.
# Usage: save_outputs.sh <folder with files> <name on the branch>
set -e
git config user.name github-actions
git config user.email 41898282+github-actions[bot]@users.noreply.github.com
sha="$(git rev-parse HEAD)"
if git fetch --depth 1 origin ci-outputs; then
  git checkout -q -B ci-outputs FETCH_HEAD
else
  git checkout -q --orphan ci-outputs
  git rm -rfq .
fi
rm -rf "$2"
mkdir -p "$2"
find "$1" -type f \( -name '*.ipa' -o -name '*.png' -o -name '*.mp4' \) -exec cp {} "$2/" \;
echo "$sha" > "$2/COMMIT"
git add "$2"
git commit -qm "Save $2 from $sha"
git push origin ci-outputs
