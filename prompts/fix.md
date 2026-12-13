# Programmer fix task

Feature: {{FEATURE}}
Slug: {{SLUG}}
Design: {{DESIGN}}
Round: {{ROUND}}
Review: {{REVIEW}}
Base branch: {{BASE}}
Adversarial tests: {{ADV_DIR}}
Test command: {{TEST_CMD}}

Read and follow the programmer skill. Load `workspace-rules` if available.
Workspace rules file: {{WORKSPACE_AGENTS}}

Implement every comment in {{REVIEW}} and any GitHub change requests listed below.
Do not modify anything under `{{ADV_DIR}}`.
Commit the fixes and write `.herd/build-{{ROUND}}.md`.
The last line of that file must be exactly:
COMMENTS: FULFILLED

## Comments

{{COMMENTS}}
