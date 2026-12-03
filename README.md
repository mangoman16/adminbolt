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

Prints one line of JSON and exits with 0 (success), 1 (a check failed) or 2 (wrong usage):

```json
{"status":"success","hostname":"adminbolt.example.com","errors":[],"warnings":[],"cleanup":"not requested"}
{"status":"fail","hostname":"adminbolt.example.com","errors":["License invalid","Service rspamd is not running"],"warnings":[],"cleanup":"not requested"}
```

| Field | Meaning |
| --- | --- |
| `status` | `success` or `fail` |
| `errors` | One message per failed check; empty on success |
| `warnings` | Problems that do not fail the check, e.g. DNS behind NAT |
| `cleanup` | `not requested`, `done`, or `skipped because checks failed` |

It verifies:

- the deploy script finished for this hostname (`install.complete`)
- the AdminBolt packages are installed
- `bolt-nginx`, `bolt-php`, `bolt-agent` and `rspamd` are running and enabled
- the Linux hostname and the AdminBolt admin URL match the hostname
- the license is valid (`bolt-cli revalidate-license`)
- the hostname resolves in DNS (a warning if it is not one of this server's IPs, e.g. behind NAT)
- the panel answers over HTTPS on port 8443 with a trusted certificate for the hostname

Add `-c` to remove the installer copies after a successful check. Logs and `install.complete` are kept.

It does not prove the panel is reachable from the internet or that a customer can sign in. Do that once by hand: open `https://<hostname>:8443` from outside and sign in.

## Known limitations

- `bolt-cli change-hostname` has no documented non-interactive option; the script answers its prompts through a pipe.
- The installer's success message is not documented; the script looks for the text seen in a manual install.
- `-p` and `-l` values are visible in the shell history and process list while the script runs.
