# herd-team

Multi-agent feature pipeline on [herdr](https://herdr.dev). The command is **`ht`** (`herd-team` is an alias). A bash script owns the schedule. Native CLIs own Anthropic, OpenAI, and Gemini. OpenCode is only DeepSeek and local Qwen.

**Terms**

- **Workspace**: a directory of repos for one company or client, marked by `.herd-workspace.json`.
- **Project**: one git repository, inside a workspace or standalone.
- **herdr workspace**: herdr's own object. One per project, label `<workspace>/<project>` or `<project>`.

## Install on NixOS

Add this flake as an input, apply `overlays.default`, then enable the NixOS and Home Manager modules:

```nix
# flake.nix inputs
herd-team.url = "github:kcorehypervisor/herd-team";

# NixOS
imports = [ inputs.herd-team.nixosModules.default ];
services.herd-team = {
  enable = true;
  user = "user";
  home = "/home/user";
  server = {
    enable = true;
    bindAddress = "127.0.0.1";
    port = 4096;
  };
};

# Home Manager
imports = [ inputs.herd-team.homeManagerModules.default ];
programs.herd-team.enable = true;
```

That installs OpenCode **2.5.1** (pinned), `ht`, **Claude Code**, **Codex**, **Antigravity CLI** (`agy`), and **Grok CLI**. It starts `opencode-web.service`, provides `opencode-attach` / `openc`, and writes one copy of rules/skills/memory with CLI-convention symlinks.

Put `herdr` on `PATH` (nixpkgs `herdr` 0.9.0) and start a herdr server.

### Harness matching (`team.conf`)

| Work | herdr kind | Default |
| --- | --- | --- |
| Anthropic | `claude` | Claude CLI **Opus 5.5** |
| OpenAI | `codex` | Codex CLI **Sol** |
| DeepSeek / local Qwen | `opencode` | DeepSeek V4 Pro or `ml350/qwen25-coder-14b` |
| Gemini | `agy` | Antigravity CLI **Gemini 4 Neon (high)** |

Pipeline: designer = Claude CLI **Opus 5.5**. Programmer = OpenCode **DeepSeek V4 Pro**. Verifier = Antigravity CLI **Gemini 4 Neon (high)**. Coordinator = Claude CLI **Opus 5.5**. Claude and Antigravity start in auto mode. Do not run Opus or Sol through OpenCode.

Skills are recipes. Memory (`memory/shared.md`) is harness quirks. They are not substitutes.

Optional profile install without NixOS modules:

```bash
nix profile install github:kcorehypervisor/herd-team
```

### Auth

```bash
claude auth login     # Opus 5.5 via Claude CLI
codex                 # Sol via Codex CLI
agy                   # Antigravity CLI (Google)
export DEEPSEEK_API_KEY=...   # OpenCode programmer
```

Server basic auth (optional): `~/.config/opencode/server.env` with `OPENCODE_SERVER_USERNAME` / `OPENCODE_SERVER_PASSWORD`.

See [examples/opencode.jsonc](examples/opencode.jsonc). It has no secrets and no LAN endpoints. Host-only MCP or LAN providers go in `programs.herd-team.mcp` / `.providers` on the machine.

## Quick start

```bash
# workspace of company repos
ht ws new /home/user/dev/acme --name acme
cd /home/user/dev/acme
ht project new api
cd api

# or adopt an existing company repo (commits on chore/herd-team-adopt only)
ht project adopt . --pr

# one feature
ht feature "add health endpoint"

# or a goal that becomes a dependency tree
ht coordinate "ship billing v1"
# read .herd/plan.md, then:
touch .herd/plan.approved

ht status
ht clean <slug>
```

The examples use `/home/user/dev`. Set `WORKSPACE_ROOT` in `team.conf` for another directory.

## Lifecycle

1. Coordinator writes `.herd/plan.json` and waits for `.herd/plan.approved`.
2. Ready nodes (dependencies merged onto `BASE_BRANCH`) start together.
3. Each feature gets a `/mnt/data/tmp/herd-team/<timestamp>/<slug>` clone from current main. Pass `--branch health` when the description is a long sentence.
4. Three herdr panes: designer → programmer → adversarial verifier.
5. Progress is files under `.herd/`, never parsed from `agent read`.
6. On `VERDICT: PASS` ht waits for the PR's CI checks (status `ci:waiting`). Failing checks go back to the programmer as the next round, with the failing log lines and a PR note; the verifier then reviews again. The same happens when checks fail later on a PR flagged for review, once per head commit. A repo with no checks after `CI_START_GRACE` seconds counts as passing; `CI_GATE=0` turns the gate off.
7. With green checks and `CERTAINTY: 100`, the script merges the PR (approval is best effort: GitHub refuses approval of your own PR). If GitHub refuses the merge, the PR is flagged for review.
8. `VERDICT: PASS` with `CERTAINTY: HUMAN` flags the PR for review: status `blocked:human-review`, and a PR comment says why. ht keeps polling until the PR is merged, or a new change request comes in, which goes to the programmer as the next round.
9. `VERDICT: FAIL` (whatever its CERTAINTY line) goes straight back to the programmer as `.herd/tasks/<timestamp>-fix-<round+1>.md`, then another review. `MAX_ROUNDS=0` (the default) means no cap; at a cap the PR is flagged for review instead. Each review is also posted as a PR comment.

A run ends only when its PR is merged (or it passed with no PR), or when you run `ht stop <slug>`. Nothing else stops the loop: see [Unattended recovery](#unattended-recovery).
10. Dependent features wait until the dependency is on `main`, rebase, and continue.

## Agent architecture

Coordinator. It never enters a feature clone and never writes product code.

```mermaid
sequenceDiagram
  participant User
  participant Script as herdTeam
  participant Coord as Coordinator
  participant Plan as planJson
  User->>Script: coordinate goal
  Script->>Coord: one line, read .herd/tasks/TIMESTAMP-coordinate.md
  Coord->>Plan: nodes, descriptions, depends_on
  Coord->>User: plan.md
  User->>Plan: plan.approved
  Script->>Script: start every node whose deps are merged
```

One feature. Three agents. Designer is Opus 5.5 and writes no code. Programmer is DeepSeek V4 Pro. Verifier is Gemini 4 Neon and adversarial. `ht` stays up until each handoff file exists. It does not treat the agent going idle, or a five-minute herdr wait, as the end of the task.

```mermaid
sequenceDiagram
  participant Script as herdTeam
  participant Git
  participant Herdr
  participant Designer
  participant Programmer
  participant Verifier
  Script->>Git: clone into /mnt/data/tmp, branch feat/slug from main
  Script->>Herdr: workspace create and two pane splits
  Script->>Herdr: agent start designer, programmer, verifier
  Script->>Designer: read .herd/tasks/TIMESTAMP-design.md
  Designer->>Git: commit docs/design/slug.md only
  Script->>Programmer: read .herd/tasks/TIMESTAMP-build-N.md
  Programmer->>Git: commit the implementation
  Programmer->>Script: .herd/build-N.md
  Script->>Git: adversarial test tree must be unchanged
  Script->>Verifier: read .herd/tasks/TIMESTAMP-verify-N.md
  Verifier->>Git: commit failing tests under tests/adversarial only
  Verifier->>Script: reviews/round-N.md first line VERDICT
```

Review and merge.

```mermaid
sequenceDiagram
  participant Human
  participant Script as herdTeam
  participant Programmer
  participant Verifier
  participant GitHub
  Verifier->>Script: VERDICT and CERTAINTY
  alt certainty 100
    Script->>GitHub: gh pr review approve
    Script->>GitHub: gh pr merge
  else not certain
    Verifier->>Human: last pane line is the PR URL
    Human->>GitHub: review in the browser
  end
  GitHub->>Script: CHANGES_REQUESTED or VERDICT FAIL
  Script->>Programmer: fix task with the comments
  Programmer->>Script: COMMENTS FULFILLED
  Script->>Verifier: next review
```

Dependencies.

```mermaid
sequenceDiagram
  participant User
  participant Script as herdTeam
  participant FeatureA
  participant FeatureB
  participant Main as originMain
  Script->>FeatureA: clone main, designer, programmer, verifier
  FeatureA->>Main: pull request
  Script->>FeatureB: blocked needs-merge FeatureA
  User->>Main: merge FeatureA from the verifier pane link
  Script->>Main: fetch
  Script->>FeatureB: rebase onto main
  Script->>FeatureB: designer, programmer, verifier
```

## File handoffs

Task files ht writes for the agents are `.herd/tasks/<timestamp>-<name>.md`, with a UTC timestamp such as `20261214T160130Z-fix-3.md`, so `ls .herd/tasks` lists them in the order the work happened. Below, `tasks/fix-N.md` means the newest such file for that name. Runs started before this convention keep their unprefixed task files, and resume still reads them. The files the agents write (`.herd/build-N.md`, `reviews/round-N.md`, `rulings/*.md`) keep plain names.

| Stage | Expected file |
| --- | --- |
| Design done | `docs/design/<slug>.md` |
| Build done | `.herd/build-<round>.md` |
| Review done | `.herd/reviews/round-<n>.md` (line 1 `VERDICT:`, line 2 `CERTAINTY:`) |
| Fix done | `.herd/build-<round>.md` ends with `COMMENTS: FULFILLED`. If the line is missing, `ht` prompts the programmer once to add it and keeps waiting |
| Plan ready | `.herd/plan.json` |
| Plan approved | `.herd/plan.approved` |
| Design approved (optional) | `.herd/runs/<slug>/design.approved` |

## Status values

`running`, `fixing:round-<n>`, `ci:waiting`, `ruling:<build|review>-<n>`, `blocked:<agent>`, `blocked:<agent>:idle` (nudged `IDLE_NUDGE_MAX` times and still idle), `blocked:design-approval`, `blocked:needs-merge:<dep>`, `blocked:human-review`, `passed`, `pr-open`, `merged`, `stopped` (by `ht stop`), `failed:<reason>` (only a start that cannot begin, such as a rebase conflict in an old clone, or an explicit `BLOCK_WAIT` timeout)

## Config

Layers: built-in defaults → `~/.config/herd-team/team.conf` → repo `.herd-team.conf`.

Important keys: `BASE_BRANCH`, `MAX_ROUNDS` (0 = loop until PASS), `MAX_PARALLEL` (0 = whole wave), `BLOCK_WAIT`, `OPEN_PR`, `DESIGN_APPROVAL`, `TEST_CMD`, `IDLE_NUDGE` / `IDLE_NUDGE_MAX`, `STUCK_ROUNDS`, `FRESH_SESSION_PER_ROUND`, `ADV_TEST_DIR`, `WORKSPACE_ROOT`, role `*_KIND` / `*_MODEL` / `*_TIMEOUT`.

Programmer and verifier must differ in kind, model, or args.

## Workspace rules

OpenCode does not load a parent `AGENTS.md` above a repo outside `$HOME`. herd-team writes an absolute `instructions` entry in the gitignored `.herd/opencode/<role>.json` pointing at the workspace file, for example `/home/user/dev/acme/AGENTS.md`. Company repos never get a `../WORKSPACE.md` path. A `workspace-rules` skill is also installed for interactive sessions.

## Commands

```
ht ws new|adopt|sync|open|list|status
ht project new|import|adopt|upgrade
ht feature "<desc>" [--branch name]
ht resume <slug> [--detach]
ht resume --all
ht watchdog install|uninstall|status
ht stop <slug>
ht coordinate "<goal>"
ht status
ht clean <slug>
ht setup-global
```

All mutating commands support `--dry-run`. Overwrites require `--force`.

### Resume

`ht` is the schedule. If it dies (terminal closed, host reboot, an error), the agents stay in their panes but nobody hands work on. `ht resume <slug>` rebuilds the schedule from the files in the feature clone and continues the loop:

| Files present | Resumes at |
| --- | --- |
| no design | prompt the designer |
| `tasks/build-N.md` or `tasks/fix-N.md`, no `build-N.md` | wait for the programmer (prompt again if it is idle) |
| `build-N.md`, no `tasks/verify-N.md` | prompt the verifier |
| `tasks/verify-N.md`, no review | wait for the verifier (prompt again if it is idle) |
| `reviews/round-N.md` | act on the verdict: FAIL → fix round N+1, PASS → merge or human review |

`--detach` runs the driver in its own session and logs to `.herd/runs/<slug>/log/driver.log`, so closing the terminal does not stop the loop.

If all three agents are gone (herdr restarted, host rebooted), resume starts them again in a new herdr workspace; the work is in the clone's handoff files. A single missing agent is started again in its own pane, or in a new herdr workspace when the pane is gone.

### The designer stays in the loop

The programmer and the verifier cannot change the design. A design that is wrong or impossible (say, a kernel option the architecture forces on) would otherwise loop forever or be hacked around. Two things send a point back to the designer:

- **Design questions.** The programmer writes `DESIGN-QUESTION: <section>: <why>. Proposal: <instead>` lines in `.herd/build-<n>.md` instead of working around the design. Before the verifier runs, ht prompts the designer with `.herd/tasks/<timestamp>-rule-build-<n>.md`.
- **Stuck tests.** An adversarial test cited (`::test_name`) in `STUCK_ROUNDS` consecutive reviews (default 2), with no cited test fixed in between, goes to the designer with `.herd/tasks/<timestamp>-rule-review-<n>.md`. A round that fixes any cited test is progress, even if an end-to-end test keeps failing for a new reason. If a test the ruling covered (named in its task or in the ruling) is still stuck `STUCK_ROUNDS` rounds later, the run stops as `failed:stuck` and lists the tests in `.herd/runs/<slug>/stuck-tests`.

The designer rules `CHANGE` (edits and commits the design) or `KEEP` (says what the programmer must do) in `.herd/rulings/<build|review>-<n>.md`, ending with `RULINGS: DONE`. ht posts the ruling on the PR. The verifier's next task names the ruling and the previous review; the verifier updates its own tests to the changed design. The next fix task names the ruling too.

### Long loops

Fix tasks ask the programmer to commit after each finding and to start the build report with a table of findings. With `FRESH_SESSION_PER_ROUND=1` (default) ht sends `/new` (opencode, codex) or `/clear` (claude) to the programmer and verifier before each new round, so a long loop does not overflow their context; everything a round needs is in its files.

### Unattended recovery

Nothing in the loop waits for a person except `blocked:human-review`:

- **A supervisor keeps the driver running.** A background run is a supervisor (`ht drive <slug>`, recorded in `supervisor-pid`) that starts `ht resume <slug>` again whenever it exits early (an error, herdr down, a killed pane), waiting `SUPERVISE_BACKOFF` seconds, doubling up to `SUPERVISE_BACKOFF_MAX`. A foreground `ht feature` or `ht resume` that exits early (an error, Ctrl-C, a closed terminal) hands its run to a supervisor. `ht stop <slug>` is the only way to end an unfinished run; `ht resume <slug> --detach` starts it again.
- **Nothing in the loop is fatal.** A merge GitHub refuses flags the PR for review. Programmer edits to `tests/adversarial` are reverted with a commit and a PR note. Tests stuck after a designer ruling go back to the designer with a PR note.
- **One driver per run.** The driver writes `.herd/runs/<slug>/driver-pid`; a second `ht feature` or `ht resume` for the same run refuses while that process lives. `ht status` shows the supervisor or driver PID, or `DEAD` for an unfinished run nobody drives.
- **Idle agents are nudged.** While ht waits for a handoff file it checks the agent every `IDLE_POLL` seconds. An agent idle for `IDLE_NUDGE` seconds (default 300) without writing the file gets its task again, at most `IDLE_NUDGE_MAX` times (default 3); after that the status is `blocked:<agent>:idle` and ht keeps waiting.
- **Settings stay with the run.** A `TEST_CMD` given in the environment is saved in `.herd/runs/<slug>/test-cmd` and reused by every resume.
- **Dead drivers are restarted.** Every run is listed in `~/.local/state/herd-team/runs`. `ht resume --all` restarts each unfinished run (`merged`, `passed`, `stopped` and `failed:*` are finished) with no live supervisor or driver; it covers a `kill -9` or a reboot. `ht watchdog install` adds a systemd user timer that runs it at boot and every 5 minutes (`WATCHDOG_INTERVAL`).

## Tests

```bash
nix develop -c bash tests/run.sh
# or
bash tests/run.sh
```

## Known limitations

- herdr 0.9.0 must be on `PATH` with a running server.
- `agent start --timeout` bounds are server-side.
- A dependent feature starts only after its dependency is on `main`.
- The script does not resolve rebase conflicts.
- `clean` does not delete branches or PRs.
- The coordinator can still write code if it ignores its task file; the script only checks the task and that feature commits come from the feature clone.
- Claude login stays in `~/.claude`; Codex/Gemini keep their own CLI auth; DeepSeek keys stay in the environment. None are committed. OpenCode is not used for Opus or Sol.
- The PR URL in the verifier pane is plain text. herdr 0.9.0 help has no hyperlink command.
- Parallel PRs in one wave can conflict if nodes share files. The coordinator prompt requires disjoint areas; the script does not check paths.

## License

Apache-2.0. See [LICENSE](LICENSE).
