# EyeBreak

A lightweight eye break reminder for Windows. It lives in the system tray and shows a break screen on every monitor at regular intervals.

## Install on another PC

1. Right-click the ZIP file and select **Properties**. If an **Unblock** checkbox appears, select it and click **OK**.
2. Extract the ZIP and place the `EyeBreak` folder somewhere you will not delete it (for example, Documents). Do not run the app directly from inside the ZIP.
3. Double-click `Start-EyeBreak.cmd`.
4. Right-click the green eye icon in the tray and select **Start with Windows**.
   Automatic startup must be enabled separately on each PC.

## Files

- `Start-EyeBreak.cmd` - launcher (double-click)
- `EyeBreak.ps1` - main program (PowerShell; no additional installation required)
- `settings.ini` - settings (interval, break duration, emergency shortcut)
- `README.md` - this guide

Keep the three app files (`Start-EyeBreak.cmd`, `EyeBreak.ps1`, and `settings.ini`) in the same folder at all times. If you move the folder, turn automatic startup off and back on.

## Usage

1. Double-click `Start-EyeBreak.cmd`. A black console window may flash briefly; this is normal.
2. A green eye icon appears in the notification area on the right side of the taskbar (inside the `^` overflow area).
3. After 30 minutes of use, a notification appears 1 minute before your break. A break screen then covers every monitor for 1 minute.
4. When the break ends, the screen closes automatically and the next 30-minute cycle begins.

- If you do not use the keyboard or mouse for 5 minutes or more, or if the PC resumes from sleep, EyeBreak treats you as rested and restarts the 30-minute count.
- Hover over the tray icon to see the time remaining until the next break.

## Emergency exit

On the break screen, press **Ctrl + Shift + Q** to skip only the current break.
The default shortcut is **Ctrl + Shift + Q**. The configured shortcut is shown in the tray menu and in the break-screen tips.

## Tray menu (right-click)

- **Take a break now**
- **Open settings**
- **Reload settings**
- **Start with Windows**
- **Exit**

## Changing settings

In the tray menu, select **Open settings**, change the values in Notepad, save the file, and then select **Reload settings**.

| Setting | Description |
| --- | --- |
| `IntervalMinutes=30` | Minutes of use before each break |
| `BreakSeconds=60` | Break duration in seconds (use `20` for 20 seconds or `60` for 1 minute) |
| `WarnSeconds=60` | Seconds before a break to show an advance notification (`0` disables it) |
| `IdleResetMinutes=5` | Idle time before the timer resets |
| `SkipHotkey=Ctrl+Shift+Q` | Emergency shortcut |

## Start with Windows

**Option 1 (easy):** In the tray menu, select **Start with Windows**. A check mark means it is on; select it again to turn it off.

**Option 2 (manual):** Press **Win + R**, enter `shell:startup`, and add a shortcut to `Start-EyeBreak.cmd` in the folder that opens. Delete the shortcut to turn it off.

## Good to know

- **Ctrl + Alt + Del** and **Task Manager** cannot be blocked because they are Windows security features.
- **Alt + Tab** may move focus to another window, but the break screen stays on top.
- To quit completely, select **Exit** from the tray menu.
