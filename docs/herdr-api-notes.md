# herdr API notes

Captured against **herdr 0.9.0** from nixpkgs (protocol 22).  
`herdr` was not on `PATH` at capture time; the binary used was
`/nix/store/...-herdr-0.9.0/bin/herdr`. No server was running, so success
JSON shapes come from `herdr api schema --json` and the jq paths in
`herdr --skill`.

## Discovery quirks

- `herdr <subcommand> --help` reprints top-level help. Use `herdr <cmd> -h`
  or omit required args to see usage.
- Bare `herdr` launches or attaches the TUI. Do not use it for discovery.
- Server errors: JSON on stderr, exit 1.
- Usage errors: plain text on stderr, exit 2.

## Commands used by herd-team

### `workspace create`

```
herdr workspace create [--cwd PATH] [--label TEXT] [--env KEY=VALUE]
                       [--focus] [--no-focus]
```

Success `result.type`: `workspace_created`  
Pane id: `.result.root_pane.pane_id`  
Also: `.result.workspace.workspace_id`, `.result.tab.tab_id`

### `pane split`

```
herdr pane split [<pane_id>|--pane ID|--current]
  --direction right|down [--ratio FLOAT] [--cwd PATH]
  [--env KEY=VALUE] [--right-click herdr|pane] [--focus|--no-focus]
```

`--direction` is required.  
New pane id: `.result.pane.pane_id` (skill path; schema also has `pane_info`).

### `worktree create` / `worktree remove`

Present in herdr 0.9.0. **herd-team does not use them.** Features use
`git clone --no-hardlinks` into `/mnt/data/tmp/herd-team` instead.

```
herdr worktree create [--workspace ID | --cwd PATH] [--branch NAME]
                      [--base REF] [--path PATH] [--label TEXT]
                      [--focus] [--no-focus] [--trust-repository]

herdr worktree remove --workspace ID [--force] [--trust-repository]
```

### `agent start`

```
herdr agent start <name> --kind KIND --pane ID [--timeout MS] [-- <agent-args...>]
```

Kinds on 0.9.0 include: `pi`, `claude`, `codex`, `gemini`, `cursor`,
`devin`, `agy`, `cline`, `omp`, `mastracode`, `opencode`, `copilot`,
`kimi`, `kiro`, `droid`, `amp`, `grok`, `hermes`, `kilo`, `qodercli`,
`qwen`, `maki`, `muse`.

Defaults: designer `--kind claude -- --model claude-opus-5-5 --permission-mode auto`;
verifier `--kind agy -- --model gemini-4-neon-high --mode auto`;
programmer `--kind opencode` (DeepSeek or local Qwen). Coordinator is
Claude CLI Opus 5.5 with `--permission-mode auto`. Codex is `--kind codex` (`sol`). Google is `--kind
agy` (Antigravity CLI, command `agy`). Allowed kinds: `claude`, `codex`, `opencode`, `agy`, `grok`.

Names: `[a-z][a-z0-9_-]{0,31}`, unique among live agents.

`--timeout`: milliseconds. Help default 30000, max 300000. Schema text
says start timeouts must be greater than 3000.

Success `result.type`: `agent_started`  
`.result.agent.pane_id`, `.result.agent.agent_status`, `.result.agent.name`,
`.result.argv`

### `agent prompt`

```
herdr agent prompt <target> <text> [--wait] [--until STATUS]... [--timeout MS]
```

`--until` requires `--wait`.  
Statuses: `idle`, `working`, `blocked`, `done`, `unknown`.  
Default settled set without `--until`: `idle`, `done`, `blocked`.

If already blocked: `agent_blocked` without sending input.  
After a non-working start, `--wait` needs observed `working` or `blocked`
within 5000 ms or returns `agent_prompt_stalled`. A caller timeout that
expires first returns `timeout`.

herd-team passes `--until working` (also `blocked`, `idle`, `done`) with a
15s timeout. Waiting for idle until the role timeout aborts `ht` while the
programmer is still working, and the verifier is never prompted. The handoff
file is the completion signal.

Success `result.type`: `agent_prompted` → `.result.agent`

### `agent wait`

```
herdr agent wait <target> [--until STATUS]... [--timeout MS]
```

Without `--timeout`, waits indefinitely.  
Docs say success returns `.result.agent`. Schema has no distinct
`agent_wait` type; matching object is `agent_info`.

### `agent read`

```
herdr agent read <target> [--source visible|recent|recent-unwrapped|detection]
                          [--lines N] [--format text|ansi] [--ansi]
```

**Prints terminal text on stdout, not JSON.**  
Socket body is `pane_read` at `.result.read.text`.  
herd-team does not parse `agent read` for progress.

### `agent list`

```
herdr agent list
```

Success `result.type`: `agent_list` → `.result.agents[]` of `AgentInfo`.

### `workspace close` / `pane close`

```
herdr workspace close <workspace_id> [--group]
herdr pane close <pane_id>
```

## Lifecycle meanings

| State | Meaning |
| --- | --- |
| `idle` | Ready for input |
| `done` | Idle, not yet marked seen by focus |
| `working` | Agent is busy |
| `blocked` | Approval or question UI |
| `unknown` | Present but unclassified |

## Envelope

Success: `{ "id", "result" }`  
Error: `{ "id", "error": { "code", "message" } }`
