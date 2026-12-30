# Showing other agents in BotBar

Any coding agent on Windows can show up in BotBar, with the same colours, alerts and chimes. There's nothing to turn on: have the agent, or a hook or wrapper script around it, keep one JSON file per session in

```
%USERPROFILE%\.botbar\sessions
```

BotBar reads every `.json` file there once a second.

## Status format

```json
{
  "tool": "Gemini CLI",
  "pid": 12345,
  "procStart": "134100000000000000",
  "sessionId": "3f2a9c",
  "status": "waiting",
  "waitingFor": "approval",
  "name": "Fix the login bug",
  "cwd": "C:\\work\\shop",
  "statusUpdatedAt": 1767225600000
}
```

| Field | Required | What it is |
| --- | --- | --- |
| `tool` | Yes | The agent's name, which keeps its sessions apart from other agents' sessions |
| `pid` | Yes | The Windows process ID of the agent itself, not of a short-lived hook. The session is listed while this process runs, and clicking it brings that process's window or terminal to the front |
| `status` | Yes | `busy` (working), `waiting` (needs you) or `idle` (finished). Anything else counts as `idle` |
| `statusUpdatedAt` | No | When the status last changed, in milliseconds since 1970 (UTC). Defaults to when the file was last written |
| `waitingFor` | No | With `waiting`, a few words on what it needs, such as `approval` |
| `name` | No | The session's title. Defaults to the folder name from `cwd` |
| `cwd` | No | The folder the agent is working in |
| `sessionId` | No | An ID that stays the same for the whole session. Defaults to the file name |
| `procStart` | No | When the process started, as a Windows FILETIME in UTC. Recommended: if the agent crashes and Windows gives its `pid` to another program, this is how BotBar can tell. Write it as text, because the number is too big for JavaScript |

BotBar ignores fields it doesn't know, and files without a usable `tool` and `pid`. When you write these files:

- Use UTF-8, and one file per session with any name ending in `.json`.
- Write to a temporary file that doesn't end in `.json`, then rename it over the real one, so BotBar never reads half a file.
- Rewrite the file each time the status changes. The chimes and alerts come from a change to `idle` or `waiting`.
- Delete the file when the session ends. If the agent crashes first, BotBar drops the session within a few seconds anyway.

## Example: Gemini CLI

[`examples/GeminiHook.ps1`](../examples/GeminiHook.ps1) does this for Gemini CLI through its [hooks](https://github.com/google-gemini/gemini-cli/blob/main/docs/hooks/index.md). Save it somewhere permanent, then add this to `%USERPROFILE%\.gemini\settings.json`, with your own path to the script in all five places:

```json
{
  "hooks": {
    "BeforeAgent":  [{ "hooks": [{ "type": "command", "command": "powershell -NoProfile -ExecutionPolicy Bypass -File 'C:\\tools\\GeminiHook.ps1'" }] }],
    "Notification": [{ "hooks": [{ "type": "command", "command": "powershell -NoProfile -ExecutionPolicy Bypass -File 'C:\\tools\\GeminiHook.ps1'" }] }],
    "AfterTool":    [{ "hooks": [{ "type": "command", "command": "powershell -NoProfile -ExecutionPolicy Bypass -File 'C:\\tools\\GeminiHook.ps1'" }] }],
    "AfterAgent":   [{ "hooks": [{ "type": "command", "command": "powershell -NoProfile -ExecutionPolicy Bypass -File 'C:\\tools\\GeminiHook.ps1'" }] }],
    "SessionEnd":   [{ "hooks": [{ "type": "command", "command": "powershell -NoProfile -ExecutionPolicy Bypass -File 'C:\\tools\\GeminiHook.ps1'" }] }]
  }
}
```

A session appears once you send it a prompt, and takes its name from that prompt. Two things to know:

- Gemini CLI waits for its hooks, so `AfterTool` adds a moment to every tool call. Without it, a session you've given approval to stays amber until its turn ends.
- If you cancel a turn part way, Gemini CLI may not run `AfterAgent`, and the session then stays blue until its next turn ends.

The script is commented so you can adapt it to other agents that have hooks. An agent without them needs a wrapper that starts it and writes the file. Aider, for example, can only run a command when it finishes a reply (`--notifications-command`), which covers `idle` but not `busy`.
