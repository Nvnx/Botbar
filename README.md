# BotBar

A small notch at the top of your screen that shows what every Claude Code session is doing.

![BotBar open at the top of a desktop, listing five sessions](screenshots/monitor-expanded.png)

Running several Claude sessions at once usually means flipping between windows to see which one is working, which one finished and which one is waiting on you. BotBar puts them all in one place and tells you when something changes.

It works with the **Claude desktop app** and the **Claude Code CLI**, including inside **WSL**, and can follow **Codex** sessions and [other agents](docs/other-agents.md) too.

## Getting started

Download from the [latest release](https://github.com/Nvnx/Botbar/releases/latest). You need Windows 10 or 11 and Claude Code.

- **`BotBar-Setup.exe`** installs it for your account, no admin rights needed. Remove it from **Settings > Apps**.
- **`BotBar-Portable.exe`** runs from any folder and keeps its settings in a `BotBar-data` folder beside it.

To run it from source, clone the repo and double-click **`BotBar.vbs`**. If Windows blocks it, right-click it → **Properties** → **Unblock**.

## Reading the dots

| Colour | Meaning |
| --- | --- |
| 🟠 Amber | Waiting on you: a permission prompt or a question |
| 🔵 Blue | Working |
| 🟢 Green | Just finished, and you haven't looked yet |
| Dim green | Finished, and you've seen it |

![The collapsed notch at the top of the screen](screenshots/monitor-collapsed.png)

## Using it

**Hover** over the notch for the full list, and **click** a session to jump to it. CLI sessions bring their terminal to the front, and in Windows Terminal BotBar also switches to the right tab. If it opens too easily, turn on **Behavior > Open on click, not hover**: then only a click on the notch opens the list, and moving the mouse away still closes it. A list too long for the screen scrolls.

![A close-up of the open list](screenshots/closeup-expanded.png)

When a session finishes or needs you, the notch drops down and plays a short chime. Turn off **Behavior > Open on alerts** to get only the chime and the dot. When nothing is happening it shrinks, dims and after a while slides out of sight, and it hides while a game or video is fullscreen.

![An alert: one session needs you, another finished in 9 minutes](screenshots/closeup-alert.png)

**Drag** the notch along the top of any monitor to move it. Right-click it and turn on **Layout > Snap to sides and corners** to drop it on the left or right side or in any corner too, where it bends round the corner (over the taskbar at the bottom): an outline shows where it will land.

![The notch bent round the top left corner of the screen](screenshots/closeup-corner.png)

Turn on **Layout > Keep in the taskbar** to have it as a small pill at the left end of the taskbar instead, with the list opening upwards. **Layout > Taskbar shape** sets how it looks there: tucked in the corner with the dots close together, along the bottom in a row, or as a floating pill. Dragging then moves it to the taskbar of another monitor. It suits a taskbar with centred icons and no widgets button, which leaves that end free.

![The notch in the taskbar, closed and with its list open](screenshots/closeup-taskbar.png)

**Right-click** it for the rest: locking its position, compact one-line rows, hiding finished sessions, what it does when idle or under fullscreen apps, sounds and their volume (all under **Behavior**), Claude Code, Codex and WSL tracking, updates and **Report a bug**.

![The right-click menu with its Behavior options](screenshots/closeup-menu.png)

This is the list with **Layout > Compact** on:

![One-line rows](screenshots/closeup-oneline.png)

## Codex

Right-click the notch and turn on **Agents > Track Codex sessions**. BotBar adds a small hook to Codex, leaving your own hooks alone. Then trust it: run `/hooks` in the Codex CLI, or go to **Settings > Hooks** in the Codex app. Sessions appear once you send them a prompt.

Updating from 1.1.1 or older replaces that hook with a safer one, so Codex asks you to trust it again. Until you do, Codex sessions don't show up.

## WSL

Claude Code sessions in a running WSL distro show up on their own. Turn off **Agents > Track WSL sessions** to stop this.

## Good to know

- BotBar checks for updates once a day. Under **Updates** you can have it install them itself, just tell you, or never check.
- **To quit**, right-click → **Exit BotBar**.
- **To uninstall** the portable or source version, turn off **Start with Windows** and **Agents > Track Codex sessions**, quit, then delete the folder.

## Development

Tests run with Pester and are safe to run while BotBar is running:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1
```

`.\exe\build-exe.ps1` builds both downloads into `dist` (the setup needs Inno Setup 6).

## License

[PolyForm Noncommercial 1.0.0](LICENSE.md): you can use, change and share BotBar for free for any noncommercial purpose. Commercial use, such as using it for work at a for-profit company, needs separate permission.
