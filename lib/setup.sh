#!/usr/bin/env bash
# shellcheck shell=bash

cmd_setup_global() {
  local dest="${HOME}/.config/opencode"
  mkdir -p "${dest}/skills"
  local src
  for src in designer programmer adversarial-verifier coordinator pr-writer; do
    mkdir -p "${dest}/skills/${src}"
    if is_nix_store_symlink "${dest}/skills/${src}/SKILL.md"; then
      info "refuse to overwrite Nix symlink ${dest}/skills/${src}/SKILL.md"
      continue
    fi
    copy_file_safe "${HERD_TEAM_ROOT}/skills/${src}/SKILL.md" "${dest}/skills/${src}/SKILL.md"
  done

  if is_nix_store_symlink "${dest}/AGENTS.md"; then
    info "refuse to overwrite Nix symlink ${dest}/AGENTS.md"
  else
    write_file_safe "${dest}/AGENTS.md" "$(cat <<'EOF'
# herd-team global OpenCode rules

- Prefer evidence before the first edit.
- Do not weaken adversarial tests to get green.
- Ask when a requirement has two reasonable readings.
EOF
)"
  fi

  if is_nix_store_symlink "${dest}/opencode.json"; then
    info "refuse to overwrite Nix symlink ${dest}/opencode.json"
  elif [[ -e "${dest}/opencode.json" && "${FORCE}" -ne 1 ]]; then
    info "skip existing ${dest}/opencode.json"
  else
    copy_file_safe "${HERD_TEAM_ROOT}/examples/opencode.jsonc" "${dest}/opencode.jsonc"
  fi

  mkdir -p "${HOME}/.config/herd-team"
  copy_file_safe "${HERD_TEAM_ROOT}/team.conf" "${HOME}/.config/herd-team/team.conf"
  info "global setup complete"
}
