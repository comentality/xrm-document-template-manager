# Photographs the two folder dialogs side by side: the one Download used to open, and the one
# it opens now.
#
#   .\tests\dialog-shots.ps1 -Out docs\shots
#
# Driving the dialog through XrmToolBox is unreliable -- its automation tree is rebuilt while
# the tool's tab opens, so elements go stale between being found and being used -- and the
# dialog does not depend on any of it. So each one is opened directly instead:
#
#   before  the five lines PerformDownloadTemplates used to run, FolderBrowserDialog with
#           RootFolder = MyComputer, copied from the parent of the fix commit
#   after   FolderPicker.Pick out of the built assembly, i.e. the shipping code itself
#
# Runs on Windows PowerShell 5.1 for the net48 assembly, opens each dialog on an STA thread,
# photographs it with PrintWindow and closes it, so nothing is ever downloaded.

param(
    [Parameter(Mandatory)][string]$Out
)

$ErrorActionPreference = "Stop"

if ($PSVersionTable.PSEdition -eq "Core") {
    & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $MyInvocation.MyCommand.Path -Out $Out
    exit $LASTEXITCODE
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing

Add-Type @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class Shot {
    public delegate bool EnumProc(IntPtr h, IntPtr p);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }

    public static List<IntPtr> Dialogs(uint pid) {
        var found = new List<IntPtr>();
        EnumWindows((h, p) => {
            uint w; GetWindowThreadProcessId(h, out w);
            if (w != pid || !IsWindowVisible(h)) return true;
            var sb = new System.Text.StringBuilder(256);
            GetClassName(h, sb, sb.Capacity);
            if (sb.ToString() == "#32770") found.Add(h);
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
"@

$procId = [uint32](Get-Process -Id $PID).Id

New-Item -ItemType Directory -Force -Path $Out | Out-Null
$Out = (Resolve-Path $Out).Path

function Save-Dialog {
    # PrintFlags picks how the window is asked to draw itself. 2 is PW_RENDERFULLCONTENT,
    # needed by the modern shell dialog, which composes itself and comes out blank without it.
    # The old SHBrowseForFolder dialog is the opposite case: its tree is a child window, which
    # only appears under flag 0, where children are drawn through WM_PRINT.
    param([scriptblock]$Show, [string]$Path, [string]$Label, $Arg, [uint32]$PrintFlags = 2)

    Write-Host "$Label ..."
    $known = [Shot]::Dialogs($procId)

    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = "STA"          # the shell dialogs require a single threaded apartment
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    # Passed as an argument rather than captured: $using: is only understood by Invoke-Command
    # and jobs, not by a scriptblock handed to a runspace like this.
    $null = $ps.AddScript($Show)
    if ($null -ne $Arg) { $null = $ps.AddArgument($Arg) }
    $async = $ps.BeginInvoke()

    $dialog = [IntPtr]::Zero
    $deadline = (Get-Date).AddSeconds(25)
    do {
        Start-Sleep -Milliseconds 400
        foreach ($h in [Shot]::Dialogs($procId)) {
            if ($known -notcontains $h) { $dialog = $h; break }
        }
    } while ($dialog -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline)

    if ($dialog -eq [IntPtr]::Zero) {
        $err = $ps.Streams.Error | ForEach-Object { $_.ToString() }
        $ps.Dispose(); $rs.Dispose()
        throw "$Label never opened a dialog. $($err -join '; ')"
    }

    Start-Sleep -Milliseconds 2000      # let it finish painting its contents

    $r = New-Object Shot+RECT
    [Shot]::GetWindowRect($dialog, [ref]$r) | Out-Null
    $w = $r.Right - $r.Left; $h2 = $r.Bottom - $r.Top
    $bmp = New-Object System.Drawing.Bitmap $w, $h2
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $dc = $g.GetHdc()
    [Shot]::PrintWindow($dialog, $dc, $PrintFlags) | Out-Null
    $g.ReleaseHdc($dc)
    $g.Dispose()
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    Write-Host "  saved $(Split-Path -Leaf $Path)  ($w x $h2)"

    [Shot]::SendMessage($dialog, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null   # WM_CLOSE
    Start-Sleep -Milliseconds 600
    $ps.Dispose(); $rs.Dispose()
}

$binDir = Join-Path (Split-Path -Parent $PSScriptRoot) "bin\Debug"
$dll = Join-Path $binDir "Futurez.Xrm.Tools.DocTemplateManager.dll"
if (-not (Test-Path $dll)) { throw "Build first: $dll is missing." }

# --- before: exactly what PerformDownloadTemplates used to run -------------------------------

Save-Dialog -Label "before (FolderBrowserDialog)" -Path (Join-Path $Out "dialog-before.png") -PrintFlags 0 -Show {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Select a destination folder for your download"
    $dlg.RootFolder = [System.Environment+SpecialFolder]::MyComputer
    $dlg.ShowNewFolderButton = $true
    $null = $dlg.ShowDialog()
}

# --- after: FolderPicker out of the built assembly -------------------------------------------

Save-Dialog -Label "after (FolderPicker/IFileOpenDialog)" -Path (Join-Path $Out "dialog-after.png") -Arg $dll -Show {
    param([string]$dll)
    $asm = [System.Reflection.Assembly]::LoadFrom($dll)
    # FolderPicker is internal, so it is reached by name rather than through a using.
    $t = $asm.GetType("Futurez.Xrm.Tools.FolderPicker", $true)
    $m = $t.GetMethod("Pick", [System.Reflection.BindingFlags]"Public,NonPublic,Static")
    $null = $m.Invoke($null, @($null, "Select a destination folder for your download", $null))
}

Write-Host "Done. Shots in $Out"
