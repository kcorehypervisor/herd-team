<!-- herd-team-template-version: 1 -->
# Project agents

This repository is driven by herd-team when a feature run is active.

## Rules

- Read the design in `docs/design/` before changing behaviour.
- Do not weaken, delete, or rewrite tests under `tests/adversarial/` to get a green suite.
- Prefer a complete implementation of the named behaviour, including edge cases and error paths, over a shortcut or a TODO.
- If a requirement has two reasonable readings, stop and write the dispute. Do not invent the missing decision.
- Never cite an unread source.
- Keep `.herd/` out of git commits.
- Load `MEMORY.md` for harness quirks. Load a skill only for a repeatable recipe.

## Commands

Set `TEST_CMD` in `.herd-team.conf` for this project. Run that command before claiming the build is done.
