# herd-team

Multi-agent feature pipeline on [herdr](https://herdr.dev). A deterministic bash script owns the schedule. OpenCode agents own design, implementation, and adversarial review.

**Terms**

- **Workspace**: a directory of repos for one company or client, marked by `.herd-workspace.json`.
- **Project**: one git repository, inside a workspace or standalone.
- **herdr workspace**: herdr's own object. One per project, label `<workspace>/<project>` or `<project>`.

## Install on NixOS

```bash
git clone git@github.com:kcorehypervisor/herd-team.git /mnt/data/dev/herd-team
cd /mnt/data/dev/herd-team
nix profile install .
```

Put `herdr` on `PATH` (nixpkgs `herdr` 0.9.0) and start a server with `herdr`. The herdr server must also see `opencode` and `claude` on its `PATH`.

Home Manager module (symlinks individual files under `~/.config/opencode/`, never the whole directory):

```nix
programs.herd-team.enable = true;
programs.herd-team.models = {
  designer = "claude-agent/opus";
  programmer = "deepseek/deepseek-v4-pro";
  verifier = "claude-agent/opus";
  coordinator = "claude-agent/opus";
};
```

Non-NixOS:

```bash
nix run . -- setup-global
```

### Claude subscription

Designer, verifier, and coordinator use `claude-agent/opus`. That provider runs the `claude` binary and bills your Claude subscription. No API key belongs in git.

```bash
claude auth login
opencode auth login claude-agent
opencode models   # must list claude-agent/opus
```

DeepSeek for the programmer:

```bash
export DEEPSEEK_API_KEY=...
```

See [examples/opencode.jsonc](examples/opencode.jsonc). It has no secrets.

## Quick start

```bash
# workspace of company repos
herd-team ws new /mnt/data/dev/acme --name acme
cd /mnt/data/dev/acme
herd-team project new api
cd api

# or adopt an existing company repo (commits on chore/herd-team-adopt only)
herd-team project adopt . --pr

# one feature
herd-team feature "add health endpoint"

# or a goal that becomes a dependency tree
herd-team coordinate "ship billing v1"
# read .herd/plan.md, then:
touch .herd/plan.approved

herd-team status
herd-team clean <slug>
```

Default workspace root on this machine: `/mnt/data/dev`.

## Lifecycle

1. Coordinator writes `.herd/plan.json` and waits for `.herd/plan.approved`.
2. Ready nodes (dependencies merged onto `BASE_BRANCH`) start together.
3. Each feature gets a `/tmp/herd-team/<run>/<slug>` clone from current main.
4. Three herdr panes: designer → programmer → adversarial verifier.
5. Progress is files under `.herd/`, never parsed from `agent read`.
6. On `VERDICT: PASS` + `CERTAINTY: 100`, the script approves and merges the PR.
7. Otherwise status is `blocked:human-review` and the verifier pane shows the PR URL.
8. Change requests (verifier or human) go back to the programmer; then another review.
9. Dependent features wait until the dependency is on `main`, rebase, and continue.

## Agent architecture

Coordinator. It never enters a feature clone and never writes product code.

```mermaid
sequenceDiagram
  participant User
  participant Script as herdTeam
  participant Coord as Coordinator
  participant Plan as planJson
  User->>Script: coordinate goal
  Script->>Coord: one line, read .herd/tasks/coordinate.md
  Coord->>Plan: nodes, descriptions, depends_on
  Coord->>User: plan.md
  User->>Plan: plan.approved
  Script->>Script: start every node whose deps are merged
```

One feature. Three agents. Designer is Opus and writes no code. Programmer is DeepSeek V4 Pro. Verifier is Opus and adversarial.

```mermaid
sequenceDiagram
  participant Script as herdTeam
  participant Git
  participant Herdr
  participant Designer
  participant Programmer
  participant Verifier
  Script->>Git: clone local into /tmp, branch feat/slug from main
  Script->>Herdr: workspace create and two pane splits
  Script->>Herdr: agent start designer, programmer, verifier
  Script->>Designer: read .herd/tasks/design.md
  Designer->>Git: commit docs/design/slug.md only
  Script->>Programmer: read .herd/tasks/build-N.md
  Programmer->>Git: commit the implementation
  Programmer->>Script: .herd/build-N.md
  Script->>Git: adversarial test tree must be unchanged
  Script->>Verifier: read .herd/tasks/verify-N.md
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

| Stage | Expected file |
| --- | --- |
| Design done | `docs/design/<slug>.md` |
| Build done | `.herd/build-<round>.md` |
| Review done | `.herd/reviews/round-<n>.md` (line 1 `VERDICT:`, line 2 `CERTAINTY:`) |
| Fix done | `.herd/build-<round>.md` ends with `COMMENTS: FULFILLED` |
| Plan ready | `.herd/plan.json` |
| Plan approved | `.herd/plan.approved` |
| Design approved (optional) | `.herd/runs/<slug>/design.approved` |

## Status values

`running`, `blocked:<agent>`, `blocked:design-approval`, `blocked:needs-merge:<dep>`, `blocked:human-review`, `passed`, `pr-open`, `merged`, `failed:<reason>`

## Config

Layers: built-in defaults → `~/.config/herd-team/team.conf` → repo `.herd-team.conf`.

Important keys: `BASE_BRANCH`, `MAX_ROUNDS`, `MAX_PARALLEL` (0 = whole wave), `BLOCK_WAIT`, `OPEN_PR`, `DESIGN_APPROVAL`, `TEST_CMD`, `ADV_TEST_DIR`, `WORKSPACE_ROOT`, role `*_KIND` / `*_MODEL` / `*_TIMEOUT`.

Programmer and verifier must differ in kind, model, or args.

## Workspace rules on `/mnt/data/dev`

OpenCode does not load a parent `AGENTS.md` above a repo outside `$HOME`. herd-team writes an absolute `instructions` entry in the gitignored `.herd/opencode/<role>.json` pointing at `/mnt/data/dev/<workspace>/AGENTS.md`. Company repos never get a `../WORKSPACE.md` path. A `workspace-rules` skill is also installed for interactive sessions.

## Commands

```
herd-team ws new|adopt|sync|open|list|status
herd-team project new|import|adopt|upgrade
herd-team feature "<desc>" [--branch name]
herd-team coordinate "<goal>"
herd-team status
herd-team clean <slug>
herd-team setup-global
```

All mutating commands support `--dry-run`. Overwrites require `--force`.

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
- Claude login stays in `~/.claude`; DeepSeek keys stay in the environment. Neither is committed.
- The PR URL in the verifier pane is plain text. herdr 0.9.0 help has no hyperlink command.
- Parallel PRs in one wave can conflict if nodes share files. The coordinator prompt requires disjoint areas; the script does not check paths.

## License

Apache-2.0. See [LICENSE](LICENSE).
