# AdminBolt deployment

Scripts to install [AdminBolt](https://docs.adminbolt.com/) on a fresh server and check that it is ready for a customer.

| Script | Purpose |
| --- | --- |
| `deploy-adminbolt.sh` | Installs and configures AdminBolt |
| `check-adminbolt.sh` | Ready check: verifies the server is usable, optionally cleans up |

> Status: not yet confirmed on a fresh VM. Do not use for production servers yet.

## Prerequisites

- Fresh AlmaLinux 9 or Rocky Linux 9 server, run as root
- At least 2 GB RAM, 2 CPU cores, 20 GB free disk on `/`
- Port 8443 free
- A DNS A record for the hostname pointing to the server (needed for the certificate)
- An AdminBolt license key, or `no` to activate a license or trial yourself later

The deploy script checks the OS, RAM, CPU, disk, tools and port before it changes anything.

## Install

```bash
bash deploy-adminbolt.sh -n adminbolt.example.com -l LICENSE_KEY -v
```

| Option | Meaning |
| --- | --- |
| `-n` | Full server hostname (required) |
| `-l` | License key, or `no` to skip licensing (required) |
| `-p` | Admin password. Required in quiet mode; with `-v` a password is generated |
| `-v` | Show progress, installer output and login details |
| `-h` | Show help |

Quiet mode (no `-v`) prints one line: `SUCCESS: ...` or `FAILED: <reason>`.

What it does: checks requirements, downloads and runs the official installer, checks packages and services, applies the license, sets the hostname, requests the hostname certificate and sets the admin password. The admin password is temporary and must be changed at first login.

Files are kept in `/root/install/adminbolt/<date_time>/`:

| File | Content |
| --- | --- |
| `setup.log` | Log of this script |
| `install.log` | Output of the vendor installer |
| `adminbolt-install.sh` | Downloaded vendor installer |
| `deploy-adminbolt.sh` | Copy of the script that ran |
| `install.complete` | Hostname; written only when every step finished |

## Ready check

```bash
bash check-adminbolt.sh -n adminbolt.example.com
```

Prints one line of JSON in the shared [check output format](docs/check-output-format.md) and exits with 0 (`success`), 1 (`fail`) or 2 (`error`: the check could not run):

```json
{"format_version":1,"app":"adminbolt","host":"adminbolt.example.com","status":"fail","time":"2026-12-03T11:40:00Z","errors":[{"code":"license_invalid","message":"License invalid"}],"warnings":[],"details":{"cleanup":"not requested"}}
```

| Code | Type | Meaning |
| --- | --- | --- |
| `deploy_incomplete` | error | No `install.complete` for this hostname: the deploy script did not finish |
| `package_missing` | error | A Bolt package (`bolt-panel`, `bolt-nginx`, `bolt-php`, `bolt-agent`) is not installed |
| `service_not_running` | error | `bolt-nginx`, `bolt-php`, `bolt-agent` or `rspamd` is not running |
| `service_not_enabled` | error | One of these services does not start at boot |
| `hostname_mismatch` | error | The Linux hostname differs from `-n` |
| `admin_url_mismatch` | error | AdminBolt's admin URL is not `https://<hostname>:8443` |
| `license_missing` | error | No license key stored |
| `license_server_unreachable` | error | The license server could not be reached |
| `license_invalid` | error | The license is invalid |
| `license_check_failed` | error | `bolt-cli revalidate-license` failed in another way |
| `dns_not_resolving` | error | The hostname does not resolve in DNS |
| `https_failed` | error | No HTTPS answer on port 8443, or the certificate is not trusted for the hostname |
| `https_bad_status` | error | The panel answers with an HTTP error status |
| `dns_not_local` | warning | The hostname resolves to an IP that is not on this server (fine behind NAT) |

| Option | Meaning |
| --- | --- |
| `-n` | Full server hostname used for the deployment (required) |
| `-c` | Remove the installer copies after a successful check. Logs and `install.complete` are kept |
| `-v` | Show each check and its result on stderr, for troubleshooting. The JSON stays on stdout |
| `-h` | Show help |

`details.cleanup` is `not requested`, `done`, or `skipped because checks failed`.

To see exactly which command fails, run `bash -x check-adminbolt.sh -n <hostname>`: Bash prints every line before it runs it.

It does not prove the panel is reachable from the internet or that a customer can sign in. Do that once by hand: open `https://<hostname>:8443` from outside and sign in.

## Known limitations

- `bolt-cli change-hostname` has no documented non-interactive option; the script answers its prompts through a pipe.
- The installer's success message is not documented; the script looks for the text seen in a manual install.
- `-p` and `-l` values are visible in the shell history and process list while the script runs.
