#!/bin/bash
# Example: bash deploy-adminbolt.sh -n admin-bolt.meintestsystem.com -l no -p 'YOUR_PASSWORD'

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

finish() {
    local result=$?
    if [ "$SHOW_RESULT" = "yes" ]; then
        if [ "$result" -eq 0 ]; then
            echo "SUCCESS: Installation steps completed."
        else
            echo "FAILED: $STEP."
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

umask 077

SERVER_NAME=""
LICENSE_KEY=""
ADMIN_PASSWORD=""

# -n, -l and -p need values.
while getopts ":n:l:p:vh" option; do
    case "$option" in
        n)
            if [ "$SERVER_NAME" != "" ]; then
                log "ERROR: Use -n only once."
                exit 1
            fi
            if [ "$OPTARG" = "" ]; then
                log "ERROR: -n needs a hostname."
                exit 1
            fi
            SERVER_NAME="$OPTARG"
            ;;
        l)
            if [ "$LICENSE_KEY" != "" ]; then
                log "ERROR: Use -l only once."
                exit 1
            fi
            if [ "$OPTARG" = "" ]; then
                log "ERROR: -l needs a license key or no."
                exit 1
            fi
            LICENSE_KEY="$OPTARG"
            ;;
        p)
            if [ "$ADMIN_PASSWORD" != "" ]; then
                log "ERROR: Use -p only once."
                exit 1
            fi
            if [ "$OPTARG" = "" ]; then
                log "ERROR: -p needs a password."
                exit 1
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
            log "ERROR: Option -$OPTARG needs a value."
            exit 1
            ;;
        \?)
            log "ERROR: Unknown option -$OPTARG."
            exit 1
            ;;
    esac
done

if [ "$VERBOSE" = "no" ]; then
    exec 2>/dev/null
fi

shift "$((OPTIND - 1))"
if [ "$#" -ne 0 ]; then
    log "ERROR: Unexpected argument. Use -n for the hostname, -l for the license and -p for the password."
    exit 1
fi
if [ "$SERVER_NAME" = "" ]; then
    log "ERROR: The -n hostname option is required."
    exit 1
fi
if [ "$LICENSE_KEY" = "" ]; then
    log "ERROR: The -l license option is required. Use -l no to skip licensing."
    exit 1
fi

case "$SERVER_NAME" in
    -*)
        log "ERROR: The value after -n must be a hostname."
        exit 1
        ;;
esac
case "$LICENSE_KEY" in
    -*)
        log "ERROR: The value after -l must be a license key or no."
        exit 1
        ;;
esac

if [ "$VERBOSE" = "no" ] && [ "$ADMIN_PASSWORD" = "" ]; then
    STEP="Quiet mode requires -p password, or use -v to generate and display one"
    exit 1
fi

PANEL_URL="https://$SERVER_NAME:8443"

if [ "$(whoami 2>/dev/null)" != "root" ]; then
    log "ERROR: Please run this as root."
    exit 1
fi

STEP="Create installation folder"
mkdir -p -m 700 /root/install/admin_bolt 2>> "$LOG_FILE"
RUN_DIR="/root/install/admin_bolt/$(date '+%Y-%m-%d_%H-%M-%S')"
mkdir -m 700 "$RUN_DIR" 2>> "$LOG_FILE"
LOG_FILE="$RUN_DIR/setup.log"
INSTALL_SCRIPT="$RUN_DIR/adminbolt-install.sh"
INSTALL_LOG="$RUN_DIR/install.log"

log "Starting setup for $SERVER_NAME. Files: $RUN_DIR"

STEP="Save a copy of this script"
cp -- "$0" "$RUN_DIR/deploy-adminbolt.sh" >> "$LOG_FILE" 2>&1
cd "$RUN_DIR" >> "$LOG_FILE" 2>&1

if command -v bolt-cli > /dev/null 2>&1; then
    log "ERROR: AdminBolt is already installed. Use the fresh snapshot."
    exit 1
fi

STEP="Download installer"
curl -fsSL --connect-timeout 10 --max-time 120 https://get.adminbolt.com/install.sh -o "$INSTALL_SCRIPT" 2>> "$LOG_FILE"
if [ ! -s "$INSTALL_SCRIPT" ]; then
    log "ERROR: The downloaded installer is empty."
    exit 1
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
    log "ERROR: The installer did not print its success message. See $INSTALL_LOG"
    exit 1
fi
if grep -Fi 'ERROR:' "$INSTALL_LOG" >> "$LOG_FILE"; then
    log "ERROR: The installer reported an error. See $INSTALL_LOG"
    exit 1
fi
if grep -Fi 'WARNING:' "$INSTALL_LOG" | grep -Fi 'failed' >> "$LOG_FILE"; then
    log "ERROR: The installer reported a failed step. See $INSTALL_LOG"
    exit 1
fi

STEP="Check installed packages"
rpm -q bolt-panel bolt-nginx bolt-php bolt-agent >> "$LOG_FILE" 2>&1
STEP="Reload systemd"
systemctl daemon-reload >> "$LOG_FILE" 2>&1
for service in bolt-nginx bolt-php bolt-agent rspamd; do
    STEP="Check $service"
    systemctl is-active --quiet "$service" >> "$LOG_FILE" 2>&1
    systemctl is-enabled --quiet "$service" >> "$LOG_FILE" 2>&1
done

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
    log "ERROR: AdminBolt reports $actual_url instead of $PANEL_URL."
    exit 1
fi
current_hostname=$(hostnamectl --static 2>> "$LOG_FILE")
if [ "$current_hostname" != "$SERVER_NAME" ]; then
    log "ERROR: The Linux hostname is $current_hostname instead of $SERVER_NAME."
    exit 1
fi

STEP="Request hostname certificate"
bolt-cli run-hostname-auto-ssl --no-interaction >> "$LOG_FILE" 2>&1

if [ "$ADMIN_PASSWORD" = "" ]; then
    STEP="Generate admin password"
    ADMIN_PASSWORD=$(openssl rand -hex 16 2>> "$LOG_FILE")
fi
STEP="Set admin password"
bolt-cli set-admin-password --password="$ADMIN_PASSWORD" --no-interaction --quiet >> "$LOG_FILE" 2>&1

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
