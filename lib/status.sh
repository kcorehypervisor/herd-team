#!/usr/bin/env bash
# shellcheck shell=bash

run_dir() {
  local project_root="$1"
  local slug="$2"
  printf '%s/.herd/runs/%s\n' "${project_root}" "${slug}"
}

ensure_run_dir() {
  local dir
  dir="$(run_dir "$1" "$2")"
  mkdir -p "${dir}" "${dir}/log"
  printf '%s\n' "${dir}"
}

set_status() {
  local project_root="$1"
  local slug="$2"
  local status="$3"
  local dir
  dir="$(ensure_run_dir "${project_root}" "${slug}")"
  # Wait loops call this every second. Log a status only when it changes.
  if [[ -f "${dir}/status" && "$(cat "${dir}/status")" == "${status}" ]]; then
    return 0
  fi
  printf '%s\n' "${status}" >"${dir}/status"
  printf '%s %s\n' "$(date -Iseconds)" "${status}" >>"${dir}/log/events.log"
}

get_status() {
  local project_root="$1"
  local slug="$2"
  local file
  file="$(run_dir "${project_root}" "${slug}")/status"
  if [[ -f "${file}" ]]; then
    cat "${file}"
  else
    printf 'unknown\n'
  fi
}

set_pr_url() {
  local project_root="$1"
  local slug="$2"
  local url="$3"
  local dir
  dir="$(ensure_run_dir "${project_root}" "${slug}")"
  printf '%s\n' "${url}" >"${dir}/pr-url"
}

get_pr_url() {
  local project_root="$1"
  local slug="$2"
  local file
  file="$(run_dir "${project_root}" "${slug}")/pr-url"
  [[ -f "${file}" ]] && cat "${file}" || true
}

append_log() {
  local project_root="$1"
  local slug="$2"
  shift 2
  local dir
  dir="$(ensure_run_dir "${project_root}" "${slug}")"
  printf '%s %s\n' "$(date -Iseconds)" "$*" >>"${dir}/log/events.log"
}

write_meta() {
  local project_root="$1"
  local slug="$2"
  local key="$3"
  local value="$4"
  local dir
  dir="$(ensure_run_dir "${project_root}" "${slug}")"
  printf '%s\n' "${value}" >"${dir}/${key}"
}

read_meta() {
  local project_root="$1"
  local slug="$2"
  local key="$3"
  local file
  file="$(run_dir "${project_root}" "${slug}")/${key}"
  [[ -f "${file}" ]] && cat "${file}" || true
}
