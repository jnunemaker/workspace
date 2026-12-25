#!/bin/sh
# Tests for linked-worktree registration and stale-resource pruning.

cd "$(dirname "$0")"
. ./test_helper.sh
. "$WORKSPACE_HOME/lib/registry.sh"

unset SUPERCONDUCTOR_ROOT_PATH SUPERCONDUCTOR_WORKSPACE_NAME SUPERCONDUCTOR_WORKSPACE_PATH 2>/dev/null || true
unset SUPERSET_ROOT_PATH SUPERSET_WORKSPACE_NAME CONDUCTOR_ROOT_PATH CONDUCTOR_WORKSPACE_NAME 2>/dev/null || true
unset WORKSPACE_PORT 2>/dev/null || true

git_root="$TEST_TMP/registry-root"
CODEX_HOME="$TEST_TMP/codex"
git_worktree="$CODEX_HOME/worktrees/registry-worktree"
mkdir -p "$git_root/bin" "$git_root/config" "$CODEX_HOME/worktrees"
printf 'development:\n  database: app_development\n' > "$git_root/config/database.yml"
git -C "$git_root" init -q
git -C "$git_root" config user.email "workspace-tests@example.com"
git -C "$git_root" config user.name "Workspace Tests"
printf 'root\n' > "$git_root/README.md"
git -C "$git_root" add README.md
git -C "$git_root" commit -qm "initial"
git -C "$git_root" worktree add -q --detach "$git_worktree"
git_root=$(cd "$git_root" && pwd -P)
git_worktree=$(cd "$git_worktree" && pwd -P)

cd "$git_worktree"
resolve_workspace
sanitize_workspace_name
registered_name="$WORKSPACE_NAME"
register_workspace "51230"
registry_entry="$git_root/.git/workspace/registry/$registered_name.record"

assert_true "git workspace registration created" [ -f "$registry_entry" ]
assert_equal "registered name recorded" "$registered_name" "$(sed -n '1p' "$registry_entry")"
assert_equal "registered root recorded" "$git_root" "$(sed -n '2p' "$registry_entry")"
assert_equal "registered worktree path recorded" "$git_worktree" "$(sed -n '3p' "$registry_entry")"
assert_equal "registered port recorded" "51230" "$(sed -n '4p' "$registry_entry")"
assert_equal "registered port accessor decodes record" "51230" "$(registered_workspace_port)"
assert_equal "git port derivation reuses registration" "51230" "$(derive_workspace_port 3000)"
WORKSPACE_PORT=51300
assert_equal "explicit port overrides Git registration" "51300" "$(derive_workspace_port 3000)"
unset WORKSPACE_PORT
load_registered_workspace "$registry_entry"
assert_equal "registered path accessor decodes record" "$git_worktree" "$WORKSPACE_REGISTERED_PATH"

# Explicit port blocks are user intent, so a second linked worktree must fail
# before sweeping or starting on a block already reserved by another worktree.
conflicting_worktree="$CODEX_HOME/worktrees/registry-conflict"
git -C "$git_root" worktree add -q --detach "$conflicting_worktree"
conflicting_worktree=$(cd "$conflicting_worktree" && pwd -P)
collision_bin="$TEST_TMP/collision-bin"
collision_sweep_log="$TEST_TMP/collision-sweep.log"
collision_run_log="$TEST_TMP/collision-run.log"
mkdir -p "$collision_bin" "$conflicting_worktree/bin"
cat > "$collision_bin/lsof" <<'EOF'
#!/bin/sh
printf 'swept\n' >> "$WORKSPACE_TEST_SWEEP_LOG"
exit 1
EOF
chmod +x "$collision_bin/lsof"
cat > "$conflicting_worktree/bin/foreman" <<'EOF'
#!/bin/sh
printf 'started\n' > "$WORKSPACE_TEST_RUN_LOG"
EOF
chmod +x "$conflicting_worktree/bin/foreman"

cd "$conflicting_worktree"
resolve_workspace
sanitize_workspace_name
conflicting_registry_entry="$git_root/.git/workspace/registry/$WORKSPACE_NAME.record"
assert_false "overlapping explicit port block aborts run" env PATH="$collision_bin:$PATH" WORKSPACE_PORT=51235 WORKSPACE_TEST_SWEEP_LOG="$collision_sweep_log" WORKSPACE_TEST_RUN_LOG="$collision_run_log" sh "$WORKSPACE_HOME/lib/run.sh" >/dev/null 2>&1
assert_false "explicit port collision creates no registration" [ -e "$conflicting_registry_entry" ]
assert_false "explicit port collision does not sweep ports" [ -e "$collision_sweep_log" ]
assert_false "explicit port collision does not start processes" [ -e "$collision_run_log" ]
assert_false "invalid explicit port block aborts run" env PATH="$collision_bin:$PATH" WORKSPACE_PORT=65535 WORKSPACE_TEST_SWEEP_LOG="$collision_sweep_log" WORKSPACE_TEST_RUN_LOG="$collision_run_log" sh "$WORKSPACE_HOME/lib/run.sh" >/dev/null 2>&1
assert_false "invalid explicit port creates no registration" [ -e "$conflicting_registry_entry" ]
assert_false "invalid explicit port does not sweep ports" [ -e "$collision_sweep_log" ]
assert_false "invalid explicit port does not start processes" [ -e "$collision_run_log" ]

cat > "$conflicting_worktree/bin/setup" <<'EOF'
#!/bin/sh
printf 'setup\n' >> "$WORKSPACE_TEST_BOOTSTRAP_LOG"
EOF
cat > "$conflicting_worktree/bin/rails" <<'EOF'
#!/bin/sh
printf 'rails:%s\n' "$*" >> "$WORKSPACE_TEST_BOOTSTRAP_LOG"
EOF
chmod +x "$conflicting_worktree/bin/setup" "$conflicting_worktree/bin/rails"
collision_bootstrap_log="$TEST_TMP/collision-bootstrap.log"
assert_false "overlapping explicit port block aborts bootstrap before setup" env WORKSPACE_PORT=51235 WORKSPACE_TEST_BOOTSTRAP_LOG="$collision_bootstrap_log" sh "$WORKSPACE_HOME/lib/bootstrap.sh" >/dev/null 2>&1
assert_false "bootstrap collision has no project side effects" [ -e "$collision_bootstrap_log" ]
assert_false "bootstrap collision writes no stable marker" [ -e .workspace ]
assert_false "invalid explicit port aborts bootstrap before setup" env WORKSPACE_PORT=65535 WORKSPACE_TEST_BOOTSTRAP_LOG="$collision_bootstrap_log" sh "$WORKSPACE_HOME/lib/bootstrap.sh" >/dev/null 2>&1
assert_false "invalid bootstrap port has no project side effects" [ -e "$collision_bootstrap_log" ]
assert_false "invalid bootstrap port writes no stable marker" [ -e .workspace ]

# Registration is published before project setup. If setup fails after creating
# resources, prune can still discover the removed worktree and clean them up.
cat > "$conflicting_worktree/bin/setup" <<'EOF'
#!/bin/sh
printf 'setup\n' >> "$WORKSPACE_TEST_BOOTSTRAP_LOG"
exit 42
EOF
chmod +x "$conflicting_worktree/bin/setup"
assert_false "failed Git bootstrap reports failure" env WORKSPACE_PORT=51400 WORKSPACE_TEST_BOOTSTRAP_LOG="$collision_bootstrap_log" sh "$WORKSPACE_HOME/lib/bootstrap.sh" >/dev/null 2>&1
assert_true "failed Git bootstrap publishes its cleanup record before setup" [ -f "$conflicting_registry_entry" ]
assert_equal "failed Git bootstrap records its reserved port" "51400" "$(sed -n '4p' "$conflicting_registry_entry")"
assert_true "failed Git bootstrap reached project setup" [ -e "$collision_bootstrap_log" ]
assert_false "failed Git bootstrap does not write a stable marker" [ -e .workspace ]
unregister_workspace
rm -f "$collision_bootstrap_log"

# Git cleanup registration is the hard boundary before any project environment
# code. A failing sourced hook may have created resources, so prune must already
# have the authoritative record needed to recover them.
cat > "$conflicting_worktree/bin/workspace-environment-hook" <<'EOF'
printf 'environment\n' >> "$WORKSPACE_TEST_BOOTSTRAP_LOG"
WORKSPACE_GIT_COMMON_DIR=/wrong/hook/git-common-dir
set +e
return 43
EOF
assert_false "failing Git environment hook reports bootstrap failure" env WORKSPACE_PORT=51410 WORKSPACE_TEST_BOOTSTRAP_LOG="$collision_bootstrap_log" sh "$WORKSPACE_HOME/lib/bootstrap.sh" >/dev/null 2>&1
assert_true "failing environment hook runs after cleanup registration" [ -f "$conflicting_registry_entry" ]
assert_equal "failed environment hook retains its reserved cleanup port" "51410" "$(sed -n '4p' "$conflicting_registry_entry")"
assert_equal "failing environment hook runs before project setup" "environment" "$(cat "$collision_bootstrap_log")"
assert_false "failed environment hook does not write a stable marker" [ -e .workspace ]
assert_false "failed environment hook restores state before releasing registry lock" [ -e "$git_root/.git/workspace/prune.lock" ]
unregister_workspace
rm -f "$collision_bootstrap_log" bin/workspace-environment-hook

publication_bin="$TEST_TMP/publication-bin"
publication_sweep_log="$TEST_TMP/publication-sweep.log"
publication_run_log="$TEST_TMP/publication-run.log"
mkdir -p "$publication_bin"
cat > "$publication_bin/mv" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$publication_bin/mv"
assert_false "registry publication failure aborts run" env PATH="$publication_bin:$collision_bin:$PATH" WORKSPACE_PORT=51400 WORKSPACE_TEST_SWEEP_LOG="$publication_sweep_log" WORKSPACE_TEST_RUN_LOG="$publication_run_log" sh "$WORKSPACE_HOME/lib/run.sh" >/dev/null 2>&1
assert_false "publication failure does not sweep ports" [ -e "$publication_sweep_log" ]
assert_false "publication failure does not start processes" [ -e "$publication_run_log" ]
assert_equal "publication failure cleans temporary records" "" "$(find "$git_root/.git/workspace/registry" -maxdepth 1 -name '.record.*' -print)"
assert_false "registry publication failure aborts bootstrap before setup" env PATH="$publication_bin:$PATH" WORKSPACE_PORT=51400 WORKSPACE_TEST_BOOTSTRAP_LOG="$collision_bootstrap_log" sh "$WORKSPACE_HOME/lib/bootstrap.sh" >/dev/null 2>&1
assert_false "bootstrap publication failure has no project side effects" [ -e "$collision_bootstrap_log" ]
assert_false "bootstrap publication failure writes no stable marker" [ -e .workspace ]

cd "$git_worktree"
resolve_workspace
sanitize_workspace_name
WORKSPACE_NAME="$registered_name"

WORKSPACE_NAME="feature/foo"
punctuation_registry_entry=$(workspace_registry_entry)
register_workspace "51260"
assert_true "punctuation identity is registered with an opaque record key" [ -f "$punctuation_registry_entry" ]
assert_equal "punctuation identity remains exact in its record" "feature/foo" "$(sed -n '1p' "$punctuation_registry_entry")"
assert_equal "punctuation identity reuses its registered port" "51260" "$(registered_workspace_port)"
unregister_workspace
assert_false "punctuation identity unregisters its opaque record" [ -e "$punctuation_registry_entry" ]

# Legacy opaque records used identity-<hash>, which is also a valid literal
# identity. Preserve the old record while placing the literal identity in a
# disjoint filename namespace.
unsafe_registry_name="feature/collision"
unsafe_registry_hash=$(printf '%s' "$unsafe_registry_name" | git hash-object --stdin)
legacy_unsafe_entry="$git_root/.git/workspace/registry/identity-$unsafe_registry_hash.record"
printf '%s\n%s\n%s\n%s\n' "$unsafe_registry_name" "$git_root" "$git_worktree" "51260" > "$legacy_unsafe_entry"
WORKSPACE_NAME="identity-$unsafe_registry_hash"
literal_collision_entry=$(workspace_registry_entry)
register_workspace "51270"
assert_true "literal identity gets a disjoint record from legacy encoded identity" [ "$literal_collision_entry" != "$legacy_unsafe_entry" ]
assert_true "literal identity registration preserves the legacy encoded record" [ -f "$legacy_unsafe_entry" ]
assert_equal "literal collision record retains its exact identity" "$WORKSPACE_NAME" "$(sed -n '1p' "$literal_collision_entry")"
unregister_workspace
assert_true "unregistering literal identity preserves legacy encoded identity" [ -f "$legacy_unsafe_entry" ]
WORKSPACE_NAME="$unsafe_registry_name"
assert_equal "unsafe identity still resolves its legacy record" "$legacy_unsafe_entry" "$(workspace_registry_entry)"
rm "$legacy_unsafe_entry"

# The reverse occupation order also stays disjoint: a literal safe record may
# already own the old identity-<hash> path before the unsafe identity arrives.
WORKSPACE_NAME="identity-$unsafe_registry_hash"
literal_first_entry=$(workspace_registry_entry)
register_workspace "51270"
WORKSPACE_NAME="$unsafe_registry_name"
unsafe_second_entry=$(workspace_registry_entry)
register_workspace "51280"
assert_true "unsafe identity avoids an existing literal legacy-style path" [ "$unsafe_second_entry" != "$literal_first_entry" ]
assert_equal "literal-first record keeps its identity" "identity-$unsafe_registry_hash" "$(sed -n '1p' "$literal_first_entry")"
assert_equal "unsafe second record keeps its identity" "$unsafe_registry_name" "$(sed -n '1p' "$unsafe_second_entry")"
unregister_workspace
assert_true "unregistering unsafe identity preserves literal-first record" [ -f "$literal_first_entry" ]
WORKSPACE_NAME="identity-$unsafe_registry_hash"
unregister_workspace
WORKSPACE_NAME="$registered_name"

default_record="$git_root/.git/workspace/registry/default.record"
printf 'default\n%s\n%s\n51290\n' "$git_root" "$git_worktree" > "$default_record"
assert_false "registry rejects reserved default workspace identity" load_registered_workspace "$default_record"
rm "$default_record"

WORKSPACE_NAME="default"
assert_false "registry entry path rejects reserved default identity" workspace_registry_entry
WORKSPACE_NAME="$registered_name"

WORKSPACE_NAME="second-worktree"
register_workspace "51235"
second_registry_entry="$git_root/.git/workspace/registry/second-worktree.record"
assert_equal "automatic registration avoids an overlapping port block" "51245" "$(sed -n '4p' "$second_registry_entry")"
unregister_workspace
WORKSPACE_NAME="$registered_name"

WORKSPACE_NAME="top-range-owner"
register_workspace "58990"
top_range_entry="$git_root/.git/workspace/registry/top-range-owner.record"
WORKSPACE_NAME="wrapped-range-candidate"
register_workspace "58990"
wrapped_range_entry="$git_root/.git/workspace/registry/wrapped-range-candidate.record"
assert_equal "automatic allocation wraps high-range conflicts to 50000" "50000" "$(sed -n '4p' "$wrapped_range_entry")"
unregister_workspace
WORKSPACE_NAME="top-range-owner"
unregister_workspace
WORKSPACE_NAME="$registered_name"

claimed_entry="$registry_entry.pruning-test"
mv "$registry_entry" "$claimed_entry"
register_workspace "51230"
unregister_workspace "$claimed_entry"
assert_true "unregistering a claim preserves republished record" [ -f "$registry_entry" ]

cd "$git_root"
nonregular_target="$TEST_TMP/nonregular-record-target"
nonregular_entry="$git_root/.git/workspace/registry/nonregular.record"
printf 'nonregular\n%s\n%s\n51280\n' "$git_root" "$TEST_TMP/removed-nonregular-worktree" > "$nonregular_target"
ln -s "$nonregular_target" "$nonregular_entry"
sh "$WORKSPACE_HOME/lib/prune.sh" --quiet
assert_true "live registered worktree is preserved" [ -f "$registry_entry" ]
assert_true "prune leaves non-regular registry records untouched" [ -L "$nonregular_entry" ]
rm "$nonregular_entry"

orphaned_claim="$registry_entry.pruning.99999999"
mv "$registry_entry" "$orphaned_claim"
sh "$WORKSPACE_HOME/lib/prune.sh" --quiet
assert_true "orphaned claim is restored and preserved" [ -f "$registry_entry" ]
assert_false "orphaned claim is removed" [ -f "$orphaned_claim" ]

# `workspace run` must publish a reservation even when bootstrap has not done
# so yet, before it sweeps any ports.
rm "$registry_entry"
run_fake_bin="$TEST_TMP/run-bin"
run_log="$TEST_TMP/run.log"
mkdir -p "$run_fake_bin" "$git_worktree/bin"
cat > "$run_fake_bin/lsof" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$run_fake_bin/lsof"
cat > "$git_worktree/bin/foreman" <<'EOF'
#!/bin/sh
{
  printf 'BASE_PORT=%s\n' "$BASE_PORT"
  printf 'PORT=%s\n' "$PORT"
  printf 'HTTPS_PORT=%s\n' "$HTTPS_PORT"
  printf 'RAILS_PORT=%s\n' "$RAILS_PORT"
  printf 'CADDY_ADMIN_PORT=%s\n' "$CADDY_ADMIN_PORT"
  printf 'VITE_RUBY_PORT=%s\n' "$VITE_RUBY_PORT"
} > "$WORKSPACE_TEST_RUN_LOG"
EOF
cat > "$git_worktree/bin/workspace-environment-hook" <<'EOF'
BASE_PORT=3000
PORT=3000
HTTPS_PORT=3000
RAILS_PORT=3001
CADDY_ADMIN_PORT=3002
VITE_RUBY_PORT=3003
export BASE_PORT PORT HTTPS_PORT RAILS_PORT CADDY_ADMIN_PORT VITE_RUBY_PORT
EOF
cat > "$git_worktree/Procfile.dev" <<'EOF'
caddy: caddy run
vite: bin/vite dev
EOF
chmod +x "$git_worktree/bin/foreman"
cd "$git_worktree"
PATH="$run_fake_bin:$PATH" CODEX_HOME="$CODEX_HOME" CONDUCTOR_PORT=51230 WORKSPACE_TEST_RUN_LOG="$run_log" sh "$WORKSPACE_HOME/lib/run.sh"
assert_true "run registers an unbootstrapped Git worktree" [ -f "$registry_entry" ]
assert_equal "run recomputes authoritative ports after the environment hook" "BASE_PORT=51230
PORT=51230
HTTPS_PORT=51230
RAILS_PORT=51231
CADDY_ADMIN_PORT=51232
VITE_RUBY_PORT=51233" "$(cat "$run_log")"

# Manual Git archive keeps the record when Rails reports a database failure,
# allowing prune or a later archive to retry.
mkdir -p config
printf 'development:\n  database: app_development\n' > config/database.yml
cat > .env <<'EOF'
DATABASE_URL=postgres://wrong-partial.example.test/wrong
false
EOF
assert_false "manual archive stops on dotenv failure" env PATH="$run_fake_bin:$PATH" CODEX_HOME="$CODEX_HOME" sh "$WORKSPACE_HOME/lib/archive.sh" >/dev/null 2>&1
assert_true "dotenv archive failure preserves registry" [ -f "$registry_entry" ]
assert_false "dotenv archive failure releases registry lock" [ -e "$git_root/.git/workspace/prune.lock" ]
rm .env
cat > bin/rails <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x bin/rails
assert_false "manual archive reports database failures" env PATH="$run_fake_bin:$PATH" CODEX_HOME="$CODEX_HOME" sh "$WORKSPACE_HOME/lib/archive.sh"
assert_true "manual archive failure preserves registry" [ -f "$registry_entry" ]
cd "$git_root"

# A malformed limit must fail before acquiring a lock or entering the wait.
for limit in abc 2.5 -1 999999999999999999999; do
  lock_limit_output="$TEST_TMP/registry-lock-limit.out"
  assert_false "registry rejects an invalid attempt limit" \
    env WORKSPACE_REGISTRY_LOCK_ATTEMPTS="$limit" sh -c '
      . "$1/lib/common.sh"
      . "$1/lib/registry.sh"
      WORKSPACE_GIT_COMMON_DIR="$2"
      wait_for_workspace_registry_lock 2>"$3" || exit 1
      release_workspace_registry_lock
    ' sh "$WORKSPACE_HOME" "$WORKSPACE_GIT_COMMON_DIR" "$lock_limit_output"
  assert_true "invalid attempt limit names the setting" \
    grep -q 'WORKSPACE_REGISTRY_LOCK_ATTEMPTS must be a non-negative integer' "$lock_limit_output"
  assert_false "invalid attempt limit leaves no lock" [ -L "$WORKSPACE_GIT_COMMON_DIR/workspace/prune.lock" ]
done

# Lock files created by older workspace versions are recovered after their
# owner exits, preserving upgrade compatibility.
mkdir "$git_root/.git/workspace/prune.lock"
printf '%s\n' "99999999" > "$git_root/.git/workspace/prune.lock/pid"
WORKSPACE_REGISTRY_LOCK_ATTEMPTS=1
export WORKSPACE_REGISTRY_LOCK_ATTEMPTS
assert_true "dead legacy lock is upgraded" wait_for_workspace_registry_lock
assert_true "upgraded lock publishes owner atomically" [ "$(readlink "$git_root/.git/workspace/prune.lock")" = "$$" ]
release_workspace_registry_lock
unset WORKSPACE_REGISTRY_LOCK_ATTEMPTS

# Only one waiter may remove a dead owner's lock. uutils mkdir 0.10 (Ubuntu
# 26.04) can report success to the loser of a simultaneous mkdir, so this
# stand-in reports success for an existing directory, as that loser sees it.
race_mkdir_bin="$TEST_TMP/race-mkdir-bin"
mkdir -p "$race_mkdir_bin"
cat > "$race_mkdir_bin/mkdir" <<'EOF'
#!/bin/sh
for _mkdir_target in "$@"; do :; done
"$WORKSPACE_TEST_REAL_MKDIR" "$@" 2>/dev/null || [ -d "$_mkdir_target" ]
EOF
chmod +x "$race_mkdir_bin/mkdir"
registry_lock="$git_root/.git/workspace/prune.lock"
WORKSPACE_TEST_REAL_MKDIR=$(command -v mkdir)
export WORKSPACE_TEST_REAL_MKDIR
acquire_with_race_mkdir() (
  PATH="$race_mkdir_bin:$PATH"
  acquire_workspace_registry_lock
)

ln -s 99999999 "$registry_lock"
mkdir "$registry_lock.reaper"
assert_false "an older version's reaper keeps other waiters out" acquire_with_race_mkdir
assert_equal "dead owner's lock stays with the reaper" "99999999" "$(readlink "$registry_lock")"
rmdir "$registry_lock.reaper"

: > "$registry_lock.reaper"
assert_false "a held reaper keeps other waiters out" acquire_with_race_mkdir
assert_equal "held reaper leaves the dead owner's lock" "99999999" "$(readlink "$registry_lock")"

# An abandoned reaper, file or older directory, is cleared after a minute.
for abandoned_kind in file directory; do
  if [ "$abandoned_kind" = directory ]; then
    mkdir "$registry_lock.reaper"
  fi
  touch -t 202001010000 "$registry_lock.reaper"
  assert_false "abandoned $abandoned_kind reaper is not reaped through" acquire_with_race_mkdir
  assert_false "abandoned $abandoned_kind reaper is cleared" [ -e "$registry_lock.reaper" ]
done
assert_true "dead owner's lock is recovered once the reaper is free" acquire_with_race_mkdir
assert_equal "recovered lock names its new owner" "$$" "$(readlink "$registry_lock")"
assert_false "recovery leaves no reaper behind" [ -e "$registry_lock.reaper" ]
release_workspace_registry_lock
# Leave no lock or reaper for later tests, even when these assertions fail.
rm -f "$registry_lock" "$registry_lock.reaper" 2>/dev/null
rmdir "$registry_lock.reaper" 2>/dev/null || true

sleep 30 &
other_lock_owner=$!
ln -s "$other_lock_owner" "$git_root/.git/workspace/prune.lock"
WORKSPACE_REGISTRY_LOCK_ATTEMPTS=1
export WORKSPACE_REGISTRY_LOCK_ATTEMPTS
assert_false "registration cannot publish while prune owns lock" register_workspace "59990"
unset WORKSPACE_REGISTRY_LOCK_ATTEMPTS
assert_equal "blocked registration leaves record unchanged" "51230" "$(sed -n '4p' "$registry_entry")"
kill "$other_lock_owner"
wait "$other_lock_owner" 2>/dev/null || true
rm "$git_root/.git/workspace/prune.lock"

# An explicit prune waits for a busy lock like the other lifecycle commands,
# and says so when it gives up. The automatic --quiet and deferred prunes still
# take only a free lock.
sleep 300 &
other_lock_owner=$!
ln -s "$other_lock_owner" "$git_root/.git/workspace/prune.lock"
busy_prune_output=$(cd "$git_root" && WORKSPACE_REGISTRY_LOCK_ATTEMPTS=2 sh "$WORKSPACE_HOME/lib/prune.sh" 2>&1)
busy_prune_status=$?
assert_equal "explicit prune fails while the lock stays busy" "1" "$busy_prune_status"
assert_true "explicit prune says the lifecycle is busy" grep -q 'busy' <<EOF
$busy_prune_output
EOF
(cd "$git_root" && WORKSPACE_REGISTRY_LOCK_ATTEMPTS=2 sh "$WORKSPACE_HOME/lib/prune.sh" --quiet >/dev/null 2>&1)
assert_equal "automatic prune still skips a busy lock" "0" "$?"
assert_equal "busy lock keeps its owner" "$other_lock_owner" "$(readlink "$git_root/.git/workspace/prune.lock")"
stale_claim="$registry_entry.pruning.99999999"
: > "$stale_claim"
deferred_prune_log="$TEST_TMP/deferred-prune.log"
(cd "$TEST_TMP" && WORKSPACE_REGISTRY_LOCK_ATTEMPTS=100 sh "$WORKSPACE_HOME/lib/prune.sh" --after-delay "$git_root" >"$deferred_prune_log" 2>&1)
assert_equal "deferred worker skips a busy lock" "0" "$?"
assert_false "deferred worker does not retry a busy lock" grep -q 'Waiting for workspace lock' "$deferred_prune_log"
assert_true "deferred worker leaves cleanup to the lock owner" [ -e "$stale_claim" ]
assert_equal "deferred worker leaves the lock owner" "$other_lock_owner" "$(readlink "$git_root/.git/workspace/prune.lock")"
waiting_prune_log="$TEST_TMP/waiting-prune.log"
(cd "$git_root" && WORKSPACE_REGISTRY_LOCK_ATTEMPTS=600 sh "$WORKSPACE_HOME/lib/prune.sh" >/dev/null 2>"$waiting_prune_log") &
waiting_prune=$!
for _ in $(seq 1 300); do
  grep -q 'Waiting for workspace lock' "$waiting_prune_log" 2>/dev/null && break
  sleep 0.1
done
assert_true "explicit prune retries a busy lock" grep -q 'Waiting for workspace lock' "$waiting_prune_log"
rm "$git_root/.git/workspace/prune.lock"
kill "$other_lock_owner"
wait "$other_lock_owner" 2>/dev/null || true
wait "$waiting_prune"
assert_equal "waiting explicit prune runs once the lock is released" "0" "$?"
assert_false "waiting explicit prune does its cleanup" [ -e "$stale_claim" ]
assert_false "explicit prune releases the lock" [ -L "$git_root/.git/workspace/prune.lock" ]

# A run left waiting after its worktree is deleted must give up instead of
# polling a lock it can no longer use for as long as the owner stays alive.
sleep 300 &
other_lock_owner=$!
ln -s "$other_lock_owner" "$git_root/.git/workspace/prune.lock"
removed_checkout="$TEST_TMP/removed-checkout"
mkdir -p "$removed_checkout"
removed_wait_started=$(date +%s)
assert_false "lock wait stops once its checkout is removed" sh -c '
  . "$1/lib/common.sh"
  . "$1/lib/registry.sh"
  WORKSPACE_GIT_COMMON_DIR="$2"
  cd "$3"
  rmdir "$3"
  WORKSPACE_REGISTRY_LOCK_ATTEMPTS=300 wait_for_workspace_registry_lock
' sh "$WORKSPACE_HOME" "$WORKSPACE_GIT_COMMON_DIR" "$removed_checkout"
assert_true "removed checkout lock wait returns promptly" [ $(( $(date +%s) - removed_wait_started )) -lt 5 ]

kill "$other_lock_owner"
wait "$other_lock_owner" 2>/dev/null || true
rm "$git_root/.git/workspace/prune.lock"

# Help must return before Git discovery, registry locking, or stale cleanup.
prune_help_bin="$TEST_TMP/prune-help-bin"
prune_help_git_log="$TEST_TMP/prune-help-git.log"
prune_help_lsof_log="$TEST_TMP/prune-help-lsof.log"
prune_help_archive_hook_log="$TEST_TMP/prune-help-archive-hook.log"
prune_help_rails_log="$TEST_TMP/prune-help-rails.log"
prune_help_deferred_log="$TEST_TMP/prune-help-deferred.log"
prune_help_real_git=$(command -v git)
mkdir -p "$prune_help_bin"
cat > "$prune_help_bin/git" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "-C" ] && [ "${2:-}" = "$WORKSPACE_HOME" ] && [ "${3:-}" = "log" ]; then
  exec "$WORKSPACE_TEST_REAL_GIT" "$@"
fi
printf '%s\n' "$*" >> "$WORKSPACE_TEST_GIT_DISCOVERY_LOG"
exec "$WORKSPACE_TEST_REAL_GIT" "$@"
EOF
cat > "$prune_help_bin/lsof" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$WORKSPACE_TEST_LSOF_LOG"
exit 1
EOF
cat > "$prune_help_bin/nohup" <<'EOF'
#!/bin/sh
printf 'deferred\n' >> "$WORKSPACE_TEST_DEFERRED_LOG"
exit 0
EOF
cat > bin/rails <<'EOF'
#!/bin/sh
[ "$1" = runner ] && { echo workspace-suffix-checked; exit 0; }
printf '%s:%s:%s\n' "$RAILS_ENV" "$WORKSPACE_DB_SUFFIX" "$*" >> "$WORKSPACE_TEST_PRUNE_LOG"
EOF
cat > bin/workspace-archive-hook <<'EOF'
#!/bin/sh
printf 'archive-hook\n' >> "$WORKSPACE_TEST_ARCHIVE_HOOK_LOG"
EOF
chmod +x "$prune_help_bin/git" "$prune_help_bin/lsof" "$prune_help_bin/nohup" bin/rails bin/workspace-archive-hook

prune_help_expected="$TEST_TMP/prune-help.expected"
cat > "$prune_help_expected" <<'EOF'
Usage: workspace prune [--deferred]

Cleans up ports and databases recorded for Git worktrees that no longer exist.
Live Git worktrees are left alone.

Options:
  --deferred  Wait briefly so Git can finish removing the worktree
EOF
cp "$registry_entry" "$TEST_TMP/prune-help-live-record.expected"
prune_help_first_output=""
for help_case in long short; do
  case "$help_case" in
    long) help_flag="--help" ;;
    short) help_flag="-h" ;;
  esac
  prune_help_entry="$git_root/.git/workspace/registry/prune-help-$help_case.record"
  printf 'prune-help-%s\n%s\n%s\n51550\n' "$help_case" "$git_root" "$TEST_TMP/removed-prune-help-$help_case" > "$prune_help_entry"
  cp "$prune_help_entry" "$TEST_TMP/prune-help-$help_case.record.expected"
  : > "$prune_help_git_log"
  : > "$prune_help_lsof_log"
  : > "$prune_help_archive_hook_log"
  : > "$prune_help_rails_log"
  : > "$prune_help_deferred_log"
  help_output="$TEST_TMP/prune-help-$help_case.out"
  help_error="$TEST_TMP/prune-help-$help_case.err"

  env PATH="$prune_help_bin:/usr/bin:/bin" WORKSPACE_HOME="$WORKSPACE_HOME" \
    WORKSPACE_TEST_REAL_GIT="$prune_help_real_git" \
    WORKSPACE_TEST_GIT_DISCOVERY_LOG="$prune_help_git_log" \
    WORKSPACE_TEST_LSOF_LOG="$prune_help_lsof_log" \
    WORKSPACE_TEST_ARCHIVE_HOOK_LOG="$prune_help_archive_hook_log" \
    WORKSPACE_TEST_PRUNE_LOG="$prune_help_rails_log" \
    WORKSPACE_TEST_DEFERRED_LOG="$prune_help_deferred_log" \
    "$WORKSPACE_HOME/bin/workspace" prune "$help_flag" >"$help_output" 2>"$help_error"
  help_status=$?

  assert_equal "prune $help_flag exits successfully" "0" "$help_status"
  assert_true "prune $help_flag prints exact help" cmp -s "$prune_help_expected" "$help_output"
  assert_true "prune $help_flag writes nothing to stderr" [ ! -s "$help_error" ]
  assert_false "prune $help_flag has no ANSI styling" grep -q "$(printf '\033')" "$help_output"
  assert_equal "prune $help_flag skips workspace discovery" "" "$(cat "$prune_help_git_log")"
  assert_true "prune $help_flag preserves stale record" cmp -s "$TEST_TMP/prune-help-$help_case.record.expected" "$prune_help_entry"
  assert_true "prune $help_flag preserves live record" cmp -s "$TEST_TMP/prune-help-live-record.expected" "$registry_entry"
  assert_false "prune $help_flag creates no lock" [ -e "$git_root/.git/workspace/prune.lock" ]
  assert_equal "prune $help_flag skips archive hook" "" "$(cat "$prune_help_archive_hook_log")"
  assert_equal "prune $help_flag skips port inspection" "" "$(cat "$prune_help_lsof_log")"
  assert_equal "prune $help_flag skips database cleanup" "" "$(cat "$prune_help_rails_log")"
  assert_equal "prune $help_flag schedules no deferred cleanup" "" "$(cat "$prune_help_deferred_log")"

  if [ -z "$prune_help_first_output" ]; then
    prune_help_first_output="$help_output"
  else
    assert_true "prune help flags print identical output" cmp -s "$prune_help_first_output" "$help_output"
  fi
  rm -f "$prune_help_entry"
done

# A later help flag must not override prune's first-position mode.
: > "$prune_help_git_log"
mixed_help_output="$TEST_TMP/prune-mixed-help.out"
mixed_help_error="$TEST_TMP/prune-mixed-help.err"
env PATH="$prune_help_bin:/usr/bin:/bin" WORKSPACE_HOME="$WORKSPACE_HOME" \
  WORKSPACE_TEST_REAL_GIT="$prune_help_real_git" \
  WORKSPACE_TEST_GIT_DISCOVERY_LOG="$prune_help_git_log" \
  WORKSPACE_TEST_DEFERRED_LOG="$prune_help_deferred_log" \
  "$WORKSPACE_HOME/bin/workspace" prune --deferred --help >"$mixed_help_output" 2>"$mixed_help_error"
mixed_help_status=$?
assert_equal "prune later help flag preserves deferred status" "0" "$mixed_help_status"
assert_true "prune later help flag preserves workspace discovery" [ -s "$prune_help_git_log" ]
assert_true "prune later help flag prints no help" [ ! -s "$mixed_help_output" ]
assert_true "prune later help flag writes nothing to stderr" [ ! -s "$mixed_help_error" ]

# Removing the Git worktree makes the registry entry stale. Prune must clean
# the isolated databases from the surviving root checkout, then unregister it.
git worktree remove -f "$git_worktree"
prune_log="$TEST_TMP/prune.log"
fake_bin="$TEST_TMP/bin"
mkdir -p "$fake_bin"
cat > "$fake_bin/lsof" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$WORKSPACE_TEST_LSOF_LOG"
exit 1
EOF
chmod +x "$fake_bin/lsof"
lsof_log="$TEST_TMP/lsof.log"
cat > bin/rails <<'EOF'
#!/bin/sh
[ "$1" = runner ] && { echo workspace-suffix-checked; exit 0; }
printf '%s:%s:%s\n' "$RAILS_ENV" "$WORKSPACE_DB_SUFFIX" "$*" >> "$WORKSPACE_TEST_PRUNE_LOG"
[ -n "${WORKSPACE_TEST_DB_DROP_FAIL:-}" ] && exit 1
exit 0
EOF
chmod +x bin/rails
archive_hook_log="$TEST_TMP/archive-hook.log"
cat > bin/workspace-archive-hook <<'EOF'
#!/bin/sh
printf '%s:%s\n' "$(pwd -P)" "$WORKSPACE_DB_SUFFIX" >> "$WORKSPACE_TEST_ARCHIVE_HOOK_LOG"
EOF
cat > bin/workspace-environment-hook <<'EOF'
if [ -n "${WORKSPACE_TEST_REPLACE_REGISTERED_PORT:-}" ]; then
  WORKSPACE_REGISTERED_PORT="$WORKSPACE_TEST_REPLACE_REGISTERED_PORT"
  export WORKSPACE_REGISTERED_PORT
fi
EOF
chmod +x bin/workspace-archive-hook

invalid_port_entry="$git_root/.git/workspace/registry/invalid-port.record"
invalid_port_lsof_log="$TEST_TMP/invalid-port-lsof.log"
printf 'invalid-port\n%s\n%s\n65535\n' "$git_root" "$TEST_TMP/removed-invalid-port-worktree" > "$invalid_port_entry"
PATH="$fake_bin:$PATH" WORKSPACE_TEST_LSOF_LOG="$invalid_port_lsof_log" WORKSPACE_TEST_ARCHIVE_HOOK_LOG="$archive_hook_log" WORKSPACE_TEST_PRUNE_LOG="$prune_log" sh "$WORKSPACE_HOME/lib/archive.sh" --registry-entry "$invalid_port_entry" >/dev/null 2>&1
assert_false "invalid registered port is not swept during archive" [ -e "$invalid_port_lsof_log" ]
assert_false "successful archive removes an invalid-port registry record" [ -e "$invalid_port_entry" ]
assert_true "invalid registered port does not prevent database cleanup" grep -q '^development:_invalid-port:db:drop$' "$prune_log"

ln -s "$$" "$git_root/.git/workspace/prune.lock"
PATH="$fake_bin:$PATH" WORKSPACE_REGISTRY_LOCK_ATTEMPTS=1 WORKSPACE_TEST_PRUNE_LOG="$prune_log" sh "$WORKSPACE_HOME/lib/prune.sh" 2>/dev/null
assert_true "overlapping prune leaves registry to lock owner" [ -f "$registry_entry" ]
rm "$git_root/.git/workspace/prune.lock"

# A failed authoritative Git query must leave the record untouched.
fake_git_bin="$TEST_TMP/git-bin"
mkdir -p "$fake_git_bin"
cat > "$fake_git_bin/git" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "-C" ] && [ "${3:-}" = "worktree" ] && [ "${4:-}" = "list" ]; then
  exit 1
fi
exec "$WORKSPACE_TEST_REAL_GIT" "$@"
EOF
chmod +x "$fake_git_bin/git"
WORKSPACE_TEST_REAL_GIT=$(command -v git) PATH="$fake_git_bin:$PATH" sh "$WORKSPACE_HOME/lib/prune.sh" --quiet
assert_true "Git query failure preserves registry" [ -f "$registry_entry" ]

ln -s "99999999" "$git_root/.git/workspace/prune.lock"
PATH="$fake_bin:$PATH" WORKSPACE_TEST_LSOF_LOG="$lsof_log" WORKSPACE_TEST_ARCHIVE_HOOK_LOG="$archive_hook_log" WORKSPACE_TEST_DB_DROP_FAIL=1 WORKSPACE_TEST_PRUNE_LOG="$prune_log" WORKSPACE_TEST_REPLACE_REGISTERED_PORT=53000 sh "$WORKSPACE_HOME/lib/prune.sh"

assert_true "failed database cleanup preserves registry" [ -f "$registry_entry" ]
assert_false "stale prune lock recovered" [ -L "$git_root/.git/workspace/prune.lock" ]

PATH="$fake_bin:$PATH" WORKSPACE_TEST_LSOF_LOG="$lsof_log" WORKSPACE_TEST_ARCHIVE_HOOK_LOG="$archive_hook_log" WORKSPACE_TEST_PRUNE_LOG="$prune_log" WORKSPACE_TEST_REPLACE_REGISTERED_PORT=53000 sh "$WORKSPACE_HOME/lib/prune.sh"

assert_false "stale registry entry removed" [ -f "$registry_entry" ]
assert_true "prune drops development database" grep -q "development:_${registered_name}:db:drop" "$prune_log"
assert_true "prune drops test database" grep -q "test:_${registered_name}:db:drop" "$prune_log"
assert_true "port sweep uses isolated lsof stub" [ "$(wc -l < "$lsof_log" | tr -d ' ')" -eq 20 ]
assert_equal "stale prune keeps the claimed registry port despite environment hook replacement" "2" "$(grep -c -- '-ti :51230' "$lsof_log")"
assert_equal "stale prune sweeps the end of the claimed registry block" "2" "$(grep -c -- '-ti :51239' "$lsof_log")"
assert_false "stale prune never sweeps the hook-supplied port" grep -q -- '-ti :53000' "$lsof_log"
assert_true "archive hook runs from surviving root" grep -q "^${git_root}:_${registered_name}$" "$archive_hook_log"

# `git worktree move` keeps a worktree's identity, and so its databases, but
# leaves its registered path behind. Prune must keep it whether the identity is
# Git's worktree ID (sanitized here: the ID has a dot) or a moved marker. A
# worktree whose identity hook decides (no marker yet) is unknown to prune,
# which never runs another checkout's hook, so prune keeps every record.
moved_worktree="$TEST_TMP/moved.worktree"
marked_worktree="$TEST_TMP/marked-worktree"
hooked_worktree="$TEST_TMP/hooked-worktree"
for new_worktree in "$moved_worktree" "$marked_worktree" "$hooked_worktree"; do
  git -C "$git_root" worktree add -q --detach "$new_worktree"
done
moved_worktree=$(cd "$moved_worktree" && pwd -P)
marked_worktree=$(cd "$marked_worktree" && pwd -P)
hooked_worktree=$(cd "$hooked_worktree" && pwd -P)
printf 'marked-identity\n' > "$marked_worktree/.workspace"
mkdir -p "$hooked_worktree/bin"
identity_hook_log="$TEST_TMP/identity-hook.log"
cat > "$hooked_worktree/bin/workspace-identity-hook" <<'EOF'
#!/bin/sh
[ -z "${WORKSPACE_TEST_IDENTITY_HOOK_LOG:-}" ] || echo ran >> "$WORKSPACE_TEST_IDENTITY_HOOK_LOG"
echo hooked-identity
EOF
chmod +x "$hooked_worktree/bin/workspace-identity-hook"
new_port=51600
for new_worktree in "$moved_worktree" "$marked_worktree" "$hooked_worktree"; do
  (cd "$new_worktree" && resolve_workspace && sanitize_workspace_name && resolve_workspace_identity && register_workspace "$new_port") 2>/dev/null
  new_port=$((new_port + 10))
done
moved_entry="$git_root/.git/workspace/registry/moved-worktree.record"
marked_entry="$git_root/.git/workspace/registry/marked-identity.record"
hooked_entry="$git_root/.git/workspace/registry/hooked-identity.record"
assert_true "moved worktree registered before the move" [ -f "$moved_entry" ]
assert_true "marked worktree registered before the move" [ -f "$marked_entry" ]
assert_true "hooked worktree registered before the move" [ -f "$hooked_entry" ]
for new_worktree in "$moved_worktree" "$marked_worktree" "$hooked_worktree"; do
  git -C "$git_root" worktree move "$new_worktree" "$new_worktree-renamed"
done
: > "$prune_log"
PATH="$fake_bin:$PATH" WORKSPACE_TEST_LSOF_LOG="$lsof_log" WORKSPACE_TEST_ARCHIVE_HOOK_LOG="$archive_hook_log" WORKSPACE_TEST_PRUNE_LOG="$prune_log" sh "$WORKSPACE_HOME/lib/prune.sh" --quiet
assert_true "prune keeps a worktree moved under its Git identity" [ -f "$moved_entry" ]
assert_true "prune keeps a worktree moved with its identity marker" [ -f "$marked_entry" ]
assert_true "prune keeps a worktree moved under its identity hook's name" [ -f "$hooked_entry" ]
assert_equal "prune drops no databases of moved worktrees" "" "$(cat "$prune_log")"

# Once a moved worktree is removed, prune cleans it up as before, but only
# after every live worktree's identity is known.
git -C "$git_root" worktree remove -f "$moved_worktree-renamed"
PATH="$fake_bin:$PATH" WORKSPACE_TEST_IDENTITY_HOOK_LOG="$identity_hook_log" WORKSPACE_TEST_LSOF_LOG="$lsof_log" WORKSPACE_TEST_ARCHIVE_HOOK_LOG="$archive_hook_log" WORKSPACE_TEST_PRUNE_LOG="$prune_log" sh "$WORKSPACE_HOME/lib/prune.sh" --quiet
assert_true "prune keeps a removed worktree's record while a live identity is unreadable" [ -f "$moved_entry" ]
assert_equal "prune drops nothing while a live identity is unreadable" "" "$(cat "$prune_log")"
assert_false "prune never runs another worktree's identity hook" [ -e "$identity_hook_log" ]
printf 'hooked-identity\n' > "$hooked_worktree-renamed/.workspace"
PATH="$fake_bin:$PATH" WORKSPACE_TEST_LSOF_LOG="$lsof_log" WORKSPACE_TEST_ARCHIVE_HOOK_LOG="$archive_hook_log" WORKSPACE_TEST_PRUNE_LOG="$prune_log" sh "$WORKSPACE_HOME/lib/prune.sh" --quiet
assert_false "prune removes a moved worktree's record once it is removed" [ -f "$moved_entry" ]
assert_true "prune drops a removed moved worktree's databases" grep -q '^development:_moved-worktree:db:drop$' "$prune_log"
assert_true "prune still keeps the live marked worktree" [ -f "$marked_entry" ]
assert_true "prune still keeps the live hooked worktree" [ -f "$hooked_entry" ]
git -C "$git_root" worktree remove -f "$marked_worktree-renamed"
git -C "$git_root" worktree remove -f "$hooked_worktree-renamed"
rm -f "$marked_entry" "$hooked_entry"

# Registration is intentionally limited to generic Git worktrees; existing
# providers continue to own their lifecycle state.
SUPERSET_ROOT_PATH="/superset/root"
SUPERSET_WORKSPACE_NAME="superset-ws"
resolve_workspace
register_workspace "50000"
assert_false "superset workspace is not registered" [ -f "$git_root/.git/workspace/registry/superset-ws.record" ]

report "workspace registry"
