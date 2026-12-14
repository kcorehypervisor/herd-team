# Programmer fix task

Feature: {{FEATURE}}
Slug: {{SLUG}}
Design: {{DESIGN}}
Round: {{ROUND}}
Review: {{REVIEW}}
Base branch: {{BASE}}
Adversarial tests: {{ADV_DIR}}
Test command: {{TEST_CMD}}

Read and follow the programmer skill in `.herd/skills/programmer/SKILL.md`. Load `workspace-rules` if available.
Workspace rules file: {{WORKSPACE_AGENTS}}

Implement every comment in {{REVIEW}} and any GitHub change requests listed below.
Design rulings to follow (they override the review where they differ): {{RULINGS}}
Work one finding at a time and commit after each, so no work is lost if your session ends.
If the design asks for something that cannot work (the platform forbids it, two sections contradict, a required tool does not exist), do not work around it with a hack such as patching upstream code the design did not ask you to patch. Add one line per problem to the build report, starting at column 0:
`DESIGN-QUESTION: <design section or finding>: <why it cannot work as written>. Proposal: <what you would do instead>`
Finish everything else, then write the report. The designer rules on each question before the verifier runs.
Do not modify anything under `{{ADV_DIR}}`.
Commit the fixes and write `.herd/build-{{ROUND}}.md`. Start it with a table: each finding, `fixed` or `DESIGN-QUESTION`, and the commit.
The last line of that file must be exactly:
COMMENTS: FULFILLED

## Comments

{{COMMENTS}}
