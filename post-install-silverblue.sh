#!/usr/bin/env bash
# ==============================================================================
# Pós-instalação para Fedora Silverblue
# ==============================================================================
# Estratégia para sistema imutável (Silverblue):
#   1. Host (rpm-ostree)  : Apenas o que precisa rodar no host/kernel/login
#                           (distrobox, docker-ce, tailscale, zsh, git,
#                            ulauncher, wmctrl, dbus-tools).
#   2. Distrobox (Fedora) : Tudo que é possível via container + distrobox-export
#                           (texstudio + TeX Live/biber/latexmk, brave-browser,
#                            flameshot, vlc, onlyoffice-desktopeditors, tmux,
#                            vim, zsh, bubblewrap, wl-clipboard, xclip).
#   3. Flatpak (Flathub)  : Apps proprietários/sem RPM oficial estável no Fedora
#                           (anki, obsidian, spotify, zen-browser).
#   4. Binários do usuário (~/.local/bin, compartilhado entre host e Distrobox):
#                           antigravity CLI (agy), ai-memory, ai-jail, shim pbcopy.
#
# Execução em 2 fases (idempotente):
#   - Na 1ª execução: configura Flathub, repo do Docker e instala pacotes no
#     host via rpm-ostree, solicitando reboot ao final se houver deployment novo.
#   - Na 2ª execução (após reboot): ativa o Docker, cria/configura o Distrobox,
#     instala Flatpaks, Zsh/Oh My Zsh/P10k, Tmux/TPM, agy, ai-memory e ai-jail.
# ==============================================================================

set -euo pipefail

# --- Configurações ajustáveis -------------------------------------------------
DISTROBOX_NAME="${DISTROBOX_NAME:-devbox}"
DISTROBOX_IMAGE="${DISTROBOX_IMAGE:-registry.fedoraproject.org/fedora:latest}"
# Use "texlive-scheme-medium" (rápido, ~1.5GB) ou "texlive-scheme-full" (~5GB)
TEXLIVE_SCHEME="${TEXLIVE_SCHEME:-texlive-scheme-medium}"

# Apps base do host a remover via rpm-ostree override remove (ex.: Firefox substituído pelo Brave)
REMOVE_HOST_RPMS=(
    firefox
    firefox-langpacks
    gnome-tour
    yelp
    malcontent-control
)

# Flatpaks pré-instalados do Fedora a remover (libera espaço junto com flatpak uninstall --unused)
REMOVE_FLATPAKS=(
    org.gnome.Tour
    org.gnome.Connections
    org.gnome.Contacts
    org.gnome.Maps
    org.gnome.Weather
    org.mozilla.firefox
    org.fedoraproject.MediaWriter
    org.gnome.clocks
    org.gnome.Characters
    org.gnome.Snapshot
    org.gnome.Extensions
    org.gnome.Logs
    org.gnome.SoundRecorder
    org.gnome.font-viewer
    org.gnome.Calendar
    org.gnome.TextEditor
    org.gnome.Loupe
    org.gnome.Papers
    org.gnome.Evince
)

TMUX_CONF_URL="https://raw.githubusercontent.com/LRittes/Cursos/main/Tmux/.tmux.conf"
ZSH_GUIDE_URL="https://raw.githubusercontent.com/LRittes/Cursos/main/zsh-instalacao-e-configuracao.md"
BRAVE_REPO_URL="https://brave-browser-rpm-release.s3.brave.com/brave-browser.repo"
DOCKER_REPO_URL="https://download.docker.com/linux/fedora/docker-ce.repo"
TAILSCALE_REPO_URL="https://pkgs.tailscale.com/stable/fedora/tailscale.repo"
ONLYOFFICE_RPM_URL="https://github.com/ONLYOFFICE/DesktopEditors/releases/latest/download/onlyoffice-desktopeditors.x86_64.rpm"
ANTIGRAVITY_CLI_URL="https://antigravity.google/cli/install.sh"
AI_MEMORY_INSTALL_URL="https://github.com/akitaonrails/ai-memory/releases/latest/download/install.sh"

# --- Helpers de log -----------------------------------------------------------
info()  { printf '\n\033[1;34m[INFO]\033[0m %s\n' "$*"; }
ok()    { printf '\033[1;32m[OK]\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33m[AVISO]\033[0m %s\n' "$*"; }
error() { printf '\033[1;31m[ERRO]\033[0m %s\n' "$*" >&2; }

ensure_local_bin() {
    mkdir -p "$HOME/.local/bin"
    case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) export PATH="$HOME/.local/bin:$PATH" ;;
    esac
}

# --- Validação de ambiente ----------------------------------------------------
if [[ "${EUID}" -eq 0 ]]; then
    error "Execute este script como seu usuário normal (não com sudo). Ele pedirá senha quando necessário."
    exit 1
fi

if ! command -v rpm-ostree >/dev/null 2>&1; then
    warn "rpm-ostree não encontrado. Este script foi projetado para Fedora Silverblue."
fi

ensure_local_bin

# Executa subcomando do rpm-ostree cancelando 'refresh-md' do GNOME Software se estiver travando o lock
run_rpm_ostree() {
    if rpm-ostree status 2>/dev/null | grep -qi 'Transaction:.*refresh-md'; then
        warn "Transação 'refresh-md' em andamento; cancelando antes de continuar..."
        pkill -TERM gnome-software 2>/dev/null || true
        sudo rpm-ostree cancel || true
        sleep 1
    fi

    if ! sudo rpm-ostree "$@"; then
        warn "Nova tentativa no rpm-ostree após cancelar possível transação em segundo plano..."
        pkill -TERM gnome-software 2>/dev/null || true
        sudo rpm-ostree cancel || true
        sleep 2
        sudo rpm-ostree "$@"
    fi
}

# ==============================================================================
# FASE 1: Host (Flathub + repositórios + rpm-ostree)
# ==============================================================================
phase1_host() {
    info "=== FASE 1: Configurando host Fedora Silverblue (rpm-ostree & Flathub) ==="

    # Habilita Flathub
    if command -v flatpak >/dev/null 2>&1; then
        flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
        ok "Flathub habilitado."
    fi

    # Repositório oficial Docker CE para Fedora
    if [[ ! -f /etc/yum.repos.d/docker-ce.repo ]]; then
        info "Adicionando repositório docker-ce..."
        sudo curl -fsSLo /etc/yum.repos.d/docker-ce.repo "$DOCKER_REPO_URL"
    fi

    # Repositório oficial Tailscale para Fedora
    if [[ ! -f /etc/yum.repos.d/tailscale.repo ]]; then
        info "Adicionando repositório tailscale..."
        sudo curl -fsSLo /etc/yum.repos.d/tailscale.repo "$TAILSCALE_REPO_URL"
    fi

    local needs_reboot=0

    # Remove pacotes inúteis da imagem base (se presentes)
    local to_remove=()
    local pkg
    for pkg in "${REMOVE_HOST_RPMS[@]}"; do
        if rpm -q "$pkg" >/dev/null 2>&1; then
            to_remove+=("$pkg")
        fi
    done

    if [[ ${#to_remove[@]} -gt 0 ]]; then
        info "Removendo pacotes desnecessários da imagem base: ${to_remove[*]}"
        run_rpm_ostree override remove "${to_remove[@]}"
        needs_reboot=1
    fi

    # Pacotes que precisam ficar na camada do host
    local host_pkgs=(
        distrobox
        zsh
        git
        ulauncher
        wmctrl
        dbus-tools
        tailscale
        docker-ce
        docker-ce-cli
        containerd.io
        docker-buildx-plugin
        docker-compose-plugin
    )

    local missing_pkgs=()
    for pkg in "${host_pkgs[@]}"; do
        if ! rpm -q "$pkg" >/dev/null 2>&1; then
            missing_pkgs+=("$pkg")
        fi
    done

    if [[ ${#missing_pkgs[@]} -gt 0 ]]; then
        info "Instalando pacotes no host via rpm-ostree: ${missing_pkgs[*]}"
        run_rpm_ostree install --idempotent "${missing_pkgs[@]}"
        needs_reboot=1
    fi

    if [[ "$needs_reboot" -eq 1 ]]; then
        echo ""
        warn "Alterações aplicadas no próximo deployment do rpm-ostree."
        warn "Reinicie o sistema e execute este script novamente para concluir a Fase 2:"
        echo "  systemctl reboot"
        exit 0
    else
        ok "Camada base do host já está configurada."
    fi
}

# ==============================================================================
# FASE 2: Docker, Distrobox, Flatpaks, Zsh, Tmux, Antigravity, ai-memory, ai-jail
# ==============================================================================
configure_docker() {
    info "Configurando serviço Docker e grupo do usuário..."

    # Em sistemas OSTree, alguns grupos vêm em /usr/lib/group antes de existir em /etc/group
    if ! grep -q '^docker:' /etc/group; then
        if grep -q '^docker:' /usr/lib/group 2>/dev/null; then
            grep '^docker:' /usr/lib/group | sudo tee -a /etc/group >/dev/null
        else
            sudo groupadd -f docker
        fi
    fi

    sudo systemctl enable --now docker
    if ! id -nG "$USER" | grep -qw docker; then
        sudo usermod -aG docker "$USER"
        warn "Usuário '$USER' adicionado ao grupo 'docker' (terá efeito total após novo login)."
    fi
    ok "Docker ativo."
}

configure_tailscale() {
    info "Habilitando serviço Tailscale (tailscaled)..."
    sudo systemctl enable --now tailscaled
    ok "Tailscale ativo (autentique depois com 'sudo tailscale up')."
}

setup_distrobox() {
    info "=== Configurando Distrobox ($DISTROBOX_NAME) ==="

    if ! distrobox list --no-color | awk -F'|' 'NR>1 {gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | grep -Fxq "$DISTROBOX_NAME"; then
        info "Criando container Distrobox '$DISTROBOX_NAME' ($DISTROBOX_IMAGE)..."
        distrobox create --name "$DISTROBOX_NAME" --image "$DISTROBOX_IMAGE" --yes
    else
        ok "Container '$DISTROBOX_NAME' já existe."
    fi

    info "Instalando aplicativos e dependências dentro do Distrobox..."
    distrobox enter "$DISTROBOX_NAME" -- bash -euo pipefail -c "
        FEDORA_VER=\$(rpm -E %fedora)

        # RPM Fusion Free (para VLC e codecs multimídia)
        if ! rpm -q rpmfusion-free-release >/dev/null 2>&1; then
            sudo dnf install -y \"https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-\${FEDORA_VER}.noarch.rpm\"
        fi

        # Repositório oficial do Brave
        if [[ ! -f /etc/yum.repos.d/brave-browser.repo ]]; then
            sudo curl -fsSLo /etc/yum.repos.d/brave-browser.repo '$BRAVE_REPO_URL'
        fi

        sudo dnf update -y

        # 1) Pacotes principais (sem TeX Live ainda, para isolar eventuais triggers do texlive no fc45)
        sudo dnf install -y \
            brave-browser \
            flameshot \
            vlc \
            tmux \
            vim \
            zsh \
            git \
            curl \
            bubblewrap \
            wl-clipboard \
            xclip \
            python3-pip \
            python3-psutil \
            python3-devel \
            gcc

        # 2) TeXstudio + TeX Live + biber + latexmk
        # Instala base do TeX Live primeiro; se algum trigger RPM (%transfiletriggerin) falhar
        # no Fedora 45 por ordem de desempacotamento, instala com noscripts e gera formatos depois.
        tex_pkgs=(
            texstudio
            '$TEXLIVE_SCHEME'
            texlive-babel-portuges
            biber
            latexmk
        )
        if ! sudo dnf install -y texlive-kpathsea texlive-base texlive-texlive-scripts || \
           ! sudo dnf install -y \"\${tex_pkgs[@]}\"; then
            echo '[AVISO] Trigger do TeX Live falhou; instalando com noscripts e regenerando mapas/formatos...'
            sudo dnf install -y --setopt=tsflags=noscripts texlive-kpathsea texlive-base texlive-texlive-scripts \"\${tex_pkgs[@]}\"
            command -v mktexlsr >/dev/null 2>&1 && sudo mktexlsr || true
            command -v generate-fmtutilcnf >/dev/null 2>&1 && sudo generate-fmtutilcnf || true
            command -v updmap-sys >/dev/null 2>&1 && sudo updmap-sys --syncwithtrees || true
            command -v fmtutil-sys >/dev/null 2>&1 && sudo fmtutil-sys --all || true
        fi

        # ONLYOFFICE Desktop Editors (RPM oficial)
        if ! rpm -q onlyoffice-desktopeditors >/dev/null 2>&1; then
            tmp_rpm=\$(mktemp /tmp/onlyoffice-XXXXXX.rpm)
            curl -fsSLo \"\$tmp_rpm\" '$ONLYOFFICE_RPM_URL'
            sudo dnf install -y \"\$tmp_rpm\"
            rm -f \"\$tmp_rpm\"
        fi

        # Exporta apps gráficos e binários do container para o menu/PATH do host
        distrobox-export --app texstudio
        distrobox-export --app brave-browser
        distrobox-export --app flameshot
        distrobox-export --app vlc
        distrobox-export --app onlyoffice-desktopeditors
        for bin_path in \
            /usr/bin/flameshot \
            /usr/bin/tmux \
            /usr/bin/vim \
            /usr/bin/brave-browser \
            /usr/bin/vlc \
            /usr/bin/texstudio \
            /usr/bin/desktopeditors
        do
            if [[ -x \"\$bin_path\" ]]; then
                distrobox-export --bin \"\$bin_path\" --export-path \"\$HOME/.local/bin\"
            fi
        done
    "
    ok "Apps instalados e exportados via Distrobox '$DISTROBOX_NAME'."
}

install_flatpaks() {
    info "=== Instalando Flatpaks (Anki, Obsidian, Spotify, Zen Browser) ==="
    local flatpak_apps=(
        net.ankiweb.Anki
        md.obsidian.Obsidian
        com.spotify.Client
        app.zen_browser.zen
    )
    flatpak install -y --noninteractive flathub "${flatpak_apps[@]}"
    ok "Flatpaks instalados."
}

install_nerd_fonts() {
    info "Instalando fonte MesloLGS NF (recomendada para Powerlevel10k e Tmux)..."
    local font_dir="$HOME/.local/share/fonts/MesloLGS"
    mkdir -p "$font_dir"
    local base_url="https://github.com/romkatv/powerlevel10k-media/raw/master"
    local fonts=(
        "MesloLGS%20NF%20Regular.ttf:MesloLGS NF Regular.ttf"
        "MesloLGS%20NF%20Bold.ttf:MesloLGS NF Bold.ttf"
        "MesloLGS%20NF%20Italic.ttf:MesloLGS NF Italic.ttf"
        "MesloLGS%20NF%20Bold%20Italic.ttf:MesloLGS NF Bold Italic.ttf"
    )
    local entry remote local_name
    for entry in "${fonts[@]}"; do
        remote="${entry%%:*}"
        local_name="${entry#*:}"
        if [[ ! -f "$font_dir/$local_name" ]]; then
            curl -fsSLo "$font_dir/$local_name" "$base_url/$remote"
        fi
    done
    command -v fc-cache >/dev/null 2>&1 && fc-cache -f "$HOME/.local/share/fonts" || true
    ok "Fontes instaladas em $font_dir."
}

setup_zsh() {
    info "=== Configurando Zsh, Oh My Zsh, Powerlevel10k e plugins ==="

    # Backup de configurações prévias
    [[ ! -f "$HOME/.zshrc" ]]    || cp "$HOME/.zshrc" "$HOME/.zshrc.backup.$(date +%Y%m%d%H%M%S)"
    [[ ! -f "$HOME/.p10k.zsh" ]] || cp "$HOME/.p10k.zsh" "$HOME/.p10k.zsh.backup.$(date +%Y%m%d%H%M%S)"

    # Oh My Zsh (não-interativo)
    if [[ ! -d "$HOME/.oh-my-zsh" ]]; then
        RUNZSH=no CHSH=no KEEP_ZSHRC=yes \
            sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
    fi

    local zsh_custom="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"
    mkdir -p "$zsh_custom/themes" "$zsh_custom/plugins"

    [[ -d "$zsh_custom/themes/powerlevel10k" ]] || \
        git clone --depth=1 https://github.com/romkatv/powerlevel10k.git "$zsh_custom/themes/powerlevel10k"
    [[ -d "$zsh_custom/plugins/zsh-autosuggestions" ]] || \
        git clone https://github.com/zsh-users/zsh-autosuggestions "$zsh_custom/plugins/zsh-autosuggestions"
    [[ -d "$zsh_custom/plugins/zsh-completions" ]] || \
        git clone https://github.com/zsh-users/zsh-completions "$zsh_custom/plugins/zsh-completions"
    [[ -d "$zsh_custom/plugins/zsh-syntax-highlighting" ]] || \
        git clone https://github.com/zsh-users/zsh-syntax-highlighting "$zsh_custom/plugins/zsh-syntax-highlighting"

    # Extrai ~/.zshrc e ~/.p10k.zsh diretamente do guia Markdown do repositório
    local tmp_md
    tmp_md=$(mktemp /tmp/zsh-guide-XXXXXX.md)
    curl -fsSLo "$tmp_md" "$ZSH_GUIDE_URL"

    python3 - "$tmp_md" "$HOME/.zshrc" "$HOME/.p10k.zsh" <<'PYEOF'
import re
import sys
from pathlib import Path

md_text = Path(sys.argv[1]).read_text(encoding="utf-8")

def extract_block(heading_regex: str) -> str:
    pattern = re.compile(
        heading_regex + r".*?```zsh\n(.*?)\n```",
        re.DOTALL,
    )
    match = pattern.search(md_text)
    if not match:
        raise SystemExit(f"Bloco não encontrado para: {heading_regex}")
    return match.group(1) + "\n"

zshrc_content = extract_block(r"## Arquivo `~/\.zshrc`")
p10k_content = extract_block(r"## Arquivo `~/\.p10k\.zsh`")

# Evita erro caso asdf não esteja instalado ainda na máquina nova
zshrc_content = zshrc_content.replace(
    '. "$HOME/.asdf/asdf.sh"',
    '[[ -f "$HOME/.asdf/asdf.sh" ]] && . "$HOME/.asdf/asdf.sh"',
)

# Garante ~/.local/bin no PATH do Zsh (para agy, ai-memory, ai-jail, tmux/flameshot exportados)
if '.local/bin' not in zshrc_content:
    zshrc_content += '\nexport PATH="$HOME/.local/bin:$PATH"\n'

# Função genérica jail-mem para abrir qualquer agente (codex, agy, claude, etc.) com ai-memory + ai-jail
if 'jail-mem()' not in zshrc_content:
    zshrc_content += '''
# Abre qualquer agente (codex, agy, claude, etc.) com ai-memory e ai-jail
jail-mem() {
    if [[ $# -eq 0 ]]; then
        print -u2 "Uso: jail-mem <agente> [args...] (ex.: jail-mem agy, jail-mem codex, jail-mem claude)"
        return 1
    fi

    local agent="$1"
    shift

    local agent_bin
    agent_bin="$(whence -p "$agent" 2>/dev/null || command -v "$agent")" || {
        print -u2 "jail-mem: executável '$agent' não encontrado no PATH"
        return 1
    }
    agent_bin="$(readlink -f "$agent_bin")" || return 1

    local token="${AI_MEMORY_AUTH_TOKEN:-}"
    if [[ -z "$token" ]]; then
        local candidate
        for candidate in \\
            "$HOME/.config/ai-memory/${agent}-token" \\
            "$HOME/.config/ai-memory/token" \\
            "$HOME/.config/ai-memory/codex-token"
        do
            if [[ -r "$candidate" ]]; then
                token="$(<"$candidate")"
                break
            fi
        done
    fi

    if [[ -n "$token" ]]; then
        AI_MEMORY_AUTH_TOKEN="$token" \\
            ai-memory run --require-server --jail --yolo --executable "$agent_bin" "$agent" "$@"
    else
        ai-memory run --require-server --jail --yolo --executable "$agent_bin" "$agent" "$@"
    fi
}
'''

Path(sys.argv[2]).write_text(zshrc_content, encoding="utf-8")
Path(sys.argv[3]).write_text(p10k_content, encoding="utf-8")
PYEOF
    rm -f "$tmp_md"

    # Define Zsh como shell padrão no Silverblue (usermod funciona onde chsh não existe)
    local zsh_bin
    zsh_bin=$(command -v zsh)
    if ! grep -Fxq "$zsh_bin" /etc/shells 2>/dev/null; then
        echo "$zsh_bin" | sudo tee -a /etc/shells >/dev/null
    fi
    if [[ "$(getent passwd "$USER" | cut -d: -f7)" != "$zsh_bin" ]]; then
        sudo usermod --shell "$zsh_bin" "$USER"
        ok "Shell padrão alterado para $zsh_bin (efetivo após logout/login)."
    fi

    # Garante que o usuário dentro do Distrobox também use Zsh como shell padrão
    if distrobox list --no-color | awk -F'|' 'NR>1 {gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | grep -Fxq "$DISTROBOX_NAME"; then
        distrobox enter "$DISTROBOX_NAME" -- sudo usermod --shell /usr/bin/zsh "$USER" >/dev/null 2>&1 || true
    fi
    ok "Zsh configurado."
}

setup_tmux() {
    info "=== Configurando Tmux e TPM ==="

    [[ ! -f "$HOME/.tmux.conf" ]] || cp "$HOME/.tmux.conf" "$HOME/.tmux.conf.backup.$(date +%Y%m%d%H%M%S)"
    curl -fsSLo "$HOME/.tmux.conf" "$TMUX_CONF_URL"

    # Ajustes para Fedora/Distrobox e tmux 3.8+:
    # - Garante que o tmux sempre abra em Zsh (mesmo dentro do container ou antes de relogar)
    # - Corrige alinhamento do status-right no tmux 3.8 via status-format[0] explícito
    python3 - "$HOME/.tmux.conf" <<'PYEOF'
import sys
from pathlib import Path

conf_path = Path(sys.argv[1])
text = conf_path.read_text(encoding="utf-8")

extra = (
    "\n# Silverblue / Distrobox: força Zsh, evita truncamento e corrige alinhamento no tmux 3.8\n"
    "set -g default-shell /usr/bin/zsh\n"
    "set -g status-right-length 100\n"
    "set -g status-format[0] '#[align=left]#{T;=/#{status-left-length}:status-left}#{W:#[range=window|#{window_index}]#{T:window-status-format}#[norange],#[range=window|#{window_index}]#{T:window-status-current-format}#[norange]}#[align=right]#{T;=/#{status-right-length}:status-right}'\n"
)

tpm_line = "run '~/.tmux/plugins/tpm/tpm'"
if "default-shell /usr/bin/zsh" not in text:
    if tpm_line in text:
        text = text.replace(tpm_line, extra + "\n" + tpm_line)
    else:
        text += extra

conf_path.write_text(text, encoding="utf-8")
PYEOF

    # TPM (Tmux Plugin Manager)
    if [[ ! -d "$HOME/.tmux/plugins/tpm" ]]; then
        git clone https://github.com/tmux-plugins/tpm "$HOME/.tmux/plugins/tpm"
    fi

    # Instala os plugins listados no .tmux.conf sem precisar abrir o tmux manualmente
    if [[ -x "$HOME/.tmux/plugins/tpm/bin/install_plugins" ]]; then
        "$HOME/.tmux/plugins/tpm/bin/install_plugins" || warn "Instale os plugins depois dentro do tmux com Ctrl+A I."
    fi

    # Pré-cria (ou corrige) o venv do tmux-cpu-mem-monitor dentro do devbox usando python3-psutil do sistema
    local monitor_dir="$HOME/.tmux/plugins/tmux-cpu-mem-monitor"
    if [[ -d "$monitor_dir" ]]; then
        if ! distrobox enter "$DISTROBOX_NAME" -- "$monitor_dir/venv/bin/python" -c "import psutil" >/dev/null 2>&1; then
            rm -rf "$monitor_dir/venv"
            distrobox enter "$DISTROBOX_NAME" -- python3 -m venv --system-site-packages "$monitor_dir/venv" || true
        fi
    fi

    # Encerra servidor tmux antigo caso exista, para carregar a nova config na próxima abertura
    command -v tmux >/dev/null 2>&1 && tmux kill-server >/dev/null 2>&1 || true

    # O .tmux.conf usa "pbcopy" (padrão macOS); cria shim compatível com Wayland/X11
    if ! command -v pbcopy >/dev/null 2>&1; then
        cat > "$HOME/.local/bin/pbcopy" <<'EOF'
#!/usr/bin/env bash
if [[ -n "${WAYLAND_DISPLAY:-}" ]] && command -v wl-copy >/dev/null 2>&1; then
    exec wl-copy "$@"
elif command -v xclip >/dev/null 2>&1; then
    exec xclip -selection clipboard "$@"
fi
exec cat >/dev/null
EOF
        chmod +x "$HOME/.local/bin/pbcopy"
    fi

    ok "Tmux configurado."
}

install_ai_tools() {
    info "=== Instalando Antigravity CLI (agy), ai-memory e ai-jail ==="

    # 1. Google Antigravity CLI (agy)
    if ! command -v agy >/dev/null 2>&1; then
        curl -fsSL "$ANTIGRAVITY_CLI_URL" | bash
    else
        ok "Antigravity CLI (agy) já instalado."
    fi

    # 2. ai-memory (Fabio Akita)
    if ! command -v ai-memory >/dev/null 2>&1; then
        curl -fsSL "$AI_MEMORY_INSTALL_URL" | sh
    else
        ok "ai-memory já instalado."
    fi

    # 3. ai-jail (Fabio Akita) - binário pré-compilado + bubblewrap já disponível
    if ! command -v ai-jail >/dev/null 2>&1; then
        local arch asset_url tmp_dir
        case "$(uname -m)" in
            x86_64)  asset_url="https://github.com/akitaonrails/ai-jail/releases/latest/download/ai-jail-linux-x86_64.tar.gz" ;;
            aarch64) asset_url="https://github.com/akitaonrails/ai-jail/releases/latest/download/ai-jail-linux-aarch64.tar.gz" ;;
            *)
                error "Arquitetura não suportada para binário pré-compilado do ai-jail: $(uname -m)"
                return 1
                ;;
        esac
        tmp_dir=$(mktemp -d /tmp/ai-jail-XXXXXX)
        curl -fsSL "$asset_url" | tar -xz -C "$tmp_dir"
        install -Dm755 "$tmp_dir/ai-jail" "$HOME/.local/bin/ai-jail"
        rm -rf "$tmp_dir"
    else
        ok "ai-jail já instalado."
    fi

    # 4. uv / uvx + MCP do markitdown no Antigravity (agy)
    if ! command -v uvx >/dev/null 2>&1; then
        curl -fsSL https://astral.sh/uv/install.sh | env UV_NO_MODIFY_PATH=1 sh
    else
        ok "uv / uvx já instalado."
    fi

    local agy_bin uvx_bin
    agy_bin=$(command -v agy || echo "$HOME/.local/bin/agy")
    uvx_bin=$(command -v uvx || echo "$HOME/.local/bin/uvx")
    if [[ -x "$agy_bin" && -x "$uvx_bin" ]]; then
        if "$agy_bin" mcp add markitdown "$uvx_bin" markitdown-mcp >/dev/null 2>&1; then
            ok "MCP 'markitdown' configurado no agy ($uvx_bin markitdown-mcp)."
        else
            warn "Não foi possível registrar o MCP 'markitdown' no agy agora (ex.: CPU virtual sem pclmul). Rode depois: $agy_bin mcp add markitdown $uvx_bin markitdown-mcp"
        fi
    fi

    # 5. Configuração global do ~/.ai-jail (compatível com agy + codex via jail-mem)
    # - Mapeia binários e diretórios de estado/credenciais do agy e codex
    # - Desativa a status bar e habilita terminal_passthrough para não quebrar TUIs
    # - Força armazenamento de token do agy em arquivo (sem depender do GNOME Keyring no sandbox)
    python3 - "$HOME/.ai-jail" <<'PYEOF'
import sys
from pathlib import Path

cfg_path = Path(sys.argv[1])
required_rw = ["~/.codex", "~/.gemini", "~/.config/antigravity"]
required_ro = ["~/.local/bin/codex", "~/.local/bin/agy"]
required_env = ["AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1"]

def format_value(val):
    if isinstance(val, bool):
        return "true" if val else "false"
    if isinstance(val, str):
        escaped = val.replace("\\", "\\\\").replace('"', '\\"')
        return f'"{escaped}"'
    if isinstance(val, list):
        if not val:
            return "[]"
        if len(val) == 1:
            return f"[{format_value(val[0])}]"
        items = "\n".join(f"    {format_value(item)}," for item in val)
        return f"[\n{items}\n]"
    return repr(val)

data = {}
if cfg_path.exists():
    raw_text = cfg_path.read_text(encoding="utf-8")
    try:
        import tomllib
        data = tomllib.loads(raw_text)
    except ImportError:
        import ast
        buf = ""
        for raw_line in raw_text.splitlines():
            line = raw_line.split("#", 1)[0].strip()
            if not line:
                continue
            buf = f"{buf} {line}".strip() if buf else line
            if "=" not in buf:
                buf = ""
                continue
            k, v = [part.strip() for part in buf.split("=", 1)]
            if v.startswith("[") and not v.endswith("]"):
                continue
            if v == "true":
                data[k] = True
            elif v == "false":
                data[k] = False
            else:
                try:
                    data[k] = ast.literal_eval(v)
                except Exception:
                    pass
            buf = ""

def merge_list(key, additions):
    current = list(data.get(key, []))
    for item in additions:
        if item not in current:
            current.append(item)
    data[key] = current

merge_list("rw_maps", required_rw)
merge_list("ro_maps", required_ro)
data["no_status_bar"] = True
data["terminal_passthrough"] = True
merge_list("env_pass", required_env)

lines = [
    "# ai-jail sandbox configuration",
    "# https://github.com/akitaonrails/ai-jail",
    "# Edit freely. Regenerate with: ai-jail --clean --init",
    "",
]
for k, v in data.items():
    lines.append(f"{k} = {format_value(v)}")

cfg_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
PYEOF

    ok "Ferramentas de IA instaladas em ~/.local/bin."
}

setup_ulauncher() {
    info "=== Configurando Ulauncher (serviço systemd + atalho Ctrl+Alt+Space no GNOME) ==="

    # Remove autostart duplicado e encerra instância manual antes de subir pelo systemd
    rm -f "$HOME/.config/autostart/ulauncher.desktop"
    if ! systemctl --user is-active --quiet ulauncher; then
        pkill -f '/usr/bin/ulauncher' 2>/dev/null || true
        sleep 0.5
    fi

    # Habilita o serviço systemd do usuário (evita que o processo morra em definitivo ao fechar a janela)
    if systemctl --user enable --now ulauncher >/dev/null 2>&1; then
        ok "Serviço systemd do usuário 'ulauncher.service' habilitado e iniciado."
    else
        systemctl --user enable ulauncher || warn "Não foi possível habilitar ulauncher.service automaticamente."
    fi

    # Garante hotkey Ctrl+Alt+Space também nas configurações do Ulauncher
    mkdir -p "$HOME/.config/ulauncher"
    python3 - "$HOME/.config/ulauncher/settings.json" <<'PYEOF'
import json
import sys
from pathlib import Path

cfg_path = Path(sys.argv[1])
data = {}
if cfg_path.exists():
    try:
        data = json.loads(cfg_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError:
        data = {}

data["hotkey-show-app"] = "<Primary><Alt>space"
cfg_path.write_text(json.dumps(data, indent=4) + "\n", encoding="utf-8")
PYEOF

    # Adiciona o shortcut 'fla' (Screenshot Flameshot) em ~/.config/ulauncher/shortcuts.json
    python3 - "$HOME/.config/ulauncher/shortcuts.json" <<'PYEOF'
import json
import sys
import time
import uuid
from pathlib import Path

sc_path = Path(sys.argv[1])
now = time.time()

if sc_path.exists():
    try:
        shortcuts = json.loads(sc_path.read_text(encoding="utf-8"))
        if not isinstance(shortcuts, dict):
            shortcuts = {}
    except json.JSONDecodeError:
        shortcuts = {}
else:
    # Mantém os 3 shortcuts padrão do Ulauncher caso o arquivo ainda não exista
    shortcuts = {}
    for name, kw, cmd, icon in [
        ("Google Search", "g", "https://google.com/search?q=%s", "/usr/share/ulauncher/media/google-search-icon.png"),
        ("Stack Overflow", "so", "https://stackoverflow.com/search?q=%s", "/usr/share/ulauncher/media/stackoverflow-icon.svg"),
        ("Wikipedia", "wiki", "https://en.wikipedia.org/wiki/%s", "/usr/share/ulauncher/media/wikipedia-icon.png"),
    ]:
        sid = str(uuid.uuid4())
        shortcuts[sid] = {
            "id": sid,
            "name": name,
            "keyword": kw,
            "cmd": cmd,
            "icon": icon,
            "is_default_search": True,
            "run_without_argument": False,
            "added": now,
        }

fla_cmd = '#!/usr/bin/env bash\n\nexport PATH="$HOME/.local/bin:$PATH"\nflameshot gui'
existing_id = next((k for k, v in shortcuts.items() if isinstance(v, dict) and v.get("keyword") == "fla"), None)
sid = existing_id or str(uuid.uuid4())

shortcuts[sid] = {
    "id": sid,
    "name": "Screenshot Flameshot",
    "keyword": "fla",
    "cmd": fla_cmd,
    "icon": None,
    "is_default_search": False,
    "run_without_argument": True,
    "added": shortcuts.get(sid, {}).get("added", now),
}

sc_path.write_text(json.dumps(shortcuts, indent=4) + "\n", encoding="utf-8")
PYEOF

    # Reinicia o serviço para recarregar settings.json e shortcuts.json caso já esteja rodando
    systemctl --user restart ulauncher >/dev/null 2>&1 || true

    # Wrapper em ~/.local/bin usando busctl (nativo do Fedora/systemd) caso dbus-send falte
    local toggle_cmd="$HOME/.local/bin/ulauncher-toggle"
    cat > "$toggle_cmd" <<'EOF'
#!/usr/bin/env bash
if command -v dbus-send >/dev/null 2>&1; then
    dbus-send --session --print-reply --dest=net.launchpad.ulauncher /net/launchpad/ulauncher net.launchpad.ulauncher.toggle_window >/dev/null
else
    busctl --user call net.launchpad.ulauncher /net/launchpad/ulauncher net.launchpad.ulauncher toggle_window >/dev/null
fi
sleep 0.03
command -v wmctrl >/dev/null 2>&1 && wmctrl -a "Ulauncher - Application Launcher" || true
EOF
    chmod +x "$toggle_cmd"

    # Configura atalho personalizado no GNOME (essencial no Wayland) apontando para o wrapper
    if command -v gsettings >/dev/null 2>&1 && gsettings writable org.gnome.settings-daemon.plugins.media-keys custom-keybindings >/dev/null 2>&1; then
        local base_path="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings"
        local current_list slot new_list
        current_list=$(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings)

        readarray -t slot_info < <(python3 - "$current_list" "$base_path" <<'PYEOF'
import ast
import subprocess
import sys

raw = sys.argv[1].strip()
base = sys.argv[2]
items = [] if raw.startswith("@as ") else list(ast.literal_eval(raw))

# Reutiliza slot existente do Ulauncher, se houver; senão escolhe custom0/, custom1/, ...
chosen = None
for item in items:
    schema = f"org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:{item}"
    name = subprocess.run(["gsettings", "get", schema, "name"], capture_output=True, text=True).stdout.strip()
    if name in ("'Ulauncher'", '"Ulauncher"'):
        chosen = item
        break

if not chosen:
    idx = 0
    while f"{base}/custom{idx}/" in items:
        idx += 1
    chosen = f"{base}/custom{idx}/"
    items.append(chosen)

print(chosen)
print(repr(items))
PYEOF
)
        slot="${slot_info[0]}"
        new_list="${slot_info[1]}"

        # Define as propriedades do slot antes de registrá-lo no array para o gsd-media-keys carregar já completo
        gsettings set "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${slot}" name "Ulauncher"
        gsettings set "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${slot}" command "$toggle_cmd"
        gsettings set "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${slot}" binding "<Primary><Alt>space"
        gsettings set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "$new_list"
        ok "Atalho do GNOME configurado ($slot): Ctrl+Alt+Space -> $toggle_cmd."
    else
        warn "Sessão GNOME/dconf não detectada agora; configure manualmente em Configurações > Teclado > Atalhos Personalizados: comando '$toggle_cmd' com Ctrl+Alt+Space."
    fi
}

cleanup_system() {
    info "=== Removendo apps pré-instalados desnecessários e libs/caches sem uso ==="

    # Remove Flatpaks padrão indesejados (se instalados)
    if command -v flatpak >/dev/null 2>&1; then
        local app
        for app in "${REMOVE_FLATPAKS[@]}"; do
            if flatpak info "$app" >/dev/null 2>&1; then
                info "Removendo Flatpak: $app"
                flatpak uninstall -y --noninteractive "$app" || warn "Falha ao remover $app."
            fi
        done

        # Remove runtimes/libs Flatpak órfãos
        flatpak uninstall --unused -y --noninteractive || true
    fi

    # Limpa dependências órfãs e cache do DNF dentro do Distrobox
    if distrobox list --no-color | awk -F'|' 'NR>1 {gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' | grep -Fxq "$DISTROBOX_NAME"; then
        distrobox enter "$DISTROBOX_NAME" -- bash -c "sudo dnf autoremove -y && sudo dnf clean all" || true
    fi

    # Limpa caches de metadados do rpm-ostree (preservando deployment de rollback) e logs antigos
    sudo rpm-ostree cleanup -m >/dev/null 2>&1 || true
    sudo journalctl --vacuum-time=7d >/dev/null 2>&1 || true

    ok "Limpeza de apps e libs órfãs concluída."
}

# ==============================================================================
# Execução principal
# ==============================================================================
phase1_host
configure_docker
configure_tailscale
setup_distrobox
install_flatpaks
install_nerd_fonts
setup_zsh
setup_tmux
install_ai_tools
setup_ulauncher
cleanup_system

echo ""
ok "=== Pós-instalação concluída! ==="
cat <<'EOM'
Próximos passos manuais recomendados:
  1. Faça logout/login para aplicar o shell Zsh, o grupo 'docker' e o serviço do Ulauncher.
  2. Autentique o Antigravity CLI (salvando o token em arquivo para uso no jail-mem) rodando:
       AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1 agy
  3. Configure o ai-memory rodando:
       ai-memory setup
  4. Para o Flameshot no GNOME (Wayland), configure um atalho personalizado em:
       Configurações > Teclado > Atalhos Personalizados
     - Flameshot : comando "flameshot gui" (ex: PrintScreen)
  5. Para ocultar o Ulauncher sem encerrar, use Esc (e Ctrl+Alt+Space para abrir/alternar).
  6. No terminal, selecione a fonte "MesloLGS NF" para exibir os ícones do P10k e Tmux.
  7. Conecte sua máquina ao Tailscale rodando:
       sudo tailscale up
EOM
