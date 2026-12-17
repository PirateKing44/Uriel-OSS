# Uriel Control

Run from this folder with Node.js 22.17 or later. Use an HTTPS URL you control, or a loopback address during local setup.

```sh
npm install --ignore-scripts
node --test
node cli.js login http://127.0.0.1:25808 admin
node cli.js list-projects
node cli.js mcp-config
```

Login prompts for the password. Credentials are stored under `~/.config/uriel-oss-control`. Protect that directory. Use `node cli.js logout` to remove the local login. Treat local shell access as access to the account.

The printed MCP configuration starts a read-only stdio client. Review its allowed tools before granting access. The optional HTTP transport and write tools require explicit setup. Never share your session file or expose a connector to the public internet.
