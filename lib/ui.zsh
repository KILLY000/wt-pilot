# Full-screen TUI selector. ANSI + tput, no external deps.

_wt_restore_terminal() {
    tput cnorm 2>/dev/null
    stty echo 2>/dev/null
}

_wt_drain_input() {
    read -rsk -t 0.01 2>/dev/null || true
}

# Format one W summary line (compact, fits ~80-col)
_wt_format_w_line() {
    local name="$1"
    local target="$_WT_WT_DIR/$name"
    setopt local_options nullglob
    local -a parts
    local sub repo br dirty short_repo flag
    for sub in "$target"/*/; do
        [[ -e "$sub/.git" ]] || continue
        repo="$(basename "$sub")"
        br="$(git -C "$sub" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
        dirty="$(git -C "$sub" status -s 2>/dev/null | wc -l | tr -d ' ')"
        short_repo="${repo#service-}"
        short_repo="${short_repo#my-}"
        flag=""
        [[ "$dirty" -gt 0 ]] && flag="*"
        parts+=("$short_repo:$br$flag")
    done
    if [[ ${#parts[@]} -eq 0 ]]; then
        printf '%-32s (empty)' "$name"
    else
        printf '%-32s %s' "$name" "${(j:, :)parts}"
    fi
}

# Format R status line (compact)
_wt_format_r_line() {
    local -a parts
    local repo br sha dirty short_repo flag
    while IFS=: read -r repo br sha dirty; do
        short_repo="${repo#service-}"
        short_repo="${short_repo#my-}"
        flag=""
        [[ "$dirty" -gt 0 ]] && flag="*"
        if [[ "$br" == "(detached)" ]]; then
            parts+=("$short_repo@$sha$flag")
        else
            parts+=("$short_repo:$br$flag")
        fi
    done < <(_wt_r_info)
    echo "${(j:, :)parts}"
}

_wt_pause_return() {
    echo
    echo "(press any key to return)"
    read -rsk1
    _wt_drain_input
}

# Main selector loop
_wt_cmd_select() {
    _wt_load_config || return 1

    local selected=1
    local action=""

    while true; do
        clear

        local -a names
        local n
        while IFS= read -r n; do
            names+=("$n")
        done < <(_wt_list_names)
        local total=${#names[@]}
        ((selected > total)) && selected=$total
        ((total > 0 && selected < 1)) && selected=1

        local proj_name="${_WT_PROJECT_DIR:t}"
        local r_status="$(_wt_format_r_line)"

        printf '\e[1m%s\e[0m · worktrees\n' "$proj_name"
        echo "(↑/↓ select  ↵ checkout  c create  m main  r remove  t task  q quit)"
        echo

        if [[ $total -eq 0 ]]; then
            echo "  (no worktrees yet — press 'c' to create one, 'm' to ensure R on main, 'q' to quit)"
        else
            local i line
            for i in $(seq 1 $total); do
                line="$(_wt_format_w_line "${names[$i]}")"
                if [[ $i -eq $selected ]]; then
                    printf '\e[2K  \e[7m %s \e[0m\n' "$line"
                else
                    printf '\e[2K   %s\n' "$line"
                fi
            done
        fi

        echo
        printf '\e[2;37mR: %s\e[0m\n' "$r_status"

        stty -echo
        tput civis
        trap '_wt_restore_terminal; clear; return 130' INT

        local key
        read -rsk1 key
        case "$key" in
            $'\x1b')
                read -rsk2 key
                case "$key" in
                    "[A") if [[ $total -gt 0 ]]; then ((selected > 1)) && ((selected--)) || selected=$total; fi ;;
                    "[B") if [[ $total -gt 0 ]]; then ((selected < total)) && ((selected++)) || selected=1; fi ;;
                esac
                action=""
                ;;
            $'\n') action="checkout" ;;
            "c"|"C") action="create" ;;
            "m"|"M") action="main" ;;
            "r"|"R") action="remove" ;;
            "t"|"T") action="task" ;;
            "s"|"S") action="status" ;;
            "q"|"Q") action="quit" ;;
            *) action="" ;;
        esac

        _wt_restore_terminal
        trap - INT

        case "$action" in
            quit)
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
                    local target_name="${names[$selected]}"
                    echo "Remove worktree '$target_name'? (y/N)"
                    local confirm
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
                local task_name=""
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
        action=""
    done
}
