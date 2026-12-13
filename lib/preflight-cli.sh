#!/usr/bin/env bash
# preflight-cli.sh — Mechanical preflight checks for a collection, in pure bash.
#
# Usage:  bash preflight-cli.sh --collection <path> [--quiet] [--channel <name>]
#   <path> is a collection repo (collection.json) or a filesystem adapter repo
#   (adapter.json, no collection.json). Adapter mode (DC-001) runs the checks that
#   apply to adapters: 4, 5, 7, 14, 15, 18 and 19.
#   --channel <name>  stage mode (release-stage passes it): Check 12 also accepts a catalog version
#                     that equals a sibling's collection.json/adapter.json on its local
#                     origin/channel/<name> ref (read with git show; nothing is fetched or checked out)
# Exits:  0 = pass (warnings OK), 1 = errors, 2 = invocation error
#
# No external dependencies beyond standard POSIX tools (grep, sed, awk, find, tr).
# Runs the structural subset of @ai:preflight that doesn't need agent reasoning.

set -u

QUIET=0
COLL=""
CHANNEL=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --collection) COLL="$2"; shift 2 ;;
        --quiet) QUIET=1; shift ;;
        --channel) CHANNEL="${2:-}"; shift 2 ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

if [[ -z "$COLL" ]] || [[ ! -d "$COLL" ]]; then
    echo "Usage: bash preflight-cli.sh --collection <path> [--quiet] [--channel <name>]" >&2
    exit 2
fi
if [[ -n "$CHANNEL" ]] && [[ ! "$CHANNEL" =~ ^[a-z0-9][a-z0-9-]{0,39}$ ]]; then
    echo "invalid --channel name '$CHANNEL'" >&2
    exit 2
fi

COLL="$(cd "$COLL" && pwd)"
MODE=collection
if [[ ! -f "$COLL/collection.json" ]]; then
    if [[ -f "$COLL/adapter.json" ]]; then
        MODE=adapter   # filesystem adapter repo (DC-001): no collection.json, version in adapter.json
    else
        echo "✗ collection.json not found at $COLL (and no adapter.json, so not an adapter repo either)" >&2
        exit 2
    fi
fi

# ── Parse collection.json (no jq) ───────────────────────────────────────────
get_json_field() {
    # Extract a top-level string field's value from a JSON file. Naïve but
    # works for our well-formed files. Returns first match.
    local file="$1"
    local field="$2"
    grep -m1 "\"$field\":" "$file" | sed 's/.*"'"$field"'":[[:space:]]*"\([^"]*\)".*/\1/'
}

MANIFEST="$COLL/collection.json"; [[ "$MODE" == "adapter" ]] && MANIFEST="$COLL/adapter.json"
COLL_NAME=$(get_json_field "$MANIFEST" name)
COLL_VERSION=$(get_json_field "$MANIFEST" version)

if [[ -z "$COLL_VERSION" ]]; then
    echo "✗ could not parse version from $MANIFEST" >&2
    exit 2
fi

log() { [[ "$QUIET" -eq 0 ]] && echo "$@"; }

ERRORS=()
WARNINGS=()
err() { ERRORS+=("$1"); }
warn() { WARNINGS+=("$1"); }

log "preflight: $COLL_NAME v$COLL_VERSION at $COLL"
[[ "$MODE" == "adapter" ]] && log "mode: adapter (adapter.json) — running Checks 4, 5, 7, 14, 15, 18, 19"
log ""

if [[ "$MODE" == "collection" ]]; then

# ── Check 1: frontmatter version <-> manifest version ───────────────────────
log "Check 1: .md frontmatter version <-> *-manifest.json version"
e1=${#ERRORS[@]}
if [[ -d "$COLL/api" ]]; then
    for md in "$COLL"/api/*.md; do
        [[ -f "$md" ]] || continue
        base=$(basename "$md" .md)
        case "$base" in *-setup|*-manifest) continue ;; esac
        manifest="$COLL/api/${base}-manifest.json"
        [[ -f "$manifest" ]] || continue
        md_v=$(grep -m1 '^version:' "$md" | sed 's/version:[[:space:]]*//' | tr -d ' \r')
        if [[ -z "$md_v" ]]; then
            err "  $base.md: no version field in frontmatter"
            continue
        fi
        # Get manifest version (skip collection_version)
        mf_v=$(grep '"version":' "$manifest" | grep -v collection_version | head -1 | sed 's/.*"version":[[:space:]]*"\([^"]*\)".*/\1/')
        if [[ "$md_v" != "$mf_v" ]]; then
            err "  $base: .md frontmatter version=$md_v but manifest.json version=$mf_v"
        fi
    done
fi
log "  errors: $(( ${#ERRORS[@]} - e1 ))"

# ── Check 2: manifest collection_version <-> collection.json version ────────
log "Check 2: *-manifest.json collection_version <-> collection.json version ($COLL_VERSION)"
e2=${#ERRORS[@]}
if [[ -d "$COLL/api" ]]; then
    for mf in "$COLL"/api/*-manifest.json; do
        [[ -f "$mf" ]] || continue
        cv=$(get_json_field "$mf" collection_version)
        if [[ "$cv" != "$COLL_VERSION" ]]; then
            err "  $(basename "$mf"): collection_version=$cv but collection.json version=$COLL_VERSION"
        fi
    done
fi
log "  errors: $(( ${#ERRORS[@]} - e2 ))"

# ── Check 3: CHANGELOG top entry matches collection.json version ────────────
log "Check 3: CHANGELOG top entry matches collection.json version"
e3=${#ERRORS[@]}
if [[ -f "$COLL/CHANGELOG.md" ]]; then
    # First `## [x.y.z]` entry
    top=$(grep -m1 '^##[[:space:]]*\[' "$COLL/CHANGELOG.md" | sed 's/^##[[:space:]]*\[\([^]]*\)\].*/\1/')
    if [[ -z "$top" ]]; then
        warn "  CHANGELOG.md: no [version]-shaped top entry"
    elif [[ "$top" != "$COLL_VERSION" ]]; then
        err "  CHANGELOG.md top entry is [$top] but collection.json version=$COLL_VERSION"
    fi
else
    warn "  CHANGELOG.md not found"
fi
log "  errors: $(( ${#ERRORS[@]} - e3 ))"

else
    log "Checks 1-3: skipped (adapter mode)"
fi

# ── Check 4: *.sh files have LF line endings ────────────────────────────────
log "Check 4: *.sh files have LF line endings (no CRLF)"
e4=${#ERRORS[@]}
while IFS= read -r -d '' f; do
    # Look for CR (0x0D) in the file
    if grep -q $'\r' "$f"; then
        err "  ${f#"$COLL"/}: contains CRLF"
    fi
done < <(find "$COLL" -name '*.sh' -not -path '*/node_modules/*' -not -path '*/.git/*' -not -path '*/dist/*' -print0)
log "  errors: $(( ${#ERRORS[@]} - e4 ))"

# ── Check 5: *.json files parse cleanly (weak — checks balanced braces) ─────
log "Check 5: *.json files have balanced braces"
e5=${#ERRORS[@]}
while IFS= read -r -d '' f; do
    opens=$(grep -o '{' "$f" | wc -l)
    closes=$(grep -o '}' "$f" | wc -l)
    if [[ "$opens" != "$closes" ]]; then
        err "  ${f#"$COLL"/}: unbalanced braces (opens=$opens, closes=$closes)"
    fi
    # Last non-empty char should be } or ]
    lastchar=$(tail -c 100 "$f" | tr -d '[:space:]' | tail -c 1)
    case "$lastchar" in
        '}'|']') ;;
        *) err "  ${f#"$COLL"/}: doesn't end with } or ] (last char: '$lastchar')" ;;
    esac
done < <(find "$COLL" -name '*.json' -not -path '*/node_modules/*' -not -path '*/.git/*' -print0)
log "  errors: $(( ${#ERRORS[@]} - e5 ))"

if [[ "$MODE" == "collection" ]]; then

# ── Check 6: mid-word truncation heuristic for *.md files ───────────────────
log "Check 6: *.md mid-word truncation heuristic"
w6=${#WARNINGS[@]}
while IFS= read -r -d '' f; do
    # Last 40 chars, stripping trailing whitespace
    tail40=$(tail -c 200 "$f" | sed 's/[[:space:]]*$//' | tail -c 40)
    lastchar=$(echo -n "$tail40" | tail -c 1)
    # Suspicious: alphanumeric tail with no terminal punctuation
    if [[ "$tail40" =~ [a-zA-Z]{4,}$ ]] && [[ ! "$lastchar" =~ [.!?:\;\`\"\'\)\]\}\>\-] ]]; then
        rel=${f#"$COLL"/}
        warn "  $rel: ends mid-word — last chars: \"$tail40\""
    fi
done < <(find "$COLL" -name '*.md' -not -path '*/node_modules/*' -not -path '*/.git/*' -print0)
log "  warnings: $(( ${#WARNINGS[@]} - w6 ))"

else
    log "Check 6: skipped (adapter mode)"
fi

# ── Check 7: JS-integrity heuristic for *.js files (added in v1.3.1) ────────
# Catches the "validate.js debris" corruption class: a file ends cleanly at one
# point and then has trailing debris (duplicate function definitions, a second
# module.exports, stray prose fragments) past the apparent end. Surfaces as:
#   - more than one `module.exports = ` line
#   - duplicate top-level `function foo(...)` declarations
#   - content after the last `module.exports` that isn't whitespace or a closing brace
log "Check 7: *.js JS-integrity heuristic"
e7=${#ERRORS[@]}
while IFS= read -r -d '' f; do
    # Count module.exports = lines in THIS file only (pipe avoids grep -c multi-file output)
    me_count=$(grep '^module\.exports\s*=' "$f" 2>/dev/null | wc -l | tr -d ' ')
    me_count=${me_count:-0}
    if [[ "$me_count" -gt 1 ]]; then
        rel=${f#"$COLL"/}
        err "  $rel: $me_count top-level 'module.exports =' lines (suspected debris from a botched write — file may have content past its apparent end)"
        continue
    fi

    # Duplicate top-level function declarations (function foo(...))
    dup_fns=$(grep -E '^function [a-zA-Z_$][a-zA-Z0-9_$]*\s*\(' "$f" 2>/dev/null | sort | uniq -d)
    if [[ -n "$dup_fns" ]]; then
        rel=${f#"$COLL"/}
        first_dup=$(echo "$dup_fns" | head -1)
        err "  $rel: duplicate top-level function declaration ($first_dup) — suspected debris"
        continue
    fi
done < <(find "$COLL" -name '*.js' -not -path '*/node_modules/*' -not -path '*/.git/*' -not -path '*/dist/*' -print0)
log "  errors: $(( ${#ERRORS[@]} - e7 ))"

if [[ "$MODE" == "collection" ]]; then

# ── Check 8: inherit:false spec vs adapter contract version (added in v1.4.0) ─
# Catches forward-compat regressions: spec emits `inherit: false` but the org's
# adapter declares contract_version < 2.0.0 and silently ignores the field.
# Share applies with default semantics rather than override — degraded but not
# failing. Warning-level so forward-compatible specs aren't blocked.
#
# IMPORTANT: reads adapter CONTRACT version, NOT adapter PACKAGE version.
# `contract_version` (filesystem-contract level, e.g. 2.0.0) and
# `adapter_version` (package version, e.g. 2.3.0) are different surfaces;
# they happen to share a major today but are conceptually distinct.
#
# Resolution: ADAPTER_CONTRACT_OVERRIDE env var overrides anything; otherwise
# search common install layouts; skip-with-notice if nothing found.
log "Check 8: inherit:false spec vs adapter contract_version"
w8=${#WARNINGS[@]}
adapter_contract=""

if [[ -n "${ADAPTER_CONTRACT_OVERRIDE:-}" ]]; then
    adapter_contract="$ADAPTER_CONTRACT_OVERRIDE"
fi

if [[ -z "$adapter_contract" ]]; then
    for candidate in \
        "$COLL/../mcp-servers/filesystem/adapter.json" \
        "$COLL/../../mcp-servers/filesystem/adapter.json" \
        "${AGENT_INDEX_INSTALL_DIR:-}/mcp-servers/filesystem/adapter.json"
    do
        if [[ -n "$candidate" ]] && [[ -f "$candidate" ]]; then
            adapter_contract=$(grep -oE '"contract_version":[[:space:]]*"[^"]+"' "$candidate" 2>/dev/null \
                | head -1 \
                | sed 's/.*"contract_version":[[:space:]]*"\([^"]*\)".*/\1/')
            if [[ -n "$adapter_contract" ]]; then break; fi
        fi
    done
fi

if [[ -z "$adapter_contract" ]]; then
    log "  skipped: no adapter contract_version found (preflight may be running outside an install context — set ADAPTER_CONTRACT_OVERRIDE env var to force a value)"
else
    adapter_major=$(echo "$adapter_contract" | cut -d. -f1)
    log "  adapter contract_version: $adapter_contract (major: $adapter_major)"

    if [[ "$adapter_major" -lt 2 ]]; then
        while IFS= read -r -d '' f; do
            line=$(grep -nE '"inherit"[[:space:]]*:[[:space:]]*false|^[[:space:]]*inherit:[[:space:]]*false' "$f" 2>/dev/null | head -1)
            if [[ -n "$line" ]]; then
                lineno=$(echo "$line" | cut -d: -f1)
                rel=${f#"$COLL"/}
                warn "  $rel:$lineno — uses inherit:false but adapter contract is $adapter_contract (requires 2.0.0+; pre-2.0 adapters silently ignore inherit)"
            fi
        done < <(find "$COLL/api" -maxdepth 2 -name '*.md' -print0 2>/dev/null)
    fi
fi
log "  warnings: $(( ${#WARNINGS[@]} - w8 ))"

# ── Check 9: README Version stanza matches collection.json (added in v1.5.0) ─
# A "## Version" stanza in README.md is optional; when present it must equal
# collection.json's version. Caught stale at 3 of 8 collections in the 2026-06
# docs-currency sweep (projects 3.0.4-vs-4.0.0, strategy, capture).
log "Check 9: README Version stanza matches collection.json"
e9=${#ERRORS[@]}
if [[ -f "$COLL/README.md" ]]; then
    readme_ver=$(awk '/^## Version$/{getline; while($0==""){getline}; print; exit}' "$COLL/README.md" 2>/dev/null | tr -d '[:space:]')
    if [[ -n "$readme_ver" ]] && [[ "$readme_ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        if [[ "$readme_ver" != "$COLL_VERSION" ]]; then
            err "  README.md Version stanza is $readme_ver but collection.json is $COLL_VERSION"
        fi
    fi
fi
log "  errors: $(( ${#ERRORS[@]} - e9 ))"

# ── Catalog discovery (preflight task v1.9.0) ────────────────────────────────
# Every marketplace catalog reachable locally, not just the public one. Before 1.9.0 Checks
# 10/12/13 read only agent-index-resource-listings, so a collection listed in a private catalog
# (core 3.31.0+ multi-marketplace; e.g. agent-index-private-marketplace) was never checked —
# cx-studio 4.0.0 shipped with its private listing still advertising 3.0.4 (bug
# privatecatalogunchecked). Sources, deduplicated, in this order:
#   1. $COLL itself, if it holds a marketplace-directory.json (running against a catalog repo)
#   2. RESOURCE_LISTINGS_PATH, else the sibling agent-index-resource-listings clone
#   3. CATALOG_PATHS — colon-separated extra catalog directories
#   4. every sibling of $COLL that holds a marketplace-directory.json
CATALOG_DIRS=()
add_catalog() {
    local d="$1" x
    [[ -n "$d" && -d "$d" ]] || return 0
    d="$(cd "$d" && pwd)"
    for x in "${CATALOG_DIRS[@]+"${CATALOG_DIRS[@]}"}"; do [[ "$x" == "$d" ]] && return 0; done
    CATALOG_DIRS+=("$d")
}
[[ -f "$COLL/marketplace-directory.json" ]] && add_catalog "$COLL"
if [[ -n "${RESOURCE_LISTINGS_PATH:-}" ]]; then add_catalog "$RESOURCE_LISTINGS_PATH"
else add_catalog "$COLL/../agent-index-resource-listings"; fi
if [[ -n "${CATALOG_PATHS:-}" ]]; then
    IFS=':' read -r -a _extra <<< "$CATALOG_PATHS"
    for _d in "${_extra[@]}"; do add_catalog "$_d"; done
fi
for _f in "$COLL"/../*/marketplace-directory.json; do
    [[ -f "$_f" ]] && add_catalog "$(dirname "$_f")"
done
COLL_DIRBASE="$(basename "$COLL")"

# ── Check 10: resource-listing directory_version bumped when content changed (v1.5.1) ─
# Detects the silent-staleness class (bug 20260607-8d20ea22-131906-d1rv): an entry's
# current_version moved but the directory file's top-level directory_version did not, so
# check-updates never sees the release. Requires a sibling
# agent-index-resource-listings git clone; skip-with-notice otherwise.
log "Check 10: resource-listing directory_version bump"
e10=${#ERRORS[@]}
c10=0
for RL in "${CATALOG_DIRS[@]+"${CATALOG_DIRS[@]}"}"; do
  [[ -d "$RL/.git" ]] || continue
  c10=$((c10+1))
  for dir in marketplace-directory.json infrastructure-directory.json filesystem-adapter-directory.json; do
    f="$RL/$dir"; [[ -f "$f" ]] || continue
    # did the file change vs HEAD?
    if ( cd "$RL" && ! git diff --quiet HEAD -- "$dir" 2>/dev/null ); then
      cur=$(grep -oE '"directory_version"[[:space:]]*:[[:space:]]*"[^"]+"' "$f" | head -1 | sed 's/.*"\([0-9.]*\)".*/\1/')
      head=$( cd "$RL" && git show "HEAD:$dir" 2>/dev/null | grep -oE '"directory_version"[[:space:]]*:[[:space:]]*"[^"]+"' | head -1 | sed 's/.*"\([0-9.]*\)".*/\1/')
      if [[ -n "$cur" && "$cur" == "$head" ]]; then
        # content changed but version identical — but ignore if ONLY directory_version/last_updated differ trivially: still error, content beyond last_updated changed
        if ( cd "$RL" && git diff HEAD -- "$dir" | grep -E '^[+-]' | grep -vqE '"(last_updated|directory_version)"' ); then
          err "  $(basename "$RL")/$dir: content changed but directory_version is still $cur — staleness checks will not see this release (bug 20260607-8d20ea22-131906-d1rv). Bump directory_version."
        fi
      fi
    fi
  done
done
if [[ "$c10" -eq 0 ]]; then
  log "  skipped: no catalog git clone found (set RESOURCE_LISTINGS_PATH / CATALOG_PATHS, or place catalog clones as siblings)"
fi
log "  errors: $(( ${#ERRORS[@]} - e10 ))"

# ── Check 11: file-integrity sentinel (AIFS:FILE-END) (added in v1.6.0) ──────
# marketplace-eligibility.md § "File-integrity sentinel (`AIFS:FILE-END`)": a stamped file's last non-whitespace
# content must be its per-format sentinel encoding. Missing sentinel on a stampable
# file = ERROR when collection.json declares "file_integrity": "sentinel-v1",
# WARNING otherwise (adoption nudge). Deterministic replacement for Check 6's
# heuristic on stamped files. JSONL/append-mode and binary files excluded.
log "Check 11: file-integrity sentinel (AIFS:FILE-END)"
e11=${#ERRORS[@]}; w11=${#WARNINGS[@]}
FI_MODE=$(grep -oE '"file_integrity"[[:space:]]*:[[:space:]]*"sentinel-v1"' "$COLL/collection.json" 2>/dev/null || true)
# file_integrity_skip (added in v1.13.0; core-2612 03c C.10.3): an optional collection.json
# array of paths, relative to the collection root, of .json files that a non-agent-index tool
# reads and that reject an extra key (e.g. Claude Code's .claude/settings.json). Listed files
# are not checked for the sentinel. An entry that isn't an existing .json file is a WARNING
# and isn't applied. Parsed without jq: collection.json flattened to one line, the array's
# text cut out, its string items taken one per line. FI_SKIP holds the applied entries,
# newline-delimited, for a literal match below (bash 3.2: no associative arrays).
FI_SKIP=""; FI_SKIP_SHOWN=""; FI_SKIP_PRESENT=0
fi_skip_raw=$(tr '\n\r' '  ' < "$COLL/collection.json" 2>/dev/null \
    | grep -oE '"file_integrity_skip"[[:space:]]*:[[:space:]]*\[[^]]*\]' || true)
if [[ -n "$fi_skip_raw" ]]; then
    FI_SKIP_PRESENT=1
    while IFS= read -r entry; do
        [[ -n "$entry" ]] || continue
        norm=${entry#./}
        if [[ "$norm" != *.json ]]; then
            warn "  file_integrity_skip entry '$entry' is not a .json file — not applied (only .json files a non-agent-index tool reads may be listed)"
        elif [[ ! -f "$COLL/$norm" ]]; then
            warn "  file_integrity_skip entry '$entry' does not exist in the collection — not applied"
        else
            FI_SKIP="$FI_SKIP$norm"$'\n'
            FI_SKIP_SHOWN="${FI_SKIP_SHOWN:+$FI_SKIP_SHOWN, }$norm"
        fi
    done < <(echo "$fi_skip_raw" | sed 's/^[^[]*\[//' | grep -oE '"[^"]*"' | sed 's/^"//; s/"$//')
fi
fi_skipped(){ case $'\n'"$FI_SKIP" in *$'\n'"$1"$'\n'*) return 0 ;; esac; return 1; }
UNSTAMPED_COUNT=0
sentinel_fail() {
    local rel="$1"
    if [[ -n "$FI_MODE" ]]; then
        err "  $rel: missing AIFS:FILE-END sentinel (collection declares sentinel-v1) — file may be tail-truncated"
    else
        UNSTAMPED_COUNT=$(( UNSTAMPED_COUNT + 1 ))
    fi
}
while IFS= read -r -d '' f; do
    rel=${f#"$COLL"/}
    [[ -n "$FI_SKIP" ]] && fi_skipped "$rel" && continue
    tailtxt=$(tail -c 300 "$f" | sed 's/[[:space:]]*$//')
    case "$f" in
        *.md)
            [[ "$tailtxt" == *'<!-- AIFS:FILE-END -->' ]] || sentinel_fail "$rel" ;;
        *.json)
            grep -q '"_file_end"[[:space:]]*:[[:space:]]*"AIFS:FILE-END"' "$f" || sentinel_fail "$rel" ;;
        *.sh|*.py)
            [[ "$tailtxt" == *'# AIFS:FILE-END' ]] || sentinel_fail "$rel" ;;
        *.js)
            [[ "$tailtxt" == *'// AIFS:FILE-END' ]] || sentinel_fail "$rel" ;;
    esac
done < <(find "$COLL" \( -name '*.md' -o -name '*.json' -o -name '*.sh' -o -name '*.py' -o -name '*.js' \) \
    -not -path '*/node_modules/*' -not -path '*/.git/*' -not -path '*/dist/*' -not -name '*.jsonl' -print0)
if [[ -z "$FI_MODE" ]] && (( UNSTAMPED_COUNT > 0 )); then
    warn "  $UNSTAMPED_COUNT file(s) without AIFS:FILE-END sentinel — collection has not adopted sentinel-v1 (declare \"file_integrity\": \"sentinel-v1\" in collection.json and stamp files; see marketplace-eligibility.md § File-integrity sentinel, developer collection)"
fi
(( FI_SKIP_PRESENT )) && log "  skipped by file_integrity_skip: ${FI_SKIP_SHOWN:-(none)}"
log "  errors: $(( ${#ERRORS[@]} - e11 )), warnings: $(( ${#WARNINGS[@]} - w11 ))"

# ── Check 12: catalog current_version has a matching released git tag ──────────
# Recurrence guard for bug catalogphantomversion: a resource-listings directory
# advertised a collection current_version (client-intelligence 2.2.0) that was
# never released — no matching git tag existed (only v2.3.0) — so a tag-pinned
# clone of the cataloged version failed. Verifies each catalog current_version
# corresponds to a real released tag v{current_version} on the local sibling clone.
#
# Discrimination (keeps false positives low while catching the phantom):
#   - clone absent locally                          → WARNING (can't verify offline)
#   - clone present but has NO tags                  → WARNING (tags not fetched)
#   - no v{version} tag, but version == the clone's OWN collection.json/adapter.json
#     version                                        → OK (in-flight release; push
#                                                        creates the tag — not a phantom)
#   - --channel <name> and version == the clone's origin/channel/<name> collection.json/adapter.json
#     version                                        → OK (staged candidate; partial re-stage)
#   - no v{version} tag AND version != clone's version → ERROR (true phantom)
#
# Only runs when a resource-listings directory is reachable; inert otherwise.
# Reads LOCAL clone tags only — no network fetch.
log "Check 12: catalog current_version has a matching released git tag (phantom-version guard)"
e12=${#ERRORS[@]}; w12=${#WARNINGS[@]}
if [[ ${#CATALOG_DIRS[@]} -eq 0 ]]; then
    log "  skipped: no catalog directory files found (set RESOURCE_LISTINGS_PATH / CATALOG_PATHS, or place catalog clones as siblings)"
fi
for RLDIR in "${CATALOG_DIRS[@]+"${CATALOG_DIRS[@]}"}"; do
    CLONE_BASE="$(cd "$RLDIR/.." && pwd)"
    for dj in marketplace-directory.json filesystem-adapter-directory.json infrastructure-directory.json; do
        df="$RLDIR/$dj"
        [[ -f "$df" ]] || continue
        while IFS=$'\t' read -r ver clone; do
            [[ -n "$ver" ]] && [[ -n "$clone" ]] || continue
            cdir="$CLONE_BASE/$clone"
            if [[ ! -d "$cdir/.git" ]]; then
                warn "  $dj: $clone advertises current_version $ver — no local clone at $cdir; cannot verify released tag offline"
                continue
            fi
            if [[ -z "$(git -C "$cdir" tag 2>/dev/null | grep -m1 .)" ]]; then
                warn "  $dj: $clone advertises current_version $ver — local clone has no git tags; cannot verify released tag offline"
                continue
            fi
            if [[ -z "$(git -C "$cdir" tag -l "v$ver" 2>/dev/null)" ]]; then
                # In-flight-release exemption: prep stamps the catalog to the new
                # version, but the tag is created by push — so during prep there is
                # legitimately no tag yet. If the cataloged version equals the clone's
                # OWN collection.json/adapter.json version, push will tag it; not a
                # phantom. Only flag when it matches neither a tag nor the clone version.
                own=""
                for vf in collection.json adapter.json; do
                    if [[ -f "$cdir/$vf" ]]; then
                        own=$(grep -m1 '"version"' "$cdir/$vf" | sed -E 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/')
                        [[ -n "$own" ]] && break
                    fi
                done
                # Stage mode (--channel): a sibling that is not part of this (partial) stage run may be
                # back on main while the channel holds its candidate. Read its version from the local
                # origin/channel/<name> ref, read-only (bug 20261008-8d20ea22-195439-2ca6).
                chv=""
                if [[ -n "$CHANNEL" ]] && git -C "$cdir" rev-parse -q --verify "refs/remotes/origin/channel/$CHANNEL" >/dev/null 2>&1; then
                    for vf in collection.json adapter.json; do
                        chv=$(git -C "$cdir" show "refs/remotes/origin/channel/$CHANNEL:$vf" 2>/dev/null | grep -m1 '"version"' | sed -E 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/')
                        [[ -n "$chv" ]] && break
                    done
                fi
                if [[ -n "$own" && "$own" == "$ver" ]]; then
                    log "  $dj: $clone current_version $ver has no tag yet but matches the clone's working version — in-flight release (tag lands on push), OK"
                elif [[ -n "$chv" && "$chv" == "$ver" ]]; then
                    log "  $dj: $clone current_version $ver has no tag yet but matches origin/channel/$CHANNEL — staged candidate, OK"
                else
                    have=$(git -C "$cdir" tag 2>/dev/null | tr '\n' ' ')
                    err "  $dj: $clone advertises current_version $ver but no released git tag v$ver exists and it does not match the clone's working version ($own) (phantom version — cataloged release was never tagged; bug catalogphantomversion). Tags present: $have"
                fi
            fi
        done < <(awk '
            /"current_version"[[:space:]]*:/ {
                v=$0
                sub(/.*"current_version"[[:space:]]*:[[:space:]]*"/, "", v)
                sub(/".*/, "", v)
                cv=v
                next
            }
            /"repo_url"[[:space:]]*:/ {
                if (cv=="") next
                u=$0
                sub(/.*"repo_url"[[:space:]]*:[[:space:]]*"/, "", u)
                sub(/".*/, "", u)
                sub(/\/+$/, "", u)
                n=split(u, parts, "/")
                print cv "\t" parts[n]
                cv=""
            }
        ' "$df")
    done
done
log "  errors: $(( ${#ERRORS[@]} - e12 )), warnings: $(( ${#WARNINGS[@]} - w12 ))"


# ── Check 13: this collection's catalog current_version matches collection.json (v1.7.0) ─
# Cross-listing consistency (collreadgrant/ release hardening): the resource-listings
# current_version for THIS collection must equal its source collection.json version, else
# the catalog advertises a version the source has not shipped (listings not restamped).
log "Check 13: catalog current_version matches collection.json version ($COLL_VERSION)"
e13=${#ERRORS[@]}; w13=${#WARNINGS[@]}
# preflight 1.9.0: search EVERY reachable catalog (not only the public one), and match an entry
# by its "name" (the collection name) as well as by repo basename. Before 1.9.0 the match was
# repo-basename == collection name only, which holds for agent-index-core/-marketplace but never
# for a marketplace collection (name "projects", repo agent-index-marketplace-projects) — so this
# check silently skipped every marketplace collection it was written for (privatecatalogunchecked).
if [[ ${#CATALOG_DIRS[@]} -eq 0 ]]; then
    log "  skipped: no catalog directory reachable (set RESOURCE_LISTINGS_PATH / CATALOG_PATHS)"
else
    hits13=0
    for RLDIR13 in "${CATALOG_DIRS[@]}"; do
        for dj in marketplace-directory.json filesystem-adapter-directory.json infrastructure-directory.json; do
            [[ -f "$RLDIR13/$dj" ]] || continue
            while IFS= read -r cat_ver; do
                [[ -n "$cat_ver" ]] || continue
                hits13=$((hits13+1))
                where="$(basename "$RLDIR13")/$dj"
                if [[ "$cat_ver" != "$COLL_VERSION" ]]; then
                    err "  $where: current_version ($cat_ver) for $COLL_NAME != collection.json version ($COLL_VERSION) -- catalog not updated to match source"
                else
                    log "  OK: $where current_version $cat_ver == collection.json $COLL_VERSION"
                fi
            done < <(awk -v want="$COLL_NAME" -v wantdir="$COLL_DIRBASE" '
                /"name"[[:space:]]*:/ { n=$0; sub(/.*"name"[[:space:]]*:[[:space:]]*"/,"",n); sub(/".*/,"",n); nm=n; next }
                /"current_version"[[:space:]]*:/ { v=$0; sub(/.*"current_version"[[:space:]]*:[[:space:]]*"/,"",v); sub(/".*/,"",v); cv=v; next }
                /"repo_url"[[:space:]]*:/ {
                    if (cv=="") { nm=""; next }
                    u=$0; sub(/.*"repo_url"[[:space:]]*:[[:space:]]*"/,"",u); sub(/".*/,"",u); sub(/\/+$/,"",u)
                    k=split(u,p,"/"); b=p[k]; sub(/\.git$/,"",b)
                    if (nm==want || b==want || b==wantdir) print cv
                    cv=""; nm=""
                }
            ' "$RLDIR13/$dj")
        done
    done
    if [[ "$hits13" -eq 0 ]]; then
        searched=""; for d in "${CATALOG_DIRS[@]}"; do searched="$searched $(basename "$d")"; done
        log "  skipped: $COLL_NAME not listed in any reachable catalog (searched:$searched) -- org-internal collection?"
    fi
fi
log "  errors: $(( ${#ERRORS[@]} - e13 )), warnings: $(( ${#WARNINGS[@]} - w13 ))"

else
    log "Checks 8-13: skipped (adapter mode)"
fi

# ── Check 14: adapter build integrity (v1.7.0) ──────────────────────────────
# When the repo is an adapter (adapter.json present): the stamped exec_bundle_checksum
# must equal sha256 over the built bundle, and the bundle must pass node --check.
log "Check 14: adapter build integrity (checksum + node --check)"
e14=${#ERRORS[@]}; w14=${#WARNINGS[@]}
if [[ -f "$COLL/adapter.json" ]]; then
    bundle="$COLL/dist/aifs-exec.bundle.js"
    if [[ ! -f "$bundle" ]]; then
        err "  adapter.json present but dist/aifs-exec.bundle.js is missing (run the native build)"
    else
        stamped=$(grep -m1 '"exec_bundle_checksum"' "$COLL/adapter.json" | sed -E 's/.*"exec_bundle_checksum"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/')
        stamped="${stamped#sha256:}"   # adapters stamp "sha256:<hex>" (build.js); compare the bare hex
        actual=$(sha256sum "$bundle" 2>/dev/null | awk '{print $1}')
        if [[ -n "$stamped" && -n "$actual" && "$stamped" != "$actual" ]]; then
            err "  exec_bundle_checksum ($stamped) != sha256 of built bundle ($actual) -- rebuild + restamp adapter.json"
        fi
        if command -v node >/dev/null 2>&1; then
            node --check "$bundle" 2>/dev/null || err "  node --check failed on dist/aifs-exec.bundle.js (bundle is not parseable)"
        else
            warn "  node not available; skipped node --check on the bundle"
        fi
        [[ ${#ERRORS[@]} -eq $e14 ]] && log "  OK: bundle checksum + parse verified"
    fi
else
    log "  skipped: not an adapter repo"
fi
log "  errors: $(( ${#ERRORS[@]} - e14 )), warnings: $(( ${#WARNINGS[@]} - w14 ))"

# ── Check 15: text files end with a trailing newline (v1.7.0) ───────────────
# Torn-write / truncation guard. A file that lost its tail (Cowork mount torn-write,
# mounttornwrite) typically ends mid-line with no trailing newline -- exactly how
# create-org.md was truncated during the C.1.5.0 build. Cheap net that would have caught it.
log "Check 15: text files end with a trailing newline (truncation guard)"
e15=${#ERRORS[@]}; w15=${#WARNINGS[@]}
nl_bad=0
while IFS= read -r f; do
    [[ -s "$f" ]] || continue
    if [[ -n "$(tail -c1 "$f")" ]]; then
        warn "  $f does not end with a newline (possible truncation / torn-write)"
        nl_bad=$((nl_bad+1))
    fi
    # mid-word truncation heuristic (NOT defeated by a trailing newline): last non-blank
    # line ends in an alphanumeric char with no terminal punctuation/sentinel. This is the
    # signature that a trailing-newline-only check masks (C.1.5.0: apply-updates/publish-updates).
    lastline=$(grep -v '^[[:space:]]*$' "$f" | tail -n1)
    # A file that ends with a newline and closes on a block terminator (fi, done, esac, end, })
    # is complete, not truncated (bug 20260902-68dff8bf-145243-6f32).
    if [[ -z "$(tail -c1 "$f")" ]]; then
        lasttok="${lastline%"${lastline##*[![:space:]]}"}"; lasttok="${lasttok##*[[:space:];]}"
        case "$lasttok" in fi|done|esac|end|'}') continue ;; esac
    fi
    if [[ "$lastline" =~ [A-Za-z0-9]$ ]] && ! grep -q 'AIFS:FILE-END' "$f"; then
        warn "  $f last line ends mid-word with no terminator/sentinel (likely truncated): ...${lastline: -48}"
        nl_bad=$((nl_bad+1))
    fi
done < <(find "$COLL" -type f \( -name '*.md' -o -name '*.sh' -o -name '*.js' -o -name '*.json' \) -not -path '*/node_modules/*' -not -path '*/.git/*')
[[ $nl_bad -eq 0 ]] && log "  OK: all scanned text files end with a newline"
log "  errors: $(( ${#ERRORS[@]} - e15 )), warnings: $(( ${#WARNINGS[@]} - w15 ))"

if [[ "$MODE" == "collection" ]]; then

# ── Check 16: spec-doc currency headers (added in preflight task v1.8.0) ────
# marketplace-eligibility.md § "Spec Document Currency": root-level spec/guide docs declare
# Last Updated (+ optional Version); the header is the declared basis of currency,
# not mtime and not git. Two-tier by design: docs that declare a header must keep
# it accurate (WARNING when the CHANGELOG moved past it, ERROR on a forward
# reference); docs that declare nothing get one summary adoption WARNING. Per-file
# errors here would fail every collection in the org on first run.
ver_gt() { # ver_gt A B -> true when semver A is greater than B
    local IFS=.
    local -a a=($1) b=($2)
    local i x y
    for i in 0 1 2; do
        x=${a[i]:-0}; y=${b[i]:-0}
        (( x > y )) && return 0
        (( x < y )) && return 1
    done
    return 1
}
log "Check 16: spec-doc currency headers"
e16=${#ERRORS[@]}; w16=${#WARNINGS[@]}
CHLOG="$COLL/CHANGELOG.md"
undeclared=()
for f in "$COLL"/*.md; do
    [[ -e "$f" ]] || continue
    base=$(basename "$f")
    case "$base" in
        CHANGELOG.md) continue ;;
        marketplace-eligibility.md|runtime-reference.md|admin-distribution.md|ROADMAP.md|README.md|*-spec.md|*-guide.md) ;;
        *) continue ;;
    esac
    hdr=$(head -15 "$f")
    lu=$(printf '%s\n' "$hdr" | grep -m1 -iE '^\*{0,2}last updated:?\*{0,2}:?[[:space:]]*:?[[:space:]]*[0-9]{4}-' \
         | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}' | head -1)
    ver=$(printf '%s\n' "$hdr" | grep -m1 -iE '^\*{0,2}(current version|version):?\*{0,2}:?[[:space:]]*:?[[:space:]]*v?[0-9]+\.' \
          | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
    if [[ -z "$lu" && -z "$ver" ]]; then
        undeclared+=("$base")
        continue
    fi
    # Last Updated vs newest CHANGELOG entry naming this file.
    if [[ -n "$lu" && -f "$CHLOG" ]]; then
        cl_date=$(awk -v want="$base" '
            /^## \[/ { if (match($0, /[0-9]{4}-[0-9]{2}-[0-9]{2}/)) d = substr($0, RSTART, RLENGTH) }
            index($0, want) > 0 && d != "" { print d; exit }' "$CHLOG")
        if [[ -n "$cl_date" && "$cl_date" > "$lu" ]]; then
            warn "  $base: Last Updated $lu but CHANGELOG changed it in a release dated $cl_date — header not bumped with the content"
        fi
    fi
    # Declared Version vs the strict `file` (vX.Y.Z) form in the CHANGELOG.
    if [[ -n "$ver" && -f "$CHLOG" ]]; then
        cl_ver=$(grep -oE '`'"$base"'` \(v[0-9]+\.[0-9]+\.[0-9]+\)' "$CHLOG" \
                 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
        if [[ -n "$cl_ver" && "$cl_ver" != "$ver" ]]; then
            if ver_gt "$cl_ver" "$ver"; then
                warn "  $base: header declares v$ver but CHANGELOG records v$cl_ver — document is behind its own release entry"
            else
                err "  $base: header declares v$ver, ahead of the newest CHANGELOG record v$cl_ver — forward reference (document bumped, release not)"
            fi
        fi
    fi
done
if (( ${#undeclared[@]} > 0 )); then
    warn "  ${#undeclared[@]} root-level spec/guide doc(s) declare no currency header: ${undeclared[*]} (see marketplace-eligibility.md § Spec Document Currency, developer collection)"
fi
log "  errors: $(( ${#ERRORS[@]} - e16 )), warnings: $(( ${#WARNINGS[@]} - w16 ))"


# ── Check 17: permission changes only through the core procedure (preflight task v1.10.0) ─
# core runtime-reference.md § "Permission changes: list, confirm, apply, verify" (core 3.32.0): the three
# permission-modifying ops are called ONLY from agent-index-core/internal/permission-changes.md.
# ERROR on an invocation form anywhere else in capability files; WARNING on leftover references
# to the retired permission-change-helper flow; WARNING on a collaborative-acls.json still using
# the legacy grants[] key. Prose that merely names an op ("never call `aifs_share`") is not an
# invocation and does not match.
log "Check 17: permission changes only through the core permission-changes procedure"
e17=${#ERRORS[@]}; w17=${#WARNINGS[@]}
for d in api setup internal upgrade templates; do
    [[ -d "$COLL/$d" ]] || continue
    while IFS= read -r -d '' f; do
        rel="${f#$COLL/}"
        # The procedure itself, and core's 3-to-4 upgrade guide (it describes the helper's removal), are exempt.
        if [[ "$COLL_NAME" == "agent-index-core" ]]; then
            case "$rel" in
                internal/permission-changes.md|upgrade/3-to-4.md) continue ;;
            esac
        fi
        # This check's own definition quotes the patterns it looks for.
        [[ "$COLL_NAME" == "developer" && "$rel" == "api/preflight.md" ]] && continue
        # Invocation forms: a call `op(` that is NOT a backticked prose mention (`op()`), or the executor
        # with the op as its (optionally quoted) first argument.
        hits=$(sed -E 's/`aifs_(share|unshare|transfer_ownership)[[:space:]]*\([^`]*\)`//g' "$f" 2>/dev/null \
               | grep -nE 'aifs_(share|unshare|transfer_ownership)[[:space:]]*\(|aifs-exec\.sh["'"'"']?[[:space:]]+["'"'"']?aifs_(share|unshare|transfer_ownership)\b' \
               | cut -d: -f1 | tr '\n' ',' | sed 's/,$//')
        if [[ -n "$hits" ]]; then
            err "  $rel (line(s) $hits): calls a permission-modifying op directly — pass the change to /agent-index-core/internal/permission-changes.md instead"
        fi
        legacy=$(grep -nE 'permission-change-helper|build-permission-spec|agent-index://' "$f" 2>/dev/null | cut -d: -f1 | tr '\n' ',' | sed 's/,$//')
        if [[ -n "$legacy" ]]; then
            warn "  $rel (line(s) $legacy): references the retired permission-change-helper flow (helper / build-permission-spec / agent-index://) — move to the core permission-changes procedure"
        fi
    done < <(find "$COLL/$d" -type f -name '*.md' -print0 2>/dev/null)
done
if [[ -f "$COLL/collaborative-acls.json" ]] && grep -qE '"grants"[[:space:]]*:' "$COLL/collaborative-acls.json" && ! grep -qE '"acls"[[:space:]]*:' "$COLL/collaborative-acls.json"; then
    warn "  collaborative-acls.json: uses the legacy \"grants\" key — rename to \"acls\" (and \"purpose\" → \"rationale\"); install-collection < 2.4.0 ignores grants[]"
fi
log "  errors: $(( ${#ERRORS[@]} - e17 )), warnings: $(( ${#WARNINGS[@]} - w17 ))"

else
    log "Checks 16-17: skipped (adapter mode)"
fi

# ── Check 18: tool and argument coverage (adapter repos; DC-001) ────────────
# Every tool routeToolCall accepts (src/exec.mjs) and every argument it reads must be
# documented in the wrapper --help and the executor's JSON --help (ERROR: the surfaces
# an agent reads at runtime) and have a "### aifs_X" section in the sibling
# agent-index-filesystem/SPEC.md (WARNING: separate repo, own release). Implemented in
# lib/check-tool-coverage.mjs, which reads the code, runs both --help commands and
# prints ERROR/WARN lines. Would have caught bugs f848 (help listed 9 of 16 tools),
# e428 (content_file/content_stdin undocumented) and f989 (name_contains).
log "Check 18: tool and argument coverage (adapter repos)"
e18=${#ERRORS[@]}; w18=${#WARNINGS[@]}
if [[ "$MODE" != "adapter" ]]; then
    log "  skipped: not an adapter repo"
elif ! command -v node >/dev/null 2>&1; then
    warn "  node not available; skipped tool/argument coverage (Check 18)"
else
    CHECK18="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-tool-coverage.mjs"
    if [[ ! -f "$CHECK18" ]]; then
        warn "  lib/check-tool-coverage.mjs not found next to preflight-cli.sh; skipped Check 18"
    else
        # Capture output AND exit code: a helper that crashes prints a stack trace and no
        # ERROR lines, which must fail the check rather than read as "OK" (developer#10 review).
        out18=$(node "$CHECK18" "$COLL" 2>&1); rc18=$?
        while IFS= read -r line; do
            case "$line" in
                "ERROR "*) err "  ${line#ERROR }" ;;
                "WARN "*)  warn "  ${line#WARN }" ;;
                "INFO "*)  log "  ${line#INFO }" ;;
            esac
        done <<< "$out18"
        if [[ $rc18 -ne 0 ]]; then
            err "  Check 18 helper failed (exit $rc18), so coverage was not checked: $(printf '%s\n' "$out18" | grep -m1 -E 'Error|error:' || printf '%s\n' "$out18" | grep -m1 -E '[A-Za-z]')"
        fi
        [[ ${#ERRORS[@]} -eq $e18 ]] && log "  OK: every routed tool and argument is documented in both --help surfaces"
    fi
fi
log "  errors: $(( ${#ERRORS[@]} - e18 )), warnings: $(( ${#WARNINGS[@]} - w18 ))"

# ── Checks 19–21: citations, duplicate headings, api[] entries (DC-001 PR 2) ─
# Implemented in lib/check-docs.mjs (prints ERROR/WARN/INFO lines).
#   19 (all repos)  every {doc}.md § "Heading" resolves to a real heading (this repo, then
#                   sibling agent-index-* clones; CLAUDE.md -> .claude/CLAUDE.md.template);
#                   line-number citations ({doc}.md line N / {doc}.md:N) are errors;
#                   CHANGELOG.md is skipped (historical record). Missing heading or line
#                   citation: ERROR. Cited document not found: WARNING.
#   20 (core)       no heading in both .claude/CLAUDE.md.template and runtime-reference.md /
#                   admin-distribution.md, so each rule has one home. ERROR.
#   21 (collections) plain-string api[] entries can't carry triggers: WARNING. A trigger
#                   whose capability isn't its entry's name: ERROR.
CHECK_DOCS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-docs.mjs"
run_docs_check() { # run_docs_check NUM TITLE APPLIES(yes|no) SKIPMSG
    local num="$1" title="$2" applies="$3" skipmsg="$4"
    log "Check $num: $title"
    local e0=${#ERRORS[@]} w0=${#WARNINGS[@]}
    if [[ "$applies" != "yes" ]]; then
        log "  skipped: $skipmsg"
    elif ! command -v node >/dev/null 2>&1; then
        warn "  node not available; skipped Check $num ($title)"
    elif [[ ! -f "$CHECK_DOCS" ]]; then
        warn "  lib/check-docs.mjs not found next to preflight-cli.sh; skipped Check $num"
    else
        # Same rule as Check 18: a helper that crashes is an ERROR, not a pass.
        local out rc
        out=$(node "$CHECK_DOCS" "$num" "$COLL" 2>&1); rc=$?
        while IFS= read -r line; do
            case "$line" in
                "ERROR "*) err "  ${line#ERROR }" ;;
                "WARN "*)  warn "  ${line#WARN }" ;;
                "INFO "*)  log "  ${line#INFO }" ;;
            esac
        done <<< "$out"
        if [[ $rc -ne 0 ]]; then
            err "  Check $num helper failed (exit $rc), so it was not checked: $(printf '%s\n' "$out" | grep -m1 -E 'Error|error:' || printf '%s\n' "$out" | grep -m1 -E '[A-Za-z]')"
        fi
    fi
    log "  errors: $(( ${#ERRORS[@]} - e0 )), warnings: $(( ${#WARNINGS[@]} - w0 ))"
}
run_docs_check 19 'citations resolve; no line-number citations' yes ''
IS_CORE=no; [[ "$MODE" == "collection" && -f "$COLL/.claude/CLAUDE.md.template" ]] && IS_CORE=yes
run_docs_check 20 'no heading in both CLAUDE.md.template and the reference documents (core)' "$IS_CORE" 'not core'
IS_COLL=no; [[ "$MODE" == "collection" ]] && IS_COLL=yes
run_docs_check 21 'api[] entries: object form; triggers route to their own entry' "$IS_COLL" 'adapter mode'

# ── Check 22: per-backend addressing wording left in task files (CI-025, core 4.2.0) ─
# Since core 4.2.0 + adapter gdrive 2.12.0 / onedrive 2.8.0 the executor resolves
# org locations, so task files name them by plain path. Flags the old per-backend
# addressing instructions. WARNING only: third-party collections may still target
# pre-4.2 orgs. id:{member_folder_id} and catalog-supplied id:{item_drive_id}:{item_id}
# (member-owned content) are allowed. A file can opt out for one release with the
# marker comment "<!-- ci025-addressing-exception -->" (the update-path tasks).
# v1.20.0 (core 4.3.0, Q9): a line carrying <!-- check22-allow:pointer-fallback|owned-content -->
# is not flagged; a file may declare qualified owned-content placeholders with
# <!-- check22-owned-ids: NAME ... --> (never folder_id or an org-location name).
e22=${#ERRORS[@]}; w22=${#WARNINGS[@]}
log "Check 22: per-backend addressing wording (plain paths since core 4.2.0)"
ADDR_RE='id:\{[^}]*(folder_id|folderId|shared_root|org_config_id|members_registry|resource_ids)[^}]*\}|id:\{drive_id\}:\{[^}]*\}|On (Google Drive|gdrive)[^.]{0,80}by id|On OneDrive[^.]{0,80}by path|path-first|id-first|finding 63|memberpathreads'
# A marker counts only as a real comment: "<!--" not preceded by a backtick (quoted in inline code = documentation).
ALLOW_RE='(^|[^`])<!--[[:space:]]*check22-allow:(pointer-fallback|owned-content)[[:space:]]*-->'
MARK_RE='(^|[^`])<!--[[:space:]]*check22-allow:'
OWNED_DECL_RE='^[[:space:]]*<!--[[:space:]]*check22-owned-ids:'
OWNED_BAD_RE='^(folder_id|folderId)$|org_config_id|shared_root|members_registry|resource_ids|drive_id'
OWNED_OK_PREFIX_RE='^(client_|project_|idea_|draft_|location\.|old_|previous_|member_)'
a22=0; o22=0
for d in api internal setup templates; do
    [[ -d "$COLL/$d" ]] || continue
    while IFS= read -r -d '' f; do
        rel="${f#$COLL/}"
        # The exception counts only as an HTML comment at the start of a line, not prose that names it.
        grep -qE '^[[:space:]]*<!-- ci025-addressing-exception' "$f" 2>/dev/null && continue
        owned_sed=""
        for name in $(grep -E "$OWNED_DECL_RE" "$f" | sed -E 's/.*check22-owned-ids:(.*)-->.*/\1/' | tr ',' ' '); do
            if [[ ! "$name" =~ ^[A-Za-z0-9_.]+$ ]] || [[ "$name" =~ $OWNED_BAD_RE ]] \
               || { [[ "$name" =~ (folder_id|folderId) ]] && [[ ! "$name" =~ $OWNED_OK_PREFIX_RE ]]; }; then
                warn "  $rel: check22-owned-ids names '$name', which can't be declared (only a qualified placeholder for member-owned content)"; continue
            fi
            owned_sed+="s/id:\\{${name//./\\.}\\}//g;"
        done
        # A member's own folder (id:{member_folder_id}) is owned content, addressed by id on purpose.
        c22_body() { sed -E 's/id:\{member_folder_id\}//g' "$f" 2>/dev/null | sed -E "${owned_sed:-s/^//}"; }
        hits=$(c22_body | grep -nE "$ADDR_RE" | grep -vE "$ALLOW_RE" | cut -d: -f1 | paste -sd, -)
        marked=$(c22_body | grep -E "$ADDR_RE" | grep -cE "$ALLOW_RE")
        declared=$(( $(sed -E 's/id:\{member_folder_id\}//g' "$f" | grep -cE "$ADDR_RE") - $(c22_body | grep -cE "$ADDR_RE") ))
        stray=$(c22_body | grep -nE "$MARK_RE" | grep -vE "$ADDR_RE" | cut -d: -f1 | paste -sd, -)
        badreason=$(grep -nE "$MARK_RE" "$f" | grep -vE "$ALLOW_RE" | cut -d: -f1 | paste -sd, -)
        a22=$((a22+marked)); o22=$((o22+declared))
        [[ -n "$hits" ]] && warn "  $rel (line(s) $hits): per-backend addressing wording — since core 4.2.0 name org locations by plain path (marketplace-eligibility.md § Addressing Org Locations, developer collection)"
        [[ -n "$stray" ]] && warn "  $rel (line(s) $stray): check22-allow marker on a line Check 22 doesn't flag — remove it"
        [[ -n "$badreason" ]] && warn "  $rel (line(s) $badreason): check22-allow marker without a valid reason (pointer-fallback | owned-content)"
    done < <(find "$COLL/$d" -type f -name '*.md' -print0 2>/dev/null)
done
log "  allowed: $a22 line(s) by check22-allow marker, $o22 line(s) by check22-owned-ids declaration (each must be on the per-file review list)"
log "  errors: $(( ${#ERRORS[@]} - e22 )), warnings: $(( ${#WARNINGS[@]} - w22 ))"

# ── Report ──────────────────────────────────────────────────────────────────
log ""
log "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
if [[ "${#ERRORS[@]}" -eq 0 ]] && [[ "${#WARNINGS[@]}" -eq 0 ]]; then
    log "✓ preflight passed ($COLL_NAME v$COLL_VERSION)"
    exit 0
fi
err_n=${#ERRORS[@]}
warn_n=${#WARNINGS[@]}
if (( err_n > 0 )); then
    log "✗ $err_n error(s):"
    for e in "${ERRORS[@]}"; do log "$e"; done
fi
if (( warn_n > 0 )); then
    log "⚠ $warn_n warning(s):"
    for w in "${WARNINGS[@]}"; do log "$w"; done
fi
(( err_n > 0 )) && exit 1
exit 0
