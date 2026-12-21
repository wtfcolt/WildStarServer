#!/usr/bin/env python3
"""Build priv/content_phases/boss_loot.json: per-boss gear tables for veteran dungeon bosses and
world bosses, from archived Jabbithole pages (harvested by harvest_items.py and harvest_npcs.py)
and the client data.

Usage:
  python3 -I tools/phases/boss_loot.py <client data dir> <bezgelor priv data dir> \
      <items.json from harvest_items.py> <npcs.json from harvest_npcs.py> > boss_loot.json

Veteran dungeons (D1): each veteran dungeon item (Item2 item_source_id 90 to 94, ilvl 78 and 80,
not retired) goes to the veteran boss(es) Jabbithole's item page records it from: every boss with at
least SHARE of the count of the item's top source, trash included. Items mostly trash dropped stay
out (trash keeps generic loot). An item no page records goes to the final boss of its source's
dungeon (listed under `unrecorded`), so every veteran item can still drop.
"Invisible Loot Unit - Obscene" (the loot proxy that duplicates boss drops) is ignored. A dungeon's
final boss also has a chance at a Complexity Matrix (D5, designed).

World bosses (D1): the boss's own named gear its page records (Item2 item_source_id 0: not one of
the random world-drop sources), as current items that exist and are not retired, quality at most 5
(no legendaries) and ilvl at most 80, recorded at least twice. A boss with no named gear on record
has no table: its random gear is capped, and a legendary roll becomes an epic one
(BezgelorWorld.ContentPhases.Loot).
"""
import collections
import json
import re
import sys

SHARE = 0.30
MATRIX = {"item_id": 81886, "chance": 0.20}
FINAL = {  # each veteran dungeon's last boss (instances/*.json encounter names)
    "stormtalons-lair": "Stormtalon",
    "ruins-of-kel-voreth": "Forgemaster Trogun",
    "skullcano": "Mordechai Redmoon",
    "sanctuary-of-the-swordmaiden": "Spiritmother Selene the Corrupted",
    "protogames-academy": "Wrathbone",
}
DUNGEONS = list(FINAL) + ["ultimate-protogames"]
# The dungeon of an item source, for items no page records (they go to its final boss).
SOURCE_DUNGEON = {90: "stormtalons-lair", 91: "ruins-of-kel-voreth", 92: "skullcano",
                  93: "sanctuary-of-the-swordmaiden", 94: "protogames-academy"}
GEAR_FAMILIES = {1, 2, 15}
WORLD_BOSS_MAX_ILVL = 80


def load(path):
    d = json.load(open(path))
    if isinstance(d, dict) and len(d) == 1:
        d = next(iter(d.values()))
    return d


def slug(name):
    name = re.sub(r"\(.*?\)", "", name).strip().lower().replace("'", "").replace(".", "")
    return re.sub(r"[^a-z0-9]+", "-", name).strip("-")


def main(client, priv, items_path, npcs_path):
    items = {r["id"]: r for r in load(f"{client}/items.json")}
    texts = load(f"{client}/texts.json")
    name = lambda i: re.sub(r"\{p:.*?\}", "", texts.get(str(items[i]["name_text_id"]), "")).strip()

    # veteran encounter creatures by name slug, per dungeon
    bosses = {}
    for d in DUNGEONS:
        doc = json.load(open(f"{priv}/instances/{d}.json"))
        for e in doc["encounters"]:
            c = e["creature_id"]
            vet = c.get("veteran") or (c.get("normal") if d == "ultimate-protogames" else None)
            if vet:
                bosses[slug(e["name"])] = {"dungeon": d, "name": e["name"], "creature_id": vet}

    def boss_of(npc):
        m = re.match(r"(.+?)-\d+(-veteran)?$", npc)
        return bosses.get(m.group(1)) if m else None

    harvested = json.load(open(items_path))
    tables = collections.defaultdict(lambda: {"gear": set(), "items_seen": 0})
    unplaced = []
    for item_id, entry in harvested.items():
        item_id = int(item_id)
        counts = collections.Counter()  # creature id (a boss) or npc slug (anything else) -> count
        for page in entry.get("pages", {}).values():
            for rows in page.values():
                for r in rows:
                    if r["npc"].startswith("invisible-loot-unit"):
                        continue
                    b = boss_of(r["npc"])
                    if b and ("-veteran" in r["npc"] or b["dungeon"] == "ultimate-protogames"):
                        counts[b["creature_id"]] += r["n"]
                    elif r["npc"].endswith("-veteran"):
                        counts[r["npc"]] += r["n"]
            if counts:
                break
        top = max(counts.values(), default=0)
        placed = [c for c, n in counts.items() if isinstance(c, int) and n >= SHARE * top]
        if not counts:
            final = FINAL[SOURCE_DUNGEON[items[item_id]["item_source_id"]]]
            creature = next(b["creature_id"] for b in bosses.values() if b["name"] == final)
            tables[creature]["gear"].add(item_id)
            tables[creature].setdefault("unrecorded", set()).add(item_id)
        elif not placed:
            unplaced.append(item_id)
        for creature in placed:
            tables[creature]["gear"].add(item_id)

    by_creature = {b["creature_id"]: b for b in bosses.values()}
    out = {}
    for creature, t in sorted(tables.items()):
        b = by_creature[creature]
        entry = {
            "name": b["name"],
            "kind": "veteran_dungeon",
            "dungeon": b["dungeon"],
            "basis": "Jabbithole item pages (archived, 2016-2023 snapshots): the veteran boss each item was recorded from.",
            "gear": sorted(t["gear"]),
            "gear_names": [name(i) for i in sorted(t["gear"])],
        }
        if t.get("unrecorded"):
            entry["unrecorded"] = sorted(t["unrecorded"])
        if FINAL.get(b["dungeon"]) == b["name"]:
            entry["extras"] = [dict(MATRIX, note="D5: Complexity Matrix (designed chance)")]
        out[str(creature)] = entry

    # world bosses
    for s, entry in json.load(open(npcs_path)).items():
        cid = entry.get("creature_id")
        rows = [r for p in entry["pages"].values() for t in p["tabs"].values() for r in t]
        seen = collections.Counter()
        for r in rows:
            it = items.get(r["id"])
            if not it or it["flags"] & 0x4000 or it["family_id"] not in GEAR_FAMILIES or it["item_source_id"] != 0:
                continue
            if it["quality_id"] > 5 or it["power_level"] > WORLD_BOSS_MAX_ILVL:
                continue
            seen[r["id"]] += r["n"]
        gear = {i for i, n in seen.items() if n >= 2}
        if cid and gear:
            out[str(cid)] = {
                "name": entry["name"],
                "kind": "world_boss",
                "basis": "Jabbithole boss page (archived): its own named gear (item source 0) recorded at least twice, quality at most 5, ilvl at most 80.",
                "gear": sorted(gear),
                "gear_names": [name(i) for i in sorted(gear)],
            }

    json.dump(
        {
            "schema": "reckless.boss_loot.v1",
            "generated_by": "tools/phases/boss_loot.py",
            "note": "Boss tables replace the random gear of these creatures one for one while content phases are on (BezgelorWorld.ContentPhases.Loot). Drop data: Jabbithole, collected from the retail game by its contributors, with thanks.",
            "trash_only_veteran_items": sorted(unplaced),
            "creatures": out,
        },
        sys.stdout,
        indent=1,
    )
    print()


if __name__ == "__main__":
    main(*sys.argv[1:5])
