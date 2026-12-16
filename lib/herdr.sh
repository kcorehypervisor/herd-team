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

clamp_herdr_timeout() {
  local timeout="$1"
  # herdr 0.9.x rejects start/prompt timeouts outside (3000, 300000].
  if [[ ! "${timeout}" =~ ^[0-9]+$ ]]; then
    timeout=30000
  fi
  if (( timeout > 300000 )); then
    timeout=300000
  fi
  if (( timeout <= 3000 )); then
    timeout=30000
  fi
  printf '%s\n' "${timeout}"
}

herdr_agent_start() {
  local name="$1"
  local kind="$2"
  local pane="$3"
  local timeout="$4"
  timeout="$(clamp_herdr_timeout "${timeout}")"
  shift 4
  # A new pane is not an available shell until its prompt is up.
  # herdr 0.9.5 returns agent_pane_busy in that window.
  local attempt=0
  local err=""
  while (( attempt < 40 )); do
    if [[ $# -gt 0 ]]; then
      if err="$(herdr agent start "${name}" --kind "${kind}" --pane "${pane}" --timeout "${timeout}" -- "$@" 2>&1)"; then
        return 0
      fi
    else
      if err="$(herdr agent start "${name}" --kind "${kind}" --pane "${pane}" --timeout "${timeout}" 2>&1)"; then
        return 0
      fi
    fi
    if [[ "${err}" != *agent_pane_busy* ]]; then
      printf '%s\n' "${err}" >&2
      return 1
    fi
    attempt=$((attempt + 1))
    sleep 0.25
  done
  printf '%s\n' "${err}" >&2
  return 1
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
  # Callers still pass a role timeout. It is not a limit on the task.
  # herdr prompt --wait until idle returns "timeout" when the agent is
  # still working, and set -e then kills ht before the next role is prompted.
  # The handoff file is the completion signal. This wait only checks that
  # the line was accepted.
  local _timeout="$3"
  : "${_timeout}"
  local attempt=0
  local err=""
  while (( attempt < 4 )); do
    if err="$(herdr agent prompt "${target}" "${text}" --wait --until working --until blocked --until idle --until "done" --timeout 15000 2>&1)"; then
      return 0
    fi
    if [[ "${err}" != *agent_prompt_stalled* && "${err}" != *timeout* ]]; then
      printf '%s\n' "${err}" >&2
      return 1
    fi
    herdr agent send-keys "${target}" Enter >/dev/null 2>&1 || true
    if herdr agent wait "${target}" --until working --until blocked --until idle --until "done" --timeout 8000 >/dev/null 2>&1; then
      return 0
    fi
    attempt=$((attempt + 1))
    sleep 1
  done
  printf '%s\n' "${err}" >&2
  return 1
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
