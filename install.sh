#!/usr/bin/env bash
# Installs suba, or updates it: curl -fsSL https://raw.githubusercontent.com/emilienrk/suba/main/install.sh | bash
#
# SUBA_HOME    where everything goes (~/.suba)
# SUBA_EXTRAS  optional parts, for example "tts stt"
set -euo pipefail

main() {
    if (( EUID == 0 )); then
        echo "Run suba as a normal user, not root." >&2
        exit 1
    fi
    local home="${SUBA_HOME:-$HOME/.suba}" repository="${SUBA_REPOSITORY:-https://github.com/emilienrk/suba}"
    local app="$home/app" bin="$HOME/.local/bin" extras=()
    if [[ ":$PATH:" != *":$bin:"* ]]; then
        echo 'To use suba in your shell, run: export PATH="$HOME/.local/bin:$PATH"'
    fi
    export PATH="$bin:$PATH" SUBA_HOME="$home"

    command -v git >/dev/null || { echo "✗ git is missing: install it first" >&2; exit 1; }
    if ! command -v uv >/dev/null; then
        echo "→ Installing uv"
        curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$bin" UV_NO_MODIFY_PATH=1 sh
    fi

    mkdir -p "$home" "$bin"
    chmod 700 "$home"
    if [ -d "$app/.git" ]; then
        echo "→ Updating $app"
        git -C "$app" pull --ff-only --quiet
    else
        echo "→ Downloading to $app"
        git clone --quiet "$repository" "$app"
    fi

    echo "→ Installing Python and the dependencies"
    for extra in ${SUBA_EXTRAS:-}; do extras+=(--extra "$extra"); done
    uv sync --managed-python --quiet --no-dev --inexact --project "$app/server" ${extras[@]+"${extras[@]}"}
    ln -sf "$app/server/.venv/bin/suba" "$bin/suba"
    echo "✓ The suba command is in $bin"
    echo "  Add agents any time with suba install, or see all commands with suba --help."

    if (: </dev/tty) 2>/dev/null; then
        suba setup </dev/tty # stdin is this script
    else
        suba setup </dev/null
    fi
}

main # last, so that a download cut short runs nothing
