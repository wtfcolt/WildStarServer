# Content phases (our fork)

Work in progress for a phased progression release, starting with Phase 1: Level 50 Pre-Raid.

- `apps/bezgelor_world/priv/content_phases/manifest.json`: the manifest (gates and loot caps), read by `BezgelorWorld.ContentPhases`.
- `apps/bezgelor_world/priv/content_phases/vendor_extra_costs.json`: retail extra costs, from `vendor_extra_costs.py`.
- `tools/phases/phase1_lists.py`: derives the manifest's ID lists from the client data.
- `tools/phases/update.sh`: draft of the server's daily update for this fork (not installed).

The audit and the design are in the WildStarLinux repository: `docs/phase1-audit.md` and
`docs/content-phases.md`. The design rule for this fork: our code lives in new files, and upstream
files get only marked one-line calls (`# reckless: content phases`), so merging bezgelor's main stays
conflict-free.
