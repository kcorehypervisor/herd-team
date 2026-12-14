#!/usr/bin/env bash
# shellcheck shell=bash
# Driver ownership, the run registry, and unattended recovery.
#
# A run is driven by one ht process. It records its PID in the run's
# driver-pid file and lists the run in a per-user registry.
#
# A run only ends when its PR is merged (or it passed with no PR), or when
# a person runs `ht stop`. Everything else keeps the loop going:
#   - a background run is a supervisor (`ht drive`) that restarts its
#     driver whenever it exits early, with a backoff;
#   - a foreground driver that exits early hands the run to a supervisor;
#   - `ht resume --all` (the optional watchdog timer) covers reboots.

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

# merged, passed and stopped are done. failed:* is only left by a start
# that could not begin (a clone rebase conflict) or an explicit BLOCK_WAIT.
# Everything else, blocked:human-review included, is in flight.
run_is_terminal() {
  case "$1" in
    merged|passed|stopped|failed:*) return 0 ;;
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

supervisor_alive() {
  local project_root="$1" slug="$2" pid
  pid="$(read_meta "${project_root}" "${slug}" "supervisor-pid")"
  [[ -n "${pid}" ]] || return 1
  kill -0 "${pid}" 2>/dev/null || return 1
  ps -p "${pid}" -o args= 2>/dev/null | grep -q 'herd-team'
}

# On exit, give up the driver claim. A driver that is not under a
# supervisor and leaves its run unfinished (a crash, Ctrl-C, a closed
# terminal) hands the run to a background supervisor.
release_driver_claims() {
  local claim project_root slug status
  for claim in "${HERD_TEAM_DRIVER_CLAIMS[@]}"; do
    project_root="${claim%$'\t'*}"
    slug="${claim##*$'\t'}"
    if [[ "$(read_meta "${project_root}" "${slug}" "driver-pid")" == "$$" ]]; then
      rm -f "$(run_dir "${project_root}" "${slug}")/driver-pid"
    fi
    [[ "${HERD_SUPERVISED:-0}" == "1" || "${HERD_AUTO_SUPERVISE:-1}" == "0" ]] && continue
    status="$(get_status "${project_root}" "${slug}")"
    run_is_terminal "${status}" && continue
    supervisor_alive "${project_root}" "${slug}" && continue
    append_log "${project_root}" "${slug}" "driver exited while ${status}; handing the run to a supervisor"
    start_detached_driver "${project_root}" "${slug}"
    printf 'ht: %s continues in the background; log: %s\n' "${slug}" "$(driver_log "${project_root}" "${slug}")" >&2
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
    # Signals exit through the EXIT trap, so a Ctrl-C or a closed terminal
    # still hands the run to a supervisor (kill -9 cannot be caught: the
    # watchdog or ht resume --all covers that).
    trap release_driver_claims EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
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

# Start a supervisor (`ht drive <slug>`) in its own session. Every fd of
# the background list goes to the log: an inherited stdout (say, a
# caller's $(...)) would keep the caller waiting until the run ends.
start_detached_driver() {
  local project_root="$1" slug="$2" logf
  ensure_run_dir "${project_root}" "${slug}" >/dev/null
  logf="$(driver_log "${project_root}" "${slug}")"
  mkdir -p "$(dirname "${logf}")"
  ( { cd "${project_root}" && exec env -u HERD_SUPERVISED -u TEST_CMD setsid nohup "${HERD_TEAM_ROOT}/bin/herd-team" drive "${slug}"; } \
      >>"${logf}" 2>&1 </dev/null & )
}

SUPERVISED_RUN=()

release_supervisor() {
  (( ${#SUPERVISED_RUN[@]} == 2 )) || return 0
  if [[ "$(read_meta "${SUPERVISED_RUN[0]}" "${SUPERVISED_RUN[1]}" "supervisor-pid")" == "$$" ]]; then
    rm -f "$(run_dir "${SUPERVISED_RUN[0]}" "${SUPERVISED_RUN[1]}")/supervisor-pid"
  fi
}

# ht drive <slug>: run `ht resume <slug>` until the run is done, starting
# it again whenever it exits early (an error, herdr down, a killed agent
# pane). The wait between tries doubles up to SUPERVISE_BACKOFF_MAX.
cmd_drive() {
  local slug="${1:-}"
  [[ -n "${slug}" ]] || die "usage: ht drive <slug>"
  local project_root
  project_root="$(find_project_root)" || die "not inside a git project"
  load_config "${project_root}"
  local pid
  pid="$(read_meta "${project_root}" "${slug}" "supervisor-pid")"
  if [[ "${pid}" != "$$" ]] && supervisor_alive "${project_root}" "${slug}"; then
    die "${slug} already has a supervisor (pid ${pid})"
  fi
  write_meta "${project_root}" "${slug}" "supervisor-pid" "$$"
  register_run "${project_root}" "${slug}"
  SUPERVISED_RUN=("${project_root}" "${slug}")
  trap release_supervisor EXIT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  local backoff="${SUPERVISE_BACKOFF}" started status
  while true; do
    status="$(get_status "${project_root}" "${slug}")"
    run_is_terminal "${status}" && break
    started="$(date +%s)"
    # The run's TEST_CMD is kept with it (test-cmd). load_config exported
    # the config files' value, which must not look like an override.
    env -u TEST_CMD HERD_SUPERVISED=1 "${HERD_TEAM_ROOT}/bin/herd-team" resume "${slug}" || true
    status="$(get_status "${project_root}" "${slug}")"
    run_is_terminal "${status}" && break
    (( $(date +%s) - started > 600 )) && backoff="${SUPERVISE_BACKOFF}"
    append_log "${project_root}" "${slug}" "driver exited while ${status}; restarting it in ${backoff}s"
    sleep "${backoff}"
    backoff=$(( backoff * 2 ))
    (( backoff > SUPERVISE_BACKOFF_MAX )) && backoff="${SUPERVISE_BACKOFF_MAX}"
  done
  append_log "${project_root}" "${slug}" "supervisor done: ${status}"
}

# ht stop <slug>: the one way to end an unfinished run.
cmd_stop() {
  local slug="${1:-}"
  [[ -n "${slug}" ]] || die "usage: ht stop <slug>"
  local project_root pid key
  project_root="$(find_project_root)" || die "not inside a git project"
  set_status "${project_root}" "${slug}" "stopped"
  for key in supervisor-pid driver-pid; do
    pid="$(read_meta "${project_root}" "${slug}" "${key}")"
    [[ -n "${pid}" ]] && kill "${pid}" 2>/dev/null || true
  done
  append_log "${project_root}" "${slug}" "stopped by ht stop"
  info "stopped ${slug}; ht resume ${slug} --detach starts it again"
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
    if run_is_terminal "${status}" || driver_alive "${project_root}" "${slug}" \
      || supervisor_alive "${project_root}" "${slug}"; then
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
