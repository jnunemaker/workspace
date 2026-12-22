#!/bin/sh
# workspace prune — Reconcile registered resources with live Git worktrees.

set -e

WORKSPACE_LIB="$(cd "$(dirname "$0")" && pwd)"
. "$WORKSPACE_LIB/common.sh"
. "$WORKSPACE_LIB/registry.sh"

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
  cat <<'EOF'
Usage: workspace prune [--deferred]

Cleans up ports and databases recorded for Git worktrees that no longer exist.
Live Git worktrees are left alone.

Options:
  --deferred  Wait briefly so Git can finish removing the worktree
EOF
  exit 0
fi

# Only the first argument picks prune's mode, so a later help flag changes
# nothing. Anything else is refused.
_prune_mode="${1:-}"
case "$_prune_mode" in
  --after-delay) ;;
  --deferred|--quiet)
    case "${2:-}" in
      --help|-h) ;;
      *) shift; refuse_arguments prune "$@" ;;
    esac
    ;;
  *) refuse_arguments prune "$@" ;;
esac

# WORKSPACE_SKIP_PRUNE=1 turns off the automatic cleanups: bootstrap and run
# (--quiet) and the SessionEnd hook (--deferred). A plain `workspace prune`
# still runs.
if [ "${WORKSPACE_SKIP_PRUNE:-}" = "1" ] && [ -n "$_prune_mode" ]; then
  if [ "$_prune_mode" = "--quiet" ]; then
    step "WORKSPACE_SKIP_PRUNE=1 — skipping removed-worktree cleanup"
  fi
  exit 0
fi

if [ "$_prune_mode" = "--after-delay" ]; then
  [ -n "${2:-}" ] || exit 0
  _prune_root="$2"
  sleep 5
  cd "$_prune_root" 2>/dev/null || exit 0
fi

resolve_workspace

_registry_root=$(workspace_registry_root 2>/dev/null || true)
[ -n "$_registry_root" ] && [ -d "$_registry_root" ] || exit 0

if [ "$_prune_mode" = "--deferred" ]; then
  nohup sh "$WORKSPACE_LIB/prune.sh" --after-delay "$WORKSPACE_GIT_ROOT_PATH" \
    >/dev/null 2>&1 &
  exit 0
fi

# Automatic cleanups only take a free lock: bootstrap and run wait for it right
# after, and every ended session starts its own deferred worker, which should
# not poll in the background. Only an explicit prune waits.
case "$_prune_mode" in
  --quiet|--after-delay) acquire_workspace_registry_lock || exit 0 ;;
  *)
    wait_for_workspace_registry_lock || {
      err "Workspace lifecycle is busy — run prune again"
      exit 1
    }
    ;;
esac
release_workspace_registry_lock_on_exit

# A killed prune may leave its immutable claim behind. A newer published record
# wins; otherwise restore the claim so this run can retry its cleanup.
for _orphaned_claim in "$_registry_root"/*.record.pruning.*; do
  [ -f "$_orphaned_claim" ] && [ ! -L "$_orphaned_claim" ] || continue
  _orphaned_entry=${_orphaned_claim%%.pruning.*}
  if [ -f "$_orphaned_entry" ]; then
    rm -f "$_orphaned_claim"
  else
    mv "$_orphaned_claim" "$_orphaned_entry"
  fi
done

if ! _live_worktrees=$(git -C "$WORKSPACE_GIT_ROOT_PATH" worktree list --porcelain 2>/dev/null); then
  [ "$_prune_mode" = "--quiet" ] || warn "Could not read Git worktree state — skipping cleanup"
  exit 0
fi

restore_claimed_record() {
  if [ -f "$_registry_entry" ]; then
    rm -f "$_claimed_entry"
  else
    mv "$_claimed_entry" "$_registry_entry"
  fi
}

# Prints the identity of the linked worktree in the current directory, resolved
# as its own lifecycle commands resolve it; nothing for the main checkout.
# Prune never runs another checkout's code, so a worktree whose identity hook
# would decide (no marker yet) has an unknown identity.
live_worktree_identity() {
  resolve_workspace
  [ "$WORKSPACE_PROVIDER" = "git" ] || return 0
  if [ ! -s .conductor-workspace ] && [ ! -e .workspace ] && [ -x bin/workspace-identity-hook ]; then
    return 1
  fi
  sanitize_workspace_name
  resolve_workspace_identity || return 1
  printf '%s\n' "$WORKSPACE_NAME"
}

# A moved worktree keeps its identity, and so its databases, but not its
# registered path. Collects the identities of every live worktree. A worktree
# that exists but whose identity cannot be resolved makes the answer unknown;
# a listed path that no longer exists was deleted and has no identity.
load_live_identities() {
  _live_identities=""
  _live_identities_unknown=""
  while IFS= read -r _live_path; do
    [ -d "$_live_path" ] || continue
    if _live_name=$(cd "$_live_path" && live_worktree_identity 2>/dev/null); then
      _live_identities="$_live_identities$_live_name
"
    else
      _live_identities_unknown=1
    fi
  done <<EOF
$(printf '%s\n' "$_live_worktrees" | sed -n 's/^worktree //p')
EOF
  _live_identities_loaded=1
}

_live_identities_loaded=""
for _registry_entry in "$_registry_root"/*.record; do
  [ -f "$_registry_entry" ] && [ ! -L "$_registry_entry" ] || continue
  _claimed_entry="$_registry_entry.pruning.$$"
  mv "$_registry_entry" "$_claimed_entry" 2>/dev/null || continue
  if ! load_registered_workspace "$_claimed_entry"; then
    restore_claimed_record
    continue
  fi

  _registered_path="$WORKSPACE_REGISTERED_PATH"

  if [ -d "$_registered_path" ]; then
    if printf '%s\n' "$_live_worktrees" | grep -Fqx "worktree $_registered_path"; then
      restore_claimed_record
      continue
    fi
    if ! _current_worktrees=$(git -C "$WORKSPACE_ROOT_PATH" worktree list --porcelain 2>/dev/null); then
      restore_claimed_record
      warn "Could not recheck Git worktree state — skipping $WORKSPACE_NAME"
      continue
    fi
    if printf '%s\n' "$_current_worktrees" | grep -Fqx "worktree $_registered_path"; then
      restore_claimed_record
      continue
    fi
  fi

  [ -n "$_live_identities_loaded" ] || load_live_identities
  if printf '%s' "$_live_identities" | grep -Fqx -- "$WORKSPACE_NAME"; then
    restore_claimed_record
    continue
  fi
  if [ -n "$_live_identities_unknown" ]; then
    restore_claimed_record
    [ "$_prune_mode" = "--quiet" ] || warn "Could not read every live worktree's identity — skipping $WORKSPACE_NAME"
    continue
  fi

  [ "$_prune_mode" = "--quiet" ] || header "Pruning removed workspace: $WORKSPACE_NAME"
  if ! sh "$WORKSPACE_LIB/archive.sh" --registry-entry "$_claimed_entry"; then
    restore_claimed_record
    warn "Cleanup failed for workspace $WORKSPACE_NAME — will retry later"
  fi
done
