import json, subprocess, sys, collections, re
log, spawn, app = sys.argv[1], sys.argv[2].split(), sys.argv[3:]
own = {}
for path in app:
    out = subprocess.run(["dwarfdump", "--uuid", path], capture_output=True, text=True).stdout
    for u in re.findall(r"UUID: (\S+)", out): own[u] = path
events = []
for line in open(log):
    try: e = json.loads(line)
    except ValueError: continue
    if "eventMessage" in e: events.append(e)
frames = lambda e: [(f["imageUUID"], f["imageOffset"]) for f in e.get("backtrace", {}).get("frames", [])]
hits = [e for e in events if "nvalid frame" in e["eventMessage"]]
want = sorted({f for e in hits for f in frames(e)})
names = {}
system = [f for f in want if f[0] not in own]
for i in range(0, len(system), 200):
    args = [str(x) for f in system[i:i + 200] for x in f]
    for l in subprocess.run(spawn + args, capture_output=True, text=True).stdout.splitlines():
        u, o, lib, name = l.split(" ", 3); names[u, int(o)] = lib.split("/")[-1] + " " + name
for u, o in want:
    if u in own:
        t = subprocess.run(["atos", "-o", own[u], "-offset", hex(o)], capture_output=True, text=True).stdout
        names[u, o] = "APP " + t.strip()
seen = {}
for e in events:
    if e not in hits: print(e["timestamp"][11:23], e["eventMessage"][:150]); continue
    key = tuple(frames(e)); new = key not in seen; seen.setdefault(key, len(seen) + 1)
    print(e["timestamp"][11:23], "HIT", e["processImagePath"].split("/")[-1], "stack", seen[key])
print("hits", len(hits))
for key, n in seen.items():
    text = "\n".join("  %2d %s" % (i, names.get(f, f"{f[0]} {f[1]}")) for i, f in enumerate(key))
    print(f"--- stack {n}")
    print(subprocess.run(["xcrun", "swift-demangle", "--simplified"], input=text, capture_output=True, text=True).stdout or text)
