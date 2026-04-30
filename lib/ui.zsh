# Full-screen TUI selector. ANSI + tput, no external deps.
#
# Performance contract:
#   - All `git` / `jq` calls happen in _wt_refresh_cache, NOT in the per-key
#     render path. Arrow keys only re-print pre-rendered strings.
#   - Cache is invalidated only when (a) initial entry, (b) returning from
#     a sub-command, (c) the worktree list changes size mid-loop.
#   - Per-keypress redraw cost ≈ N printf calls (no fork). On 5 worktrees
#     the body is ~20 lines, well under terminal write latency.

_wt_restore_terminal() {
    tput cnorm 2>/dev/null
}

_wt_drain_input() {
    read -rsk -t 0.01 2>/dev/null || true
}

# Resolve a repo's display name. Defaults to the full repo name; users
# can override per-repo via .repo_aliases.<repo> in .wt.json.
# Cached resolution table is built once per refresh in _wt_refresh_cache,
# so this function is only called from there (not in hot redraw path).
_wt_repo_alias() {
    local repo="$1"
    local alias=""
    if [[ -n "$_WT_CONFIG_FILE" ]] && command -v jq >/dev/null 2>&1; then
        alias="$(jq -r --arg r "$repo" '.repo_aliases[$r] // empty' "$_WT_CONFIG_FILE" 2>/dev/null)"
    fi
    if [[ -n "$alias" ]]; then
        echo "$alias"
    else
        echo "$repo"
    fi
}

# Format R status line from cached data.
_wt_format_r_line() {
    local -a parts
    local repo br sha dirty alias_str flag suffix
    while IFS=: read -r repo br sha dirty; do
        alias_str="$(_wt_repo_alias "$repo")"
        flag=""
        [[ "$dirty" -gt 0 ]] && flag="*"
        if [[ "$br" == "(detached)" ]]; then
            suffix="@$sha"
        else
            suffix=":$br"
        fi
        parts+=("$alias_str$suffix$flag")
    done < <(_wt_r_info)
    echo "${(j:  :)parts}"
}

# Build cached sub-repo lines for a single worktree. Returns a multi-line
# string (each line already contains \e[2K + indentation + ANSI dim color).
# Width-aligned per-block: max alias width within this block.
_wt_build_subrepo_block() {
    local name="$1"
    local target="$_WT_WT_DIR/$name"
    setopt local_options nullglob
    local sub repo br sha dirty alias_str flag
    local -a row_alias row_br row_sha row_flag
    local max_w=0

    for sub in "$target"/*/; do
        [[ -e "$sub/.git" ]] || continue
        repo="$(basename "$sub")"
        br="$(git -C "$sub" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
        sha="$(git -C "$sub" rev-parse --short HEAD 2>/dev/null || echo '?')"
        dirty="$(git -C "$sub" status -s 2>/dev/null | wc -l | tr -d ' ')"
        alias_str="$(_wt_repo_alias "$repo")"
        flag=""
        [[ "$dirty" -gt 0 ]] && flag=" *"
        row_alias+=("$alias_str")
        row_br+=("$br")
        row_sha+=("$sha")
        row_flag+=("$flag")
        (( ${#alias_str} > max_w )) && max_w=${#alias_str}
    done

    if [[ ${#row_alias[@]} -eq 0 ]]; then
        printf '\e[2K       \e[2;37m(empty)\e[0m\n'
        return
    fi
    local i
    for (( i=1; i <= ${#row_alias[@]}; i++ )); do
        printf '\e[2K       \e[2;37m%-*s\e[0m %s \e[2;37m@ %s\e[0m%s\n' \
            "$max_w" "${row_alias[$i]}" "${row_br[$i]}" "${row_sha[$i]}" "${row_flag[$i]}"
    done
}

# Refresh the rendering cache (cached_blocks + cached_r). Called only when
# data may have changed: initial entry, after any sub-command, or when the
# worktree count changes.
# cached_blocks and cached_r live in _wt_cmd_select's local scope — zsh
# dynamic scoping makes them visible here.
_wt_refresh_cache() {
    cached_blocks=()
    local i
    for ((i=1; i<=${#names[@]}; i++)); do
        cached_blocks+=("$(_wt_build_subrepo_block "${names[$i]}")")
    done
    cached_r="$(_wt_format_r_line)"
}

_wt_pause_return() {
    echo
    echo "(press any key to return)"
    read -rsk1
    _wt_drain_input
}

# Render header (printed once per full re-render).
_wt_render_header() {
    local proj_name="${_WT_PROJECT_DIR:t}"
    printf '\e[1m%s\e[0m · worktrees\n' "$proj_name"
    echo "(↑/↓  ↵ checkout  c create  m main  r remove  s status  q quit)"
    if [[ ${#task_names[@]} -gt 0 ]]; then
        local -a task_hints
        local i=1 tn
        for tn in "${task_names[@]}"; do
            task_hints+=("$i $tn")
            ((i++))
            ((i > 9)) && break
        done
        echo "(tasks: ${(j:  :)task_hints})"
    fi
    echo
}

# Render body using only cached data — no git, no jq, no fork. Fast.
_wt_render_body() {
    local total="$1"
    local selected="$2"
    local i

    if [[ $total -eq 0 ]]; then
        printf '\e[2K  (no worktrees — c create / m main / q quit)\n'
    else
        for i in $(seq 1 $total); do
            if [[ $i -eq $selected ]]; then
                printf '\e[2K\e[7m > %s \e[0m\n' "${names[$i]}"
            else
                printf '\e[2K   %s\n' "${names[$i]}"
            fi
            # cached_blocks[$i] internally has N newline-terminated lines, but
            # $() in _wt_refresh_cache strips the trailing \n. Re-add it here
            # so the next worktree's name line starts on its own row.
            printf '%s\n' "${cached_blocks[$i]}"
        done
    fi
    printf '\e[2K\n'
    printf '\e[2K\e[2;37mR: %s\e[0m\n' "$cached_r"
    printf '\e[J'  # clear anything below the body
}

# Main selector loop
_wt_cmd_select() {
    _wt_load_config || return 1

    # All locals up-front. Re-`local` of a set var would echo "var=value".
    local selected=1 action="" total=0 n="" key="" confirm="" target_name="" idx=0 tname=""
    local need_header=1 need_refresh=1
    local prev_total=-1
    local -a names task_names cached_blocks
    local cached_r=""

    # Tasks from .wt.json (1-9 hotkeys)
    local _t
    while IFS= read -r _t; do
        task_names+=("$_t")
    done < <(_wt_list_tasks)
    unset _t

    tput smcup 2>/dev/null
    trap '_wt_restore_terminal; tput rmcup 2>/dev/null; trap - INT; return 130' INT
    tput civis

    while true; do
        if [[ $need_refresh -eq 1 ]]; then
            # Re-scan worktree names + rebuild cached git data
            names=()
            while IFS= read -r n; do
                names+=("$n")
            done < <(_wt_list_names)
            total=${#names[@]}
            ((selected > total)) && selected=$total
            ((total > 0 && selected < 1)) && selected=1

            if [[ $total -ne $prev_total ]]; then
                need_header=1
                prev_total=$total
            fi

            _wt_refresh_cache
            need_refresh=0
        fi

        if [[ $need_header -eq 1 ]]; then
            tput clear
            _wt_render_header
            tput sc
            need_header=0
        else
            tput rc
        fi

        _wt_render_body "$total" "$selected"

        # Read one keystroke. For arrow-key bursts, drain extra arrows
        # before re-rendering, so a fast hold updates only once.
        read -rsk1 key
        action=""
        case "$key" in
            $'\x1b')
                read -rsk2 key 2>/dev/null
                case "$key" in
                    "[A") if [[ $total -gt 0 ]]; then ((selected > 1)) && ((selected--)) || selected=$total; fi ;;
                    "[B") if [[ $total -gt 0 ]]; then ((selected < total)) && ((selected++)) || selected=1; fi ;;
                esac
                # Drain any further pending arrow/escape sequences so we
                # render only the final selected position.
                while read -rsk1 -t 0 key 2>/dev/null; do
                    if [[ "$key" == $'\x1b' ]]; then
                        read -rsk2 key -t 0.01 2>/dev/null || break
                        case "$key" in
                            "[A") if [[ $total -gt 0 ]]; then ((selected > 1)) && ((selected--)) || selected=$total; fi ;;
                            "[B") if [[ $total -gt 0 ]]; then ((selected < total)) && ((selected++)) || selected=1; fi ;;
                            *) break ;;
                        esac
                    else
                        # non-arrow keystroke during burst; stop draining and
                        # let next iteration reread it
                        break
                    fi
                done
                continue
                ;;
            $'\n') action="checkout" ;;
            "c"|"C") action="create" ;;
            "m"|"M") action="main" ;;
            "r"|"R") action="remove" ;;
            "s"|"S") action="status" ;;
            "q"|"Q") action="quit" ;;
            [1-9])
                idx="$key"
                if (( idx <= ${#task_names[@]} )); then
                    action="task_$key"
                else
                    continue
                fi
                ;;
            *) continue ;;
        esac

        _wt_restore_terminal

        case "$action" in
            quit)
                trap - INT
                _wt_restore_terminal
                tput rmcup 2>/dev/null
                return 0
                ;;
            checkout)
                if [[ $total -gt 0 ]]; then
                    tput clear
                    _wt_cmd_checkout "${names[$selected]}"
                    _wt_pause_return
                fi
                ;;
            create)
                tput clear
                _wt_cmd_create
                _wt_pause_return
                ;;
            main)
                tput clear
                _wt_cmd_main
                _wt_pause_return
                ;;
            remove)
                if [[ $total -gt 0 ]]; then
                    tput clear
                    target_name="${names[$selected]}"
                    echo "Remove worktree '$target_name'? (y/N)"
                    read -rk1 confirm
                    echo
                    if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                        _wt_cmd_rm "$target_name"
                    else
                        echo "cancelled"
                    fi
                    _wt_pause_return
                fi
                ;;
            task_*)
                idx="${action#task_}"
                tname="${task_names[$idx]}"
                tput clear
                # Auto-sync: detach R to the highlighted worktree's latest HEAD
                # so 'dev' / etc always run against the freshest commit of the
                # selected W. Skip if no worktrees exist.
                if [[ $total -gt 0 ]]; then
                    _wt_cmd_checkout "${names[$selected]}" || { _wt_pause_return; tput civis; need_header=1; need_refresh=1; continue; }
                    echo
                fi
                _wt_cmd_run "$tname"
                _wt_pause_return
                ;;
            status)
                tput clear
                _wt_cmd_status
                _wt_pause_return
                ;;
        esac

        tput civis
        need_header=1
        need_refresh=1
    done
}
