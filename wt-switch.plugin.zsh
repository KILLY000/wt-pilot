# wt-switch
# Project-aware git worktree TUI plugin.
# Reads .wt.json from cwd (or ancestors), provides interactive worktree management.

export WT_SWITCH_PLUGIN_DIR="${${(%):-%N}:A:h}"

typeset -ga _WT_SWITCH_MODULES=(
    core
    commands
    ui
)

local _wt_module=""
local _wt_module_path=""
for _wt_module in "${_WT_SWITCH_MODULES[@]}"; do
    _wt_module_path="$WT_SWITCH_PLUGIN_DIR/lib/${_wt_module}.zsh"
    if [[ ! -f "$_wt_module_path" ]]; then
        echo "error: missing wt-switch module: $_wt_module_path" >&2
        return 1
    fi
    source "$_wt_module_path"
done
unset _wt_module _wt_module_path
