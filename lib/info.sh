#!/bin/sh
# workspace info — Show the current workspace identity and resources.

set -e

WORKSPACE_LIB="$(dirname "$0")/../lib"
. "$WORKSPACE_LIB/common.sh"
. "$WORKSPACE_LIB/detect.sh"
. "$WORKSPACE_LIB/registry.sh"

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
  echo "Usage: workspace info"
  echo ""
  echo "Shows the detected provider, workspace name, root, database suffix,"
  echo "application URL, and the 10-port block reserved for this workspace."
  exit 0
fi

resolve_workspace
sanitize_workspace_name
resolve_workspace_identity
detect_caddy
detect_vite
load_dotenv_defaults ./.env || {
  err "Could not load .env — info stopped"
  exit 1
}

if [ -n "$WORKSPACE_INVALID_NAME" ] || [ "$WORKSPACE_NAME" = "default" ]; then
  err "Workspace name cannot produce a safe isolated database suffix"
  exit 1
fi

BASE_PORT=$(resolve_workspace_port "3000") || exit 1

case "$WORKSPACE_PROVIDER" in
  git)
    if is_codex_git_workspace; then
      _provider="codex"
    else
      _provider="git"
    fi
    ;;
  "") _provider="default" ;;
  *) _provider="$WORKSPACE_PROVIDER" ;;
esac

_workspace_name="${WORKSPACE_NAME:-default}"
_workspace_root="$WORKSPACE_ROOT_PATH"
if [ -z "$_workspace_root" ]; then
  _workspace_root=$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)
fi

if is_default_workspace; then
  _workspace_suffix="(none)"
else
  _workspace_suffix="_${WORKSPACE_NAME}"
fi

# Use shared display configuration without running startup hooks or reserving
# a port. Before registration, the resolved port can still be provisional.
_workspace_url=$(workspace_app_url "$BASE_PORT")

printf 'Provider: %s\n' "$_provider"
printf 'Workspace: %s\n' "$_workspace_name"
printf 'Identity source: %s\n' "$WORKSPACE_IDENTITY_SOURCE"
printf 'Root: %s\n' "$_workspace_root"
printf 'Database suffix: %s\n' "$_workspace_suffix"
printf 'URL: %s\n' "$_workspace_url"
echo "Ports: ${BASE_PORT}-$((BASE_PORT + 9))"
echo "  App: $BASE_PORT"
if [ "$USES_CADDY" = "true" ]; then
  echo "  Rails: $((BASE_PORT + 1))"
  echo "  Caddy admin: $((BASE_PORT + 2))"
fi
if [ "$USES_VITE" = "true" ]; then
  if [ "$USES_CADDY" = "true" ]; then
    echo "  Vite: $((BASE_PORT + 3))"
  else
    echo "  Vite: $((BASE_PORT + 1))"
  fi
fi
