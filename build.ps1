# Builds the tool and drops it into the XrmToolBox you use for real work.
#
# Unlike the sibling tools this is the non-SDK, packages.config project inherited from
# upstream, so two things differ. Packages are restored by nuget.exe, because dotnet restore
# only understands PackageReference. And the build runs on the full MSBuild that ships with
# Visual Studio rather than on dotnet build, because the .resx files hold images and the SDK
# build refuses those (MSB3823/MSB3822) unless the project takes on a System.Resources.
# Extensions dependency that upstream does not have.

$ErrorActionPreference = "Stop"

$solution = Join-Path $PSScriptRoot "Futurez.Xrm.Tools.DocTemplateManager.sln"

if (-not (Test-Path (Join-Path $PSScriptRoot "packages"))) {
    $nuget = Get-Command nuget -ErrorAction SilentlyContinue
    if (-not $nuget) {
        throw "packages\ is missing and nuget.exe is not on PATH. Get it from https://dist.nuget.org/win-x86-commandline/latest/nuget.exe, then re-run."
    }
    & $nuget.Source restore $solution
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
$msbuild = $null
if (Test-Path $vswhere) {
    $msbuild = & $vswhere -latest -prerelease -products * -requires Microsoft.Component.MSBuild `
        -find "MSBuild\**\Bin\amd64\MSBuild.exe" | Select-Object -First 1
}
if (-not $msbuild) {
    $msbuild = (Get-Command msbuild -ErrorAction SilentlyContinue).Source
}
if (-not $msbuild) {
    throw "MSBuild was not found. Install Visual Studio or the Build Tools with the MSBuild component."
}

& $msbuild $solution /t:Build /p:Configuration=Debug /p:Platform="Any CPU" /v:minimal /nologo
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$pluginDir = "C:\Users\kk\Downloads\XrmToolbox\Plugins"
if (-not (Test-Path $pluginDir)) { New-Item -ItemType Directory -Path $pluginDir | Out-Null }

# No target framework folder in the path: a non-SDK project writes straight into bin\Debug.
$source = Join-Path $PSScriptRoot "bin\Debug\Futurez.Xrm.Tools.DocTemplateManager.dll"
Copy-Item $source -Destination $pluginDir -Force

Write-Host "Built and deployed Futurez.Xrm.Tools.DocTemplateManager.dll to $pluginDir"
