# Demo environment for docs/assets/demo.gif. record.sh builds it from a copy of
# the tracked source, pre-warms dependencies, resets managed files, renders
# /demo.tape from demo.tape.tmpl, and records an interactive bootstrap install.
FROM ghcr.io/charmbracelet/vhs:v0.12.1
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git sudo unzip zsh \
 && rm -rf /var/lib/apt/lists/*

RUN mkdir -p /root/.local/bin && sh -c "$(curl -fsLS https://get.chezmoi.io)" -- -b /root/.local/bin
ENV PATH=/root/.local/bin:$PATH

COPY src/ /opt/oh-my-devenv.git/
# Render the recording in the project font, pinned by the desktop font manifest.
RUN bash -euo pipefail -c '\
    cd /opt/oh-my-devenv.git; \
    source bootstrap/scripts/common.sh; \
    source bootstrap/scripts/desktop-font.sh; \
    desktop_font_manifest_load bootstrap/manifests/desktop/maple-mono-nf-cn.env; \
    curl -fsSL -o /tmp/maple.zip "$MAPLE_MONO_URL"; \
    printf "%s  /tmp/maple.zip\n" "$MAPLE_MONO_SHA256" | sha256sum -c -; \
    mkdir -p /usr/share/fonts/truetype/maple; \
    unzip -q -j /tmp/maple.zip "*.ttf" -d /usr/share/fonts/truetype/maple; \
    rm /tmp/maple.zip; \
    fc-cache -f'

RUN git -C /opt/oh-my-devenv.git init -q -b stable \
 && git -C /opt/oh-my-devenv.git add -A \
 && git -C /opt/oh-my-devenv.git -c user.name=Demo -c user.email=demo@example.com \
      commit -qm "Demo snapshot" \
 && git config --system url."file:///opt/oh-my-devenv.git".insteadOf \
      "https://github.com/kangmingxuan/oh-my-devenv.git"

# install.sh verifies the checkout with `git remote get-url origin`, which
# expands url.<base>.insteadOf. Return the raw configured remote URL here so
# the local snapshot passes checkout verification inside the demo container.
RUN printf '%s\n' \
      '#!/bin/sh' \
      'if [ "${1-}" = "-C" ] && [ "${2-}" = "/root/.local/share/chezmoi" ] && [ "${3-}" = "remote" ] && [ "${4-}" = "get-url" ] && [ "${5-}" = "origin" ] && [ "$#" -eq 5 ]; then' \
      '  exec /usr/bin/git -C "$2" config --get remote.origin.url' \
      'fi' \
      'exec /usr/bin/git "$@"' \
      >/usr/local/bin/git \
 && chmod +x /usr/local/bin/git

# Pre-warm packages and toolchains using the repository's default prompt answers,
# then uninstall and clear chezmoi state so the recorded bootstrap install starts
# clean and finishes quickly.
RUN chezmoi --source=/opt/oh-my-devenv.git init --no-tty --promptDefaults \
      --promptString "Git author name=Demo User,Git author email address=demo@example.com" \
      </dev/null \
 && CI=true chezmoi --source=/opt/oh-my-devenv.git apply \
 && bash /opt/oh-my-devenv.git/bootstrap/scripts/uninstall.sh --confirm --no-backup \
 && rm -rf /root/.config/chezmoi /root/.local/share/chezmoi \
 && printf '%s\n' '# Existing shell configuration' >/root/.zshrc

RUN chezmoi --source=/opt/oh-my-devenv.git execute-template \
      --file /opt/oh-my-devenv.git/docs/assets/demo/demo.tape.tmpl >/demo.tape

WORKDIR /root
