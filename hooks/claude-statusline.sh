#!/bin/bash
# Claude Code status line hook for Headroom.
# Claude Code pipes session JSON (including rate limits) to this script.
# We save it for Headroom and print a short status line. No tokens are used.
CACHE="$HOME/.cache/headroom"
mkdir -p "$CACHE"
input=$(cat)
echo "$input" | /usr/bin/python3 -c '
import sys, json, os
d = json.load(sys.stdin)
cache = os.path.expanduser("~/.cache/headroom")
if d.get("rate_limits"):
    tmp = os.path.join(cache, "claude.json.tmp")
    with open(tmp, "w") as f:
        json.dump({"rate_limits": d["rate_limits"]}, f)
    os.replace(tmp, os.path.join(cache, "claude.json"))
model = (d.get("model") or {}).get("display_name", "Claude")
parts = [model]
for key, label in (("five_hour", "5h"), ("seven_day", "wk")):
    p = ((d.get("rate_limits") or {}).get(key) or {}).get("used_percentage")
    if p is not None:
        parts.append(f"{label} {round(p)}%")
print(" · ".join(parts))
' 2>/dev/null || echo "Claude"
