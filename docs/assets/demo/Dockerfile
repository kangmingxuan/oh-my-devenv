# Demo environment for docs/assets/demo.gif. record.sh builds it from a copy of
# the tracked source and applies the non-desktop baseline as a new user would.
FROM ghcr.io/charmbracelet/vhs:v0.12.1
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git sudo unzip zsh \
 && rm -rf /var/lib/apt/lists/*

RUN mkdir -p /root/.local/bin && sh -c "$(curl -fsLS get.chezmoi.io)" -- -b /root/.local/bin
ENV PATH=/root/.local/bin:$PATH

COPY src/ /root/.local/share/chezmoi/
# Render the recording in the project font, pinned by the desktop font manifest.
RUN bash -euo pipefail -c '\
    cd /root/.local/share/chezmoi; \
    source bootstrap/scripts/common.sh; \
    source bootstrap/scripts/desktop-font.sh; \
    desktop_font_manifest_load bootstrap/manifests/desktop/maple-mono-nf-cn.env; \
    curl -fsSL -o /tmp/maple.zip "$MAPLE_MONO_URL"; \
    printf "%s  /tmp/maple.zip\n" "$MAPLE_MONO_SHA256" | sha256sum -c -; \
    mkdir -p /usr/share/fonts/truetype/maple; \
    unzip -q -j /tmp/maple.zip "*.ttf" -d /usr/share/fonts/truetype/maple; \
    rm /tmp/maple.zip; \
    fc-cache -f'

RUN git -C /root/.local/share/chezmoi init -q -b main \
 && git -C /root/.local/share/chezmoi add -A \
 && git -C /root/.local/share/chezmoi -c user.name=Demo -c user.email=demo@example.com \
      commit -qm "Demo snapshot"
RUN mkdir -p /root/.config/chezmoi \
 && printf 'name = "Demo User"\nemail = "demo@example.com"\ndesktopBaseline = false\n[stacks]\n' >/tmp/data.toml \
 && chezmoi execute-template '{{ range includeTemplate "known-stacks" . | mustFromJson }}{{ . }} = {{ ne . "agents" }}{{ "\n" }}{{ end }}' >>/tmp/data.toml \
 && chezmoi execute-template --init --override-data-file /tmp/data.toml \
      --file /root/.local/share/chezmoi/.chezmoi.toml.tmpl >/root/.config/chezmoi/chezmoi.toml \
 && CI=true chezmoi apply
WORKDIR /root
