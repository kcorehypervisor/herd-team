#!/usr/bin/env bash
# shellcheck shell=bash

link_global_harness_files() {
  local canon="${HOME}/.config/herd-team"
  local skill
  symlink_safe "${canon}/rules/AGENTS.md" "${HOME}/.config/opencode/AGENTS.md"
  symlink_safe "${canon}/rules/AGENTS.md" "${HOME}/.claude/CLAUDE.md"
  symlink_safe "${canon}/rules/AGENTS.md" "${HOME}/.codex/AGENTS.md"
  symlink_safe "${canon}/rules/AGENTS.md" "${HOME}/.gemini/GEMINI.md"

  symlink_safe "${canon}/memory/shared.md" "${HOME}/.config/opencode/memory/shared.md"
  symlink_safe "${canon}/memory/shared.md" "${HOME}/.claude/memory/shared.md"
  symlink_safe "${canon}/memory/shared.md" "${HOME}/.codex/memory/shared.md"
  symlink_safe "${canon}/memory/shared.md" "${HOME}/.gemini/memory/shared.md"

  for skill in designer programmer adversarial-verifier coordinator pr-writer; do
    symlink_safe "${canon}/skills/${skill}/SKILL.md" "${HOME}/.config/opencode/skills/${skill}/SKILL.md"
    symlink_safe "${canon}/skills/${skill}/SKILL.md" "${HOME}/.claude/skills/${skill}/SKILL.md"
    symlink_safe "${canon}/skills/${skill}/SKILL.md" "${HOME}/.codex/skills/${skill}/SKILL.md"
    symlink_safe "${canon}/skills/${skill}/SKILL.md" "${HOME}/.gemini/skills/${skill}/SKILL.md"
    symlink_safe "${canon}/skills/${skill}/SKILL.md" "${HOME}/.agents/skills/${skill}/SKILL.md"
  done
}

cmd_setup_global() {
  local dest="${HOME}/.config/herd-team"
  mkdir -p "${dest}/skills" "${dest}/rules" "${dest}/memory"

  copy_file_safe "${HERD_TEAM_ROOT}/rules/AGENTS.md" "${dest}/rules/AGENTS.md"
  copy_file_safe "${HERD_TEAM_ROOT}/memory/shared.md" "${dest}/memory/shared.md"
  local src
  for src in designer programmer adversarial-verifier coordinator pr-writer; do
    copy_file_safe "${HERD_TEAM_ROOT}/skills/${src}/SKILL.md" "${dest}/skills/${src}/SKILL.md"
  done
  copy_file_safe "${HERD_TEAM_ROOT}/team.conf" "${dest}/team.conf"

  if is_nix_store_symlink "${HOME}/.config/opencode/opencode.json"; then
    info "refuse to overwrite Nix symlink ${HOME}/.config/opencode/opencode.json"
  elif [[ -e "${HOME}/.config/opencode/opencode.json" && "${FORCE}" -ne 1 ]]; then
    info "skip existing ${HOME}/.config/opencode/opencode.json"
  else
    copy_file_safe "${HERD_TEAM_ROOT}/examples/opencode.jsonc" "${HOME}/.config/opencode/opencode.jsonc"
  fi

  link_global_harness_files
  info "global setup complete"
}
