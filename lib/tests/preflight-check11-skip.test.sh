#!/usr/bin/env bash
# preflight-check11-skip.test.sh — regression tests for preflight-cli.sh Check 11's
# file_integrity_skip key (preflight 1.13.0; core-2612 technical design 03c C.10.3, fallback).
# Run: bash lib/tests/preflight-check11-skip.test.sh   (exits non-zero on any failure)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PF="$HERE/../preflight-cli.sh"
fail=0; pass=0
check(){ # name, condition-result (0 = ok)
  if [ "$2" -eq 0 ]; then echo "ok   - $1"; pass=$((pass+1)); else echo "FAIL - $1"; fail=$((fail+1)); fi
}
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# Build a fixture collection whose collection.json carries the given extra JSON (may be empty),
# with stamped api/t.md and one unstamped .claude/settings.json (and, for case d, an unstamped
# notes.md); run preflight and keep the output in $out and Check 11's section in $sec.
# $2 = "sentinel" to declare file_integrity sentinel-v1.
run_case(){ # case-id, mode, extra-json-members
  local C="$TMP/agent-index-marketplace-c11$1"
  mkdir -p "$C/api" "$C/.claude"
  local fi=""; [ "$2" = "sentinel" ] && fi='"file_integrity": "sentinel-v1",'
  printf '{\n  "name": "c11%s",\n  "version": "1.0.0",\n  "api": [],\n  %s\n  %s\n  "_file_end": "AIFS:FILE-END"\n}\n' \
    "$1" "$fi" "$3" > "$C/collection.json"
  printf '# Task\n\nBody.\n\n<!-- AIFS:FILE-END -->\n' > "$C/api/t.md"
  printf '{\n  "hooks": {}\n}\n' > "$C/.claude/settings.json"
  printf '# Notes\n\nNo marker.\n' > "$C/notes.md"
  out=$(bash "$PF" --collection "$C" 2>&1)
  sec=$(echo "$out" | sed -n '/^Check 11:/,/^  errors:/p')
}
has(){ echo "$out" | grep -qF -- "$1"; }
hasnt(){ ! echo "$out" | grep -qF -- "$1"; }
sec_has(){ echo "$sec" | grep -qF -- "$1"; }
MISS="missing AIFS:FILE-END sentinel"

# (a) settings.json listed: not checked, log line printed (notes.md still errors: it isn't listed)
run_case a sentinel '"file_integrity_skip": [".claude/settings.json"],'
hasnt ".claude/settings.json: $MISS"; check "a: listed unstamped .json is not an error" $?
sec_has "  skipped by file_integrity_skip: .claude/settings.json"; check "a: log prints the skipped list" $?
has "notes.md: $MISS"; check "a: an unlisted unstamped file is still an error" $?
sec_has "errors: 1, warnings: 0"; check "a: one Check 11 error (notes.md), no warning" $?

# (a2) multi-line array with a ./ prefix and the file alone unstamped: Check 11 clean
run_case a2 sentinel '"file_integrity_skip": [
    "./.claude/settings.json"
  ],'
rm -f "$TMP/agent-index-marketplace-c11a2/notes.md"
out=$(bash "$PF" --collection "$TMP/agent-index-marketplace-c11a2" 2>&1)
sec=$(echo "$out" | sed -n '/^Check 11:/,/^  errors:/p')
sec_has "errors: 0, warnings: 0"; check "a2: multi-line array applied, Check 11 clean" $?
sec_has "skipped by file_integrity_skip: .claude/settings.json"; check "a2: log prints the normalized path" $?

# (a3) CRLF collection.json with a multi-line array: applied, Check 11 clean
run_case a3 sentinel '"file_integrity_skip": [
    ".claude/settings.json"
  ],'
C3="$TMP/agent-index-marketplace-c11a3"; rm -f "$C3/notes.md"
awk '{printf "%s\r\n", $0}' "$C3/collection.json" > "$C3/c.tmp" && mv "$C3/c.tmp" "$C3/collection.json"
out=$(bash "$PF" --collection "$C3" 2>&1)
sec=$(echo "$out" | sed -n '/^Check 11:/,/^  errors:/p')
sec_has "errors: 0, warnings: 0"; check "a3: CRLF collection.json applied, Check 11 clean" $?
sec_has "skipped by file_integrity_skip: .claude/settings.json"; check "a3: log prints the entry" $?

# (b) same file not listed: error
run_case b sentinel ''
has ".claude/settings.json: $MISS"; check "b: unlisted unstamped .json is an error" $?
hasnt "skipped by file_integrity_skip"; check "b: no skip log line without the key" $?

# (c) entry naming a missing file: WARNING, not applied (settings.json still errors)
run_case c sentinel '"file_integrity_skip": [".claude/nope.json"],'
has "file_integrity_skip entry '.claude/nope.json' does not exist in the collection — not applied"; check "c: missing file is a warning" $?
has ".claude/settings.json: $MISS"; check "c: other files still checked" $?
sec_has "skipped by file_integrity_skip: (none)"; check "c: log shows nothing applied" $?

# (d) entry naming a .md: WARNING, not applied, and the .md is still checked
run_case d sentinel '"file_integrity_skip": ["notes.md", ".claude/settings.json"],'
has "file_integrity_skip entry 'notes.md' is not a .json file — not applied"; check "d: .md entry is a warning" $?
has "notes.md: $MISS"; check "d: the .md is still checked" $?
hasnt ".claude/settings.json: $MISS"; check "d: the valid entry alongside is applied" $?
sec_has "skipped by file_integrity_skip: .claude/settings.json"; check "d: log lists only the applied entry" $?

# (e) collection without the key: unchanged (non-sentinel: one summary warning, no skip line)
run_case e plain ''
sec_has "errors: 0, warnings: 1"; check "e: non-sentinel collection gets the single summary warning" $?
has "2 file(s) without AIFS:FILE-END sentinel"; check "e: unstamped count unchanged (settings.json, notes.md)" $?
hasnt "file_integrity_skip"; check "e: no skip output without the key" $?

echo ""
echo "pass $pass, fail $fail"
[ "$fail" -eq 0 ]
