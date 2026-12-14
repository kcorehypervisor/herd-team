# Programmer task

Feature: {{FEATURE}}
Slug: {{SLUG}}
Design: {{DESIGN}}
Round: {{ROUND}}
Base branch: {{BASE}}
Adversarial tests: {{ADV_DIR}}
Test command: {{TEST_CMD}}

Read and follow the programmer skill in `.herd/skills/programmer/SKILL.md`. Load `workspace-rules` if available.
Workspace rules file: {{WORKSPACE_AGENTS}}
Read the design at {{DESIGN}}.

Implement every behaviour the design names. Run `{{TEST_CMD}}` when set, and run every test the design names that this machine can run.
Do not modify anything under `{{ADV_DIR}}`.
Do not write `.herd/build-{{ROUND}}.md` while a named behaviour is still missing or a test you can run has not been run. A follow-up, a caveat, or an unrun test means you are not done.
A dispute is only for two readings of the same design sentence. It is not a place to park skipped work.
If the design asks for something that cannot work (the platform forbids it, two sections contradict, a required tool does not exist), do not work around it with a hack such as patching upstream code the design did not ask you to patch. Add one line per problem to the build report, starting at column 0:
`DESIGN-QUESTION: <design section or finding>: <why it cannot work as written>. Proposal: <what you would do instead>`
Finish everything else, then write the report. The designer rules on each question before the verifier runs.
Commit as you go, at least once per behaviour or finding, so no work is lost if your session ends.
When the implementation is committed and those tests have been run, write `.herd/build-{{ROUND}}.md` with the changes, the test command, the result, and any disputes.
