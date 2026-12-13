#!/usr/bin/env bash
# shellcheck shell=bash

plan_file() {
  local project_root="$1"
  printf '%s/.herd/plan.json\n' "${project_root}"
}

plan_md_file() {
  local project_root="$1"
  printf '%s/.herd/plan.md\n' "${project_root}"
}

validate_plan() {
  local plan="$1"
  [[ -f "${plan}" ]] || die "missing plan: ${plan}"
  jq -e '(.nodes | type) == "array" and (.nodes | length) > 0' "${plan}" >/dev/null \
    || die "invalid plan structure: ${plan}"

  local dup
  dup="$(jq -r '[.nodes[].slug] | group_by(.) | map(select(length>1) | .[0]) | .[]' "${plan}")"
  [[ -z "${dup}" ]] || die "duplicate plan slug: ${dup}"

  local missing
  missing="$(jq -r '
    (.nodes | map(.slug)) as $all
    | [.nodes[].depends_on[]?] | unique | .[] | select(. as $d | ($all | index($d) | not))
  ' "${plan}")"
  [[ -z "${missing}" ]] || die "plan dependency missing: ${missing}"

  local cycle
  cycle="$(jq -r '
    def dfs($node; $stack):
      if ($stack | index($node)) then "cycle:" + $node
      else
        ([.nodes[] | select(.slug == $node) | (.depends_on // [])[]] | unique) as $next
        | reduce $next[] as $n (null; . // dfs($n; $stack + [$node]))
      end;
    reduce (.nodes[].slug) as $s (null; . // dfs($s; []))
    | . // "ok"
  ' "${plan}")"
  [[ "${cycle}" == "ok" ]] || die "plan validation failed: ${cycle}"
}

plan_slugs() {
  local plan="$1"
  jq -r '.nodes[].slug' "${plan}"
}

plan_node() {
  local plan="$1"
  local slug="$2"
  jq -c --arg slug "${slug}" '.nodes[] | select(.slug == $slug)' "${plan}"
}

plan_depends_on() {
  local plan="$1"
  local slug="$2"
  jq -r --arg slug "${slug}" '.nodes[] | select(.slug == $slug) | (.depends_on // [])[]' "${plan}"
}

plan_description() {
  local plan="$1"
  local slug="$2"
  jq -r --arg slug "${slug}" '.nodes[] | select(.slug == $slug) | .description' "${plan}"
}

plan_repo() {
  local plan="$1"
  local slug="$2"
  jq -r --arg slug "${slug}" '.nodes[] | select(.slug == $slug) | (.repo // ".")' "${plan}"
}

node_ready() {
  local project_root="$1"
  local plan="$2"
  local slug="$3"
  local status dep
  status="$(get_status "${project_root}" "${slug}")"
  case "${status}" in
    passed|pr-open|merged|failed:*|running) return 1 ;;
    blocked:needs-merge:*) ;;
    blocked:*) return 1 ;;
  esac
  while IFS= read -r dep; do
    [[ -n "${dep}" ]] || continue
    local dep_status
    dep_status="$(get_status "${project_root}" "${dep}")"
    case "${dep_status}" in
      passed|merged) ;;
      pr-open)
        # dependency PR open means not merged yet
        return 1
        ;;
      *)
        return 1
        ;;
    esac
    # also require merge on base when PR exists
    if [[ -n "$(get_pr_url "${project_root}" "${dep}")" ]]; then
      if ! dependency_merged "${project_root}" "${dep}"; then
        return 1
      fi
    fi
  done < <(plan_depends_on "${plan}" "${slug}")
  return 0
}

ready_nodes() {
  local project_root="$1"
  local plan="$2"
  local slug
  while IFS= read -r slug; do
    if node_ready "${project_root}" "${plan}" "${slug}"; then
      printf '%s\n' "${slug}"
    fi
  done < <(plan_slugs "${plan}")
}

waiting_for_merge() {
  local project_root="$1"
  local plan="$2"
  local slug="$3"
  local dep
  while IFS= read -r dep; do
    [[ -n "${dep}" ]] || continue
    local dep_status
    dep_status="$(get_status "${project_root}" "${dep}")"
    if [[ "${dep_status}" == "pr-open" ]] || [[ "${dep_status}" == "blocked:human-review" ]]; then
      printf '%s\n' "${dep}"
      return 0
    fi
    if [[ -n "$(get_pr_url "${project_root}" "${dep}")" ]] && ! dependency_merged "${project_root}" "${dep}"; then
      printf '%s\n' "${dep}"
      return 0
    fi
  done < <(plan_depends_on "${plan}" "${slug}")
  return 1
}

dependency_merged() {
  local project_root="$1"
  local slug="$2"
  local url
  url="$(get_pr_url "${project_root}" "${slug}")"
  [[ -n "${url}" ]] || return 1
  local state
  state="$(gh pr view "${url}" --json state --jq .state 2>/dev/null || true)"
  [[ "${state}" == "MERGED" ]]
}

validate_plan_edit() {
  local old_plan="$1"
  local new_plan="$2"
  validate_plan "${new_plan}"
  local slug status
  while IFS= read -r slug; do
    status="$(jq -r --arg slug "${slug}" '
      (.nodes[] | select(.slug == $slug) | .depends_on // []) as $old
      | $old
    ' "${old_plan}" 2>/dev/null || true)"
    # completed/running nodes must keep same depends_on and remain present
    local run_status
    # caller passes project via env HERD_PLAN_PROJECT
    run_status="$(get_status "${HERD_PLAN_PROJECT}" "${slug}")"
    case "${run_status}" in
      passed|merged|pr-open|running|blocked:*)
        jq -e --arg slug "${slug}" '
          .nodes | map(select(.slug == $slug)) | length == 1
        ' "${new_plan}" >/dev/null || die "cannot remove active/completed node: ${slug}"
        local old_deps new_deps
        old_deps="$(jq -c --arg slug "${slug}" '.nodes[] | select(.slug == $slug) | (.depends_on // [])' "${old_plan}")"
        new_deps="$(jq -c --arg slug "${slug}" '.nodes[] | select(.slug == $slug) | (.depends_on // [])' "${new_plan}")"
        [[ "${old_deps}" == "${new_deps}" ]] || die "cannot change depends_on for active/completed node: ${slug}"
        ;;
    esac
  done < <(jq -r '.nodes[].slug' "${old_plan}")
}
