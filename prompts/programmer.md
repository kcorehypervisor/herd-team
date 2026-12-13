# Programmer task

Feature: {{FEATURE}}
Slug: {{SLUG}}
Design: {{DESIGN}}
Round: {{ROUND}}
Base branch: {{BASE}}
Adversarial tests: {{ADV_DIR}}
Test command: {{TEST_CMD}}

Read and follow the programmer skill. Load `workspace-rules` if available.
Workspace rules file: {{WORKSPACE_AGENTS}}
Read the design at {{DESIGN}}.

Implement the design completely. Run `{{TEST_CMD}}` when set.
Do not modify anything under `{{ADV_DIR}}`.
Commit the implementation and write `.herd/build-{{ROUND}}.md` with changes, the test command, the result, and any disputes.
