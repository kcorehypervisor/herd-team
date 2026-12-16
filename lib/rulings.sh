#!/usr/bin/env bash
# shellcheck shell=bash
# The designer stays in the loop after the design is written.
#
# The programmer and verifier cannot change the design, so a design that is
# wrong or impossible would loop forever. Two things send a point back to
# the designer for a ruling:
#   - DESIGN-QUESTION: lines in the programmer's build report;
#   - an adversarial test that fails in STUCK_ROUNDS consecutive reviews.
# Rulings live in .herd/rulings/<kind>-<round>.md and are handed to the
# verifier (who updates its tests to the new design) and the next fix round.

design_questions() {
  grep -E '^DESIGN-QUESTION:' "$1" 2>/dev/null || true
}

# Adversarial test names a review cites, one per line.
review_test_ids() {
  grep -oE '::test_[A-Za-z0-9_]+' "$1" 2>/dev/null | sed 's/^:://' | sort -u || true
}

# Tests stuck over the last STUCK_ROUNDS reviews up to <round>: cited in
# every one of them, in a window where no round fixed anything (every test
# a review cites is cited again by the next). A test name alone is no
# proof: an end-to-end test can fail for a new bug each round while the
# previous round's failures are fixed, and that is progress.
stuck_tests() {
  local clone="$1" round="$2" n="${STUCK_ROUNDS}"
  [[ "${n}" != "0" ]] && (( round >= n )) || return 0
  local r common prev cur fixed
  cur="$(review_test_ids "${clone}/.herd/reviews/round-${round}.md")"
  common="${cur}"
  for (( r = round - 1; r > round - n; r-- )); do
    [[ -f "${clone}/.herd/reviews/round-${r}.md" ]] || return 0
    prev="$(review_test_ids "${clone}/.herd/reviews/round-${r}.md")"
    fixed="$(comm -23 <(printf '%s\n' "${prev}") <(printf '%s\n' "${cur}") | sed '/^$/d')"
    [[ -z "${fixed}" ]] || return 0
    common="$(comm -12 <(printf '%s\n' "${common}") <(printf '%s\n' "${prev}"))"
    cur="${prev}"
  done
  printf '%s\n' "${common}" | sed '/^$/d'
}

rulings_rel() {
  printf '.herd/rulings/%s-%s.md\n' "$1" "$2"
}

# Ruling files the programmer and verifier of <round> must follow.
rulings_for_round() {
  local clone="$1" round="$2" out="" f
  for f in "$(rulings_rel review "$((round - 1))")" "$(rulings_rel build "${round}")"; do
    [[ -f "${clone}/${f}" ]] && out="${out:+${out}, }${f}"
  done
  printf '%s\n' "${out:-none}"
}

# Ask the designer to rule, and wait for the ruling. Safe to call again on
# resume: a written ruling is reused, and a designer already at work is not
# prompted twice.
consult_designer() {
  local project_root="$1" clone="$2" slug="$3" feature="$4" design_path="$5"
  local workspace_rules="$6" kind="$7" round="$8" reason="$9" questions="${10}"
  local rel task_rel
  rel="$(rulings_rel "${kind}" "${round}")"
  task_rel="$(task_rel "${clone}" "rule-${kind}-${round}")"
  if [[ -f "${clone}/${rel}" ]] && grep -qx 'RULINGS: DONE' "${clone}/${rel}"; then
    post_pr_note "${clone}" "${project_root}" "${slug}" "${clone}/${rel}" \
      "herd-team designer ruling (${kind}, round ${round})" "commented-ruling-${kind}-${round}"
    return 0
  fi
  mkdir -p "${clone}/.herd/rulings"
  local d_name
  d_name="$(read_meta "${project_root}" "${slug}" "agent-designer")"
  if [[ -z "${task_rel}" || "$(herdr_agent_status_of "${d_name}")" == "idle" ]]; then
    local review=".herd/reviews/round-${round}.md"
    [[ -f "${clone}/${review}" ]] || review=".herd/reviews/round-$((round - 1)).md"
    task_rel="$(render_task "${clone}" "rule-${kind}-${round}" "${HERD_TEAM_PROMPTS}/rule.md" \
      FEATURE "${feature}" \
      SLUG "${slug}" \
      DESIGN "${design_path}" \
      ROUND "${round}" \
      REASON "${reason}" \
      BUILD ".herd/build-${round}.md" \
      REVIEW "${review}" \
      QUESTIONS "${questions}" \
      ADV_DIR "${ADV_TEST_DIR}" \
      RULINGS_FILE "${rel}" \
      WORKSPACE_AGENTS "${workspace_rules}")"
    set_status "${project_root}" "${slug}" "ruling:${kind}-${round}"
    prompt_role "${project_root}" "${slug}" designer "${task_rel}"
    append_log "${project_root}" "${slug}" "round ${round}: designer asked to rule (${reason})"
  fi
  wait_for_file "${project_root}" "${slug}" "designer" "${clone}/${rel}"
  wait_for_line "${project_root}" "${slug}" "designer" "${clone}/${rel}" "RULINGS: DONE" \
    "Your ruling ${rel} does not end with the line RULINGS: DONE. Finish every point in ${task_rel}, then add that line as the last line of ${rel}."
  append_log "${project_root}" "${slug}" "round ${round}: designer ruled in ${rel}"
  post_pr_note "${clone}" "${project_root}" "${slug}" "${clone}/${rel}" \
    "herd-team designer ruling (${kind}, round ${round})" "commented-ruling-${kind}-${round}"
}

# After a FAIL review: send stuck tests to the designer. A test still
# stuck STUCK_ROUNDS rounds after a ruling that covered it goes back to the
# designer again, and the PR gets a note asking a person to look. The loop
# never stops here.
handle_stuck_tests() {
  local project_root="$1" clone="$2" slug="$3" feature="$4" design_path="$5" workspace_rules="$6" round="$7"
  local stuck
  stuck="$(stuck_tests "${clone}" "${round}")"
  [[ -n "${stuck}" ]] || return 0
  local ruled_file t ruled_at due="" again=""
  ruled_file="$(run_dir "${project_root}" "${slug}")/ruled-tests"
  while IFS= read -r t; do
    ruled_at=""
    [[ -f "${ruled_file}" ]] && ruled_at="$(awk -v t="${t}" '$2 == t { print $1 }' "${ruled_file}" | tail -1)"
    if [[ -z "${ruled_at}" ]]; then
      due="${due}${t}"$'\n'
    elif (( round - ruled_at >= STUCK_ROUNDS )); then
      due="${due}${t}"$'\n'
      again="${again}${t}"$'\n'
    fi
  done <<<"${stuck}"
  [[ -n "${due}" ]] || return 0
  local list="" q reason="tests stuck for ${STUCK_ROUNDS} reviews"
  while IFS= read -r t; do
    [[ -n "${t}" ]] || continue
    list="${list}- ${t}"$'\n'
  done <<<"${due}"
  q="These adversarial tests failed in each of the last ${STUCK_ROUNDS} reviews with nothing fixed in between. Decide whether the design asks for something wrong or impossible (CHANGE), or is right and the programmer must meet it (KEEP, with how):"$'\n\n'"${list}"
  if [[ -n "${again}" ]]; then
    reason="tests still stuck after an earlier ruling"
    q="${q}"$'\n'"Some of these were ruled on before and still fail. Look at the earlier rulings in .herd/rulings/ and give the programmer a different, concrete way forward, or change the design."
    printf '%s' "${again}" >"$(run_dir "${project_root}" "${slug}")/stuck-tests"
    local note
    note="$(run_dir "${project_root}" "${slug}")/stuck-${round}.md"
    printf 'These adversarial tests still fail %s rounds after a designer ruling:\n\n%s\nThe designer is ruling again and the loop continues. A look from a person may help.\n' \
      "${STUCK_ROUNDS}" "$(printf '%s' "${again}" | sed 's/^/- /')" >"${note}"
    post_pr_note "${clone}" "${project_root}" "${slug}" "${note}" \
      "herd-team: tests stuck after a ruling (round ${round})" "commented-stuck-${round}"
    append_log "${project_root}" "${slug}" "round ${round}: still stuck after a ruling: $(printf '%s' "${again}" | tr '\n' ' ')"
  fi
  consult_designer "${project_root}" "${clone}" "${slug}" "${feature}" "${design_path}" "${workspace_rules}" \
    review "${round}" "${reason}" "${q}"
  # A test counts as ruled only when the designer saw it: named in the
  # ruling task ht wrote, or in the ruling itself (one written earlier,
  # for other points, does not cover it).
  local task ruling
  task="$(task_rel "${clone}" "rule-review-${round}")"
  ruling="${clone}/$(rulings_rel review "${round}")"
  while IFS= read -r t; do
    [[ -n "${t}" ]] || continue
    if { [[ -n "${task}" ]] && grep -qF "${t}" "${clone}/${task}"; } || grep -qF "${t}" "${ruling}"; then
      printf '%s %s\n' "${round}" "${t}" >>"${ruled_file}"
    else
      append_log "${project_root}" "${slug}" "round ${round}: ${t} is stuck but ${ruling##*/} does not cover it"
    fi
  done <<<"${due}"
  return 0
}

# Start a fresh agent session before a new round, so a long loop does not
# overflow the agent's context. Everything a round needs is in its files.
fresh_session() {
  local project_root="$1" slug="$2" role="$3"
  [[ "${FRESH_SESSION_PER_ROUND}" == "1" ]] || return 0
  local cmd name
  case "$(role_kind "${role}")" in
    opencode|codex) cmd="/new" ;;
    claude) cmd="/clear" ;;
    *) return 0 ;;
  esac
  name="$(read_meta "${project_root}" "${slug}" "agent-${role}")"
  [[ "$(herdr_agent_status_of "${name}")" == "idle" ]] || return 0
  if herdr_agent_prompt_wait "${name}" "${cmd}" 0 >/dev/null 2>&1; then
    append_log "${project_root}" "${slug}" "${role}: fresh session (${cmd})"
  fi
}
