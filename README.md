# Uriel

Run coding agents on a Mac you control. Work in project chats and isolated Git worktrees, review changes, and respond to agent requests from macOS, a browser or a paired iPhone.

**Source preview.** This repository contains the desktop app, the self-hosted service, the native iOS client and an optional command-line connector. There is no shared login or hosted service. A signed public Mac installer and external TestFlight link are pending verification. Use your own machine and accounts.

[Download source](https://github.com/PirateKing44/Uriel-OSS/archive/refs/heads/main.zip) · [Build for iPhone and iPad](apps/apple/README.md) · [Security](SECURITY.md) · [Licenses](THIRD_PARTY_NOTICES.md)

## Choose how to run Uriel

- **One Mac.** Build the desktop app and use it locally. It starts its own backend.
- **Mac plus iPhone or browser.** Run the standalone host below on the Mac that holds your projects. Connect your clients to that host. Local desktop mode has a separate database.
- **An MCP client or terminal.** Use the [optional connector](scripts/uriel-control/README.md) with your host. Its local MCP interface defaults to read-only tools.

The Mac account that runs Uriel determines which repositories, files and agent logins it can access. Start with a dedicated user and a disposable project. Review each permission request. Keep the Mac awake while working remotely.

## Build on Apple silicon

Install Xcode 26 and its command-line tools, Rust through rustup, Node.js 22.17 or later, Bun 1.3.14 and Python 3. The Rust workspace pins its toolchain. Use a clean checkout with no local secrets or signing files. Builds download dependencies and a managed Node runtime. Sign in to your preferred supported agent on the host separately.

For a development build, run the following from the repository root. The scan list stays outside the source tree. Add any personal machine names, domains and directory prefixes you want to check, one per line.

```zsh
umask 077
work="$(mktemp -d)"
printf '%s\n' "$HOME" "$(hostname)" > "$work/private-markers"
export URIELOSS_PRIVATE_IDENTIFIER_FILE="$work/private-markers"
export URIELOSS_VERSION=0.1.0
export URIELOSS_MAC_SIGN_IDENTITY=-
./scripts/build-macos-public.sh "$work/release"
python3 scripts/smoke-host.py "$work/release/host"
```

Open `$work/release/Uriel.app` for local use. An ad-hoc build is for your own development Mac. Keep any existing Uriel installation separate. Never disable Gatekeeper to run someone else’s build.

## Set up a host

Place the entire built `host` directory in a permanent location. Run these commands from that directory on a clean Mac account. The first command initializes the built-in admin password with a hidden prompt. Use a new, unique password. Choose a fresh data directory and keep it out of cloud sync and Git.

```zsh
umask 077
data="$HOME/Library/Application Support/Uriel OSS/Host"
mkdir -p "$data"
./bundled-aioncore/darwin-arm64/aioncore --data-dir "$data" user set-password
./aionui-web start --data-dir "$data" --no-open --port 25808
```

Open [the local host](http://127.0.0.1:25808) and sign in as `admin`. Create a project and confirm a chat works before enabling remote access. Stop the foreground process with Control-C.

For automatic startup after login, run `./aionui-web install-service --data-dir "$data"` from the permanent host folder. Check it with `./aionui-web service-status`. Run `./aionui-web uninstall-service` to remove the service. Your data remains in the directory above. Keep an offline backup before upgrading. Stop the service before replacing files or restoring data.

## Connect another device

Keep the host bound to loopback. Put an HTTPS endpoint on a private network you control in front of it, with WebSocket support. For example, with Tailscale installed on your own devices, use [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) to proxy to `http://127.0.0.1:25808`. Limit access to the devices that need it. Avoid public tunnels and router port forwarding. For HTTPS-only deployments, run the foreground host with `AIONUI_HTTPS=true` and access it via HTTPS.

Enter your own HTTPS URL in the iOS setup screen. To use another Mac as a remote client, launch its app executable with `--connect https://your-host.example.com`, replacing the example with your private URL. Recheck the address before entering your password. The app does not need your agent provider keys on the phone. Automatic desktop updates from a paired host require explicit opt-in. Use reviewed manual releases by default.

## Contribute

See [the contribution guide](CONTRIBUTING.md). The project is based on [AionUi](https://github.com/iOfficeAI/AionUi) and [AionCore](https://github.com/iOfficeAI/AionCore). See the [Apache 2.0 license](LICENSE), [NOTICE](NOTICE) and [third-party notices](THIRD_PARTY_NOTICES.md). External products, trademarks and services retain their own terms.
