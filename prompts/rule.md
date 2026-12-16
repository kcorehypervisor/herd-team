# Designer ruling task

Feature: {{FEATURE}}
Slug: {{SLUG}}
Design: {{DESIGN}}
Round: {{ROUND}}
Why you are asked: {{REASON}}
Build report: {{BUILD}}
Latest review: {{REVIEW}}

Read and follow the designer skill in `.herd/skills/designer/SKILL.md`. Load `workspace-rules` if available.
Workspace rules file: {{WORKSPACE_AGENTS}}

The build loop cannot settle the points below by itself. You own the design: rule on each one.

{{QUESTIONS}}

For each point decide:
- `CHANGE`: the design is wrong, contradicts itself, or asks for what cannot work. Edit {{DESIGN}} so it is right, and commit only that file (`docs(design): ...`).
- `KEEP`: the design is right as written. Say exactly what the programmer must do to meet it.

Do not edit implementation files or anything under `{{ADV_DIR}}`.

Write `{{RULINGS_FILE}}`: one section per point with the point, `CHANGE` or `KEEP`, and what changed in the design or what the programmer must do.
The last line must be exactly:
RULINGS: DONE
