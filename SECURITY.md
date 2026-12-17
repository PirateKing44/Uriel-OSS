# Reporting security issues

Use **Security → Report a vulnerability** on the Uriel OSS repository when available. If the button is unavailable, open a public issue asking for a private contact channel without sharing any details. Never include hostnames, screenshots of real accounts, logs, credentials or reproduction steps in a public issue.

Include the version, operating system, affected feature, expected behavior and impact in your private report. Use a disposable local account and synthetic data. Only test systems that you control.

## Operating a host

Use a dedicated macOS account and grant access only to the projects you intend to share. Agents can run commands with that account’s permissions. Review access requests, especially for shell, file operations, connectors and merges. Treat project instructions, extensions and third-party skills as executable code. Keep unrestricted execution disabled unless you understand the consequences.

Start on loopback. Put remote access behind an authenticated private network and HTTPS. Do not forward the HTTP port from the internet. Use a unique host password. If a device or token is lost, change the host password and revoke active sessions. Remove access to the device from your private network.

## Maintainers

Review the exact source and dependencies before running a release build. Run pull requests on isolated GitHub-hosted runners only. Keep the signing account, Apple API keys and deployment hosts separate from pull-request jobs. Never grant a public workflow access to an operator machine. Review edits to workflows and the secret-scan baseline independently. Distribute only artifacts matched to a reviewed commit and verified with the platform’s signature checks.
