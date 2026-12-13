# Adversarial verifier task

Feature: {{FEATURE}}
Slug: {{SLUG}}
Design: {{DESIGN}}
Round: {{ROUND}}
Base branch: {{BASE}}
Adversarial tests: {{ADV_DIR}}
Test command: {{TEST_CMD}}
Pull request: {{PR_URL}}

Read and follow the adversarial-verifier skill. Load `workspace-rules` if available.
Workspace rules file: {{WORKSPACE_AGENTS}}

Assume the diff against {{BASE}} is broken.
Prove each finding above minor with a failing test under `{{ADV_DIR}}`.
Commit only those tests. Never edit the implementation.

Write `.herd/reviews/round-{{ROUND}}.md`:
- Line 1: `VERDICT: PASS` or `VERDICT: FAIL`
- Line 2: `CERTAINTY: 100` or `CERTAINTY: HUMAN`

`CERTAINTY: 100` only with `VERDICT: PASS` when you are certain.
If certainty is not 100, leave this URL alone as the last visible line of the terminal:

{{PR_URL}}
