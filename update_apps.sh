#!/usr/bin/env bash

set -euo pipefail

# Update/upgrade apps installed via npm, Homebrew, or custom commands.
# - Predefined list lives below in the APPS block.
# - Supports filters, dry-run, and confirmation.
#
# Entry format (pipe-delimited):
#   name|type|identifier|update_cmd
#
# Types:
#   - npm: identifier is the npm package name; uses `npm install -g <pkg>@latest`
#   - brew: identifier is the brew formula/cask; uses `brew upgrade <id> || brew install <id>`
#   - custom: update_cmd is executed as-is (useful for GitHub release installers, etc.)
#
# Example custom command idea (not enabled by default):
#   gh-cli|custom|gh|curl -fsSL https://cli.github.com/packages/githubcli.repo | bash && brew upgrade gh || brew install gh
#
# Predefined list (edit to add/remove apps). The required example is included.
read -r -d '' APPS <<'EOF' || true
just-every-code|npm|@just-every/code|
# Added per request:
gemini-cli|brew|gemini-cli|
codex|brew|codex|
claude-code|npm|claude-code|
# Add more entries below, e.g.:
# ripgrep|brew|ripgrep|
# bat|brew|bat|
# my-tool|custom||/usr/local/bin/my-tool self-update
EOF

usage() {
  cat <<USAGE
Usage: $(basename "$0") [options]

Options:
  -a, --all             Update all configured apps (default)
      --only NAMES      Comma-separated list of app names to update
  -n, --dry-run         Show what would run, but do not execute
  -y, --yes             Do not prompt for confirmation
  -l, --list            List configured apps and exit
  -h, --help            Show this help

Notes:
  - npm entries run:    npm install -g <pkg>@latest
  - brew entries run:   brew upgrade <id> || brew install <id>
  - custom entries run: <update_cmd> (exactly as specified)
USAGE
}

require_cmd() {
  local c="$1"
  if ! command -v "$c" >/dev/null 2>&1; then
    echo "Missing required command: $c" >&2
    return 1
  fi
}

confirm() {
  local prompt="$1"
  if [[ "${ASSUME_YES:-0}" == "1" ]]; then
    return 0
  fi
  read -r -p "$prompt [y/N]: " ans
  case "$ans" in
    y|Y|yes|YES) return 0 ;; 
    *) return 1 ;; 
  esac
}

run_cmd() {
  local cmd="$1"
  if [[ "${DRY_RUN:-0}" == "1" ]]; then
    echo "DRY-RUN: Would execute: $cmd"
    return 0
  fi

  echo "==> Executing: $cmd"
  if ! bash -lc "$cmd"; then
    echo "==> FAILED with exit code $?" >&2
    return 1
  fi
  echo "==> SUCCESS"
}

list_apps() {
  echo "Configured apps:"
  echo "$APPS" | grep -vE '^[[:space:]]*$|^[[:space:]]*#' | while IFS='|' read -r name type ident update_cmd; do
    printf -- "- %s (type=%s, id=%s)\n" "$name" "$type" "${ident:-}"
  done
}

filter_matches() {
  # args: name, filter_csv
  local name="$1" filter="$2"
  [[ -z "$filter" ]] && return 0
  IFS=',' read -r -a parts <<<"$filter"
  for p in "${parts[@]}"; do
    if [[ "$name" == "$p" ]]; then
      return 0
    fi
  done
  return 1
}

update_entry() {
  local name="$1" type="$2" ident="$3" update_cmd="$4"

  case "$type" in
    npm)
      require_cmd npm || { echo "Skipping $name (npm not available)"; return 2; }
      if [[ -z "$ident" ]]; then
        echo "Invalid npm entry for $name: missing identifier" >&2
        return 1
      fi
      # Append @latest even for scoped packages (@scope/name@latest)
      run_cmd "npm install -g ${ident}@latest"
      ;;
    brew)
      require_cmd brew || { echo "Skipping $name (brew not available)"; return 2; }
      if [[ -z "$ident" ]]; then
        echo "Invalid brew entry for $name: missing identifier" >&2
        return 1
      fi
      run_cmd "brew upgrade ${ident} || brew install ${ident}"
      ;;
    custom)
      if [[ -z "$update_cmd" ]]; then
        echo "Invalid custom entry for $name: missing update_cmd" >&2
        return 1
      fi
      run_cmd "$update_cmd"
      ;;
    *)
      echo "Unknown type '$type' for $name" >&2
      return 1
      ;;
  esac
}

main() {
  local ONLY="" DO_LIST=0 DRY_RUN=0 ASSUME_YES=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -a|--all) ;; # default
      --only)
        shift; ONLY="${1:-}"
        [[ -z "$ONLY" ]] && { echo "--only requires a comma-separated list" >&2; exit 2; }
        ;; 
      -n|--dry-run) DRY_RUN=1 ;; 
      -y|--yes) ASSUME_YES=1 ;; 
      -l|--list) DO_LIST=1 ;; 
      -h|--help) usage; exit 0 ;; 
      *) echo "Unknown option: $1" >&2; usage; exit 2 ;; 
    esac
    shift
  done

  if [[ $DO_LIST -eq 1 ]]; then
    list_apps
    exit 0
  fi

  echo "Apps to process:" >&2
  list_apps >&2

  if ! confirm "Proceed with updates?"; then
    echo "Aborted." >&2
    exit 1
  fi

  local had_error=0
  local updated_apps=()
  local failed_apps=()
  local skipped_apps=()

  while IFS='|' read -r name type ident update_cmd; do
    [[ -z "$name" ]] && continue # Skip empty lines
    if ! filter_matches "$name" "$ONLY"; then
      continue
    fi

    echo -e "\n--- Updating: $name (type: $type) ---"
    # update_entry returns 0 for success, 1 for failure, 2 for skip
    update_entry "$name" "$type" "${ident:-}" "${update_cmd:-}"
    case $? in
      0) updated_apps+=("$name") ;; 
      1) had_error=1; failed_apps+=("$name") ;; 
      2) skipped_apps+=("$name") ;; 
    esac
  done < <(echo "$APPS" | grep -vE '^[[:space:]]*$|^[[:space:]]*#')

  echo -e "\n--- Update Summary ---"
  [[ ${#updated_apps[@]} -gt 0 ]] && echo "✅ Successfully updated: ${updated_apps[*]}"
  [[ ${#failed_apps[@]} -gt 0 ]] && echo "❌ Failed to update: ${failed_apps[*]}"
  [[ ${#skipped_apps[@]} -gt 0 ]] && echo "⏭️ Skipped: ${skipped_apps[*]}"
  echo "----------------------"

  if [[ "$had_error" -ne 0 ]]; then
    echo -e "\nFinished with errors." >&2
    exit 1
  fi

  echo -e "\nAll updates completed successfully."
}

main "$@"
