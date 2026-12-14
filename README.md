# BotBar

A small notch at the top of your screen that shows what every Claude Code session is doing.

![BotBar open at the top of a desktop, listing five sessions](screenshots/monitor-expanded.png)

Running several Claude sessions at once usually means flipping between windows to find out which one is still working, which one finished, and which one is stuck on a permission prompt. BotBar puts all of them in one place and lets you know when something changes.

It works with both the **Claude desktop app** and the **Claude Code CLI**, including Claude Code running inside **WSL** (see [WSL](#wsl)), and can follow **Codex** sessions too (see [Codex](#codex)).

## Getting started

You need Windows 10 or 11 and Claude Code. There's nothing to install and nothing to configure.

The easiest way is to download **`BotBar-Setup.exe`** from the [latest release](https://github.com/Nvnx/Botbar/releases/latest) and run it. It installs BotBar for your account (no admin rights needed) with a Start Menu entry and an option to start it when you sign in. It can keep itself up to date, and you can remove it from **Settings > Apps**.

**Portable version:** download **`BotBar-Portable.exe`** instead if you don't want anything installed. Put it in any folder you can write to, such as a USB stick, and run it. Its scripts and settings go in a `BotBar-data` folder next to it, and it updates itself in place. Two things still touch the PC, and only if you tick them: **Start with Windows** adds a shortcut to your Startup folder, and **Track Codex sessions** adds a hook under `%USERPROFILE%\.codex`. Untick both before you remove it, and if you move the folder, tick them again.

To run from source instead:

1. Clone this repo, or download the ZIP and unzip it somewhere permanent.
2. Double-click **`BotBar.vbs`**.

The notch appears at the top of your main monitor. To start it every time you log in, right-click it and tick **Start with Windows**.

> **Windows blocked the script?** Right-click `BotBar.vbs` → **Properties** → tick **Unblock**.

## Reading the dots

Each dot is one session.

| Colour | Meaning |
| --- | --- |
| 🟠 Amber | Waiting on you: a permission prompt or a question |
| 🔵 Blue | Working |
| 🟢 Green | Just finished, and you haven't looked yet |
| Dim green | Finished, and you've seen it |

Most of the time, the row of dots is all you see:

![The collapsed notch at the top of the screen](screenshots/monitor-collapsed.png)

With more than eight sessions, the dots switch to a count per colour so the notch stays small.

## Using it

**Hover** over the notch to open the full list.

![A close-up of the open list](screenshots/closeup-expanded.png)

**Click** a session to jump to it:

- A desktop-app session opens in the Claude app.
- A CLI session brings its terminal window to the front. In Windows Terminal, BotBar also switches to the session's tab (and to the right window, if you have several) a moment later. It finds the tab by its title, so if you've renamed a tab, or the session is in a split pane that isn't focused, you'll still need to pick it yourself. Other terminals, such as VS Code's, only come to the front.

**Alerts.** When a session finishes or needs you, the notch drops down for a few seconds and plays a short chime: three rising notes for "finished", a two-note doorbell for "needs you".

![An alert: one session needs you, another finished in 9 minutes](screenshots/closeup-alert.png)

**Staying out of the way.** When nothing is happening, the notch shrinks and dims. After a few quiet minutes it slides off the top of the screen. Move the mouse to where it was and it comes back. It also hides under fullscreen games and videos, unless you tell it not to.

## Settings

**Move it** by dragging the notch along the top edge of any monitor. It remembers where you left it.

**Right-click** the notch for everything else:

| Option | What it does |
| --- | --- |
| Snap to | Put it back at the left, centre or right |
| Lock position | Stop accidental drags |
| Show completed sessions | Turn off to see only what's working or waiting |
| Two-line rows | Turn off for a denser one-line list (below) |
| Shrink and dim when idle | Make the notch small and faint when nothing needs you |
| Fullscreen apps | Hide under games and videos, or stay on top of them |
| Slide away when idle | After 5 or 10 quiet minutes, or never |
| Play a sound on alerts | Turn the chimes on or off. **Preview sounds** plays them |
| Track Codex sessions | Show Codex sessions as well (below). Only listed if Codex is installed |
| Track WSL sessions | Show Claude Code sessions running inside WSL (below). On by default, and only listed if WSL is set up |
| Updates | Check now, or choose whether BotBar installs updates itself, just tells you, or never checks (below) |
| Report a bug | Send a bug report from BotBar itself, with an optional note and email (below) |
| Mark all as seen | Dim every green dot at once |

![One-line rows](screenshots/closeup-oneline.png)

Your settings are saved in `BotBar.settings.json`, next to the script (in `BotBar-data` for the portable version).

## Updates

BotBar checks [GitHub releases](https://github.com/Nvnx/Botbar/releases) once a day. When a newer version is out, a line at the bottom of the list says so, and **Update to …** appears at the top of the right-click menu. Under **Updates** you can:

- **Install updates automatically.** BotBar downloads the new version as soon as nothing is running or waiting, then restarts.
- **Tell me when one is out.** This is the default.
- **Don't check for updates.** BotBar never contacts GitHub.

**Check for updates now** checks straight away and tells you the result either way. Before installing, BotBar checks that the download matches the checksum GitHub publishes for it.

The installed version downloads the new `BotBar-Setup.exe`, checks it, quits and runs it silently. The setup installs over it, starts the new version and leaves **Start with Windows** as you set it. The portable version replaces its own exe.

Automatic updates only work for copies installed with `BotBar-Setup.exe` and for `BotBar-Portable.exe`. If you run BotBar from a clone or an unzipped folder, it tells you when there's an update and opens the download page, and you update the folder yourself (for example with `git pull`).

## Bug reports

Right-click the notch and choose **Report a bug**. A small window opens where you can say what happened and leave an email if you'd like a reply. Both are optional, so **Send report** works with nothing typed. No account is needed.

The report goes to nvnx.dev and includes a short log:

- BotBar's version, and whether it's the installed, portable or script version
- Your Windows version, display scale and monitor layout
- Where the notch sits, your update setting and whether Codex tracking is on
- The end of `BotBar.log`, where BotBar notes errors such as a failed update check (it sits next to your settings)

Your profile folder, user name and PC name are replaced with placeholders before anything is sent. If sending fails, the window shows why and keeps what you typed so you can try again.

## Codex

Claude Code keeps a status file for every session, which is all BotBar needs. Codex doesn't, so BotBar adds a small hook to Codex that writes one.

1. Right-click the notch and tick **Track Codex sessions**. BotBar adds its hooks to `%USERPROFILE%\.codex\hooks.json` and leaves any hooks you already have alone. The first time it changes that file, it saves your original as `hooks.json.botbar-backup`.
2. Codex only runs hooks you've trusted. In the Codex CLI, run `/hooks` and trust the BotBar ones. In the Codex app, go to **Settings > Hooks**.
3. A Codex session appears once you send it a prompt, and takes its name from that first prompt. It shows up with the same colours, alerts and chimes as everything else. Hover a row to see whether it's Claude Code or Codex.

Clicking a Codex session brings its window to the front, either the Codex app or the terminal running the CLI. Untick **Track Codex sessions** to remove BotBar's hooks again.

## WSL

Claude Code running inside a WSL distro shows up too, with nothing to set up. Every few seconds BotBar asks each running distro (through `wsl.exe`) for the status files in its `~/.claude/sessions`. It only looks at distros that are already running, so it never starts one, and it skips Docker Desktop's and Rancher Desktop's own distros. Hover a row to see which distro a session is in.

Clicking a WSL session brings up a terminal for that distro: one started with `wsl -d <distro>` (or the distro's own launcher, such as `ubuntu.exe`) first, then plain `wsl`. With several windows open on the same distro, BotBar can't tell which one holds the session. Untick **Track WSL sessions** to turn it off.

## Good to know

- **Session names** come from Claude Code. Unnamed CLI sessions get a short generated name like `botbar-a4`. Sessions with no name show their project folder.
- **One copy at a time.** Double-clicking `BotBar.vbs` while it's running does nothing.
- **To quit**, right-click → **Exit BotBar**.
- **To uninstall** the installed version, remove BotBar in **Settings > Apps**. That also removes its sign-in shortcut, its settings and, if you used **Track Codex sessions**, its Codex hooks. For the portable version or a copy run from source, untick **Start with Windows** (and **Track Codex sessions** if you use it), quit, then delete the folder.

## Development

**Tests** live in `tests` and run with Pester in Windows PowerShell, the same PowerShell BotBar runs in. They load BotBar's functions without opening the notch, so they're safe to run while BotBar is running:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1
```

They work with Pester 5 and with the Pester 3.4 that comes with Windows.

**Trying a build locally:** `.\exe\build-exe.ps1` writes `BotBar-Setup.exe` and `BotBar-Portable.exe` to `dist` (the setup needs Inno Setup 6).

### Releasing

Releases are built on GitHub, and only when you ask for one by pushing a version tag. Ordinary pushes build and publish nothing.

1. Bump `$version` near the top of `BotBar.ps1` (for example to `1.3.0`) and commit.
2. Tag that commit with the same version and push the tag: `git tag v1.3.0`, then `git push origin v1.3.0`.

The [release workflow](.github/workflows/release.yml) then checks that the tag matches `$version` and runs the tests. Only if they all pass does it build both exes and publish them as the release for that tag, with a `SHA256SUMS.txt`. If anything fails, nothing is published: fix it, then delete and push the tag again. Publishing a release offers the update to everyone running BotBar, so add `--draft` to the publish step if you'd rather check each build by hand first.

The workflow also writes the [winget](winget/README.md) manifests for the release and keeps them on the workflow run. Submitting them to winget is a separate, manual step.
