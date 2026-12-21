#!/bin/bash
# DRAFT, not installed. Replaces ~/wildstar/update.sh once ~/wildstar/src is a clone of our fork
# (origin = wtfcolt/WildStarServer, upstream = jrimmer/bezgelor) on the branch we deploy.
#
# Daily: merge bezgelor's main into our branch, build, restart. A conflict or a failed build
# leaves the running server alone and says why in update.log.
set -uo pipefail

BRANCH=${DEPLOY_BRANCH:-live}
cd "$HOME/wildstar/src" || exit 1
git config rerere.enabled true      # replay conflict fixes we have already made once
git config rerere.autoupdate true

echo "== $(date -u +%FT%TZ) update"
git fetch --quiet origin && git fetch --quiet upstream || { echo "fetch failed"; exit 1; }
git checkout --quiet "$BRANCH" || exit 1
git merge --quiet --ff-only "origin/$BRANCH" || { echo "local $BRANCH has diverged from origin; fix by hand"; exit 1; }

before=$(git rev-parse HEAD)
if ! git merge --no-edit "upstream/main" >/dev/null; then
  echo "CONFLICT merging upstream/main; still running $before. Files:"
  git diff --name-only --diff-filter=U
  git merge --abort
  exit 1
fi

if [ "$(git rev-parse HEAD)" = "$before" ]; then
  echo "nothing new"; exit 0
fi

cd "$HOME/wildstar"
if ! docker compose build migrate; then
  echo "BUILD FAILED; back to $before"
  git -C src reset --quiet --hard "$before"
  exit 1
fi
docker compose up -d
git -C src push --quiet origin "$BRANCH" || echo "push to origin failed (deploy key?)"
