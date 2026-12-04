# VS Code (OpenVSCode Server) image for the Galaxy "VS Code" Interactive Tool
# (tool/interactivetool_vscode.xml).
#
# The stock gitpod/openvscode-server image is only an editor plus a shell: no
# Python, no conda, no cloud tooling. This image adds what a Galaxy user needs to
# do analysis in the IDE and to move data between the workspace, the history and
# (on Terra) the workspace bucket:
#
#   - Python 3.13 from conda-forge with bioblend (Galaxy API), ipykernel (run
#     .ipynb files with the Jupyter extension) and the usual data stack: numpy,
#     pandas, scipy, scikit-learn, matplotlib, seaborn. The base image's own
#     python3 (3.10, Ubuntu 22.04) stays for the Google Cloud CLI only.
#   - micromamba for conda-forge / bioconda packages, and conda-pack to archive
#     an environment so it can be restored in a later session
#   - R from conda-forge with languageserver (R extension), IRkernel (R notebooks
#     with the Jupyter extension) and httpgd (plots in the R extension)
#   - the Google Cloud CLI (gcloud, gsutil). Inside the cluster it authenticates
#     through the GCE metadata server as the VM's service account, which on Terra
#     is the workspace pet service account. No credentials are mounted or copied.
#   - the Python, Jupyter and R extensions, pre-installed from Open VSX
#   - start.sh, which sets up HOME, the workspace README, the server flags, and
#     the galaxy-get / galaxy-put / galaxy-run helpers
#   - batch, which sends a command to Google Cloud Batch and fetches its results
#
# Galaxy runs the pod/container as the Galaxy job uid with the tool command as
# its script, so everything the tool needs at runtime must be world-readable, and
# anything written must go under the job working directory (start.sh points HOME
# there).

ARG OPENVSCODE_VERSION=1.105.1
FROM gitpod/openvscode-server:${OPENVSCODE_VERSION}

USER root
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        apt-transport-https \
        bzip2 \
        ca-certificates \
        curl \
        git-lfs \
        gnupg \
        jq \
        less \
        nano \
        python3 \
        unzip \
    && curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg \
        | gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
        > /etc/apt/sources.list.d/google-cloud-sdk.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends google-cloud-cli \
    && rm -rf /var/lib/apt/lists/*

# micromamba: a single static binary. The environments root for users' own
# environments is set per session by start.sh (MAMBA_ROOT_PREFIX under the job's
# HOME).
RUN curl -fsSL https://micro.mamba.pm/api/micromamba/linux-64/latest \
        | tar -xj -C /usr/local/bin --strip-components=1 bin/micromamba

# Python for the terminal, the helpers and notebooks: a current version from
# conda-forge in a system-wide environment, because the base image (Ubuntu
# 22.04) only has 3.10. jupyter_client provides `jupyter kernelspec`, which
# IRkernel's installspec needs and which the Jupyter extension uses to find
# kernels.
#
# Only the commands linked below go on PATH, in a directory of their own ahead
# of everything else. Putting the environment's whole bin/ there would also
# replace system programs such as openssl and clear with the environment's.
# The kernel is registered under /usr/local as well, so the kernel picker lists
# it by name and a notebook that asks for "python3" gets this Python.
ARG PYTHON_VERSION=3.13
ENV PY_ENV=/opt/conda/envs/py
RUN micromamba create -y -r /opt/conda -n py -c conda-forge "python=${PYTHON_VERSION}" pip \
    && micromamba clean -y -a \
    && ${PY_ENV}/bin/pip install --no-cache-dir bioblend ipykernel jupyter_client \
        numpy pandas scipy scikit-learn matplotlib seaborn \
        conda-pack \
    && mkdir -p /opt/galaxy-vscode/python \
    && for c in python python3 "python${PYTHON_VERSION}" pip pip3 ipython jupyter jupyter-kernelspec conda-pack; do \
        [ -x "${PY_ENV}/bin/$c" ] && ln -s "${PY_ENV}/bin/$c" "/opt/galaxy-vscode/python/$c" || exit 1; \
    done \
    && ${PY_ENV}/bin/python -m ipykernel install --prefix /usr/local --name python3 \
        --display-name "Python ${PYTHON_VERSION}" \
    && chmod -R a+rX /opt/conda /opt/galaxy-vscode
ENV PATH=/opt/galaxy-vscode/python:${PATH}
# The Google Cloud CLI keeps using the system Python it was installed against.
ENV CLOUDSDK_PYTHON=/usr/bin/python3

# R, as binary packages from conda-forge, in a system-wide environment. It goes at
# the END of PATH so that the environment's own python never shadows the one above
# (the Jupyter extension's default interpreter).
ENV R_ENV=/opt/conda/envs/r
RUN micromamba create -y -r /opt/conda -n r -c conda-forge \
        r-base r-languageserver r-irkernel r-httpgd \
    && micromamba clean -y -a \
    && PATH="${PATH}:${R_ENV}/bin" Rscript -e 'IRkernel::installspec(user = FALSE)' \
    && jupyter kernelspec list | grep -q ir \
    && chmod -R a+rX /opt/conda
ENV PATH=${PATH}:${R_ENV}/bin

# Pre-install extensions into a shared, world-writable directory. The pod does not
# run as this image's user, so the directory must be writable by any uid for the
# server to record extension state and for users to add extensions during a
# session (those additions live in the container and vanish with it).
ENV GALAXY_VSCODE_EXTENSIONS=/opt/openvscode-server/extensions
RUN mkdir -p "${GALAXY_VSCODE_EXTENSIONS}" \
    && for ext in ms-python.python ms-toolsai.jupyter REditorSupport.r; do \
        /home/.openvscode-server/bin/openvscode-server \
            --extensions-dir "${GALAXY_VSCODE_EXTENSIONS}" \
            --server-data-dir /tmp/build-server-data \
            --user-data-dir /tmp/build-user-data \
            --install-extension "${ext}" ; \
    done \
    && rm -rf /tmp/build-server-data /tmp/build-user-data \
    && chmod -R a+rwX "${GALAXY_VSCODE_EXTENSIONS}"

# No way to become root inside the container. The base image gives its own user
# (uid 1000) passwordless sudo, and Galaxy runs the container as the Galaxy job
# uid, which is 1000 on many servers: a user would then be root in the container
# and on every volume mounted into it. Remove sudo and clear the setuid and
# setgid bits on everything else (su, mount, passwd and friends), which nothing
# in a session needs.
# SUDO_FORCE_REMOVE: the package refuses to go while root has no password.
RUN SUDO_FORCE_REMOVE=yes apt-get purge -y sudo \
    && rm -rf /etc/sudoers /etc/sudoers.d /var/lib/apt/lists/* \
    && find / -xdev -type f -perm /6000 -exec chmod a-s {} +

# Default editor settings that only count as User settings. In the browser, User
# settings live in the visitor's browser storage, so nothing the session writes
# on the server can set them (start.sh covers the rest through the server's
# Machine settings). The page the server sends does accept a
# "configurationDefaults" block, but the server has no flag for it, so add it to
# the page configuration the server builds. Without this the pre-installed
# extensions update themselves at the start of every session, to versions this
# image was never tested with. The startup editor is here as well: the Machine
# settings reach the browser only after it has already chosen what to open, so
# from there the workspace README would not open on a first visit. The same
# goes for the Chat panel ("Build with agent mode"): set from the Machine
# settings it was still open on a first visit, so it is switched off here. The
# grep fails the build if a new editor version no longer has the text being
# extended.
RUN f=/home/.openvscode-server/out/server-main.js \
    && grep -q 'enableWorkspaceTrust:!this.f.args\["disable-workspace-trust"\]' "$f" \
    && sed -i 's/enableWorkspaceTrust:!this.f.args\["disable-workspace-trust"\]/&,configurationDefaults:{"workbench.startupEditor":"readme","extensions.autoUpdate":false,"extensions.autoCheckUpdates":false,"chat.disableAIFeatures":true,"chat.commandCenter.enabled":false,"workbench.secondarySideBar.defaultVisibility":"hidden"}/' "$f" \
    && grep -q 'configurationDefaults:{"workbench.startupEditor":"readme"' "$f"

# Behind a proxy that sends "X-Forwarded-Port: 443" (or 80) the server tells the
# browser that its address is "host:443", while the extension side names the
# server "host". The two then disagree on the address of every file, and a
# notebook cell runs but never shows a run number or any output ("Notebook not
# found" in the extension host log). Leave a default port out of the address.
RUN f=/home/.openvscode-server/out/server-main.js \
    && grep -q 'u&&(l=a(l,u))' "$f" \
    && sed -i 's/u&&(l=a(l,u))/u\&\&u!=="443"\&\&u!=="80"\&\&(l=a(l,u))/' "$f" \
    && grep -q 'u&&u!=="443"&&u!=="80"&&(l=a(l,u))' "$f"

COPY start.sh /opt/galaxy-vscode/start.sh
COPY bin/ /opt/galaxy-vscode/bin/
RUN chmod -R a+rX /opt/galaxy-vscode

ENV PATH=/opt/galaxy-vscode/bin:${PATH}

# The name this image is published under, so that `batch run` can start Batch
# workers from the same image by default. docker/build.sh passes it.
ARG IMAGE_REF=""
ENV GALAXY_VSCODE_IMAGE=${IMAGE_REF}

# Sanity checks: fail the build rather than the first IT launch.
RUN python3 -c "import bioblend, ipykernel, numpy, pandas, scipy, sklearn, matplotlib, seaborn" \
    && conda-pack --version >/dev/null \
    && batch --help >/dev/null \
    && galaxy-run --help >/dev/null \
    && bucket --help >/dev/null \
    && gcloud --version >/dev/null \
    && micromamba --version >/dev/null \
    && [ "$(command -v python3)" = /opt/galaxy-vscode/python/python3 ] \
    && python3 -c "import sys; assert sys.prefix == '/opt/conda/envs/py', sys.prefix" \
    && jupyter kernelspec list | grep -q python3 \
    && ! command -v sudo >/dev/null \
    && [ -z "$(find / -xdev -type f -perm /6000)" ] \
    && Rscript -e 'library(languageserver); library(IRkernel); library(httpgd)' \
    && /home/.openvscode-server/bin/openvscode-server --extensions-dir "${GALAXY_VSCODE_EXTENSIONS}" --list-extensions | grep -q ms-python.python \
    && /home/.openvscode-server/bin/openvscode-server --extensions-dir "${GALAXY_VSCODE_EXTENSIONS}" --list-extensions | grep -qi reditorsupport.r

USER openvscode-server

# No ENTRYPOINT. Galaxy's Docker runner starts the container as
# `docker run ... <image> /bin/sh tool_script.sh` without --entrypoint, so an
# entrypoint would swallow the tool script (no input links, no EP_PATH) and the
# base image's own entrypoint would append it to the stock server's flags. The
# Kubernetes runner sets command/args explicitly and does not care either way.
# A bare `docker run` with no command still starts the server via CMD; it needs
# EP_PATH set and a writable cwd:
#   docker run -e EP_PATH=/galaxy/its/ep/1/t/ -w /jobdir -v $PWD:/jobdir -p 3000:3000 <image>
ENTRYPOINT []
CMD ["/opt/galaxy-vscode/start.sh"]
