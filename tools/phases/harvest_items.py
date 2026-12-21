#!/usr/bin/env python3
"""Harvest archived Jabbithole item pages (Wayback Machine): which NPCs each item was recorded from.

Polite (2.5 s between requests, backing off on errors) and resumable: results go to <out>/items.json.
Usage: python3 -I tools/phases/harvest_items.py <out dir> <input json>
"""
import json,re,sys,time,urllib.request,html,os
OUT=sys.argv[1]; os.makedirs(OUT,exist_ok=True)
items=json.load(open(sys.argv[2]))
res_path=os.path.join(OUT,"items.json")
res=json.load(open(res_path)) if os.path.exists(res_path) else {}
def get(url):
    for a in range(4):
        time.sleep(2.5)
        try:
            with urllib.request.urlopen(urllib.request.Request(url,headers={"User-Agent":"research-script"}),timeout=90) as r: return r.read().decode("utf-8","replace")
        except Exception as e:
            print("retry",url,e,file=sys.stderr); time.sleep(15*(a+1))
    return None
def parse(h):
    out={}
    for tab in re.findall(r'id="(tab-[a-z]*drop[a-z0-9]*)"',h):
        i=h.find(f'id="{tab}"'); j=h.find('id="tab-',i+10); seg=h[i:j if j>0 else len(h)]
        rows=[]
        for r in re.findall(r"<tr.*?</tr>",seg,flags=re.S):
            m=re.search(r'href="/npcs/([^"]+)"',r); c=re.search(r"\((\d+)/(\d+)\)",r)
            if m and c: rows.append({"npc":m.group(1),"n":int(c.group(1)),"of":int(c.group(2))})
        out[tab]=rows
    return out
for it in items:
    key=str(it["id"])
    if key in res and res[key].get("done"): continue
    cdx=get(f"https://web.archive.org/cdx/search/cdx?url=jabbithole.com/items/{it['slug']}&output=json&fl=timestamp&filter=statuscode:200")
    try: snaps=[r[0] for r in json.loads(cdx)[1:]] if cdx and cdx.strip() else []
    except Exception: snaps=[]
    entry={"name":it["name"],"snapshots":snaps,"pages":{}}
    # newest first: the F2P-era pages carry the drop sources
    for ts in sorted(snaps,reverse=True)[:2]:
        h=get(f"https://web.archive.org/web/{ts}id_/http://www.jabbithole.com/items/{it['slug']}")
        if h is None: continue
        p=parse(h); entry["pages"][ts]=p
        if any(p.values()): break
    entry["done"]=cdx is not None
    res[key]=entry
    json.dump(res,open(res_path,"w"))
    print(it["id"],it["name"],len(snaps),{ts:{t:len(v) for t,v in p.items()} for ts,p in entry["pages"].items()},file=sys.stderr)
