#!/usr/bin/env bash
set -euo pipefail

# ---------- CONFIG ----------
GITLAB_URL="${GITLAB_URL:-https://gitlab.com}"   # ex: https://gitlab.com
GROUP_FULL_PATH="${GROUP_FULL_PATH:-groupe1}"   # ex: groupe1 ou org/platform
GITLAB_TOKEN="${GITLAB_TOKEN:-}"                # PAT avec read_api (+read_repository si https privé)
CLONE_PROTOCOL="${CLONE_PROTOCOL:-ssh}"         # ssh ou https
TARGET_DIR="${TARGET_DIR:-./gitlab-export}"
SHALLOW="${SHALLOW:-1}"                         # 1 = --depth 1
MIRROR="${MIRROR:-0}"                           # 1 = git clone --mirror
DRY_RUN="${DRY_RUN:-0}"                         # 1 = affiche seulement (pas de clone)
# ----------------------------

require_bin() { command -v "$1" >/dev/null 2>&1 || { echo "Erreur: '$1' introuvable." >&2; exit 1; }; }
require_bin curl
require_bin jq
require_bin git

if [[ -z "${GITLAB_TOKEN}" ]]; then
  echo "⚠️  GITLAB_TOKEN non défini."
  exit 1
fi

mkdir -p "${TARGET_DIR}"

api_get_all_pages() {
  local endpoint="$1"
  local page=1
  local per_page=100
  local results="[]"

  while :; do
    local url="${GITLAB_URL}${endpoint}&per_page=${per_page}&page=${page}"
    local response headers body next_page
    response=$(mktemp)
    headers=$(mktemp)
    trap 'rm -f "$response" "$headers"' RETURN

    curl -sS --fail \
      -H "PRIVATE-TOKEN: ${GITLAB_TOKEN}" \
      -D "${headers}" \
      "${url}" -o "${response}"

    body="$(cat "${response}")"
    results=$(jq -c --argjson new "${body}" '. + $new' <<<"${results}")

    next_page=$(awk -F': ' 'BEGIN{IGNORECASE=1} /^X-Next-Page:/{gsub(/\r/,"",$2); print $2}' "${headers}")
    [[ -z "${next_page}" ]] && break
    page="${next_page}"
  done

  echo "${results}"
}

# Encode le path du groupe en URL safe
ENCODED_PATH=$(printf '%s' "${GROUP_FULL_PATH}" | jq -sRr @uri)

GROUP_JSON=$(curl -sS --fail -H "PRIVATE-TOKEN: ${GITLAB_TOKEN}" \
  "${GITLAB_URL}/api/v4/groups/${ENCODED_PATH}")
GROUP_ID=$(jq -r '.id' <<<"${GROUP_JSON}")

if [[ -z "${GROUP_ID}" || "${GROUP_ID}" == "null" ]]; then
  echo "❌ Groupe introuvable: ${GROUP_FULL_PATH}"
  exit 1
fi

echo "🔎 Groupe: ${GROUP_FULL_PATH} (id=${GROUP_ID})"

PROJECTS=$(api_get_all_pages "/api/v4/groups/${GROUP_ID}/projects?include_subgroups=true")
COUNT=$(jq 'length' <<<"${PROJECTS}")
echo "📦 Projets détectés: ${COUNT}"

jq -c '.[]' <<<"${PROJECTS}" | while read -r proj; do
  path_with_namespace=$(jq -r '.path_with_namespace' <<<"${proj}")
  ssh_url=$(jq -r '.ssh_url_to_repo' <<<"${proj}")
  http_url=$(jq -r '.http_url_to_repo' <<<"${proj}")
  archived=$(jq -r '.archived' <<<"${proj}")

  if [[ "${CLONE_PROTOCOL}" == "ssh" ]]; then
    clone_url="${ssh_url}"
  else
    clone_url="${http_url}"
  fi

  local_dir="${TARGET_DIR}/${path_with_namespace}"

  if [[ "${DRY_RUN}" == "1" ]]; then
    echo "👉 ${path_with_namespace}  =>  ${clone_url}"
    continue
  fi

  if [[ -d "${local_dir}/.git" ]]; then
    echo "↻ Update: ${path_with_namespace}"
    git -C "${local_dir}" fetch --all --prune
    git -C "${local_dir}" pull --ff-only || true
  else
    echo "⬇️  Clone: ${path_with_namespace}"
    if [[ "${MIRROR}" == "1" ]]; then
      git clone --mirror "${clone_url}" "${local_dir}.git"
    else
      if [[ "${SHALLOW}" == "1" ]]; then
        git clone --depth 1 "${clone_url}" "${local_dir}"
      else
        git clone "${clone_url}" "${local_dir}"
      fi
    fi
  fi

  if [[ "${archived}" == "true" ]]; then
    echo "   🗄️  (archivé)"
  fi
done

echo "✅ Terminé."
