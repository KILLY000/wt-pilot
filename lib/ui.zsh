# Full-screen TUI selector. ANSI + tput, no external deps.
# Render strategy: clear once + tput sc on entry; on each keypress, tput rc
# back to list anchor and \e[2K-clear each line. Avoids full-screen flicker
# (same approach as oh-my-zsh claude-code-env-switch).

_wt_restore_terminal() {
    tput cnorm 2>/dev/null
}

_wt_drain_input() {
    read -rsk -t 0.01 2>/dev/null || true
}

# Resolve a repo's display name. Defaults to the full repo name; users
# can override per-repo via .repo_aliases.<repo> in .wt.json if they
# want a shorter label.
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

# Render one W block (multi-line: name + per-repo lines).
#   highlighted=1 means the name line gets reverse-video selection.
# Each line is \e[2K-cleared first, so the redraw cleanly overwrites prior content.
_wt_format_w_block() {
    local name="$1"
    local highlighted="$2"
    local target="$_WT_WT_DIR/$name"
    setopt local_options nullglob
    local sub repo br sha dirty alias_str flag

    # Header: worktree name
    if [[ "$highlighted" == "1" ]]; then
        printf '\e[2K\e[7m > %s \e[0m\n' "$name"
    else
        printf '\e[2K   %s\n' "$name"
    fi

    # First pass: collect all rows + compute max alias width for alignment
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

    local has_repo=$(( ${#row_alias[@]} ))
    local i
    for (( i=1; i <= has_repo; i++ )); do
        printf '\e[2K       \e[2;37m%-*s\e[0m %s \e[2;37m@ %s\e[0m%s\n' \
            "$max_w" "${row_alias[$i]}" "${row_br[$i]}" "${row_sha[$i]}" "${row_flag[$i]}"
    done

    if [[ $has_repo -eq 0 ]]; then
        printf '\e[2K       \e[2;37m(empty)\e[0m\n'
    fi
}

# Format R status line: "be@sha fe@sha pd@sha", dirty marked with *,
# branch shown if not detached.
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

_wt_pause_return() {
    echo
    echo "(press any key to return)"
    read -rsk1
    _wt_drain_input
}

# Render header (printed once per entry/full-render).
# task_names is in caller's scope (_wt_cmd_select); zsh dynamic scoping gives access here.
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

# Render the dynamic block: list + R footer.
# Caller must position cursor at the anchor first (via tput rc).
# Each line is \e[2K-cleared so leftover content from a longer prior render
# is wiped. After the dynamic block, \e[J wipes anything below.
_wt_render_body() {
    local total="$1"
    local selected="$2"
    shift 2
    local -a names_local=("$@")
    local i r_status

    if [[ $total -eq 0 ]]; then
        printf '\e[2K  (no worktrees — c create / m main / q quit)\n'
    else
        for i in $(seq 1 $total); do
            if [[ $i -eq $selected ]]; then
                _wt_format_w_block "${names_local[$i]}" 1
            else
                _wt_format_w_block "${names_local[$i]}" 0
            fi
        done
    fi
    printf '\e[2K\n'
    r_status="$(_wt_format_r_line)"
    printf '\e[2K\e[2;37mR: %s\e[0m\n' "$r_status"
    printf '\e[J'  # clear anything below
}

# Main selector loop
_wt_cmd_select() {
    _wt_load_config || return 1

    # All locals declared once; zsh re-`local` of a set var would echo "var=value".
    local selected=1 action="" total=0 n="" key="" confirm="" target_name="" idx=0 tname=""
    local need_header=1
    local prev_total=-1
    local -a names task_names

    # Read tasks from .wt.json once; bound to number keys 1-9 in the TUI.
    local _t
    while IFS= read -r _t; do
        task_names+=("$_t")
    done < <(_wt_list_tasks)
    unset _t

    # Enter alternate screen buffer (vim / less / htop style).
    # On exit we tput rmcup to restore the prior shell screen + history intact.
    tput smcup 2>/dev/null

    # Restore terminal + leave alt screen on Ctrl+C
    trap '_wt_restore_terminal; tput rmcup 2>/dev/null; trap - INT; return 130' INT

    # Hide cursor only. Don't `stty -echo` — read -rsk1 already handles
    # silent input, and `stty -echo` triggers macOS Terminal.app's
    # "password mode" padlock indicator that flickers while held.
    tput civis

    while true; do
        # Refresh worktree list each iteration
        names=()
        while IFS= read -r n; do
            names+=("$n")
        done < <(_wt_list_names)
        total=${#names[@]}
        ((selected > total)) && selected=$total
        ((total > 0 && selected < 1)) && selected=1

        # If list size changed, force a header re-render to reset the anchor
        if [[ $total -ne $prev_total ]]; then
            need_header=1
            prev_total=$total
        fi

        if [[ $need_header -eq 1 ]]; then
            tput clear
            _wt_render_header
            tput sc
            need_header=0
        else
            tput rc
        fi

        _wt_render_body "$total" "$selected" "${names[@]}"

        # Capture key
        read -rsk1 key
        action=""
        case "$key" in
            $'\x1b')
                # arrow keys / escape sequences
                read -rsk2 key 2>/dev/null
                case "$key" in
                    "[A") if [[ $total -gt 0 ]]; then ((selected > 1)) && ((selected--)) || selected=$total; fi ;;
                    "[B") if [[ $total -gt 0 ]]; then ((selected < total)) && ((selected++)) || selected=1; fi ;;
                esac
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

        # Any non-arrow action: leave TUI mode, run subcommand, then full-render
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
                _wt_cmd_run "$tname"
                _wt_pause_return
                ;;
            status)
                tput clear
                _wt_cmd_status
                _wt_pause_return
                ;;
        esac

        # Re-enter TUI mode and force full re-render
        tput civis
        need_header=1
    done
}
