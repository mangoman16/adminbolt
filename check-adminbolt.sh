#!/bin/bash
# Ready check for an AdminBolt server. Run it as root on the server after deploy-adminbolt.sh.
# Example: bash check-adminbolt.sh -n adminbolt.example.com
# Add -c to remove the downloaded installer copies, but only when every check passed.
#
# Output: one line of JSON in the shared check format, see docs/check-output-format.md.
# Exit code: 0 = success, 1 = fail (not ready), 2 = error (the check could not run).
#
# No set -e here: checks are expected to fail sometimes, and we want to collect every error.

APP="adminbolt"
SERVER_NAME=""
CLEANUP="no"
CLEANUP_RESULT="not requested"
ERRORS=()    # Bash array of JSON objects, one per failed check
WARNINGS=()  # Bash array of JSON objects, for problems that do not make the app unusable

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

# Add an error. $1 = short code for programs, $2 = message for people.
fail() {
    ERRORS+=("{\"code\":\"$(json_escape "$1")\",\"message\":\"$(json_escape "$2")\"}")
}

# Add a warning. Same arguments as fail.
warn() {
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
    printf '{"format_version":1,"app":"%s","host":"%s","status":"%s","time":"%s","errors":%s,"warnings":%s,"details":{"cleanup":"%s"}}\n' \
        "$APP" \
        "$(json_escape "$SERVER_NAME")" \
        "$1" \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
        "$(json_list "${ERRORS[@]}")" \
        "$(json_list "${WARNINGS[@]}")" \
        "$CLEANUP_RESULT"
}

usage() {
    echo "Usage: bash check-adminbolt.sh -n hostname [-c]"
    echo "  -n  Full server hostname used for the deployment"
    echo "  -c  Clean up installer copies after a successful check (logs are kept)"
    echo "  -h  Show this help"
}

# ===== Read and check the options =====
while getopts ":n:ch" option; do
    case "$option" in
        n)
            SERVER_NAME="$OPTARG"
            ;;
        c)
            CLEANUP="yes"
            ;;
        h)
            usage
            exit 0
            ;;
        :)
            fail "missing_option_value" "Option -$OPTARG needs a value"
            ;;
        *)
            fail "unknown_option" "Unknown option -$OPTARG"
            ;;
    esac
done

if [ "$SERVER_NAME" = "" ]; then
    fail "missing_hostname" "The -n hostname option is required"
fi
# A hostname only contains letters, digits, dots and hyphens.
case "$SERVER_NAME" in
    *[!a-zA-Z0-9.-]*)
        fail "invalid_hostname" "The value after -n is not a valid hostname"
        ;;
esac
if [ "$(id -u)" -ne 0 ]; then
    fail "not_root" "Please run this as root"
fi
# Problems with how the check was started are status "error", not "fail".
if [ "${#ERRORS[@]}" -gt 0 ]; then
    print_result error
    exit 2
fi

PANEL_URL="https://$SERVER_NAME:8443"

# ===== Checks =====

# 1. Did our deployment script reach its last step for this hostname?
if ! grep -Fxq "$SERVER_NAME" /root/install/adminbolt/*/install.complete 2>/dev/null; then
    fail "deploy_incomplete" "No install.complete for $SERVER_NAME under /root/install/adminbolt/"
fi

# 2. Are the AdminBolt packages installed?
for package in bolt-panel bolt-nginx bolt-php bolt-agent; do
    if ! rpm -q "$package" > /dev/null 2>&1; then
        fail "package_missing" "Package $package missing"
    fi
done

# 3. Are the services running and enabled at boot?
for service in bolt-nginx bolt-php bolt-agent rspamd; do
    if ! systemctl is-active --quiet "$service" 2>/dev/null; then
        fail "service_not_running" "Service $service is not running"
    fi
    if ! systemctl is-enabled --quiet "$service" 2>/dev/null; then
        fail "service_not_enabled" "Service $service is not enabled at boot"
    fi
done

# 4. Do Linux and AdminBolt use the expected hostname?
current_hostname=$(hostnamectl --static 2>/dev/null)
if [ "$current_hostname" != "$SERVER_NAME" ]; then
    fail "hostname_mismatch" "Linux hostname is '$current_hostname', expected $SERVER_NAME"
fi

actual_url=$(bolt-cli admin-url --no-interaction 2>/dev/null | tail -n 1)
if [ "$actual_url" != "$PANEL_URL" ]; then
    fail "admin_url_mismatch" "AdminBolt admin URL is '$actual_url', expected $PANEL_URL"
fi

# 5. Is the license valid? Exit codes are documented for revalidate-license.
bolt-cli revalidate-license --no-interaction > /dev/null 2>&1
license_result=$?
case "$license_result" in
    0) ;;
    3) fail "license_missing" "No license key stored" ;;
    4) fail "license_server_unreachable" "License server unreachable" ;;
    6) fail "license_invalid" "License invalid" ;;
    *) fail "license_check_failed" "License check failed (exit code $license_result)" ;;
esac

# 6. Does the hostname resolve, and to this server?
# A server behind NAT does not have its public IP on an interface, so a mismatch is only a warning.
dns_ip=$(getent ahostsv4 "$SERVER_NAME" | awk 'NR == 1 { print $1 }')
if [ "$dns_ip" = "" ]; then
    fail "dns_not_resolving" "$SERVER_NAME does not resolve in DNS"
elif ! hostname -I | tr ' ' '\n' | grep -Fxq "$dns_ip"; then
    warn "dns_not_local" "$SERVER_NAME resolves to $dns_ip, which is not on this server's interfaces (fine behind NAT, otherwise wrong)"
fi

# 7. Does the panel answer over HTTPS with a trusted certificate for the hostname?
# --resolve sends the request to this server directly, so the result does not depend on DNS or NAT.
# curl checks the certificate itself: an expired, self-signed or wrong-name certificate fails here.
http_code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 --noproxy '*' \
    --resolve "$SERVER_NAME:8443:127.0.0.1" "$PANEL_URL/" 2>/dev/null)
curl_result=$?
if [ "$curl_result" -ne 0 ]; then
    fail "https_failed" "$PANEL_URL failed (curl exit code $curl_result; 60 means the certificate is not trusted)"
else
    case "$http_code" in
        2??|3??) ;;
        *) fail "https_bad_status" "$PANEL_URL answers with HTTP $http_code" ;;
    esac
fi

# ===== Result =====
if [ "${#ERRORS[@]}" -gt 0 ]; then
    if [ "$CLEANUP" = "yes" ]; then
        CLEANUP_RESULT="skipped because checks failed"
    fi
    print_result fail
    exit 1
fi

# 8. Optional cleanup, only on a ready server.
# We remove only the installer copies. Logs and install.complete stay as evidence,
# and this check needs install.complete the next time it runs.
if [ "$CLEANUP" = "yes" ]; then
    rm -f /root/install/adminbolt/*/adminbolt-install.sh  # downloaded by deploy-adminbolt.sh
    rm -f /root/adminbolt-installer.sh                    # copy the vendor installer may leave behind
    CLEANUP_RESULT="done"
fi

print_result success
exit 0
