#!/usr/bin/env bash
# shellcheck shell=bash

cmd_coordinate() {
  local goal="${1:-}"
  [[ -n "${goal}" ]] || die "usage: ht coordinate \"<goal>\""
  local project_root
  project_root="$(find_project_root)" || die "not inside a git project"
  load_config "${project_root}"
  require_cmd git jq herdr

  mkdir -p "${project_root}/.herd/tasks" "${project_root}/.herd/opencode"
  local workspace_agents=""
  local workspace_root=""
  if workspace_root="$(find_workspace_root "${project_root}")"; then
    [[ -f "${workspace_root}/AGENTS.md" ]] && workspace_agents="${workspace_root}/AGENTS.md"
  fi

  if [[ "$(role_kind coordinator)" == "opencode" ]]; then
    write_role_opencode_config "${project_root}" coordinator "$(role_model coordinator)" "${workspace_agents}" >/dev/null
    cp "${project_root}/.herd/opencode/coordinator.json" "${project_root}/opencode.json" 2>/dev/null || true
  fi

  install_role_skills "${project_root}"
  render_template "${HERD_TEAM_PROMPTS}/coordinator.md" "${project_root}/.herd/tasks/coordinate.md" \
    GOAL "${goal}" \
    BASE "${BASE_BRANCH}" \
    WORKSPACE_AGENTS "${workspace_agents:-none}"

  local plan c_name=""
  plan="$(plan_file "${project_root}")"
  # ht is the process that watches plan.approved. If that process already
  # exited, the coordinator pane cannot see the file. A later ht coordinate
  # with both files present starts the herdr feature panes and does not
  # ask the coordinator to spawn its own subagents.
  if [[ -f "${plan}" && -f "${project_root}/.herd/plan.approved" ]]; then
    validate_plan "${plan}"
    info "approved plan at ${plan}; starting herdr features"
  else
    local label
    label="coordinate-$(slugify "${goal}")"
    label="${label:0:40}"
    # The coordinator runs in the project itself. Claude blocks on the trust
    # dialog there, and herdr then reports the agent as blocked.
    trust_claude_dir "${project_root}"
    local created root_pane
    created="$(herdr_workspace_create "${project_root}" "${label}")"
    root_pane="$(printf '%s\n' "${created}" | extract_root_pane)"
    c_name="$(agent_name c "$(slugify "${goal}")")"
    herdr_agent_start_role coordinator "${c_name}" "${root_pane}"
    herdr_agent_prompt_wait "${c_name}" "Read and follow .herd/tasks/coordinate.md" "$(role_timeout coordinator)"

    wait_for_file "${project_root}" "plan" "coordinator" "${plan}" "${BLOCK_WAIT}"
    validate_plan "${plan}"

    info "plan ready at ${plan}. Approve by creating .herd/plan.approved"
    wait_for_file "${project_root}" "plan" "plan-approval" "${project_root}/.herd/plan.approved" "${BLOCK_WAIT}"
  fi

  # Wave loop
  while true; do
    validate_plan "${plan}"
    local -a ready=()
    local slug
    while IFS= read -r slug; do
      ready+=("${slug}")
    done < <(ready_nodes "${project_root}" "${plan}")

    # Mark nodes waiting on merge
    while IFS= read -r slug; do
      local status dep
      status="$(get_status "${project_root}" "${slug}")"
      case "${status}" in
        passed|merged|pr-open|running|blocked:human-review|failed:*) continue ;;
      esac
      if dep="$(waiting_for_merge "${project_root}" "${plan}" "${slug}")"; then
        set_status "${project_root}" "${slug}" "blocked:needs-merge:${dep}"
      fi
    done < <(plan_slugs "${plan}")

    if [[ ${#ready[@]} -eq 0 ]]; then
      # Check if all done
      local all_done=1
      while IFS= read -r slug; do
        status="$(get_status "${project_root}" "${slug}")"
        case "${status}" in
          passed|merged) ;;
          blocked:needs-merge:*|blocked:human-review|pr-open)
            all_done=0
            # poll merges
            local dep="${status#blocked:needs-merge:}"
            if [[ "${status}" == blocked:needs-merge:* ]]; then
              if dependency_merged "${project_root}" "${dep}"; then
                set_status "${project_root}" "${dep}" "merged"
              fi
            fi
            if [[ "${status}" == "blocked:human-review" || "${status}" == "pr-open" ]]; then
              local url
              url="$(get_pr_url "${project_root}" "${slug}")"
              if [[ -n "${url}" ]]; then
                local state
                state="$(gh pr view "${url}" --json state --jq .state 2>/dev/null || true)"
                if [[ "${state}" == "MERGED" ]]; then
                  set_status "${project_root}" "${slug}" "merged"
                fi
              fi
            fi
            ;;
          *)
            all_done=0
            ;;
        esac
      done < <(plan_slugs "${plan}")
      if [[ "${all_done}" -eq 1 ]]; then
        info "coordinate complete"
        return 0
      fi
      sleep "${MERGE_POLL_INTERVAL}"
      continue
    fi

    local -a launch=("${ready[@]}")
    if [[ "${MAX_PARALLEL}" -gt 0 && ${#launch[@]} -gt "${MAX_PARALLEL}" ]]; then
      launch=("${launch[@]:0:${MAX_PARALLEL}}")
    fi

    local pids=()
    for slug in "${launch[@]}"; do
      local desc repo
      desc="$(plan_description "${plan}" "${slug}")"
      repo="$(plan_repo "${plan}" "${slug}")"
      local target="${project_root}"
      if [[ "${repo}" != "." ]]; then
        if [[ -n "${workspace_root}" ]]; then
          target="${workspace_root}/${repo}"
        else
          target="${project_root}/${repo}"
        fi
      fi
      set_status "${project_root}" "${slug}" "running"
      (
        run_feature_pipeline "${target}" "${desc}" "${slug}"
      ) &
      pids+=("$!")
    done

    local pid rc=0
    for pid in "${pids[@]}"; do
      if ! wait "${pid}"; then
        rc=1
      fi
    done

    if [[ "${rc}" -ne 0 && -z "${c_name}" ]]; then
      info "a feature failed"
      return 1
    fi

    if [[ "${rc}" -ne 0 ]]; then
      info "a feature failed; prompting coordinator to rescope pending nodes"
      local old
      old="$(mktemp)"
      cp "${plan}" "${old}"
      herdr_agent_prompt_wait "${c_name}" "Read and follow .herd/tasks/coordinate.md and rescope only pending nodes in .herd/plan.json" "$(role_timeout coordinator)"
      HERD_PLAN_PROJECT="${project_root}" validate_plan_edit "${old}" "${plan}"
      while IFS= read -r slug; do
        local old_desc new_desc
        old_desc="$(plan_description "${old}" "${slug}" 2>/dev/null || true)"
        new_desc="$(plan_description "${plan}" "${slug}" 2>/dev/null || true)"
        if [[ -n "${new_desc}" && "${old_desc}" != "${new_desc}" ]]; then
          local st
          st="$(get_status "${project_root}" "${slug}")"
          case "${st}" in
            failed:*) rm -f "$(run_dir "${project_root}" "${slug}")/status" ;;
          esac
        fi
      done < <(jq -r '.nodes[].slug' "${old}")
      rm -f "${old}"
      rm -f "${project_root}/.herd/plan.approved"
      info "re-approve with .herd/plan.approved"
      wait_for_file "${project_root}" "plan" "plan-approval" "${project_root}/.herd/plan.approved" "${BLOCK_WAIT}"
    fi
  done
}
