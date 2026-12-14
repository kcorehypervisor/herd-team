# Adversarial verifier task

Feature: {{FEATURE}}
Slug: {{SLUG}}
Design: {{DESIGN}}
Round: {{ROUND}}
Base branch: {{BASE}}
Adversarial tests: {{ADV_DIR}}
Test command: {{TEST_CMD}}
Pull request: {{PR_URL}}
Build report: {{BUILD}}
Previous review: {{PREV_REVIEW}}
Design rulings this round: {{RULINGS}}

Read and follow the adversarial-verifier skill in `.herd/skills/adversarial-verifier/SKILL.md`. Load `workspace-rules` if available.
Workspace rules file: {{WORKSPACE_AGENTS}}

Assume the diff against {{BASE}} is broken.
Check every finding of the previous review again, and rule on any dispute in the build report.
A design ruling changes the design: where it does, update or remove your own adversarial test so it tests the design as it now reads, commit that separately, and say so in the review. Do not fail the programmer for following a ruling.
Prove each finding above minor with a failing test under `{{ADV_DIR}}`.
Commit only those tests. Never edit the implementation.

Write `.herd/reviews/round-{{ROUND}}.md`:
- Line 1: `VERDICT: PASS` or `VERDICT: FAIL`
- Line 2: `CERTAINTY: 100` or `CERTAINTY: HUMAN`

`CERTAINTY: 100` only with `VERDICT: PASS` when you are certain.
If certainty is not 100, leave this URL alone as the last visible line of the terminal:

{{PR_URL}}
