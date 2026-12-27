#!/bin/bash
# Reckless fork: the server's early-morning upstream merge (installed as ~/wildstar/upstream-merge.sh,
# run by cron at 05:00, ahead of update.sh at 06:00). It merges bezgelor's main into the deploy branch,
# compiles it and runs the public test suites in temporary containers, and pushes the deploy branch
# only when everything passes. On a conflict or a failure nothing is pushed, and update.sh installs
# whatever the branch already had. It never touches the running server or its database.
#
# The GitHub Action "Upstream sync" does the same later in the morning (GitHub starts it hours after
# its scheduled time). It stays as the second try, and it emails the owner when a merge fails.
#
# Settings: DEPLOY_BRANCH (live), DRY_RUN=1 (test, do not push), FORCE_TEST=1 (test with nothing new).
# Files: sync/repo (a clone), sync/logs (the last run's test logs). Containers: wildstar-sync-*.
set -u
cd "$(dirname "$(readlink -f "$0")")" || exit 1

BRANCH="${DEPLOY_BRANCH:-live}"
ORIGIN_URL="${ORIGIN_URL:-git@github.com:wtfcolt/WildStarServer.git}"
UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/jrimmer/bezgelor.git}"
# Seconds for the whole run, so a slow one is over before update.sh starts.
LIMIT="${LIMIT:-3000}"
N=wildstar-sync
export GIT_SSH_COMMAND="ssh -o BatchMode=yes" GIT_TERMINAL_PROMPT=0

log() { echo "$(date '+%F %T') [merge] $*"; }
fail() { log "$*; nothing pushed"; exit 1; }
left() { echo $((LIMIT - SECONDS > 1 ? LIMIT - SECONDS : 1)); }

mkdir -p sync/logs
exec 9>sync/lock
flock -n 9 || { log "another run is still going"; exit 1; }

cleanup() {
  docker rm -f $N-build $N-world1 $N-world2 $N-web $N-apps $N-pg-a $N-pg-b >/dev/null 2>&1
  docker volume rm $N-src >/dev/null 2>&1
  docker network rm $N >/dev/null 2>&1
}
trap cleanup EXIT
trap 'exit 1' INT TERM
cleanup

# -- merge -------------------------------------------------------------------------
if [ ! -d sync/repo/.git ]; then
  git clone --quiet --no-checkout "$ORIGIN_URL" sync/repo || fail "clone failed"
  git -C sync/repo remote add upstream "$UPSTREAM_URL"
fi
g() { git -C sync/repo -c user.name=upstream-merge -c user.email=upstream-merge@users.noreply.github.com -c rerere.enabled=true -c rerere.autoupdate=true "$@"; }

g merge --abort 2>/dev/null
timeout 300 git -C sync/repo fetch --quiet --no-tags origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" || fail "fetch of $BRANCH failed"
timeout 300 git -C sync/repo fetch --quiet --no-tags upstream "+refs/heads/main:refs/remotes/upstream/main" || fail "fetch of upstream failed"
g checkout --quiet --force --detach "origin/$BRANCH" || fail "checkout failed"
up=$(g rev-parse --short upstream/main)

if g merge-base --is-ancestor upstream/main HEAD; then
  log "up to date with upstream $up"
  [ "${FORCE_TEST:-0}" = 1 ] || exit 0
else
  log "merging $(g rev-list --count HEAD..upstream/main) commits, upstream $up"
  if ! g merge --quiet --no-edit -m "Merge bezgelor's main ($up) into $BRANCH" upstream/main; then
    files=$(g diff --name-only --diff-filter=U | tr '\n' ' ')
    # rerere may have resolved every conflict from an earlier fix.
    if [ -n "$files" ] || ! g commit --quiet --no-edit; then
      g merge --abort
      fail "merge conflict in: $files"
    fi
  fi
fi
new=$(g rev-parse HEAD)

# -- test --------------------------------------------------------------------------
# The same toolchain image the server is built with.
IMG=$(sed -nE 's/^FROM ([^ ]*elixir[^ ]*) AS build.*/\1/p' Dockerfile | head -1)
[ -n "$IMG" ] || fail "no elixir image in Dockerfile"
docker network create $N >/dev/null && docker volume create $N-src >/dev/null || fail "docker network or volume failed"

for i in a b; do
  docker run -d --name $N-pg-$i --network $N --cpus 1 --memory 1g --tmpfs /var/lib/postgresql/data \
    -e POSTGRES_USER=bezgelor -e POSTGRES_PASSWORD=bezgelor_ci postgres:16-alpine >/dev/null || fail "test database failed"
done

SETUP='apt-get update -qq && apt-get install -y -qq --no-install-recommends build-essential ca-certificates git openssh-client python3 >/dev/null 2>&1
git config --global --add safe.directory "*"
mix local.hex 2.5.1 --force >/dev/null && mix local.rebar --force >/dev/null || exit 1'

# start <name> <cpus> <database> <partition> <mode of the source volume> <script>: capped, and below the game in CPU priority
start() {
  docker run -d --name "$N-$1" --network $N --cpus "$2" --cpu-shares 256 --memory 8g \
    -v $N-src:/src"$5" -v "$PWD/sync/repo/.git:/repo.git:ro" \
    -e MIX_ENV=test -e LANG=C.UTF-8 -e ERL_FLAGS="+S 3:3" -e MIX_TEST_PARTITION="$4" \
    -e POSTGRES_HOST="$N-pg-$3" -e POSTGRES_PORT=5432 -e POSTGRES_USER=bezgelor -e POSTGRES_PASSWORD=bezgelor_ci \
    -e REQUIRE_DATABASE=1 -e LIMIT_HEAVY=0 -e LIMIT_LIGHT_WAIT=0 "$IMG" bash -c "$SETUP
$6" >/dev/null || fail "container $1 did not start"
}

start build 5 a "" "" "set -e
git clone --quiet --no-checkout /repo.git /src/w; cd /src/w; git checkout --quiet --detach $new
mix deps.get --check-locked; mix compile"
code=$(timeout "$(left)" docker wait $N-build)
docker logs $N-build >sync/logs/build.log 2>&1
[ "$code" = 0 ] || fail "compile of upstream $up failed (sync/logs/build.log)"
log "compiled"

# Failing suites get one more try: a timing-sensitive test should not cost a day.
suites() {
  echo "cp -a /src/w /work; cd /work
t() { ./scripts/test_all.sh --db --no-oracle --no-client-data --only $1 ${2:-}; }
t || { tail -n 60 _build/test_logs/*.log; echo SECOND-TRY; t; } || { tail -n 200 _build/test_logs/*.log; exit 1; }
echo SUITES-PASSED"
}
start world1 2.5 b 1 :ro "$(suites world '-- --partitions 2')"
start world2 2.5 b 2 :ro "$(suites world '-- --partitions 2')"
start web 1.5 a _web :ro "$(suites portal,api)"
start apps 1.5 a "" :ro "$(suites core,crypto,data,db,protocol,realm,auth,bots,dev)"

bad=""
for s in world1 world2 web apps; do
  code=$(timeout "$(left)" docker wait "$N-$s")
  docker logs "$N-$s" >"sync/logs/$s.log" 2>&1
  # (the last line too, so a container that ran nothing is not a pass)
  [ "$code" = 0 ] && [ "$(tail -n 1 "sync/logs/$s.log")" = SUITES-PASSED ] || bad="$bad $s(${code:-out of time})"
  grep -q SECOND-TRY "sync/logs/$s.log" && log "$s needed a second try"
done
[ -z "$bad" ] || fail "tests of upstream $up failed:$bad (sync/logs)"
log "tests passed"

# -- push --------------------------------------------------------------------------
if [ "${DRY_RUN:-0}" = 1 ]; then
  log "dry run: ${new:0:9} not pushed"
  exit 0
fi
# Never forced: if the branch moved meanwhile, the push is refused.
timeout 120 git -C sync/repo push --quiet origin "$new:refs/heads/$BRANCH" || fail "push of $BRANCH was refused"
log "$BRANCH is now ${new:0:9} (upstream $up), $((SECONDS / 60)) min"
