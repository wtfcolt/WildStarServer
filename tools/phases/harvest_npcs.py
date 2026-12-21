#!/usr/bin/env python3
"""Harvest archived Jabbithole NPC pages (Wayback Machine): the items each NPC was recorded dropping.

Polite (2.5 s between requests, backing off on errors) and resumable: results go to <out>/npcs.json.
Usage: python3 -I tools/phases/harvest_npcs.py <out dir> <input json>
"""
import json,re,sys,time,urllib.request,html,os
OUT=sys.argv[1]; os.makedirs(OUT,exist_ok=True)
npcs=json.load(open(sys.argv[2]))
res_path=os.path.join(OUT,"npcs.json")
res=json.load(open(res_path)) if os.path.exists(res_path) else {}
def get(url):
    for a in range(4):
        time.sleep(2.5)
        try:
            with urllib.request.urlopen(urllib.request.Request(url,headers={"User-Agent":"research-script"}),timeout=120) as r: return r.read().decode("utf-8","replace")
        except Exception as e:
            print("retry",url,e,file=sys.stderr); time.sleep(15*(a+1))
    return None
def slug(n): return re.sub(r"[^a-z0-9]+","-",n.lower().replace("'","")).strip("-")
def parse(h):
    lvl=re.search(r"Level:?\s*</[^>]+>\s*([0-9]+)",h)
    out={}
    for tab in re.findall(r'id="(tab-[a-z]*drop[a-z0-9]*)"',h):
        i=h.find(f'id="{tab}"'); j=h.find('id="tab-',i+10); seg=h[i:j if j>0 else len(h)]
        rows=[]
        for r in re.findall(r"<tr.*?</tr>",seg,flags=re.S):
            m=re.search(r'href="/items/[^"]*?-(\d+)(?:-[a-z0-9]+)?"[^>]*>([^<]+)</a>',r); c=re.search(r"\((\d+)/(\d+)\)",r)
            tds=[html.unescape(re.sub(r"<[^>]+>","",t)).strip() for t in re.findall(r"<td.*?</td>",r,flags=re.S)]
            if m and c: rows.append({"id":int(m.group(1)),"name":html.unescape(m.group(2)),"cols":tds[1:6],"n":int(c.group(1)),"of":int(c.group(2))})
        out[tab]=rows
    return out
for npc in npcs:
    s=slug(npc["name"])
    if s in res and res[s].get("done"): continue
    cdx=get(f"https://web.archive.org/cdx/search/cdx?url=jabbithole.com/npcs/{s}-*&output=json&fl=original,timestamp&filter=statuscode:200")
    try: rows=json.loads(cdx)[1:] if cdx and cdx.strip() else []
    except Exception: rows=[]
    latest={}
    for orig,ts in rows:
        p=re.sub(r"^https?://[^/]+","",orig)
        if not re.match(rf"/npcs/{re.escape(s)}-\d+(-veteran)?$",p): continue
        if ts>latest.get(p,("",""))[0]: latest[p]=(ts,orig)
    entry={"name":npc["name"],"creature_id":npc.get("id"),"pages":{}}
    for p,(ts,orig) in sorted(latest.items()):
        h=get(f"https://web.archive.org/web/{ts}id_/{orig}")
        if h is None: continue
        entry["pages"][p]={"ts":ts,"tabs":parse(h)}
        print(npc["name"],p,ts,{t:len(v) for t,v in entry["pages"][p]["tabs"].items()},file=sys.stderr)
    entry["done"]=cdx is not None
    res[s]=entry
    json.dump(res,open(res_path,"w"))
