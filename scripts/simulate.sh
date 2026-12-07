# Local simulation of the action's core dispatch logic (no network writes).
# Usage: RUNS=<commit-range> RULES=<rules.json> TOKEN=<gh_token> bash scripts/simulate.sh [target_repo]
# Read-only API calls only; prints what the action WOULD create/update.
set -euo pipefail
TARGET_REPO="${1:-theBigGavin/arch-distribute}"
API="https://api.github.com/repos/$TARGET_REPO"
AUTH=(-H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json")

COMMITS=$(git log --no-merges --format='%H%x09%s' "$RUNS")
CC_TYPES=$(printf '%s\n' "$COMMITS" | cut -f2- | sed -nE 's/^([a-z]+)(\([^)]*\))?!?:.*/\1/p' | sort -u || true)
ADDED=$(git diff --name-only --diff-filter=A "$RUNS" -- || true)
# first-commit fallback
if [ -z "$ADDED" ]; then ADDED=$(git show --name-only --format='' --diff-filter=A "${RUNS%%..*}" | grep -v '^$' || true); fi

echo "CC_TYPES=[$CC_TYPES]"; echo "ADDED:"; printf '%s\n' "$ADDED" | sed 's/^/  /'

shopt -s extglob
path_hit() {
  local g="$1" f bn stripped
  stripped="$g"; stripped="${stripped#\*\*/}"; stripped="${stripped#*/}"
  while IFS= read -r f; do
    [ -z "$f" ] && continue
    bn="${f##*/}"
    if [[ "$f" == $g || "$bn" == $g || "$f" == "$stripped" ]]; then return 0; fi
  done <<< "$ADDED"
  return 1
}

RC=$(jq 'length' "$RULES")
for ((i=0; i<RC; i++)); do
  PATTERNS=$(jq -r ".[$i].pattern // empty" "$RULES")
  TP=$(jq -r ".[$i].title_prefix // \"[dispatch]\"" "$RULES")
  FIRED=1
  while IFS= read -r P; do
    [ -z "$P" ] && continue
    case "$P" in
      commit:*) t="${P#commit:}"
        if [ "$t" = "*" ]; then [ -n "$COMMITS" ] || FIRED=0
        else printf '%s\n' "$CC_TYPES" | grep -qx "$t" || FIRED=0; fi ;;
      path:*) path_hit "${P#path:}" || FIRED=0 ;;
      *) path_hit "$P" || FIRED=0 ;;
    esac
  done <<< "$PATTERNS"
  KEY=$(printf '%s' "$(printf '%s\n' "$PATTERNS" | sort | tr '\n' '|')${TP}" | sha256sum | cut -d' ' -f1)
  echo "rule[$i] '$TP' fired=$FIRED key=${KEY:0:12}"
  if [ "$FIRED" = 1 ]; then
    MARKER="<!-- arch-distribute: $KEY -->"
    FOUND=$(curl -sf "${AUTH[@]}" "$API/issues?state=open&per_page=100" | jq -r --arg m "$MARKER" '[.[]|select((.pull_request|not) and ((.body//"")|contains($m)))]|.[0].number // empty')
    OPEN_TOTAL=$(curl -sf "${AUTH[@]}" "$API/issues?state=open&per_page=100" | jq '[.[]|select(.pull_request|not)]|length')
    echo "  existing open Issue with key: ${FOUND:-none}; open Issue total=$OPEN_TOTAL"
  fi
done
