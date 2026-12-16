#!/usr/bin/env bash
# shellcheck shell=bash

feature_clone_dir() {
  local run_id="$1"
  local slug="$2"
  printf '/mnt/data/tmp/herd-team/%s/%s\n' "${run_id}" "${slug}"
}

# Claude Code asks to trust each new directory. A fresh clone would block the
# designer on that dialog, and herdr reports the dialog as blocked.
trust_claude_dir() {
  local dir="$1"
  local cfg="${HOME}/.claude.json"
  [[ -f "${cfg}" ]] || return 0
  local tmp
  tmp="$(mktemp)"
  if jq --arg path "${dir}" '
    .projects[$path] = (.projects[$path] // {})
    | .projects[$path].hasTrustDialogAccepted = true
    | .projects[$path].hasClaudeMdExternalIncludesApproved = true
    | .projects[$path].hasClaudeMdExternalIncludesWarningShown = true
  ' "${cfg}" >"${tmp}"; then
    mv "${tmp}" "${cfg}"
  else
    rm -f "${tmp}"
  fi
}

# git clone of a local checkout sets origin to that checkout. Push and gh
# then never see GitHub. Point the clone's origin at the project's remote.
retarget_clone_origin() {
  local project_root="$1"
  local clone="$2"
  local upstream current
  upstream="$(git -C "${project_root}" remote get-url origin 2>/dev/null || true)"
  current="$(git -C "${clone}" remote get-url origin 2>/dev/null || true)"
  if [[ -n "${upstream}" && "${upstream}" != "${current}" && "${upstream}" != "${project_root}" ]]; then
    git -C "${clone}" remote set-url origin "${upstream}"
  fi
}

prepare_feature_clone() {
  local project_root="$1"
  local slug="$2"
  local run_id="$3"
  local clone
  clone="$(feature_clone_dir "${run_id}" "${slug}")"
  mkdir -p "$(dirname "${clone}")"

  if [[ -d "${clone}/.git" ]]; then
    # Retarget before fetch. An older clone's origin is the local checkout.
    retarget_clone_origin "${project_root}" "${clone}"
    git -C "${clone}" fetch origin "${BASE_BRANCH}" >/dev/null 2>&1
    if ! git -C "${clone}" rebase "origin/${BASE_BRANCH}" >/dev/null 2>&1; then
      git -C "${clone}" rebase --abort >/dev/null 2>&1 || true
      set_status "${project_root}" "${slug}" "failed:rebase"
      die "rebase conflict for ${slug}"
    fi
  else
    # --local hardlinks the object store. That fails with
    # "Invalid cross-device link" when the clone is not on the
    # project filesystem. Copy the objects instead.
    if [[ -e "${clone}" ]]; then
      rm -rf "${clone}"
    fi
    if ! git clone --no-hardlinks "${project_root}" "${clone}" >/dev/null; then
      die "git clone failed for ${slug}"
    fi
    git -C "${clone}" fetch origin "${BASE_BRANCH}" >/dev/null 2>&1 || true
    local base_ref="origin/${BASE_BRANCH}"
    if ! git -C "${clone}" rev-parse --verify "${base_ref}" >/dev/null 2>&1; then
      base_ref="${BASE_BRANCH}"
    fi
    git -C "${clone}" checkout -B "feat/${slug}" "${base_ref}" >/dev/null 2>&1 \
      || die "checkout feat/${slug} failed"
  fi

  retarget_clone_origin "${project_root}" "${clone}"

  # Ensure .herd is excluded in the clone working tree
  mkdir -p "${clone}/.herd/tasks" "${clone}/.herd/reviews" "${clone}/.herd/opencode" "${clone}/docs/design" "${clone}/${ADV_TEST_DIR}"
  if [[ -d "${clone}/.git" ]]; then
    local exclude="${clone}/.git/info/exclude"
    mkdir -p "$(dirname "${exclude}")"
    if ! grep -qxF '.herd/' "${exclude}" 2>/dev/null; then
      printf '.herd/\n' >>"${exclude}"
    fi
  fi
  printf '%s\n' "${clone}"
}

# Wait for a handoff file. While waiting, an agent that sits idle for
# IDLE_NUDGE seconds without writing the file has stopped early (lost the
# prompt, crashed mid-task, asked a question nobody answers): send it its
# task again, up to IDLE_NUDGE_MAX times, then mark the run idle for a person.
wait_for_file() {
  local project_root="$1"
  local slug="$2"
  local agent="$3"
  local file="$4"
  local timeout_s="${5:-${BLOCK_WAIT}}"
  local waited=0 idle_for=0 nudges=0 state="blocked:${agent}"
  local name task
  name="$(read_meta "${project_root}" "${slug}" "agent-${agent}")"
  task="$(read_meta "${project_root}" "${slug}" "task-${agent}")"
  while [[ ! -f "${file}" ]]; do
    set_status "${project_root}" "${slug}" "${state}"
    if [[ "${timeout_s}" != "0" ]] && (( waited >= timeout_s )); then
      set_status "${project_root}" "${slug}" "failed:blocked:${agent}"
      die "expected file missing after block wait: ${file}"
    fi
    if [[ -n "${name}" && -n "${task}" && "${IDLE_NUDGE}" != "0" ]] && (( waited % IDLE_POLL == 0 )); then
      if [[ "$(herdr_agent_status_of "${name}")" == "idle" ]]; then
        idle_for=$((idle_for + IDLE_POLL))
      else
        idle_for=0
        state="blocked:${agent}"
      fi
      if (( idle_for >= IDLE_NUDGE )); then
        idle_for=0
        if (( nudges < IDLE_NUDGE_MAX )); then
          nudges=$((nudges + 1))
          append_log "${project_root}" "${slug}" "${agent} idle without ${file##*/}; nudge ${nudges}/${IDLE_NUDGE_MAX}"
          herdr_agent_prompt_wait "${name}" "You stopped before finishing ${task}. Read and follow ${task} to the end. You are done only when ${file##*/} is written where the task says." 0 || true
        elif [[ "${state}" != "blocked:${agent}:idle" ]]; then
          state="blocked:${agent}:idle"
          append_log "${project_root}" "${slug}" "${agent} still idle after ${IDLE_NUDGE_MAX} nudges; needs a person (ht still waits)"
        fi
      fi
    fi
    sleep 1
    waited=$((waited + 1))
  done
}

# Prompt a role with its task file and remember the task for nudges.
prompt_role() {
  local project_root="$1" slug="$2" role="$3" task_rel="$4"
  write_meta "${project_root}" "${slug}" "task-${role}" "${task_rel}"
  prompt_agent "$(read_meta "${project_root}" "${slug}" "agent-${role}")" "${task_rel}" "$(role_timeout "${role}")"
}

check_adversarial_untouched() {
  local clone="$1"
  local pre_commit="$2"
  local adv="${ADV_TEST_DIR}"
  if ! git -C "${clone}" diff --quiet "${pre_commit}" -- "${adv}"; then
    return 1
  fi
  if ! git -C "${clone}" diff --quiet --cached -- "${adv}"; then
    return 1
  fi
  # Untracked files are invisible to git diff.
  if [[ -n "$(git -C "${clone}" status --porcelain -- "${adv}")" ]]; then
    return 1
  fi
  return 0
}

trim_line() {
  printf '%s' "$1" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

read_verdict() {
  trim_line "$(head -n 1 "$1")"
}

read_certainty() {
  trim_line "$(sed -n '2p' "$1")"
}

open_or_update_pr() {
  local clone="$1"
  local project_root="$2"
  local slug="$3"
  local feature="$4"
  local review="${5:-}"
  if ! GIT_TERMINAL_PROMPT=0 git -C "${clone}" push -u origin "HEAD:feat/${slug}" >/dev/null 2>&1; then
    append_log "${project_root}" "${slug}" "push feat/${slug} failed; verifier still runs"
    return 0
  fi

  local existing
  existing="$(cd "${clone}" && gh pr list --head "feat/${slug}" --json url --jq '.[0].url // empty' 2>/dev/null || true)"
  if [[ -n "${existing}" ]]; then
    set_pr_url "${project_root}" "${slug}" "${existing}"
    printf '%s\n' "${existing}"
    return 0
  fi

  if [[ "${OPEN_PR}" != "1" ]]; then
    return 0
  fi
  if ! git -C "${project_root}" remote get-url origin >/dev/null 2>&1; then
    return 0
  fi

  local body="Feature: ${feature}"
  if [[ -n "${review}" && -f "${review}" ]]; then
    body="$(cat "${review}")"
  fi
  local url
  url="$(cd "${clone}" && gh pr create --base "${BASE_BRANCH}" --head "feat/${slug}" --title "feat: ${slug}" --body "${body}")"
  set_pr_url "${project_root}" "${slug}" "${url}"
  printf '%s\n' "${url}"
}

# PASS with CERTAINTY: 100 merges the PR. Returns 0 when merged (or passed
# with no PR), 1 when a person must review. Nothing here stops the loop:
# approval is best effort (GitHub refuses approval of your own PR), and a
# merge GitHub refuses flags the PR for review instead.
maybe_merge_pr() {
  local project_root="$1"
  local slug="$2"
  local review="$3"
  local verdict certainty url err
  verdict="$(read_verdict "${review}")"
  certainty="$(read_certainty "${review}")"
  url="$(get_pr_url "${project_root}" "${slug}")"
  [[ "${verdict}" == "VERDICT: PASS" && "${certainty}" == "CERTAINTY: 100" ]] || return 1
  if [[ -z "${url}" ]]; then
    if [[ "${OPEN_PR}" == "1" ]]; then
      return 1
    fi
    set_status "${project_root}" "${slug}" "passed"
    return 0
  fi
  if ! err="$(gh pr review "${url}" --approve --body "$(cat "${review}")" 2>&1)"; then
    append_log "${project_root}" "${slug}" "approval skipped: ${err//$'\n'/ }"
  fi
  if err="$(gh pr merge "${url}" --merge 2>&1)"; then
    set_status "${project_root}" "${slug}" "merged"
    return 0
  fi
  append_log "${project_root}" "${slug}" "merge refused: ${err//$'\n'/ }"
  FLAG_REASON="The verifier passed with CERTAINTY: 100, but GitHub refused the merge: ${err//$'\n'/ }"
  return 1
}

# Flag the PR for a person, once per round, and say why.
flag_for_review() {
  local clone="$1" project_root="$2" slug="$3" round="$4" reason="$5" note
  set_status "${project_root}" "${slug}" "blocked:human-review"
  note="$(run_dir "${project_root}" "${slug}")/flag-${round}.md"
  printf '%s\n\nThe loop keeps running: merge the PR, or request changes and the programmer gets them as the next round.\n' \
    "${reason}" >"${note}"
  append_log "${project_root}" "${slug}" "round ${round}: flagged for human review: ${reason}"
  post_pr_note "${clone}" "${project_root}" "${slug}" "${note}" \
    "herd-team: ready for human review (round ${round})" "commented-flag-${round}"
}

# Wait while the PR is flagged for review. Returns 0 when merged; returns 1
# after writing the next fix task when a person requested changes. Old
# change requests stay on the PR, so only new ones count.
await_human_review() {
  local clone="$1" project_root="$2" slug="$3" feature="$4" design_path="$5" workspace_rules="$6" round="$7"
  local url state count seen comments sha report
  report="$(run_dir "${project_root}" "${slug}")/ci-report.md"
  while true; do
    url="$(resolve_pr_url "${clone}" "${project_root}" "${slug}")"
    if [[ -z "${url}" && "${OPEN_PR}" == "1" ]]; then
      open_or_update_pr "${clone}" "${project_root}" "${slug}" "${feature}" >/dev/null || true
      url="$(get_pr_url "${project_root}" "${slug}")"
    fi
    if [[ -n "${url}" ]]; then
      state="$(gh pr view "${url}" --json state --jq .state 2>/dev/null || true)"
      if [[ "${state}" == "MERGED" ]]; then
        set_status "${project_root}" "${slug}" "merged"
        return 0
      fi
      count="$(gh pr view "${url}" --json reviews --jq '[.reviews[] | select(.state == "CHANGES_REQUESTED")] | length' 2>/dev/null || echo 0)"
      seen="$(read_meta "${project_root}" "${slug}" "seen-change-requests")"
      if [[ "${count}" =~ ^[0-9]+$ ]] && (( count > ${seen:-0} )); then
        write_meta "${project_root}" "${slug}" "seen-change-requests" "${count}"
        comments="$(gh api "repos/{owner}/{repo}/pulls/$(gh pr view "${url}" --json number --jq .number)/comments" --jq '.[].body' 2>/dev/null || true)"
        render_fix_task "${clone}" "${feature}" "${slug}" "${design_path}" "$((round + 1))" \
          "${comments}"$'\n'"Human requested changes on ${url}" "${workspace_rules}"
        append_log "${project_root}" "${slug}" "round ${round}: changes requested on ${url}"
        return 1
      fi
      # Checks that fail on the head commit go back to the programmer, once
      # per commit.
      if [[ "${CI_GATE}" == "1" && "$(ci_state "${url}" "${report}")" == "fail" ]]; then
        sha="$(gh pr view "${url}" --json headRefOid --jq .headRefOid 2>/dev/null || true)"
        if [[ "${sha}" != "$(read_meta "${project_root}" "${slug}" "ci-handled-sha")" ]]; then
          ci_fix_round "${clone}" "${project_root}" "${slug}" "${feature}" "$((round + 1))" "${design_path}" "${workspace_rules}" "${report}"
          return 1
        fi
      fi
    fi
    sleep "${HUMAN_REVIEW_POLL_INTERVAL}"
  done
}

# The programmer must not edit the verifier's tests. Put them back as they
# were before the round, commit that, and carry on: the verifier runs on
# the real tests.
revert_adversarial_changes() {
  local clone="$1" pre="$2" adv="${ADV_TEST_DIR}"
  git -C "${clone}" rm -r -q --cached --ignore-unmatch -- "${adv}" >/dev/null
  rm -rf "${clone:?}/${adv}"
  if [[ -n "$(git -C "${clone}" ls-tree "${pre}" -- "${adv}")" ]]; then
    git -C "${clone}" checkout "${pre}" -- "${adv}"
  fi
  git -C "${clone}" add -A -- "${adv}" 2>/dev/null || true
  git -C "${clone}" commit -q -m "revert programmer edits to ${adv} (herd-team: the verifier owns these tests)" -- "${adv}" \
    >/dev/null 2>&1 || true
}

# Start one role's agent again after it disappeared: first in its own pane
# (back at the shell when the agent exited), else in a new herdr workspace
# on the clone. The role's opencode config is reused when it has one.
restart_role_agent() {
  local project_root="$1" clone="$2" slug="$3" role="$4" label="$5"
  local name pane cfg created root split
  name="$(read_meta "${project_root}" "${slug}" "agent-${role}")"
  pane="$(read_meta "${project_root}" "${slug}" "pane-${role}")"
  if [[ -n "${pane}" ]] && herdr_agent_start_role "${role}" "${name}" "${pane}" 2>/dev/null; then
    append_log "${project_root}" "${slug}" "${role} agent ${name} restarted in pane ${pane}"
    return 0
  fi
  created="$(herdr_workspace_create "${clone}" "${label}-${role}")"
  root="$(printf '%s\n' "${created}" | extract_root_pane)"
  cfg="${clone}/.herd/opencode/${role}.json"
  if [[ "$(role_kind "${role}")" == "opencode" && -f "${cfg}" ]]; then
    split="$(herdr_pane_split "${root}" right "${clone}" "OPENCODE_CONFIG=${cfg}")"
    pane="$(printf '%s\n' "${split}" | extract_split_pane)"
  else
    pane="${root}"
  fi
  herdr_agent_start_role "${role}" "${name}" "${pane}"
  write_meta "${project_root}" "${slug}" "pane-${role}" "${pane}"
  append_log "${project_root}" "${slug}" "${role} agent ${name} restarted in a new workspace (pane ${pane})"
}

start_feature_agents() {
  local clone="$1"
  local slug="$2"
  local label="$3"
  local workspace_agents="${4:-}"

  local designer_cfg programmer_cfg verifier_cfg
  designer_cfg=""
  programmer_cfg=""
  verifier_cfg=""
  if [[ "$(role_kind designer)" == "opencode" ]]; then
    designer_cfg="$(write_role_opencode_config "${clone}" designer "$(role_model designer)" "${workspace_agents}")"
  fi
  if [[ "$(role_kind programmer)" == "opencode" ]]; then
    programmer_cfg="$(write_role_opencode_config "${clone}" programmer "$(role_model programmer)" "${workspace_agents}")"
  fi
  if [[ "$(role_kind verifier)" == "opencode" ]]; then
    verifier_cfg="$(write_role_opencode_config "${clone}" verifier "$(role_model verifier)" "${workspace_agents}")"
  fi

  local created root_pane workspace_id
  created="$(herdr_workspace_create "${clone}" "${label}")"
  workspace_id="$(printf '%s\n' "${created}" | extract_workspace_id)"
  root_pane="$(printf '%s\n' "${created}" | extract_root_pane)"

  local split1 pane_p
  if [[ -n "${programmer_cfg}" ]]; then
    split1="$(herdr_pane_split "${root_pane}" right "${clone}" "OPENCODE_CONFIG=${programmer_cfg}")"
  else
    split1="$(herdr_pane_split "${root_pane}" right "${clone}")"
  fi
  pane_p="$(printf '%s\n' "${split1}" | extract_split_pane)"

  local split2 pane_v
  if [[ -n "${verifier_cfg}" ]]; then
    split2="$(herdr_pane_split "${pane_p}" right "${clone}" "OPENCODE_CONFIG=${verifier_cfg}")"
  else
    split2="$(herdr_pane_split "${pane_p}" right "${clone}")"
  fi
  pane_v="$(printf '%s\n' "${split2}" | extract_split_pane)"

  if [[ -n "${designer_cfg}" ]]; then
    printf 'OPENCODE_CONFIG=%s\n' "${designer_cfg}" >"${clone}/.herd/opencode/designer.env"
    cp "${designer_cfg}" "${clone}/opencode.json"
  fi

  local d_name p_name v_name
  d_name="$(agent_name d "${slug}")"
  p_name="$(agent_name p "${slug}")"
  v_name="$(agent_name v "${slug}")"

  herdr_agent_start_role designer "${d_name}" "${root_pane}"
  herdr_agent_start_role programmer "${p_name}" "${pane_p}"
  herdr_agent_start_role verifier "${v_name}" "${pane_v}"

  write_meta "${PROJECT_ROOT_FOR_RUN}" "${slug}" "workspace-id" "${workspace_id}"
  write_meta "${PROJECT_ROOT_FOR_RUN}" "${slug}" "pane-designer" "${root_pane}"
  write_meta "${PROJECT_ROOT_FOR_RUN}" "${slug}" "pane-programmer" "${pane_p}"
  write_meta "${PROJECT_ROOT_FOR_RUN}" "${slug}" "pane-verifier" "${pane_v}"
  write_meta "${PROJECT_ROOT_FOR_RUN}" "${slug}" "agent-designer" "${d_name}"
  write_meta "${PROJECT_ROOT_FOR_RUN}" "${slug}" "agent-programmer" "${p_name}"
  write_meta "${PROJECT_ROOT_FOR_RUN}" "${slug}" "agent-verifier" "${v_name}"
  write_meta "${PROJECT_ROOT_FOR_RUN}" "${slug}" "clone" "${clone}"
}

# Task files are .herd/tasks/<UTC timestamp>-<name>.md (for example
# 20261214T160130Z-fix-3.md), so the directory lists in the order the work
# happened. task_rel finds the newest file for a name; runs started before
# this convention have files without the prefix, which are still found.
new_task_rel() {
  printf '.herd/tasks/%s-%s.md\n' "$(date -u +%Y%m%dT%H%M%SZ)" "$1"
}

task_rel() {
  local dir="$1" name="$2" f base found=""
  for f in "${dir}"/.herd/tasks/*.md; do
    [[ -f "${f}" ]] || continue
    base="$(basename "${f}")"
    if [[ "${base}" =~ ^[0-9]{8}T[0-9]{6}Z-(.+)\.md$ && "${BASH_REMATCH[1]}" == "${name}" ]]; then
      found=".herd/tasks/${base}"
    fi
  done
  if [[ -z "${found}" && -f "${dir}/.herd/tasks/${name}.md" ]]; then
    found=".herd/tasks/${name}.md"
  fi
  [[ -n "${found}" ]] && printf '%s\n' "${found}"
  return 0
}

# Name of a task file without its timestamp: build-2, fix-3, verify-1, ...
task_name_of() {
  local base
  base="$(basename "$1" .md)"
  [[ "${base}" =~ ^[0-9]{8}T[0-9]{6}Z-(.+)$ ]] && base="${BASH_REMATCH[1]}"
  printf '%s\n' "${base}"
}

# Render a prompt template into a new task file; prints its relative path.
render_task() {
  local dir="$1" name="$2" template="$3" rel
  shift 3
  rel="$(new_task_rel "${name}")"
  mkdir -p "${dir}/.herd/tasks"
  render_template "${template}" "${dir}/${rel}" "$@"
  printf '%s\n' "${rel}"
}

# Every task names its role skill by path, so copy the skills into the
# clone's (git-excluded) .herd/skills. Agents then follow the same rules
# whether or not the project was adopted or ht setup-global was run.
install_role_skills() {
  local dir="$1" skill
  for skill in "${HERD_TEAM_ROOT}"/skills/*/; do
    skill="$(basename "${skill}")"
    mkdir -p "${dir}/.herd/skills/${skill}"
    cp -f "${HERD_TEAM_ROOT}/skills/${skill}/SKILL.md" "${dir}/.herd/skills/${skill}/SKILL.md"
  done
}

prompt_agent() {
  local name="$1"
  local task_rel="$2"
  local timeout="$3"
  herdr_agent_prompt_wait "${name}" "Read and follow ${task_rel}" "${timeout}"
}

run_feature_pipeline() {
  local project_root="$1"
  local feature="$2"
  local slug="${3:-}"
  local branch="${4:-}"
  local env_test_cmd="${TEST_CMD-}"

  load_config "${project_root}"
  require_cmd git jq herdr
  if [[ "${OPEN_PR}" == "1" ]]; then
    require_cmd gh
  fi

  [[ -n "${slug}" ]] || slug="$(slugify "${feature}")"
  local run_id
  run_id="$(read_meta "${project_root}" "${slug}" "run-id")"
  if [[ -z "${run_id}" ]]; then
    run_id="$(date +%Y%m%dT%H%M%S)"
    write_meta "${project_root}" "${slug}" "run-id" "${run_id}"
  fi

  PROJECT_ROOT_FOR_RUN="${project_root}"
  claim_driver "${project_root}" "${slug}"
  remember_run_settings "${project_root}" "${slug}" "${env_test_cmd}"
  set_status "${project_root}" "${slug}" "running"
  append_log "${project_root}" "${slug}" "start feature: ${feature}"
  write_meta "${project_root}" "${slug}" "feature" "${feature}"

  local workspace_root workspace_agents=""
  if workspace_root="$(find_workspace_root "${project_root}")"; then
    if [[ -f "${workspace_root}/AGENTS.md" ]]; then
      workspace_agents="${workspace_root}/AGENTS.md"
    fi
  fi

  local clone
  clone="$(prepare_feature_clone "${project_root}" "${slug}" "${run_id}")"
  write_meta "${project_root}" "${slug}" "clone" "${clone}"
  install_role_skills "${clone}"

  local label
  if [[ -n "${workspace_root:-}" ]]; then
    local ws_name
    ws_name="$(jq -r '.name' "${workspace_root}/.herd-workspace.json")"
    label="${ws_name}/${slug}"
  else
    label="${slug}"
  fi

  # Copy prompts/tasks into clone
  mkdir -p "${clone}/.herd/tasks" "${clone}/docs/design"
  local design_path="docs/design/${slug}.md"

  local workspace_rules="${workspace_agents:-none}"
  local design_task
  design_task="$(render_task "${clone}" design "${HERD_TEAM_PROMPTS}/designer.md" \
    FEATURE "${feature}" \
    SLUG "${slug}" \
    BASE "${BASE_BRANCH}" \
    WORKSPACE_AGENTS "${workspace_rules}")"

  trust_claude_dir "${clone}"
  start_feature_agents "${clone}" "${slug}" "${label}" "${workspace_agents}"

  local d_name p_name v_name
  d_name="$(read_meta "${project_root}" "${slug}" "agent-designer")"
  p_name="$(read_meta "${project_root}" "${slug}" "agent-programmer")"
  v_name="$(read_meta "${project_root}" "${slug}" "agent-verifier")"

  prompt_role "${project_root}" "${slug}" designer "${design_task}"
  wait_for_file "${project_root}" "${slug}" "designer" "${clone}/${design_path}"

  if [[ "${DESIGN_APPROVAL}" == "1" ]]; then
    set_status "${project_root}" "${slug}" "blocked:design-approval"
    wait_for_file "${project_root}" "${slug}" "design-approval" "$(run_dir "${project_root}" "${slug}")/design.approved" "${BLOCK_WAIT}"
  fi

  feature_rounds "${project_root}" "${clone}" "${slug}" "${feature}" "${design_path}" "${workspace_rules}" 1 prompt
}

# Wait until a handoff file contains a line. The programmer sometimes writes
# the build report and forgets COMMENTS: FULFILLED. That is not a reason to
# stop the run: send it back and wait for the line.
wait_for_line() {
  local project_root="$1"
  local slug="$2"
  local agent="$3"
  local file="$4"
  local line="$5"
  local reminder="$6"
  local waited=0
  local reminded=0
  until grep -qx "${line}" "${file}" 2>/dev/null; do
    set_status "${project_root}" "${slug}" "blocked:${agent}"
    if (( reminded == 0 )); then
      append_log "${project_root}" "${slug}" "$(basename "${file}") lacks '${line}'; reminding ${agent}"
      herdr_agent_prompt_wait "$(read_meta "${project_root}" "${slug}" "agent-${agent}")" "${reminder}" 0 || true
      reminded=1
    fi
    if [[ "${BLOCK_WAIT}" != "0" ]] && (( waited >= BLOCK_WAIT )); then
      set_status "${project_root}" "${slug}" "failed:blocked:${agent}"
      die "${file} never got '${line}'"
    fi
    sleep 1
    waited=$((waited + 1))
  done
}

# Find the PR for feat/<slug>, even one opened outside ht, and remember it.
resolve_pr_url() {
  local clone="$1" project_root="$2" slug="$3"
  local url
  url="$(get_pr_url "${project_root}" "${slug}")"
  if [[ -z "${url}" ]]; then
    url="$(cd "${clone}" && gh pr list --head "feat/${slug}" --state all --json url --jq '.[0].url // empty' 2>/dev/null || true)"
    [[ -z "${url}" ]] || set_pr_url "${project_root}" "${slug}" "${url}"
  fi
  printf '%s
' "${url}"
}

# Post a file to the PR once (a run-state marker stops repeats across
# resumes). Best effort: a missing PR or a gh failure is logged, never fatal.
post_pr_note() {
  local clone="$1" project_root="$2" slug="$3" file="$4" title="$5" marker="$6"
  [[ "${OPEN_PR}" == "1" && -f "${file}" ]] || return 0
  [[ -z "$(read_meta "${project_root}" "${slug}" "${marker}")" ]] || return 0
  local url body
  url="$(resolve_pr_url "${clone}" "${project_root}" "${slug}")"
  if [[ -z "${url}" ]]; then
    append_log "${project_root}" "${slug}" "no PR for feat/${slug} yet; ${title} waits"
    return 0
  fi
  body="$(printf '### %s\n\n%s\n' "${title}" "$(cat "${file}")")"
  if (cd "${clone}" && gh pr comment "${url}" --body "${body}" >/dev/null 2>&1); then
    write_meta "${project_root}" "${slug}" "${marker}" "${url}"
    append_log "${project_root}" "${slug}" "${title} posted to ${url}"
  else
    append_log "${project_root}" "${slug}" "posting ${title} to ${url} failed"
  fi
}

# Post every verifier review not yet on the PR, oldest first.
post_review_comments() {
  local clone="$1" project_root="$2" slug="$3" upto="$4" r
  local kind
  for (( r = 1; r <= upto; r++ )); do
    post_pr_note "${clone}" "${project_root}" "${slug}" "${clone}/.herd/reviews/round-${r}.md" \
      "herd-team round ${r} review" "commented-${r}"
    for kind in build review; do
      grep -qx 'RULINGS: DONE' "${clone}/.herd/rulings/${kind}-${r}.md" 2>/dev/null || continue
      post_pr_note "${clone}" "${project_root}" "${slug}" "${clone}/.herd/rulings/${kind}-${r}.md" \
        "herd-team designer ruling (${kind}, round ${r})" "commented-ruling-${kind}-${r}"
    done
  done
}

render_fix_task() {
  local clone="$1" feature="$2" slug="$3" design_path="$4" round="$5" comments="$6" workspace_rules="$7"
  render_task "${clone}" "fix-${round}" "${HERD_TEAM_PROMPTS}/fix.md" \
    FEATURE "${feature}" \
    SLUG "${slug}" \
    DESIGN "${design_path}" \
    ROUND "${round}" \
    REVIEW ".herd/reviews/round-$((round - 1)).md" \
    RULINGS "$(rulings_for_round "${clone}" "${round}")" \
    BASE "${BASE_BRANCH}" \
    ADV_DIR "${ADV_TEST_DIR}" \
    TEST_CMD "${TEST_CMD:-true}" \
    COMMENTS "${comments}" \
    WORKSPACE_AGENTS "${workspace_rules}" >/dev/null
}

# The build/verify loop. Stages, in order, for one round:
#   prompt  write the programmer task and prompt the programmer
#   wait    wait for .herd/build-<round>.md (and COMMENTS: FULFILLED after round 1)
#   verify  push, write the verifier task and prompt the verifier
#   review  wait for .herd/reviews/round-<round>.md and act on the verdict
# A FAIL always goes back to the programmer as round+1. The loop ends only on
# a PASS (merged or handed to a human), MAX_ROUNDS (0 = no limit), or a hard
# error. `ht resume` re-enters at the stage the files on disk show.
feature_rounds() {
  local project_root="$1"
  local clone="$2"
  local slug="$3"
  local feature="$4"
  local design_path="$5"
  local workspace_rules="$6"
  local round="$7"
  local stage="$8"
  local p_name v_name pr_url
  p_name="$(read_meta "${project_root}" "${slug}" "agent-programmer")"
  v_name="$(read_meta "${project_root}" "${slug}" "agent-verifier")"
  pr_url="$(get_pr_url "${project_root}" "${slug}")"

  while true; do
    write_meta "${project_root}" "${slug}" "round" "${round}"
    if [[ "${stage}" == "prompt" ]]; then
      write_meta "${project_root}" "${slug}" "pre-${round}" "$(git -C "${clone}" rev-parse HEAD)"
      if (( round == 1 )); then
        local build_task
        build_task="$(render_task "${clone}" "build-${round}" "${HERD_TEAM_PROMPTS}/programmer.md" \
          FEATURE "${feature}" \
          SLUG "${slug}" \
          DESIGN "${design_path}" \
          ROUND "${round}" \
          BASE "${BASE_BRANCH}" \
          ADV_DIR "${ADV_TEST_DIR}" \
          TEST_CMD "${TEST_CMD:-true}" \
          WORKSPACE_AGENTS "${workspace_rules}")"
        prompt_role "${project_root}" "${slug}" programmer "${build_task}"
      else
        set_status "${project_root}" "${slug}" "fixing:round-${round}"
        fresh_session "${project_root}" "${slug}" programmer
        prompt_role "${project_root}" "${slug}" programmer "$(task_rel "${clone}" "fix-${round}")"
      fi
      append_log "${project_root}" "${slug}" "round ${round}: programmer prompted"
      stage="wait"
    fi

    if [[ "${stage}" == "wait" ]]; then
      wait_for_file "${project_root}" "${slug}" "programmer" "${clone}/.herd/build-${round}.md"
      if (( round > 1 )); then
        wait_for_line "${project_root}" "${slug}" "programmer" "${clone}/.herd/build-${round}.md" \
          "COMMENTS: FULFILLED" \
          "Your .herd/build-${round}.md does not end with the line COMMENTS: FULFILLED. Finish every comment in $(task_rel "${clone}" "fix-${round}"), commit, then add that line as the last line of .herd/build-${round}.md."
      fi
      local pre
      pre="$(read_meta "${project_root}" "${slug}" "pre-${round}")"
      [[ -n "${pre}" ]] || pre="$(git -C "${clone}" rev-parse HEAD)"
      if ! check_adversarial_untouched "${clone}" "${pre}"; then
        revert_adversarial_changes "${clone}" "${pre}"
        append_log "${project_root}" "${slug}" "round ${round}: programmer edited ${ADV_TEST_DIR}; reverted"
        local tamper_note
        tamper_note="$(run_dir "${project_root}" "${slug}")/tamper-${round}.md"
        printf 'The programmer edited %s in round %s. ht reverted those edits; the verifier runs on its own tests.\n' \
          "${ADV_TEST_DIR}" "${round}" >"${tamper_note}"
        post_pr_note "${clone}" "${project_root}" "${slug}" "${tamper_note}" \
          "herd-team: adversarial tests restored (round ${round})" "commented-tamper-${round}"
      fi
      append_log "${project_root}" "${slug}" "round ${round}: build report written"
      stage="verify"
    fi

    if [[ "${stage}" == "verify" ]]; then
      local questions
      questions="$(design_questions "${clone}/.herd/build-${round}.md")"
      if [[ -n "${questions}" ]]; then
        consult_designer "${project_root}" "${clone}" "${slug}" "${feature}" "${design_path}" "${workspace_rules}" \
          build "${round}" "design questions in the build report" "${questions}"
      fi
      if [[ -z "${pr_url}" ]]; then
        pr_url="$(open_or_update_pr "${clone}" "${project_root}" "${slug}" "${feature}" || true)"
      else
        GIT_TERMINAL_PROMPT=0 git -C "${clone}" push origin "HEAD:feat/${slug}" >/dev/null 2>&1 \
          || append_log "${project_root}" "${slug}" "push feat/${slug} failed; verifier still runs"
      fi
      post_review_comments "${clone}" "${project_root}" "${slug}" $((round - 1))
      pr_url="$(get_pr_url "${project_root}" "${slug}")"
      local prev_review="none"
      (( round > 1 )) && prev_review=".herd/reviews/round-$((round - 1)).md"
      (( round > 1 )) && fresh_session "${project_root}" "${slug}" verifier
      local verify_task
      verify_task="$(render_task "${clone}" "verify-${round}" "${HERD_TEAM_PROMPTS}/verifier.md" \
        FEATURE "${feature}" \
        SLUG "${slug}" \
        DESIGN "${design_path}" \
        ROUND "${round}" \
        BASE "${BASE_BRANCH}" \
        ADV_DIR "${ADV_TEST_DIR}" \
        TEST_CMD "${TEST_CMD:-true}" \
        PR_URL "${pr_url:-https://example.invalid/pr-pending}" \
        BUILD ".herd/build-${round}.md" \
        PREV_REVIEW "${prev_review}" \
        RULINGS "$(rulings_for_round "${clone}" "${round}")" \
        WORKSPACE_AGENTS "${workspace_rules}")"
      prompt_role "${project_root}" "${slug}" verifier "${verify_task}"
      append_log "${project_root}" "${slug}" "round ${round}: verifier prompted"
      stage="review"
    fi

    # stage == review
    local review="${clone}/.herd/reviews/round-${round}.md"
    wait_for_file "${project_root}" "${slug}" "verifier" "${review}"
    mkdir -p "$(run_dir "${project_root}" "${slug}")/reviews"
    cp "${review}" "$(run_dir "${project_root}" "${slug}")/reviews/round-${round}.md"

    local verdict certainty
    verdict="$(read_verdict "${review}")"
    certainty="$(read_certainty "${review}")"
    append_log "${project_root}" "${slug}" "round ${round}: ${verdict} ${certainty}"
    post_review_comments "${clone}" "${project_root}" "${slug}" "${round}"
    pr_url="$(get_pr_url "${project_root}" "${slug}")"

    if [[ "${verdict}" == "VERDICT: PASS" ]]; then
      open_or_update_pr "${clone}" "${project_root}" "${slug}" "${feature}" "${review}" >/dev/null || true
      local ci_report
      ci_report="$(run_dir "${project_root}" "${slug}")/ci-report.md"
      if ! wait_for_ci "${project_root}" "${slug}" "$(get_pr_url "${project_root}" "${slug}")" "${ci_report}"; then
        round=$((round + 1))
        ci_fix_round "${clone}" "${project_root}" "${slug}" "${feature}" "${round}" "${design_path}" "${workspace_rules}" "${ci_report}"
        stage="prompt"
        continue
      fi
      FLAG_REASON="The verifier passed with ${certainty#CERTAINTY: } certainty and asks for a person."
      if maybe_merge_pr "${project_root}" "${slug}" "${review}"; then
        return 0
      fi
      flag_for_review "${clone}" "${project_root}" "${slug}" "${round}" "${FLAG_REASON}"
      if await_human_review "${clone}" "${project_root}" "${slug}" "${feature}" "${design_path}" "${workspace_rules}" "${round}"; then
        return 0
      fi
      round=$((round + 1))
      stage="prompt"
      continue
    fi

    # Verifier FAIL (whatever its CERTAINTY line says): the review goes
    # straight back to the programmer. MAX_ROUNDS=0 (default) means no cap;
    # at a cap the PR is flagged for a person and the loop waits for them.
    if [[ "${MAX_ROUNDS}" != "0" ]] && (( round >= MAX_ROUNDS )); then
      flag_for_review "${clone}" "${project_root}" "${slug}" "${round}" \
        "The verifier still fails after MAX_ROUNDS=${MAX_ROUNDS} rounds. Latest review: .herd/reviews/round-${round}.md"
      if await_human_review "${clone}" "${project_root}" "${slug}" "${feature}" "${design_path}" "${workspace_rules}" "${round}"; then
        return 0
      fi
      round=$((round + 1))
      stage="prompt"
      continue
    fi
    handle_stuck_tests "${project_root}" "${clone}" "${slug}" "${feature}" "${design_path}" "${workspace_rules}" "${round}"
    round=$((round + 1))
    render_fix_task "${clone}" "${feature}" "${slug}" "${design_path}" "${round}" \
      "$(tail -n +3 "${review}")" "${workspace_rules}"
    stage="prompt"
  done
}

herdr_agent_status_of() {
  herdr agent get "$1" 2>/dev/null | jq -r '.result.agent.agent_status // "unknown"' 2>/dev/null || printf 'unknown\n'
}

# Work out where a run stopped from the files in its clone.
# Prints "<round> <stage>", or "0 design" when the design is missing.
resume_point() {
  local clone="$1"
  local design_path="$2"
  if [[ ! -f "${clone}/${design_path}" ]]; then
    printf '0 design\n'
    return 0
  fi
  local n=0 f k
  for f in "${clone}"/.herd/tasks/*.md; do
    [[ -f "${f}" ]] || continue
    [[ "$(task_name_of "${f}")" =~ ^(build|fix)-([0-9]+)$ ]] || continue
    k="${BASH_REMATCH[2]}"
    (( k > n )) && n="${k}"
  done
  if (( n == 0 )); then
    printf '1 prompt\n'
  elif [[ -f "${clone}/.herd/reviews/round-${n}.md" ]]; then
    printf '%s review\n' "${n}"
  elif [[ -n "$(task_rel "${clone}" "verify-${n}")" ]]; then
    printf '%s verified\n' "${n}"
  elif [[ -f "${clone}/.herd/build-${n}.md" ]]; then
    printf '%s verify\n' "${n}"
  else
    printf '%s built\n' "${n}"
  fi
}

# Continue a run whose driver died. Agents keep their panes and context; only
# the schedule is rebuilt. With --detach the driver runs in its own session and
# logs to the run directory, so closing the terminal does not stop the loop.
cmd_resume() {
  local slug="" detach=0 all=0
  local env_test_cmd="${TEST_CMD-}"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --detach) detach=1; shift ;;
      --all) all=1; shift ;;
      *) [[ -z "${slug}" ]] || die "unexpected argument: $1"; slug="$1"; shift ;;
    esac
  done
  if (( all == 1 )); then
    [[ -z "${slug}" ]] || die "usage: ht resume --all"
    load_config ""
    require_cmd git jq herdr
    cmd_resume_all
    return 0
  fi
  [[ -n "${slug}" ]] || die "usage: ht resume <slug> [--detach] | ht resume --all"
  local project_root
  project_root="$(find_project_root)" || die "not inside a git project"
  load_config "${project_root}"
  require_cmd git jq herdr

  if [[ "${HERD_SUPERVISED:-0}" != "1" ]] && supervisor_alive "${project_root}" "${slug}"; then
    info "${slug} is already running under supervisor pid $(read_meta "${project_root}" "${slug}" "supervisor-pid")"
    return 0
  fi
  if driver_alive "${project_root}" "${slug}"; then
    die "${slug} already has a live driver (pid $(read_meta "${project_root}" "${slug}" "driver-pid"))"
  fi
  # A stopped run starts again only when a person asks for it.
  [[ "$(get_status "${project_root}" "${slug}")" != "stopped" ]] || set_status "${project_root}" "${slug}" "running"
  if (( detach == 1 )); then
    [[ -z "${env_test_cmd}" ]] || write_meta "${project_root}" "${slug}" "test-cmd" "${env_test_cmd}"
    start_detached_driver "${project_root}" "${slug}"
    info "resumed ${slug} in the background; log: $(driver_log "${project_root}" "${slug}")"
    return 0
  fi
  claim_driver "${project_root}" "${slug}"
  remember_run_settings "${project_root}" "${slug}" "${env_test_cmd}"

  local clone feature
  clone="$(read_meta "${project_root}" "${slug}" "clone")"
  [[ -n "${clone}" && -d "${clone}" ]] || die "no clone recorded for ${slug}"
  retarget_clone_origin "${project_root}" "${clone}"
  install_role_skills "${clone}"
  feature="$(read_meta "${project_root}" "${slug}" "feature")"
  if [[ -z "${feature}" ]]; then
    feature="$(sed -n 's/^Feature: //p' "${clone}/$(task_rel "${clone}" design)" 2>/dev/null | head -1)"
  fi
  [[ -n "${feature}" ]] || die "cannot tell the feature for ${slug}"

  PROJECT_ROOT_FOR_RUN="${project_root}"
  local workspace_root="" workspace_rules=none
  if workspace_root="$(find_workspace_root "${project_root}")" && [[ -f "${workspace_root}/AGENTS.md" ]]; then
    workspace_rules="${workspace_root}/AGENTS.md"
  fi

  # Agents that are all gone (herdr restarted, machine rebooted) are started
  # again in a new herdr workspace; their work is in the clone's handoff
  # files. Some gone and some live is a mess a person should look at.
  # (herdr down: die, and the supervisor tries again later.)
  herdr agent list >/dev/null 2>&1 || die "herdr is not reachable"
  local role name gone=() label="${slug}" workspace_agents=""
  if [[ -n "${workspace_root}" && -f "${workspace_root}/.herd-workspace.json" ]]; then
    label="$(jq -r '.name' "${workspace_root}/.herd-workspace.json")/${slug}"
  fi
  [[ "${workspace_rules}" == "none" ]] || workspace_agents="${workspace_rules}"
  for role in designer programmer verifier; do
    name="$(read_meta "${project_root}" "${slug}" "agent-${role}")"
    if [[ -z "${name}" || "$(herdr_agent_status_of "${name}")" == "unknown" ]]; then
      gone+=("${role}")
    fi
  done
  if (( ${#gone[@]} == 3 )); then
    append_log "${project_root}" "${slug}" "all agents gone; starting them again"
    start_feature_agents "${clone}" "${slug}" "${label}" "${workspace_agents}"
  else
    for role in "${gone[@]}"; do
      restart_role_agent "${project_root}" "${clone}" "${slug}" "${role}" "${label}"
    done
  fi
  local design_path="docs/design/${slug}.md"
  local point round stage
  point="$(resume_point "${clone}" "${design_path}")"
  round="${point%% *}"
  stage="${point##* }"
  append_log "${project_root}" "${slug}" "resume at round ${round} stage ${stage}"
  info "resume ${slug}: round ${round}, ${stage}"

  local p_name v_name
  p_name="$(read_meta "${project_root}" "${slug}" "agent-programmer")"
  v_name="$(read_meta "${project_root}" "${slug}" "agent-verifier")"
  case "${stage}" in
    design)
      prompt_role "${project_root}" "${slug}" designer "$(task_rel "${clone}" design)"
      wait_for_file "${project_root}" "${slug}" "designer" "${clone}/${design_path}"
      round=1; stage="prompt"
      ;;
    built)
      # Prompted, no report yet. An idle programmer stopped early: prompt again.
      if [[ "$(herdr_agent_status_of "${p_name}")" == "idle" ]]; then
        local task
        task="$(task_rel "${clone}" "build-${round}")"
        (( round > 1 )) && task="$(task_rel "${clone}" "fix-${round}")"
        prompt_role "${project_root}" "${slug}" programmer "${task}"
      fi
      stage="wait"
      ;;
    verified)
      if [[ "$(herdr_agent_status_of "${v_name}")" == "idle" ]]; then
        prompt_role "${project_root}" "${slug}" verifier "$(task_rel "${clone}" "verify-${round}")"
      fi
      stage="review"
      ;;
  esac
  set_status "${project_root}" "${slug}" "running"
  feature_rounds "${project_root}" "${clone}" "${slug}" "${feature}" "${design_path}" "${workspace_rules}" "${round}" "${stage}"
}

cmd_feature() {
  local feature=""
  local branch=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --branch)
        branch="$2"
        shift 2
        ;;
      --dry-run|--force)
        shift
        ;;
      *)
        if [[ -z "${feature}" ]]; then
          feature="$1"
          shift
        else
          die "unexpected argument: $1"
        fi
        ;;
    esac
  done
  [[ -n "${feature}" ]] || die "usage: ht feature \"<desc>\" [--branch name]"
  local project_root
  project_root="$(find_project_root)" || die "not inside a git project"
  local slug
  slug="$(slugify "${branch:-${feature}}")"
  if [[ -n "${branch}" ]]; then
    slug="$(slugify "${branch#feat/}")"
  fi
  run_feature_pipeline "${project_root}" "${feature}" "${slug}" "${branch}"
}

cmd_clean() {
  local slug="${1:-}"
  [[ -n "${slug}" ]] || die "usage: ht clean <slug>"
  local project_root
  project_root="$(find_project_root)" || die "not inside a git project"
  load_config "${project_root}"

  local workspace_id pane
  workspace_id="$(read_meta "${project_root}" "${slug}" "workspace-id")"
  for pane in pane-designer pane-programmer pane-verifier; do
    local id
    id="$(read_meta "${project_root}" "${slug}" "${pane}")"
    if [[ -n "${id}" ]]; then
      herdr_pane_close "${id}" 2>/dev/null || true
    fi
  done
  if [[ -n "${workspace_id}" ]]; then
    herdr_workspace_close "${workspace_id}" 2>/dev/null || true
  fi
  local clone
  clone="$(read_meta "${project_root}" "${slug}" "clone")"
  if [[ -n "${clone}" && -d "${clone}" ]]; then
    rm -rf "${clone}"
  fi
  info "cleaned ${slug}"
}

cmd_status() {
  local project_root=""
  project_root="$(find_project_root 2>/dev/null || true)"
  printf 'slug\tstatus\tdriver\tpr\n'
  if [[ -n "${project_root}" && -d "${project_root}/.herd/runs" ]]; then
    local dir slug status driver
    for dir in "${project_root}/.herd/runs"/*; do
      [[ -d "${dir}" ]] || continue
      slug="$(basename "${dir}")"
      status="$(get_status "${project_root}" "${slug}")"
      if supervisor_alive "${project_root}" "${slug}"; then
        driver="supervised (pid $(read_meta "${project_root}" "${slug}" "supervisor-pid"))"
      elif driver_alive "${project_root}" "${slug}"; then
        driver="pid $(read_meta "${project_root}" "${slug}" "driver-pid")"
      elif run_is_terminal "${status}"; then
        driver="-"
      else
        driver="DEAD (ht resume ${slug} --detach)"
      fi
      printf '%s\t%s\t%s\t%s\n' "${slug}" "${status}" "${driver}" "$(get_pr_url "${project_root}" "${slug}")"
    done
  fi
  if command -v herdr >/dev/null 2>&1; then
    echo
    echo 'herdr agents:'
    herdr_agent_list 2>/dev/null || true
  fi
}
