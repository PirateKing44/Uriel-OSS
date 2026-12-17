#!/bin/zsh
# Install an already-built Uriel OSS host as a loopback-only per-user LaunchAgent.
set -euo pipefail

host_binary="${1:?Usage: scripts/install-macos-host.sh /absolute/path/to/aionui-web [data-dir]}"
data_dir="${2:-$HOME/Library/Application Support/Uriel OSS/Host}"
[[ "$host_binary" = /* && -x "$host_binary" ]] || { print -u2 'Host binary must be an executable absolute path'; exit 2; }
[[ "$data_dir" = /* ]] || { print -u2 'Data directory must be absolute'; exit 2; }

# No --remote is passed. Add it only after configuring HTTPS and access controls.
exec "$host_binary" install-service --executable "$host_binary" --data-dir "$data_dir"
