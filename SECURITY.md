# Security Policy

## Supported versions

Security fixes land on the latest release and on `main`. Older releases are not patched; please update first and check whether the issue still reproduces.

| Version | Supported |
| --- | --- |
| Latest release | Yes |
| `main` | Yes |
| Older releases | No |

## Reporting a vulnerability

**Please do not open a public issue, discussion or pull request for a security problem.**

Report it privately through GitHub Security Advisories:

1. Go to the repository's **Security** tab.
2. Click **Report a vulnerability**.
3. Describe the issue, the affected version, and steps to reproduce. A proof of concept helps.

Only the maintainers can see the report. We aim to acknowledge it within 7 days, agree on a fix and disclosure timeline with you, and credit you in the advisory unless you prefer to stay anonymous.

When you share logs or a support bundle, **redact** API keys, tokens, passwords, cookies, hostnames, IP addresses and library contents first.

## What counts

In scope, for example:

- Credentials (API keys, passwords, tokens, cookies) leaking to disk in clear text outside the intended store, to logs, to crash reports, or to a host other than the service they belong to
- Requests sent to a server the user did not configure
- TLS validation being skipped when the user did not opt in to "Allow invalid certificates"
- Malicious server responses, `magnet:` links, `.torrent` files, deep links (`pilothouse://…`) or imported backups leading to code execution, file overwrite or data exfiltration
- Weaknesses in the CI scripts or workflows of this repository

Out of scope: vulnerabilities in the services Pilothouse talks to (Radarr, Sonarr, Plex, qBittorrent…), which should be reported to those projects, and issues that require an attacker who already controls the user's Mac account.

## How Pilothouse handles your data

- **No telemetry.** Pilothouse sends no analytics, crash reports or usage data anywhere. It talks only to the servers you configure, plus the third-party services those servers themselves rely on (for example TMDB/TVDB artwork, plex.tv sign-in).
- **Credentials stay local.** Connection settings, API keys and passwords are stored only on your Mac (`~/Library/Application Support/Pilothouse/`, readable only by your user). Moving them to the macOS Keychain is planned once releases are signed with a Developer ID (see `docs/ROADMAP.md` §4.6 and §14.5).
- **No accounts, no cloud.** There is no Pilothouse server. Support bundles are exported locally and never uploaded.
- **Logs are redacted.** Keys and tokens are stripped before anything is logged.
