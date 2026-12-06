#!/bin/bash
# Example: bash check-adminbolt.sh -n admin-bolt.example.com -v
#
# Ready check for an AdminBolt server. Run it as root on the server after deploy-adminbolt.sh.
# It prints one line of JSON in the shared check format, see docs/check-output-format.md.
# Exit code: 0 = success, 1 = fail (not ready), 2 = error (the check could not run).
#
# No set -e here: checks are expected to fail sometimes, and we want to collect every error.

VERBOSE="no"
CLEANUP="no"
CLEANUP_RESULT="not requested"
ERRORS=()    # list of JSON objects, one per failed check
WARNINGS=()  # list of JSON objects, for problems that do not make the server unusable

# With -v, show progress on screen. It goes to stderr, so stdout only has the JSON result.
log() {
    local message="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    if [ "$VERBOSE" = "yes" ]; then
        printf '%s\n' "$message" >&2
    fi
}

# ===== JSON helpers (the same in every check script) =====

# Make text safe inside a JSON string.
json_escape() {
    local text="$1"
    text="${text//\\/\\\\}"      # \  becomes \\
    text="${text//\"/\\\"}"      # "  becomes \"
    text="${text//$'\n'/\\n}"    # newline becomes \n
    text="${text//$'\r'/\\r}"    # carriage return becomes \r
    text="${text//$'\t'/\\t}"    # tab becomes \t
    # JSON does not allow other control characters, so remove them.
    printf '%s' "$text" | tr -d '\001-\010\013\014\016-\037'
}

# Record an error and keep going. $1 = short code for programs, $2 = message for people.
# Unlike fail() in deploy-adminbolt.sh, this does not stop the script:
# the check runs every test and reports all errors at the end.
add_error() {
    log "ERROR: $2 ($1)"
    ERRORS+=("{\"code\":\"$(json_escape "$1")\",\"message\":\"$(json_escape "$2")\"}")
}

# Record a warning. Same arguments as add_error.
add_warning() {
    log "WARNING: $2 ($1)"
    WARNINGS+=("{\"code\":\"$(json_escape "$1")\",\"message\":\"$(json_escape "$2")\"}")
}

# Join the arguments with commas inside [ ], for example: [{...},{...}]
json_list() {
    local list=""
    local item
    for item in "$@"; do
        if [ "$list" != "" ]; then
            list="$list,"
        fi
        list="$list$item"
    done
    printf '[%s]' "$list"
}

# Print the result as one line of JSON. $1 = success, fail or error.
print_result() {
    printf '{"format_version":1,"app":"adminbolt","host":"%s","status":"%s","time":"%s","errors":%s,"warnings":%s,"details":{"cleanup":"%s"}}\n' \
        "$(json_escape "$SERVER_NAME")" \
        "$1" \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
        "$(json_list "${ERRORS[@]}")" \
        "$(json_list "${WARNINGS[@]}")" \
        "$CLEANUP_RESULT"
}

usage() {
    echo "Usage: bash check-adminbolt.sh -n hostname [-c] [-v]"
    echo "  -n  Full server hostname used for the deployment"
    echo "  -c  Clean up installer copies after a successful check (logs are kept)"
    echo "  -v  Show each check and its result (on stderr; the JSON stays on stdout)"
    echo "  -h  Show this help"
}

# ===== Read and check the options =====
SERVER_NAME=""

# -n needs a value.
while getopts ":n:cvh" option; do
    case "$option" in
        n)
            if [ "$SERVER_NAME" != "" ]; then
                add_error "duplicate_option" "Use -n only once."
            fi
            SERVER_NAME="$OPTARG"
            ;;
        c)
            CLEANUP="yes"
            ;;
        v)
            VERBOSE="yes"
            ;;
        h)
            usage
            exit 0
            ;;
        :)
            add_error "missing_option_value" "Option -$OPTARG needs a value."
            ;;
        \?)
            add_error "unknown_option" "Unknown option -$OPTARG."
            ;;
    esac
done

shift "$((OPTIND - 1))"
if [ "$#" -ne 0 ]; then
    add_error "unexpected_argument" "Unexpected argument. Use -n for the hostname."
fi
if [ "$SERVER_NAME" = "" ]; then
    add_error "missing_hostname" "The -n hostname option is required."
fi

# A hostname only contains letters, digits, dots and hyphens, and does not start with -.
case "$SERVER_NAME" in
    -* | *[!a-zA-Z0-9.-]*)
        add_error "invalid_hostname" "The value after -n must be a hostname."
        ;;
esac

if [ "$(whoami 2>/dev/null)" != "root" ]; then
    add_error "not_root" "Please run this as root."
fi

# Problems with how the check was started are status "error", not "fail".
if [ "${#ERRORS[@]}" -gt 0 ]; then
    print_result error
    exit 2
fi

PANEL_URL="https://$SERVER_NAME:8443"
log "Starting ready check for $SERVER_NAME."

# ===== Check the deployment =====

# 1. Did deploy-adminbolt.sh reach its last step for this hostname?
log "Checking install.complete."
if grep -Fxq "$SERVER_NAME" /root/install/adminbolt/*/install.complete 2>/dev/null; then
    log "OK: install.complete found."
else
    add_error "deploy_incomplete" "No install.complete for $SERVER_NAME under /root/install/adminbolt/."
fi

# 2. Are the AdminBolt packages installed?
log "Checking packages."
for package in bolt-panel bolt-nginx bolt-php bolt-agent; do
    if rpm -q "$package" > /dev/null 2>&1; then
        log "OK: Package $package is installed."
    else
        add_error "package_missing" "Package $package is missing."
    fi
done

# 3. Are the services running and enabled at boot?
log "Checking services."
for service in bolt-nginx bolt-php bolt-agent rspamd; do
    if systemctl is-active --quiet "$service" 2>/dev/null; then
        log "OK: Service $service is running."
    else
        add_error "service_not_running" "Service $service is not running."
    fi
    if systemctl is-enabled --quiet "$service" 2>/dev/null; then
        log "OK: Service $service is enabled at boot."
    else
        add_error "service_not_enabled" "Service $service is not enabled at boot."
    fi
done

# ===== Check hostname and license =====

# 4. Do Linux and AdminBolt use the expected hostname?
log "Checking hostnames."
current_hostname=$(hostnamectl --static 2>/dev/null)
if [ "$current_hostname" = "$SERVER_NAME" ]; then
    log "OK: Linux hostname is $SERVER_NAME."
else
    add_error "hostname_mismatch" "The Linux hostname is '$current_hostname' instead of $SERVER_NAME."
fi

actual_url=$(bolt-cli admin-url --no-interaction 2>/dev/null | tail -n 1)
if [ "$actual_url" = "$PANEL_URL" ]; then
    log "OK: AdminBolt admin URL is $PANEL_URL."
else
    add_error "admin_url_mismatch" "AdminBolt reports '$actual_url' instead of $PANEL_URL."
fi

# 5. Is the license valid? The exit codes of revalidate-license are documented.
log "Checking license."
bolt-cli revalidate-license --no-interaction > /dev/null 2>&1
license_result=$?
case "$license_result" in
    0)
        log "OK: License is valid."
        ;;
    3)
        add_error "license_missing" "No license key is stored."
        ;;
    4)
        add_error "license_server_unreachable" "The license server is unreachable."
        ;;
    6)
        add_error "license_invalid" "The license is invalid."
        ;;
    *)
        add_error "license_check_failed" "The license check failed (exit code $license_result)."
        ;;
esac

# ===== Check DNS and HTTPS =====

# 6. Does the hostname resolve, and to this server?
# A server behind NAT does not have its public IP on an interface, so a mismatch is only a warning.
log "Checking DNS."
dns_ip=$(getent ahostsv4 "$SERVER_NAME" | awk 'NR == 1 { print $1 }')
if [ "$dns_ip" = "" ]; then
    add_error "dns_not_resolving" "$SERVER_NAME does not resolve in DNS."
elif hostname -I | tr ' ' '\n' | grep -Fxq "$dns_ip"; then
    log "OK: $SERVER_NAME resolves to $dns_ip on this server."
else
    add_warning "dns_not_local" "$SERVER_NAME resolves to $dns_ip, which is not on this server's interfaces (fine behind NAT, otherwise wrong)."
fi

# 7. Does the panel answer over HTTPS with a trusted certificate for the hostname?
# --resolve sends the request to this server directly, so the result does not depend on DNS or NAT.
# curl checks the certificate itself: an expired, self-signed or wrong-name certificate fails here.
log "Checking HTTPS."
http_code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 --noproxy '*' \
    --resolve "$SERVER_NAME:8443:127.0.0.1" "$PANEL_URL/" 2>/dev/null)
curl_result=$?
if [ "$curl_result" -ne 0 ]; then
    add_error "https_failed" "$PANEL_URL failed (curl exit code $curl_result; 60 means the certificate is not trusted)."
else
    case "$http_code" in
        2?? | 3??)
            log "OK: $PANEL_URL answers with HTTP $http_code and a trusted certificate."
            ;;
        *)
            add_error "https_bad_status" "$PANEL_URL answers with HTTP $http_code."
            ;;
    esac
fi

# ===== Result =====
if [ "${#ERRORS[@]}" -gt 0 ]; then
    if [ "$CLEANUP" = "yes" ]; then
        CLEANUP_RESULT="skipped because checks failed"
    fi
    log "Not ready: ${#ERRORS[@]} error(s)."
    print_result fail
    exit 1
fi

# 8. Optional cleanup, only on a ready server.
# We remove only the installer copies. Logs and install.complete stay as evidence,
# and this check needs install.complete the next time it runs.
if [ "$CLEANUP" = "yes" ]; then
    log "Removing installer copies."
    rm -f /root/install/adminbolt/*/adminbolt-install.sh  # downloaded by deploy-adminbolt.sh
    rm -f /root/adminbolt-installer.sh                    # copy the vendor installer may leave behind
    CLEANUP_RESULT="done"
fi

log "Ready."
print_result success
exit 0
