#!/usr/bin/env bash
# Runs before every Bash tool call. Only acts on "git push": blocks the push (exit 2)
# when the app script has a syntax error, or the app changed without a sw.js cache bump.
cmd=$(python3 -c 'import json,sys;print(json.load(sys.stdin).get("tool_input",{}).get("command",""))' 2>/dev/null)
case "$cmd" in *"git push"*) ;; *) exit 0 ;; esac
cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0
[ -f injaz.dc.html ] || exit 0
tmp=$(mktemp --suffix=.js)
python3 - "$tmp" <<'P' || { echo "pre-push: could not read the app script" >&2; exit 2; }
import re,sys
s=open('injaz.dc.html',encoding='utf-8').read()
b=max(re.findall(r'<script[^>]*>(.*?)</script>',s,re.S),key=len)
open(sys.argv[1],'w',encoding='utf-8').write(b)
P
if ! out=$(node --check "$tmp" 2>&1); then rm -f "$tmp"; echo "pre-push: syntax error in injaz.dc.html script:" >&2; echo "$out" | head -8 >&2; exit 2; fi
rm -f "$tmp"
git fetch -q origin v2 2>/dev/null
if ! git diff --quiet origin/v2...HEAD -- injaz.dc.html 2>/dev/null && git diff --quiet origin/v2...HEAD -- sw.js 2>/dev/null; then
  echo "pre-push: injaz.dc.html changed but sw.js CACHE (dmc-shell-vNN) was not bumped" >&2; exit 2
fi
exit 0
