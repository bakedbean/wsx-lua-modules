#!/bin/sh
# Runs the module tests. Needs Lua 5.4 (what wsx embeds) and jq.
cd "$(dirname "$0")/.." || exit 1
LUA=$(command -v lua5.4 || command -v lua-5.4 || ls /opt/homebrew/opt/lua@5.4/bin/lua 2>/dev/null || command -v lua)
[ -n "$LUA" ] || { echo "tests need Lua 5.4 (what wsx embeds), and no lua is on PATH" >&2; exit 1; }
case $("$LUA" -v 2>&1) in
  "Lua 5.4"*) ;;
  *) echo "tests need Lua 5.4, what wsx embeds; $LUA is: $("$LUA" -v 2>&1)" >&2; exit 1 ;;
esac
status=0
for t in tests/*_test.lua; do
  PATH="$PWD/tests/bin:$PATH" "$LUA" "$t" || status=1
done
exit $status
