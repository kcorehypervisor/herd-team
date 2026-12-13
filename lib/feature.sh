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

prepare_feature_clone() {
  local project_root="$1"
  local slug="$2"
  local run_id="$3"
  local clone
  clone="$(feature_clone_dir "${run_id}" "${slug}")"
  mkdir -p "$(dirname "${clone}")"

  if [[ -d "${clone}/.git" ]]; then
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

wait_for_file() {
  local project_root="$1"
  local slug="$2"
  local agent="$3"
  local file="$4"
  local timeout_s="${5:-${BLOCK_WAIT}}"
  local waited=0
  while [[ ! -f "${file}" ]]; do
    set_status "${project_root}" "${slug}" "blocked:${agent}"
    if (( waited >= timeout_s )); then
      set_status "${project_root}" "${slug}" "failed:blocked:${agent}"
      die "expected file missing after block wait: ${file}"
    fi
    sleep 1
    waited=$((waited + 1))
  done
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
  git -C "${clone}" push -u origin "HEAD:feat/${slug}" 2>/dev/null || git -C "${clone}" push -u origin "feat/${slug}"

  local existing
  existing="$(gh pr list --head "feat/${slug}" --json url --jq '.[0].url' 2>/dev/null || true)"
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
  url="$(gh pr create --base "${BASE_BRANCH}" --head "feat/${slug}" --title "feat: ${slug}" --body "${body}")"
  set_pr_url "${project_root}" "${slug}" "${url}"
  printf '%s\n' "${url}"
}

maybe_merge_pr() {
  local project_root="$1"
  local slug="$2"
  local review="$3"
  local verdict certainty
  verdict="$(read_verdict "${review}")"
  certainty="$(read_certainty "${review}")"
  local url
  url="$(get_pr_url "${project_root}" "${slug}")"

  if [[ "${verdict}" == "VERDICT: PASS" && "${certainty}" == "CERTAINTY: 100" ]]; then
    if [[ -n "${url}" ]]; then
      gh pr review "${url}" --approve --body "$(cat "${review}")" \
        || { set_status "${project_root}" "${slug}" "failed:merge"; die "pr review failed for ${slug}"; }
      gh pr merge "${url}" --merge \
        || { set_status "${project_root}" "${slug}" "failed:merge"; die "pr merge failed for ${slug}"; }
      set_status "${project_root}" "${slug}" "merged"
    else
      set_status "${project_root}" "${slug}" "passed"
    fi
    return 0
  fi
  if [[ "${certainty}" == "CERTAINTY: 100" ]]; then
    set_status "${project_root}" "${slug}" "failed:certainty"
    die "CERTAINTY: 100 is only valid with VERDICT: PASS"
  fi

  set_status "${project_root}" "${slug}" "blocked:human-review"
  return 1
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
  set_status "${project_root}" "${slug}" "running"
  append_log "${project_root}" "${slug}" "start feature: ${feature}"

  local workspace_root workspace_agents=""
  if workspace_root="$(find_workspace_root "${project_root}")"; then
    if [[ -f "${workspace_root}/AGENTS.md" ]]; then
      workspace_agents="${workspace_root}/AGENTS.md"
    fi
  fi

  local clone
  clone="$(prepare_feature_clone "${project_root}" "${slug}" "${run_id}")"
  write_meta "${project_root}" "${slug}" "clone" "${clone}"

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
  render_template "${HERD_TEAM_PROMPTS}/designer.md" "${clone}/.herd/tasks/design.md" \
    FEATURE "${feature}" \
    SLUG "${slug}" \
    BASE "${BASE_BRANCH}" \
    WORKSPACE_AGENTS "${workspace_rules}"

  trust_claude_dir "${clone}"
  start_feature_agents "${clone}" "${slug}" "${label}" "${workspace_agents}"

  local d_name p_name v_name
  d_name="$(read_meta "${project_root}" "${slug}" "agent-designer")"
  p_name="$(read_meta "${project_root}" "${slug}" "agent-programmer")"
  v_name="$(read_meta "${project_root}" "${slug}" "agent-verifier")"

  prompt_agent "${d_name}" ".herd/tasks/design.md" "$(role_timeout designer)"
  wait_for_file "${project_root}" "${slug}" "designer" "${clone}/${design_path}"

  if [[ "${DESIGN_APPROVAL}" == "1" ]]; then
    set_status "${project_root}" "${slug}" "blocked:design-approval"
    wait_for_file "${project_root}" "${slug}" "design-approval" "$(run_dir "${project_root}" "${slug}")/design.approved" "${BLOCK_WAIT}"
  fi

  # Ensure design also exists in project tracking copy path under clone only (agents work in clone)
  local round=1
  local pr_url=""
  while true; do
    local pre
    pre="$(git -C "${clone}" rev-parse HEAD)"

    render_template "${HERD_TEAM_PROMPTS}/programmer.md" "${clone}/.herd/tasks/build-${round}.md" \
      FEATURE "${feature}" \
      SLUG "${slug}" \
      DESIGN "${design_path}" \
      ROUND "${round}" \
      BASE "${BASE_BRANCH}" \
      ADV_DIR "${ADV_TEST_DIR}" \
      TEST_CMD "${TEST_CMD:-true}" \
      WORKSPACE_AGENTS "${workspace_rules}"

    if (( round == 1 )); then
      prompt_agent "${p_name}" ".herd/tasks/build-${round}.md" "$(role_timeout programmer)"
    else
      # fix prompt already written
      prompt_agent "${p_name}" ".herd/tasks/fix-${round}.md" "$(role_timeout programmer)"
    fi
    wait_for_file "${project_root}" "${slug}" "programmer" "${clone}/.herd/build-${round}.md"
    if (( round > 1 )) && ! grep -q '^COMMENTS: FULFILLED$' "${clone}/.herd/build-${round}.md"; then
      set_status "${project_root}" "${slug}" "failed:comments"
      die "fix round ${round} missing COMMENTS: FULFILLED"
    fi

    if ! check_adversarial_untouched "${clone}" "${pre}"; then
      set_status "${project_root}" "${slug}" "failed:adversarial-tamper"
      die "programmer modified ${ADV_TEST_DIR}"
    fi

    if [[ -z "${pr_url}" ]]; then
      pr_url="$(open_or_update_pr "${clone}" "${project_root}" "${slug}" "${feature}" || true)"
    else
      git -C "${clone}" push origin "HEAD:feat/${slug}" || true
    fi
    pr_url="$(get_pr_url "${project_root}" "${slug}")"

    render_template "${HERD_TEAM_PROMPTS}/verifier.md" "${clone}/.herd/tasks/verify-${round}.md" \
      FEATURE "${feature}" \
      SLUG "${slug}" \
      DESIGN "${design_path}" \
      ROUND "${round}" \
      BASE "${BASE_BRANCH}" \
      ADV_DIR "${ADV_TEST_DIR}" \
      TEST_CMD "${TEST_CMD:-true}" \
      PR_URL "${pr_url:-https://example.invalid/pr-pending}" \
      WORKSPACE_AGENTS "${workspace_rules}"

    prompt_agent "${v_name}" ".herd/tasks/verify-${round}.md" "$(role_timeout verifier)"
    local review="${clone}/.herd/reviews/round-${round}.md"
    wait_for_file "${project_root}" "${slug}" "verifier" "${review}"

    # sync review into project run dir
    mkdir -p "$(run_dir "${project_root}" "${slug}")/reviews"
    cp "${review}" "$(run_dir "${project_root}" "${slug}")/reviews/round-${round}.md"

    local verdict certainty
    verdict="$(read_verdict "${review}")"
    certainty="$(read_certainty "${review}")"

    if [[ "${verdict}" == "VERDICT: PASS" ]]; then
      open_or_update_pr "${clone}" "${project_root}" "${slug}" "${feature}" "${review}" >/dev/null || true
      if maybe_merge_pr "${project_root}" "${slug}" "${review}"; then
        return 0
      fi
      set_status "${project_root}" "${slug}" "blocked:human-review"
      # Wait for human merge or changes requested
      while true; do
        sleep "${HUMAN_REVIEW_POLL_INTERVAL}"
        local url state review_decision
        url="$(get_pr_url "${project_root}" "${slug}")"
        state="$(gh pr view "${url}" --json state --jq .state 2>/dev/null || true)"
        if [[ "${state}" == "MERGED" ]]; then
          set_status "${project_root}" "${slug}" "merged"
          return 0
        fi
        review_decision="$(gh pr view "${url}" --json reviews --jq '[.reviews[].state] | if index("CHANGES_REQUESTED") then "CHANGES_REQUESTED" else "OK" end' 2>/dev/null || true)"
        if [[ "${review_decision}" == "CHANGES_REQUESTED" ]]; then
          round=$((round + 1))
          local comments
          comments="$(gh api "repos/{owner}/{repo}/pulls/$(gh pr view "${url}" --json number --jq .number)/comments" --jq '.[].body' 2>/dev/null || true)"
          render_template "${HERD_TEAM_PROMPTS}/fix.md" "${clone}/.herd/tasks/fix-${round}.md" \
            FEATURE "${feature}" \
            SLUG "${slug}" \
            DESIGN "${design_path}" \
            ROUND "${round}" \
            REVIEW ".herd/reviews/round-$((round - 1)).md" \
            BASE "${BASE_BRANCH}" \
            ADV_DIR "${ADV_TEST_DIR}" \
            TEST_CMD "${TEST_CMD:-true}" \
            COMMENTS "${comments}"$'\n'"Human requested changes on ${url}" \
            WORKSPACE_AGENTS "${workspace_rules}"
          break
        fi
      done
      continue
    fi

    # Verifier FAIL. Human change requests above ignore this cap.
    if (( round >= MAX_ROUNDS )); then
      set_status "${project_root}" "${slug}" "failed:max-rounds"
      if [[ -n "${pr_url}" ]]; then
        append_log "${project_root}" "${slug}" "PR: ${pr_url}"
      fi
      return 1
    fi
    round=$((round + 1))
    render_template "${HERD_TEAM_PROMPTS}/fix.md" "${clone}/.herd/tasks/fix-${round}.md" \
      FEATURE "${feature}" \
      SLUG "${slug}" \
      DESIGN "${design_path}" \
      ROUND "${round}" \
      REVIEW ".herd/reviews/round-$((round - 1)).md" \
      BASE "${BASE_BRANCH}" \
      ADV_DIR "${ADV_TEST_DIR}" \
      TEST_CMD "${TEST_CMD:-true}" \
      COMMENTS "$(tail -n +3 "${review}")" \
      WORKSPACE_AGENTS "${workspace_rules}"
  done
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
  printf 'slug\tstatus\tpr\n'
  if [[ -n "${project_root}" && -d "${project_root}/.herd/runs" ]]; then
    local dir slug
    for dir in "${project_root}/.herd/runs"/*; do
      [[ -d "${dir}" ]] || continue
      slug="$(basename "${dir}")"
      printf '%s\t%s\t%s\n' "${slug}" "$(get_status "${project_root}" "${slug}")" "$(get_pr_url "${project_root}" "${slug}")"
    done
  fi
  if command -v herdr >/dev/null 2>&1; then
    echo
    echo 'herdr agents:'
    herdr_agent_list 2>/dev/null || true
  fi
}
