# EyeBreak - eye break reminder
# - Shows a break screen that covers every monitor at the configured interval.
# - The emergency shortcut skips only the current break (configured by SkipHotkey in settings.ini).
# - Edit settings.ini in the same folder to customize the app.
param(
    [string]$ConfigPath = '',
    [switch]$BreakNow
)

Set-StrictMode -Off
$ErrorActionPreference = 'Stop'

$script:selfPath = $MyInvocation.MyCommand.Path
$scriptDir = Split-Path -Parent $script:selfPath
if (-not $ConfigPath) { $ConfigPath = Join-Path $scriptDir 'settings.ini' }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ---------- Native helpers ----------
if (-not ('EyeBreakNative' -as [type])) {
Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class EyeBreakNative {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);

    public static double IdleSeconds() {
        LASTINPUTINFO l = new LASTINPUTINFO();
        l.cbSize = (uint)Marshal.SizeOf(l);
        if (!GetLastInputInfo(ref l)) return 0;
        return unchecked((uint)Environment.TickCount - l.dwTime) / 1000.0;
    }
}

public class EyeBreakHotKeyWindow : NativeWindow {
    public event EventHandler Pressed;
    public EyeBreakHotKeyWindow() { CreateHandle(new CreateParams()); }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0312 && Pressed != null) Pressed(this, EventArgs.Empty);
        base.WndProc(ref m);
    }
}
'@
}

# Hide the console window if it is visible.
try { $cw = [EyeBreakNative]::GetConsoleWindow(); if ($cw -ne [IntPtr]::Zero) { [void][EyeBreakNative]::ShowWindow($cw, 0) } } catch {}

# ---------- Prevent multiple instances ----------
$createdNew = $false
$script:mutex = New-Object System.Threading.Mutex($true, 'Local\EyeBreakReminder_v1', [ref]$createdNew)
if (-not $createdNew) {
    [System.Windows.Forms.MessageBox]::Show('EyeBreak is already running. Check the tray icon on the right side of the taskbar.', 'EyeBreak') | Out-Null
    exit
}

# ---------- Settings ----------
function Read-EyeConfig {
    $cfg = @{
        IntervalMinutes  = 30.0
        BreakSeconds     = 300.0
        WarnSeconds      = 60.0
        IdleResetMinutes = 5.0
        SkipHotkey       = 'Ctrl+Shift+Alt+S'
    }
    if (Test-Path -LiteralPath $ConfigPath) {
        foreach ($line in (Get-Content -LiteralPath $ConfigPath -Encoding UTF8)) {
            $t = $line.Trim()
            if ($t -eq '' -or $t.StartsWith(';') -or $t.StartsWith('#')) { continue }
            $i = $t.IndexOf('=')
            if ($i -lt 1) { continue }
            $k = $t.Substring(0, $i).Trim()
            $v = $t.Substring($i + 1).Trim()
            $sc = $v.IndexOf(';'); if ($sc -ge 0) { $v = $v.Substring(0, $sc).Trim() }
            if (-not $cfg.ContainsKey($k)) { continue }
            if ($k -eq 'SkipHotkey') { if ($v) { $cfg[$k] = $v } }
            else {
                $n = 0.0
                if ([double]::TryParse($v, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$n) -and $n -ge 0) { $cfg[$k] = $n }
            }
        }
    }
    if ($cfg.IntervalMinutes -lt 0.1) { $cfg.IntervalMinutes = 0.1 }
    if ($cfg.BreakSeconds -lt 5) { $cfg.BreakSeconds = 5 }
    return $cfg
}

function Format-Time([double]$sec) {
    if ($sec -lt 0) { $sec = 0 }
    $s = [int][math]::Ceiling($sec)
    return ('{0}:{1:00}' -f [int][math]::Floor($s / 60), ($s % 60))
}

function Format-Duration([double]$value, [string]$unit) {
    if ($value -eq 1) { return ('{0} {1}' -f $value, $unit) }
    return ('{0} {1}s' -f $value, $unit)
}

# ---------- State ----------
$script:cfg = Read-EyeConfig
$script:activeSec = 0.0
$script:lastTick = [DateTime]::UtcNow
$script:onBreak = $false
$script:breakEnd = [DateTime]::UtcNow
$script:warned = $false
$script:allowClose = $false
$script:breakForms = @()
$script:countLabel = $null
$script:hotkeyOk = $false

# ---------- Emergency shortcut ----------
$script:hkWin = New-Object EyeBreakHotKeyWindow

function Register-SkipHotkey {
    [void][EyeBreakNative]::UnregisterHotKey($script:hkWin.Handle, 1)
    $mods = 0x4000  # MOD_NOREPEAT
    $vk = 0
    foreach ($p in ($script:cfg.SkipHotkey -split '\+')) {
        $p = $p.Trim()
        switch -Regex ($p) {
            '^(ctrl|control)$' { $mods = $mods -bor 2; continue }
            '^shift$'          { $mods = $mods -bor 4; continue }
            '^alt$'            { $mods = $mods -bor 1; continue }
            '^win$'            { $mods = $mods -bor 8; continue }
            default {
                if ($p -match '^[0-9]$') { $p = 'D' + $p }
                try { $vk = [int][Enum]::Parse([System.Windows.Forms.Keys], $p, $true) } catch { $vk = 0 }
            }
        }
    }
    $script:hotkeyOk = ($vk -ne 0) -and [EyeBreakNative]::RegisterHotKey($script:hkWin.Handle, 1, [uint32]$mods, [uint32]$vk)
    if (-not $script:hotkeyOk) {
        $script:tray.ShowBalloonTip(5000, 'EyeBreak', "Could not register the emergency shortcut ($($script:cfg.SkipHotkey)). Change it to another key combination in settings.ini.", [System.Windows.Forms.ToolTipIcon]::Warning)
    }
}

$script:hkWin.add_Pressed({
    if ($script:onBreak) { Stop-EyeBreak -Skipped $true }
})

# ---------- Tray icon ----------
function New-EyeIcon {
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear([System.Drawing.Color]::Transparent)
    $green = [System.Drawing.Color]::FromArgb(255, 72, 187, 120)
    $pen = New-Object System.Drawing.Pen($green, 3)
    $g.DrawEllipse($pen, 2, 8, 28, 16)
    $g.FillEllipse((New-Object System.Drawing.SolidBrush($green)), 10, 10, 12, 12)
    $g.FillEllipse([System.Drawing.Brushes]::White, 13, 12, 4, 4)
    $g.Dispose()
    return [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
}

$script:tray = New-Object System.Windows.Forms.NotifyIcon
$script:tray.Icon = New-EyeIcon
$script:tray.Text = 'EyeBreak'
$script:tray.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$script:miStatus = $menu.Items.Add('Next break in --:--')
$script:miStatus.Enabled = $false
$script:miHotkey = $menu.Items.Add('')
$script:miHotkey.Enabled = $false
[void]$menu.Items.Add('-')
$miNow = $menu.Items.Add('Take a break now')
$miOpen = $menu.Items.Add('Open settings')
$miReload = $menu.Items.Add('Reload settings')
$script:miStartup = New-Object System.Windows.Forms.ToolStripMenuItem('Start with Windows')
[void]$menu.Items.Add($script:miStartup)
[void]$menu.Items.Add('-')
$miExit = $menu.Items.Add('Exit')
$script:tray.ContextMenuStrip = $menu

$script:startupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'EyeBreak.lnk'

function Update-MenuLabels {
    $script:miHotkey.Text = "Emergency skip: $($script:cfg.SkipHotkey)"
    $script:miStartup.Checked = Test-Path -LiteralPath $script:startupLnk
}

$miNow.add_Click({ Start-EyeBreak })
$miOpen.add_Click({ Start-Process notepad.exe -ArgumentList ('"' + $ConfigPath + '"') })
$miReload.add_Click({
    $script:cfg = Read-EyeConfig
    Register-SkipHotkey
    Update-MenuLabels
    $script:tray.ShowBalloonTip(3000, 'EyeBreak', ("Settings reloaded. Break every {0} for {1}." -f (Format-Duration $script:cfg.IntervalMinutes 'minute'), (Format-Duration $script:cfg.BreakSeconds 'second')), [System.Windows.Forms.ToolTipIcon]::Info)
})
$script:miStartup.add_Click({
    try {
        if (Test-Path -LiteralPath $script:startupLnk) {
            Remove-Item -LiteralPath $script:startupLnk -Force
            $script:tray.ShowBalloonTip(3000, 'EyeBreak', 'Start with Windows turned off.', [System.Windows.Forms.ToolTipIcon]::Info)
        } else {
            $ws = New-Object -ComObject WScript.Shell
            $lnk = $ws.CreateShortcut($script:startupLnk)
            $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\conhost.exe'
            $lnk.Arguments = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $script:selfPath + '"'
            $lnk.WorkingDirectory = $scriptDir
            $lnk.WindowStyle = 7
            $lnk.Description = 'EyeBreak eye break reminder'
            $lnk.Save()
            $script:tray.ShowBalloonTip(3000, 'EyeBreak', 'EyeBreak will now start automatically when you sign in to Windows.', [System.Windows.Forms.ToolTipIcon]::Info)
        }
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Could not update the automatic startup setting: $($_.Exception.Message)", 'EyeBreak') | Out-Null
    }
    Update-MenuLabels
})
$miExit.add_Click({
    $script:allowClose = $true
    foreach ($f in $script:breakForms) { try { $f.Close() } catch {} }
    $script:timer.Stop()
    $script:tray.Visible = $false
    $script:tray.Dispose()
    [System.Windows.Forms.Application]::Exit()
})

# ---------- Break screen ----------
$tips = @(
    '20-20-20 rule: Look at something at least 20 feet (6 m) away for 20 seconds.',
    'Focus on the farthest point you can see, out a window or across the room.',
    'Blink slowly 10 times to keep your eyes moist.',
    "Emergency shortcut ($($script:cfg.SkipHotkey)): skip this break only.",
    'Stand up and gently roll your neck and shoulders.',
    'Have a glass of water.'
)

function New-BreakForm([System.Windows.Forms.Screen]$screen, [bool]$primary) {
    $f = New-Object System.Windows.Forms.Form
    $f.FormBorderStyle = 'None'
    $f.StartPosition = 'Manual'
    $f.Bounds = $screen.Bounds
    $f.TopMost = $true
    $f.ShowInTaskbar = $false
    $f.BackColor = [System.Drawing.Color]::FromArgb(255, 16, 22, 30)
    $f.ForeColor = [System.Drawing.Color]::White
    $f.Cursor = [System.Windows.Forms.Cursors]::Default
    $f.add_FormClosing({
        param($s, $e)
        if (-not $script:allowClose -and $e.CloseReason -eq [System.Windows.Forms.CloseReason]::UserClosing) { $e.Cancel = $true }
    })

    if ($primary) {
        # Pixel-based fonts scaled to screen height (same proportions under high DPI/scaling)
        $w = $screen.Bounds.Width; $h = $screen.Bounds.Height
        $px = [System.Drawing.GraphicsUnit]::Pixel

        $title = New-Object System.Windows.Forms.Label
        $title.Text = 'Take a moment to rest your eyes'
        $title.Font = New-Object System.Drawing.Font('Segoe UI', [float]($h * 0.05), [System.Drawing.FontStyle]::Bold, $px)
        $title.ForeColor = [System.Drawing.Color]::FromArgb(255, 72, 187, 120)
        $title.TextAlign = 'MiddleCenter'
        $title.SetBounds(0, [int]($h * 0.10), $w, [int]($h * 0.10))
        $f.Controls.Add($title)

        $count = New-Object System.Windows.Forms.Label
        $count.Text = Format-Time $script:cfg.BreakSeconds
        $count.Font = New-Object System.Drawing.Font('Segoe UI', [float]($h * 0.16), [System.Drawing.FontStyle]::Bold, $px)
        $count.TextAlign = 'MiddleCenter'
        $count.SetBounds(0, [int]($h * 0.20), $w, [int]($h * 0.25))
        $f.Controls.Add($count)
        $script:countLabel = $count

        $tip = New-Object System.Windows.Forms.Label
        $tip.Text = ($tips | ForEach-Object { '-  ' + $_ }) -join "`r`n"
        $tip.Font = New-Object System.Drawing.Font('Segoe UI', [float]($h * 0.025), [System.Drawing.FontStyle]::Regular, $px)
        $tip.ForeColor = [System.Drawing.Color]::FromArgb(255, 205, 214, 224)
        $tip.TextAlign = 'TopCenter'
        $tip.SetBounds(0, [int]($h * 0.50), $w, [int]($h * 0.38))
        $f.Controls.Add($tip)

        $foot = New-Object System.Windows.Forms.Label
        $foot.Text = 'This screen will close automatically when your break is over.'
        $foot.Font = New-Object System.Drawing.Font('Segoe UI', [float]($h * 0.018), [System.Drawing.FontStyle]::Regular, $px)
        $foot.ForeColor = [System.Drawing.Color]::FromArgb(255, 110, 120, 135)
        $foot.TextAlign = 'MiddleCenter'
        $foot.SetBounds(0, [int]($h * 0.91), $w, [int]($h * 0.05))
        $f.Controls.Add($foot)
    }
    return $f
}

function Start-EyeBreak {
    if ($script:onBreak) { return }
    $script:onBreak = $true
    $script:allowClose = $false
    $script:breakEnd = [DateTime]::UtcNow.AddSeconds($script:cfg.BreakSeconds)
    $script:breakForms = @()
    $primaryForm = $null
    foreach ($scr in [System.Windows.Forms.Screen]::AllScreens) {
        $f = New-BreakForm $scr $scr.Primary
        $script:breakForms += $f
        if ($scr.Primary) { $primaryForm = $f }
    }
    foreach ($f in $script:breakForms) { $f.Show() }
    if ($primaryForm) { $primaryForm.Activate(); [void][EyeBreakNative]::SetForegroundWindow($primaryForm.Handle) }
}

function Stop-EyeBreak([bool]$Skipped = $false) {
    if (-not $script:onBreak) { return }
    $script:allowClose = $true
    foreach ($f in $script:breakForms) { try { $f.Close(); $f.Dispose() } catch {} }
    $script:breakForms = @()
    $script:countLabel = $null
    $script:onBreak = $false
    $script:activeSec = 0.0
    $script:warned = $false
    $script:lastTick = [DateTime]::UtcNow
    $next = "Your next break is in $(Format-Duration $script:cfg.IntervalMinutes 'minute')."
    if ($Skipped) {
        $script:tray.ShowBalloonTip(3000, 'Break skipped', $next, [System.Windows.Forms.ToolTipIcon]::Info)
    } else {
        [System.Media.SystemSounds]::Asterisk.Play()
        $script:tray.ShowBalloonTip(3000, 'Break complete!', $next, [System.Windows.Forms.ToolTipIcon]::Info)
    }
}

# ---------- One-second timer ----------
$script:timer = New-Object System.Windows.Forms.Timer
$script:timer.Interval = 1000
$script:timer.add_Tick({
    try {
        $now = [DateTime]::UtcNow
        $delta = ($now - $script:lastTick).TotalSeconds
        $script:lastTick = $now

        if ($script:onBreak) {
            $left = ($script:breakEnd - $now).TotalSeconds
            if ($left -le 0) { Stop-EyeBreak; return }
            if ($script:countLabel) { $script:countLabel.Text = Format-Time $left }
            foreach ($f in $script:breakForms) { $f.TopMost = $true }
            if ($script:breakForms.Count -gt 0 -and [System.Windows.Forms.Form]::ActiveForm -eq $null) {
                $script:breakForms[0].Activate()
            }
            $script:tray.Text = 'On break - ' + (Format-Time $left)
            return
        }

        $idle = [EyeBreakNative]::IdleSeconds()
        if ($delta -gt 30) {
            # Returned from sleep or hibernation: treat the time away as rest.
            $script:activeSec = 0.0; $script:warned = $false
        } elseif ($idle -ge $script:cfg.IdleResetMinutes * 60 -and $script:cfg.IdleResetMinutes -gt 0) {
            $script:activeSec = 0.0; $script:warned = $false
        } else {
            $script:activeSec += $delta
        }

        $remain = $script:cfg.IntervalMinutes * 60 - $script:activeSec
        if ($script:cfg.WarnSeconds -gt 0 -and -not $script:warned -and $remain -le $script:cfg.WarnSeconds -and $remain -gt 0) {
            $script:warned = $true
            $script:tray.ShowBalloonTip(5000, 'Eye break coming up', ("Your break starts in {0}. Save your work." -f (Format-Duration ([int][math]::Ceiling($remain)) 'second')), [System.Windows.Forms.ToolTipIcon]::Info)
        }
        if ($remain -le 0) { Start-EyeBreak; return }

        $label = 'Next break in ' + (Format-Time $remain)
        $script:miStatus.Text = $label
        $script:tray.Text = 'EyeBreak - ' + $label
    } catch {
        # Ignore errors so the timer keeps running.
    }
})

# ---------- Startup ----------
Register-SkipHotkey
Update-MenuLabels
$script:timer.Start()
$script:tray.ShowBalloonTip(4000, 'EyeBreak is running', ("Break every {0} for {1}. Right-click the tray icon for the menu." -f (Format-Duration $script:cfg.IntervalMinutes 'minute'), (Format-Duration $script:cfg.BreakSeconds 'second')), [System.Windows.Forms.ToolTipIcon]::Info)
if ($BreakNow) { Start-EyeBreak }

[System.Windows.Forms.Application]::Run()

try { [void][EyeBreakNative]::UnregisterHotKey($script:hkWin.Handle, 1) } catch {}
try { $script:mutex.ReleaseMutex() } catch {}
