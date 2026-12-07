set -euo pipefail

# resolve sentinels: token github_token / target_repo self fall back to the
# triggering workflow context, so input defaults need no template expressions
[ "$AD_TOKEN" = "github_token" ] && AD_TOKEN="$AD_DEFAULT_TOKEN"
[ "$AD_TARGET_REPO" = "self" ] && AD_TARGET_REPO="$AD_REPO"

if [ ! -f "$AD_RULES_FILE" ]; then
  echo "::warning::rules file not found: $AD_RULES_FILE; nothing to do"
  exit 0
fi
if ! jq -e "type == \"array\" and length > 0" "$AD_RULES_FILE" >/dev/null; then
  echo "::error::rules file must be a non-empty JSON array"
  exit 1
fi

# --- resolve commit range ---------------------------------------------------
BASE="${AD_BASE_REF:-$AD_BEFORE}"
if [ -z "$BASE" ] || [ "$BASE" = "0000000000000000000000000000000000000000" ]; then
  BASE=""
fi
if [ -n "$BASE" ] && ! git cat-file -e "${BASE}^{commit}" 2>/dev/null; then
  BASE=""
fi

# --- collect signals ---------------------------------------------------------
if [ -n "$BASE" ]; then
  RANGE="$BASE..$AD_SHA"
  COMMITS=$(git log --no-merges --format="%H%x09%s" "$RANGE" || true)
  CHANGED=$(git diff --name-only --diff-filter=AMR "$RANGE" -- || true)
else
  RANGE="$AD_SHA (single commit)"
  COMMITS=$(git log --no-merges -n1 --format="%H%x09%s" "$AD_SHA" || true)
  CHANGED=$(git show --name-only --format="" --diff-filter=AMR "$AD_SHA" | grep -v "^$" || true)
fi
echo "Analyzing range: $RANGE"
if [ -z "$COMMITS" ]; then
  echo "No commits in range; nothing to dispatch"
  exit 0
fi
CC_TYPES=$(printf "%s\n" "$COMMITS" | cut -f2- \
  | sed -nE "s/^([a-z]+)(\([^)]*\))?!?:.*/\1/p" | sort -u || true)

echo "Conventional types: ${CC_TYPES:-none}"
echo "Changed files:"
printf "%s\n" "${CHANGED:-none}"

API="$AD_API/repos/$AD_TARGET_REPO"
API_AUTH=(-H "Authorization: Bearer $AD_TOKEN" -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28")

# --- pattern matching --------------------------------------------------------
shopt -s extglob
path_hit() {
  # Match one glob against the changed-file list. No-slash patterns match
  # basenames; `dir/**` patterns match the whole subtree; other slashed
  # patterns match full paths (also allowed after a **/ prefix).
  local g="$1" f dir
  if [[ "$g" == */\*\* || "$g" == **/\*\* ]]; then
    dir="${g%\*\*}"
    dir="${dir#**/}"
    # dir now e.g. "docs/" — match at any depth
    while IFS= read -r f; do
      [ -z "$f" ] && continue
      if [[ "$f" == "$dir"* || "$f" == *"/$dir"* ]]; then return 0; fi
    done <<< "$CHANGED"
    return 1
  fi
  while IFS= read -r f; do
    [ -z "$f" ] && continue
    if [[ "$g" != */* ]]; then
      if [[ "${f##*/}" == $g ]]; then return 0; fi
    else
      if [[ "$f" == $g || "$f" == ${g#**/} ]]; then return 0; fi
    fi
  done <<< "$CHANGED"
  return 1
}

fire_count=0
RULE_COUNT=$(jq "length" "$AD_RULES_FILE")
i=0
while [ "$i" -lt "$RULE_COUNT" ]; do
  RULE=$(jq -c ".[$i]" "$AD_RULES_FILE")
  PATTERNS=$(printf "%s" "$RULE" | jq -r ".pattern // empty")
  TITLE_PREFIX=$(printf "%s" "$RULE" | jq -r ".title_prefix // \"[dispatch]\"")
  LABELS_JSON=$(printf "%s" "$RULE" | jq -c ".labels // []")
  BODY_TEMPLATE=$(printf "%s" "$RULE" | jq -r ".body_template // \"Push {{sha}} matched {{pattern}}.\"")
  i=$((i+1))
  [ -z "$PATTERNS" ] && continue

  FIRED=1
  MATCHED_DESC=""
  while IFS= read -r P; do
    [ -z "$P" ] && continue
    case "$P" in
      commit:*)
        t="${P#commit:}"
        if [ "$t" = "*" ]; then
          [ -n "$COMMITS" ] || FIRED=0
        else
          printf "%s\n" "$CC_TYPES" | grep -qx "$t" || FIRED=0
        fi
        ;;
      path:*)
        path_hit "${P#path:}" || FIRED=0
        ;;
      *)
        path_hit "$P" || FIRED=0
        ;;
    esac
    MATCHED_DESC="$MATCHED_DESC$P
"
  done <<< "$PATTERNS"

  if [ "$FIRED" != 1 ]; then
    echo "rule: $TITLE_PREFIX -> no match, skipped"
    continue
  fi
  fire_count=$((fire_count+1))
  KEY=$(printf "%s" "$(printf "%s\n" "$PATTERNS" | sort | tr "\n" "|")$TITLE_PREFIX" | sha256sum | cut -d" " -f1)
  echo "rule: $TITLE_PREFIX fired (key=${KEY:0:12})"

  # --- render body ------------------------------------------------------------
  FILES_MD=$(printf "%s\n" "${CHANGED:-}" | sed -e "/^$/d" -e "s/^/- \`/" -e "s/$/\`\$/")
  [ -z "$FILES_MD" ] && FILES_MD="(none)"
  COMMITS_MD=$(printf "%s\n" "$COMMITS" | sed -E "s/^([0-9a-f]+)\t/- \1 /")
  ph_old="{{files}}";   ph_new="$FILES_MD"
  BODY="${BODY_TEMPLATE//$ph_old/$ph_new}"
  ph_old="{{commits}}"; ph_new="$COMMITS_MD"
  BODY="${BODY//$ph_old/$ph_new}"
  ph_old="{{sha}}";     ph_new="$AD_SHA"
  BODY="${BODY//$ph_old/$ph_new}"
  ph_old="{{ref}}";     ph_new="$AD_REF"
  BODY="${BODY//$ph_old/$ph_new}"
  ph_old="{{pattern}}"; ph_new="$(printf "%s" "$MATCHED_DESC" | tr "\n" " ")"
  BODY="${BODY//$ph_old/$ph_new}"
  BODY="${BODY//$'\r'/}"
  BODY="$BODY

**Range:** \`$RANGE\`
---
*Opened by [arch-distribute](https://github.com/theBigGavin/arch-distribute). Idempotency key: \`${KEY:0:12}\`*

<!-- arch-distribute: $KEY -->"

  TITLE="$TITLE_PREFIX Dispatch: $(printf "%s\n" "$COMMITS" | head -1 | cut -f2- | cut -c1-72)"

  # --- idempotent create-or-update --------------------------------------------
  MARKER="<!-- arch-distribute: $KEY -->"
  ISSUE_NO=""
  PAGE=1
  while [ -z "$ISSUE_NO" ] && [ "$PAGE" -le 5 ]; do
    BATCH=$(curl -sf "${API_AUTH[@]}" "$API/issues?state=open&per_page=100&page=$PAGE" || echo "[]")
    ISSUE_NO=$(printf "%s" "$BATCH" | jq -r --arg m "$MARKER" "[.[] | select((.pull_request|not) and ((.body // \"\") | contains(\$m)))] | .[0].number // empty")
    [ "$(printf "%s" "$BATCH" | jq "length")" -lt 100 ] && break
    PAGE=$((PAGE+1))
  done

  if [ -n "$ISSUE_NO" ]; then
    UPDATE_BODY=$(jq -n --arg b "$BODY" --arg t "$TITLE" "{title:\$t, body:\$b}")
    if curl -sf "${API_AUTH[@]}" -X PATCH "$API/issues/$ISSUE_NO" -d "$UPDATE_BODY" >/dev/null; then
      echo "updated Issue #$ISSUE_NO (no duplicate opened)"
    else
      echo "::warning::update Issue #$ISSUE_NO failed"
    fi
    COMMENT=$(jq -n --arg b "Same rule fired again at \`$AD_SHA\`. Body refreshed; no duplicate Issue opened." "{body:\$b}")
    curl -sf "${API_AUTH[@]}" -X POST "$API/issues/$ISSUE_NO/comments" -d "$COMMENT" >/dev/null || true
  else
    CREATE_BODY=$(jq -n --arg t "$TITLE" --arg b "$BODY" --argjson l "$LABELS_JSON" "{title:\$t, body:\$b, labels:\$l}")
    CREATED=$(curl -sf "${API_AUTH[@]}" -X POST "$API/issues" -d "$CREATE_BODY")
    NEW_NO=$(printf "%s" "$CREATED" | jq -r ".number // empty")
    NEW_URL=$(printf "%s" "$CREATED" | jq -r ".html_url // empty")
    if [ -n "$NEW_NO" ]; then
      echo "opened Issue #$NEW_NO -> $NEW_URL"
      if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        printf "### Opened Issue\n- [%s](%s)\n" "$TITLE" "$NEW_URL" >> "$GITHUB_STEP_SUMMARY"
      fi
    else
      echo "::error::failed to open Issue for rule: $TITLE_PREFIX"
      exit 1
    fi
  fi
done

echo "Rules fired: $fire_count / $RULE_COUNT"
if [ "$fire_count" = 0 ]; then
  echo "No rule matched this push; no Issues touched."
fi
