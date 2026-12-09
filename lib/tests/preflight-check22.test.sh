#!/usr/bin/env bash
# preflight-check22.test.sh — regression tests for preflight-cli.sh Check 22 (per-backend
# addressing wording) and its v1.20.0 allow marker / owned-ids declaration (core 4.3.0, Q9).
# Cases T-C1a–k and j2 of the core-2612 technical design, part C (C.14).
# Run: bash lib/tests/preflight-check22.test.sh   (exits non-zero on any failure)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PF="$HERE/../preflight-cli.sh"
fail=0; pass=0
check(){ # name, condition-result (0 = ok)
  if [ "$2" -eq 0 ]; then echo "ok   - $1"; pass=$((pass+1)); else echo "FAIL - $1"; fail=$((fail+1)); fi
}
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# Build a fixture collection with one task file, api/t.md, whose content is read from stdin,
# run preflight on it, and keep the whole output in $out and Check 22's section in $sec.
run_case(){ # case-id
  local C="$TMP/agent-index-marketplace-c22$1"
  mkdir -p "$C/api"
  echo '{"name":"c22'"$1"'","version":"1.0.0","api":[]}' > "$C/collection.json"
  cat > "$C/api/t.md"
  out=$(bash "$PF" --collection "$C" 2>&1)
  sec=$(echo "$out" | sed -n '/^Check 22:/,/^  errors:/p')
}
has(){ echo "$out" | grep -qF -- "$1"; }                 # whole output contains the text
hasnt(){ ! echo "$out" | grep -qF -- "$1"; }
sec_has(){ echo "$sec" | grep -qF -- "$1"; }
no_error(){ sec_has "  errors: 0,"; }                    # Check 22 is never an ERROR
FLAG="per-backend addressing wording"
noflag(){ ! echo "$out" | grep -qE "api/t\.md \(line\(s\) [0-9,]+\): $FLAG"; }  # no flagged-lines warning for the file
STRAY="check22-allow marker on a line Check 22 doesn't flag"
BADR="check22-allow marker without a valid reason"
REFUSED="which can't be declared"

# (a) an unmarked org-location line is flagged
run_case a <<'EOF'
# Task

Read the shared index: `aifs_read("id:{resource_ids.shared_root}/projects-index/index.json")`.
EOF
has "api/t.md (line(s) 3): $FLAG"; check "T-C1a: unmarked org-location line is flagged" $?
sec_has "warnings: 1"; check "T-C1a: one Check 22 warning" $?
no_error; check "T-C1a: Check 22 reports no error" $?

# (b) the same kind of line with check22-allow:pointer-fallback is not flagged and is counted
run_case b <<'EOF'
# Task

Open the cross-drive anchor when the pointer has `item_drive_id`, else the bare `id:{folder_id}/element.json` for older pointers. <!-- check22-allow:pointer-fallback -->
EOF
noflag; check "T-C1b: marked line is not flagged" $?
sec_has "allowed: 1 line(s) by check22-allow marker, 0 line(s) by check22-owned-ids"; check "T-C1b: marked line counted as allowed" $?
sec_has "warnings: 0"; check "T-C1b: no Check 22 warning" $?
no_error; check "T-C1b: Check 22 reports no error" $?

# (c) a marker with an unknown reason is a WARNING and the line is still flagged
run_case c <<'EOF'
# Task

Read `aifs_read("id:{org_config_id}")` first. <!-- check22-allow:because-i-said-so -->
EOF
has "api/t.md (line(s) 3): $BADR"; check "T-C1c: unknown reason gives a bad-reason warning" $?
has "api/t.md (line(s) 3): $FLAG"; check "T-C1c: line with an unknown reason is still flagged" $?
sec_has "allowed: 0 line(s)"; check "T-C1c: not counted as allowed" $?
no_error; check "T-C1c: Check 22 reports no error" $?

# (d) a marker on a line Check 22 doesn't flag is a stray WARNING
run_case d <<'EOF'
# Task

Read `/org-config.json` by plain path. <!-- check22-allow:owned-content -->
EOF
has "api/t.md (line(s) 3): $STRAY"; check "T-C1d: marker on an unflagged line gives a stray warning" $?
noflag; check "T-C1d: the unflagged line is not reported as addressing wording" $?
hasnt "$BADR"; check "T-C1d: a valid reason is not a bad-reason warning" $?
no_error; check "T-C1d: Check 22 reports no error" $?

# (e) check22-owned-ids: client_folder_id hides id:{client_folder_id} in prose, fenced JSON and frontmatter
run_case e <<'EOF'
---
name: t
reads: id:{client_folder_id}/profile.md
---
<!-- check22-owned-ids: client_folder_id -->
# Task

Write the profile to `id:{client_folder_id}/profile.md`.

```json
{ "resource": "id:{client_folder_id}", "role": "reader" }
```
EOF
noflag; check "T-C1e: declared name hidden in prose, fenced JSON and frontmatter" $?
hasnt "$REFUSED"; check "T-C1e: client_folder_id is accepted" $?
sec_has "allowed: 0 line(s) by check22-allow marker, 3 line(s) by check22-owned-ids declaration"; check "T-C1e: three lines counted as declared" $?
sec_has "warnings: 0"; check "T-C1e: no Check 22 warning" $?
no_error; check "T-C1e: Check 22 reports no error" $?

# (f) declaring folder_id or org_config_id is refused with a WARNING and not applied
run_case f <<'EOF'
<!-- check22-owned-ids: folder_id, org_config_id -->
# Task

Read `id:{folder_id}/collection.json`.
Read `id:{org_config_id}`.
EOF
has "api/t.md: check22-owned-ids names 'folder_id', $REFUSED"; check "T-C1f: folder_id refused with a warning" $?
has "api/t.md: check22-owned-ids names 'org_config_id', $REFUSED"; check "T-C1f: org_config_id refused with a warning" $?
has "api/t.md (line(s) 4,5): $FLAG"; check "T-C1f: refused names not applied (both lines still flagged)" $?
sec_has "0 line(s) by check22-owned-ids declaration"; check "T-C1f: nothing counted as declared" $?
no_error; check "T-C1f: Check 22 reports no error" $?

# (g) a line with a declared name and an org location is still flagged
run_case g <<'EOF'
<!-- check22-owned-ids: client_folder_id -->
# Task

Copy `id:{client_folder_id}/brief.md` to `id:{resource_ids.shared_root}/briefs/`.
EOF
has "api/t.md (line(s) 4): $FLAG"; check "T-C1g: declared name plus org location still flagged" $?
hasnt "$REFUSED"; check "T-C1g: client_folder_id is accepted" $?
no_error; check "T-C1g: Check 22 reports no error" $?

# (h) a ci025-addressing-exception file is still skipped
run_case h <<'EOF'
<!-- ci025-addressing-exception: this update-path task keeps its id-anchor reads for one release. -->
# Task

On Google Drive read org-config by id: `aifs_read("id:{org_config_id}")`.
EOF
hasnt "api/t.md"; check "T-C1h: exception file is skipped" $?
sec_has "warnings: 0"; check "T-C1h: no Check 22 warning" $?
no_error; check "T-C1h: Check 22 reports no error" $?

# (i) documentation quoting the marker in backticks gives no stray or bad-reason warning
run_case i <<'EOF'
# Preflight

- A line carrying `<!-- check22-allow:pointer-fallback -->` or `<!-- check22-allow:owned-content -->` is not flagged; a file may declare qualified owned-content placeholders with `<!-- check22-owned-ids: NAME … -->`.
- A marker with another reason, such as `<!-- check22-allow:other -->`, is a WARNING.
EOF
hasnt "$STRAY"; check "T-C1i: quoted marker is not a stray marker" $?
hasnt "$BADR"; check "T-C1i: quoted marker with another reason is not a bad-reason warning" $?
hasnt "$REFUSED"; check "T-C1i: quoted declaration is not read as a declaration" $?
sec_has "warnings: 0"; check "T-C1i: no Check 22 warning" $?
no_error; check "T-C1i: Check 22 reports no error" $?

# (j) declaring cx_studio_folder_id (a collection-folder name) is refused and the line still flagged
run_case j <<'EOF'
<!-- check22-owned-ids: cx_studio_folder_id -->
# Task

Read `id:{cx_studio_folder_id}/setup/collection-setup-responses.md`.
EOF
has "api/t.md: check22-owned-ids names 'cx_studio_folder_id', $REFUSED"; check "T-C1j: cx_studio_folder_id refused with a warning" $?
has "api/t.md (line(s) 4): $FLAG"; check "T-C1j: the collection-folder line is still flagged" $?
no_error; check "T-C1j: Check 22 reports no error" $?

# (j2) names that only contain folder_id (with a suffix) are refused too
run_case j2 <<'EOF'
<!-- check22-owned-ids: cx_studio_folder_id_v2 core_folder_id_ref -->
# Task

Read `id:{cx_studio_folder_id_v2}/x.md`.
Read `id:{core_folder_id_ref}/runtime-reference.md`.
EOF
has "api/t.md: check22-owned-ids names 'cx_studio_folder_id_v2', $REFUSED"; check "T-C1j2: cx_studio_folder_id_v2 refused with a warning" $?
has "api/t.md: check22-owned-ids names 'core_folder_id_ref', $REFUSED"; check "T-C1j2: core_folder_id_ref refused with a warning" $?
has "api/t.md (line(s) 4,5): $FLAG"; check "T-C1j2: both lines still flagged" $?
no_error; check "T-C1j2: Check 22 reports no error" $?

# (k) a dotted declared name hides id:{location.folder_id} in prose; the dot is literal
run_case k <<'EOF'
<!-- check22-owned-ids: location.folder_id -->
# Task

Fall back to `id:{location.folder_id}/doc.md` when the pointer has no path.
Not the same name: `id:{locationXfolder_id}/doc.md`.
EOF
has "api/t.md (line(s) 5): $FLAG"; check "T-C1k: dotted name hides only its own placeholder (line 4 hidden, line 5 flagged)" $?
hasnt "$REFUSED"; check "T-C1k: location.folder_id is accepted" $?
sec_has "1 line(s) by check22-owned-ids declaration"; check "T-C1k: one line counted as declared" $?
no_error; check "T-C1k: Check 22 reports no error" $?

echo "# pass $pass, fail $fail"
[ $fail -eq 0 ]
