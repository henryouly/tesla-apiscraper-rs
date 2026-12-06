#!/bin/sh
# tesla-apiscraper-rs Linux installer
# Usage:
#   curl -fsSL https://henryouly.github.io/tesla-apiscraper-rs/install.sh | sh
#   curl -fsSL https://henryouly.github.io/tesla-apiscraper-rs/install.sh | sh -s -- --help

set -eu

REPO="henryouly/tesla-apiscraper-rs"
DEFAULT_VERSION="v0.4.9"
INSTALL_DIR="${INSTALL_DIR:-/opt/tesla-apiscraper-rs}"
APP_VERSION="${APP_VERSION:-}"
if [ -n "${APP_BIND_ADDR:-}" ]; then
    BIND_EXPLICIT=1
else
    APP_BIND_ADDR="127.0.0.1"
    BIND_EXPLICIT=0
fi
NO_START="${NO_START:-0}"
TMP_DIR=""

# --- Output helpers -----------------------------------------------------------

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_RESET='\033[0m'
    C_BOLD='\033[1m'
    C_DIM='\033[2m'
    C_RED='\033[31m'
    C_GREEN='\033[32m'
    C_YELLOW='\033[33m'
    C_BLUE='\033[34m'
else
    C_RESET=''
    C_BOLD=''
    C_DIM=''
    C_RED=''
    C_GREEN=''
    C_YELLOW=''
    C_BLUE=''
fi

info() { printf '%b==>%b %s\n' "$C_BLUE" "$C_RESET" "$1"; }
ok()   { printf '%b  ✓%b %s\n' "$C_GREEN" "$C_RESET" "$1"; }
warn() { printf '%bwarn:%b %s\n' "$C_YELLOW" "$C_RESET" "$1" >&2; }
die()  { printf '%berror:%b %s\n' "$C_RED" "$C_RESET" "$1" >&2; exit 1; }

cleanup() {
    if [ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

usage() {
    cat <<EOF
tesla-apiscraper-rs installer

Usage:
  curl -fsSL https://henryouly.github.io/tesla-apiscraper-rs/install.sh | sh
  curl -fsSL https://henryouly.github.io/tesla-apiscraper-rs/install.sh | sh -s -- [options]

Options:
  --dir <path>       Install directory (default: /opt/tesla-apiscraper-rs)
  --version <tag>    Release tag to deploy (default: latest GitHub release)
  --bind <addr>      Bind address for port 4000 (default: 127.0.0.1)
  --no-start         Write config files without pulling or starting containers
  -h, --help         Show this help message

Environment variables:
  INSTALL_DIR, APP_VERSION, APP_BIND_ADDR, NO_START=1, NO_COLOR=1
EOF
}

parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --dir)
                [ "$#" -ge 2 ] || die "--dir requires a path argument"
                INSTALL_DIR="$2"
                shift 2
                ;;
            --dir=*)
                INSTALL_DIR="${1#*=}"
                shift
                ;;
            --version)
                [ "$#" -ge 2 ] && [ -n "$2" ] || die "--version requires a non-empty tag argument"
                APP_VERSION="$2"
                shift 2
                ;;
            --version=*)
                APP_VERSION="${1#*=}"
                [ -n "$APP_VERSION" ] || die "--version requires a non-empty tag argument"
                shift
                ;;
            --bind)
                [ "$#" -ge 2 ] || die "--bind requires an address argument"
                APP_BIND_ADDR="$2"
                BIND_EXPLICIT=1
                shift 2
                ;;
            --bind=*)
                APP_BIND_ADDR="${1#*=}"
                BIND_EXPLICIT=1
                shift
                ;;
            --no-start)
                NO_START=1
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                die "Unknown option: $1 (use --help for usage)"
                ;;
        esac
    done

    [ -n "$INSTALL_DIR" ] || die "Install directory (--dir / INSTALL_DIR) must not be empty"
    while [ "$INSTALL_DIR" != "/" ] && [ "${INSTALL_DIR%/}" != "$INSTALL_DIR" ]; do
        INSTALL_DIR="${INSTALL_DIR%/}"
    done
    [ "$INSTALL_DIR" != "/" ] || die "Refusing to install into filesystem root '/'"
    [ -n "$APP_BIND_ADDR" ] || die "Bind address (--bind / APP_BIND_ADDR) must not be empty"
}

# --- Privilege & package manager helpers --------------------------------------

has_cmd() {
    command -v "$1" >/dev/null 2>&1
}

init_sudo() {
    if [ "$(id -u)" -eq 0 ]; then
        SUDO=""
    elif has_cmd sudo; then
        SUDO="sudo"
    elif has_cmd doas; then
        SUDO="doas"
    else
        SUDO=""
    fi
}

run_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif [ -n "$SUDO" ]; then
        "$SUDO" "$@"
    else
        die "Root privileges are required to run '$1', but neither sudo nor doas is available. Re-run this script as root."
    fi
}

dir_needs_root() {
    _probe="$1"
    while [ ! -e "$_probe" ]; do
        _parent="$(dirname "$_probe")"
        [ "$_parent" = "$_probe" ] && break
        _probe="$_parent"
    done
    if [ -w "$_probe" ]; then
        return 1
    fi
    return 0
}

run_fs() {
    if [ "$FS_NEEDS_ROOT" -eq 1 ]; then
        run_root "$@"
    else
        "$@"
    fi
}

detect_pkg_manager() {
    if has_cmd apt-get; then
        PKG_MGR="apt"
    elif has_cmd dnf; then
        PKG_MGR="dnf"
    elif has_cmd yum; then
        PKG_MGR="yum"
    elif has_cmd pacman; then
        PKG_MGR="pacman"
    elif has_cmd zypper; then
        PKG_MGR="zypper"
    elif has_cmd apk; then
        PKG_MGR="apk"
    else
        PKG_MGR=""
    fi
}

pkg_install() {
    [ -n "$PKG_MGR" ] || return 1
    case "$PKG_MGR" in
        apt)
            run_root apt-get update -qq
            run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@"
            ;;
        dnf)
            run_root dnf install -y -q "$@"
            ;;
        yum)
            run_root yum install -y -q "$@"
            ;;
        pacman)
            run_root pacman -Sy --noconfirm --needed "$@"
            ;;
        zypper)
            run_root zypper --non-interactive install -y "$@"
            ;;
        apk)
            run_root apk add --no-cache "$@"
            ;;
    esac
}

http_get() {
    _url="$1"
    if has_cmd curl; then
        curl -fsSL "$_url"
    elif has_cmd wget; then
        wget -qO- "$_url"
    else
        return 1
    fi
}

# --- Environment checks -------------------------------------------------------

check_os_and_arch() {
    _os="$(uname -s)"
    case "$_os" in
        Linux) ;;
        Darwin)
            die "macOS detected. This installer targets Linux servers. On macOS, install Docker Desktop and follow https://github.com/${REPO}/blob/main/docs/deployment.md"
            ;;
        *)
            die "Unsupported operating system: $_os (Linux is required)."
            ;;
    esac

    _arch="$(uname -m)"
    case "$_arch" in
        x86_64|amd64)
            ok "Detected Linux ($_arch)"
            ;;
        aarch64|arm64|armv7l)
            warn "Detected Linux ($_arch). Pre-built GHCR images currently target linux/amd64; if pulling fails, build locally from source (see docs/deployment.md)."
            ;;
        *)
            warn "Detected Linux ($_arch). Architecture may not have pre-built container images."
            ;;
    esac
}

ensure_download_tool() {
    if has_cmd curl || has_cmd wget; then
        return 0
    fi
    info "Installing curl..."
    pkg_install curl ca-certificates || die "Neither curl nor wget is installed, and automatic installation failed. Please install curl and re-run."
    ok "Installed curl"
}

start_docker_daemon() {
    if has_cmd systemctl; then
        run_root systemctl enable --now docker >/dev/null 2>&1 || run_root systemctl start docker >/dev/null 2>&1 || true
    elif has_cmd rc-service; then
        run_root rc-update add docker default >/dev/null 2>&1 || true
        run_root rc-service docker start >/dev/null 2>&1 || true
    elif has_cmd service; then
        run_root service docker start >/dev/null 2>&1 || true
    fi
}

run_docker() {
    if [ "${DOCKER_NEEDS_ROOT:-0}" -eq 1 ]; then
        run_root docker "$@"
    else
        docker "$@"
    fi
}

install_docker_fallback() {
    warn "Distro packages did not provide Docker with Compose v2; falling back to https://get.docker.com"
    [ -n "$TMP_DIR" ] || TMP_DIR="$(mktemp -d)"
    http_get "https://get.docker.com" > "$TMP_DIR/get-docker.sh" \
        || die "Failed to download https://get.docker.com. Check network access or install Docker manually: https://docs.docker.com/engine/install/"
    run_root sh "$TMP_DIR/get-docker.sh" \
        || die "Docker installation failed. Please install Docker manually: https://docs.docker.com/engine/install/"
}

ensure_docker() {
    if ! has_cmd docker; then
        info "Docker not found. Installing Docker Engine..."
        _installed_via_pkg=0
        case "$PKG_MGR" in
            apt)
                if pkg_install docker.io docker-compose-v2 >/dev/null 2>&1 \
                    || pkg_install docker.io docker-compose-plugin >/dev/null 2>&1; then
                    _installed_via_pkg=1
                fi
                ;;
            dnf|yum)
                if pkg_install docker docker-compose-plugin >/dev/null 2>&1 \
                    || pkg_install moby-engine docker-compose-plugin >/dev/null 2>&1; then
                    _installed_via_pkg=1
                fi
                ;;
            pacman)
                pkg_install docker docker-compose || die "Failed to install Docker via pacman."
                _installed_via_pkg=1
                ;;
            apk)
                pkg_install docker docker-cli-compose || die "Failed to install Docker via apk."
                _installed_via_pkg=1
                ;;
            zypper)
                if pkg_install docker docker-compose >/dev/null 2>&1; then
                    _installed_via_pkg=1
                fi
                ;;
        esac

        if [ "$_installed_via_pkg" -ne 1 ] || ! has_cmd docker; then
            install_docker_fallback
        fi
        ok "Installed Docker"

        _target_user="${SUDO_USER:-$(id -un)}"
        if [ -n "$_target_user" ] && [ "$_target_user" != "root" ] && has_cmd usermod; then
            if run_root usermod -aG docker "$_target_user" >/dev/null 2>&1; then
                ADDED_DOCKER_GROUP="$_target_user"
            fi
        fi
    else
        ok "Docker is installed ($(docker --version 2>/dev/null || echo 'docker'))"
    fi

    # Verify daemon is reachable
    DOCKER_NEEDS_ROOT=0
    if docker info >/dev/null 2>&1; then
        DOCKER_NEEDS_ROOT=0
    elif run_root docker info >/dev/null 2>&1; then
        DOCKER_NEEDS_ROOT=1
    else
        info "Starting Docker daemon..."
        start_docker_daemon
        sleep 2
        if docker info >/dev/null 2>&1; then
            DOCKER_NEEDS_ROOT=0
        elif run_root docker info >/dev/null 2>&1; then
            DOCKER_NEEDS_ROOT=1
        else
            die "Docker daemon is not running and could not be started automatically. Start it (e.g. 'sudo systemctl start docker') and re-run."
        fi
    fi

    # Verify Docker Compose v2 plugin
    if ! run_docker compose version >/dev/null 2>&1; then
        info "Docker Compose v2 plugin not found. Installing..."
        case "$PKG_MGR" in
            apt)
                pkg_install docker-compose-v2 || pkg_install docker-compose-plugin || true
                ;;
            dnf|yum)
                pkg_install docker-compose-plugin || true
                ;;
            pacman)
                pkg_install docker-compose || true
                ;;
            apk)
                pkg_install docker-cli-compose || true
                ;;
            zypper)
                pkg_install docker-compose || true
                ;;
        esac
        if ! run_docker compose version >/dev/null 2>&1; then
            install_docker_fallback
            start_docker_daemon
            sleep 2
        fi
        run_docker compose version >/dev/null 2>&1 \
            || die "Docker Compose v2 ('docker compose') is required but could not be installed automatically. See https://docs.docker.com/compose/install/"
    fi
    ok "Docker Compose is ready ($(run_docker compose version 2>/dev/null || echo 'v2'))"
}

# --- Version & secret helpers -------------------------------------------------

resolve_version() {
    if [ -n "$APP_VERSION" ]; then
        ok "Using requested version: $APP_VERSION"
        return 0
    fi

    info "Checking latest release on GitHub..."
    _tag=""
    if _resp="$(http_get "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null)"; then
        _tag="$(printf '%s' "$_resp" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    fi

    case "$_tag" in
        v[0-9]*)
            APP_VERSION="$_tag"
            ok "Latest release: $APP_VERSION"
            ;;
        *)
            APP_VERSION="$DEFAULT_VERSION"
            warn "Could not resolve latest release tag from GitHub; falling back to $APP_VERSION."
            ;;
    esac
}

generate_encryption_key() {
    if has_cmd openssl; then
        openssl rand -hex 32
    elif [ -r /dev/urandom ] && has_cmd od; then
        od -An -tx1 -N32 /dev/urandom | tr -d ' \n'
        printf '\n'
    else
        die "Cannot generate DATA_ENCRYPTION_KEY (neither openssl nor /dev/urandom + od is available)."
    fi
}

# --- File generation in /opt --------------------------------------------------

write_file_as() {
    _dest="$1"
    _mode="$2"
    _tmp="$TMP_DIR/$(basename "$_dest").tmp"
    cat > "$_tmp"
    chmod "$_mode" "$_tmp"
    run_fs cp "$_tmp" "$_dest"
    run_fs chmod "$_mode" "$_dest"
}

setup_files() {
    [ -n "$TMP_DIR" ] || TMP_DIR="$(mktemp -d)"

    if dir_needs_root "$INSTALL_DIR"; then
        FS_NEEDS_ROOT=1
    else
        FS_NEEDS_ROOT=0
    fi

    info "Setting up deployment files in $INSTALL_DIR..."
    run_fs mkdir -p "$INSTALL_DIR/deploy"

    if run_fs test -f "$INSTALL_DIR/deploy/mosquitto.conf"; then
        ok "Existing $INSTALL_DIR/deploy/mosquitto.conf preserved"
    else
        write_file_as "$INSTALL_DIR/deploy/mosquitto.conf" 644 <<'EOF'
# Eclipse Mosquitto 2.x configuration for Docker Compose deployment.
# By default Mosquitto 2 only listens on localhost inside the container;
# an explicit listener is required for sibling containers (tesla-apiscraper-rs)
# to connect over the Compose network.

listener 1883
persistence true
persistence_location /mosquitto/data/

# Anonymous access is safe only while port 1883 stays bound to 127.0.0.1 / internal
# Docker network. For authenticated MQTT, set `allow_anonymous false` and mount a
# password file created with `mosquitto_passwd`.
allow_anonymous true
# password_file /mosquitto/config/passwd
EOF
    fi

    if run_fs test -f "$INSTALL_DIR/docker-compose.yml"; then
        ok "Existing $INSTALL_DIR/docker-compose.yml preserved"
    else
        write_file_as "$INSTALL_DIR/docker-compose.yml" 644 <<'EOF'
services:
  tesla-apiscraper-rs:
    image: ghcr.io/henryouly/tesla-apiscraper-rs:${APP_VERSION:-v0.4.9}
    container_name: tesla-apiscraper-rs
    restart: unless-stopped
    ports:
      - "${APP_BIND_ADDR:-127.0.0.1}:4000:4000"
    environment:
      CONFIG_DIR: /config
      DATA_ENCRYPTION_KEY: "${DATA_ENCRYPTION_KEY:?Set DATA_ENCRYPTION_KEY in .env (run openssl rand -hex 32)}"
      INFLUXDB_URL: http://influxdb:8086
      INFLUXDB_USERNAME: ${INFLUXDB_USERNAME:-}
      INFLUXDB_PASSWORD: ${INFLUXDB_PASSWORD:-}
      INFLUXDB_DATABASE: ${INFLUXDB_DATABASE:-tesla}
      MQTT_HOST: ${MQTT_HOST:-mosquitto}
      MQTT_PORT: ${MQTT_PORT:-1883}
      # Uncomment when enabling authenticated MQTT (empty MQTT_USERNAME is rejected by config validation):
      # MQTT_USERNAME: ${MQTT_USERNAME}
      # MQTT_PASSWORD: ${MQTT_PASSWORD}
      MQTT_BASE_TOPIC: ${MQTT_BASE_TOPIC:-teslamate/cars}
      POLL_INTERVAL_SECONDS: ${POLL_INTERVAL_SECONDS:-60}
      STREAMING_ENABLED: ${STREAMING_ENABLED:-false}
      RUST_LOG: ${RUST_LOG:-info}
      LOG_FORMAT: ${LOG_FORMAT:-json}
    volumes:
      - config-data:/config
    depends_on:
      influxdb:
        condition: service_healthy
      mosquitto:
        condition: service_healthy

  influxdb:
    image: influxdb:1.8
    container_name: tesla-apiscraper-influxdb
    restart: unless-stopped
    ports:
      - "127.0.0.1:8086:8086"
    environment:
      INFLUXDB_DB: ${INFLUXDB_DATABASE:-tesla}
      INFLUXDB_HTTP_AUTH_ENABLED: ${INFLUXDB_HTTP_AUTH_ENABLED:-false}
      INFLUXDB_USER: ${INFLUXDB_USERNAME:-}
      INFLUXDB_USER_PASSWORD: ${INFLUXDB_PASSWORD:-}
    volumes:
      - influxdb-data:/var/lib/influxdb
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:8086/ping"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 30s

  mosquitto:
    image: eclipse-mosquitto:2
    container_name: tesla-apiscraper-mosquitto
    restart: unless-stopped
    ports:
      - "127.0.0.1:1883:1883"
    volumes:
      - ./deploy/mosquitto.conf:/mosquitto/config/mosquitto.conf:ro
      - mosquitto-data:/mosquitto/data
    healthcheck:
      test: ["CMD", "mosquitto_sub", "-t", "$$SYS/broker/uptime", "-C", "1", "-W", "3"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 15s

volumes:
  config-data:
  influxdb-data:
  mosquitto-data:
EOF
    fi

    if run_fs test -f "$INSTALL_DIR/.env"; then
        ok "Existing $INSTALL_DIR/.env preserved (DATA_ENCRYPTION_KEY untouched)"
        _env_tmp="$TMP_DIR/env.tmp"
        (
            umask 077
            run_fs cat "$INSTALL_DIR/.env" > "$_env_tmp"
        )
        upsert_env_var "$_env_tmp" "APP_VERSION" "$APP_VERSION"
        ok "Updated APP_VERSION=$APP_VERSION in $INSTALL_DIR/.env"

        if [ "$BIND_EXPLICIT" -eq 1 ]; then
            upsert_env_var "$_env_tmp" "APP_BIND_ADDR" "$APP_BIND_ADDR"
            ok "Updated APP_BIND_ADDR=$APP_BIND_ADDR in $INSTALL_DIR/.env"
        else
            _existing_bind="$(read_env_var "$_env_tmp" "APP_BIND_ADDR")"
            if [ -n "$_existing_bind" ]; then
                APP_BIND_ADDR="$_existing_bind"
            fi
        fi

        chmod 600 "$_env_tmp"
        run_fs cp "$_env_tmp" "$INSTALL_DIR/.env"
        run_fs chmod 600 "$INSTALL_DIR/.env"
    else
        _key="$(generate_encryption_key)"
        [ "${#_key}" -eq 64 ] || die "Generated DATA_ENCRYPTION_KEY has unexpected length (${#_key})"
        (
            umask 077
            write_file_as "$INSTALL_DIR/.env" 600 <<EOF
# tesla-apiscraper-rs configuration
# Back up DATA_ENCRYPTION_KEY — changing it invalidates stored encrypted Tesla tokens.

APP_VERSION=${APP_VERSION}
APP_BIND_ADDR=${APP_BIND_ADDR}
DATA_ENCRYPTION_KEY=${_key}

# InfluxDB v1
INFLUXDB_DATABASE=tesla
INFLUXDB_HTTP_AUTH_ENABLED=false
INFLUXDB_USERNAME=
INFLUXDB_PASSWORD=

# MQTT (to disable, remove environment.MQTT_HOST, depends_on.mosquitto, and the mosquitto service in docker-compose.yml)
MQTT_HOST=mosquitto
MQTT_PORT=1883
MQTT_BASE_TOPIC=teslamate/cars

# Telemetry
POLL_INTERVAL_SECONDS=60
STREAMING_ENABLED=false
RUST_LOG=info
LOG_FORMAT=json
EOF
        )
        ok "Generated $INSTALL_DIR/.env with a fresh 32-byte DATA_ENCRYPTION_KEY"
    fi

    # Keep INSTALL_DIR and .env (mode 0600) owned by the invoking non-root user
    # so `docker compose` works without sudo while keeping secrets private.
    _invoking_user="${SUDO_USER:-$(id -un)}"
    if [ -n "$_invoking_user" ] && [ "$_invoking_user" != "root" ] \
        && { [ "$FS_NEEDS_ROOT" -eq 1 ] || [ "$(id -u)" -eq 0 ]; }; then
        _invoking_group="$(id -gn "$_invoking_user" 2>/dev/null || printf '%s' "$_invoking_user")"
        run_root chown -R "${_invoking_user}:${_invoking_group}" "$INSTALL_DIR"
        run_root chmod 600 "$INSTALL_DIR/.env"
    fi
}

upsert_env_var() {
    _file="$1"
    _var="$2"
    _val="$3"
    _out="${_file}.new"
    _found=0
    : > "$_out"
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            "${_var}="*)
                if [ "$_found" -eq 0 ]; then
                    printf '%s=%s\n' "$_var" "$_val" >> "$_out"
                    _found=1
                fi
                ;;
            *)
                printf '%s\n' "$_line" >> "$_out"
                ;;
        esac
    done < "$_file"
    if [ "$_found" -eq 0 ]; then
        printf '%s=%s\n' "$_var" "$_val" >> "$_out"
    fi
    mv "$_out" "$_file"
}

read_env_var() {
    _file="$1"
    _var="$2"
    _val=""
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            "${_var}="*)
                _val="${_line#*=}"
                ;;
        esac
    done < "$_file"
    # Strip optional matching single/double quotes
    case "$_val" in
        \"*\") _val="${_val#\"}"; _val="${_val%\"}" ;;
        \'*\') _val="${_val#\'}"; _val="${_val%\'}" ;;
    esac
    printf '%s' "$_val"
}

# --- Start & health check -----------------------------------------------------

start_stack() {
    info "Pulling container images..."
    run_docker compose -f "$INSTALL_DIR/docker-compose.yml" --env-file "$INSTALL_DIR/.env" pull \
        || die "Failed to pull Docker images. Verify network access and APP_VERSION (${APP_VERSION})."

    info "Starting tesla-apiscraper-rs stack..."
    run_docker compose -f "$INSTALL_DIR/docker-compose.yml" --env-file "$INSTALL_DIR/.env" up -d \
        || die "Failed to start containers. Check logs with: docker compose -f ${INSTALL_DIR}/docker-compose.yml logs"

    _probe_host="$APP_BIND_ADDR"
    [ "$_probe_host" = "0.0.0.0" ] && _probe_host="127.0.0.1"
    _health_url="http://${_probe_host}:4000/health"

    info "Waiting for health check (${_health_url})..."
    _tries=0
    while [ "$_tries" -lt 15 ]; do
        if http_get "$_health_url" >/dev/null 2>&1; then
            ok "tesla-apiscraper-rs is up and healthy"
            return 0
        fi
        _tries=$((_tries + 1))
        sleep 2
    done

    warn "Containers started, but ${_health_url} did not respond within 30s."
    warn "Inspect logs with: docker compose -f ${INSTALL_DIR}/docker-compose.yml logs -f"
}

print_summary() {
    _url_host="$APP_BIND_ADDR"
    [ "$_url_host" = "0.0.0.0" ] && _url_host="<server-ip>"

    printf '\n%btesla-apiscraper-rs is installed!%b\n\n' "$C_BOLD$C_GREEN" "$C_RESET"
    printf '  Directory : %s\n' "$INSTALL_DIR"
    printf '  Version   : %s\n' "$APP_VERSION"
    printf '  Web UI    : http://%s:4000\n' "$_url_host"
    printf '\n'
    printf '%bNext steps:%b\n' "$C_BOLD" "$C_RESET"
    if [ "$NO_START" -eq 1 ]; then
        printf '  1. Start the stack: cd %s && docker compose up -d\n' "$INSTALL_DIR"
        printf '  2. Open http://%s:4000 to sign in with your Tesla refresh token.\n' "$_url_host"
    else
        printf '  1. Open http://%s:4000 to sign in with your Tesla refresh token.\n' "$_url_host"
        printf '  2. Place behind Caddy or Nginx for HTTPS + SSE (see docs/deployment.md).\n'
    fi
    printf '  3. Back up %s/.env (contains DATA_ENCRYPTION_KEY).\n' "$INSTALL_DIR"

    if [ -n "${ADDED_DOCKER_GROUP:-}" ]; then
        printf '\n%bNote:%b Added %s to the docker group. Log out and back in to run docker without sudo.\n' \
            "$C_YELLOW" "$C_RESET" "$ADDED_DOCKER_GROUP"
    fi
    printf '\n%bManage (from %s):%b\n' "$C_DIM" "$INSTALL_DIR" "$C_RESET"
    printf '  docker compose ps\n'
    printf '  docker compose logs -f\n'
    printf '  docker compose pull && docker compose up -d\n'
}

# --- Main ---------------------------------------------------------------------

main() {
    ADDED_DOCKER_GROUP=""
    parse_args "$@"
    init_sudo
    detect_pkg_manager
    check_os_and_arch
    ensure_download_tool
    if [ "$NO_START" -ne 1 ]; then
        ensure_docker
    fi
    resolve_version
    setup_files
    if [ "$NO_START" -ne 1 ]; then
        start_stack
    fi
    print_summary
}

main "$@"
