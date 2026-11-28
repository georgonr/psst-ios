#!/usr/bin/env bash
# PSST (D111) gate: no link psst CREATES or SHOWS may point to matrix.to.
#
# Fails (exit 1) when "matrix.to" — or a call of the Matrix Rust SDK's matrix.to permalink builders
# (matrixToUserPermalink / matrixToRoomAliasPermalink / .matrixToPermalink() / .matrixToEventPermalink()) —
# appears in the sources (or, with --built, in the text files of a built .app / .xcarchive) on a line that is not
# covered by scripts/psst-matrix-to-allowlist.txt.
#
# Usage
#   scripts/psst-check-no-matrix-to.sh                 # scan the repository (tracked + untracked, not ignored)
#   scripts/psst-check-no-matrix-to.sh --built <path>  # also scan .strings / plists / json / html … of a build product
#                                                      # (compiled binaries are not scanned: the Rust SDK and the rich
#                                                      # text editor contain matrix.to for parsing old links)
#
# Allowlist format (one entry per line, `#` comments allowed):
#   <path glob> | <fixed substring of the line, or *> | <one-line reason>
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ALLOWLIST="$ROOT/scripts/psst-matrix-to-allowlist.txt"
PATTERN='matrix\.to|matrixTo(User|RoomAlias)Permalink[[:space:]]*\(|\.matrixTo(Event)?Permalink[[:space:]]*\('
BUILT=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --built) BUILT="${2:?--built needs a path}"; shift 2 ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

[[ -f "$ALLOWLIST" ]] || { echo "missing allowlist $ALLOWLIST" >&2; exit 2; }

GLOBS=(); NEEDLES=(); REASONS=()
while IFS= read -r raw || [[ -n "$raw" ]]; do
    line="${raw%%$'\r'}"
    [[ -z "${line//[[:space:]]/}" || "$line" =~ ^[[:space:]]*# ]] && continue
    IFS='|' read -r glob needle reason <<<"$line"
    trim() { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"; printf '%s' "$s"; }
    glob="$(trim "$glob")"; needle="$(trim "${needle:-}")"; reason="$(trim "${reason:-}")"
    if [[ -z "$glob" || -z "$needle" || -z "$reason" ]]; then
        echo "allowlist entry needs '<glob> | <substring or *> | <reason>': $raw" >&2; exit 2
    fi
    GLOBS+=("$glob"); NEEDLES+=("$needle"); REASONS+=("$reason")
done <"$ALLOWLIST"

USED=()
for _ in "${GLOBS[@]}"; do USED+=(0); done

is_allowed() { # $1 = path, $2 = line content
    local i
    for i in "${!GLOBS[@]}"; do
        # shellcheck disable=SC2053
        if [[ "$1" == ${GLOBS[$i]} ]] && { [[ "${NEEDLES[$i]}" == "*" ]] || [[ "$2" == *"${NEEDLES[$i]}"* ]]; }; then
            USED[$i]=1
            return 0
        fi
    done
    return 1
}

violations=0
report() { # $1 = path, $2 = line number, $3 = content
    is_allowed "$1" "$3" && return 0
    echo "matrix.to gate: $1:$2: ${3:0:200}"
    violations=$((violations + 1))
}

cd "$ROOT"
# one grep over all files (tracked + untracked, not ignored); output "path:line:content"
while IFS= read -r hit; do
    file="${hit%%:*}"; rest="${hit#*:}"
    report "$file" "${rest%%:*}" "${rest#*:}"
done < <(git ls-files -z --cached --others --exclude-standard \
            | xargs -0 grep -n -I -i -E -H -s -- "$PATTERN" 2>/dev/null || true)

if [[ -n "$BUILT" ]]; then
    [[ -e "$BUILT" ]] || { echo "--built path does not exist: $BUILT" >&2; exit 2; }
    TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
    while IFS= read -r -d '' file; do
        rel="built/${file#"$BUILT"/}"
        case "$file" in
            *.strings|*.stringsdict|*.plist|*.entitlements)
                # compiled .strings / plists are binary plists: convert to XML first
                if plutil -convert xml1 -o "$TMP/p" -- "$file" >/dev/null 2>&1; then src="$TMP/p"; else src="$file"; fi ;;
            *) src="$file" ;;
        esac
        while IFS= read -r hit; do
            report "$rel" "${hit%%:*}" "${hit#*:}"
        done < <(grep -n -I -i -E "$PATTERN" -- "$src" 2>/dev/null || true)
    done < <(find "$BUILT" -type f \( -name '*.strings' -o -name '*.stringsdict' -o -name '*.plist' -o -name '*.entitlements' \
                -o -name '*.json' -o -name '*.html' -o -name '*.js' -o -name '*.txt' -o -name '*.swift' -o -name '*.xml' \) -print0)
fi

for i in "${!GLOBS[@]}"; do
    if [[ "${USED[$i]}" == 0 && "${GLOBS[$i]}" != built/* ]]; then
        echo "matrix.to gate: note — allowlist entry no longer needed: ${GLOBS[$i]} | ${NEEDLES[$i]}"
    fi
done

if [[ $violations -gt 0 ]]; then
    echo "matrix.to gate: FAILED — $violations line(s). Generate psst links with PsstLinks (https://psst.pro/u/…, /r/…);"
    echo "only parsers of old links, tests and documented exceptions belong in scripts/psst-matrix-to-allowlist.txt."
    exit 1
fi
echo "matrix.to gate: OK (${#GLOBS[@]} allowlist entries)"
