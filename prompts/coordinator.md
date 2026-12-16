# Coordinator task

Goal: {{GOAL}}

Read and follow the coordinator skill in `.herd/skills/coordinator/SKILL.md`. Load `workspace-rules` if available.
Workspace rules file: {{WORKSPACE_AGENTS}}

Write `.herd/plan.json` with this shape:

```json
{
  "base": "{{BASE}}",
  "nodes": [
    {"slug": "example", "description": "...", "depends_on": [], "repo": "."}
  ]
}
```

Also write `.herd/plan.md` for a human reader.
Never write product code.
Do not spawn subagents, background agents, or the Task tool.
Do not start feature work. Stop when the two plan files exist.
`ht` opens herdr panes after a person creates `.herd/plan.approved`.
Independent features must name disjoint areas.
If B needs A's unmerged code, either merge them into one node or set `depends_on`.
