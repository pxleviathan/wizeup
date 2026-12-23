#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST="$ROOT_DIR/repos.json"

if [[ ! -f "$MANIFEST" ]]; then
  echo "Error: repos.json not found at $MANIFEST" >&2
  exit 1
fi

read_repos() {
  python3 - "$MANIFEST" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    data = json.load(f)
for repo in data.get("repos", []):
    print(f"{repo['path']}\t{repo['url']}")
PY
}

show_status() {
  echo "=== root (.) ==="
  git -C "$ROOT_DIR" status -sb
  echo
  while IFS=$'\t' read -r rel_path url; do
    local target="$ROOT_DIR/$rel_path"
    echo "=== $rel_path ==="
    if [[ -d "$target/.git" ]]; then
      git -C "$target" status -sb
    else
      echo "not cloned ($url)"
    fi
    echo
  done < <(read_repos)
}

clone_missing() {
  while IFS=$'\t' read -r rel_path url; do
    local target="$ROOT_DIR/$rel_path"
    if [[ -d "$target/.git" ]]; then
      echo "[skip] $rel_path (already cloned)"
    elif [[ -e "$target" ]]; then
      echo "[warn] $rel_path exists but is not a git repo; skipping"
    else
      echo "[clone] $rel_path <- $url"
      mkdir -p "$(dirname "$target")"
      git clone "$url" "$target"
    fi
  done < <(read_repos)
}

case "${1:-}" in
  --status|-s)
    show_status
    ;;
  --help|-h)
    echo "Usage: ./setup.sh [--status]"
    echo "  (no args)   Clone any missing sub-repositories defined in repos.json"
    echo "  --status    Show git status -sb for the root repo and all sub-repositories"
    ;;
  "")
    clone_missing
    ;;
  *)
    echo "Unknown option: $1" >&2
    echo "Run ./setup.sh --help for usage." >&2
    exit 1
    ;;
esac
