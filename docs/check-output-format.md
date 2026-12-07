# Check output format

Every ready check script, for any application, prints its result in this format, so tools and people can read results from different apps the same way.

## Rules

- **One line of JSON on stdout.** Nothing else goes to stdout. Help text (`-h`) is the only exception. Progress and debug output (`-v`) goes to stderr.
- **The exit code matches `status`:**

  | Exit code | `status` | Meaning |
  | --- | --- | --- |
  | 0 | `success` | The application is ready for the customer |
  | 1 | `fail` | The check ran, and at least one check failed |
  | 2 | `error` | The check could not run (wrong options, not root, ...) |

- **Every field is always present.** Lists are empty (`[]`) when there is nothing to report.

## Fields

| Field | Type | Meaning |
| --- | --- | --- |
| `format_version` | number | Version of this format. Currently `1`. Increase it only for changes that break readers |
| `app` | string | Application name, lowercase, e.g. `adminbolt`, `n8n` |
| `host` | string | Hostname the check was run for |
| `status` | string | `success`, `fail` or `error` |
| `time` | string | When the check finished, UTC, ISO 8601: `2026-12-03T11:40:00Z` |
| `errors` | list | One object per failed check; empty when `status` is `success` |
| `warnings` | list | Problems that do not fail the check; may appear with any status |
| `details` | object | App-specific extra information; may be `{}` |

Each entry in `errors` and `warnings` is an object:

| Field | Meaning |
| --- | --- |
| `code` | Short, stable identifier for programs, `snake_case`, e.g. `license_invalid`. Do not rename existing codes |
| `message` | Explanation for people, may include values such as hostnames. May change at any time |

The same `code` may appear more than once, e.g. `package_missing` for two packages. The `message` says which one.

## Example

```json
{"format_version":1,"app":"adminbolt","host":"adminbolt.example.com","status":"fail","time":"2026-12-03T11:40:00Z","errors":[{"code":"license_invalid","message":"License invalid"}],"warnings":[{"code":"dns_not_local","message":"adminbolt.example.com resolves to 203.0.113.5, which is not on this server's interfaces"}],"details":{"cleanup":"not requested"}}
```

The same result, formatted for reading:

```json
{
  "format_version": 1,
  "app": "adminbolt",
  "host": "adminbolt.example.com",
  "status": "fail",
  "time": "2026-12-03T11:40:00Z",
  "errors": [
    {"code": "license_invalid", "message": "License invalid"}
  ],
  "warnings": [
    {"code": "dns_not_local", "message": "adminbolt.example.com resolves to 203.0.113.5, which is not on this server's interfaces"}
  ],
  "details": {"cleanup": "not requested"}
}
```

## Common codes

Use these codes for problems with how a check was started (status `error`), so they mean the same in every app:

| Code | Meaning |
| --- | --- |
| `missing_option_value` | An option was given without its value |
| `unknown_option` | An option the script does not know |
| `duplicate_option` | An option was given more than once |
| `unexpected_argument` | Extra text after the options |
| `missing_hostname` | The hostname option is missing |
| `invalid_hostname` | The hostname contains characters a hostname cannot have |
| `not_root` | The check must run as root |

Each application documents its own check codes in its README.

## Writing a check script in Bash

Copy the JSON helpers (`json_escape`, `add_error`, `add_warning`, `json_list`, `print_result`) from `check-adminbolt.sh`. Each script keeps its own copy, so a single file can be copied onto a server and run without anything else. `jq` is not needed.

`json_escape` escapes `\`, `"`, newlines, carriage returns and tabs, and removes other control characters. Text must be UTF-8.
