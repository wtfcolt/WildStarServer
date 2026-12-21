#!/bin/bash
# Reckless fork: the server's daily update (installed as ~/wildstar/update.sh, run by cron at
# 06:00). It pulls the deploy branch that the GitHub Action "Upstream sync" has already merged and
# tested, builds the image while the old containers keep running, and restarts only after a good
# build. On any failure the source goes back to the running commit and the server is not touched.
#
# Layout (as setup.sh made it): ~/wildstar/{compose.yml,Dockerfile,src/}, src a clone of the fork.
# Settings: DEPLOY_BRANCH (default live), IMAGE (default wildstar-bezgelor:local).
set -u
cd "$(dirname "$(readlink -f "$0")")" || exit 1

BRANCH="${DEPLOY_BRANCH:-live}"
IMAGE="${IMAGE:-wildstar-bezgelor:local}"
log() { echo "$(date '+%F %T') [update] $*"; }

old=$(git -C src rev-parse HEAD) || { log "src is not a git checkout"; exit 1; }

if ! git -C src fetch --quiet origin "$BRANCH"; then
  log "fetch of $BRANCH failed; still running ${old:0:9}"
  exit 1
fi
new=$(git -C src rev-parse "origin/$BRANCH")

if [ "$old" = "$new" ]; then
  log "up to date at ${old:0:9}"
  exit 0
fi

log "updating ${old:0:9} -> ${new:0:9}"
git -C src -c advice.detachedHead=false checkout --quiet --detach "$new" || { log "checkout failed"; exit 1; }

# Keep the running image under a second tag, so a bad start can go back to it by hand:
#   docker tag $IMAGE-previous $IMAGE && docker compose up -d
docker image inspect "$IMAGE" >/dev/null 2>&1 && docker tag "$IMAGE" "$IMAGE-previous"

if ! docker compose build migrate; then
  log "build of ${new:0:9} failed; source back to ${old:0:9}, the server keeps running it"
  git -C src -c advice.detachedHead=false checkout --quiet --detach "$old"
  docker image inspect "$IMAGE-previous" >/dev/null 2>&1 && docker tag "$IMAGE-previous" "$IMAGE"
  exit 1
fi

if docker compose up -d; then
  log "running ${new:0:9}"
else
  log "docker compose up failed for ${new:0:9}; the previous image is $IMAGE-previous"
  exit 1
fi
