#!/bin/sh
# workspace init — Set up a project to work with workspace CLI.
#
# Flow:
#   1. Patch database.yml for workspace isolation (idempotent)
#   2. Create the project-local bin/workspace entrypoint and version contract
#   3. Create/update provider lifecycle configs to use that entrypoint
#   4. Add .workspace to .gitignore

set -e

WORKSPACE_LIB="$(dirname "$0")/../lib"
. "$WORKSPACE_LIB/common.sh"
. "$WORKSPACE_LIB/db.sh"

# Help must return before init changes project files.
if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
  cat <<'EOF'
Usage: workspace init

Adds Workspace support to the current project.
Run this from the original checkout. It may update config/database.yml,
bin/workspace, .workspace-version, provider configuration, and .gitignore.
Review and commit the generated changes.
EOF
  exit 0
fi

_path_has_symlink_component() {
  _linked_path="$1"
  while [ "$_linked_path" != "." ] && [ "$_linked_path" != "/" ]; do
    [ -L "$_linked_path" ] && return 0
    _linked_parent=$(dirname -- "$_linked_path")
    [ "$_linked_parent" != "$_linked_path" ] || break
    _linked_path="$_linked_parent"
  done
  return 1
}

_finish_atomic_write() {
  _finish_temporary="$1"
  _finish_destination="$2"
  _finish_mode="$3"

  if ! chmod "$_finish_mode" "$_finish_temporary"; then
    rm -f "$_finish_temporary"
    return 1
  fi
  if [ -f "$_finish_destination" ] && cmp -s "$_finish_temporary" "$_finish_destination"; then
    rm -f "$_finish_temporary"
    return 0
  fi
  if ! mv -f "$_finish_temporary" "$_finish_destination"; then
    rm -f "$_finish_temporary"
    return 1
  fi
}

_atomic_write() {
  _write_destination="$1"
  _write_mode="$2"
  _write_directory=$(dirname -- "$_write_destination")

  if _path_has_symlink_component "$_write_destination"; then
    err "Refusing to write through linked path: $_write_destination"
    return 1
  fi

  mkdir -p "$_write_directory"
  _write_temporary=$(mktemp "$_write_directory/.workspace-init.XXXXXX") || return 1
  if ! cat > "$_write_temporary"; then
    rm -f "$_write_temporary"
    return 1
  fi
  _finish_atomic_write "$_write_temporary" "$_write_destination" "$_write_mode"
}

_linked_provider_config() {
  _provider_file="$1"
  if _path_has_symlink_component "$_provider_file"; then
    warn "$_provider_file is linked — leaving it unchanged"
    return 0
  fi
  return 1
}

_use_project_workspace_entrypoint() {
  _entrypoint_file="$1"
  [ -f "$_entrypoint_file" ] || return 0
  _entrypoint_directory=$(dirname -- "$_entrypoint_file")
  _entrypoint_temporary=$(mktemp "$_entrypoint_directory/.workspace-init.XXXXXX") || return 1
  sed -e 's#"workspace bootstrap"#"bin/workspace bootstrap"#g' \
      -e 's#"workspace run"#"bin/workspace run"#g' \
      -e 's#"workspace archive"#"bin/workspace archive"#g' \
      -e 's#"workspace info"#"bin/workspace info"#g' \
      -e 's#"workspace prune --deferred"#"bin/workspace prune --deferred"#g' \
      -e "s#'workspace bootstrap'#'bin/workspace bootstrap'#g" \
      -e "s#'workspace run'#'bin/workspace run'#g" \
      -e "s#'workspace archive'#'bin/workspace archive'#g" \
      -e "s#'workspace info'#'bin/workspace info'#g" \
      -e "s#'workspace prune --deferred'#'bin/workspace prune --deferred'#g" \
      "$_entrypoint_file" > "$_entrypoint_temporary"
  _finish_atomic_write "$_entrypoint_temporary" "$_entrypoint_file" 644
}

_ensure_codex_info_action() {
  _codex_environment="$1"
  grep -Eq "command = [\"']bin/workspace info[\"']" "$_codex_environment" && return 0
  grep -Eq "(script|command) = [\"']bin/workspace (bootstrap|run|archive)[\"']" "$_codex_environment" || return 0

  _codex_directory=$(dirname -- "$_codex_environment")
  _codex_temporary=$(mktemp "$_codex_directory/.workspace-init.XXXXXX") || return 1
  cat "$_codex_environment" > "$_codex_temporary"
  cat >> "$_codex_temporary" <<'EOF'

[[actions]]
name = "Workspace info"
icon = "tool"
command = "bin/workspace info"
EOF
  _finish_atomic_write "$_codex_temporary" "$_codex_environment" 644
}

# Current Codex runs cleanup inside the disposable worktree, but unlike setup
# it does not export CODEX_WORKTREE_PATH. Prefer the variable when a Codex
# version supplies it; otherwise accept the current checkout only when Git
# proves it is a linked worktree. Paths locate the checkout only. Archive still
# resolves its stable database identity from provider state, markers, hooks,
# and Git metadata.
_CODEX_CLEANUP_TOML_LINE_LEGACY_PATH_REQUIRED='script = "if [ -z \"${CODEX_WORKTREE_PATH:-}\" ]; then echo \"Workspace cleanup: CODEX_WORKTREE_PATH is not set\" >&2; exit 1; fi; if [ ! -d \"$CODEX_WORKTREE_PATH\" ]; then echo \"Workspace cleanup: CODEX_WORKTREE_PATH is not a directory: $CODEX_WORKTREE_PATH\" >&2; exit 1; fi; cd \"$CODEX_WORKTREE_PATH\" || exit 1; if [ ! -x bin/workspace ]; then echo \"Workspace cleanup: bin/workspace is missing or not executable in $CODEX_WORKTREE_PATH\" >&2; exit 1; fi; exec bin/workspace archive"'
_CODEX_CLEANUP_TOML_LINE='script = "if [ -n \"${CODEX_WORKTREE_PATH:-}\" ]; then workspace_cleanup_path=$CODEX_WORKTREE_PATH; else workspace_cleanup_path=$(git rev-parse --show-toplevel 2>/dev/null) || { echo \"Workspace cleanup: CODEX_WORKTREE_PATH is not set and the current directory is not a Git worktree\" >&2; exit 1; }; if [ ! -f \"$workspace_cleanup_path/.git\" ]; then echo \"Workspace cleanup: CODEX_WORKTREE_PATH is not set and cleanup is not running inside a linked Git worktree: $workspace_cleanup_path\" >&2; exit 1; fi; fi; if [ ! -d \"$workspace_cleanup_path\" ]; then echo \"Workspace cleanup: worktree path is not a directory: $workspace_cleanup_path\" >&2; exit 1; fi; cd \"$workspace_cleanup_path\" || exit 1; if [ ! -x bin/workspace ]; then echo \"Workspace cleanup: bin/workspace is missing or not executable in $workspace_cleanup_path\" >&2; exit 1; fi; exec bin/workspace archive"'

_codex_environment_is_workspace_managed() {
  _managed_codex_environment="$1"
  grep -Eq "(script|command) = [\"'](bin/)?workspace (bootstrap|run|info|archive)[\"']" "$_managed_codex_environment"
}

# Prints "configured" or "absent". Any other output means the check itself
# failed, such as a missing or broken Ruby.
_codex_cleanup_status() {
  _configured_codex_environment="$1"
  ruby -e '
    configured = lambda do
      puts "configured"
      exit
    end

    cleanup_key = lambda do |value|
      ["cleanup", %q{"cleanup"}, 39.chr + "cleanup" + 39.chr].any? do |key|
        next false unless value.start_with?(key)

        remainder = value[key.length..].lstrip
        remainder.empty? || remainder.start_with?(".")
      end
    end

    inside_table = false
    File.foreach(ARGV.fetch(0)) do |line|
      value = line.split("#", 2).first.strip
      if value.start_with?("[") && value.end_with?("]")
        unless value.start_with?("[[") || value[-2, 2] == "]]"
          table_name = value[1...-1].strip
          configured.call if cleanup_key.call(table_name)
        end
        inside_table = true
        next
      end

      root_key = value.split("=", 2).first.to_s.strip
      configured.call if !inside_table && cleanup_key.call(root_key)
    end
    puts "absent"
  ' "$_configured_codex_environment" 2>/dev/null
}

_upgrade_codex_cleanup_table() {
  _cleanup_codex_environment="$1"
  _cleanup_codex_directory=$(dirname -- "$_cleanup_codex_environment")
  _cleanup_codex_temporary=$(mktemp "$_cleanup_codex_directory/.workspace-init.XXXXXX") || return 1

  if ! CODEX_CLEANUP_TOML_LINE="$_CODEX_CLEANUP_TOML_LINE" \
    CODEX_CLEANUP_TOML_LINE_LEGACY_PATH_REQUIRED="$_CODEX_CLEANUP_TOML_LINE_LEGACY_PATH_REQUIRED" awk '
    /^[[:space:]]*\[[[:space:]]*(cleanup|"cleanup"|\047cleanup\047)[[:space:]]*\][[:space:]]*(#.*)?$/ {
      inside_cleanup = 1
      print
      next
    }
    inside_cleanup && /^[[:space:]]*\[/ {
      inside_cleanup = 0
    }
    inside_cleanup && /^[[:space:]]*script[[:space:]]*=/ {
      line = $0
      sub(/^[[:space:]]*/, "", line)
      sub(/[[:space:]]*$/, "", line)
      legacy_path_required = ENVIRON["CODEX_CLEANUP_TOML_LINE_LEGACY_PATH_REQUIRED"]
      if (line == legacy_path_required ||
          (index(line, legacy_path_required) == 1 && substr(line, length(legacy_path_required) + 1) ~ /^[[:space:]]*#/)) {
        print ENVIRON["CODEX_CLEANUP_TOML_LINE"]
        next
      }
      value = $0
      sub(/^[[:space:]]*script[[:space:]]*=[[:space:]]*/, "", value)
      sub(/[[:space:]]*$/, "", value)
      if (value == "\"bin/workspace archive\"" || value == "\047bin/workspace archive\047" ||
          value ~ /^"bin\/workspace archive"[[:space:]]*#/ ||
          value ~ /^\047bin\/workspace archive\047[[:space:]]*#/) {
        print ENVIRON["CODEX_CLEANUP_TOML_LINE"]
        next
      }
    }
    { print }
  ' "$_cleanup_codex_environment" > "$_cleanup_codex_temporary"; then
    rm -f "$_cleanup_codex_temporary"
    return 1
  fi

  _finish_atomic_write "$_cleanup_codex_temporary" "$_cleanup_codex_environment" 644
}

_ensure_codex_cleanup() {
  _cleanup_codex_environment="$1"

  # Any explicit cleanup is a public project contract. Only replace the exact
  # historical Workspace archive default; inline/platform/custom values stay
  # byte-for-byte unchanged. Add cleanup only when the check confirms there is
  # none: a failed check could hide an existing table, and a second [cleanup]
  # table makes the file invalid TOML.
  _cleanup_status=$(_codex_cleanup_status "$_cleanup_codex_environment") || _cleanup_status=""
  case "$_cleanup_status" in
    configured)
      _upgrade_codex_cleanup_table "$_cleanup_codex_environment"
      return
      ;;
    absent) ;;
    *)
      warn "Couldn't check Codex cleanup without a working Ruby — left it unchanged in $_cleanup_codex_environment"
      return 0
      ;;
  esac

  _codex_environment_is_workspace_managed "$_cleanup_codex_environment" || return 0

  _cleanup_codex_directory=$(dirname -- "$_cleanup_codex_environment")
  _cleanup_codex_temporary=$(mktemp "$_cleanup_codex_directory/.workspace-init.XXXXXX") || return 1
  if ! cat "$_cleanup_codex_environment" > "$_cleanup_codex_temporary"; then
    rm -f "$_cleanup_codex_temporary"
    return 1
  fi
  [ -z "$(tail -c1 "$_cleanup_codex_environment" 2>/dev/null)" ] || printf '\n' >> "$_cleanup_codex_temporary"
  printf '\n[cleanup]\n%s\n' "$_CODEX_CLEANUP_TOML_LINE" >> "$_cleanup_codex_temporary"
  _finish_atomic_write "$_cleanup_codex_temporary" "$_cleanup_codex_environment" 644
}

# Convert a legacy conductor.json (in the current directory) into the body of
# .conductor/settings.toml, printed on stdout. Legacy conductor.json is a closed,
# documented format with exactly three fields, which map to new names that the
# repo schema (additionalProperties: false) requires:
#
#   scripts.{setup,run,archive} → scripts.{setup,run,archive}  (unchanged)
#   runScriptMode               → scripts.run_mode
#   enterpriseDataPrivacy       → enterprise_data_privacy
#
# Uses Ruby so JSON string escaping survives. Fills the default workspace scripts
# only when none are present. Exits non-zero (printing nothing) when conductor.json
# is missing, malformed, or carries a field outside that documented set, so the
# caller can leave the original in place rather than emit schema-invalid output.
_conductor_json_to_toml() {
  RUBYOPT= ruby -e '
    require "json"

    def esc(s)
      "\"" + s.gsub(/[\x00-\x1f\\"]/) { |c|
        case c
        when "\\" then "\\\\"
        when "\"" then "\\\""
        when "\n" then "\\n"
        when "\t" then "\\t"
        when "\r" then "\\r"
        else "\\u%04X" % c.ord
        end
      } + "\""
    end

    data = JSON.parse(File.read("conductor.json"))
    raise "not an object" unless Hash === data
    data.each_key { |k| raise "unknown field: #{k}" unless ["$schema", "scripts", "runScriptMode", "enterpriseDataPrivacy"].include?(k) }

    scripts = data.fetch("scripts", {})
    raise "scripts not an object" unless Hash === scripts
    scripts.each do |k, v|
      raise "unknown script: #{k}" unless ["setup", "run", "archive"].include?(k)
      raise "non-string script: #{k}" unless String === v
    end

    out = []
    out << esc("$schema") + " = " + esc("https://conductor.build/schemas/settings.repo.schema.json")

    if data.key?("enterpriseDataPrivacy")
      v = data["enterpriseDataPrivacy"]
      raise "enterpriseDataPrivacy not a boolean" unless v == true || v == false
      out << "enterprise_data_privacy = #{v}"
    end

    out << ""
    out << "[scripts]"
    present = ["setup", "run", "archive"].select { |k| scripts.key?(k) }
    if present.empty?
      out << "setup = " + esc("bin/workspace bootstrap")
      out << "run = " + esc("bin/workspace run")
      out << "archive = " + esc("bin/workspace archive")
    else
      present.each do |k|
        value = scripts[k]
        value = "bin/workspace bootstrap" if k == "setup" && value == "workspace bootstrap"
        value = "bin/workspace run" if k == "run" && value == "workspace run"
        value = "bin/workspace archive" if k == "archive" && value == "workspace archive"
        out << "#{k} = #{esc(value)}"
      end
    end
    if data.key?("runScriptMode")
      v = data["runScriptMode"]
      raise "runScriptMode not a string" unless String === v
      out << "run_mode = #{esc(v)}"
    end

    print out.join("\n") + "\n"
  '
}

header "Initializing workspace support"

# Refuse ambiguous or unsafe core destinations before init mutates the project.
if [ -L bin ]; then
  err "Refusing to create bin/workspace through linked directory: bin"
  exit 1
elif { [ -e bin/workspace ] || [ -L bin/workspace ]; } && \
     ! { [ -f bin/workspace ] && grep -q '^# Generated by workspace init\.$' bin/workspace 2>/dev/null; }; then
  err "bin/workspace already exists and is not a Workspace-generated shim."
  err "Remove or rename bin/workspace, then run workspace init again."
  exit 1
fi
if [ -L .workspace-version ]; then
  err "Refusing to replace linked version contract: .workspace-version"
  exit 1
fi
if [ -L .gitignore ]; then
  err "Refusing to update linked file: .gitignore"
  exit 1
fi

# ── Patch database.yml ──────────────────────────────────────────

patch_database_yml

# ── Create the project-local entrypoint and version contract ─────

mkdir -p bin
if [ ! -f bin/workspace ] || grep -q '^# Generated by workspace init\.$' bin/workspace 2>/dev/null; then
  _atomic_write bin/workspace 755 <<'EOF'
#!/bin/sh
# Generated by workspace init.
# Keeps managed-provider shells independent of user dotfiles and PATH setup.
set -e

_workspace_self_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
_workspace_self="$_workspace_self_dir/$(basename -- "$0")"
_workspace_cli=""
_workspace_canonical_cli=""

if _workspace_path_cli=$(command -v workspace 2>/dev/null); then
  _workspace_path_dir=$(CDPATH= cd -- "$(dirname -- "$_workspace_path_cli")" 2>/dev/null && pwd -P || true)
  _workspace_path_abs="$_workspace_path_dir/$(basename -- "$_workspace_path_cli")"
  if [ -n "$_workspace_path_abs" ] && [ "$_workspace_path_abs" != "$_workspace_self" ]; then
    _workspace_cli="$_workspace_path_abs"
  fi
fi

_workspace_install_home="${WORKSPACE_HOME:-${HOME:-}/.workspace}"
if [ -x "$_workspace_install_home/bin/workspace" ]; then
  _workspace_canonical_cli="$_workspace_install_home/bin/workspace"
  [ -n "$_workspace_cli" ] || _workspace_cli="$_workspace_canonical_cli"
fi

if [ -z "$_workspace_cli" ]; then
  echo "Workspace is not installed." >&2
  echo "Install it with:" >&2
  echo "  curl -fsSL https://raw.githubusercontent.com/jnunemaker/workspace/main/install.sh | bash" >&2
  echo "Then rerun this command." >&2
  exit 127
fi

_workspace_required_file="$_workspace_self_dir/../.workspace-version"
if [ "${1:-}" != "update" ] && [ -s "$_workspace_required_file" ]; then
  _workspace_required=$(cat "$_workspace_required_file")
  _workspace_install_root=$(CDPATH= cd -- "$(dirname -- "$_workspace_cli")/.." && pwd -P)
  _workspace_revision_ok=false
  if git -C "$_workspace_install_root" merge-base --is-ancestor "$_workspace_required" HEAD 2>/dev/null; then
    _workspace_revision_ok=true
  elif [ -n "$_workspace_canonical_cli" ] && [ "$_workspace_canonical_cli" != "$_workspace_cli" ]; then
    _workspace_canonical_root=$(CDPATH= cd -- "$(dirname -- "$_workspace_canonical_cli")/.." && pwd -P)
    if git -C "$_workspace_canonical_root" merge-base --is-ancestor "$_workspace_required" HEAD 2>/dev/null; then
      _workspace_cli="$_workspace_canonical_cli"
      _workspace_install_root="$_workspace_canonical_root"
      _workspace_revision_ok=true
    fi
  fi
  if [ "$_workspace_revision_ok" != true ]; then
    _workspace_update_cli="$_workspace_cli"
    [ -z "$_workspace_canonical_cli" ] || _workspace_update_cli="$_workspace_canonical_cli"
    echo "Workspace is older than this repository requires." >&2
    echo "Update it with this exact command:" >&2
    echo "  $_workspace_update_cli update" >&2
    exit 1
  fi
fi

_workspace_install_root=$(CDPATH= cd -- "$(dirname -- "$_workspace_cli")/.." && pwd -P)
export WORKSPACE_HOME="$_workspace_install_root"
exec "$_workspace_cli" "$@"
EOF
  ok "Created bin/workspace"
fi

_workspace_install_root=$(CDPATH= cd -- "$WORKSPACE_LIB/.." && pwd -P)
_workspace_required_version=$(git -C "$_workspace_install_root" rev-parse HEAD 2>/dev/null || true)
if [ -n "$_workspace_required_version" ]; then
  _workspace_existing_version=""
  [ ! -s .workspace-version ] || _workspace_existing_version=$(cat .workspace-version)
  if [ -z "$_workspace_existing_version" ] || \
     git -C "$_workspace_install_root" merge-base --is-ancestor "$_workspace_existing_version" "$_workspace_required_version" 2>/dev/null; then
    _atomic_write .workspace-version 644 <<EOF
$_workspace_required_version
EOF
    ok "Updated .workspace-version"
  else
    warn ".workspace-version requires a revision newer than this install — leaving it unchanged"
  fi
else
  warn "Could not determine the installed Workspace revision; .workspace-version was not changed"
fi

# ── Create .conductor/settings.toml ─────────────────────────────

if _linked_provider_config .conductor/settings.toml; then
  :
elif [ -f .conductor/settings.toml ]; then
  _use_project_workspace_entrypoint .conductor/settings.toml
  step ".conductor/settings.toml already exists (Workspace commands updated)"
elif [ -f conductor.json ]; then
  # Conductor moved repo config from conductor.json to .conductor/settings.toml.
  # Convert the whole file, and only drop the legacy one once it has migrated.
  if _toml=$(_conductor_json_to_toml 2>/dev/null) && [ -n "$_toml" ]; then
    mkdir -p .conductor
    _atomic_write .conductor/settings.toml 644 <<EOF
$_toml
EOF
    rm -f conductor.json
    ok "Migrated conductor.json → .conductor/settings.toml"
  else
    warn "Couldn't safely migrate conductor.json — left it in place."
    warn "Copy its settings into .conductor/settings.toml by hand, then delete it."
  fi
else
  _atomic_write .conductor/settings.toml 644 <<'EOF'
"$schema" = "https://conductor.build/schemas/settings.repo.schema.json"

[scripts]
setup = "bin/workspace bootstrap"
run = "bin/workspace run"
archive = "bin/workspace archive"
EOF
  ok "Created .conductor/settings.toml"
fi

# ── Create .superconductor/config.json ──────────────────────────

if _linked_provider_config .superconductor/config.json; then
  :
elif [ -f .superconductor/config.json ]; then
  _use_project_workspace_entrypoint .superconductor/config.json
  step ".superconductor/config.json already exists (Workspace commands updated)"
else
  _atomic_write .superconductor/config.json 644 <<'EOF'
{
  "setup": ["bin/workspace bootstrap"],
  "run": ["bin/workspace run"]
}
EOF
  ok "Created .superconductor/config.json"
fi

# ── Create .superset/config.json ────────────────────────────────

if _linked_provider_config .superset/config.json; then
  :
elif [ -f .superset/config.json ]; then
  _use_project_workspace_entrypoint .superset/config.json
  step ".superset/config.json already exists (Workspace commands updated)"
else
  _atomic_write .superset/config.json 644 <<'EOF'
{
  "setup": ["bin/workspace bootstrap"],
  "teardown": ["bin/workspace archive"]
}
EOF
  ok "Created .superset/config.json"
fi

# ── Create Codex local environment ─────────────────────────────────────────

if _linked_provider_config .codex/environments/environment.toml; then
  :
elif [ -f .codex/environments/environment.toml ]; then
  _use_project_workspace_entrypoint .codex/environments/environment.toml
  _ensure_codex_info_action .codex/environments/environment.toml
  _ensure_codex_cleanup .codex/environments/environment.toml
  step ".codex/environments/environment.toml already exists (Workspace commands updated)"
else
  _codex_environment_name=$(basename "$(pwd)" \
    | tr -cs 'a-zA-Z0-9._-' '-' \
    | sed 's/^-*//;s/-*$//')
  [ -n "$_codex_environment_name" ] || _codex_environment_name="workspace"
  _atomic_write .codex/environments/environment.toml 644 <<EOF
# THIS IS AUTOGENERATED. DO NOT EDIT MANUALLY
version = 1
name = "$_codex_environment_name"

[setup]
script = "bin/workspace bootstrap"

[cleanup]
$_CODEX_CLEANUP_TOML_LINE

[[actions]]
name = "Run"
icon = "run"
command = "bin/workspace run"

[[actions]]
name = "Workspace info"
icon = "tool"
command = "bin/workspace info"

[[actions]]
name = "Archive workspace"
icon = "tool"
command = "bin/workspace archive"
EOF
  ok "Created .codex/environments/environment.toml"
fi

# Native Codex cleanup is the normal teardown path. SessionEnd remains recovery
# for older clients, interrupted cleanup, forced worktree deletion, and app
# shutdown: deferred prune acts only after Git confirms the worktree is gone.
if _linked_provider_config .codex/hooks.json; then
  :
elif [ -f .codex/hooks.json ]; then
  _use_project_workspace_entrypoint .codex/hooks.json
  step ".codex/hooks.json already exists (Workspace commands updated)"
else
  _atomic_write .codex/hooks.json 644 <<'EOF'
{
  "description": "Recover resources when native Codex worktree cleanup did not finish.",
  "hooks": {
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bin/workspace prune --deferred",
            "timeout": 3,
            "statusMessage": "Scheduling workspace cleanup"
          }
        ]
      }
    ]
  }
}
EOF
  ok "Created .codex/hooks.json"
fi

# ── Create Claude Code session hooks ────────────────────────────
#
# Claude Code (desktop worktree sessions included) has no native setup or
# cleanup script, so lifecycle rides on session hooks. Hooks run from the
# original checkout, so they call its shim through CLAUDE_PROJECT_DIR and
# `workspace claude-hook` moves into the session's worktree from the hook
# JSON. See lib/claude_hook.sh for the archive detection rules.
# Existing settings are merged: other keys and hooks are preserved, and a
# Workspace hook is only added when no hook already runs that command.

# Print .claude/settings.json with the Workspace hooks merged in, reading the
# existing file when present. Fails, printing nothing, on unparseable input.
_claude_settings_json() {
  RUBYOPT= ruby -rjson -e '
    path = ARGV.fetch(0)
    settings = File.exist?(path) ? JSON.parse(File.read(path)) : {}
    raise "settings must be an object" unless Hash === settings
    hooks = settings["hooks"] ||= {}
    raise "hooks must be an object" unless Hash === hooks

    {
      "SessionStart" => ["session-start", "startup|resume|fork", 1800, "Bootstrapping workspace"],
      "SessionEnd" => ["session-end", "other", 5, "Checking workspace archive"]
    }.each do |event, (name, matcher, timeout, status)|
      groups = hooks[event] ||= []
      raise "#{event} must be an array" unless Array === groups
      present = groups.any? do |group|
        Hash === group && Array === group["hooks"] && group["hooks"].any? do |hook|
          Hash === hook && String === hook["command"] && hook["command"] =~ /workspace claude-hook #{name}\b/
        end
      end
      next if present

      groups << {
        "matcher" => matcher,
        "hooks" => [{
          "type" => "command",
          "command" => %q{"$CLAUDE_PROJECT_DIR"/bin/workspace claude-hook } + name,
          "timeout" => timeout,
          "statusMessage" => status
        }]
      }
    end

    print JSON.pretty_generate(settings) + "\n"
  ' "$1" 2>/dev/null
}

# Merge Workspace entries into a JSON provider config with a Ruby generator
# that prints the merged file, creating the file when it is missing. Linked,
# unparseable, or Ruby-less configs are left unchanged. Return 0 after writing,
# 2 when the generator refuses a merge, and 1 for other skipped or failed writes.
_ensure_json_provider_config() {
  _json_config="$1"
  _json_generator="$2"
  _json_entries="$3"

  if _linked_provider_config "$_json_config"; then
    return 1
  elif ! command -v ruby >/dev/null 2>&1; then
    warn "Ruby is not available — skipped $_json_entries in $_json_config"
    return 1
  fi

  _json_existed=false
  [ ! -f "$_json_config" ] || _json_existed=true
  _json_status=2
  if _json_output=$("$_json_generator" "$_json_config"); then
    if printf '%s\n' "$_json_output" | _atomic_write "$_json_config" 644; then
      if [ "$_json_existed" = true ]; then
        step "$_json_config already exists ($_json_entries ensured)"
      else
        ok "Created $_json_config"
      fi
      return 0
    fi
    _json_status=1
  fi

  if [ "$_json_existed" = true ]; then
    warn "Couldn't update $_json_config — left it unchanged."
    warn "Add the $_json_entries from the Workspace README by hand."
  else
    warn "Could not create $_json_config — $_json_entries were skipped"
  fi
  return "$_json_status"
}

_ensure_json_provider_config .claude/settings.json _claude_settings_json "Claude Code hooks" || :

# ── Create T3 Code project scripts ──────────────────────────────
#
# T3 Code offers the scripts in a repository-root t3.json for import into the
# project's settings; it does not run them until they are imported. When it
# creates a worktree it runs only the first runOnWorktreeCreate script, and async false holds the
# agent until that script exits. Bootstrap must hold the agent: otherwise the
# agent's own startup hooks race T3's bootstrap, and a Claude SessionStart hook
# running a full bootstrap can outlast T3's agent start timeout. Existing
# files are merged like .claude/settings.json: other keys and scripts are
# preserved, legacy Workspace script commands move to the shim, and each
# Workspace script is added only when no script already runs that command.
# Bootstrap becomes the setup script unless the project already runs another
# one, which init reports instead of replacing. T3 rejects files with more
# than 50 scripts.

# Print t3.json with the Workspace scripts merged in, reading the existing
# file when present. Fails, printing nothing, when the file is not a JSON
# object whose scripts are an array of objects, or when the result would
# exceed T3's script limit. With "notices" as the second argument, it instead
# prints the notices for the user, one per line: the setup-script advice, or
# the script-limit reason for a refused merge; a malformed file prints none.
_t3_project_json() {
  RUBYOPT= ruby -rjson -e '
    path, mode = ARGV
    notices = []
    begin
      project = File.exist?(path) ? JSON.parse(File.read(path)) : { "$schema" => "https://t3.codes/schema/t3.json" }
      raise "t3.json must be an object" unless Hash === project
      scripts = project["scripts"] ||= []
      raise "scripts must be an array of objects" unless Array === scripts && scripts.all? { |script| Hash === script }

      scripts.each do |script|
        command = script["command"]
        script["command"] = "bin/" + command if String === command && command =~ /\Aworkspace (bootstrap|run|info|archive)\z/
      end

      bootstrap = { "name" => "Bootstrap workspace", "command" => "bin/workspace bootstrap", "icon" => "configure" }
      setup = scripts.find { |script| script["runOnWorktreeCreate"] == true }
      if setup.nil?
        bootstrap = scripts.find { |script| script["command"] == bootstrap["command"] } || bootstrap
        bootstrap["runOnWorktreeCreate"] = true
        setup = bootstrap
      end
      if setup["command"] == bootstrap["command"]
        setup["async"] = false
      else
        label = [setup["name"], setup["command"]].find { |value| String === value && !value.empty? } || "another script"
        notices << "t3.json already runs \"#{label}\" when T3 Code creates a worktree."
        notices << "Have it run bin/workspace bootstrap so new T3 worktrees are set up."
      end

      [
        bootstrap,
        { "name" => "Run", "command" => "bin/workspace run", "icon" => "play" },
        { "name" => "Workspace info", "command" => "bin/workspace info", "icon" => "debug" },
        { "name" => "Archive workspace", "command" => "bin/workspace archive", "icon" => "build" }
      ].each do |workspace_script|
        scripts << workspace_script unless scripts.any? { |script| script["command"] == workspace_script["command"] }
      end
      if scripts.size > 50
        notices = ["Adding the Workspace scripts would put t3.json over T3 Code'"'"'s 50-script limit; remove unused scripts first."]
        raise "too many scripts"
      end

      output = JSON.pretty_generate(project) + "\n"
    rescue StandardError
      output = nil
    end
    if mode == "notices"
      notices.each { |notice| puts notice }
    elsif output
      print output
    else
      exit 1
    end
  ' "$@" 2>/dev/null
}

# The notices describe the merged file, so they are shown only once it is
# written, or when they explain why the merge was refused. A linked t3.json is
# never merged and gets none.
_t3_notices=""
_path_has_symlink_component t3.json || _t3_notices=$(_t3_project_json t3.json notices || true)
_t3_status=0
_ensure_json_provider_config t3.json _t3_project_json "T3 Code scripts" || _t3_status=$?
if [ "$_t3_status" -eq 0 ] || [ "$_t3_status" -eq 2 ]; then
  printf '%s\n' "$_t3_notices" | while IFS= read -r _t3_notice; do
    [ -z "$_t3_notice" ] || warn "$_t3_notice"
  done
fi
if [ "$_t3_status" -eq 0 ]; then
  detail "In T3 Code, import Bootstrap workspace once: Actions → From t3.json"
fi

# ── Create Paseo project config ─────────────────────────────────
#
# Paseo reads paseo.json from the repository root on the base branch a
# worktree is created from. worktree.setup runs once after it creates a
# worktree and worktree.teardown runs when the last workspace using it is
# archived, before the directory is removed; both run in the worktree and take
# a command string or an array of commands. Paseo worktrees are linked Git
# worktrees, so the generic Git identity applies. Teardown gets a longer limit
# than Paseo's one-minute default because archive may wait up to ten minutes
# for another lifecycle command to release the shared registry lock. Run is a
# plain script, not a Paseo service: Workspace allocates its own block of ten
# ports, which Paseo's single PASEO_PORT cannot describe. Existing files are
# merged like t3.json, and a setup or teardown the project already runs is
# reported instead of replaced.

# Print paseo.json with the Workspace entries merged in, reading the existing
# file when present. Fails, printing nothing, when the file is not a JSON
# object whose worktree and scripts are objects. With "notices" as the second
# argument, it instead prints the notices for the user, one per line.
_paseo_project_json() {
  RUBYOPT= ruby -rjson -e '
    path, mode = ARGV
    notices = []
    begin
      project = File.exist?(path) ? JSON.parse(File.read(path)) : {}
      raise "paseo.json must be an object" unless Hash === project
      worktree = project["worktree"] ||= {}
      raise "worktree must be an object" unless Hash === worktree
      scripts = project["scripts"] ||= {}
      raise "scripts must be an object of objects" unless Hash === scripts && scripts.values.all? { |script| Hash === script }

      legacy = /\A(\s*)(workspace (?:bootstrap|run|info|archive))(\s*)\z/
      upgrade = lambda do |command|
        next command unless String === command
        command.lines.map { |line| line.sub(legacy) { "#{$1}bin/#{$2}#{$3}" } }.join
      end

      scripts.each_value { |script| script["command"] = upgrade.call(script["command"]) if script.key?("command") }

      { "setup" => "bin/workspace bootstrap", "teardown" => "bin/workspace archive" }.each do |key, command|
        value = worktree[key]
        value = Array === value ? value.map(&upgrade) : upgrade.call(value)
        commands = Array === value ? value : value.to_s.lines.map(&:strip)
        if commands.none? { |entry| String === entry && !entry.strip.empty? }
          worktree[key] = command
          worktree["teardownTimeoutMs"] = 900_000 if key == "teardown" && !worktree.key?("teardownTimeoutMs")
          next
        end
        worktree[key] = value
        next if commands.include?(command)

        notices << "paseo.json already has its own worktree #{key}; add #{command} to it so Paseo worktrees are #{key == "setup" ? "set up" : "torn down"}."
      end

      { "run" => "bin/workspace run", "workspace-info" => "bin/workspace info" }.each do |name, command|
        next if scripts.values.any? { |script| script["command"] == command }
        name = "workspace-#{name}" if scripts.key?(name)
        if scripts.key?(name)
          notices << "paseo.json already has a #{name} script; add one that runs #{command} by hand."
        else
          scripts[name] = { "command" => command }
        end
      end

      output = JSON.pretty_generate(project) + "\n"
    rescue StandardError
      output = nil
      notices = []
    end
    if mode == "notices"
      notices.each { |notice| puts notice }
    elsif output
      print output
    else
      exit 1
    end
  ' "$@" 2>/dev/null
}

_paseo_notices=""
_path_has_symlink_component paseo.json || _paseo_notices=$(_paseo_project_json paseo.json notices || true)
_paseo_status=0
_ensure_json_provider_config paseo.json _paseo_project_json "Paseo worktree scripts" || _paseo_status=$?
if [ "$_paseo_status" -eq 0 ]; then
  printf '%s\n' "$_paseo_notices" | while IFS= read -r _paseo_notice; do
    [ -z "$_paseo_notice" ] || warn "$_paseo_notice"
  done
  detail "Commit paseo.json: Paseo reads it from the base branch of each new worktree"
fi

# ── Add .workspace to .gitignore ────────────────────────────────

if [ -f .gitignore ] && grep -qxF '.workspace' .gitignore; then
  step ".workspace already in .gitignore"
elif [ -f .gitignore ]; then
  _gitignore_temporary=$(mktemp "./.workspace-init.XXXXXX")
  cat .gitignore > "$_gitignore_temporary"
  [ -z "$(tail -c1 .gitignore 2>/dev/null)" ] || printf '\n' >> "$_gitignore_temporary"
  printf '.workspace\n' >> "$_gitignore_temporary"
  _finish_atomic_write "$_gitignore_temporary" .gitignore 644
  ok "Added .workspace to .gitignore"
else
  _atomic_write .gitignore 644 <<'EOF'
.workspace
EOF
  ok "Created .gitignore with .workspace"
fi

printf "\n${_green}  ✓${_reset} ${_bold}Project is now workspace-ready${_reset}\n"
