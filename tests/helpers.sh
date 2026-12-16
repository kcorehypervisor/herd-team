#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export HERD_TEAM_ROOT="${ROOT}"
export HERD_TEAM_TEMPLATES="${ROOT}/templates"
export HERD_TEAM_PROMPTS="${ROOT}/prompts"

setup_path() {
  local stubs="${ROOT}/tests/stubs"
  chmod +x "${stubs}/herdr" "${stubs}/gh"
  export PATH="${stubs}:$PATH"
  export HERD_FAKE_STATE="$(mktemp -d)"
  export HERD_FAKE_GH_STATE="$(mktemp -d)"
  export XDG_STATE_HOME="$(mktemp -d)"
  unset TEST_CMD MAX_ROUNDS IDLE_NUDGE IDLE_POLL IDLE_NUDGE_MAX HERD_FAKE_HUMAN HERD_FAKE_APPROVE_FAIL \
    HERD_FAKE_VERIFY_SKIP_ONCE HERD_FAKE_HERDR_DOWN_ONCE HERD_SUPERVISED HERD_FAKE_CI CI_GATE
  # Tests that want the supervisor handoff turn it on themselves.
  export HERD_AUTO_SUPERVISE=0 SUPERVISE_BACKOFF=1 SUPERVISE_BACKOFF_MAX=2
  export BLOCK_WAIT=5
  export HUMAN_REVIEW_POLL_INTERVAL=1
  export MERGE_POLL_INTERVAL=1
  export CI_POLL_INTERVAL=1 CI_START_GRACE=1
}

make_project() {
  local dir="$1"
  mkdir -p "${dir}"
  git -C "${dir}" init -q
  git -C "${dir}" config user.email "test@example.com"
  git -C "${dir}" config user.name "Test"
  printf 'hello\n' >"${dir}/README.md"
  mkdir -p "${dir}/tests/adversarial"
  : >"${dir}/tests/adversarial/.gitkeep"
  cp "${ROOT}/templates/AGENTS.md" "${dir}/AGENTS.md"
  cp "${ROOT}/templates/herd-team.conf" "${dir}/.herd-team.conf"
  printf 'OPEN_PR=1\nTEST_CMD=true\nBASE_BRANCH=main\nMAX_ROUNDS=3\nBLOCK_WAIT=5\n' >>"${dir}/.herd-team.conf"
  git -C "${dir}" add -A
  git -C "${dir}" commit -q -m "init"
  git -C "${dir}" branch -M main
  # local bare origin
  local bare
  bare="$(mktemp -d)/origin.git"
  git clone --bare "${dir}" "${bare}" -q
  git -C "${dir}" remote add origin "${bare}"
  git -C "${dir}" push -u origin main -q
}

assert_eq() {
  local got="$1"
  local want="$2"
  local msg="${3:-}"
  if [[ "${got}" != "${want}" ]]; then
    echo "ASSERT FAIL ${msg}: got=[${got}] want=[${want}]" >&2
    exit 1
  fi
}

assert_file() {
  [[ -f "$1" ]] || { echo "missing file $1" >&2; exit 1; }
}

assert_no_secrets_in_tree() {
  local dir="$1"
  # Fail on private LAN addresses or literal API key assignments that are not env placeholders.
  if grep -R -n --exclude-dir=.git -E '192\.168\.[0-9]+\.[0-9]+' "${dir}" \
    | grep -v 'tests/' \
    | grep -v 'docs/' \
    | grep -v 'README' >/dev/null; then
    echo "private LAN address in tree" >&2
    exit 1
  fi
  if grep -R -n --exclude-dir=.git -E 'apiKey"[[:space:]]*:[[:space:]]*"[^{]' "${dir}" >/dev/null; then
    echo "literal apiKey in tree" >&2
    exit 1
  fi
  if [[ -f "${HOME}/.config/opencode/opencode.json" ]]; then
    # Look for a distinctive local-only marker, not the shared schema prefix.
    local marker
    marker="$(jq -r '
      .provider // {} | to_entries[] | select(.value.options.baseURL? | type == "string" and test("192\\.168\\.|10\\.|172\\.(1[6-9]|2[0-9]|3[0-1])\\.")) | .key
    ' "${HOME}/.config/opencode/opencode.json" 2>/dev/null | head -1 || true)"
    if [[ -n "${marker}" ]]; then
      if grep -R -n --exclude-dir=.git -E "\"${marker}\"" "${dir}" \
        | grep -v 'tests/' \
        | grep -v 'README' >/dev/null; then
        echo "home opencode private provider appears copied into tree" >&2
        exit 1
      fi
    fi
    if grep -R -n --exclude-dir=.git -F 'mcp' "${dir}/examples" >/dev/null 2>&1; then
      echo "examples must not ship MCP server config" >&2
      exit 1
    fi
  fi
}
