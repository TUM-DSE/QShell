# xdb with the QShell simulation defaults of board $QSHELL_XDB_BOARD; state
# lives under the repository's .xdb and .build directories.
repo_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
export XDB_ROOT="${XDB_ROOT:-$repo_root/.xdb}"
export XDB_SIM_WORKSPACE="${XDB_SIM_WORKSPACE:-$repo_root/.build/xdb-sim-$QSHELL_XDB_BOARD}"
export XDB_SIM_SIMSET="${XDB_SIM_SIMSET:-sim_1}"
export XDB_SIM_TOP="${XDB_SIM_TOP:-tb_user}"
export XDB_SIM_MODE="${XDB_SIM_MODE:-behavioral}"
export XDB_SIM_SESSION="${XDB_SIM_SESSION:-qshell-$QSHELL_XDB_BOARD}"
exec xdb "$@"
