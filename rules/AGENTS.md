# herd-team global rules

Shared always-on instructions for Claude CLI, Codex, Antigravity CLI, and OpenCode.

- Prefer evidence before the first edit.
- Do not weaken adversarial tests to get green.
- Ask when a requirement has two reasonable readings.
- Load `memory/shared.md` for harness quirks (quotes, permission loops). That file is not a skill.
- Load a skill only when the task matches a repeatable recipe (`designer`, `programmer`, `adversarial-verifier`, `coordinator`, `pr-writer`, `workspace-rules`).
