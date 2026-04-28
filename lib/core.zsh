# Config loader and git helpers.

# Walk up from $PWD to find .wt.json
_wt_find_config() {
    local dir="$PWD"
    while [[ "$dir" != "/" && -n "$dir" ]]; do
        if [[ -f "$dir/.wt.json" ]]; then
            echo "$dir/.wt.json"
            return 0
        fi
        dir="${dir:h}"
    done
    return 1
}

# Load config; sets _WT_CONFIG_FILE / _WT_PROJECT_DIR / _WT_WT_DIR / _WT_REPOS / _WT_BASE_BRANCH
_wt_load_config() {
    local config_file
    config_file="$(_wt_find_config)" || {
        echo "wt: no .wt.json found in cwd or ancestors" >&2
        return 1
    }
    if ! command -v jq >/dev/null 2>&1; then
        echo "wt: jq is required (brew install jq)" >&2
        return 1
    fi

    _WT_CONFIG_FILE="$config_file"
    _WT_PROJECT_DIR="${config_file:h}"

    local wt_subdir
    wt_subdir="$(jq -r '.worktree_dir // ".worktrees"' "$config_file")"
    _WT_WT_DIR="$_WT_PROJECT_DIR/$wt_subdir"

    _WT_BASE_BRANCH="$(jq -r '.base_branch // "main"' "$config_file")"

    _WT_REPOS=()
    local r
    while IFS= read -r r; do
        [[ -n "$r" ]] && _WT_REPOS+=("$r")
    done < <(jq -r '.repos[]' "$config_file" 2>/dev/null)

    if [[ ${#_WT_REPOS[@]} -eq 0 ]]; then
        echo "wt: no repos defined in $config_file" >&2
        return 1
    fi
    return 0
}

_wt_get_task() {
    local task="$1"
    jq -r --arg t "$task" '.tasks[$t] // empty' "$_WT_CONFIG_FILE"
}

_wt_list_tasks() {
    jq -r '.tasks // {} | keys[]' "$_WT_CONFIG_FILE" 2>/dev/null
}

# Print one worktree name per line (children of $_WT_WT_DIR)
_wt_list_names() {
    [[ -d "$_WT_WT_DIR" ]] || return 0
    setopt local_options nullglob
    local d
    for d in "$_WT_WT_DIR"/*/; do
        [[ -d "$d" ]] && basename "$d"
    done
}

_wt_name_exists() {
    [[ -d "$_WT_WT_DIR/$1" ]]
}

# Print "repo:branch:short_sha:dirty_count" for each subrepo of a worktree
_wt_info() {
    local name="$1"
    local target="$_WT_WT_DIR/$name"
    [[ -d "$target" ]] || return 1
    setopt local_options nullglob
    local sub repo br sha dirty
    for sub in "$target"/*/; do
        [[ -e "$sub/.git" ]] || continue
        repo="$(basename "$sub")"
        br="$(git -C "$sub" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
        sha="$(git -C "$sub" rev-parse --short HEAD 2>/dev/null || echo '?')"
        dirty="$(git -C "$sub" status -s 2>/dev/null | wc -l | tr -d ' ')"
        printf '%s:%s:%s:%s\n' "$repo" "$br" "$sha" "$dirty"
    done
}

# Print "repo:branch_or_(detached):short_sha:dirty_count" per repo of R
_wt_r_info() {
    local repo p br sha dirty
    for repo in "${_WT_REPOS[@]}"; do
        p="$_WT_PROJECT_DIR/$repo"
        [[ -e "$p/.git" ]] || continue
        br="$(git -C "$p" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
        sha="$(git -C "$p" rev-parse --short HEAD 2>/dev/null || echo '?')"
        dirty="$(git -C "$p" status -s 2>/dev/null | wc -l | tr -d ' ')"
        [[ "$br" == "HEAD" ]] && br="(detached)"
        printf '%s:%s:%s:%s\n' "$repo" "$br" "$sha" "$dirty"
    done
}

# Sets _WT_DIRTY array, returns 0 if R is clean across all repos, 1 otherwise.
_wt_r_check_clean() {
    _WT_DIRTY=()
    local repo
    for repo in "${_WT_REPOS[@]}"; do
        if [[ -n "$(git -C "$_WT_PROJECT_DIR/$repo" status -s 2>/dev/null)" ]]; then
            _WT_DIRTY+=("$repo")
        fi
    done
    [[ ${#_WT_DIRTY[@]} -eq 0 ]]
}

# Resolve a repo input (full name or substring) against _WT_REPOS
_wt_resolve_repo() {
    local input="$1"
    local r
    for r in "${_WT_REPOS[@]}"; do
        [[ "$r" == "$input" ]] && { echo "$r"; return 0; }
    done
    for r in "${_WT_REPOS[@]}"; do
        [[ "$r" == *"$input"* ]] && { echo "$r"; return 0; }
    done
    return 1
}
