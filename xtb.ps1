# Builds the tool and launches a private XrmToolBox instance that contains nothing but it.
#
# The instance lives in .xtb and is created from scratch, so it cannot disturb the
# XrmToolBox you use for real work: its own Plugins folder, its own settings, its own
# connection list. Delete the folder to undo everything this script did.
#
#   .\xtb.ps1              # build, wire up, launch
#   .\xtb.ps1 -Reset       # throw the instance away and rebuild it
#   .\xtb.ps1 -NoLaunch    # set it up without starting XrmToolBox
#
# The connection points at the active organization of the current pac auth profile. Pass
# -Environment <url> to aim somewhere else.
#
# test_doc.docx is left on the clipboard, because the tool takes a local .docx to upload and
# that is the one thing you always have to go and find.
#
# Unlike the sibling tools this is a non-SDK, packages.config project inherited from
# upstream, which dotnet build cannot compile at all: the .resx files hold images and the SDK
# build refuses those. So build.ps1 does the build on the full MSBuild, and the sandbox is
# asked not to build again (-NoBuild) but to take the dll build.ps1 produced, which lands in
# bin\Debug with no target framework folder in the path.
#
# Everything that is XrmToolBox rather than Document Template Manager lives in the XtbSandbox
# module (github.com/comentality/xrmtoolbox-sandbox), shared with the other tools.

param(
    [string]$Environment,
    [string]$XrmToolBoxPath,
    [switch]$Reset,
    [switch]$NoLaunch
)

$ErrorActionPreference = "Stop"

if (-not (Get-Module -ListAvailable XtbSandbox)) {
    throw "XtbSandbox is not installed. Run: Install-Module XtbSandbox -Scope CurrentUser`n(see https://github.com/comentality/xrmtoolbox-sandbox)"
}
Import-Module XtbSandbox

& (Join-Path $PSScriptRoot "build.ps1")
if ($LASTEXITCODE -ne 0) { throw "Build failed with exit code $LASTEXITCODE." }

Start-XtbSandbox @PSBoundParameters `
    -InstanceRoot   (Join-Path $PSScriptRoot ".xtb") `
    -ProjectPath    (Join-Path $PSScriptRoot "Futurez.Xrm.Tools.DocTemplateManager.csproj") `
    -NoBuild `
    -DllPath        (Join-Path $PSScriptRoot "bin\Debug\Futurez.Xrm.Tools.DocTemplateManager.dll") `
    -ToolName       "Document Template Manager" `
    -ConnectionName "DocTemplateManager E2E" `
    -Clipboard      (Join-Path $PSScriptRoot "test_doc.docx")
