# Full-screen TUI selector. ANSI + tput, no external deps.
# Render strategy: clear once + tput sc on entry; on each keypress, tput rc
# back to list anchor and \e[2K-clear each line. Avoids full-screen flicker
# (same approach as oh-my-zsh claude-code-env-switch).

_wt_restore_terminal() {
    tput cnorm 2>/dev/null
    stty echo 2>/dev/null
}

_wt_drain_input() {
    read -rsk -t 0.01 2>/dev/null || true
}

# Resolve a repo's display alias.
# Order:
#   1. .repo_aliases.<repo> in .wt.json (user-defined)
#   2. last "-" segment, truncated to 4 chars
_wt_repo_alias() {
    local repo="$1"
    local alias=""
    if [[ -n "$_WT_CONFIG_FILE" ]] && command -v jq >/dev/null 2>&1; then
        alias="$(jq -r --arg r "$repo" '.repo_aliases[$r] // empty' "$_WT_CONFIG_FILE" 2>/dev/null)"
    fi
    if [[ -n "$alias" ]]; then
        echo "$alias"
        return
    fi
    local last="${repo##*-}"
    echo "${last:0:4}"
}

# Format one W summary line. Compact:
#   <name>                       be fe pd                    (when branches all == name)
#   <name>                       be fe pd @ branch           (when branches all same)
#   <name>                       be:dev/x, fe:dev/y          (mixed branches)
# A trailing '*' on an alias means dirty.
_wt_format_w_line() {
    local name="$1"
    local target="$_WT_WT_DIR/$name"
    setopt local_options nullglob
    local -a aliases branches
    local sub repo br dirty alias_str flag
    for sub in "$target"/*/; do
        [[ -e "$sub/.git" ]] || continue
        repo="$(basename "$sub")"
        br="$(git -C "$sub" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
        dirty="$(git -C "$sub" status -s 2>/dev/null | wc -l | tr -d ' ')"
        alias_str="$(_wt_repo_alias "$repo")"
        flag=""
        [[ "$dirty" -gt 0 ]] && flag="*"
        aliases+=("$alias_str$flag")
        branches+=("$br")
    done

    if [[ ${#aliases[@]} -eq 0 ]]; then
        printf '%-32s (empty)' "$name"
        return
    fi

    local first_br="${branches[1]}"
    local all_same=1
    local b
    for b in "${branches[@]}"; do
        [[ "$b" != "$first_br" ]] && { all_same=0; break; }
    done

    local repos_summary="${(j: :)aliases}"

    if [[ $all_same -eq 1 && "$first_br" == "$name" ]]; then
        printf '%-32s %s' "$name" "$repos_summary"
    elif [[ $all_same -eq 1 ]]; then
        printf '%-32s %s @ %s' "$name" "$repos_summary" "$first_br"
    else
        local -a multi_parts
        local idx=1
        for b in "${branches[@]}"; do
            multi_parts+=("${aliases[$idx]}:${branches[$idx]}")
            ((idx++))
        done
        printf '%-32s %s' "$name" "${(j:, :)multi_parts}"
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

# Render header (printed once per entry/full-render)
_wt_render_header() {
    local proj_name="${_WT_PROJECT_DIR:t}"
    printf '\e[1m%s\e[0m · worktrees\n' "$proj_name"
    echo "(↑/↓  ↵ checkout  c create  m main  r remove  t task  s status  q quit)"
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
    local i line r_status

    if [[ $total -eq 0 ]]; then
        printf '\e[2K  (no worktrees — c create / m main / q quit)\n'
    else
        for i in $(seq 1 $total); do
            line="$(_wt_format_w_line "${names_local[$i]}")"
            if [[ $i -eq $selected ]]; then
                printf '\e[2K  \e[7m %s \e[0m\n' "$line"
            else
                printf '\e[2K   %s\n' "$line"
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
    local selected=1 action="" total=0 n="" key="" confirm="" target_name="" task_name=""
    local need_header=1
    local prev_total=-1
    local -a names

    # Restore terminal on Ctrl+C
    trap '_wt_restore_terminal; clear; trap - INT; return 130' INT

    stty -echo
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
            clear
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
            "t"|"T") action="task" ;;
            "s"|"S") action="status" ;;
            "q"|"Q") action="quit" ;;
            *) continue ;;
        esac

        # Any non-arrow action: leave TUI mode, run subcommand, then full-render
        _wt_restore_terminal

        case "$action" in
            quit)
                trap - INT
                clear
                return 0
                ;;
            checkout)
                if [[ $total -gt 0 ]]; then
                    clear
                    _wt_cmd_checkout "${names[$selected]}"
                    _wt_pause_return
                fi
                ;;
            create)
                clear
                _wt_cmd_create
                _wt_pause_return
                ;;
            main)
                clear
                _wt_cmd_main
                _wt_pause_return
                ;;
            remove)
                if [[ $total -gt 0 ]]; then
                    clear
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
            task)
                clear
                _wt_cmd_run
                echo
                task_name=""
                read "task_name?Task to run (empty to cancel): "
                if [[ -n "$task_name" ]]; then
                    _wt_cmd_run "$task_name"
                fi
                _wt_pause_return
                ;;
            status)
                clear
                _wt_cmd_status
                _wt_pause_return
                ;;
        esac

        # Re-enter TUI mode and force full re-render
        stty -echo
        tput civis
        need_header=1
    done
}
