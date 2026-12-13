#!/usr/bin/env bash
# shellcheck shell=bash

cmd_ws_new() {
  local path=""
  local name=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name)
        name="$2"
        shift 2
        ;;
      --dry-run|--force)
        shift
        ;;
      *)
        path="$1"
        shift
        ;;
    esac
  done
  [[ -n "${path}" ]] || die "usage: ht ws new <path> [--name N]"
  path="$(canonical_path "${path}")"
  [[ -n "${name}" ]] || name="$(basename "${path}")"

  if [[ "${DRY_RUN}" -eq 1 ]]; then
    info "dry-run would create workspace ${name} at ${path}"
    return 0
  fi
  mkdir -p "${path}/.agents/skills/workspace-rules"
  local created
  created="$(date -Iseconds)"
  jq -n \
    --arg name "${name}" \
    --arg created "${created}" \
    --arg path "${path}" \
    '{name:$name, created:$created, path:$path, projects:[]}' >"${path}/.herd-workspace.json"

  copy_file_safe "${HERD_TEAM_TEMPLATES}/workspace-AGENTS.md" "${path}/AGENTS.md"
  copy_file_safe "${HERD_TEAM_TEMPLATES}/skills/workspace-rules/SKILL.md" "${path}/.agents/skills/workspace-rules/SKILL.md"
  symlink_safe AGENTS.md "${path}/CLAUDE.md"
  symlink_safe AGENTS.md "${path}/GEMINI.md"
  symlink_safe ../.agents/skills "${path}/.opencode/skills"
  symlink_safe ../.agents/skills "${path}/.claude/skills"
  symlink_safe ../.agents/skills "${path}/.codex/skills"
  symlink_safe ../.agents/skills "${path}/.gemini/skills"
  info "workspace ${name} ready at ${path}"
}

cmd_ws_adopt() {
  local path=""
  local depth="${WS_SCAN_DEPTH:-1}"
  local adopt_projects=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --depth)
        depth="$2"
        shift 2
        ;;
      --adopt-projects)
        adopt_projects=1
        shift
        ;;
      --dry-run|--force)
        shift
        ;;
      *)
        path="$1"
        shift
        ;;
    esac
  done
  [[ -n "${path}" ]] || die "usage: ht ws adopt <path>"
  path="$(canonical_path "${path}")"
  [[ -d "${path}" ]] || die "not a directory: ${path}"

  if [[ ! -f "${path}/.herd-workspace.json" ]]; then
    cmd_ws_new "${path}"
  else
    copy_file_safe "${HERD_TEAM_TEMPLATES}/workspace-AGENTS.md" "${path}/AGENTS.md"
    mkdir -p "${path}/.agents/skills/workspace-rules"
    copy_file_safe "${HERD_TEAM_TEMPLATES}/skills/workspace-rules/SKILL.md" "${path}/.agents/skills/workspace-rules/SKILL.md"
    symlink_safe AGENTS.md "${path}/CLAUDE.md"
    symlink_safe AGENTS.md "${path}/GEMINI.md"
    symlink_safe ../.agents/skills "${path}/.opencode/skills"
    symlink_safe ../.agents/skills "${path}/.claude/skills"
    symlink_safe ../.agents/skills "${path}/.codex/skills"
    symlink_safe ../.agents/skills "${path}/.gemini/skills"
  fi

  local -a repos=()
  local dir
  while IFS= read -r -d '' dir; do
    repos+=("$(dirname "${dir}")")
  done < <(find "${path}" -mindepth 1 -maxdepth "${depth}" -type d -name .git -print0 2>/dev/null)

  local repo name rel
  local manifest="${path}/.herd-workspace.json"
  for repo in "${repos[@]:-}"; do
    name="$(basename "${repo}")"
    rel="${repo#"${path}"/}"
    jq --arg name "${name}" --arg path "${rel}" '
      .projects = ((.projects // []) + [{name:$name, path:$path}] | unique_by(.path))
    ' "${manifest}" >"${manifest}.tmp"
    if [[ "${DRY_RUN}" -eq 1 ]]; then
      rm -f "${manifest}.tmp"
      info "dry-run would register ${rel}"
    else
      mv "${manifest}.tmp" "${manifest}"
      info "registered ${rel}"
    fi
    if [[ "${adopt_projects}" -eq 1 ]]; then
      (cd "${repo}" && cmd_project_adopt .)
    fi
  done
}

cmd_ws_sync() {
  load_config
  local name="${1:-}"
  local root="${WORKSPACE_ROOT}"
  local ws=""
  if [[ -n "${name}" ]]; then
    ws="$(canonical_path "${root}/${name}")"
  else
    ws="$(find_workspace_root "$(pwd)")" || die "not inside a workspace; pass a name"
  fi
  [[ -f "${ws}/.herd-workspace.json" ]] || die "missing .herd-workspace.json in ${ws}"

  local url path_rel dest
  while IFS=$'\t' read -r path_rel url; do
    [[ -n "${path_rel}" ]] || continue
    dest="${ws}/${path_rel}"
    if [[ -d "${dest}/.git" ]]; then
      info "ok ${path_rel}"
      continue
    fi
    if [[ -z "${url}" || "${url}" == "null" ]]; then
      info "drift missing url for ${path_rel}"
      continue
    fi
    if [[ "${DRY_RUN}" -eq 1 ]]; then
      info "dry-run would clone ${url} -> ${dest}"
      continue
    fi
    git clone "${url}" "${dest}"
    info "cloned ${path_rel}"
  done < <(jq -r '.projects[]? | [.path, (.url // "")] | @tsv' "${ws}/.herd-workspace.json")
}

cmd_ws_open() {
  local name="${1:-}"
  local ws
  if [[ -n "${name}" ]]; then
    load_config
    ws="$(canonical_path "${WORKSPACE_ROOT}/${name}")"
  else
    ws="$(find_workspace_root "$(pwd)")" || die "not inside a workspace"
  fi
  [[ -f "${ws}/.herd-workspace.json" ]] || die "missing workspace manifest"
  require_cmd herdr jq
  local ws_name project_path project_name label existing
  ws_name="$(jq -r '.name' "${ws}/.herd-workspace.json")"
  while IFS= read -r project_path; do
    [[ -n "${project_path}" ]] || continue
    local full="${ws}/${project_path}"
    [[ -d "${full}" ]] || continue
    project_name="$(basename "${full}")"
    label="${ws_name}/${project_name}"
    existing="$(find_herdr_workspace_by_label "${label}" || true)"
    if [[ -n "${existing}" ]]; then
      info "reuse herdr workspace ${label} (${existing})"
      continue
    fi
    if [[ "${DRY_RUN}" -eq 1 ]]; then
      info "dry-run would create herdr workspace ${label}"
      continue
    fi
    herdr_workspace_create "${full}" "${label}" >/dev/null
    info "opened herdr workspace ${label}"
  done < <(jq -r '.projects[]?.path' "${ws}/.herd-workspace.json")
}

cmd_ws_list() {
  load_config
  local root="${WORKSPACE_ROOT}"
  [[ -d "${root}" ]] || die "workspace root missing: ${root}"
  local dir
  printf 'name\tpath\tprojects\n'
  for dir in "${root}"/*; do
    [[ -d "${dir}" ]] || continue
    if [[ -f "${dir}/.herd-workspace.json" ]]; then
      jq -r '[.name, .path, ((.projects // [])|length|tostring)] | @tsv' "${dir}/.herd-workspace.json"
    fi
  done
}

cmd_ws_status() {
  local ws
  ws="$(find_workspace_root "$(pwd)")" || die "not inside a workspace"
  printf 'project\tbranch\tdirty\truns\n'
  local project_path full branch dirty runs
  while IFS= read -r project_path; do
    full="${ws}/${project_path}"
    [[ -d "${full}/.git" ]] || continue
    branch="$(git -C "${full}" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
    if [[ -n "$(git -C "${full}" status --porcelain 2>/dev/null)" ]]; then
      dirty=yes
    else
      dirty=no
    fi
    runs=0
    if [[ -d "${full}/.herd/runs" ]]; then
      runs="$(find "${full}/.herd/runs" -mindepth 1 -maxdepth 1 -type d | wc -l)"
    fi
    printf '%s\t%s\t%s\t%s\n' "${project_path}" "${branch}" "${dirty}" "${runs}"
  done < <(jq -r '.projects[]?.path' "${ws}/.herd-workspace.json")
}

cmd_ws() {
  local sub="${1:-}"
  shift || true
  case "${sub}" in
    new) cmd_ws_new "$@" ;;
    adopt) cmd_ws_adopt "$@" ;;
    sync) cmd_ws_sync "$@" ;;
    open) cmd_ws_open "$@" ;;
    list) cmd_ws_list "$@" ;;
    status) cmd_ws_status "$@" ;;
    *) die "usage: ht ws <new|adopt|sync|open|list|status>" ;;
  esac
}
