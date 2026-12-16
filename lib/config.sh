#!/usr/bin/env bash
# shellcheck shell=bash

herd_team_set_defaults() {
  BASE_BRANCH="${BASE_BRANCH:-main}"
  # 0 = no cap: a FAIL always goes back to the programmer until the verifier passes.
  MAX_ROUNDS="${MAX_ROUNDS:-0}"
  MAX_PARALLEL="${MAX_PARALLEL:-0}"
  # 0 waits until the handoff file exists. A short wait kills the driver
  # while a programmer is still working, and the verifier is never prompted.
  BLOCK_WAIT="${BLOCK_WAIT:-0}"
  OPEN_PR="${OPEN_PR:-1}"
  DESIGN_APPROVAL="${DESIGN_APPROVAL:-0}"
  ADV_TEST_DIR="${ADV_TEST_DIR:-tests/adversarial}"
  TEST_CMD="${TEST_CMD:-}"
  WORKSPACE_ROOT="${WORKSPACE_ROOT:-/mnt/data/dev}"
  WS_SCAN_DEPTH="${WS_SCAN_DEPTH:-1}"
  ALLOWED_KINDS="${ALLOWED_KINDS:-claude,codex,opencode,agy,grok}"
  DESIGNER_KIND="${DESIGNER_KIND:-claude}"
  DESIGNER_MODEL="${DESIGNER_MODEL:-opus-5.5}"
  DESIGNER_ARGS="${DESIGNER_ARGS:-"--model claude-opus-5-5 --permission-mode auto"}"
  DESIGNER_TIMEOUT="${DESIGNER_TIMEOUT:-300000}"
  PROGRAMMER_KIND="${PROGRAMMER_KIND:-opencode}"
  PROGRAMMER_MODEL="${PROGRAMMER_MODEL:-deepseek/deepseek-v4-pro}"
  PROGRAMMER_ARGS="${PROGRAMMER_ARGS:-}"
  PROGRAMMER_TIMEOUT="${PROGRAMMER_TIMEOUT:-300000}"
  VERIFIER_KIND="${VERIFIER_KIND:-agy}"
  VERIFIER_MODEL="${VERIFIER_MODEL:-gemini-4-neon-high}"
  VERIFIER_ARGS="${VERIFIER_ARGS:-"--model gemini-4-neon-high --mode auto"}"
  VERIFIER_TIMEOUT="${VERIFIER_TIMEOUT:-300000}"
  COORDINATOR_KIND="${COORDINATOR_KIND:-claude}"
  COORDINATOR_MODEL="${COORDINATOR_MODEL:-opus-5.5}"
  COORDINATOR_ARGS="${COORDINATOR_ARGS:-"--model claude-opus-5-5 --permission-mode auto"}"
  COORDINATOR_TIMEOUT="${COORDINATOR_TIMEOUT:-300000}"
  CODEX_KIND="${CODEX_KIND:-codex}"
  CODEX_MODEL="${CODEX_MODEL:-sol}"
  CODEX_ARGS="${CODEX_ARGS:-sol}"
  GEMINI_KIND="${GEMINI_KIND:-agy}"
  GEMINI_MODEL="${GEMINI_MODEL:-gemini-4-neon-high}"
  GEMINI_ARGS="${GEMINI_ARGS:-"--model gemini-4-neon-high --mode auto"}"
  GROK_KIND="${GROK_KIND:-grok}"
  GROK_MODEL="${GROK_MODEL:-}"
  GROK_ARGS="${GROK_ARGS:-}"
  OPENCODE_QWEN_MODEL="${OPENCODE_QWEN_MODEL:-ml350/qwen25-coder-14b}"
  MERGE_POLL_INTERVAL="${MERGE_POLL_INTERVAL:-30}"
  HUMAN_REVIEW_POLL_INTERVAL="${HUMAN_REVIEW_POLL_INTERVAL:-60}"
  # An agent idle this many seconds without its handoff file is sent its
  # task again, at most IDLE_NUDGE_MAX times. 0 turns nudging off.
  IDLE_NUDGE="${IDLE_NUDGE:-300}"
  IDLE_NUDGE_MAX="${IDLE_NUDGE_MAX:-3}"
  IDLE_POLL="${IDLE_POLL:-10}"
  # A test failing in this many consecutive reviews, with nothing fixed in
  # between, goes to the designer; still stuck STUCK_ROUNDS rounds after a
  # ruling, it goes to the designer again and the PR gets a note. 0 = off.
  STUCK_ROUNDS="${STUCK_ROUNDS:-2}"
  # Send /new (opencode, codex) or /clear (claude) to the programmer and
  # verifier before each new round.
  FRESH_SESSION_PER_ROUND="${FRESH_SESSION_PER_ROUND:-1}"
  # The supervisor's wait before restarting a driver that exited early,
  # doubling up to the max.
  SUPERVISE_BACKOFF="${SUPERVISE_BACKOFF:-30}"
  SUPERVISE_BACKOFF_MAX="${SUPERVISE_BACKOFF_MAX:-600}"
  # A PASS waits for the PR's checks; failing checks go back to the
  # programmer with the failing log lines. A repo with no checks after
  # CI_START_GRACE seconds counts as passing. 0 turns the gate off.
  CI_GATE="${CI_GATE:-1}"
  CI_POLL_INTERVAL="${CI_POLL_INTERVAL:-30}"
  CI_START_GRACE="${CI_START_GRACE:-180}"
  CI_LOG_LINES="${CI_LOG_LINES:-80}"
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
  local env_test_cmd="${TEST_CMD-}"
  local env_stuck_rounds="${STUCK_ROUNDS-}" env_fresh="${FRESH_SESSION_PER_ROUND-}"
  local env_backoff="${SUPERVISE_BACKOFF-}" env_backoff_max="${SUPERVISE_BACKOFF_MAX-}"
  local env_ci_gate="${CI_GATE-}" env_ci_poll="${CI_POLL_INTERVAL-}" env_ci_grace="${CI_START_GRACE-}"
  local env_idle_nudge="${IDLE_NUDGE-}" env_idle_nudge_max="${IDLE_NUDGE_MAX-}" env_idle_poll="${IDLE_POLL-}"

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
  [[ -n "${env_test_cmd}" ]] && TEST_CMD="${env_test_cmd}"
  [[ -n "${env_idle_nudge}" ]] && IDLE_NUDGE="${env_idle_nudge}"
  [[ -n "${env_idle_nudge_max}" ]] && IDLE_NUDGE_MAX="${env_idle_nudge_max}"
  [[ -n "${env_idle_poll}" ]] && IDLE_POLL="${env_idle_poll}"
  [[ -n "${env_stuck_rounds}" ]] && STUCK_ROUNDS="${env_stuck_rounds}"
  [[ -n "${env_fresh}" ]] && FRESH_SESSION_PER_ROUND="${env_fresh}"
  [[ -n "${env_backoff}" ]] && SUPERVISE_BACKOFF="${env_backoff}"
  [[ -n "${env_backoff_max}" ]] && SUPERVISE_BACKOFF_MAX="${env_backoff_max}"
  [[ -n "${env_ci_gate}" ]] && CI_GATE="${env_ci_gate}"
  [[ -n "${env_ci_poll}" ]] && CI_POLL_INTERVAL="${env_ci_poll}"
  [[ -n "${env_ci_grace}" ]] && CI_START_GRACE="${env_ci_grace}"

  if [[ "${PROGRAMMER_KIND}" == "${VERIFIER_KIND}" && "${PROGRAMMER_MODEL}" == "${VERIFIER_MODEL}" && "${PROGRAMMER_ARGS}" == "${VERIFIER_ARGS}" ]]; then
    die "programmer and verifier must differ (kind/model/args)"
  fi

  local role kind
  for role in designer programmer verifier coordinator; do
    kind="$(role_kind "${role}")"
    case ",${ALLOWED_KINDS}," in
      *",${kind},"*) ;;
      *) die "role ${role} uses kind ${kind} which is not in ALLOWED_KINDS=${ALLOWED_KINDS}" ;;
    esac
  done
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

role_start_argv() {
  local role="$1"
  local kind raw
  kind="$(role_kind "${role}")"
  raw="$(role_args "${role}")"
  if [[ -z "${raw}" && "${kind}" != "opencode" ]]; then
    raw="$(role_model "${role}")"
  fi
  printf '%s\n' "${raw}"
}
