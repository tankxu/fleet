# Chief

Chief is a chat window that runs your coding agents for you. Tell it what you
want ("开一个新 aether 任务", "resume yesterday's login fix", "what is everyone
working on?") and it opens workspaces, starts or resumes Claude Code and Codex
sessions in them, and tells you when they finish or need you.

## Opening it

- **⌘⇧C** in Fleet, or **View → Show or Hide Chief**. Rebind it under
  Settings → Keyboard Shortcuts or `shortcuts.toggleChief` in `fleet.json`.
- **⌥⇧Space** from any app (turn off in Chief's gear menu).
- `fleet chief open`, or `fleet chief ask "<message>"` from any terminal.

The window floats above Fleet without taking focus away from your terminal.
Drag it anywhere; it remembers the spot. Esc hides it. With "Move out of the
way" on, it slides off the terminal you are working in and returns to your
spot when that is free.

## What it runs on

Chief runs your own `claude` (or `codex`) CLI, signed in the way you already
use it, so it uses your Claude Code subscription; there is no separate API
key. Pick the CLI, model and effort in the gear menu. Its conversation
persists across restarts (the same Claude Code session is resumed); the
pencil button starts over.

## How it sees your agents

Every message you send carries a snapshot Fleet writes: each workspace, each
agent's state (working, needs input, idle), its session id and its last
message, plus what changed since the last message. Fleet takes these from its
own agent hooks, so Chief knows what is going on without reading screens or
spending tokens on status checks. When an agent Chief started finishes or asks
something, a row appears in the chat (with Show), and Chief writes a short
report; if the window is hidden, it comes back up.

## Commands

Chief drives Fleet with the same CLI you can use:

| Command | What it does |
|---|---|
| `fleet chief dispatch --project <name> [-- <task>]` | New workspace in that project running Claude (or `--agent codex`), with the task handed over verbatim. Waits until the agent shows it is working or ready, and reports trust, sign-in and missing-agent screens. `--focus` switches to it. |
| `fleet chief resume <session-id>` | Reopens a session in its folder. If it is already open in this window it points there; if its agent still runs elsewhere (another Fleet window) it refuses, so one conversation never gets two agents. |
| `fleet chief sessions [--query <words>] [--cwd <dir>]` | Recent Claude Code and Codex sessions on this Mac. |
| `fleet chief status` | The snapshot Chief sees. |
| `fleet chief projects` | Project folders (subfolders of the roots in the gear menu, `~/LocalDev` by default). |
| `fleet chief tell <workspace> <text>` | Types into the agent of a workspace Chief started, then Enter. |
| `fleet chief show <workspace>` | Brings a workspace to the front. |
| `fleet chief ask <text>` | Sends Chief a message as you. |
| `fleet chief send [--from <name>] <text>` | Posts a report into Chief's chat (for agents and scripts). |
| `fleet chief memory add\|list\|forget\|path` | Facts Chief keeps across conversations. |

## Permissions

Chief's own commands above (except `memory forget` and `send`), plus
read-only commands (`fleet read-screen`, `fleet tree`, `git status`, `ls`, …)
run without asking. Anything else — typing into a workspace Chief did not
start, closing workspaces, other shell commands, file edits — shows an
approval card with Allow, Deny and, where it is safe, Always Allow for that
command. Credential files (`~/.ssh`, `.env`, keychains) always ask. The gear
menu can switch all cards off; that lets Chief run any shell command
unasked, so leave it off unless you mean it.

Agents Chief starts keep their normal permission prompts.

## Files

`~/.cmux/chief/<bundle id>/`: `memory/` (person.md, instructions.md,
memory.jsonl), `state/` (the chat, the session id, the workspaces Chief
started, Always Allow rules) and `workspace/` (Chief's working directory).
