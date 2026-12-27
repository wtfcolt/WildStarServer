# Content phases (our fork)

A phased progression release, starting with Phase 1: Level 50 Pre-Raid.

- `apps/bezgelor_world/priv/content_phases/manifest.json`: the manifest (gates and loot caps), read by `BezgelorWorld.ContentPhases`.
- `apps/bezgelor_world/priv/content_phases/vendor_extra_costs.json`: retail extra costs, from `vendor_extra_costs.py`.
- `tools/phases/phase1_lists.py`: derives the manifest's ID lists from the client data.
- `tools/phases/server-update.sh`: the server's daily update for this fork (install as
  `~/wildstar/update.sh`): pulls `live`, builds, restarts only after a good build.
- `tools/phases/upstream-merge.sh`: the server's own merge at 05:00 Eastern, an hour before its update (install as
  `~/wildstar/upstream-merge.sh`, log `~/wildstar/merge.log`): merges bezgelor's main into `live`, compiles and runs
  the public test suites in temporary containers, and pushes only when everything passes.
- `.github/workflows/upstream-sync.yml`: merges bezgelor's main into `live` at 07:30 UTC, after a clean
  merge and passing tests only; on a failure it pushes nothing, fails and opens an issue.
  GitHub starts it hours late (9 to 10 AM Eastern), so it is the second try after `upstream-merge.sh`.
- `tools/phases/vendor_extra_costs.py`: extracts vendor extra costs from archived Jabbithole pages.

Branches: `main` mirrors bezgelor's main (the Action force-pushes it); `live` is what the server runs;
`phases` is where work happens before it goes to `live`. Scheduled workflows run from the default
branch, so the fork's default branch on GitHub must be `live`, and Actions must be enabled on the fork.

The audit and the design are in the WildStarLinux repository: `docs/phase1-audit.md` and
`docs/content-phases.md`. The design rule for this fork: our code lives in new files, and upstream
files get only marked one-line calls (`# reckless: content phases`), so merging bezgelor's main stays
conflict-free.
