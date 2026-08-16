# Creates mock document templates in the test organization, so the tool has something to
# list, select and download. Without them the grid is empty and the download path cannot be
# exercised at all.
#
#   .\tests\seed.ps1              # create the mock templates
#   .\tests\seed.ps1 -List        # just show what is there
#   .\tests\seed.ps1 -Remove      # delete the ones this script created
#
# Runs on Windows PowerShell 5.1, not pwsh: CrmServiceClient is a net462 assembly and its
# dependencies do not load on .NET 8. The assemblies come from the tool's own build output,
# which is the one place they are all gathered together, so build.ps1 has to have run.
#
# Every template is a copy of test_doc.docx under a different name. That file is a genuine
# Word template for cr543_opportunity, and Dataverse validates the customXml against the
# entity it names, so cloning a real one is the only way to get content it will accept
# without hand-building the mapping.

param(
    [string]$Environment,
    [switch]$List,
    [switch]$Dump,
    [switch]$Broken,
    [switch]$Remove
)

$ErrorActionPreference = "Stop"

if ($PSVersionTable.PSEdition -eq "Core") {
    $self = $MyInvocation.MyCommand.Path
    $argv = @()
    if ($Environment) { $argv += @("-Environment", $Environment) }
    if ($List)        { $argv += "-List" }
    if ($Dump)        { $argv += "-Dump" }
    if ($Broken)      { $argv += "-Broken" }
    if ($Remove)      { $argv += "-Remove" }
    & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $self @argv
    exit $LASTEXITCODE
}

$root   = Split-Path -Parent $PSScriptRoot
$binDir = Join-Path $root "bin\Debug"
if (-not (Test-Path (Join-Path $binDir "Microsoft.Xrm.Tooling.Connector.dll"))) {
    throw "bin\Debug is missing the SDK assemblies. Run build.ps1 first."
}

# The SDK spreads itself over a dozen assemblies that find each other by name at runtime,
# so point the loader at the build output rather than loading each one in the right order.
$onResolve = {
    param($s, $e)
    $name = (New-Object System.Reflection.AssemblyName($e.Name)).Name
    $path = Join-Path $binDir "$name.dll"
    if (Test-Path $path) { return [System.Reflection.Assembly]::LoadFrom($path) }
    return $null
}
[System.AppDomain]::CurrentDomain.add_AssemblyResolve($onResolve)
Add-Type -Path (Join-Path $binDir "Microsoft.Xrm.Tooling.Connector.dll")

if (-not $Environment) {
    $who = pac org who --json | ConvertFrom-Json
    if (-not $who.OrgUrl) { throw "pac has no active organization. Run 'pac auth create' or pass -Environment." }
    $Environment = $who.OrgUrl
}
$Environment = $Environment.TrimEnd('/')

# The same public client id and reply url XrmToolBox signs in with, so this reuses the token
# already cached for that sign in instead of asking for another one.
$conn = "AuthType=OAuth;Url=$Environment;" +
        "AppId=51f81489-12ee-4a9e-aaae-a2591f45987d;" +
        "RedirectUri=app://58145B91-0C36-4500-8554-080854F2AC97;" +
        "LoginPrompt=Auto;RequireNewInstance=False"

Write-Host "Connecting to $Environment ..."
$svc = New-Object Microsoft.Xrm.Tooling.Connector.CrmServiceClient($conn)
if (-not $svc.IsReady) { throw "Connect failed: $($svc.LastCrmError)" }
Write-Host "Connected as $($svc.OAuthUserId) to $($svc.ConnectedOrgFriendlyName)."

Add-Type -AssemblyName System.Runtime.Serialization

# The record is built in C# rather than in PowerShell. Assigning through Entity's indexer
# from PowerShell stores a PSObject wrapper around the value, which survives all the way to
# the WCF serializer and fails there with a deserialization error that names
# System.Management.Automation instead of the attribute -- and casting at the call site does
# not prevent it, because the wrapping happens at the indexer's object parameter.
Add-Type -ReferencedAssemblies @(
    (Join-Path $binDir "Microsoft.Xrm.Sdk.dll"),
    (Join-Path $binDir "Microsoft.Xrm.Tooling.Connector.dll"),
    "System.Runtime.Serialization.dll"
) -TypeDefinition @"
using System;
using Microsoft.Xrm.Sdk;
using Microsoft.Xrm.Tooling.Connector;

public static class TemplateSeed
{
    public static Guid Create(CrmServiceClient svc, string name, int documentType, string entityLogicalName, string content)
    {
        var e = new Entity("documenttemplate");
        e["name"] = name;
        e["documenttype"] = new OptionSetValue(documentType);
        e["associatedentitytypecode"] = entityLogicalName;
        e["content"] = content;
        return svc.Create(e);
    }
}
"@

function Get-Templates {
    $q = New-Object Microsoft.Xrm.Sdk.Query.QueryExpression("documenttemplate")
    $q.ColumnSet = New-Object Microsoft.Xrm.Sdk.Query.ColumnSet(@("name", "documenttype", "associatedentitytypecode", "status"))
    $q.AddOrder("name", [Microsoft.Xrm.Sdk.Query.OrderType]::Ascending)
    return $svc.RetrieveMultiple($q).Entities
}

function Show-Templates {
    $rows = Get-Templates
    if (-not $rows -or $rows.Count -eq 0) {
        Write-Host "No document templates in this organization."
        return
    }
    Write-Host "$($rows.Count) document template(s):"
    foreach ($r in $rows) {
        $type = if ($r.Contains("documenttype")) { $r["documenttype"].Value } else { "?" }
        $ent  = if ($r.Contains("associatedentitytypecode")) { $r["associatedentitytypecode"] } else { "?" }
        "{0,-34} type={1} entity={2}" -f $r["name"], $type, $ent | Write-Host
    }
}

if ($List) { Show-Templates; exit 0 }

# The tool reads associatedentitytypecode twice, as a raw string and as a formatted value,
# and throws if either is missing. -Dump shows what the server actually returns for it.
if ($Dump) {
    $q = New-Object Microsoft.Xrm.Sdk.Query.QueryExpression("documenttemplate")
    $q.ColumnSet = New-Object Microsoft.Xrm.Sdk.Query.ColumnSet($true)
    $rows = $svc.RetrieveMultiple($q).Entities
    if ($rows.Count -eq 0) { Write-Host "No templates to dump."; exit 0 }
    $r = $rows[0]
    Write-Host "Dumping '$($r["name"])'"
    foreach ($k in @("associatedentitytypecode", "documenttype", "status")) {
        if ($r.Contains($k)) {
            $v = $r[$k]
            Write-Host ("  {0,-26} raw='{1}' type={2}" -f $k, $v, $v.GetType().FullName)
        } else {
            Write-Host ("  {0,-26} ATTRIBUTE ABSENT" -f $k)
        }
        if ($r.FormattedValues.ContainsKey($k)) {
            Write-Host ("  {0,-26} formatted='{1}'" -f "", $r.FormattedValues[$k])
        } else {
            Write-Host ("  {0,-26} NO FORMATTED VALUE" -f "")
        }
    }
    Write-Host "  formatted keys present: $($r.FormattedValues.Keys -join ', ')"
    exit 0
}

# The names read like the out of the box Dataverse templates, so a screenshot of the grid
# looks like a real organization rather than "test 1, test 2, test 3". Each is paired with
# the table it claims to be for, which is what fills the Associated Entity column.
#
# More candidates than are needed, because associatedentitytypecode is validated against the
# tables the organization actually has, and a bare Dataverse environment has no Sales or
# Marketing tables at all: campaign, invoice, quote and opportunity are all absent from one.
$candidates = @(
    @{ Name = "Account Summary";        Entity = "account" },
    @{ Name = "Contact Details";        Entity = "contact" },
    @{ Name = "Case Resolution Report"; Entity = "incident" },
    @{ Name = "Opportunity Review";     Entity = "opportunity" },
    @{ Name = "Quote Summary";          Entity = "quote" },
    @{ Name = "Task Report";            Entity = "task" },
    @{ Name = "Team Roster";            Entity = "team" },
    @{ Name = "User Directory";         Entity = "systemuser" },
    @{ Name = "Appointment Schedule";   Entity = "appointment" },
    @{ Name = "Email Digest";           Entity = "email" }
)
$WANTED = 6

function Get-EntityTypeCode {
    param([string]$LogicalName)
    try {
        $req = New-Object Microsoft.Xrm.Sdk.Messages.RetrieveEntityRequest
        $req.LogicalName = $LogicalName
        $req.EntityFilters = [Microsoft.Xrm.Sdk.Metadata.EntityFilters]::Entity
        $md = ([Microsoft.Xrm.Sdk.Messages.RetrieveEntityResponse]$svc.Execute($req)).EntityMetadata
        return [int]$md.ObjectTypeCode
    } catch {
        return $null
    }
}

# Setting associatedentitytypecode is not enough on its own: the server takes the associated
# table from the template content's customXml and writes the attribute from that, so a
# template whose content names a table this organization does not have lands as "none" with
# no formatted value at all -- which is exactly what the tool then crashes on.
#
# test_doc.docx is a template for cr543_opportunity, object type code 10654. Rebinding it
# means rewriting that pair in the two customXml parts that declare it: item1.xml carries
# the schema in its namespace and root element, itemProps1.xml repeats it as a schemaRef.
function New-ReboundContent {
    param([string]$SourceDocx, [string]$LogicalName, [int]$TypeCode)

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("tpl-" + [guid]::NewGuid().ToString("N") + ".docx")
    Copy-Item -LiteralPath $SourceDocx -Destination $tmp

    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::Open($tmp, [System.IO.Compression.ZipArchiveMode]::Update)
    try {
        foreach ($part in @("customXml/item1.xml", "customXml/itemProps1.xml")) {
            $entry = $zip.Entries | Where-Object { $_.FullName -eq $part }
            if (-not $entry) { continue }

            $sr = New-Object System.IO.StreamReader($entry.Open())
            $text = $sr.ReadToEnd(); $sr.Close()

            $text = $text.Replace("document-template/cr543_opportunity/10654/", "document-template/$LogicalName/$TypeCode/")
            $text = $text.Replace("<cr543_opportunity ", "<$LogicalName ").Replace("</cr543_opportunity>", "</$LogicalName>")

            $s = $entry.Open()
            $s.SetLength(0)
            $sw = New-Object System.IO.StreamWriter($s)
            $sw.Write($text); $sw.Flush(); $sw.Close()
        }
    } finally {
        $zip.Dispose()
    }

    $bytes = [IO.File]::ReadAllBytes($tmp)
    Remove-Item -LiteralPath $tmp -Force
    return [Convert]::ToBase64String($bytes)
}

$names = $candidates | ForEach-Object { $_.Name }

if ($Remove) {
    $existing = Get-Templates | Where-Object { $names -contains $_["name"] }
    foreach ($r in $existing) {
        $svc.Delete("documenttemplate", $r.Id)
        Write-Host "Deleted $($r["name"])"
    }
    if (-not $existing) { Write-Host "Nothing to delete." }
    exit 0
}

$docx = Join-Path $root "test_doc.docx"
if (-not (Test-Path $docx)) { throw "test_doc.docx not found at $docx." }

# The record the crash is about: content left bound to cr543_opportunity, a table this
# organization does not have. The server cannot resolve it, so the attribute lands as 'none'
# with no formatted value beside it, which is the state the tool used to die on. Uploaded
# unrebound, i.e. exactly what happens when a template is moved between organizations.
if ($Broken) {
    $name = "Unresolvable Table (repro)"
    if (@(Get-Templates | ForEach-Object { $_["name"] }) -contains $name) {
        Write-Host "'$name' is already there."
    } else {
        $raw = [Convert]::ToBase64String([IO.File]::ReadAllBytes($docx))
        $id = [TemplateSeed]::Create($svc, $name, 2, "account", $raw)
        Write-Host "Created '$name' ($id)"
    }
    Write-Host ""
    & $MyInvocation.MyCommand.Path -Dump
    exit 0
}

$WORD = 2

# associatedentitytypecode reads as an integer but is a string attribute holding the table's
# logical name. Putting a number in it creates a record that Dataverse accepts and the tool
# then crashes on, because it reads the attribute as a string.
Write-Host "Checking which tables this organization has ..."
$templates = @()
foreach ($c in $candidates) {
    if ($templates.Count -ge $WANTED) { break }
    $code = Get-EntityTypeCode $c.Entity
    if ($null -ne $code) {
        $templates += @{ Name = $c.Name; Entity = $c.Entity; TypeCode = $code }
    } else {
        Write-Host "  no '$($c.Entity)' table here, skipping $($c.Name)"
    }
}
if ($templates.Count -eq 0) { throw "None of the candidate tables exist in this organization." }

$existingNames = @(Get-Templates | ForEach-Object { $_["name"] })
foreach ($t in $templates) {
    if ($existingNames -contains $t.Name) {
        Write-Host "Skipped $($t.Name) (already there)."
        continue
    }
    $content = New-ReboundContent -SourceDocx $docx -LogicalName $t.Entity -TypeCode $t.TypeCode
    $id = [TemplateSeed]::Create($svc, $t.Name, $WORD, $t.Entity, $content)
    if (-not $id) { throw "Create failed for '$($t.Name)': $($svc.LastCrmError)" }
    Write-Host "Created $($t.Name) -> $($t.Entity) ($($t.TypeCode)) ($id)"
}

Write-Host ""
Show-Templates
