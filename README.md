# wt-pilot

Project-aware git worktree TUI for multi-repo projects.

Reads `.wt.json` from cwd (or any ancestor) and provides a `wt` command for managing temporary worktrees while a single "running workspace" (R) detaches to whichever worktree you want to test.

## Concepts

- **R** — the running workspace. The repos listed in `.wt.json` (siblings of `.wt.json`). One env, one IDE, one set of dependencies. R is meant to use **detached HEAD** for switching; commits should happen in W, not R.
- **W** — temporary git worktrees in `<project>/<worktree_dir>/<name>/<repo>/`. One per task. Created on demand, removed when the task is done.
- **Switch flow** — change in W → commit in W → `wt checkout <name>` to detach R to W's HEAD → run/test in R.

## Install

```sh
git clone https://github.com/KILLY000/wt-pilot ~/.oh-my-zsh/custom/plugins/wt-pilot
# Add to plugins in ~/.zshrc:
#   plugins=(... wt-pilot)
source ~/.zshrc
# Requires jq:
brew install jq
```

## Project config (`.wt.json`)

Place at the project root (a directory whose immediate children include each repo listed in `repos`).

```json
{
  "worktree_dir": ".worktrees",
  "base_branch":  "main",
  "repos":        ["service-a", "service-b"],
  "repo_aliases": {
    "service-a": "a",
    "service-b": "b"
  },
  "tasks": {
    "dev":     "./scripts/dev.sh",
    "install": "cd service-b && npm install"
  }
}
```

- `worktree_dir` — relative path under project root where W's are created (default `.worktrees`).
- `repos` — list of repo directory names (each must be its own git repo and a child of project root).
- `repo_aliases` — optional short labels used in the TUI block layout.
- `tasks` — shell commands runnable via `wt run <name>` or TUI digit hotkeys (1-9).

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
- `1`-`9` run task by index (auto-checkouts to selected W first)
- `s` show status
- `q` quit
