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

Implement every behaviour the design names. Run `{{TEST_CMD}}` when set, and run every test the design names that this machine can run.
Do not modify anything under `{{ADV_DIR}}`.
Do not write `.herd/build-{{ROUND}}.md` while a named behaviour is still missing or a test you can run has not been run. A follow-up, a caveat, or an unrun test means you are not done.
A dispute is only for two readings of the same design sentence. It is not a place to park skipped work.
When the implementation is committed and those tests have been run, write `.herd/build-{{ROUND}}.md` with the changes, the test command, the result, and any disputes.
