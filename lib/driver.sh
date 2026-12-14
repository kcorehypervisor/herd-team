#!/usr/bin/env bash
# shellcheck shell=bash
# Driver ownership, the run registry, and unattended recovery.
#
# A run is driven by one ht process. It records its PID in the run's
# driver-pid file and lists the run in a per-user registry, so that
# `ht resume --all` (run by the watchdog timer) can restart any unfinished
# run whose driver has died.

HERD_TEAM_DRIVER_CLAIMS=()

herd_team_state_dir() {
  printf '%s/herd-team\n' "${XDG_STATE_HOME:-${HOME}/.local/state}"
}

run_registry() {
  printf '%s/runs\n' "$(herd_team_state_dir)"
}

register_run() {
  local project_root="$1" slug="$2"
  local reg line
  reg="$(run_registry)"
  mkdir -p "$(dirname "${reg}")"
  line="$(printf '%s\t%s' "${project_root}" "${slug}")"
  grep -qxF "${line}" "${reg}" 2>/dev/null || printf '%s\n' "${line}" >>"${reg}"
}

# merged, passed and failed:* need a person; everything else is in flight.
run_is_terminal() {
  case "$1" in
    merged|passed|failed:*) return 0 ;;
    *) return 1 ;;
  esac
}

# True when the PID recorded for the run is a live herd-team process.
driver_alive() {
  local project_root="$1" slug="$2" pid
  pid="$(read_meta "${project_root}" "${slug}" "driver-pid")"
  [[ -n "${pid}" ]] || return 1
  kill -0 "${pid}" 2>/dev/null || return 1
  ps -p "${pid}" -o args= 2>/dev/null | grep -q 'herd-team'
}

release_driver_claims() {
  local claim project_root slug
  for claim in "${HERD_TEAM_DRIVER_CLAIMS[@]}"; do
    project_root="${claim%$'\t'*}"
    slug="${claim##*$'\t'}"
    if [[ "$(read_meta "${project_root}" "${slug}" "driver-pid")" == "$$" ]]; then
      rm -f "$(run_dir "${project_root}" "${slug}")/driver-pid"
    fi
  done
}

# Make this process the run's only driver, or die if another one is live.
claim_driver() {
  local project_root="$1" slug="$2" pid
  pid="$(read_meta "${project_root}" "${slug}" "driver-pid")"
  if [[ "${pid}" != "$$" ]] && driver_alive "${project_root}" "${slug}"; then
    die "${slug} already has a live driver (pid ${pid}); stop it first or leave it running"
  fi
  write_meta "${project_root}" "${slug}" "driver-pid" "$$"
  register_run "${project_root}" "${slug}"
  if (( ${#HERD_TEAM_DRIVER_CLAIMS[@]} == 0 )); then
    trap release_driver_claims EXIT
  fi
  HERD_TEAM_DRIVER_CLAIMS+=("${project_root}"$'\t'"${slug}")
}

# TEST_CMD given in the environment for a run is kept with the run, so a
# resume (by hand or by the watchdog) uses it too. Order: environment, then
# the value kept with the run, then team.conf.
remember_run_settings() {
  local project_root="$1" slug="$2" env_test_cmd="$3" saved
  if [[ -n "${env_test_cmd}" ]]; then
    write_meta "${project_root}" "${slug}" "test-cmd" "${env_test_cmd}"
    TEST_CMD="${env_test_cmd}"
    return 0
  fi
  saved="$(read_meta "${project_root}" "${slug}" "test-cmd")"
  if [[ -n "${saved}" ]]; then
    TEST_CMD="${saved}"
  elif [[ -n "${TEST_CMD:-}" ]]; then
    write_meta "${project_root}" "${slug}" "test-cmd" "${TEST_CMD}"
  fi
}

driver_log() {
  printf '%s/log/driver.log\n' "$(run_dir "$1" "$2")"
}

# Start `ht resume <slug>` in its own session. Every fd of the background
# list goes to the log: an inherited stdout (say, a caller's $(...)) would
# keep the caller waiting until the driver exits.
start_detached_driver() {
  local project_root="$1" slug="$2" logf
  ensure_run_dir "${project_root}" "${slug}" >/dev/null
  logf="$(driver_log "${project_root}" "${slug}")"
  mkdir -p "$(dirname "${logf}")"
  ( { cd "${project_root}" && exec setsid nohup "${HERD_TEAM_ROOT}/bin/herd-team" resume "${slug}"; } \
      >>"${logf}" 2>&1 </dev/null & )
}

# Restart every registered, unfinished run whose driver is gone.
cmd_resume_all() {
  local reg
  reg="$(run_registry)"
  [[ -f "${reg}" ]] || { info "no runs registered"; return 0; }
  if ! herdr agent list >/dev/null 2>&1; then
    die "herdr is not reachable; not resuming anything"
  fi
  local keep project_root slug status started=0
  keep="$(mktemp)"
  while IFS=$'\t' read -r project_root slug; do
    [[ -n "${project_root}" && -n "${slug}" ]] || continue
    [[ -d "$(run_dir "${project_root}" "${slug}")" ]] || continue
    printf '%s\t%s\n' "${project_root}" "${slug}" >>"${keep}"
    status="$(get_status "${project_root}" "${slug}")"
    if run_is_terminal "${status}" || driver_alive "${project_root}" "${slug}"; then
      continue
    fi
    append_log "${project_root}" "${slug}" "watchdog: driver gone while ${status}; resuming"
    start_detached_driver "${project_root}" "${slug}"
    info "resuming ${slug} in ${project_root}: log $(driver_log "${project_root}" "${slug}")"
    started=$((started + 1))
  done <"${reg}"
  sort -u "${keep}" >"${reg}"
  rm -f "${keep}"
  info "resumed ${started} run(s)"
}

watchdog_unit_dir() {
  printf '%s/systemd/user\n' "${XDG_CONFIG_HOME:-${HOME}/.config}"
}

# A systemd user timer that runs `ht resume --all` every few minutes, so a
# driver killed by a crash, logout or reboot is restarted without anyone
# noticing it first.
cmd_watchdog() {
  local sub="${1:-status}"
  local dir ht_bin
  dir="$(watchdog_unit_dir)"
  case "${sub}" in
    install)
      require_cmd systemctl
      ht_bin="$(command -v herd-team || true)"
      [[ -n "${ht_bin}" ]] || ht_bin="${HERD_TEAM_ROOT}/bin/herd-team"
      mkdir -p "${dir}"
      cat >"${dir}/herd-team-resume.service" <<EOF
[Unit]
Description=Restart herd-team runs whose driver died

[Service]
Type=oneshot
Environment=PATH=${PATH}
ExecStart=${ht_bin} resume --all
EOF
      cat >"${dir}/herd-team-resume.timer" <<EOF
[Unit]
Description=Restart herd-team runs whose driver died

[Timer]
OnBootSec=2min
OnUnitActiveSec=${WATCHDOG_INTERVAL:-5min}
Persistent=true

[Install]
WantedBy=timers.target
EOF
      systemctl --user daemon-reload
      systemctl --user enable --now herd-team-resume.timer
      info "watchdog installed: ${dir}/herd-team-resume.timer runs ${ht_bin} resume --all"
      ;;
    uninstall)
      require_cmd systemctl
      systemctl --user disable --now herd-team-resume.timer 2>/dev/null || true
      rm -f "${dir}/herd-team-resume.service" "${dir}/herd-team-resume.timer"
      systemctl --user daemon-reload
      info "watchdog removed"
      ;;
    status)
      systemctl --user list-timers herd-team-resume.timer --no-pager 2>/dev/null || true
      ;;
    *)
      die "usage: ht watchdog install|uninstall|status"
      ;;
  esac
}
