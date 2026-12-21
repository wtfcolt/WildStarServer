"""Derive the item, quest and vendor ID lists of the Phase 1 manifest from the client data.

Run on a machine with the extracted client tables and this repository's priv data:

    python3 -I tools/phases/phase1_lists.py <client data dir> <priv data dir> > lists.json

The manifest (apps/bezgelor_world/priv/content_phases/manifest.json) is written by hand from this output;
docs/plans/2026-12-21-content-phases.md explains every list.
"""
import collections, json, re, sys

D, P = sys.argv[1], sys.argv[2]

def load(path):
    d = json.load(open(path))
    return list(d.values())[0] if isinstance(d, dict) and len(d) == 1 else d

T = load(f"{D}/texts.json")
tx = lambda i: T.get(str(i), "") if i else ""
ITEMS = {r["id"]: r for r in load(f"{D}/items.json")}
Q = load(f"{D}/quests.json")
REWARDS = collections.defaultdict(list)
for r in load(f"{D}/quest_rewards.json"):
    REWARDS[r["quest2Id"]].append(r)

def gear(i, min_level=50):
    it = ITEMS.get(i)
    return bool(it) and it["family_id"] in (1, 2, 15) and it["required_level"] >= min_level and not it["flags"] & 0x4000

out = {}

# Raid and Arcterra gear by item source (98, 99: raid drops and raid tokens; 130: Arcterra).
by_source = collections.defaultdict(list)
for i, it in ITEMS.items():
    if gear(i) and it["item_source_id"] in (98, 99, 130):
        by_source[it["item_source_id"]].append(i)
out["raid_drop_gear"] = sorted(by_source[98])
out["raid_token_gear"] = sorted(by_source[99])
out["arcterra_gear"] = sorted(by_source[130])
out["raid_imprints"] = sorted(i for i in ITEMS if re.search(r"^(Xeno\w+|Calculated|Algebraic|Logarithmic) \w+ Imprint$", tx(ITEMS[i]["name_text_id"])))

# Arcterra quests: the Arcterra category (77) and the Shiverskull world story (zone 4762).
out["arcterra_quests"] = sorted(q["ID"] for q in Q if q["questCategoryId"] == 77 or (q["questCategoryId"] == 60 and q["worldZoneId"] == 4762))
# Later raid attunements (Raid category 76: Redmoon Terror, Initialization Core Y-83).
out["later_raid_attunement_quests"] = sorted(q["ID"] for q in Q if q["questCategoryId"] == 76)

# Vendor gear above a given item level, per vendor (reference and derived lists only: guess lists sell none).
stock = json.load(open(f"{P}/vendor_stock.json"))["vendor_stock"]
vend = {}
for v in stock:
    ids = [x["item_id"] for x in v["items"] if gear(x["item_id"])]
    if ids:
        vend[v["creature_id"]] = {"name": v["name"], "by_item_level": dict(sorted(collections.Counter(ITEMS[i]["power_level"] for i in ids).items()))}
out["vendors_selling_level50_gear"] = vend

# Schematics whose output is level-50 gear above 72 (the Master Complex tier, 72, stays: it is the Phase 1 crafting target).
out["schematics_above_72"] = sorted(
    s["ID"] for s in load(f"{D}/TradeskillSchematic2.json")
    if any(gear(o) and ITEMS[o]["power_level"] > 72 for o in (s["item2IdOutput"], s["item2IdOutputCrit"])))

# Contract reward track rows whose choices are gear above 80.
out["reward_track_rows_above_80"] = sorted(
    r["ID"] for r in load(f"{D}/RewardTrackRewards.json")
    if any(gear(r[k]) and ITEMS[r[k]]["power_level"] > 80 for k in ("rewardChoiceId00", "rewardChoiceId01", "rewardChoiceId02")))

json.dump(out, sys.stdout, indent=1)
