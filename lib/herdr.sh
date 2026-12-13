#!/usr/bin/env bash
# shellcheck shell=bash

herdr_json() {
  herdr "$@"
}

herdr_workspace_create() {
  local cwd="$1"
  local label="$2"
  herdr workspace create --cwd "${cwd}" --label "${label}" --no-focus
}

herdr_workspace_list() {
  herdr workspace list
}

herdr_workspace_close() {
  local id="$1"
  herdr workspace close "${id}"
}

herdr_pane_split() {
  local pane_id="$1"
  local direction="$2"
  local cwd="$3"
  shift 3
  local -a env_args=()
  local arg
  for arg in "$@"; do
    env_args+=(--env "${arg}")
  done
  herdr pane split "${pane_id}" --direction "${direction}" --cwd "${cwd}" --no-focus "${env_args[@]}"
}

herdr_pane_close() {
  local pane_id="$1"
  herdr pane close "${pane_id}"
}

herdr_agent_start() {
  local name="$1"
  local kind="$2"
  local pane="$3"
  local timeout="$4"
  shift 4
  if [[ $# -gt 0 ]]; then
    herdr agent start "${name}" --kind "${kind}" --pane "${pane}" --timeout "${timeout}" -- "$@"
  else
    herdr agent start "${name}" --kind "${kind}" --pane "${pane}" --timeout "${timeout}"
  fi
}

herdr_agent_start_role() {
  local role="$1"
  local name="$2"
  local pane="$3"
  local kind timeout raw
  kind="$(role_kind "${role}")"
  timeout="$(role_timeout "${role}")"
  raw="$(role_start_argv "${role}")"
  local -a extra=()
  if [[ -n "${raw}" ]]; then
    # Intentional word-split of configured argv (e.g. "opus" or "sol").
    # shellcheck disable=SC2206
    extra=(${raw})
    herdr_agent_start "${name}" "${kind}" "${pane}" "${timeout}" "${extra[@]}" >/dev/null
  else
    herdr_agent_start "${name}" "${kind}" "${pane}" "${timeout}" >/dev/null
  fi
}

herdr_agent_prompt_wait() {
  local target="$1"
  local text="$2"
  local timeout="$3"
  herdr agent prompt "${target}" "${text}" --wait --timeout "${timeout}" >/dev/null
}

herdr_agent_list() {
  herdr agent list
}

extract_root_pane() {
  jq -r '.result.root_pane.pane_id'
}

extract_split_pane() {
  jq -r '.result.pane.pane_id'
}

extract_workspace_id() {
  jq -r '.result.workspace.workspace_id'
}

find_herdr_workspace_by_label() {
  local label="$1"
  herdr_workspace_list | jq -r --arg label "${label}" '
    (.result.workspaces // .result // [])
    | if type == "array" then . else (.workspaces // []) end
    | map(select(.label == $label))
    | .[0].workspace_id // empty
  '
}
