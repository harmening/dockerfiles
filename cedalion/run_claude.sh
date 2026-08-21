#!/usr/bin/env bash
###############################################################################
# Launch the cedalion + Claude Code container.
#
#   ./run_claude.sh                 interactive shell in /cedalion
#   ./run_claude.sh claude          drop straight into Claude Code
#   ./run_claude.sh --update        update the Claude Code CLI first (persists)
#   ./run_claude.sh --jupyter       also publish port 8888
#   ./run_claude.sh --build         rebuild the image (pulls the latest CLI)
#   ./run_claude.sh --reset-config  discard the container's Claude config
#   ./run_claude.sh pytest tests/   run anything else in the env
#
# Three named volumes do the persistence work:
#   cedalion-claude-cli    /opt/npm-global -> `claude update` survives --rm
#   cedalion-claude-config /root/.claude   -> Claude Code config and sessions
#   cedalion-cache         /root/.cache    -> downloaded fluence files, atlases
#
# The Claude config lives in a named volume rather than in the host's
# ~/.claude.json. That file used to be bind-mounted as a *single file*, and a
# file bind mount is a mountpoint: rename() over it fails with EBUSY, which
# defeats the atomic write-temp-then-rename that saves the config, so a partial
# in-place write left truncated JSON ("Unterminated string") on nearly every
# exit. The host directory is still mounted, read-only at /claude-seed, and the
# entrypoint seeds credentials and settings from it on the first run.
###############################################################################
set -euo pipefail

IMAGE=${CEDALION_IMAGE:-cedalionclaude}
# $0 rather than ${BASH_SOURCE[0]}: zsh does not set BASH_SOURCE, so
# `zsh run_claude.sh` aborted on it under `set -u`.
REPO=$(cd "$(dirname "$0")" && pwd)
CLI_VOLUME=cedalion-claude-cli
CONFIG_VOLUME=cedalion-claude-config
CACHE_VOLUME=cedalion-cache

UPDATE=0
PORTS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --update)
            UPDATE=1
            shift
            ;;
        --jupyter)
            PORTS+=(-p 8888:8888)
            shift
            ;;
        --build)
            shift
            # Dockerfile_claude is the cedalion image plus the Claude Code
            # CLI. The plain Dockerfile in the repo root is cedalion only.
            # BuildKit resolves the ignore list by dockerfile name, so it picks
            # up Dockerfile_claude.dockerignore here - keep the two names in
            # step or raw/ and outputs/ land in the build context.
            exec docker build \
                -t "$IMAGE" \
                --build-arg CLAUDE_CACHE_BUST="$(date +%s)" \
                -f "$REPO/Dockerfile_claude" \
                "$REPO" "$@"
            ;;
        --reset-config)
            # Drop the config volume; the next run re-seeds it from the host
            # copy at /claude-seed.
            docker volume rm "$CONFIG_VOLUME" >/dev/null 2>&1 \
                && echo "removed volume $CONFIG_VOLUME" \
                || echo "volume $CONFIG_VOLUME did not exist"
            shift
            ;;
        --help|-h)
            sed -n '2,25p' "$0"
            exit 0
            ;;
        *)
            break
            ;;
    esac
done

# The seed mounts are read-only, so their sources have to exist on the host
# first or Docker refuses to mount them. The directory is safe to create; the
# JSON file is not - if it is missing, Docker would happily invent a *directory*
# in its place, so it is simply left unmounted and the container starts from a
# fresh config.
mkdir -p "$HOME/.claude"

SEED_MOUNTS=(-v "$HOME/.claude":/claude-seed:ro)
[ -f "$HOME/.claude.json" ] && SEED_MOUNTS+=(-v "$HOME/.claude.json":/claude-seed.json:ro)

[ $# -eq 0 ] && set -- bash

exec docker run --rm -it \
    -w /cedalion \
    -v "$REPO":/cedalion \
    -v "$CONFIG_VOLUME":/root/.claude \
    "${SEED_MOUNTS[@]}" \
    -v "$CLI_VOLUME":/opt/npm-global \
    -v "$CACHE_VOLUME":/root/.cache \
    "${PORTS[@]}" \
    -e CLAUDE_UPDATE="$UPDATE" \
    -e TERM="${TERM:-xterm-256color}" \
    "$IMAGE" "$@"
