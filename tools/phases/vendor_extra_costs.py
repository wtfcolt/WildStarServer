#!/usr/bin/env python3
"""Extract the item and currency costs of an archived Jabbithole vendor page.

Usage: python3 -I tools/phases/vendor_extra_costs.py <creature_id>=<saved page.html> ... > out.json

Jabbithole's "Sells" tab gives each item's cost as "<item> x N" and/or "<currency> x N". The
vendor_stock.json generator kept only the item list (prices come from the client), so vendors whose
retail price was an item (Merchant Joka 70002 and Merchant Zaraak 70004: imprints) were sold for
credits. This writes the costs as the vendor packet's extra costs (type 1 item, type 2 currency).

Pages are read from disk: fetch them yourself, politely, from the Wayback Machine (`id_` URLs).
"""
import html
import json
import re
import sys

# Character currency ids (CurrencyType); only those seen on vendor pages.
CURRENCIES = {"Credits": 1, "Renown": 2, "Elder Gems": 3, "Crafting Vouchers": 4, "Prestige": 5, "Glory": 7}


def rows(page):
    i = page.find('id="tab-sell"')
    j = page.find('id="tab-common', i)
    if i < 0:
        raise SystemExit("no Sells tab")
    for r in re.findall(r"<tr.*?</tr>", page[i:j], flags=re.S):
        tds = re.findall(r"<td.*?</td>", r, flags=re.S)
        if len(tds) < 7:
            continue
        m = re.search(r'href="/items/[^"]*-(\d+)"', tds[0])
        if not m:
            continue
        cost = tds[6]
        costs = [
            {"type": 1, "item_or_currency_id": int(i), "quantity": int(n)}
            for i, n in re.findall(r'href="/items/[^"]*-(\d+)">[^<]*</a>\s*x\s*(\d+)', cost)
        ]
        text = html.unescape(re.sub(r"\s+", " ", re.sub(r"<a [^>]*>.*?</a>", "", cost, flags=re.S)))
        text = re.sub(r"<[^>]+>", " ", text)
        for name, n in re.findall(r"([A-Z][A-Za-z ]+?)\s*x\s*(\d+)", text):
            name = name.strip()
            if name not in CURRENCIES:
                raise SystemExit(f"unknown currency {name!r} for item {m.group(1)}")
            costs.append({"type": 2, "item_or_currency_id": CURRENCIES[name], "quantity": int(n)})
        yield int(m.group(1)), costs


def main(args):
    out = {}
    for arg in args:
        creature, path = arg.split("=", 1)
        page = open(path, encoding="utf-8", errors="replace").read()
        items = {}
        for item_id, costs in rows(page):
            if len(costs) > 2:
                raise SystemExit(f"item {item_id}: more than two costs")
            if costs:
                items[str(item_id)] = costs
        out[creature] = items
    json.dump(out, sys.stdout, indent=1, sort_keys=True)
    print()


if __name__ == "__main__":
    main(sys.argv[1:])
