# Coordinator task

Goal: {{GOAL}}

Read and follow the coordinator skill. Load `workspace-rules` if available.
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
Independent features must name disjoint areas.
If B needs A's unmerged code, either merge them into one node or set `depends_on`.
