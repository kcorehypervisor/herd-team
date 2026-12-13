#!/usr/bin/env bash
# shellcheck shell=bash

# Safe placeholder substitution without sed. Feature text may contain /, &, quotes, newlines.
# In bash ${var//pat/repl}, & in repl means the match — escape it.
escape_bash_repl() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//&/\\&}"
  printf '%s' "${s}"
}

render_template() {
  local template_file="$1"
  local out_file="$2"
  shift 2
  local content
  content="$(<"${template_file}")"

  local key value escaped
  while [[ $# -gt 0 ]]; do
    key="$1"
    value="$2"
    shift 2
    escaped="$(escape_bash_repl "${value}")"
    content="${content//\{\{${key}\}\}/${escaped}}"
  done

  mkdir -p "$(dirname "${out_file}")"
  printf '%s' "${content}" >"${out_file}"
}

write_role_opencode_config() {
  local clone_dir="$1"
  local role="$2"
  local model="$3"
  local workspace_agents="${4:-}"
  local out="${clone_dir}/.herd/opencode/${role}.json"
  mkdir -p "$(dirname "${out}")"

  local instructions_json="[]"
  if [[ -n "${workspace_agents}" && -f "${workspace_agents}" ]]; then
    instructions_json="$(jq -cn --arg p "${workspace_agents}" '[$p]')"
  fi

  jq -n \
    --arg model "${model}" \
    --argjson instructions "${instructions_json}" \
    '{
      "$schema": "https://opencode.ai/config.json",
      model: $model,
      permission: "allow",
      instructions: $instructions
    }' >"${out}"
  printf '%s\n' "${out}"
}
