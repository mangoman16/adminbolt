#!/bin/bash
# Example: bash deploy-adminbolt.sh -n admin-bolt.example.com -l no -p 'YOUR_PASSWORD'

set -e
set -o pipefail

LOG_FILE="/dev/null"
STEP="Read options"
VERBOSE="no"
SHOW_RESULT="yes"

log() {
    local message="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    printf '%s\n' "$message" 2>/dev/null >> "$LOG_FILE"
    if [ "$VERBOSE" = "yes" ]; then
        printf '%s\n' "$message"
    fi
}

# Log an error, make it the result message and stop.
fail() {
    STEP="$*"
    log "ERROR: $*"
    exit 1
}

finish() {
    local result=$?
    if [ "$SHOW_RESULT" = "yes" ]; then
        if [ "$result" -eq 0 ]; then
            echo "SUCCESS: Installation steps completed."
        else
            echo "FAILED: $STEP"
        fi
    fi
    exit "$result"
}

usage() {
    echo "Usage: bash deploy-adminbolt.sh -n hostname -l license-key-or-no [-p password] [-v]"
    echo "  -n  Full server hostname"
    echo "  -l  License key, or no to skip licensing"
    echo "  -p  Admin password (required unless -v is used)"
    echo "  -v  Show progress, installer output and login details"
    echo "  -h  Show this help"
}

trap 'log "ERROR: $STEP failed (line $LINENO, exit code $?)."' ERR
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Keep the default umask: the vendor installer and bolt-cli inherit it, and
# 077 would make their files unreadable for services that do not run as root.
# Our own files stay private because the run folder is created with mode 700.
umask 022

# ===== Read and check the options =====
SERVER_NAME=""
LICENSE_KEY=""
ADMIN_PASSWORD=""

# -n, -l and -p need values.
while getopts ":n:l:p:vh" option; do
    case "$option" in
        n)
            if [ "$SERVER_NAME" != "" ]; then
                fail "Use -n only once."
            fi
            if [ "$OPTARG" = "" ]; then
                fail "-n needs a hostname."
            fi
            SERVER_NAME="$OPTARG"
            ;;
        l)
            if [ "$LICENSE_KEY" != "" ]; then
                fail "Use -l only once."
            fi
            if [ "$OPTARG" = "" ]; then
                fail "-l needs a license key or no."
            fi
            LICENSE_KEY="$OPTARG"
            ;;
        p)
            if [ "$ADMIN_PASSWORD" != "" ]; then
                fail "Use -p only once."
            fi
            if [ "$OPTARG" = "" ]; then
                fail "-p needs a password."
            fi
            ADMIN_PASSWORD="$OPTARG"
            ;;
        v)
            VERBOSE="yes"
            ;;
        h)
            SHOW_RESULT="no"
            usage
            exit 0
            ;;
        :)
            fail "Option -$OPTARG needs a value."
            ;;
        \?)
            fail "Unknown option -$OPTARG."
            ;;
    esac
done

if [ "$VERBOSE" = "no" ]; then
    exec 2>/dev/null
fi

shift "$((OPTIND - 1))"
if [ "$#" -ne 0 ]; then
    fail "Unexpected argument. Use -n for the hostname, -l for the license and -p for the password."
fi
if [ "$SERVER_NAME" = "" ]; then
    fail "The -n hostname option is required."
fi
if [ "$LICENSE_KEY" = "" ]; then
    fail "The -l license option is required. Use -l no to skip licensing."
fi

case "$SERVER_NAME" in
    -*)
        fail "The value after -n must be a hostname."
        ;;
esac
case "$LICENSE_KEY" in
    -*)
        fail "The value after -l must be a license key or no."
        ;;
esac

if [ "$VERBOSE" = "no" ] && [ "$ADMIN_PASSWORD" = "" ]; then
    fail "Quiet mode requires -p password, or use -v to generate and display one."
fi

PANEL_URL="https://$SERVER_NAME:8443"

if [ "$(whoami 2>/dev/null)" != "root" ]; then
    fail "Please run this as root."
fi

# ===== Create the run folder for logs and files =====
# Mode 700: only root can read it, because the logs may contain sensitive details.
STEP="Create installation folder"
mkdir -p -m 700 /root/install/adminbolt 2>> "$LOG_FILE"
RUN_DIR="/root/install/adminbolt/$(date '+%Y-%m-%d_%H-%M-%S')"
mkdir -m 700 "$RUN_DIR" 2>> "$LOG_FILE"
LOG_FILE="$RUN_DIR/setup.log"
INSTALL_SCRIPT="$RUN_DIR/adminbolt-install.sh"
INSTALL_LOG="$RUN_DIR/install.log"

log "Starting setup for $SERVER_NAME. Files: $RUN_DIR"

STEP="Save a copy of this script"
cp -- "$0" "$RUN_DIR/deploy-adminbolt.sh" >> "$LOG_FILE" 2>&1
cd "$RUN_DIR" >> "$LOG_FILE" 2>&1

if command -v bolt-cli > /dev/null 2>&1; then
    fail "AdminBolt is already installed. Use the fresh snapshot."
fi

# ===== Check system requirements =====
# Values from https://docs.adminbolt.com/installation. The vendor installer checks
# most of these too, but checking first gives a clear message before anything changes.
STEP="Check system requirements"

# Operating system: AlmaLinux 9 or Rocky Linux 9.
# /etc/os-release sets variables such as ID="rocky" and VERSION_ID="9.4".
# shellcheck source=/dev/null
. /etc/os-release
case "$ID $VERSION_ID" in
    "almalinux 9"* | "rocky 9"*)
        log "Operating system: $PRETTY_NAME"
        ;;
    *)
        fail "Unsupported operating system: $PRETTY_NAME. Use AlmaLinux 9 or Rocky Linux 9."
        ;;
esac

# Memory: at least 2 GB. A 2 GB VM reports a bit less because the kernel reserves some,
# so we accept 1800 MB. /proc/meminfo shows MemTotal in kB.
memory_kb=$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo)
memory_mb=$((memory_kb / 1024))
if [ "$memory_mb" -lt 1800 ]; then
    fail "Not enough memory: $memory_mb MB. AdminBolt needs at least 2 GB."
fi
log "Memory: $memory_mb MB"

# CPU: at least 2 cores.
cpu_count=$(nproc)
if [ "$cpu_count" -lt 2 ]; then
    fail "Not enough CPU cores: $cpu_count. AdminBolt needs at least 2."
fi
log "CPU cores: $cpu_count"

# Disk: at least 20 GB free on /. df prints the free space in kB on its last line.
disk_free_kb=$(df --output=avail -k / | tail -n 1)
disk_free_gb=$((disk_free_kb / 1024 / 1024))
if [ "$disk_free_gb" -lt 20 ]; then
    fail "Not enough free disk space on /: $disk_free_gb GB. AdminBolt needs at least 20 GB."
fi
log "Free disk space on /: $disk_free_gb GB"

# Tools: the installer needs curl and ss.
for tool in curl ss; do
    if ! command -v "$tool" > /dev/null 2>&1; then
        fail "Missing tool: $tool."
    fi
done

# Clock: must be correct, because TLS certificates and the license server depend on it.
# A wrong clock made the panel setup fail with "certificate is not yet valid".
# Restoring a Proxmox snapshot that includes RAM also restores its old time.
# We compare our clock with the Date header of the vendor's web server.
if ! web_date=$(curl -fsSI --connect-timeout 10 --max-time 30 https://get.adminbolt.com/install.sh | grep -i '^date:' | cut -d ' ' -f 2- | tr -d '\r'); then
    fail "Could not read the time from get.adminbolt.com. Check the network and the system clock."
fi
web_seconds=$(date -d "$web_date" +%s)
local_seconds=$(date +%s)
clock_offset=$((local_seconds - web_seconds))
# Allow up to 5 minutes difference in either direction.
if [ "$clock_offset" -lt -300 ] || [ "$clock_offset" -gt 300 ]; then
    fail "The system clock is off by $clock_offset seconds. Fix the time (for example: chronyc makestep) and run again."
fi
log "Clock offset: $clock_offset seconds"

# Port 8443 must be free for the AdminBolt panel.
# ss -ltnH lists listening TCP ports without a header; any output means the port is taken.
if [ "$(ss -ltnH 'sport = :8443')" != "" ]; then
    fail "Port 8443 is already in use. Free it before installing."
fi
log "System requirements met."

# ===== Download and run the vendor installer =====

STEP="Download installer"
curl -fsSL --connect-timeout 10 --max-time 120 https://get.adminbolt.com/install.sh -o "$INSTALL_SCRIPT" 2>> "$LOG_FILE"
if [ ! -s "$INSTALL_SCRIPT" ]; then
    fail "The downloaded installer is empty."
fi
STEP="Check installer syntax"
bash -n "$INSTALL_SCRIPT" >> "$LOG_FILE" 2>&1

STEP="Install openssl"
if ! command -v openssl > /dev/null 2>&1; then
    dnf install -y openssl >> "$LOG_FILE" 2>&1
fi

STEP="Set Linux hostname"
hostnamectl set-hostname "$SERVER_NAME" >> "$LOG_FILE" 2>&1

# Always keep the installer log; only -v shows it on screen.
STEP="Run AdminBolt installer"
log "Installing AdminBolt..."
if [ "$VERBOSE" = "yes" ]; then
    bash "$INSTALL_SCRIPT" < /dev/null 2>&1 | tee "$INSTALL_LOG"
else
    bash "$INSTALL_SCRIPT" < /dev/null > "$INSTALL_LOG" 2>&1
fi

if ! grep -Fq 'Installation Completed Successfully' "$INSTALL_LOG"; then
    fail "The installer did not print its success message. See $INSTALL_LOG"
fi
if grep -Fi 'ERROR:' "$INSTALL_LOG" >> "$LOG_FILE"; then
    fail "The installer reported an error. See $INSTALL_LOG"
fi
if grep -Fi 'WARNING:' "$INSTALL_LOG" | grep -Fi 'failed' >> "$LOG_FILE"; then
    fail "The installer reported a failed step. See $INSTALL_LOG"
fi

# ===== Check the installation =====
STEP="Check installed packages"
rpm -q bolt-panel bolt-nginx bolt-php bolt-agent >> "$LOG_FILE" 2>&1
STEP="Reload systemd"
systemctl daemon-reload >> "$LOG_FILE" 2>&1
for service in bolt-nginx bolt-php bolt-agent rspamd; do
    STEP="Check $service"
    systemctl is-active --quiet "$service" >> "$LOG_FILE" 2>&1
    systemctl is-enabled --quiet "$service" >> "$LOG_FILE" 2>&1
done

# ===== License, hostname, certificate and password =====
if [ "$LICENSE_KEY" = "no" ]; then
    log "WARNING: Licensing was skipped. Activate the trial or license yourself."
else
    STEP="Set license key"
    bolt-cli set-license-key "$LICENSE_KEY" --no-interaction >> "$LOG_FILE" 2>&1
    STEP="Verify license"
    bolt-cli revalidate-license --no-interaction >> "$LOG_FILE" 2>&1
    log "License verified."
fi
unset LICENSE_KEY

STEP="Set AdminBolt hostname"
hostnamectl set-hostname "$SERVER_NAME" >> "$LOG_FILE" 2>&1
printf '%s\n' "$SERVER_NAME" 'yes' | timeout 300 bolt-cli change-hostname >> "$LOG_FILE" 2>&1
STEP="Check hostname"
actual_url=$(bolt-cli admin-url --no-interaction 2>> "$LOG_FILE" | tail -n 1)
if [ "$actual_url" != "$PANEL_URL" ]; then
    fail "AdminBolt reports $actual_url instead of $PANEL_URL."
fi
current_hostname=$(hostnamectl --static 2>> "$LOG_FILE")
if [ "$current_hostname" != "$SERVER_NAME" ]; then
    fail "The Linux hostname is $current_hostname instead of $SERVER_NAME."
fi

STEP="Request hostname certificate"
bolt-cli run-hostname-auto-ssl --no-interaction >> "$LOG_FILE" 2>&1

if [ "$ADMIN_PASSWORD" = "" ]; then
    STEP="Generate admin password"
    ADMIN_PASSWORD=$(openssl rand -hex 16 2>> "$LOG_FILE")
fi
STEP="Set admin password"
# --password-stdin keeps the password out of the process list.
printf '%s\n' "$ADMIN_PASSWORD" | bolt-cli set-admin-password --password-stdin --no-interaction --quiet >> "$LOG_FILE" 2>&1

STEP="Finish setup"
log "Setup checks passed."

if [ "$VERBOSE" = "yes" ]; then
    echo
    echo "===== ADMINBOLT LOGIN DETAILS ====="
    echo "User:     admin"
    echo "Password: $ADMIN_PASSWORD"
    echo "Hostname: $SERVER_NAME"
    echo "URL:      $PANEL_URL"
    echo "Files:    $RUN_DIR"
    echo "Change this temporary password at first login."
fi

STEP="Record completed installation"
printf '%s\n' "$SERVER_NAME" > "$RUN_DIR/install.complete" 2>> "$LOG_FILE"
