#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

HERD_TEAM_ROOT="${HERD_TEAM_ROOT:-}"
if [[ -z "${HERD_TEAM_ROOT}" ]]; then
  HERD_TEAM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
export HERD_TEAM_ROOT
HERD_TEAM_TEMPLATES="${HERD_TEAM_TEMPLATES:-${HERD_TEAM_ROOT}/templates}"
export HERD_TEAM_TEMPLATES
HERD_TEAM_PROMPTS="${HERD_TEAM_PROMPTS:-${HERD_TEAM_ROOT}/prompts}"
export HERD_TEAM_PROMPTS
HERD_TEAM_VERSION="${HERD_TEAM_VERSION:-1}"

DRY_RUN=0
FORCE=0

die() {
  printf 'ht: %s\n' "$*" >&2
  exit 1
}

log() {
  printf 'ht: %s\n' "$*"
}

info() {
  printf 'ht: %s\n' "$*"
}

require_cmd() {
  local cmd
  for cmd in "$@"; do
    command -v "${cmd}" >/dev/null 2>&1 || die "missing required command: ${cmd}"
  done
}

abspath() {
  local path="$1"
  if [[ "${path}" = /* ]]; then
    printf '%s\n' "${path}"
  else
    printf '%s\n' "$(cd "$(dirname "${path}")" && pwd)/$(basename "${path}")"
  fi
}

canonical_path() {
  local path="$1"
  if command -v realpath >/dev/null 2>&1; then
    realpath -m "${path}"
  else
    readlink -f "${path}" 2>/dev/null || abspath "${path}"
  fi
}

slugify() {
  local text="$1"
  local slug
  slug="$(printf '%s' "${text}" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//; s/-+/-/g')"
  slug="${slug:0:48}"
  slug="${slug%-}"
  [[ -n "${slug}" ]] || slug="feature"
  printf '%s\n' "${slug}"
}

agent_name() {
  local prefix="$1"
  local slug="$2"
  local name="${prefix}-${slug}"
  name="$(printf '%s' "${name}" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9_-]+/-/g')"
  name="${name:0:32}"
  [[ "${name}" =~ ^[a-z][a-z0-9_-]{0,31}$ ]] || die "invalid agent name: ${name}"
  printf '%s\n' "${name}"
}

write_file_safe() {
  local path="$1"
  local content="$2"
  if [[ -e "${path}" && "${FORCE}" -ne 1 ]]; then
    info "skip existing ${path}"
    return 0
  fi
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    info "dry-run would write ${path}"
    return 0
  fi
  mkdir -p "$(dirname "${path}")"
  printf '%s' "${content}" >"${path}"
  info "created ${path}"
}

copy_file_safe() {
  local src="$1"
  local dst="$2"
  if [[ -e "${dst}" && "${FORCE}" -ne 1 ]]; then
    info "skip existing ${dst}"
    return 0
  fi
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    info "dry-run would copy ${src} -> ${dst}"
    return 0
  fi
  mkdir -p "$(dirname "${dst}")"
  cp "${src}" "${dst}"
  info "created ${dst}"
}

symlink_safe() {
  local target="$1"
  local link="$2"
  if [[ -e "${link}" || -L "${link}" ]]; then
    if [[ -L "${link}" ]]; then
      local current
      current="$(readlink "${link}")"
      if [[ "${current}" == "${target}" ]]; then
        info "skip existing ${link}"
        return 0
      fi
    fi
    if [[ "${FORCE}" -ne 1 ]]; then
      info "skip existing ${link}"
      return 0
    fi
    rm -f "${link}"
  fi
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    info "dry-run would symlink ${link} -> ${target}"
    return 0
  fi
  mkdir -p "$(dirname "${link}")"
  ln -s "${target}" "${link}"
  info "created ${link}"
}

is_nix_store_symlink() {
  local path="$1"
  [[ -L "${path}" ]] || return 1
  local target
  target="$(readlink "${path}")"
  [[ "${target}" == /nix/store/* ]]
}

find_workspace_root() {
  local dir="${1:-$(pwd)}"
  dir="$(canonical_path "${dir}")"
  while [[ "${dir}" != "/" ]]; do
    if [[ -f "${dir}/.herd-workspace.json" ]]; then
      printf '%s\n' "${dir}"
      return 0
    fi
    dir="$(dirname "${dir}")"
  done
  return 1
}

find_project_root() {
  local dir="${1:-$(pwd)}"
  dir="$(canonical_path "${dir}")"
  if git -C "${dir}" rev-parse --show-toplevel >/dev/null 2>&1; then
    git -C "${dir}" rev-parse --show-toplevel
    return 0
  fi
  return 1
}

parse_global_flags() {
  local -a kept=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run)
        DRY_RUN=1
        shift
        ;;
      --force)
        FORCE=1
        shift
        ;;
      --)
        shift
        kept+=("$@")
        break
        ;;
      *)
        kept+=("$1")
        shift
        ;;
    esac
  done
  if [[ ${#kept[@]} -gt 0 ]]; then
    printf '%s\0' "${kept[@]}"
  fi
}
