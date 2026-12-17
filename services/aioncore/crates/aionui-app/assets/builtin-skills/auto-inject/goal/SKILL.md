---
name: goal
description: Goals - read this conversation's goal, mark it complete when the objective is verifiably met, or report that it is blocked.
---

# Goal Skill

Uriel can give a conversation one **goal**: an objective it keeps working on
across automatic rounds until it is complete, blocked, paused or cleared. This
skill is how you read and report on that goal with the bundled agent-facing CLI.
Wording adapted from DeepSeek Harness `tool-goal` (MIT, (c) 2026 DeepSeek).

## When a goal is running

Your message begins with a block like this when Uriel starts an automatic round:

```
<goal_round>
Objective: "…"
Round: 3/25

Continue working toward the objective in this same session. …
</goal_round>
```

Read the current goal first. It gives you the `id` and `revision` that every
update needs:

```bash
"$AIONUI_HELPER_BIN" goal get
```

The result is `{ "ok": true, "goal": null }` when no goal is set, otherwise the
goal with `id`, `revision`, `objective`, `phase`, `roundsStarted`,
`maxGoalRounds` and `activation`.

## Rules

1. Act on a goal only when one exists and its `phase` is `active`. If there is
   no goal, do not invent one.
2. Never create or edit a goal unless the user asked for it in their own
   message. An automatic round (`<goal_round>`) must never create, edit or pause
   a goal. A user's request to "keep working until X is done" counts as asking.
3. Mark the goal **complete** only when the whole objective is verifiably
   achieved: inspect the workspace and tool results, run the checks, and gather
   evidence first. Difficulty, uncertainty or remaining useful work is not a
   reason to complete, and not a reason to block. If work remains, simply leave
   the goal active; the next round will continue.
4. Mark the goal **blocked** only when the same concrete blocking condition has
   persisted for at least 3 consecutive rounds and you need something from the
   user to continue. Say exactly what blocks you, and what you tried. The host
   refuses a `blocked` report before round 3.
5. After a host restart a goal stays **paused** until the user resumes it. You
   cannot resume a goal; tell the user to resume it.
6. After you report `complete` or `blocked` in an automatic round, the host
   returns a `wrapup` instruction. Follow it: write one closing message to the
   user and call no more tools.
7. Never pass, inline, export, echo, or set any `AIONUI_...` environment variable.
   Commands must call `"$AIONUI_HELPER_BIN" goal ...` directly, with payloads in
   stdin heredocs. Do not write payload JSON files to disk.
8. A refused call exits non-zero and prints `{ "ok": false, "code": "...",
   "message": "..." }`. Report the refusal in plain prose; do not claim the goal
   changed.

## Reporting the goal complete

```bash
"$AIONUI_HELPER_BIN" goal complete <<'JSON'
{ "goalId": "goal-…", "revision": 4 }
JSON
```

## Reporting the goal blocked

```bash
"$AIONUI_HELPER_BIN" goal block <<'JSON'
{ "goalId": "goal-…", "revision": 4, "blockedReason": "The deploy key is rejected by the registry (same error in rounds 1-3)." }
JSON
```

## Creating or editing a goal (only when the user asked)

```bash
"$AIONUI_HELPER_BIN" goal create <<'JSON'
{ "objective": "Migrate the settings page to the new form components and get the tests green" }
JSON
```

```bash
"$AIONUI_HELPER_BIN" goal update <<'JSON'
{ "goalId": "goal-…", "revision": 4, "action": "edit", "objective": "…" }
JSON
```

`action` is one of `edit`, `pause`, `complete`, `blocked`. `edit` and `pause`
also require that the user asked in the current turn. `maxGoalRounds` is
optional on `create` and `edit`.
