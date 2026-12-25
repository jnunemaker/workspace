#!/bin/sh
# Database operations for workspace CLI.
# Sourced by bootstrap and archive subcommands.

# Patch config/database.yml to support workspace-specific database names.
# Lifecycle commands use WORKSPACE_DB_SUFFIX; later Rails commands fall back
# to the identity Workspace persisted in .workspace after bootstrap.
# Idempotent — skips if already patched.
install_workspace_suffix_helper() {
  local _database_patch_mode="${1:-helper}"
  WORKSPACE_DATABASE_PATCH_MODE="$_database_patch_mode" ruby -e '
    require "tempfile"
    require "yaml"

    def atomic_replace(path, content)
      mode = File.stat(path).mode & 0o7777
      temporary = Tempfile.new([".#{File.basename(path)}.", ".tmp"], File.dirname(path))
      temporary_path = temporary.path
      replaced = false
      begin
        temporary.binmode
        temporary.write(content)
        temporary.flush
        temporary.fsync
        temporary.close
        File.chmod(mode, temporary_path)
        File.rename(temporary_path, path)
        replaced = true
      ensure
        temporary.close unless temporary.closed?
        File.unlink(temporary_path) if !replaced && File.exist?(temporary_path)
      end
    end

    def workspace_database_base(token)
      value = YAML.safe_load(token, permitted_classes: [], aliases: false)
      raise "database name must be a YAML string scalar" unless value.is_a?(String)
      value
    end

    def workspace_database_argument(token)
      dynamic = token.match(/\A<%=\s*(.*?)\s*%>\z/m)
      dynamic ? dynamic[1] : workspace_database_base(token).dump
    end

    def workspace_database_expression(base, suffix = "workspace_suffix")
      if base.start_with?(%q{"}) && base.end_with?(%q{"})
        quoted = base.sub(/"\z/, %Q{\#{#{suffix}}"})
        %Q{<%= JSON.generate(#{quoted}) %>}
      else
        %Q{<%= JSON.generate("\#{#{base}}\#{#{suffix}}") %>}
      end
    end

    path = "config/database.yml"
    original = File.read(path)
    content = original.dup
    helper = <<~ERB
      <%
        require "json"
        workspace_file = Rails.root.join(".workspace")
        workspace_suffix = ENV["WORKSPACE_DB_SUFFIX"] ||
          (workspace_file.file? ? "_\#{workspace_file.read.strip}" : "")
      %>
    ERB

    case ENV["WORKSPACE_DATABASE_PATCH_MODE"]
    when "legacy_env"
      content.gsub!(/<%=\s*ENV\[(["'\'' ])DEV_ENV_NUMBER\1\]\s*\|\|\s*[a-zA-Z_]\w*\s*%>/, "<%= ENV[\"DEV_ENV_NUMBER\"] || workspace_suffix %>")
      content.gsub!(/<%=\s*ENV\[(["'\'' ])TEST_ENV_NUMBER\1\]\s*\|\|\s*[a-zA-Z_]\w*\s*%>/, "<%= ENV[\"TEST_ENV_NUMBER\"] || workspace_suffix %>")
      content.gsub!(/<%=\s*ENV\[(["'\'' ])DEV_ENV_NUMBER\1\]\s*%>/, "<%= workspace_suffix %><%= ENV[\"DEV_ENV_NUMBER\"] %>")
      content.gsub!(/<%=\s*ENV\[(["'\'' ])TEST_ENV_NUMBER\1\]\s*%>/, "<%= workspace_suffix %><%= ENV[\"TEST_ENV_NUMBER\"] %>")
    when "plain_names", "missing_suffixes"
      env = nil
      content = content.lines.map do |line|
        if line =~ /\A(development|test|staging|production):/
          env = $1.dup
        elsif line =~ /\A\S/ && line !~ /\A\s/
          env = nil
        end

        # A name that is one ERB expression, quoted or not, keeps it and gets
        # the suffix after its whole result. An in-memory SQLite database is
        # per process and needs none. Repairing an already-patched file also
        # leaves YAML anchors and aliases (which cannot be rewritten one line
        # at a time) as they were, so bootstrap keeps working on files that
        # never went through this pass before.
        if (env == "development" || env == "test") &&
          line !~ /workspace_(db_)?suffix/i &&
          (match = line.match(/\A(\s+database:\s*)(.+?)\s*$/)) &&
          match[2] !~ /\A(["'\'']?):memory:\1(\s+#.*)?\z/ &&
          (ENV["WORKSPACE_DATABASE_PATCH_MODE"] == "plain_names" || match[2] !~ /\A[&*]/) &&
          (!line.include?("<%") || (erb = match[2].match(/\A(["'\'']?)(<%=(?:(?!%>).)*%>)\1(\s+#.*)?\z/)))
          base = erb ? "(#{workspace_database_argument(erb[2])})" : workspace_database_base(match[2]).dump
          "#{match[1]}#{workspace_database_expression(base)}#{erb && erb[3]}\n"
        else
          line
        end
      end.join
    end

    if ENV["WORKSPACE_DATABASE_PATCH_MODE"] == "missing_suffixes"
      atomic_replace(path, content) unless content == original
      exit
    end

    content.gsub!(/<%=\s*ENV\[(["'\'' ])WORKSPACE_DB_SUFFIX\1\]\s*%>/, "<%= workspace_suffix %>")

    content = content.lines.map do |line|
      if (match = line.match(/\A(\s*database:\s*)<%=\s*workspace_database_name\.call\((.*),\s*(ENV\["WORKSPACE_DB_SUFFIX"\]\s*\|\|\s*ENV\["(?:DEV|TEST)_ENV_NUMBER"\]\s*\|\|\s*workspace_(?:db_)?suffix|ENV\["(?:DEV|TEST)_ENV_NUMBER"\]\s*\|\|\s*workspace_(?:db_)?suffix|workspace_(?:db_)?suffix\s*\+\s*ENV\["(?:DEV|TEST)_ENV_NUMBER"\]\.to_s)\)\s*%>\s*$/))
        suffix = match[3].sub("workspace_db_suffix", "workspace_suffix")
        "#{match[1]}#{workspace_database_expression(match[2], suffix)}\n"
      elsif (match = line.match(/\A(\s*database:\s*)<%=\s*workspace_database_name\.call\((.*)\)\s*%>\s*$/))
        "#{match[1]}#{workspace_database_expression(match[2])}\n"
      elsif (match = line.match(/\A(\s*database:\s*)(.+?)<%=\s*ENV\[(["'\''])(DEV_ENV_NUMBER|TEST_ENV_NUMBER)\3\]\s*\|\|\s*workspace_(?:db_)?suffix\s*%>\s*$/))
        database_argument = workspace_database_argument(match[2].strip)
        "#{match[1]}#{workspace_database_expression(database_argument, "ENV[#{match[4].dump}] || workspace_suffix")}\n"
      elsif (match = line.match(/\A(\s*database:\s*)(.+?)<%=\s*workspace_(?:db_)?suffix\s*%><%=\s*ENV\[(["'\''])(DEV_ENV_NUMBER|TEST_ENV_NUMBER)\3\]\s*%>\s*$/))
        database_argument = workspace_database_argument(match[2].strip)
        "#{match[1]}#{workspace_database_expression(database_argument, "workspace_suffix + ENV[#{match[4].dump}].to_s")}\n"
      elsif (match = line.match(/\A(\s*database:\s*)(.+?)<%=\s*workspace_(?:db_)?suffix\s*%>\s*$/))
        database_argument = workspace_database_argument(match[2].strip)
        "#{match[1]}#{workspace_database_expression(database_argument)}\n"
      else
        line
      end
    end.join

    helper_pattern = /\A<%\n(?:.*?workspace_identity_path\s*=|\s*require "json"\n\s*workspace_file = Rails\.root\.join\("\.workspace"\)).*?^\s*%>\n/m
    content = helper + content unless content.sub!(helper_pattern, helper)
    atomic_replace(path, content)
  '
}

patch_database_yml() {
  local db_yml="config/database.yml" _database_yml_checksum

  if [ ! -f "$db_yml" ]; then
    warn "config/database.yml not found — skipping database patch"
    return
  fi

  # Already uses the simple persisted-marker helper and quotes generated YAML.
  # A development or test database added after that patch, or a name an
  # older patch skipped, still needs the suffix.
  if grep -q 'workspace_file = Rails.root.join(".workspace")' "$db_yml" 2>/dev/null && \
    grep -q 'workspace_suffix = ENV\["WORKSPACE_DB_SUFFIX"\] ||' "$db_yml" 2>/dev/null && \
    grep -q 'workspace_file.file? ? "_#{workspace_file.read.strip}" : ""' "$db_yml" 2>/dev/null && \
    grep -q 'JSON.generate' "$db_yml" 2>/dev/null; then
    if command -v ruby >/dev/null 2>&1; then
      _database_yml_checksum=$(cksum < "$db_yml")
      install_workspace_suffix_helper missing_suffixes || return 1
      if [ "$(cksum < "$db_yml")" != "$_database_yml_checksum" ]; then
        ok "database.yml updated: suffixed development/test databases"
        return
      fi
    fi
    step "database.yml already supports workspace isolation"
    return
  fi

  # Upgrade a previous helper in place to the persisted .workspace contract.
  if grep -q 'workspace_identity_path =' "$db_yml" 2>/dev/null; then
    step "Upgrading stable workspace identity fallback in database.yml"
    install_workspace_suffix_helper || return 1
    ok "database.yml updated"
    return
  fi

  # Upgrade earlier Workspace patches so bare Rails commands use the same DB.
  if grep -q 'WORKSPACE_DB_SUFFIX' "$db_yml" 2>/dev/null; then
    step "Adding stable workspace identity fallback to database.yml"
    install_workspace_suffix_helper || return 1
    ok "database.yml updated"
    return
  fi

  # Inject WORKSPACE_DB_SUFFIX before existing ENV_NUMBER vars
  if grep -q 'DEV_ENV_NUMBER\|TEST_ENV_NUMBER' "$db_yml" 2>/dev/null; then
    step "Adding WORKSPACE_DB_SUFFIX to database.yml (preserving existing env vars)"
    install_workspace_suffix_helper legacy_env || return 1
    ok "database.yml updated"
    return
  fi

  # Also check for DB_SUFFIX (fireside pattern)
  if grep -q 'DB_SUFFIX' "$db_yml" 2>/dev/null; then
    step "database.yml already supports workspace isolation (DB_SUFFIX)"
    return
  fi

  step "Patching database.yml for workspace isolation"
  install_workspace_suffix_helper plain_names || return 1

  ok "database.yml patched"
}

# Prepare workspace-specific databases.
prepare_workspace_database() {
  local _database_environment _database_tasks
  _database_environment="$1"

  if RAILS_ENV="$_database_environment" bin/rails db:prepare; then
    return 0
  fi

  # Rails versions without db:prepare retain a data-preserving fallback. Only
  # use it when the task inventory succeeds and confirms the task is absent;
  # an actual db:prepare failure must still propagate.
  if _database_tasks=$(RAILS_ENV="$_database_environment" bin/rails --tasks 2>/dev/null) && \
    ! printf '%s\n' "$_database_tasks" | grep -q 'db:prepare'; then
    RAILS_ENV="$_database_environment" bin/rails db:create && \
      RAILS_ENV="$_database_environment" bin/rails db:migrate
    return
  fi

  return 1
}

create_workspace_databases() {
  if is_default_workspace; then
    return 0
  fi
  if [ "$WORKSPACE_NAME" = "default" ]; then
    err "Refusing to prepare databases with the reserved workspace name 'default'"
    return 1
  fi
  export WORKSPACE_DB_SUFFIX="_${WORKSPACE_NAME}"

  if [ -x bin/rails ]; then
    header "Preparing workspace databases"

    _prepare_failed=0

    step "Dev database"
    if prepare_workspace_database development; then
      ok "Dev database ready"
    else
      warn "Could not prepare dev database"
      _prepare_failed=1
    fi

    step "Test database"
    if prepare_workspace_database test; then
      ok "Test database ready"
    else
      warn "Could not prepare test database"
      _prepare_failed=1
    fi

    [ "$_prepare_failed" -eq 0 ] || return 1
  else
    step "No Rails executable — skipping database preparation"
  fi

  # Seed
  if [ -x bin/workspace-seed ]; then
    step "Seeding"
    bin/workspace-seed
    ok "Seeded"
  fi
}

# Check that every development and test database db:drop could remove in
# RAILS_ENV=$1 ends in the workspace suffix. Without the suffix (a branch or
# checkout whose database.yml was never patched), db:drop would remove the
# root checkout's databases, and SQLite files under the shared storage/ link.
# Uses the same configurations db:drop does; Rails before 6.1 lacks that API
# and is not checked. Returns nonzero, with a warning, when it is not safe.
workspace_databases_suffixed() {
  if ! _suffix_check=$(RAILS_ENV="$1" VERBOSE=false bin/rails runner '
    if ActiveRecord.version >= Gem::Version.new("6.1")
      suffix = ENV.fetch("WORKSPACE_DB_SUFFIX")
      %w[development test].each do |env|
        ActiveRecord::Base.configurations.configs_for(env_name: env).each do |db_config|
          name = db_config.database.to_s
          puts "workspace-unsuffixed: #{name}" unless name.end_with?(suffix) || name == ":memory:"
        end
      end
    end
    puts "workspace-suffix-checked"
  ' 2>&1) || ! printf '%s\n' "$_suffix_check" | grep -qx 'workspace-suffix-checked'; then
    warn "Could not check $1 database names — not dropping them"
    show_rails_errors "$_suffix_check"
    return 1
  fi
  _unsuffixed=$(printf '%s\n' "$_suffix_check" | sed -n 's/^workspace-unsuffixed: //p' | paste -sd ' ' -)
  if [ -n "$_unsuffixed" ]; then
    warn "Refusing to drop $1 databases without the $WORKSPACE_DB_SUFFIX suffix: $_unsuffixed"
    return 1
  fi
}

# Show the start of what Rails said when it failed.
show_rails_errors() {
  [ -z "$1" ] || printf '%s\n' "$1" | sed -n '1,5s/^/    /p'
}

# Drop RAILS_ENV=$1's databases if their names are safe, reporting the real
# result under the label $2, with what Rails said when it failed.
drop_workspace_database() {
  step "Dropping $2 database"
  workspace_databases_suffixed "$1" || return 1
  if { _drop_errors=$(RAILS_ENV="$1" bin/rails db:drop 2>&1 >&3 3>&-); } 3>&1; then
    ok "Dropped $2 database"
    return 0
  fi
  warn "Could not drop $2 database"
  show_rails_errors "$_drop_errors"
  return 1
}

# Drop workspace-specific databases, returning nonzero if any were left.
drop_workspace_databases() {
  if is_default_workspace; then
    return 0
  fi
  if [ "$WORKSPACE_NAME" = "default" ]; then
    err "Refusing to drop databases with the reserved workspace name 'default'"
    return 1
  fi

  [ -x bin/rails ] || return 0

  export WORKSPACE_DB_SUFFIX="_${WORKSPACE_NAME}"
  _drop_failed=0

  header "Dropping workspace databases"

  drop_workspace_database development dev || _drop_failed=1
  drop_workspace_database test test || _drop_failed=1

  [ "$_drop_failed" -eq 0 ]
}
