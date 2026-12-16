#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "${ROOT}/tests/helpers.sh"
HT="${ROOT}/bin/herd-team"
chmod +x "${HT}" "${ROOT}/tests/stubs/"*

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1" >&2; exit 1; }

test_render_special_chars() {
  setup_path
  local out
  out="$(mktemp)"
  # shellcheck disable=SC1091
  source "${ROOT}/lib/common.sh"
  # shellcheck disable=SC1091
  source "${ROOT}/lib/render.sh"
  local feat=$'feat / path & "quotes"\nsecond line'
  render_template "${ROOT}/prompts/designer.md" "${out}" FEATURE "${feat}" SLUG "x" BASE "main"
  grep -q 'feat / path & "quotes"' "${out}" || fail "render special chars"
  pass "render special chars"
}

test_ws_new_idempotent() {
  setup_path
  load_config() { :; }
  local ws
  ws="$(mktemp -d)/acme"
  "${HT}" ws new "${ws}" --name acme
  assert_file "${ws}/.herd-workspace.json"
  assert_file "${ws}/AGENTS.md"
  [[ -L "${ws}/CLAUDE.md" ]] || fail "CLAUDE.md should be a symlink"
  [[ -L "${ws}/GEMINI.md" ]] || fail "GEMINI.md should be a symlink"
  "${HT}" ws new "${ws}" --name acme
  pass "ws new idempotent"
}

test_dry_run_zero_changes() {
  setup_path
  local ws
  ws="$(mktemp -d)/dry"
  "${HT}" --dry-run ws new "${ws}" --name dry
  [[ ! -e "${ws}/.herd-workspace.json" ]] || fail "dry-run created files"
  pass "dry-run zero changes"
}

test_project_adopt_branch() {
  setup_path
  local proj
  proj="$(mktemp -d)/repo"
  make_project "${proj}"
  git -C "${proj}" checkout -q -b main 2>/dev/null || true
  (cd "${proj}" && "${HT}" project adopt .)
  local branch
  branch="$(git -C "${proj}" rev-parse --abbrev-ref HEAD)"
  assert_eq "${branch}" "chore/herd-team-adopt" "adopt branch"
  [[ -L "${proj}/CLAUDE.md" ]] || fail "adopt CLAUDE.md symlink"
  [[ -L "${proj}/GEMINI.md" ]] || fail "adopt GEMINI.md symlink"
  pass "project adopt uses chore branch"
}

test_plan_cycle_rejected() {
  setup_path
  local plan
  plan="$(mktemp)"
  cat >"${plan}" <<'JSON'
{"base":"main","nodes":[
  {"slug":"a","description":"a","depends_on":["b"]},
  {"slug":"b","description":"b","depends_on":["a"]}
]}
JSON
  if (
    # shellcheck disable=SC1091
    source "${ROOT}/lib/common.sh"
    # shellcheck disable=SC1091
    source "${ROOT}/lib/status.sh"
    # shellcheck disable=SC1091
    source "${ROOT}/lib/plan.sh"
    validate_plan "${plan}"
  ) 2>/dev/null; then
    fail "cycle should be rejected"
  fi
  pass "plan cycle rejected"
}

test_wave_independent_nodes() {
  setup_path
  # shellcheck disable=SC1091
  source "${ROOT}/lib/common.sh"
  # shellcheck disable=SC1091
  source "${ROOT}/lib/status.sh"
  # shellcheck disable=SC1091
  source "${ROOT}/lib/plan.sh"
  local proj plan ready
  proj="$(mktemp -d)/proj"
  mkdir -p "${proj}"
  plan="$(mktemp)"
  cat >"${plan}" <<'JSON'
{"base":"main","nodes":[
  {"slug":"alpha","description":"a","depends_on":[]},
  {"slug":"beta","description":"b","depends_on":[]}
]}
JSON
  mapfile -t ready < <(ready_nodes "${proj}" "${plan}")
  assert_eq "${#ready[@]}" "2" "two independent ready"
  printf '%s\n' "${ready[@]}" | grep -qx alpha || fail "alpha ready"
  printf '%s\n' "${ready[@]}" | grep -qx beta || fail "beta ready"
  pass "wave independent nodes"
}

test_needs_merge_then_ready() {
  setup_path
  # shellcheck disable=SC1091
  source "${ROOT}/lib/common.sh"
  # shellcheck disable=SC1091
  source "${ROOT}/lib/status.sh"
  # shellcheck disable=SC1091
  source "${ROOT}/lib/plan.sh"
  local proj plan dep
  proj="$(mktemp -d)/proj"
  mkdir -p "${proj}"
  plan="$(mktemp)"
  cat >"${plan}" <<'JSON'
{"base":"main","nodes":[
  {"slug":"schema","description":"schema","depends_on":[]},
  {"slug":"api","description":"api","depends_on":["schema"]}
]}
JSON
  set_status "${proj}" "schema" "blocked:human-review"
  set_pr_url "${proj}" "schema" "https://github.com/example/repo/pull/1"
  echo "OPEN" >"${HERD_FAKE_GH_STATE}/pr-state"
  echo "https://github.com/example/repo/pull/1" >"${HERD_FAKE_GH_STATE}/pr-url"
  dep="$(waiting_for_merge "${proj}" "${plan}" "api")"
  assert_eq "${dep}" "schema" "waiting for schema"
  local ready
  ready="$(ready_nodes "${proj}" "${plan}" | tr '\n' ' ')"
  [[ "${ready}" != *api* ]] || fail "api should not be ready"
  set_status "${proj}" "api" "blocked:needs-merge:schema"
  set_status "${proj}" "schema" "merged"
  echo "MERGED" >"${HERD_FAKE_GH_STATE}/pr-state"
  ready="$(ready_nodes "${proj}" "${plan}")"
  assert_eq "${ready}" "api" "api ready after merge even if still marked needs-merge"
  set_status "${proj}" "api" "failed:max-rounds"
  ready="$(ready_nodes "${proj}" "${plan}" || true)"
  [[ "${ready}" != *api* ]] || fail "failed node must not relaunch"
  pass "needs-merge until dependency merged"
}

test_rebase_conflict() {
  setup_path
  # shellcheck disable=SC1091
  source "${ROOT}/lib/common.sh"
  # shellcheck disable=SC1091
  source "${ROOT}/lib/config.sh"
  # shellcheck disable=SC1091
  source "${ROOT}/lib/status.sh"
  # shellcheck disable=SC1091
  source "${ROOT}/lib/feature.sh"
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  load_config "${proj}"
  local run_id="rebase-test-$$" slug="conflict" clone
  rm -rf "/mnt/data/tmp/herd-team/${run_id}"
  clone="$(prepare_feature_clone "${proj}" "${slug}" "${run_id}")"
  # Diverge clone and origin/main on the same file.
  printf 'clone side\n' >"${clone}/README.md"
  git -C "${clone}" add README.md
  git -C "${clone}" commit -q -m "clone change"
  printf 'main side\n' >"${proj}/README.md"
  git -C "${proj}" add README.md
  git -C "${proj}" commit -q -m "main change"
  git -C "${proj}" push origin main -q
  if ( prepare_feature_clone "${proj}" "${slug}" "${run_id}" >/dev/null 2>&1 ); then
    fail "rebase conflict should fail"
  fi
  local st
  st="$(get_status "${proj}" "${slug}")"
  assert_eq "${st}" "failed:rebase" "rebase conflict status"
  pass "rebase conflict becomes failed:rebase"
}

test_feature_pass_round1() {
  setup_path
  export HERD_FAKE_SCENARIO=pass
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && BLOCK_WAIT=10 HERD_FAKE_SCENARIO=pass "${HT}" feature "add hello")
  local status
  status="$(cat "${proj}/.herd/runs/add-hello/status")"
  assert_eq "${status}" "merged" "pass round1 status"
  local starts
  starts="$(grep -c 'agent start' "${HERD_FAKE_STATE}/commands.log")"
  assert_eq "${starts}" "3" "three agent starts"
  grep -E 'agent start d-add-hello --kind claude' "${HERD_FAKE_STATE}/commands.log" >/dev/null \
    || fail "designer kind"
  grep -E 'agent start p-add-hello --kind opencode' "${HERD_FAKE_STATE}/commands.log" >/dev/null \
    || fail "programmer kind"
  grep -E 'agent start v-add-hello --kind agy' "${HERD_FAKE_STATE}/commands.log" >/dev/null \
    || fail "verifier kind"
  grep -E 'agent start d-add-hello --kind claude .* -- --model claude-opus-5-5 --permission-mode auto' "${HERD_FAKE_STATE}/commands.log" >/dev/null \
    || fail "designer claude-opus-5-5 auto argv"
  grep -E 'agent start v-add-hello --kind agy .* -- --model gemini-4-neon-high --mode auto' "${HERD_FAKE_STATE}/commands.log" >/dev/null \
    || fail "verifier gemini-4-neon-high auto argv"
  local clone
  clone="$(cat "${proj}/.herd/runs/add-hello/clone")"
  [[ ! -f "${clone}/.herd/opencode/designer.json" ]] || fail "designer should not get OPENCODE_CONFIG"
  assert_file "${clone}/.herd/opencode/programmer.json"
  [[ ! -f "${clone}/.herd/opencode/verifier.json" ]] || fail "verifier should not get OPENCODE_CONFIG"
  assert_eq "$(jq -r .model "${clone}/.herd/opencode/programmer.json")" "deepseek/deepseek-v4-pro" "programmer model"
  grep -q 'pr merge' "${HERD_FAKE_GH_STATE}/commands.log" || fail "certainty 100 should merge"
  pass "feature pass round 1"
}

test_feature_fail_then_pass() {
  setup_path
  export HERD_FAKE_SCENARIO=fail-then-pass
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && BLOCK_WAIT=10 "${HT}" feature "fix then pass")
  local status
  status="$(cat "${proj}/.herd/runs/fix-then-pass/status")"
  assert_eq "${status}" "merged" "fail then pass"
  pass "feature fail then pass"
}

test_feature_never_pass() {
  setup_path
  export HERD_FAKE_SCENARIO=never-pass
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  # At MAX_ROUNDS the PR is flagged for a person and the loop waits; the
  # fake person merges it.
  (cd "${proj}" && BLOCK_WAIT=10 MAX_ROUNDS=2 HERD_FAKE_HUMAN=merge "${HT}" feature "never passes") \
    || fail "the loop must not fail at MAX_ROUNDS"
  assert_eq "$(cat "${proj}/.herd/runs/never-passes/status")" "merged" "flagged run merged by a person"
  grep -q 'flagged for human review' "${proj}/.herd/runs/never-passes/log/events.log" || fail "not flagged"
  pass "MAX_ROUNDS flags the PR for review instead of failing"
}

test_feature_blocked() {
  setup_path
  export HERD_FAKE_SCENARIO=blocked
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  if (cd "${proj}" && BLOCK_WAIT=3 "${HT}" feature "blocked agent"); then
    fail "should fail blocked"
  fi
  local status
  status="$(cat "${proj}/.herd/runs/blocked-agent/status" 2>/dev/null || true)"
  [[ "${status}" == failed:blocked:* || "${status}" == blocked:* || "${status}" == failed:* ]] || fail "unexpected status ${status}"
  pass "feature blocked agent"
}

test_feature_tamper() {
  setup_path
  export HERD_FAKE_SCENARIO=tamper
  local proj clone
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && BLOCK_WAIT=10 "${HT}" feature "tamper adv") || fail "tampering must not stop the loop"
  clone="$(cat "${proj}/.herd/runs/tamper-adv/clone")"
  assert_eq "$(cat "${proj}/.herd/runs/tamper-adv/status")" "merged" "tamper run continues"
  [[ -z "$(git -C "${clone}" ls-files tests/adversarial/cheat_test.sh)" ]] || fail "programmer edit to tests/adversarial not reverted"
  grep -q 'reverted' "${proj}/.herd/runs/tamper-adv/log/events.log" || fail "revert not logged"
  pass "programmer edits to tests/adversarial are reverted and the loop goes on"
}

test_certainty_human() {
  setup_path
  export HERD_FAKE_SCENARIO=human
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (
    cd "${proj}"
    timeout 25 env BLOCK_WAIT=10 HUMAN_REVIEW_POLL_INTERVAL=60 "${HT}" feature "needs human"
  ) >/tmp/herd-human-test.out 2>&1 || true
  local st
  st="$(cat "${proj}/.herd/runs/needs-human/status" 2>/dev/null || true)"
  assert_eq "${st}" "blocked:human-review" "human review status"
  assert_file "${proj}/.herd/runs/needs-human/pr-url"
  if grep -q 'pr merge' "${HERD_FAKE_GH_STATE}/commands.log" 2>/dev/null; then
    fail "human certainty must not merge"
  fi
  pass "certainty human leaves PR open"
}

test_changes_requested() {
  setup_path
  export HERD_FAKE_SCENARIO=changes-requested
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && BLOCK_WAIT=10 HUMAN_REVIEW_POLL_INTERVAL=1 "${HT}" feature "human comments")
  local status
  status="$(cat "${proj}/.herd/runs/human-comments/status")"
  assert_eq "${status}" "merged" "changes requested then merge"
  grep -q 'fix-2.md' "${HERD_FAKE_STATE}/prompts.log" || fail "expected fix task after CHANGES_REQUESTED"
  pass "CHANGES_REQUESTED sends fix task"
}

test_no_secrets() {
  assert_no_secrets_in_tree "${ROOT}"
  assert_file "${ROOT}/examples/opencode.jsonc"
  pass "no secrets in tree"
}

test_import_local_bare() {
  setup_path
  local bare ws
  bare="$(mktemp -d)/src.git"
  ws="$(mktemp -d)/ws"
  local src
  src="$(mktemp -d)/src"
  make_project "${src}"
  git clone --bare "${src}" "${bare}" -q
  "${HT}" ws new "${ws}" --name ws
  (cd "${ws}" && "${HT}" project import "${bare}" --name imported)
  assert_file "${ws}/imported/AGENTS.md"
  pass "import local bare"
}

test_ws_open_reuses_label() {
  setup_path
  local ws proj
  ws="$(mktemp -d)/ws"
  "${HT}" ws new "${ws}" --name ws
  proj="${ws}/proj"
  make_project "${proj}"
  jq --arg name "proj" --arg path "proj" \
    '.projects = [{name:$name, path:$path, url:""}]' \
    "${ws}/.herd-workspace.json" >"${ws}/.herd-workspace.json.tmp"
  mv "${ws}/.herd-workspace.json.tmp" "${ws}/.herd-workspace.json"
  (cd "${ws}" && "${HT}" ws open)
  local first_count
  first_count="$(wc -l <"${HERD_FAKE_STATE}/ws.seq" | tr -d ' ')"
  (cd "${ws}" && "${HT}" ws open)
  local second_count
  second_count="$(wc -l <"${HERD_FAKE_STATE}/ws.seq" | tr -d ' ')"
  assert_eq "${first_count}" "${second_count}" "ws open reuses label"
  pass "ws open reuses herdr workspace"
}

test_shellcheck() {
  if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -x "${ROOT}/bin/herd-team" "${ROOT}/lib/"*.sh
    pass "shellcheck"
  else
    echo "SKIP: shellcheck not installed"
  fi
}

test_feature_unlimited_rounds_default() {
  setup_path
  # shellcheck disable=SC1091
  ( unset MAX_ROUNDS; source "${ROOT}/lib/common.sh"; source "${ROOT}/lib/config.sh"; load_config ""; assert_eq "${MAX_ROUNDS}" "0" "MAX_ROUNDS default" )
  pass "MAX_ROUNDS defaults to no cap"
}

test_fail_posts_review_and_fix_round() {
  setup_path
  export HERD_FAKE_SCENARIO=fail-then-pass
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && BLOCK_WAIT=10 "${HT}" feature "post reviews")
  grep -q 'fix-2.md' "${HERD_FAKE_STATE}/prompts.log" || fail "FAIL should prompt the programmer with fix-2.md"
  assert_eq "$(wc -l <"${HERD_FAKE_GH_STATE}/comments.log" | tr -d ' ')" "2" "one PR comment per review"
  pass "fail goes back to programmer and reviews are posted"
}

test_missing_comments_line_reminds() {
  setup_path
  export HERD_FAKE_SCENARIO=forget-comments
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && BLOCK_WAIT=10 "${HT}" feature "forget comments")
  assert_eq "$(cat "${proj}/.herd/runs/forget-comments/status")" "merged" "reminded run merges"
  grep -q 'reminded 2' "${HERD_FAKE_STATE}/reminders.log" || fail "programmer was not reminded"
  pass "missing COMMENTS line sends the programmer back"
}

test_resume_after_driver_stops() {
  setup_path
  export HERD_FAKE_SCENARIO=fail-then-pass
  local proj runs clone
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  runs="$(start_and_crash "${proj}" "resume me" resume-me BLOCK_WAIT=0 IDLE_NUDGE=0)"
  clone="$(cat "${runs}/clone")"
  # The verifier writes its review after the driver died.
  printf 'VERDICT: FAIL\nCERTAINTY: HUMAN\nfinding: broken\n' >"${clone}/.herd/reviews/round-1.md"
  [[ -z "$(task_file "${clone}" fix-2)" ]] || fail "no fix task before resume"
  # As if PR and review 1 came from outside ht: no URL known, nothing posted.
  rm -f "${runs}/pr-url" "${runs}/commented-1" "${HERD_FAKE_GH_STATE}/comments.log"
  (cd "${proj}" && BLOCK_WAIT=10 "${HT}" resume resume-me)
  assert_eq "$(cat "${runs}/status")" "merged" "resumed run merges"
  grep -q 'fix-2.md' "${HERD_FAKE_STATE}/prompts.log" || fail "resume should prompt fix-2.md"
  grep -q 'resume at round 1 stage review' "${runs}/log/events.log" || fail "resume point"
  assert_eq "$(grep -c 'pull/1' "${HERD_FAKE_GH_STATE}/comments.log")" "2" "resume backfills review 1 and posts review 2 once each"
  pass "resume continues from the last review"
}

test_resume_point() {
  setup_path
  # shellcheck disable=SC1091
  source "${ROOT}/lib/feature.sh"
  local c
  c="$(mktemp -d)"
  mkdir -p "${c}/.herd/tasks" "${c}/.herd/reviews" "${c}/docs/design"
  assert_eq "$(resume_point "${c}" docs/design/x.md)" "0 design" "no design"
  : >"${c}/docs/design/x.md"
  assert_eq "$(resume_point "${c}" docs/design/x.md)" "1 prompt" "design only"
  : >"${c}/.herd/tasks/build-1.md"
  assert_eq "$(resume_point "${c}" docs/design/x.md)" "1 built" "prompted"
  : >"${c}/.herd/build-1.md"
  assert_eq "$(resume_point "${c}" docs/design/x.md)" "1 verify" "built"
  : >"${c}/.herd/tasks/verify-1.md"
  assert_eq "$(resume_point "${c}" docs/design/x.md)" "1 verified" "verifier prompted"
  : >"${c}/.herd/reviews/round-1.md"
  assert_eq "$(resume_point "${c}" docs/design/x.md)" "1 review" "reviewed"
  : >"${c}/.herd/tasks/fix-2.md"
  assert_eq "$(resume_point "${c}" docs/design/x.md)" "2 built" "fix prompted"
  # Timestamped task files (the current convention) read the same way.
  : >"${c}/.herd/tasks/20261214T000001Z-verify-2.md"
  assert_eq "$(resume_point "${c}" docs/design/x.md)" "2 verified" "stamped verify task"
  : >"${c}/.herd/tasks/20261214T000002Z-fix-3.md"
  assert_eq "$(resume_point "${c}" docs/design/x.md)" "3 built" "stamped fix task"
  assert_eq "$(task_rel "${c}" fix-3)" ".herd/tasks/20261214T000002Z-fix-3.md" "task_rel finds stamped"
  assert_eq "$(task_rel "${c}" fix-2)" ".herd/tasks/fix-2.md" "task_rel finds legacy"
  : >"${c}/.herd/tasks/20261214T000003Z-rule-build-3.md"
  assert_eq "$(task_rel "${c}" build-3)" "" "rule-build-3 is not build-3"
  pass "resume point from files"
}

test_idle_agent_is_nudged() {
  setup_path
  export HERD_FAKE_SCENARIO=sleepy
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && IDLE_NUDGE=1 IDLE_POLL=1 "${HT}" feature "sleepy coder")
  assert_eq "$(cat "${proj}/.herd/runs/sleepy-coder/status")" "merged" "nudged run merges"
  grep -q 'programmer idle without build-1.md; nudge 1/3' "${proj}/.herd/runs/sleepy-coder/log/events.log" \
    || fail "idle programmer was not nudged"
  grep -qE 'You stopped before finishing \.herd/tasks/[0-9]+T[0-9]+Z-build-1\.md' "${HERD_FAKE_STATE}/prompts.log" \
    || fail "nudge should name the task"
  pass "idle agent without its handoff file is nudged"
}

test_one_driver_per_run() {
  setup_path
  export HERD_FAKE_SCENARIO=pass
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && "${HT}" feature "solo run")
  local runs="${proj}/.herd/runs/solo-run"
  [[ ! -f "${runs}/driver-pid" ]] || fail "driver-pid should be removed when the driver exits"
  grep -qF "${proj}"$'\t'"solo-run" "${XDG_STATE_HOME}/herd-team/runs" || fail "run not registered"
  # A live herd-team process owns the run: a second driver must refuse.
  local fake
  fake="$(mktemp -d)/herd-team-fake-driver"
  printf 'sleep 30\n' >"${fake}"
  bash "${fake}" &
  local holder=$!
  echo "${holder}" >"${runs}/driver-pid"
  echo "blocked:programmer" >"${runs}/status"
  if (cd "${proj}" && "${HT}" resume solo-run 2>/dev/null); then
    kill "${holder}"; fail "second driver should refuse"
  fi
  local st
  st="$(cd "${proj}" && "${HT}" status)"
  grep -q "pid ${holder}" <<<"${st}" || { kill "${holder}"; fail "status shows driver"; }
  kill "${holder}"; wait "${holder}" 2>/dev/null || true
  st="$(cd "${proj}" && "${HT}" status)"
  grep -q 'DEAD' <<<"${st}" || fail "status should show a dead driver"
  pass "one driver per run, and status shows a dead one"
}

test_resume_all_restarts_dead_drivers() {
  setup_path
  export HERD_FAKE_SCENARIO=fail-then-pass
  local proj runs
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  runs="$(start_and_crash "${proj}" "watch me" watch-me BLOCK_WAIT=0 IDLE_NUDGE=0 TEST_CMD='echo kept-test-cmd')"
  assert_eq "$(cat "${runs}/test-cmd")" "echo kept-test-cmd" "TEST_CMD kept with the run"
  # A finished run is left alone.
  echo "merged" >"${runs}/status"
  (cd / && "${HT}" resume --all)
  [[ ! -f "${runs}/log/driver.log" ]] || fail "finished run should not be resumed"
  echo "blocked:verifier" >"${runs}/status"
  printf 'VERDICT: FAIL\nCERTAINTY: HUMAN\nfinding: broken\n' >"$(cat "${runs}/clone")/.herd/reviews/round-1.md"
  (cd / && "${HT}" resume --all)
  wait_status "${runs}/status" merged || true
  assert_eq "$(cat "${runs}/status")" "merged" "watchdog-resumed run merges"
  grep -q 'watchdog: driver gone' "${runs}/log/events.log" || fail "watchdog event"
  grep -q 'echo kept-test-cmd' "$(task_file "$(cat "${runs}/clone")" fix-2)" || fail "resume should reuse the kept TEST_CMD"
  pass "resume --all restarts unfinished runs with dead drivers"
}

test_detach_returns_at_once() {
  setup_path
  local proj fake
  proj="$(mktemp -d)/proj"
  mkdir -p "${proj}/.herd/runs/long"
  fake="$(mktemp -d)/herd-team"
  mkdir -p "${fake}/bin"
  printf '#!/usr/bin/env bash\nsleep 5\n' >"${fake}/bin/herd-team"
  chmod +x "${fake}/bin/herd-team"
  # A driver that runs long must not hold the caller, even inside $(...).
  timeout 3 bash -c 'set -euo pipefail
    source "$1/lib/common.sh"; source "$1/lib/status.sh"; source "$1/lib/driver.sh"
    HERD_TEAM_ROOT="$2"
    out="$(start_detached_driver "$3" long; echo started)"
    [[ "${out}" == started ]]' _ "${ROOT}" "${fake}" "${proj}" \
    || fail "start_detached_driver waited for the driver"
  pass "detached driver returns at once"
}

test_design_question_goes_to_designer() {
  setup_path
  export HERD_FAKE_SCENARIO=design-question
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && "${HT}" feature "ask the designer")
  local clone
  clone="$(cat "${proj}/.herd/runs/ask-the-designer/clone")"
  assert_eq "$(cat "${proj}/.herd/runs/ask-the-designer/status")" "merged" "ruled run merges"
  grep -q 'ruled build-1' "${HERD_FAKE_STATE}/rulings.log" || fail "designer was not asked to rule"
  grep -q 'DESIGN-QUESTION: 2.4' "$(task_file "${clone}" rule-build-1)" || fail "ruling task carries the question"
  [[ -f "${clone}/.herd/skills/programmer/SKILL.md" ]] || fail "role skills copied into the clone"
  grep -q '.herd/skills/adversarial-verifier/SKILL.md' "$(task_file "${clone}" verify-1)" || fail "task names its skill path"
  grep -q 'Design rulings this round: .herd/rulings/build-1.md' "$(task_file "${clone}" verify-1)" || fail "verifier gets the ruling"
  grep -q 'designer ruling (build, round 1)' "${HERD_FAKE_GH_STATE}/commands.log" 2>/dev/null \
    || grep -q 'designer ruling' "${proj}/.herd/runs/ask-the-designer/log/events.log" || fail "ruling posted"
  pass "DESIGN-QUESTION goes to the designer before the verifier"
}

test_stuck_test_goes_to_designer() {
  setup_path
  export HERD_FAKE_SCENARIO=stuck
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && MAX_ROUNDS=0 "${HT}" feature "stuck once")
  local clone
  clone="$(cat "${proj}/.herd/runs/stuck-once/clone")"
  assert_eq "$(cat "${proj}/.herd/runs/stuck-once/status")" "merged" "stuck run merges after ruling"
  grep -q 'ruled review-2' "${HERD_FAKE_STATE}/rulings.log" || fail "stuck test should go to the designer after 2 reviews"
  grep -q 'test_never' "$(task_file "${clone}" rule-review-2)" || fail "ruling task names the stuck test"
  grep -q 'Design rulings to follow (they override the review where they differ): .herd/rulings/review-2.md' \
    "$(task_file "${clone}" fix-3)" || fail "fix round gets the ruling"
  grep -q 'p-stuck-once /new' "${HERD_FAKE_STATE}/sessions.log" || fail "programmer gets a fresh session each round"
  pass "a test stuck for STUCK_ROUNDS reviews goes to the designer"
}

test_stuck_after_ruling_keeps_going() {
  setup_path
  export HERD_FAKE_SCENARIO=stuck-forever
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && MAX_ROUNDS=5 HERD_FAKE_HUMAN=merge "${HT}" feature "stuck forever") \
    || fail "a stuck test must not stop the loop"
  assert_eq "$(cat "${proj}/.herd/runs/stuck-forever/status")" "merged" "stuck run reaches the person"
  grep -q 'ruled review-2' "${HERD_FAKE_STATE}/rulings.log" || fail "first ruling"
  grep -q 'ruled review-4' "${HERD_FAKE_STATE}/rulings.log" || fail "designer asked again while still stuck"
  grep -q 'test_never' "${proj}/.herd/runs/stuck-forever/stuck-tests" || fail "stuck tests recorded"
  grep -q 'tests stuck after a ruling' "${proj}/.herd/runs/stuck-forever/log/events.log" || fail "PR note about stuck tests"
  pass "a test stuck after a ruling goes back to the designer; the loop goes on"
}

# Newest task file for a name, e.g. task_file "$clone" fix-2.
task_file() {
  ls "$1"/.herd/tasks/[0-9]*Z-"$2".md 2>/dev/null | tail -1
}

test_task_files_are_timestamped() {
  setup_path
  export HERD_FAKE_SCENARIO=fail-then-pass
  local proj clone f
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && "${HT}" feature "stamped tasks")
  clone="$(cat "${proj}/.herd/runs/stamped-tasks/clone")"
  for f in design build-1 verify-1 fix-2 verify-2; do
    [[ -n "$(task_file "${clone}" "${f}")" ]] || fail "no timestamped task for ${f}"
  done
  [[ ! -e "${clone}/.herd/tasks/fix-2.md" ]] || fail "unprefixed task file written"
  grep -qE 'Read and follow \.herd/tasks/[0-9]{8}T[0-9]{6}Z-fix-2\.md' "${HERD_FAKE_STATE}/prompts.log" \
    || fail "prompt names the timestamped task"
  pass "task files are .herd/tasks/<timestamp>-<name>.md"
}

test_progress_is_not_stuck() {
  setup_path
  export HERD_FAKE_SCENARIO=progress
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && MAX_ROUNDS=0 "${HT}" feature "making progress")
  assert_eq "$(cat "${proj}/.herd/runs/making-progress/status")" "merged" "progressing run merges"
  [[ ! -s "${HERD_FAKE_STATE}/rulings.log" ]] || fail "a round that fixed a test is not stuck"
  pass "an end-to-end test failing while other findings are fixed is progress"
}

# Wait (up to ~30s) until a run's status file reads <want>.
wait_status() {
  local file="$1" want="$2" i
  for i in $(seq 1 300); do
    [[ "$(cat "${file}" 2>/dev/null)" == "${want}" ]] && return 0
    sleep 0.1
  done
  return 1
}

# Start ht feature in the background with a verifier that misses its first
# prompt, wait until the driver waits on it, then kill -9 the driver (a
# crash: no traps run). Prints the run dir.
start_and_crash() {
  local proj="$1" desc="$2" slug="$3"
  shift 3
  ( cd "${proj}" && env HERD_FAKE_VERIFY_SKIP_ONCE=1 "$@" "${HT}" feature "${desc}" >/dev/null 2>&1 ) &
  local bg=$!
  wait_status "${proj}/.herd/runs/${slug}/status" "blocked:verifier" || fail "driver never waited on the verifier"
  kill -9 "$(cat "${proj}/.herd/runs/${slug}/driver-pid")"
  wait "${bg}" 2>/dev/null || true
  printf '%s\n' "${proj}/.herd/runs/${slug}"
}

test_merge_without_self_approval() {
  setup_path
  export HERD_FAKE_SCENARIO=pass HERD_FAKE_APPROVE_FAIL=1
  local proj
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && "${HT}" feature "own pr") || fail "refused approval must not stop the loop"
  assert_eq "$(cat "${proj}/.herd/runs/own-pr/status")" "merged" "merged without approval"
  grep -q 'approval skipped' "${proj}/.herd/runs/own-pr/log/events.log" || fail "approval failure logged"
  pass "GitHub refusing self-approval still merges"
}

test_ci_failure_goes_to_programmer() {
  setup_path
  export HERD_FAKE_SCENARIO=pass HERD_FAKE_CI=pending,fail
  local proj runs fix
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && "${HT}" feature "ci gate") || fail "a CI failure must not stop the loop"
  runs="${proj}/.herd/runs/ci-gate"
  assert_eq "$(cat "${runs}/status")" "merged" "merged after the CI fix round"
  fix="$(task_file "$(cat "${runs}/clone")" fix-2)"
  [[ -n "${fix}" ]] || fail "no fix-2 task for the CI failure"
  grep -q 'CI checks failed' "${fix}" || fail "fix task lacks the CI report"
  grep -q 'ci_only_test ... FAILED' "${fix}" || fail "fix task lacks the failing log line"
  if grep -q 'Compiling thiserror' "${fix}"; then fail "CI report kept build noise"; fi
  grep -q 'CI failed, back to the programmer' "${HERD_FAKE_GH_STATE}/commands.log" || fail "CI note not posted"
  pass "failing CI checks go back to the programmer, then the PR merges"
}

test_ci_failure_while_flagged() {
  setup_path
  # PASS with HUMAN certainty: CI passes at first, so the PR is flagged;
  # then it fails on the head commit and goes back to the programmer once.
  export HERD_FAKE_SCENARIO=human HERD_FAKE_CI=pass,fail,fail,fail
  local proj runs
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  (cd "${proj}" && timeout 30 "${HT}" feature "ci flagged" >/dev/null 2>&1) &
  runs="${proj}/.herd/runs/ci-flagged"
  local i
  for i in $(seq 1 25); do
    [[ -n "$(task_file "$(cat "${runs}/clone" 2>/dev/null || echo /nonexistent)" fix-2 2>/dev/null)" ]] && break
    sleep 1
  done
  [[ -n "$(task_file "$(cat "${runs}/clone")" fix-2)" ]] || fail "flagged PR with failing CI did not start a round"
  grep -q 'round 1: CI failed' "${runs}/log/events.log" || fail "CI failure not logged"
  wait
  pass "CI failing on a flagged PR starts a fix round"
}

test_supervisor_restarts_driver() {
  setup_path
  export HERD_FAKE_SCENARIO=fail-then-pass
  local proj runs
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  runs="$(start_and_crash "${proj}" "keep going" keep-going BLOCK_WAIT=0 IDLE_NUDGE=0)"
  printf 'VERDICT: FAIL\nCERTAINTY: HUMAN\nfinding: broken\n' >"$(cat "${runs}/clone")/.herd/reviews/round-1.md"
  # herdr is down for the first try: the driver dies, the supervisor retries.
  (cd "${proj}" && HERD_FAKE_HERDR_DOWN_ONCE=1 "${HT}" resume keep-going --detach)
  wait_status "${runs}/status" merged || true
  assert_eq "$(cat "${runs}/status")" "merged" "supervised run merges"
  grep -q 'restarting it in' "${runs}/log/events.log" || fail "supervisor did not restart the driver"
  pass "the supervisor restarts a driver that exits early"
}

test_foreground_driver_hands_off() {
  setup_path
  export HERD_FAKE_SCENARIO=pass HERD_FAKE_VERIFY_SKIP_ONCE=1
  local proj runs bg
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  ( cd "${proj}" && HERD_AUTO_SUPERVISE=1 BLOCK_WAIT=0 IDLE_NUDGE=0 "${HT}" feature "hand off" >/dev/null 2>&1 ) &
  bg=$!
  runs="${proj}/.herd/runs/hand-off"
  wait_status "${runs}/status" "blocked:verifier" || fail "driver never waited on the verifier"
  # Ctrl-C or a closed terminal: the run must carry on in the background.
  kill -TERM "$(cat "${runs}/driver-pid")"
  wait "${bg}" 2>/dev/null || true
  wait_status "${runs}/status" merged || true
  assert_eq "$(cat "${runs}/status")" "merged" "handed-off run merges"
  grep -q 'handing the run to a supervisor' "${runs}/log/events.log" || fail "no handoff"
  pass "a foreground driver that is killed hands the run to a supervisor"
}

test_stop_ends_a_run() {
  setup_path
  export HERD_FAKE_SCENARIO=blocked
  local proj runs bg
  proj="$(mktemp -d)/proj"
  make_project "${proj}"
  ( cd "${proj}" && HERD_AUTO_SUPERVISE=1 BLOCK_WAIT=0 IDLE_NUDGE=0 "${HT}" feature "stop me" >/dev/null 2>&1 ) &
  bg=$!
  runs="${proj}/.herd/runs/stop-me"
  wait_status "${runs}/status" "blocked:verifier" || fail "driver never waited on the verifier"
  (cd "${proj}" && "${HT}" stop stop-me)
  wait "${bg}" 2>/dev/null || true
  sleep 1
  assert_eq "$(cat "${runs}/status")" "stopped" "stopped"
  [[ ! -f "${runs}/supervisor-pid" ]] || ! kill -0 "$(cat "${runs}/supervisor-pid")" 2>/dev/null \
    || fail "ht stop must not hand off to a supervisor"
  pass "ht stop is the one way to end an unfinished run"
}

main() {
  test_render_special_chars
  test_ws_new_idempotent
  test_dry_run_zero_changes
  test_project_adopt_branch
  test_plan_cycle_rejected
  test_wave_independent_nodes
  test_needs_merge_then_ready
  test_rebase_conflict
  test_feature_pass_round1
  test_feature_fail_then_pass
  test_feature_never_pass
  test_feature_blocked
  test_feature_tamper
  test_feature_unlimited_rounds_default
  test_fail_posts_review_and_fix_round
  test_missing_comments_line_reminds
  test_resume_after_driver_stops
  test_resume_point
  test_idle_agent_is_nudged
  test_one_driver_per_run
  test_resume_all_restarts_dead_drivers
  test_detach_returns_at_once
  test_design_question_goes_to_designer
  test_stuck_test_goes_to_designer
  test_stuck_after_ruling_keeps_going
  test_task_files_are_timestamped
  test_progress_is_not_stuck
  test_merge_without_self_approval
  test_ci_failure_goes_to_programmer
  test_ci_failure_while_flagged
  test_supervisor_restarts_driver
  test_foreground_driver_hands_off
  test_stop_ends_a_run
  test_certainty_human
  test_changes_requested
  test_import_local_bare
  test_ws_open_reuses_label
  test_no_secrets
  test_shellcheck
  echo "ALL TESTS PASSED"
}

main "$@"
