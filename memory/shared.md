# Shared harness memory

This is **memory**, not a skill. Skills are curated recipes. This file is for
harness quirks that do not fit a recipe.

- zsh can swallow quotes on some tool calls. Prefer writing commands to a file
  and running that file, or use single quotes around payloads that contain
  double quotes.
- Do not keep asking for permission when the session is already on `permission:
  allow` or an equivalent YOLO/skip-approvals mode.
- OpenCode remembers the last session model. Do not use OpenCode for Opus or
  Sol. OpenCode is DeepSeek and local Qwen only.
- Claude CLI stays on Opus 4.5. Codex stays on Sol. Antigravity stays on
  Gemini 4 Hydrogen. Do not toggle those mid-session to chase another vendor's
  model. Designer is Claude CLI. Verifier is Antigravity. Programmer is
  OpenCode/DeepSeek.
