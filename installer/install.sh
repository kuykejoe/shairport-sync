#!/usr/bin/env bash
# =============================================================================
# shairport-sync AP2 Installer for Linux Mint 22+, Ubuntu 24.04+, Debian 12+
# =============================================================================
# Usage:
#   sudo bash install.sh [OPTIONS]
#
# Options:
#   --name NAME       Set the AirPlay receiver name (default: hostname)
#   --output TYPE     Audio output: auto (default), alsa, pulseaudio, pipewire
#   --service MODE    How to run it: auto (default), system, user
#   --user NAME       Desktop user for a user service (default: the sudo user)
#   --help            Show this help message
#
# On a desktop (a sound server such as PipeWire is running for your login),
# "auto" picks the pipewire/pulseaudio backend and a systemd *user* service,
# because a system service cannot reach the desktop's sound server.
# On a headless machine it picks alsa and a system service.
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Colours
# ---------------------------------------------------------------------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }
step()    { echo -e "\n${BOLD}${GREEN}==> $*${NC}"; }

# ---------------------------------------------------------------------------
# Defaults / Argument parsing
# ---------------------------------------------------------------------------
# Resolve script location before any cd commands change the working directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

AIRPLAY_NAME="$(hostname)"
AUDIO_OUTPUT="auto"
SERVICE_MODE="auto"
DESKTOP_USER="${SUDO_USER:-}"
SPS_REPO_URL="https://github.com/kuykejoe/shairport-sync.git"
NQPTP_REPO_URL="https://github.com/mikebrady/nqptp.git"
BUILD_DIR="/tmp/sps-ap2-build"

usage() {
    grep '^#' "$0" | grep -v '#!/' | sed 's/^# \?//'
    exit 0
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --name)    AIRPLAY_NAME="$2"; shift 2 ;;
        --output)  AUDIO_OUTPUT="$2"; shift 2 ;;
        --service) SERVICE_MODE="$2"; shift 2 ;;
        --user)    DESKTOP_USER="$2"; shift 2 ;;
        --help|-h) usage ;;
        *)         error "Unknown option: $1. Run with --help for usage." ;;
    esac
done

# ---------------------------------------------------------------------------
# Guards
# ---------------------------------------------------------------------------
[[ $EUID -ne 0 ]] && error "This script must be run as root or with sudo."

# Detect OS base
if [[ -f /etc/os-release ]]; then
    . /etc/os-release
else
    error "Cannot detect OS. /etc/os-release not found."
fi

# Accept Mint 22.x (noble base), Ubuntu 24.04+ or Debian 12+ (incl. trixie)
OS_MAJOR="${VERSION_ID%%.*}"
OS_MAJOR="${OS_MAJOR:-0}"
if [[ "$ID" == "linuxmint" && "$OS_MAJOR" -ge 22 ]]; then
    DISTRO="mint22"
elif [[ "$ID" == "ubuntu" && "$OS_MAJOR" -ge 24 ]]; then
    DISTRO="ubuntu24"
elif [[ "$ID" == "debian" && ( "$OS_MAJOR" -ge 12 || "${VERSION_CODENAME:-}" =~ ^(trixie|forky|sid)$ ) ]]; then
    DISTRO="debian"
else
    warn "Detected OS: $PRETTY_NAME"
    warn "This installer targets Linux Mint 22+, Ubuntu 24.04+ or Debian 12+."
    read -rp "Continue anyway? [y/N] " yn
    [[ "${yn,,}" == "y" ]] || exit 0
    DISTRO="unknown"
fi

# systemd availability (absent in containers / CI)
if [[ -d /run/systemd/system ]]; then
    HAVE_SYSTEMD=1
else
    HAVE_SYSTEMD=0
    warn "systemd is not running - services will be installed but not enabled or started."
fi

# Validate options
case "$AUDIO_OUTPUT" in
    auto|alsa|pulseaudio|pipewire) ;;
    *) error "Invalid --output value '$AUDIO_OUTPUT'. Choose: auto, alsa, pulseaudio, pipewire" ;;
esac
case "$SERVICE_MODE" in
    auto|system|user) ;;
    *) error "Invalid --service value '$SERVICE_MODE'. Choose: auto, system, user" ;;
esac

# ---------------------------------------------------------------------------
# Detect a desktop sound server for the invoking user
# ---------------------------------------------------------------------------
# A system service runs as the 'shairport-sync' user and cannot reach the
# PipeWire/PulseAudio server of a desktop login. On such systems ALSA's
# "default" device is routed into that server, so the alsa backend fails
# with "output_device_error_2" (ENOENT).
SOUND_SERVER="none"
if [[ -n "$DESKTOP_USER" && "$DESKTOP_USER" != "root" ]] && id "$DESKTOP_USER" &>/dev/null; then
    if pgrep -u "$DESKTOP_USER" -x pipewire-pulse &>/dev/null || pgrep -u "$DESKTOP_USER" -x pipewire &>/dev/null; then
        SOUND_SERVER="pipewire"
    elif pgrep -u "$DESKTOP_USER" -x pulseaudio &>/dev/null; then
        SOUND_SERVER="pulseaudio"
    fi
fi

if [[ "$SERVICE_MODE" == "auto" ]]; then
    if [[ "$SOUND_SERVER" != "none" ]]; then SERVICE_MODE="user"; else SERVICE_MODE="system"; fi
fi

if [[ "$AUDIO_OUTPUT" == "auto" ]]; then
    if [[ "$SERVICE_MODE" == "user" ]]; then
        if [[ "$SOUND_SERVER" == "pulseaudio" ]]; then AUDIO_OUTPUT="pulseaudio"; else AUDIO_OUTPUT="pipewire"; fi
    else
        AUDIO_OUTPUT="alsa"
    fi
fi

if [[ "$SERVICE_MODE" == "user" ]]; then
    [[ -z "$DESKTOP_USER" || "$DESKTOP_USER" == "root" ]] && \
        error "A user service needs a desktop user. Run via sudo from your login, or pass --user NAME."
    id "$DESKTOP_USER" &>/dev/null || error "User '$DESKTOP_USER' does not exist."
    DESKTOP_UID="$(id -u "$DESKTOP_USER")"
    DESKTOP_HOME="$(getent passwd "$DESKTOP_USER" | cut -d: -f6)"
elif [[ "$SOUND_SERVER" != "none" ]]; then
    warn "A $SOUND_SERVER desktop session is running for '$DESKTOP_USER', but --service system was chosen."
    if [[ "$AUDIO_OUTPUT" == "alsa" ]]; then
        warn "The alsa 'default' device will likely be unreachable (output_device_error_2)."
        warn "Set output_device to a hw: device in /etc/shairport-sync.conf, or use --service user."
    else
        warn "A system service usually cannot connect to a desktop user's $SOUND_SERVER server."
    fi
fi

# ---------------------------------------------------------------------------
# Banner
# ---------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}"
echo "  ╔══════════════════════════════════════════════════════╗"
echo "  ║     shairport-sync  ·  AirPlay 2  ·  Installer      ║"
echo "  ║     Target: $(printf '%-42s' "$PRETTY_NAME")║"
echo "  ║     Name:   $(printf '%-42s' "$AIRPLAY_NAME")║"
echo "  ║     Output: $(printf '%-42s' "$AUDIO_OUTPUT")║"
echo "  ║     Service:$(printf '%-42s' " $SERVICE_MODE${DESKTOP_USER:+ ($DESKTOP_USER)}")║"
echo "  ╚══════════════════════════════════════════════════════╝"
echo -e "${NC}"

# ---------------------------------------------------------------------------
# Step 1 – Install build dependencies
# ---------------------------------------------------------------------------
step "1/6  Installing build dependencies"

COMMON_PKGS=(
    build-essential git autoconf automake libtool pkg-config
    libpopt-dev libconfig-dev libssl-dev libsoxr-dev
    libavahi-client-dev avahi-daemon
    libplist-dev libplist-utils libsodium-dev uuid-dev libgcrypt-dev
    libavutil-dev libavcodec-dev libavformat-dev
    xxd xmltoman
)

ALSA_PKGS=(libasound2-dev)
PULSE_PKGS=(libpulse-dev)
PIPE_PKGS=(libpipewire-0.3-dev)

case "$AUDIO_OUTPUT" in
    alsa)       OUTPUT_PKGS=("${ALSA_PKGS[@]}") ;;
    pulseaudio) OUTPUT_PKGS=("${PULSE_PKGS[@]}") ;;
    pipewire)   OUTPUT_PKGS=("${PIPE_PKGS[@]}") ;;
esac

apt-get update -qq

# Newer releases (Debian 13 trixie, Ubuntu 24.04) split systemd's pkg-config
# file into systemd-dev, which --with-systemd-startup needs.
if apt-cache show systemd-dev &>/dev/null; then
    COMMON_PKGS+=(systemd-dev)
fi
apt-get install -y --no-install-recommends "${COMMON_PKGS[@]}" "${OUTPUT_PKGS[@]}"
success "Dependencies installed."

# ---------------------------------------------------------------------------
# Step 2 – Build & install nqptp  (required for AirPlay 2 timing)
# ---------------------------------------------------------------------------
step "2/6  Building nqptp (AirPlay 2 timing daemon)"

rm -rf "$BUILD_DIR/nqptp"
git clone --depth 1 "$NQPTP_REPO_URL" "$BUILD_DIR/nqptp"
cd "$BUILD_DIR/nqptp"
autoreconf -fi
./configure --with-systemd-startup
make -j"$(nproc)"
make install
success "nqptp installed."

# ---------------------------------------------------------------------------
# Step 3 – Build shairport-sync with AirPlay 2
# ---------------------------------------------------------------------------
step "3/6  Building shairport-sync with AirPlay 2 support"

# Resolve source: use the repo this script lives in (if available),
# otherwise clone the fork fresh.
SPS_ROOT="$(dirname "$SCRIPT_DIR")"

if [[ -f "$SPS_ROOT/configure.ac" ]]; then
    info "Using local source at $SPS_ROOT"
    cd "$SPS_ROOT"
else
    info "Cloning source from $SPS_REPO_URL"
    rm -rf "$BUILD_DIR/shairport-sync"
    git clone --depth 1 "$SPS_REPO_URL" "$BUILD_DIR/shairport-sync"
    cd "$BUILD_DIR/shairport-sync"
fi

# Build configure flags
CONFIGURE_FLAGS=(
    --sysconfdir=/etc
    --with-soxr
    --with-avahi
    --with-ssl=openssl
    --with-systemd-startup
    --with-airplay-2
)

case "$AUDIO_OUTPUT" in
    alsa)       CONFIGURE_FLAGS+=(--with-alsa) ;;
    pulseaudio) CONFIGURE_FLAGS+=(--with-pulseaudio) ;;
    pipewire)   CONFIGURE_FLAGS+=(--with-pipewire) ;;
esac

autoreconf -fi
./configure "${CONFIGURE_FLAGS[@]}"
make -j"$(nproc)"
make install
success "shairport-sync installed."

# ---------------------------------------------------------------------------
# Step 4 – Enable & start nqptp service
# ---------------------------------------------------------------------------
step "4/6  Enabling nqptp service"
if (( HAVE_SYSTEMD )); then
    systemctl daemon-reload
    systemctl enable nqptp
    systemctl restart nqptp
    success "nqptp service running."
else
    warn "Skipped: systemd not running."
fi

# ---------------------------------------------------------------------------
# Step 5 – Write a baseline shairport-sync config
# ---------------------------------------------------------------------------
step "5/6  Writing configuration"

CONFIG_FILE="/etc/shairport-sync.conf"

if [[ -f "$CONFIG_FILE" ]]; then
    warn "Existing config found at $CONFIG_FILE — backing up to ${CONFIG_FILE}.bak"
    cp "$CONFIG_FILE" "${CONFIG_FILE}.bak"
fi

cat > "$CONFIG_FILE" << EOF
// shairport-sync.conf
// Generated by installer/install.sh  –  $(date)
// Full option reference: https://github.com/mikebrady/shairport-sync/blob/master/man/shairport-sync.conf.5.xml

general = {
  name = "${AIRPLAY_NAME}";       // AirPlay receiver name shown on iOS / macOS
  output_backend = "${AUDIO_OUTPUT}";
};

alsa = {
  // Uncomment and set to your card's mixer control name if volume control is desired
  // mixer_control_name = "Master";
};

// Uncomment to enable multi-room / AirPlay 2 group playback logging
// diagnostics = {
//   log_verbosity = 1;
// };
EOF

success "Config written to $CONFIG_FILE"

# ---------------------------------------------------------------------------
# Step 6 – Enable & start shairport-sync service
# ---------------------------------------------------------------------------
step "6/6  Enabling shairport-sync service ($SERVICE_MODE)"

if [[ "$SERVICE_MODE" == "system" ]]; then
    STATUS_CMD="systemctl status shairport-sync"
    LOGS_CMD="journalctl -u shairport-sync -f"
else
    STATUS_CMD="systemctl --user status shairport-sync"
    LOGS_CMD="journalctl --user -u shairport-sync -f"
fi

if (( ! HAVE_SYSTEMD )); then
    warn "Skipped: systemd not running. Start manually with: nqptp & shairport-sync"
elif [[ "$SERVICE_MODE" == "system" ]]; then
    systemctl daemon-reload
    systemctl enable shairport-sync
    systemctl restart shairport-sync

    sleep 2
    if systemctl is-active --quiet shairport-sync; then
        success "shairport-sync is running!"
    else
        warn "shairport-sync did not start cleanly. Check: journalctl -u shairport-sync -n 30"
    fi
else
    systemctl daemon-reload
    # The system and user services must not both run (port/name clash).
    if systemctl is-enabled --quiet shairport-sync 2>/dev/null || systemctl is-active --quiet shairport-sync 2>/dev/null; then
        info "Disabling the system-wide shairport-sync service in favour of the user service."
    fi
    systemctl disable --now shairport-sync 2>/dev/null || true

    USER_UNIT_DIR="$DESKTOP_HOME/.config/systemd/user"
    SPS_BIN="$(command -v shairport-sync || echo /usr/local/bin/shairport-sync)"
    sudo -u "$DESKTOP_USER" mkdir -p "$USER_UNIT_DIR"
    sudo -u "$DESKTOP_USER" tee "$USER_UNIT_DIR/shairport-sync.service" >/dev/null << EOF
[Unit]
Description=Shairport Sync - AirPlay Audio Receiver
After=sound.target pipewire.service pipewire-pulse.service pulseaudio.service
Wants=sound.target

[Service]
# A remote-desktop session (e.g. Chrome Remote Desktop) can put these into the
# systemd user environment, pointing every service started afterwards at its
# own private sound server. Drop them so audio goes to the real one.
UnsetEnvironment=PIPEWIRE_REMOTE PIPEWIRE_RUNTIME_DIR PULSE_SERVER PULSE_RUNTIME_PATH PULSE_SINK
ExecStart=${SPS_BIN}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
    success "User unit written to $USER_UNIT_DIR/shairport-sync.service"

    as_user() {
        sudo -u "$DESKTOP_USER" \
            XDG_RUNTIME_DIR="/run/user/$DESKTOP_UID" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$DESKTOP_UID/bus" \
            "$@"
    }

    if [[ -S "/run/user/$DESKTOP_UID/bus" ]]; then
        as_user systemctl --user daemon-reload
        as_user systemctl --user enable shairport-sync
        as_user systemctl --user restart shairport-sync
        sleep 2
        if as_user systemctl --user is-active --quiet shairport-sync; then
            success "shairport-sync is running as a user service for '$DESKTOP_USER'!"
        else
            warn "shairport-sync did not start cleanly. Check: journalctl --user -u shairport-sync -n 30"
        fi
    else
        warn "No running session found for '$DESKTOP_USER'. After logging in, run:"
        warn "  systemctl --user daemon-reload && systemctl --user enable --now shairport-sync"
    fi
fi

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------
echo -e "\n${BOLD}${GREEN}Installation complete!${NC}"
echo ""
echo -e "  AirPlay receiver name : ${BOLD}${AIRPLAY_NAME}${NC}"
echo -e "  Audio output          : ${BOLD}${AUDIO_OUTPUT}${NC}"
echo -e "  Config file           : ${BOLD}${CONFIG_FILE}${NC}"
echo -e "  Service               : ${BOLD}${SERVICE_MODE}${NC}"
echo -e "  Service status        : ${BOLD}${STATUS_CMD}${NC}"
echo -e "  Logs                  : ${BOLD}${LOGS_CMD}${NC}"
echo ""
echo "  Open Music / AirPlay on an Apple device — '${AIRPLAY_NAME}' should appear."
echo ""
