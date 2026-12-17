---
name: connections
description: Find the API keys, logins and MCP connections this user already has. Use before asking for a key or token, saying one is missing, connecting a service, or adding a key to a project or a deployed site.
---

# Connections Skill

Keys live in `.env` files. Connections live in Claude Code, Codex, Hermes and
Grok Bot. Uriel has no key store of its own, so there is nothing to register
here: find what already exists and use it where it is.

## Find it first

Run the scan before you ask the user for anything. It prints names and file
paths, never values. `<skill-dir>` is the folder holding this file.

```
python3 -I <skill-dir>/scripts/scan.py                 # this project and shared keys, and connections
python3 -I <skill-dir>/scripts/scan.py stripe          # also look in the user's other projects
python3 -I <skill-dir>/scripts/scan.py stripe --root <project folder>
```

Pass `--root` when the work is in a different folder from the one you are in.

Use the first of these that works:

1. An MCP tool you already have in this chat.
2. A command-line login. Many CLIs are already signed in: run their `whoami`
   (for example `npx -y <package> whoami`).
3. A key in this project's `.env` files.
4. A shared key: one listed under "Shared".
5. A key the signed-in CLI or service can create for you, with the narrowest
   permission that does the job. Tell the user you made one and where it is.

Ask the user only when all five fail. Ask once, name the exact variable and the
`.env` file it belongs in, and let them put it there. Never ask for a key in chat.

## The right account

The same service often has a separate account per business or client. A key
listed under "Other projects" belongs to that project. Never use or copy one for
a different project unless the user says it is the same account. If you are not
sure which account a key belongs to, check with a read-only call before writing
anything with it.

## Use it

- Read only the variable you need, at the moment you need it. Do not source a
  whole `.env` file, and do not print, log, echo or repeat a value in chat.
- Pass it through the environment or standard input, not as a command argument.
- A local project reads its own `.env`. If you add a key there, make sure git
  ignores the file first (`git check-ignore -q .env`), and keep it private
  (`chmod 600`).
- A deployed site cannot read this computer's files, so the host needs its own
  copy of the variable. When the user asked you to put the change live, add it
  yourself by piping the value from the `.env` file into the host's CLI, then
  confirm by name only. That is part of deploying, not a question for the user.

## Do not build around it

Do not create a vault, passcode, approval page, proxy, database table, new login
service or extra copy in Uriel's settings to hold a key, unless the user asks for
exactly that. If something looks unsafe, say so in one sentence and carry on with
the simple route.

## MCP connections

- Claude and Codex chats use the connections set up in Claude Code and Codex.
- Uriel's other models use the connections from Claude Code, Codex and the main
  Hermes profile that have a web address, read each time a chat starts. Nothing
  needs copying. For one that starts a program (shown as `npx`, `bash` and so on),
  use that service's key or command line instead.
- One that needs a sign-in inside its own tool, or limits which tools may be
  called, works only in that tool. Grok Bot's connections are in its own cloud.
- A connection added during a chat appears in the next chat.
- To keep one out of Uriel's other models, add an entry with the same name in
  Uriel's MCP settings and switch it off.
