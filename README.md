# wt-switch

Project-aware git worktree TUI for multi-repo projects.

Reads `.wt.json` from cwd (or any ancestor) and provides a `wt` command for managing temporary worktrees while a single "running workspace" (R) detaches to whichever worktree you want to test.

## Concepts

- **R** — the running workspace. The repos listed in `.wt.json` (siblings of `.wt.json`). One env, one IDE, one set of dependencies. R is meant to use **detached HEAD** for switching; commits should happen in W, not R.
- **W** — temporary git worktrees in `<project>/<worktree_dir>/<name>/<repo>/`. One per task. Created on demand, removed when the task is done.
- **Switch flow** — change in W → commit in W → `wt checkout <name>` to detach R to W's HEAD → run/test in R.

## Install

```sh
# 1. Plugin path is fixed by oh-my-zsh
ls ~/.oh-my-zsh/custom/plugins/wt-switch
# 2. Add to plugins in ~/.zshrc
plugins=(... wt-switch)
# 3. Reload
source ~/.zshrc
# 4. Requires jq
brew install jq
```

## Project config (`.wt.json`)

```json
{
  "worktree_dir": ".worktrees",
  "base_branch":  "main",
  "repos":        ["service-a", "service-b"],
  "tasks": {
    "dev":     "./scripts/dev.sh",
    "install": "cd service-b && bun install"
  }
}
```

## Usage

```sh
wt                          # interactive TUI
wt list                     # list worktrees
wt status                   # R state
wt create [NAME [REPOS [BRANCH [BASE]]]]
                            # missing args => interactive
wt checkout <NAME> [force]  # R detaches to W's HEAD
wt main [force]             # R back to origin/<base>
wt rm <NAME> [force]        # remove a worktree
wt run [TASK [ARGS...]]     # run a task from .wt.json
wt help
```

In the TUI:
- ↑/↓ to move
- ↵ to checkout selected
- `c` create
- `m` ensure R on main
- `r` remove selected
- `t` run a task
- `s` show status
- `q` quit
