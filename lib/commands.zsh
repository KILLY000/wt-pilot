# Command implementations. UI is in ui.zsh.

_wt_cmd_list() {
    _wt_load_config || return 1
    local -a names
    local n
    while IFS= read -r n; do
        names+=("$n")
    done < <(_wt_list_names)

    if [[ ${#names[@]} -eq 0 ]]; then
        echo "(no worktrees in $_WT_WT_DIR)"
        return 0
    fi

    for n in "${names[@]}"; do
        printf '%s\n' "$n"
        local repo br sha dirty flag
        while IFS=: read -r repo br sha dirty; do
            flag=""
            [[ "$dirty" -gt 0 ]] && flag=" *"
            printf '  %-32s %s @ %s%s\n' "$repo" "$br" "$sha" "$flag"
        done < <(_wt_info "$n")
    done
}

_wt_cmd_status() {
    _wt_load_config || return 1
    echo "Project:      $_WT_PROJECT_DIR"
    echo "Worktree dir: $_WT_WT_DIR"
    echo "Base branch:  $_WT_BASE_BRANCH"
    echo
    echo "R (main workspace):"
    local repo br sha dirty flag
    while IFS=: read -r repo br sha dirty; do
        flag=""
        [[ "$dirty" -gt 0 ]] && flag=" * ($dirty changes)"
        printf '  %-32s %s @ %s%s\n' "$repo" "$br" "$sha" "$flag"
    done < <(_wt_r_info)
}

_wt_cmd_create() {
    _wt_load_config || return 1

    local name="$1"
    local repos_str="$2"
    local branch="$3"
    local base="$4"

    if [[ -z "$name" ]]; then
        read "name?Worktree name: "
        [[ -z "$name" ]] && { echo "wt: name required" >&2; return 1; }
    fi

    if _wt_name_exists "$name"; then
        echo "wt: '$name' already exists at $_WT_WT_DIR/$name" >&2
        return 1
    fi

    if [[ -z "$repos_str" ]]; then
        echo "Available repos:"
        local i=1
        local r
        for r in "${_WT_REPOS[@]}"; do
            printf '  %d) %s\n' "$i" "$r"
            ((i++))
        done
        read "repos_str?Repos (indices or names, comma-sep, e.g. 1,2 or backend,frontend): "
        [[ -z "$repos_str" ]] && { echo "wt: at least one repo required" >&2; return 1; }
    fi

    local -a repo_arr parts
    local raw resolved idx
    parts=("${(@s:,:)repos_str}")
    for raw in "${parts[@]}"; do
        raw="${raw// /}"
        [[ -z "$raw" ]] && continue
        if [[ "$raw" =~ '^[0-9]+$' ]]; then
            idx=$raw
            if (( idx >= 1 && idx <= ${#_WT_REPOS[@]} )); then
                repo_arr+=("${_WT_REPOS[$idx]}")
                continue
            fi
        fi
        resolved="$(_wt_resolve_repo "$raw")"
        if [[ -n "$resolved" ]]; then
            repo_arr+=("$resolved")
        else
            echo "wt: unknown repo '$raw'" >&2
            return 1
        fi
    done

    if [[ ${#repo_arr[@]} -eq 0 ]]; then
        echo "wt: no valid repos selected" >&2
        return 1
    fi

    if [[ -z "$branch" ]]; then
        read "branch?Branch (default: $name): "
        branch="${branch:-$name}"
    fi
    if [[ -z "$base" ]]; then
        read "base?Base branch (default: $_WT_BASE_BRANCH): "
        base="${base:-$_WT_BASE_BRANCH}"
    fi

    local target="$_WT_WT_DIR/$name"
    mkdir -p "$target"

    local repo src dst
    for repo in "${repo_arr[@]}"; do
        src="$_WT_PROJECT_DIR/$repo"
        dst="$target/$repo"
        if [[ ! -e "$src/.git" ]]; then
            echo "wt: $src is not a git repo" >&2
            return 1
        fi
        if git -C "$src" show-ref --verify --quiet "refs/heads/$branch"; then
            echo "==> [$repo] reuse existing branch '$branch'"
            git -C "$src" worktree add "$dst" "$branch"
        else
            echo "==> [$repo] new branch '$branch' from '$base'"
            git -C "$src" worktree add -b "$branch" "$dst" "$base"
        fi
    done

    echo
    echo "✓ created $target"
}

_wt_cmd_checkout() {
    _wt_load_config || return 1
    local name="$1"
    local force="$2"

    if [[ -z "$name" ]]; then
        echo "wt: name required (run 'wt list' to see options)" >&2
        return 1
    fi
    if ! _wt_name_exists "$name"; then
        echo "wt: '$name' not found at $_WT_WT_DIR/$name" >&2
        return 1
    fi

    if ! _wt_r_check_clean && [[ "$force" != "force" && "$force" != "--force" ]]; then
        echo "wt: R has uncommitted changes in: ${_WT_DIRTY[*]}" >&2
        echo "    commit/stash first, or run 'wt checkout $name force'" >&2
        return 1
    fi

    local target="$_WT_WT_DIR/$name"
    local repo p sha short
    for repo in "${_WT_REPOS[@]}"; do
        p="$_WT_PROJECT_DIR/$repo"
        if [[ -d "$target/$repo" ]]; then
            sha="$(git -C "$target/$repo" rev-parse HEAD)"
            short="$(git -C "$target/$repo" rev-parse --short HEAD)"
            git -C "$p" checkout --detach "$sha" --quiet
            echo "==> [$repo] -> $name HEAD ($short)"
        else
            git -C "$p" fetch origin "$_WT_BASE_BRANCH" --quiet 2>/dev/null
            git -C "$p" checkout --detach "origin/$_WT_BASE_BRANCH" --quiet
            short="$(git -C "$p" rev-parse --short HEAD)"
            echo "==> [$repo] -> origin/$_WT_BASE_BRANCH ($short, not in '$name')"
        fi
    done
    echo
    echo "✓ R now mirrors '$name'"
}

_wt_cmd_main() {
    _wt_load_config || return 1
    local force="$1"

    if ! _wt_r_check_clean && [[ "$force" != "force" && "$force" != "--force" ]]; then
        echo "wt: R has uncommitted changes in: ${_WT_DIRTY[*]}" >&2
        echo "    run 'wt main force' to override" >&2
        return 1
    fi

    local repo p short
    for repo in "${_WT_REPOS[@]}"; do
        p="$_WT_PROJECT_DIR/$repo"
        git -C "$p" fetch origin "$_WT_BASE_BRANCH" --quiet 2>/dev/null
        git -C "$p" checkout --detach "origin/$_WT_BASE_BRANCH" --quiet
        short="$(git -C "$p" rev-parse --short HEAD)"
        echo "==> [$repo] -> origin/$_WT_BASE_BRANCH ($short)"
    done
}

_wt_cmd_rm() {
    _wt_load_config || return 1
    local name="$1"
    local force="$2"
    local target sub repo main_repo

    if [[ -z "$name" ]]; then
        echo "wt: name required" >&2
        return 1
    fi
    target="$_WT_WT_DIR/$name"
    if [[ ! -d "$target" ]]; then
        echo "wt: '$name' not found" >&2
        return 1
    fi

    setopt local_options nullglob

    if [[ "$force" != "force" && "$force" != "--force" ]]; then
        for sub in "$target"/*/; do
            [[ -e "$sub/.git" ]] || continue
            if [[ -n "$(git -C "$sub" status -s 2>/dev/null)" ]]; then
                echo "wt: $sub has uncommitted changes" >&2
                echo "    commit first or run 'wt rm $name force'" >&2
                return 1
            fi
        done
    fi

    for sub in "$target"/*/; do
        [[ -e "$sub/.git" ]] || continue
        repo="$(basename "$sub")"
        main_repo="$_WT_PROJECT_DIR/$repo"
        if [[ -d "$main_repo" ]]; then
            git -C "$main_repo" worktree remove --force "$sub" 2>&1 | grep -v '^$' || true
            echo "==> [$repo] worktree removed"
        fi
    done
    rm -rf "$target"
    echo "✓ removed '$name'"
}

_wt_cmd_run() {
    _wt_load_config || return 1
    local task="$1"
    shift 2>/dev/null || true

    if [[ -z "$task" ]]; then
        echo "Available tasks:"
        local t cmd
        while IFS= read -r t; do
            cmd="$(_wt_get_task "$t")"
            printf '  %-12s %s\n' "$t" "$cmd"
        done < <(_wt_list_tasks)
        return 0
    fi

    local cmd
    cmd="$(_wt_get_task "$task")"
    if [[ -z "$cmd" ]]; then
        echo "wt: task '$task' not defined in $_WT_CONFIG_FILE" >&2
        return 1
    fi

    echo "==> running task '$task' (cwd: $_WT_PROJECT_DIR)"
    ( cd "$_WT_PROJECT_DIR" && eval "$cmd" "$@" )
}

_wt_cmd_help() {
    cat <<'EOF'
wt - project worktree TUI

USAGE
    wt                            Open interactive TUI
    wt list                       List worktrees in .worktree_dir
    wt status                     Show R workspace state
    wt create [NAME [REPOS [BRANCH [BASE]]]]
                                  Create a worktree (interactive if args missing).
                                  REPOS: comma-sep names or indices (e.g. backend,frontend)
    wt checkout <NAME> [force]    R detaches to W's HEAD; force=skip dirty check
    wt main [force]               R returns to origin/<base_branch>
    wt rm <NAME> [force]          Remove worktree (W must be clean unless force)
    wt run [TASK [ARGS...]]       Run a task from .wt.json (no TASK = list tasks)
    wt help                       This text

CONFIG (.wt.json, looked up from cwd upward)
    {
      "worktree_dir": ".worktrees",
      "base_branch":  "main",
      "repos":        ["repo-a", "repo-b"],
      "tasks":        { "dev": "make run", ... }
    }
EOF
}

# Main dispatcher
wt() {
    local cmd="$1"
    shift 2>/dev/null || true
    case "$cmd" in
        ""|select)         _wt_cmd_select "$@" ;;
        list|ls)           _wt_cmd_list "$@" ;;
        status|st)         _wt_cmd_status "$@" ;;
        create|new)        _wt_cmd_create "$@" ;;
        checkout|co)       _wt_cmd_checkout "$@" ;;
        main)              _wt_cmd_main "$@" ;;
        rm|remove|delete)  _wt_cmd_rm "$@" ;;
        run|task)          _wt_cmd_run "$@" ;;
        help|--help|-h)    _wt_cmd_help ;;
        *)
            echo "wt: unknown command '$cmd' (run 'wt help')" >&2
            return 1
            ;;
    esac
}
