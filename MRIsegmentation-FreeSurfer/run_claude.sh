#!/usr/bin/env bash
###############################################################################
# Launch the MRIsegmentation-FreeSurfer + Claude Code container.
#
#   ./run_claude.sh                 interactive shell
#   ./run_claude.sh claude          drop straight into Claude Code
#   ./run_claude.sh --update        update the Claude Code CLI first (persists)
#   ./run_claude.sh --build         rebuild the image (pulls the latest CLI); the
#                                   Python dependencies come from the pyproject.toml
#                                   of the --repo checkout
#   ./run_claude.sh --reset-config  discard the container's Claude config
#   ./run_claude.sh pytest          run anything else in the environment
#
# Which source tree, which project and which FreeSurfer setup:
#   --project DIR    mount DIR at /<basename of DIR> and start there; DIR/raw
#                    is mounted read-only on top
#   --repo DIR       MRIsegmentation-FreeSurfer checkout to mount at
#                    /MRIsegmentation-FreeSurfer
#                    (default: ~/Projects/MRIsegmentation-FreeSurfer)
#   --license FILE   FreeSurfer licence, mounted read-only and set as FS_LICENSE
#                    (default: DIR/raw/license.txt of the project)
#   --subjects DIR   SUBJECTS_DIR; a folder inside the project is used at its
#                    project path, any other is mounted at /subjects
#                    (default: DIR/work/fs_subjects of the project, if it exists)
# All of them also come from the environment (PROJECT_DIR, REPO_DIR,
# LICENSE_FILE, SUBJECTS_HOST_DIR). Options go before --build, because
# everything after --build is passed to docker build.
#
# Two named volumes do the persistence work:
#   mrisegfs-claude-cli    /opt/npm-global -> `claude update` survives --rm
#   mrisegfs-claude-config /root/.claude   -> Claude Code config and sessions
#
# The Claude config lives in a named volume rather than in the host's
# ~/.claude.json: a single-file bind mount is a mountpoint, rename() over it
# fails with EBUSY and the config ends up truncated. The host directory is
# mounted read-only at /claude-seed, and the entrypoint seeds credentials and
# settings from it on the first run.
#
# Two things are NOT seeded but mounted live and read-only from the host:
#   ~/.claude/CLAUDE.md   user-level instructions
#   ~/.claude/skills/     user-level skills
#
# recon-all needs memory: one subject at a time with Docker's default VM.
###############################################################################
set -euo pipefail

IMAGE=${MRISEGFS_IMAGE:-mrisegfsclaude}
# $0 rather than ${BASH_SOURCE[0]}: zsh does not set BASH_SOURCE.
HERE=$(cd "$(dirname "$0")" && pwd)
CLI_VOLUME=mrisegfs-claude-cli
CONFIG_VOLUME=mrisegfs-claude-config
REPO_NAME=MRIsegmentation-FreeSurfer

PROJECT_DIR=${PROJECT_DIR:-}
REPO_DIR=${REPO_DIR:-}
LICENSE_FILE=${LICENSE_FILE:-}
SUBJECTS_HOST_DIR=${SUBJECTS_HOST_DIR:-}
UPDATE=0
BUILD=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --project)
            PROJECT_DIR=$2
            shift 2
            ;;
        --repo)
            REPO_DIR=$2
            shift 2
            ;;
        --license)
            LICENSE_FILE=$2
            shift 2
            ;;
        --subjects)
            SUBJECTS_HOST_DIR=$2
            shift 2
            ;;
        --update)
            UPDATE=1
            shift
            ;;
        --build)
            BUILD=1
            shift
            break
            ;;
        --reset-config)
            docker volume rm "$CONFIG_VOLUME" >/dev/null 2>&1 \
                && echo "removed volume $CONFIG_VOLUME" \
                || echo "volume $CONFIG_VOLUME did not exist"
            shift
            ;;
        --help|-h)
            awk 'NR > 1 && /^#/ { print; next } NR > 1 { exit }' "$0"
            exit 0
            ;;
        *)
            break
            ;;
    esac
done

# --- repository checkout -----------------------------------------------------
REPO_DIR=${REPO_DIR:-$HOME/Projects/$REPO_NAME}
if [ ! -d "$REPO_DIR/.git" ]; then
    echo "no git checkout at $REPO_DIR" >&2
    echo "use --repo DIR, or clone harmening/$REPO_NAME to that path" >&2
    exit 1
fi
REPO_DIR=$(cd "$REPO_DIR" && pwd)

if [ "$BUILD" = "1" ]; then
    # Build context: this folder. Named context `repo`: the checkout, for its pyproject.toml.
    docker build \
        -t "$IMAGE" \
        --build-arg CLAUDE_CACHE_BUST="$(date +%s)" \
        --build-context repo="$REPO_DIR" \
        -f "$HERE/Dockerfile_claude" \
        "$HERE" "$@"
    # A named volume is filled from the image only while it is empty, so an
    # existing CLI volume would keep hiding the CLI that was just built. Drop
    # it; the next run re-creates it from the new image.
    docker volume rm "$CLI_VOLUME" >/dev/null 2>&1 \
        && echo "removed volume $CLI_VOLUME (re-created from the new image on the next run)" \
        || true
    exit 0
fi

# --- project folder, raw/ read-only on top -----------------------------------
PROJECT_MOUNTS=()
WORKDIR=/$REPO_NAME
PROJECT_NAME=""
if [ -n "$PROJECT_DIR" ]; then
    PROJECT_DIR=$(cd "$PROJECT_DIR" && pwd)
    PROJECT_NAME=$(basename "$PROJECT_DIR")
    if [ "$PROJECT_NAME" = "$REPO_NAME" ]; then
        echo "a project named '$REPO_NAME' would collide with /$REPO_NAME" >&2
        exit 1
    fi
    PROJECT_MOUNTS=(-v "$PROJECT_DIR":"/$PROJECT_NAME")
    [ -d "$PROJECT_DIR/raw" ] && PROJECT_MOUNTS+=(-v "$PROJECT_DIR/raw":"/$PROJECT_NAME/raw:ro")
    WORKDIR="/$PROJECT_NAME"
    LICENSE_FILE=${LICENSE_FILE:-$PROJECT_DIR/raw/license.txt}
    if [ -z "$SUBJECTS_HOST_DIR" ] && [ -d "$PROJECT_DIR/work/fs_subjects" ]; then
        SUBJECTS_HOST_DIR=$PROJECT_DIR/work/fs_subjects
    fi
fi

# --- FreeSurfer licence and SUBJECTS_DIR -------------------------------------
FS_MOUNTS=()
if [ -n "$LICENSE_FILE" ] && [ -f "$LICENSE_FILE" ]; then
    LICENSE_FILE=$(cd "$(dirname "$LICENSE_FILE")" && pwd)/$(basename "$LICENSE_FILE")
    FS_MOUNTS+=(-v "$LICENSE_FILE":/license/license.txt:ro -e FS_LICENSE=/license/license.txt)
else
    echo "WARNING: no FreeSurfer licence (${LICENSE_FILE:-none given}); recon-all will refuse to run" >&2
fi

if [ -n "$SUBJECTS_HOST_DIR" ]; then
    SUBJECTS_HOST_DIR=$(cd "$SUBJECTS_HOST_DIR" && pwd)
    if [ -n "$PROJECT_DIR" ] && [[ "$SUBJECTS_HOST_DIR" == "$PROJECT_DIR"/* ]]; then
        FS_MOUNTS+=(-e SUBJECTS_DIR="/$PROJECT_NAME/${SUBJECTS_HOST_DIR#"$PROJECT_DIR"/}")
    else
        FS_MOUNTS+=(-v "$SUBJECTS_HOST_DIR":/subjects -e SUBJECTS_DIR=/subjects)
    fi
fi

# --- Claude config -----------------------------------------------------------
# The seed mounts are read-only, so their sources have to exist on the host
# first or Docker refuses to mount them. A missing .claude.json is simply left
# unmounted, because Docker would invent a directory in its place.
mkdir -p "$HOME/.claude"

SEED_MOUNTS=(-v "$HOME/.claude":/claude-seed:ro)
[ -f "$HOME/.claude.json" ] && SEED_MOUNTS+=(-v "$HOME/.claude.json":/claude-seed.json:ro)

LIVE_MOUNTS=()
[ -f "$HOME/.claude/CLAUDE.md" ] && LIVE_MOUNTS+=(-v "$HOME/.claude/CLAUDE.md":/root/.claude/CLAUDE.md:ro)
[ -d "$HOME/.claude/skills" ]    && LIVE_MOUNTS+=(-v "$HOME/.claude/skills":/root/.claude/skills:ro)

[ $# -eq 0 ] && set -- bash

# -t only with a terminal on stdin, so that `claude -p ...` also runs from a
# script or a pipe.
TTY=(-i)
[ -t 0 ] && TTY=(-it)

# "${arr[@]+"${arr[@]}"}": empty arrays abort under `set -u` in the bash 3.2
# that macOS ships.
exec docker run --rm "${TTY[@]}" \
    -w "$WORKDIR" \
    -v "$REPO_DIR":"/$REPO_NAME" \
    ${PROJECT_MOUNTS[@]+"${PROJECT_MOUNTS[@]}"} \
    ${FS_MOUNTS[@]+"${FS_MOUNTS[@]}"} \
    -v "$CONFIG_VOLUME":/root/.claude \
    "${SEED_MOUNTS[@]}" \
    ${LIVE_MOUNTS[@]+"${LIVE_MOUNTS[@]}"} \
    -v "$CLI_VOLUME":/opt/npm-global \
    -e CLAUDE_UPDATE="$UPDATE" \
    -e ONE_CLAUDE_PROJECT="$PROJECT_NAME" \
    -e TERM="${TERM:-xterm-256color}" \
    "$IMAGE" "$@"
