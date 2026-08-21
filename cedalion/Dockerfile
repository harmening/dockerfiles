# syntax=docker/dockerfile:1.7
###############################################################################
# cedalion dev environment + Claude Code CLI
#
# Build:  ./run_claude.sh --build
# Run:    ./run_claude.sh
#
# Layer order matters here: the conda environment is built from
# environment_dev.yml alone, *before* the source tree is copied.  Editing
# cedalion source no longer invalidates the environment layer.
###############################################################################

# environment_dev.yml declares conda-forge as its only channel, so miniforge is
# the matching base: conda-forge by default, no Anaconda ToS question, and it
# ships mamba for a much faster solve.
# Pin this once you see which tag you got:  docker image inspect condaforge/miniforge3
ARG CONDA_IMAGE=condaforge/miniforge3:latest
FROM ${CONDA_IMAGE}

ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    DEBIAN_FRONTEND=noninteractive \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PYTHONDONTWRITEBYTECODE=1

# --- system packages ---------------------------------------------------------
# libgl1 / libxrender1 / libxkbcommon0 / xvfb are for VTK + PyVista offscreen
# rendering.  ripgrep and less are what Claude Code shells out to.
# hadolint ignore=DL3008
RUN apt-get update -q && \
    apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        gnupg \
        less \
        libgl1 \
        libglib2.0-0 \
        libsm6 \
        libxext6 \
        libxi6 \
        libxkbcommon0 \
        libxrender1 \
        openssh-client \
        procps \
        ripgrep \
        vim \
        xvfb \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# --- Node.js 22 LTS ----------------------------------------------------------
# Node 20 left LTS maintenance in 2026.  Claude Code's floor is Node 18.
# hadolint ignore=DL3008
RUN curl -fsSL https://deb.nodesource.com/setup_22.x | bash - && \
    apt-get install -y --no-install-recommends nodejs && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

# --- conda environment -------------------------------------------------------
# Only the spec file is copied, so this layer is cached until deps change.
COPY environment_dev.yml /tmp/environment_dev.yml
RUN (mamba env create -n cedalion -f /tmp/environment_dev.yml \
        || conda env create -n cedalion -f /tmp/environment_dev.yml) && \
    conda clean -afy && \
    find /opt/conda/ -follow -type f -name '*.a' -delete && \
    find /opt/conda/ -follow -type f -name '*.js.map' -delete

# Put the env on PATH so `python`, `pip` and `pytest` resolve without an
# explicit `conda activate`.  This makes `docker exec` and `bash -c` work,
# which `SHELL ["conda", "run", ...]` did not.
ENV CONDA_DEFAULT_ENV=cedalion \
    PATH=/opt/conda/envs/cedalion/bin:$PATH

RUN echo "conda activate cedalion" >> /root/.bashrc

# --- Claude Code CLI ---------------------------------------------------------
# Installed into /opt/npm-global, which run_claude.sh mounts as a named volume.
# That is what makes `claude update` survive `docker run --rm`.
#
# Bump CLAUDE_CACHE_BUST to force a fresh pull at build time:
#   docker build --build-arg CLAUDE_CACHE_BUST=$(date +%s) ...
ENV NPM_CONFIG_PREFIX=/opt/npm-global \
    PATH=/opt/npm-global/bin:$PATH

ARG CLAUDE_CACHE_BUST=0
# hadolint ignore=DL3016
RUN mkdir -p /opt/npm-global && \
    echo "cache-bust: ${CLAUDE_CACHE_BUST}" && \
    npm install -g @anthropic-ai/claude-code@latest && \
    npm cache clean --force

# --- cedalion source ---------------------------------------------------------
# Last, so source edits only rebuild this layer.  At runtime the repo is
# bind-mounted over /cedalion; the editable install points there, so your
# working tree is what gets imported.
COPY . /cedalion
RUN pip install --no-cache-dir -e /cedalion && \
    python -c "import cedalion; print('cedalion', cedalion.__version__)"

# --- entrypoint --------------------------------------------------------------
RUN <<'EOF' cat > /usr/local/bin/entrypoint.sh
#!/usr/bin/env bash
set -euo pipefail

if [ "${CLAUDE_UPDATE:-0}" = "1" ]; then
    echo "updating Claude Code CLI..."
    npm install -g @anthropic-ai/claude-code@latest >/dev/null 2>&1 \
        || echo "  update failed, continuing with the installed version"
fi

printf 'cedalion  python %s | node %s | claude %s\n' \
    "$(python -V 2>&1 | cut -d' ' -f2)" \
    "$(node -v 2>/dev/null || echo '?')" \
    "$(claude --version 2>/dev/null || echo 'NOT FOUND')"

exec "$@"
EOF

RUN chmod +x /usr/local/bin/entrypoint.sh

WORKDIR /cedalion
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["bash"]
