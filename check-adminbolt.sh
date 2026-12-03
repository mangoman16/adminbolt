#!/bin/bash
# Ready check for an AdminBolt server. Run it as root on the server after deploy-adminbolt.sh.
# Example: bash check-adminbolt.sh -n adminbolt.example.com
# Add -c to remove the downloaded installer copies, but only when every check passed.
# Exit code: 0 = ready, 1 = at least one check failed, 2 = wrong usage.
#
# No set -e here: checks are expected to fail sometimes, and we want to see every result.

SERVER_NAME=""
CLEANUP="no"
FAILED="no"

ok() {
    echo "OK    $*"
}

fail() {
    echo "FAIL  $*"
    FAILED="yes"
}

warn() {
    echo "WARN  $*"
}

usage() {
    echo "Usage: bash check-adminbolt.sh -n hostname [-c]"
    echo "  -n  Full server hostname used for the deployment"
    echo "  -c  Clean up installer copies after a successful check (logs are kept)"
    echo "  -h  Show this help"
}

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
        *)
            usage
            exit 2
            ;;
    esac
done

if [ "$SERVER_NAME" = "" ]; then
    usage
    exit 2
fi
if [ "$(id -u)" -ne 0 ]; then
    echo "Please run this as root."
    exit 2
fi

PANEL_URL="https://$SERVER_NAME:8443"
echo "Checking AdminBolt on $SERVER_NAME"

# 1. Did our deployment script reach its last step for this hostname?
if grep -Fxq "$SERVER_NAME" /root/install/admin_bolt/*/install.complete 2>/dev/null; then
    ok "Deployment finished (install.complete found)"
else
    fail "No install.complete for $SERVER_NAME under /root/install/admin_bolt/"
fi

# 2. Are the AdminBolt packages installed?
for package in bolt-panel bolt-nginx bolt-php bolt-agent; do
    if rpm -q "$package" > /dev/null 2>&1; then
        ok "Package $package installed"
    else
        fail "Package $package missing"
    fi
done

# 3. Are the services running and enabled at boot?
for service in bolt-nginx bolt-php bolt-agent rspamd; do
    if systemctl is-active --quiet "$service" 2>/dev/null && systemctl is-enabled --quiet "$service" 2>/dev/null; then
        ok "Service $service active and enabled"
    else
        fail "Service $service not active or not enabled"
    fi
done

# 4. Do Linux and AdminBolt use the expected hostname?
current_hostname=$(hostnamectl --static 2>/dev/null)
if [ "$current_hostname" = "$SERVER_NAME" ]; then
    ok "Linux hostname is $SERVER_NAME"
else
    fail "Linux hostname is '$current_hostname', expected $SERVER_NAME"
fi

actual_url=$(bolt-cli admin-url --no-interaction 2>/dev/null | tail -n 1)
if [ "$actual_url" = "$PANEL_URL" ]; then
    ok "AdminBolt admin URL is $PANEL_URL"
else
    fail "AdminBolt admin URL is '$actual_url', expected $PANEL_URL"
fi

# 5. Is the license valid? Exit codes are documented for revalidate-license.
bolt-cli revalidate-license --no-interaction > /dev/null 2>&1
license_result=$?
case "$license_result" in
    0) ok "License valid" ;;
    3) fail "No license key stored" ;;
    4) fail "License server unreachable" ;;
    6) fail "License invalid" ;;
    *) fail "License check failed (exit code $license_result)" ;;
esac

# 6. Does the hostname resolve, and to this server?
# A server behind NAT does not have its public IP on an interface, so a mismatch is only a warning.
dns_ip=$(getent ahostsv4 "$SERVER_NAME" | awk 'NR == 1 { print $1 }')
if [ "$dns_ip" = "" ]; then
    fail "DNS: $SERVER_NAME does not resolve"
elif hostname -I | tr ' ' '\n' | grep -Fxq "$dns_ip"; then
    ok "DNS: $SERVER_NAME resolves to $dns_ip (this server)"
else
    warn "DNS: $SERVER_NAME resolves to $dns_ip, which is not on this server's interfaces (fine behind NAT, otherwise wrong)"
fi

# 7. Does the panel answer over HTTPS with a trusted certificate for the hostname?
# --resolve sends the request to this server directly, so the result does not depend on DNS or NAT.
# curl checks the certificate itself: an expired, self-signed or wrong-name certificate fails here.
http_code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 --noproxy '*' \
    --resolve "$SERVER_NAME:8443:127.0.0.1" "$PANEL_URL/" 2>/dev/null)
curl_result=$?
if [ "$curl_result" -ne 0 ]; then
    fail "HTTPS: $PANEL_URL failed (curl exit code $curl_result; 60 means the certificate is not trusted)"
else
    case "$http_code" in
        2??|3??) ok "HTTPS: $PANEL_URL answers with HTTP $http_code and a trusted certificate" ;;
        *) fail "HTTPS: $PANEL_URL answers with HTTP $http_code" ;;
    esac
fi

echo
if [ "$FAILED" = "yes" ]; then
    echo "NOT READY"
    if [ "$CLEANUP" = "yes" ]; then
        echo "Cleanup skipped: the installer files are kept for troubleshooting."
    fi
    exit 1
fi

# 8. Optional cleanup, only on a ready server.
# We remove only the installer copies. Logs and install.complete stay as evidence,
# and this check needs install.complete the next time it runs.
if [ "$CLEANUP" = "yes" ]; then
    rm -f /root/install/admin_bolt/*/adminbolt-install.sh  # downloaded by deploy-adminbolt.sh
    rm -f /root/adminbolt-installer.sh                     # copy the vendor installer may leave behind
    echo "Cleanup: removed installer copies. Logs are kept in /root/install/admin_bolt/."
fi

echo "READY"
echo "Also open $PANEL_URL from outside the server and sign in once to confirm."
exit 0
