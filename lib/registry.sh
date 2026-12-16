#!/bin/sh
# Registry for generic Git worktrees whose directories may be deleted by an
# external lifecycle manager before workspace can run its archive command.

workspace_registry_root() {
  [ -n "${WORKSPACE_GIT_COMMON_DIR:-}" ] || return 1
  printf '%s/workspace/registry\n' "$WORKSPACE_GIT_COMMON_DIR"
}

workspace_registry_entry() {
  _registry_root=$(workspace_registry_root) || return 1
  validate_workspace_identity "$WORKSPACE_NAME" "workspace registry identity" || return 1
  _registry_hash=$(printf '%s' "$WORKSPACE_NAME" | git hash-object --stdin 2>/dev/null) || return 1
  case "$WORKSPACE_NAME" in
    *[!a-zA-Z0-9_-]*)
      # Keep an existing pre-encoding record addressable, but use a namespace
      # that a literal safe identity cannot occupy for all new records.
      _legacy_registry_entry="$_registry_root/identity-$_registry_hash.record"
      if [ -f "$_legacy_registry_entry" ] && [ ! -L "$_legacy_registry_entry" ] &&
        [ "$(sed -n '1p' "$_legacy_registry_entry")" = "$WORKSPACE_NAME" ]; then
        printf '%s\n' "$_legacy_registry_entry"
        return
      fi
      _registry_key="encoded.$_registry_hash"
      ;;
    *)
      # A legacy encoded record may already occupy the literal name
      # identity-<sha>. Keep both identities recoverable in that rare case.
      _literal_collision_entry="$_registry_root/$WORKSPACE_NAME.record"
      _literal_alternate_entry="$_registry_root/literal.$_registry_hash.record"
      if [ -f "$_literal_alternate_entry" ] && [ ! -L "$_literal_alternate_entry" ] &&
        [ "$(sed -n '1p' "$_literal_alternate_entry")" = "$WORKSPACE_NAME" ]; then
        printf '%s\n' "$_literal_alternate_entry"
        return
      fi
      if [ -f "$_literal_collision_entry" ] && [ ! -L "$_literal_collision_entry" ] &&
        [ "$(sed -n '1p' "$_literal_collision_entry")" != "$WORKSPACE_NAME" ]; then
        printf '%s\n' "$_literal_alternate_entry"
        return
      fi
      _registry_key="$WORKSPACE_NAME"
      ;;
  esac
  printf '%s/%s.record\n' "$_registry_root" "$_registry_key"
}

workspace_registry_lock() {
  [ -n "${WORKSPACE_GIT_COMMON_DIR:-}" ] || return 1
  printf '%s/workspace/prune.lock\n' "$WORKSPACE_GIT_COMMON_DIR"
}

acquire_workspace_registry_lock() {
  _workspace_lock=$(workspace_registry_lock) || return 1
  mkdir -p "$(dirname "$_workspace_lock")"

  # Locks from workspace versions before the atomic-symlink format remain
  # valid while their owner is alive. Recover dead legacy locks in place so an
  # upgrade cannot strand an existing installation.
  if [ -d "$_workspace_lock" ] && [ ! -L "$_workspace_lock" ]; then
    _workspace_lock_owner=$(cat "$_workspace_lock/pid" 2>/dev/null || true)
    case "$_workspace_lock_owner" in
      ""|*[!0-9]*)
        # An old process may briefly own the directory before publishing its
        # pid. Preserve that grace window, but do not let an interrupted
        # upgrade leave an unreadable lock forever.
        if ! find "$_workspace_lock" -prune -mmin +1 2>/dev/null | grep -q .; then
          return 1
        fi
        ;;
      *) kill -0 "$_workspace_lock_owner" 2>/dev/null && return 1 ;;
    esac
    rm -f "$_workspace_lock/pid"
    rmdir "$_workspace_lock" 2>/dev/null || return 1
    ln -s "$$" "$_workspace_lock" 2>/dev/null
    return
  fi

  # A symlink publishes owner identity atomically, unlike mkdir followed by a
  # separate pid-file write. Only one process can create this path.
  if ln -s "$$" "$_workspace_lock" 2>/dev/null; then
    return 0
  fi

  _workspace_lock_owner=$(readlink "$_workspace_lock" 2>/dev/null || true)
  case "$_workspace_lock_owner" in
    ""|*[!0-9]*) return 1 ;;
    *) kill -0 "$_workspace_lock_owner" 2>/dev/null && return 1 ;;
  esac

  # Serialize stale-owner removal so two waiters cannot remove a replacement
  # lock. Some mkdir implementations report success to both simultaneous
  # callers, so noclobber creates the reaper: one regular file, or a loss to
  # an existing reaper, including a directory from an older Workspace version.
  # An abandoned reaper is recoverable after one minute.
  _workspace_lock_reaper="$_workspace_lock.reaper"
  if ! (set -C; : > "$_workspace_lock_reaper") 2>/dev/null; then
    if find "$_workspace_lock_reaper" -prune -mmin +1 2>/dev/null | grep -q .; then
      rm -f "$_workspace_lock_reaper" 2>/dev/null || rmdir "$_workspace_lock_reaper" 2>/dev/null || true
    fi
    return 1
  fi
  if [ "$(readlink "$_workspace_lock" 2>/dev/null || true)" = "$_workspace_lock_owner" ]; then
    rm -f "$_workspace_lock"
  fi
  rm -f "$_workspace_lock_reaper"
  ln -s "$$" "$_workspace_lock" 2>/dev/null
}

release_workspace_registry_lock() {
  _workspace_lock=$(workspace_registry_lock) || return 0
  [ "$(readlink "$_workspace_lock" 2>/dev/null || true)" = "$$" ] || return 0
  rm -f "$_workspace_lock"
}

# A signal trap that only released the lock would swallow the signal: the shell
# carries on with its next command, unlocked. So signals exit, and exit releases.
release_workspace_registry_lock_on_exit() {
  trap 'release_workspace_registry_lock' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

workspace_registry_lock_owned() {
  _workspace_lock=$(workspace_registry_lock) || return 1
  [ "$(readlink "$_workspace_lock" 2>/dev/null || true)" = "$$" ]
}

# Bootstrap and archive hold the lock through project hooks, so a hung hook or
# a reused owner pid can keep it busy indefinitely. Wait about ten minutes by
# default (0 waits forever), and stop as soon as the checkout this process is
# working for has been removed, since nothing it would register still exists.
wait_for_workspace_registry_lock() {
  _registry_lock_attempt=0
  _registry_lock_attempts="${WORKSPACE_REGISTRY_LOCK_ATTEMPTS:-6000}"
  if ! [ "$_registry_lock_attempts" -ge 0 ] 2>/dev/null; then
    err "WORKSPACE_REGISTRY_LOCK_ATTEMPTS must be a non-negative integer"
    return 1
  fi
  until acquire_workspace_registry_lock; do
    _registry_lock_attempt=$((_registry_lock_attempt + 1))
    if [ -n "${PWD:-}" ] && [ ! -d "$PWD" ]; then
      return 1
    fi
    if [ "$_registry_lock_attempts" -gt 0 ] && \
      [ "$_registry_lock_attempt" -ge "$_registry_lock_attempts" ]; then
      return 1
    fi
    if [ "$_registry_lock_attempt" -eq 20 ]; then
      _registry_lock_holder=$(readlink "$(workspace_registry_lock)" 2>/dev/null || true)
      warn "Waiting for workspace lock held by pid ${_registry_lock_holder:-unknown}" >&2
    fi
    sleep 0.1
  done
}

# Succeeds when this workspace has a valid registry record, leaving its path in
# _registered_entry.
workspace_is_registered() {
  _registered_entry=$(workspace_registry_entry) || return 1
  [ -f "$_registered_entry" ] && [ ! -L "$_registered_entry" ] || return 1
  [ "$(sed -n '1p' "$_registered_entry")" = "$WORKSPACE_NAME" ]
}

registered_workspace_port() {
  workspace_is_registered || return 1
  _registered_value=$(sed -n '4p' "$_registered_entry")
  case "$_registered_value" in
    ""|*[!0-9]*) return 1 ;;
    *) printf '%s\n' "$_registered_value" ;;
  esac
}

select_available_workspace_port() {
  _registry_root=$(workspace_registry_root) || return 1
  _registry_entry=$(workspace_registry_entry) || return 1
  _selected_port=$(validate_workspace_port_block "$1") || return 1
  _proposed_port="$_selected_port"

  while :; do
    _port_conflict=0
    for _other_record in "$_registry_root"/*.record; do
      [ -f "$_other_record" ] && [ ! -L "$_other_record" ] || continue
      [ "$_other_record" = "$_registry_entry" ] && continue
      _other_port=$(sed -n '4p' "$_other_record")
      case "$_other_port" in
        ""|*[!0-9]*) continue ;;
      esac
      _other_port=$(printf '%s' "$_other_port" | sed 's/^0*//')
      [ -n "$_other_port" ] || continue
      [ "${#_other_port}" -le 5 ] || continue
      if [ "$_selected_port" -le "$((_other_port + 9))" ] && \
        [ "$_other_port" -le "$((_selected_port + 9))" ]; then
        _port_conflict=1
        break
      fi
    done
    [ "$_port_conflict" -eq 1 ] || break
    [ -z "${WORKSPACE_PORT:-}" ] || return 1
    _selected_port=$((_selected_port + 10))
    [ "$_selected_port" -le 58990 ] || _selected_port=50000
    [ "$_selected_port" != "$_proposed_port" ] || return 1
  done

  printf '%s\n' "$_selected_port"
}

# Each registered worktree keeps a random token in its own Git worktree
# directory, which follows it through `git worktree move` and is deleted with
# it. Prints this worktree's token, creating it when asked to.
workspace_worktree_token() {
  _token_git_dir=$(canonical_git_path "$(git rev-parse --git-dir 2>/dev/null)") || return 1
  _token_file="$_token_git_dir/workspace-owner-token"
  if [ ! -s "$_token_file" ] && [ "${1:-}" = create ]; then
    od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n' > "$_token_file.$$" || return 1
    mv "$_token_file.$$" "$_token_file" || return 1
  fi
  _token=$(cat "$_token_file" 2>/dev/null) || return 1
  [ -n "$_token" ] && printf '%s\n' "$_token"
}

# Worktree names that match in their first 40 characters, or differ only in
# characters sanitizing drops, share one identity. A second worktree must not
# take over, or tear down, the first one's record: they would share databases
# and ports, and archiving either would drop the other's databases. Succeeds,
# leaving the owner's path in _registered_owner, while this identity's record
# belongs to another worktree of this repository that still exists. The
# record's fifth line is the owner's token; records from older versions have
# none and are matched by their worktree path.
workspace_registered_to_other_worktree() {
  _owner_entry=$(workspace_registry_entry) || return 1
  [ -f "$_owner_entry" ] && [ ! -L "$_owner_entry" ] || return 1
  [ "$(sed -n '1p' "$_owner_entry")" = "$WORKSPACE_NAME" ] || return 1
  _owner_token=$(sed -n '5p' "$_owner_entry")
  if [ -n "$_owner_token" ]; then
    [ "$_owner_token" != "$(workspace_worktree_token)" ] || return 1
    for _owner_git_dir in "$WORKSPACE_GIT_COMMON_DIR"/worktrees/*; do
      [ "$(cat "$_owner_git_dir/workspace-owner-token" 2>/dev/null)" = "$_owner_token" ] || continue
      # Git keeps the path of the worktree's .git file here, updated on move.
      _owner_dot_git=$(sed -n '1p' "$_owner_git_dir/gitdir" 2>/dev/null)
      case "$_owner_dot_git" in
        "") return 1 ;;
        /*) ;;
        *) _owner_dot_git="$_owner_git_dir/$_owner_dot_git" ;;
      esac
      _registered_owner=$(cd "$(dirname "$_owner_dot_git")" 2>/dev/null && pwd -P) || return 1
      # The checkout's .git file must still point back to this directory.
      # Resolve that file itself: a caller's GIT_DIR would override a lookup
      # from the checkout.
      _owner_link=$(git rev-parse --resolve-git-dir "$_owner_dot_git" 2>/dev/null) || return 1
      [ "$(cd "$_owner_link" 2>/dev/null && pwd -P)" = "$(cd "$_owner_git_dir" && pwd -P)" ]
      return
    done
    return 1
  fi
  _registered_owner=$(sed -n '3p' "$_owner_entry")
  [ -n "$_registered_owner" ] && [ -d "$_registered_owner" ] || return 1
  _registered_owner=$(cd "$_registered_owner" && pwd -P) || return 1
  _owner_self=$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)
  [ "$_registered_owner" != "$(cd "$_owner_self" && pwd -P)" ] || return 1
  # A leftover directory at that path is no longer a worktree.
  _owner_top=$(cd "$_registered_owner" && canonical_git_path "$(git rev-parse --show-toplevel 2>/dev/null)") || return 1
  [ "$_owner_top" = "$_registered_owner" ] || return 1
  _owner_common=$(cd "$_registered_owner" && canonical_git_path "$(git rev-parse --git-common-dir 2>/dev/null)") || return 1
  [ "$_owner_common" = "$WORKSPACE_GIT_COMMON_DIR" ]
}

refuse_workspace_registered_to_other_worktree() {
  err "Workspace $WORKSPACE_NAME is already registered to another worktree: $_registered_owner"
  err "Names that match in their first 40 characters, or differ only in non-ASCII characters, share databases and ports. Rename this worktree, or archive the other one first."
}

register_workspace() {
  [ "${WORKSPACE_PROVIDER:-}" = "git" ] || return 0
  _registry_root=$(workspace_registry_root) || return 1
  _registry_entry=$(workspace_registry_entry) || return 1
  _registered_port="${1:-}"
  if [ -n "$_registered_port" ]; then
    _registered_port=$(validate_workspace_port_block "$_registered_port") || return 1
  fi
  _registered_worktree=$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)
  _registry_temp="$_registry_root/.record.$$"

  mkdir -p "$_registry_root" || return 1
  _registry_lock_was_owned=0
  if workspace_registry_lock_owned; then
    _registry_lock_was_owned=1
  else
    wait_for_workspace_registry_lock || return 1
  fi

  if workspace_registered_to_other_worktree; then
    refuse_workspace_registered_to_other_worktree
    [ "$_registry_lock_was_owned" -eq 1 ] || release_workspace_registry_lock
    return 1
  fi

  if [ -n "$_registered_port" ]; then
    if ! _registered_port=$(select_available_workspace_port "$_registered_port"); then
      [ "$_registry_lock_was_owned" -eq 1 ] || release_workspace_registry_lock
      return 1
    fi
  fi

  if ! _registered_token=$(workspace_worktree_token create) || ! {
    printf '%s\n' "$WORKSPACE_NAME"
    printf '%s\n' "$WORKSPACE_ROOT_PATH"
    printf '%s\n' "$_registered_worktree"
    printf '%s\n' "$_registered_port"
    printf '%s\n' "$_registered_token"
  } > "$_registry_temp"; then
    rm -f "$_registry_temp"
    [ "$_registry_lock_was_owned" -eq 1 ] || release_workspace_registry_lock
    return 1
  fi
  if ! mv "$_registry_temp" "$_registry_entry"; then
    rm -f "$_registry_temp"
    [ "$_registry_lock_was_owned" -eq 1 ] || release_workspace_registry_lock
    return 1
  fi
  [ "$_registry_lock_was_owned" -eq 1 ] || release_workspace_registry_lock
}

unregister_workspace() {
  [ "${WORKSPACE_PROVIDER:-}" = "git" ] || return 0
  if [ -n "${1:-}" ]; then
    _registry_root=$(workspace_registry_root) || return 1
    case "$1" in
      "$_registry_root"/*.record|"$_registry_root"/*.record.pruning.*) _registry_entry="$1" ;;
      *) return 1 ;;
    esac
  else
    _registry_entry=$(workspace_registry_entry) || return 1
  fi
  rm -f "$_registry_entry"
}

load_registered_workspace() {
  _loaded_registry_entry="$1"
  [ -f "$_loaded_registry_entry" ] && [ ! -L "$_loaded_registry_entry" ] || return 1

  WORKSPACE_NAME=$(sed -n '1p' "$_loaded_registry_entry")
  WORKSPACE_ROOT_PATH=$(sed -n '2p' "$_loaded_registry_entry")
  WORKSPACE_REGISTERED_PATH=$(sed -n '3p' "$_loaded_registry_entry")
  WORKSPACE_REGISTERED_PORT=$(sed -n '4p' "$_loaded_registry_entry")
  WORKSPACE_PROVIDER="git"
  WORKSPACE_GIT_COMMON_DIR=$(dirname "$(dirname "$(dirname "$_loaded_registry_entry")")")

  validate_workspace_identity "$WORKSPACE_NAME" "workspace registry identity" || return 1
  [ -d "$WORKSPACE_ROOT_PATH" ] || return 1
  [ -n "$WORKSPACE_REGISTERED_PATH" ] || return 1
  case "$WORKSPACE_REGISTERED_PORT" in
    ""|*[!0-9]*) return 1 ;;
  esac
}
