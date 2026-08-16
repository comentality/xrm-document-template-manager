# Drives the tool in a running sandbox and photographs its grid, so what the seeded templates
# look like in the tool can be shown rather than described. The folder dialog is a separate
# script, dialog-shots.ps1.
#
#   .\tests\ui.ps1 -Out docs\shots -Tag after
#
# Runs on Windows PowerShell 5.1: UIAutomationClient is a .NET Framework assembly with no
# .NET 8 equivalent. Start the instance with xtb.ps1 first and let it finish connecting.
#
# Windows are captured with PrintWindow rather than by grabbing screen pixels, so the shots
# are of this tool even when something else is on top of it, and driving it does not have to
# steal the foreground from whatever you are doing.
#
# Be warned that it does not always get there. XrmToolBox rebuilds its automation tree while
# the tool's tab opens and connects, and a run that starts during the wrong moment of that can
# fail to see a toolbar it is looking straight at. Re-run it against a freshly started, fully
# connected instance and it goes through. Nothing it does is destructive, so re-running is free.

param(
    [Parameter(Mandatory)][string]$Out,
    [Parameter(Mandatory)][string]$Tag,
    [string]$InstanceRoot
)

$ErrorActionPreference = "Stop"

if ($PSVersionTable.PSEdition -eq "Core") {
    $argv = @("-Out", $Out, "-Tag", $Tag)
    if ($InstanceRoot) { $argv += @("-InstanceRoot", $InstanceRoot) }
    & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $MyInvocation.MyCommand.Path @argv
    exit $LASTEXITCODE
}

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing

Add-Type @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class Nat {
    public delegate bool EnumProc(IntPtr h, IntPtr p);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }

    public static List<IntPtr> TopLevel(uint pid) {
        var found = new List<IntPtr>();
        EnumWindows((h, p) => {
            uint w; GetWindowThreadProcessId(h, out w);
            if (w == pid && IsWindowVisible(h)) found.Add(h);
            return true;
        }, IntPtr.Zero);
        return found;
    }
    public static string ClassOf(IntPtr h) {
        var sb = new System.Text.StringBuilder(256);
        GetClassName(h, sb, sb.Capacity);
        return sb.ToString();
    }
}
"@

function Save-Window {
    param([IntPtr]$Handle, [string]$Path)
    $r = New-Object Nat+RECT
    [Nat]::GetWindowRect($Handle, [ref]$r) | Out-Null
    $w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
    if ($w -le 0 -or $h -le 0) { throw "Window $Handle has no size." }
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $dc = $g.GetHdc()
    # 2 is PW_RENDERFULLCONTENT, which is what makes it work for windows that draw
    # themselves through DirectComposition, the shell dialog among them.
    [Nat]::PrintWindow($Handle, $dc, 2) | Out-Null
    $g.ReleaseHdc($dc); $g.Dispose()
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    Write-Host "  saved $(Split-Path -Leaf $Path)  ($w x $h)"
}

if (-not $InstanceRoot) { $InstanceRoot = Join-Path (Split-Path -Parent $PSScriptRoot) ".xtb" }
$InstanceRoot = [IO.Path]::GetFullPath($InstanceRoot)

$proc = Get-CimInstance Win32_Process -Filter "Name='XrmToolBox.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains("/overridepath:$InstanceRoot") }
if (-not $proc) { throw "No XrmToolBox running for $InstanceRoot. Start it with xtb.ps1." }
$procId = [uint32]$proc.ProcessId
Write-Host "Driving pid $procId ($InstanceRoot)"

New-Item -ItemType Directory -Force -Path $Out | Out-Null
$Out = (Resolve-Path $Out).Path

# The largest visible top-level window of the process, rather than Process.MainWindowHandle,
# which drifts onto tooltips and other transient windows and then reports a main window a few
# pixels wide with nothing inside it. Launched moments ago the process also exists before any
# window does, so this waits.
function Get-MainWindow {
    param([uint32]$OwnerPid)
    $best = [IntPtr]::Zero
    $bestArea = 0
    foreach ($h in [Nat]::TopLevel($OwnerPid)) {
        $r = New-Object Nat+RECT
        if (-not [Nat]::GetWindowRect($h, [ref]$r)) { continue }
        $area = ($r.Right - $r.Left) * ($r.Bottom - $r.Top)
        if ($area -gt $bestArea) { $bestArea = $area; $best = $h }
    }
    # A tooltip or a splash is small; a real main window is not.
    if ($bestArea -lt 200000) { return [IntPtr]::Zero }
    return $best
}

$main = [IntPtr]::Zero
$deadline = (Get-Date).AddSeconds(60)
do {
    Start-Sleep -Milliseconds 500
    $main = Get-MainWindow -OwnerPid $procId
} while ($main -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline)
if ($main -eq [IntPtr]::Zero) { throw "XrmToolBox never showed a window big enough to be its main one." }

$root = [System.Windows.Automation.AutomationElement]::FromHandle($main)

function Find-Element {
    param($Parent, [string]$Name, [string]$Type, [int]$TimeoutMs = 20000)
    $cond = if ($Type) {
        New-Object System.Windows.Automation.AndCondition(
            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $Name)),
            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, $Type)))
    } else {
        New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $Name)
    }
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    do {
        $el = $Parent.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
        if ($el) { return $el }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    throw "Could not find '$Name'."
}

# Invoke fails intermittently with COM errors ("Could not open the process token") when the
# target is mid-repaint, so it is retried rather than treated as fatal on the first try.
function Invoke-Element {
    param($El, [int]$Attempts = 6)
    for ($i = 1; $i -le $Attempts; $i++) {
        try {
            $El.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
            return
        } catch {
            if ($i -eq $Attempts) { throw }
            Start-Sleep -Milliseconds 700
        }
    }
}

# Same as Find-Element, but re-resolves the main window every time round. Between launch and
# a usable toolbar XrmToolBox shows a splash, then connects, then opens the tool's tab, and
# the window that is largest -- and the automation tree hanging off it -- changes underneath
# a root captured once at the start.
function Find-InMain {
    param([string]$Name, [int]$TimeoutMs = 150000)
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::NameProperty, $Name)
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    do {
        $h = Get-MainWindow -OwnerPid $procId
        if ($h -ne [IntPtr]::Zero) {
            $script:main = $h
            $script:root = [System.Windows.Automation.AutomationElement]::FromHandle($h)
            # More than one element can carry the name -- the button, its tooltip, a label --
            # and only the button can be invoked, so take the first match that actually can.
            $all = $script:root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond)
            foreach ($i in 0..([Math]::Max($all.Count - 1, 0))) {
                if ($i -ge $all.Count) { break }
                $cand = $all.Item($i)
                $pat = $null
                if ($cand.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pat)) {
                    return $cand
                }
            }
        }
        # A modal dialog -- a connection failure, an update prompt -- leaves the main window
        # present but unreachable, and waiting the full timeout hides why. Say what it says.
        foreach ($h in [Nat]::TopLevel($procId)) {
            if ([Nat]::ClassOf($h) -eq "#32770") {
                $dlg = [System.Windows.Automation.AutomationElement]::FromHandle($h)
                $texts = $dlg.FindAll([System.Windows.Automation.TreeScope]::Descendants,
                    (New-Object System.Windows.Automation.PropertyCondition(
                        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
                        [System.Windows.Automation.ControlType]::Text)))
                $msg = @()
                foreach ($i in 0..([Math]::Max($texts.Count - 1, 0))) {
                    if ($i -lt $texts.Count) { $msg += $texts.Item($i).Current.Name }
                }
                # Empty ones are transient shells that appear and go during startup; only a
                # dialog with something written on it is actually in the way.
                $text = ($msg | Where-Object { $_ }) -join ' '
                if ($text) { throw "A dialog is blocking the tool: $text" }
            }
        }
        Start-Sleep -Milliseconds 700
    } while ((Get-Date) -lt $deadline)
    throw "Could not find '$Name' within $([int]($TimeoutMs/1000))s."
}

$listCondG = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
    [System.Windows.Automation.ControlType]::List)
$itemCondG = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
    [System.Windows.Automation.ControlType]::ListItem)

# Descendants rather than Children: the grid groups its rows by template type, so they hang
# off a "Microsoft Word" group instead of off the list itself.
function Get-Rows {
    $h = Get-MainWindow -OwnerPid $procId
    if ($h -eq [IntPtr]::Zero) { return $null }
    $r = [System.Windows.Automation.AutomationElement]::FromHandle($h)
    $l = $r.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $listCondG)
    if (-not $l) { return $null }
    return $l.FindAll([System.Windows.Automation.TreeScope]::Descendants, $itemCondG)
}

# --- load the templates -------------------------------------------------------------------

Write-Host "Waiting for the tool's toolbar ..."
$loadBtn = Find-InMain -Name "Load Templates"

# The tool loads by itself when its tab opens, so this only presses the button when that has
# not already happened. Pressing it on a filled grid raises a "Clear the current list of
# Document Templates and reload from the server?" prompt, which then blocks everything after.
$rows = Get-Rows
if ($rows -and $rows.Count -gt 0) {
    Write-Host "Grid already holds $($rows.Count) row(s); not reloading"
} else {
    Write-Host "Load Templates"
    # Re-found on every attempt, not just re-invoked: the toolbar is rebuilt as the tab
    # finishes opening, and an element located before that goes stale, reporting
    # "Unsupported Pattern" at the moment it is used rather than when it was found.
    for ($i = 1; $i -le 8; $i++) {
        try {
            $btn = Find-InMain -Name "Load Templates" -TimeoutMs 15000
            $btn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
            break
        } catch {
            if ($i -eq 8) { throw }
            Start-Sleep -Milliseconds 900
        }
    }
}

# The retrieve runs on a worker thread behind a "Retrieving the list of Document Templates"
# panel, so wait for rows rather than for a fixed number of seconds.
$listCond = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
    [System.Windows.Automation.ControlType]::List)
$itemCond = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
    [System.Windows.Automation.ControlType]::ListItem)

$items = $null
$deadline = (Get-Date).AddSeconds(90)
do {
    Start-Sleep -Milliseconds 800
    $found = Get-Rows
    if ($found -and $found.Count -gt 0) { $items = $found }
} while (-not $items -and (Get-Date) -lt $deadline)

if (-not $items) { throw "The grid never filled. Run tests\seed.ps1, and check the tool finished loading." }
Write-Host "$($items.Count) template(s) in the grid"
Start-Sleep -Milliseconds 500
Save-Window -Handle $main -Path (Join-Path $Out "$Tag-1-templates.png")

# --- select them --------------------------------------------------------------------------


foreach ($i in 0..($items.Count - 1)) {
    $si = $items.Item($i).GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
    if ($i -eq 0) { $si.Select() } else { $si.AddToSelection() }
}
Start-Sleep -Milliseconds 800
Save-Window -Handle $main -Path (Join-Path $Out "$Tag-2-selected.png")


# The download dialog itself is photographed by dialog-shots.ps1, not from here. Driving
# it through XrmToolBox proved unreliable: the automation tree is rebuilt while the tab
# opens, so a toolbar element found a moment earlier reports "Unsupported Pattern" when it
# is finally used, and the dialog does not depend on the tool being up anyway.

Write-Host "Done. Shots in $Out"
