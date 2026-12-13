#!/usr/bin/env bash
# shellcheck shell=bash

detect_test_cmd() {
  local root="$1"
  if [[ -f "${root}/package.json" ]] && jq -e '.scripts.test' "${root}/package.json" >/dev/null 2>&1; then
    printf 'npm test\n'
    return 0
  fi
  if [[ -f "${root}/Cargo.toml" ]]; then
    printf 'cargo test\n'
    return 0
  fi
  if [[ -f "${root}/pyproject.toml" ]]; then
    printf 'pytest\n'
    return 0
  fi
  if [[ -f "${root}/go.mod" ]]; then
    printf 'go test ./...\n'
    return 0
  fi
  if [[ -f "${root}/Makefile" ]] && grep -qE '^test:' "${root}/Makefile"; then
    printf 'make test\n'
    return 0
  fi
  if [[ -f "${root}/flake.nix" ]]; then
    printf 'nix flake check\n'
    return 0
  fi
  return 1
}

seed_project_files() {
  local root="$1"
  copy_file_safe "${HERD_TEAM_TEMPLATES}/AGENTS.md" "${root}/AGENTS.md"
  copy_file_safe "${HERD_TEAM_TEMPLATES}/MEMORY.md" "${root}/MEMORY.md"
  symlink_safe AGENTS.md "${root}/CLAUDE.md"
  symlink_safe AGENTS.md "${root}/GEMINI.md"
  local skill
  for skill in designer programmer adversarial-verifier coordinator pr-writer; do
    copy_file_safe "${HERD_TEAM_ROOT}/skills/${skill}/SKILL.md" "${root}/.agents/skills/${skill}/SKILL.md"
  done
  symlink_safe ../.agents/skills "${root}/.claude/skills"
  symlink_safe ../.agents/skills "${root}/.codex/skills"
  symlink_safe ../.agents/skills "${root}/.gemini/skills"
  symlink_safe ../.agents/skills "${root}/.opencode/skills"
  copy_file_safe "${HERD_TEAM_TEMPLATES}/herd-team.conf" "${root}/.herd-team.conf"
  if [[ "${DRY_RUN}" -ne 1 ]]; then
    mkdir -p "${root}/tests/adversarial"
    [[ -f "${root}/tests/adversarial/.gitkeep" ]] || : >"${root}/tests/adversarial/.gitkeep"
  fi

  # Prefer .git/info/exclude for .herd/
  if [[ -d "${root}/.git" ]]; then
    local exclude="${root}/.git/info/exclude"
    mkdir -p "$(dirname "${exclude}")"
    if ! grep -qxF '.herd/' "${exclude}" 2>/dev/null; then
      if [[ "${DRY_RUN}" -eq 1 ]]; then
        info "dry-run would add .herd/ to ${exclude}"
      else
        printf '.herd/\n' >>"${exclude}"
        info "excluded .herd/ in ${exclude}"
      fi
    fi
  fi

  # Example opencode as ignored local file
  if [[ ! -e "${root}/opencode.json" && ! -e "${root}/opencode.jsonc" ]]; then
    if [[ -f "${HERD_TEAM_ROOT}/examples/opencode.jsonc" ]]; then
      copy_file_safe "${HERD_TEAM_ROOT}/examples/opencode.jsonc" "${root}/opencode.jsonc"
    fi
  fi
  if [[ -f "${root}/.gitignore" ]]; then
    if ! grep -qxF 'opencode.json' "${root}/.gitignore" 2>/dev/null; then
      if [[ "${DRY_RUN}" -ne 1 ]]; then
        printf '\nopencode.json\nopencode.jsonc\n.opencode/\n.env\n' >>"${root}/.gitignore"
      fi
    fi
  fi
}

register_in_workspace() {
  local root="$1"
  local ws
  ws="$(find_workspace_root "${root}")" || return 0
  local name rel
  name="$(basename "${root}")"
  rel="${root#"${ws}"/}"
  jq --arg name "${name}" --arg path "${rel}" '
    .projects = ((.projects // []) + [{name:$name, path:$path}] | unique_by(.path))
  ' "${ws}/.herd-workspace.json" >"${ws}/.herd-workspace.json.tmp"
  mv "${ws}/.herd-workspace.json.tmp" "${ws}/.herd-workspace.json"
  info "registered ${rel} in workspace"
}

cmd_project_new() {
  local name=""
  local ws=""
  local github=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --ws)
        ws="$2"
        shift 2
        ;;
      --github)
        github="$2"
        shift 2
        ;;
      --dry-run|--force)
        shift
        ;;
      *)
        name="$1"
        shift
        ;;
    esac
  done
  [[ -n "${name}" ]] || die "usage: ht project new <name> [--ws W] [--github private|public]"
  load_config
  require_cmd git

  local parent dest
  if [[ -n "${ws}" ]]; then
    parent="$(canonical_path "${WORKSPACE_ROOT}/${ws}")"
  elif parent="$(find_workspace_root "$(pwd)")"; then
    :
  else
    parent="$(pwd)"
  fi
  dest="${parent}/${name}"
  if [[ -e "${dest}" && "${FORCE}" -ne 1 ]]; then
    die "exists: ${dest} (use --force)"
  fi
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    info "dry-run would create project ${dest}"
    return 0
  fi
  mkdir -p "${dest}"
  git -C "${dest}" init -b main
  seed_project_files "${dest}"
  if [[ ! -f "${dest}/.gitignore" ]]; then
    printf '.herd/\nopencode.json\nopencode.jsonc\n.opencode/\n.env\n' >"${dest}/.gitignore"
  fi
  git -C "${dest}" add -A
  git -C "${dest}" commit -m "chore: initial herd-team project"
  if [[ -n "${github}" ]]; then
    require_cmd gh
    local visibility
    visibility="${github}"
    gh repo create "${name}" --source "${dest}" "--${visibility}" --push
  fi
  register_in_workspace "${dest}"
  if command -v herdr >/dev/null 2>&1; then
    local label
    if [[ -f "${parent}/.herd-workspace.json" ]]; then
      label="$(jq -r '.name' "${parent}/.herd-workspace.json")/${name}"
    else
      label="${name}"
    fi
    herdr_workspace_create "${dest}" "${label}" >/dev/null || true
  fi
  info "project ready at ${dest}"
}

cmd_project_import() {
  local url=""
  local ws=""
  local name=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --ws)
        ws="$2"
        shift 2
        ;;
      --name)
        name="$2"
        shift 2
        ;;
      --dry-run|--force)
        shift
        ;;
      *)
        url="$1"
        shift
        ;;
    esac
  done
  [[ -n "${url}" ]] || die "usage: ht project import <git-url> [--ws W] [--name N]"
  load_config
  local parent
  if [[ -n "${ws}" ]]; then
    parent="$(canonical_path "${WORKSPACE_ROOT}/${ws}")"
  else
    parent="$(find_workspace_root "$(pwd)")" || die "not in a workspace; pass --ws"
  fi
  [[ -n "${name}" ]] || name="$(basename "${url}" .git)"
  local dest="${parent}/${name}"
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    info "dry-run would clone ${url} -> ${dest}"
    return 0
  fi
  git clone "${url}" "${dest}"
  (cd "${dest}" && FORCE=0 cmd_project_adopt .)
}

cmd_project_adopt() {
  local path="."
  local open_pr=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --pr) open_pr=1; shift ;;
      --dry-run|--force) shift ;;
      *) path="$1"; shift ;;
    esac
  done
  path="$(canonical_path "${path}")"
  git -C "${path}" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not a git repo: ${path}"
  require_cmd git

  local default_branch
  default_branch="$(git -C "${path}" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's@^origin/@@' || true)"
  [[ -n "${default_branch}" ]] || default_branch="$(git -C "${path}" rev-parse --abbrev-ref HEAD)"

  if [[ "${DRY_RUN}" -eq 1 ]]; then
    info "dry-run would adopt ${path} on chore/herd-team-adopt"
    detect_test_cmd "${path}" >/dev/null && info "dry-run proposed TEST_CMD=$(detect_test_cmd "${path}")" || true
    return 0
  fi

  local branch="chore/herd-team-adopt"
  local checkout_err
  checkout_err="$(mktemp)"
  if ! git -C "${path}" checkout -B "${branch}" 2>"${checkout_err}"; then
    if grep -q 'already used by worktree' "${checkout_err}"; then
      branch="chore/herd-team-adopt-$(basename "${path}")"
      git -C "${path}" checkout -B "${branch}"
    else
      cat "${checkout_err}" >&2
      rm -f "${checkout_err}"
      die "checkout ${branch} failed in ${path}"
    fi
  fi
  rm -f "${checkout_err}"
  seed_project_files "${path}"

  local proposed=""
  if proposed="$(detect_test_cmd "${path}")"; then
    info "proposed TEST_CMD=${proposed}"
    info "set it in .herd-team.conf if you accept"
  fi

  if [[ -n "$(git -C "${path}" status --porcelain)" ]]; then
    git -C "${path}" add AGENTS.md CLAUDE.md GEMINI.md MEMORY.md .herd-team.conf tests/adversarial .agents .claude .codex .gemini 2>/dev/null || true
    if [[ -n "$(git -C "${path}" diff --cached --name-only)" ]]; then
      git -C "${path}" commit -m "chore: adopt herd-team scaffolding"
    fi
  fi

  # Never commit on default branch: we are on chore/herd-team-adopt
  local current
  current="$(git -C "${path}" rev-parse --abbrev-ref HEAD)"
  [[ "${current}" != "${default_branch}" ]] || die "refuse to leave changes on default branch ${default_branch}"

  register_in_workspace "${path}"
  if [[ "${open_pr}" -eq 1 ]]; then
    require_cmd gh
    git -C "${path}" push -u origin HEAD
    gh pr create --base "${default_branch}" --head chore/herd-team-adopt --title "chore: adopt herd-team" --body "Adds herd-team scaffolding without touching the default branch."
  fi
  info "adopted ${path}"
}

cmd_project_upgrade() {
  local path="${1:-.}"
  path="$(canonical_path "${path}")"
  [[ -f "${path}/AGENTS.md" ]] || die "no AGENTS.md in ${path}"
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    diff -u "${path}/AGENTS.md" "${HERD_TEAM_TEMPLATES}/AGENTS.md" || true
    return 0
  fi
  info "diff against templates:"
  diff -u "${path}/AGENTS.md" "${HERD_TEAM_TEMPLATES}/AGENTS.md" || true
  printf 'Apply template AGENTS.md? [y/N] '
  local ans
  read -r ans
  if [[ "${ans}" == "y" || "${ans}" == "Y" ]]; then
    FORCE=1 copy_file_safe "${HERD_TEAM_TEMPLATES}/AGENTS.md" "${path}/AGENTS.md"
  fi
}

cmd_project() {
  local sub="${1:-}"
  shift || true
  case "${sub}" in
    new) cmd_project_new "$@" ;;
    import) cmd_project_import "$@" ;;
    adopt) cmd_project_adopt "$@" ;;
    upgrade) cmd_project_upgrade "$@" ;;
    *) die "usage: ht project <new|import|adopt|upgrade>" ;;
  esac
}
