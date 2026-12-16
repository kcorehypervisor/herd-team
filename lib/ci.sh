#!/usr/bin/env bash
# CI gate: a verifier PASS is not enough. The PR's checks must pass too,
# or their failures go back to the programmer as the next round.

# Print the state of the PR's checks on its head commit: pass, fail,
# pending or none. On fail, write a report of the failing jobs to $2.
ci_state() {
  local url="$1" out="$2" json total pending failing name link job
  json="$(gh pr checks "${url}" --json name,bucket,link 2>/dev/null || true)"
  [[ "${json}" == \[* ]] || json='[]'
  total="$(jq 'length' <<<"${json}")"
  pending="$(jq '[.[] | select(.bucket == "pending")] | length' <<<"${json}")"
  if (( total == 0 )); then
    printf 'none\n'
    return 0
  fi
  if (( pending > 0 )); then
    printf 'pending\n'
    return 0
  fi
  failing="$(jq -r '.[] | select(.bucket == "fail") | "\(.name)\t\(.link)"' <<<"${json}")"
  if [[ -z "${failing}" ]]; then
    printf 'pass\n'
    return 0
  fi
  {
    printf 'CI checks failed on %s (head %s).\n\n' "${url}" \
      "$(gh pr view "${url}" --json headRefOid --jq .headRefOid 2>/dev/null || echo unknown)"
    printf 'These GitHub Actions jobs fail although the local tests pass. Find why they fail in CI: fix the code, or the workflow when the CI environment is the cause. Do not skip, ignore or weaken a test to make a check pass.\n'
    while IFS=$'\t' read -r name link; do
      printf '\n### %s\n%s\n\n```\n' "${name}" "${link}"
      job="$(sed -nE 's#.*/actions/runs/[0-9]+/job/([0-9]+).*#\1#p' <<<"${link}")"
      if [[ -n "${job}" ]]; then
        gh run view --job "${job}" --log-failed 2>/dev/null \
          | cut -f3- | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z //' \
          | grep -E -B2 -A6 '(^|[^A-Za-z_])(error(\[E[0-9]+\])?:|Error:|FAILED|FAIL:|panicked|assertion|Traceback)' \
          | grep -vE 'useradd warning|copying path|^ *(Downloaded|Compiling|Checking) ' \
          | head -n "${CI_LOG_LINES}" || true
      fi
      printf '```\n'
    done <<<"${failing}"
  } >"${out}"
  printf 'fail\n'
}

# Wait while the PR's checks run. Returns 0 when they pass (or the repo has
# no checks after CI_START_GRACE seconds), 1 when one fails, with the
# report in $4. CI_GATE=0 turns the gate off.
wait_for_ci() {
  local project_root="$1" slug="$2" url="$3" out="$4" start state
  [[ "${CI_GATE}" == "1" && -n "${url}" ]] || return 0
  start="$(date +%s)"
  set_status "${project_root}" "${slug}" "ci:waiting"
  while true; do
    state="$(ci_state "${url}" "${out}")"
    case "${state}" in
      pass) append_log "${project_root}" "${slug}" "CI passed on ${url}"; return 0 ;;
      fail) return 1 ;;
      none)
        if (( $(date +%s) - start >= CI_START_GRACE )); then
          append_log "${project_root}" "${slug}" "no CI checks on ${url} after ${CI_START_GRACE}s"
          return 0
        fi
        ;;
    esac
    sleep "${CI_POLL_INTERVAL}"
  done
}

# Send failing checks to the programmer as round $5 and note it on the PR.
ci_fix_round() {
  local clone="$1" project_root="$2" slug="$3" feature="$4" round="$5" design_path="$6" workspace_rules="$7" report="$8"
  local sha
  sha="$(gh pr view "$(get_pr_url "${project_root}" "${slug}")" --json headRefOid --jq .headRefOid 2>/dev/null || true)"
  write_meta "${project_root}" "${slug}" "ci-handled-sha" "${sha:-unknown}"
  cp "${report}" "$(run_dir "${project_root}" "${slug}")/ci-$((round - 1)).md"
  append_log "${project_root}" "${slug}" "round $((round - 1)): CI failed; failures go to the programmer as round ${round}"
  post_pr_note "${clone}" "${project_root}" "${slug}" "${report}" \
    "herd-team: CI failed, back to the programmer (round ${round})" "commented-ci-${round}"
  render_fix_task "${clone}" "${feature}" "${slug}" "${design_path}" "${round}" \
    "$(cat "${report}")" "${workspace_rules}"
}
