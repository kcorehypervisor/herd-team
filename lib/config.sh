#!/usr/bin/env bash
# shellcheck shell=bash

herd_team_set_defaults() {
  BASE_BRANCH="${BASE_BRANCH:-main}"
  MAX_ROUNDS="${MAX_ROUNDS:-3}"
  MAX_PARALLEL="${MAX_PARALLEL:-0}"
  BLOCK_WAIT="${BLOCK_WAIT:-300}"
  OPEN_PR="${OPEN_PR:-1}"
  DESIGN_APPROVAL="${DESIGN_APPROVAL:-0}"
  ADV_TEST_DIR="${ADV_TEST_DIR:-tests/adversarial}"
  TEST_CMD="${TEST_CMD:-}"
  WORKSPACE_ROOT="${WORKSPACE_ROOT:-/mnt/data/dev}"
  WS_SCAN_DEPTH="${WS_SCAN_DEPTH:-1}"
  DESIGNER_KIND="${DESIGNER_KIND:-opencode}"
  DESIGNER_MODEL="${DESIGNER_MODEL:-claude-agent/opus}"
  DESIGNER_ARGS="${DESIGNER_ARGS:-}"
  DESIGNER_TIMEOUT="${DESIGNER_TIMEOUT:-600000}"
  PROGRAMMER_KIND="${PROGRAMMER_KIND:-opencode}"
  PROGRAMMER_MODEL="${PROGRAMMER_MODEL:-deepseek/deepseek-v4-pro}"
  PROGRAMMER_ARGS="${PROGRAMMER_ARGS:-}"
  PROGRAMMER_TIMEOUT="${PROGRAMMER_TIMEOUT:-900000}"
  VERIFIER_KIND="${VERIFIER_KIND:-opencode}"
  VERIFIER_MODEL="${VERIFIER_MODEL:-claude-agent/opus}"
  VERIFIER_ARGS="${VERIFIER_ARGS:-}"
  VERIFIER_TIMEOUT="${VERIFIER_TIMEOUT:-600000}"
  COORDINATOR_KIND="${COORDINATOR_KIND:-opencode}"
  COORDINATOR_MODEL="${COORDINATOR_MODEL:-claude-agent/opus}"
  COORDINATOR_ARGS="${COORDINATOR_ARGS:-}"
  COORDINATOR_TIMEOUT="${COORDINATOR_TIMEOUT:-600000}"
  MERGE_POLL_INTERVAL="${MERGE_POLL_INTERVAL:-30}"
  HUMAN_REVIEW_POLL_INTERVAL="${HUMAN_REVIEW_POLL_INTERVAL:-60}"
}

load_conf_file() {
  local file="$1"
  [[ -f "${file}" ]] || return 0
  # shellcheck disable=SC1090
  set -a
  # shellcheck disable=SC1090
  source "${file}"
  set +a
}

load_config() {
  local project_root="${1:-}"
  # Preserve explicit environment overrides for automation/tests.
  local env_max_rounds="${MAX_ROUNDS-}"
  local env_block_wait="${BLOCK_WAIT-}"
  local env_open_pr="${OPEN_PR-}"
  local env_human_poll="${HUMAN_REVIEW_POLL_INTERVAL-}"
  local env_merge_poll="${MERGE_POLL_INTERVAL-}"
  local env_design_approval="${DESIGN_APPROVAL-}"

  herd_team_set_defaults
  load_conf_file "${HERD_TEAM_ROOT}/team.conf"
  load_conf_file "${HOME}/.config/herd-team/team.conf"
  if [[ -n "${project_root}" && -f "${project_root}/.herd-team.conf" ]]; then
    load_conf_file "${project_root}/.herd-team.conf"
  fi

  [[ -n "${env_max_rounds}" ]] && MAX_ROUNDS="${env_max_rounds}"
  [[ -n "${env_block_wait}" ]] && BLOCK_WAIT="${env_block_wait}"
  [[ -n "${env_open_pr}" ]] && OPEN_PR="${env_open_pr}"
  [[ -n "${env_human_poll}" ]] && HUMAN_REVIEW_POLL_INTERVAL="${env_human_poll}"
  [[ -n "${env_merge_poll}" ]] && MERGE_POLL_INTERVAL="${env_merge_poll}"
  [[ -n "${env_design_approval}" ]] && DESIGN_APPROVAL="${env_design_approval}"

  if [[ "${PROGRAMMER_KIND}" == "${VERIFIER_KIND}" && "${PROGRAMMER_MODEL}" == "${VERIFIER_MODEL}" && "${PROGRAMMER_ARGS}" == "${VERIFIER_ARGS}" ]]; then
    die "programmer and verifier must differ (kind/model/args)"
  fi
}

role_model() {
  local role="$1"
  case "${role}" in
    designer) printf '%s\n' "${DESIGNER_MODEL}" ;;
    programmer) printf '%s\n' "${PROGRAMMER_MODEL}" ;;
    verifier) printf '%s\n' "${VERIFIER_MODEL}" ;;
    coordinator) printf '%s\n' "${COORDINATOR_MODEL}" ;;
    *) die "unknown role: ${role}" ;;
  esac
}

role_kind() {
  local role="$1"
  case "${role}" in
    designer) printf '%s\n' "${DESIGNER_KIND}" ;;
    programmer) printf '%s\n' "${PROGRAMMER_KIND}" ;;
    verifier) printf '%s\n' "${VERIFIER_KIND}" ;;
    coordinator) printf '%s\n' "${COORDINATOR_KIND}" ;;
    *) die "unknown role: ${role}" ;;
  esac
}

role_timeout() {
  local role="$1"
  case "${role}" in
    designer) printf '%s\n' "${DESIGNER_TIMEOUT}" ;;
    programmer) printf '%s\n' "${PROGRAMMER_TIMEOUT}" ;;
    verifier) printf '%s\n' "${VERIFIER_TIMEOUT}" ;;
    coordinator) printf '%s\n' "${COORDINATOR_TIMEOUT}" ;;
    *) die "unknown role: ${role}" ;;
  esac
}

role_args() {
  local role="$1"
  case "${role}" in
    designer) printf '%s\n' "${DESIGNER_ARGS}" ;;
    programmer) printf '%s\n' "${PROGRAMMER_ARGS}" ;;
    verifier) printf '%s\n' "${VERIFIER_ARGS}" ;;
    coordinator) printf '%s\n' "${COORDINATOR_ARGS}" ;;
    *) die "unknown role: ${role}" ;;
  esac
}
