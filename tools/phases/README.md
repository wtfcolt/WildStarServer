# Content phases (our fork)

Work in progress for a phased progression release, starting with Phase 1: Level 50 Pre-Raid.

- `phases/phase1.json`: the draft manifest (gates and loot caps). No code reads it yet.
- `tools/phases/phase1_lists.py`: derives the manifest's ID lists from the client data.
- `tools/phases/update.sh`: draft of the server's daily update for this fork (not installed).

The audit and the design are in the WildStarLinux repository: `docs/phase1-audit.md` and
`docs/content-phases.md`. The design rule for this fork: our code lives in new files, and upstream
files get only marked one-line calls (`# reckless: content phases`), so merging bezgelor's main stays
conflict-free.
