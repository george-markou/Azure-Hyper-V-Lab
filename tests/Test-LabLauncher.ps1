$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$source = Get-Content -Raw (Join-Path $repo 'HostConfig.ps1')
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors }
$function = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Install-LabFile'
}, $true)
if (-not $function) { throw 'Missing lab file installer.' }
. ([scriptblock]::Create($function.Extent.Text))

function Join-Path { param($Path, $ChildPath) "$Path\$ChildPath" }
function Invoke-WebRequest {
    param($Uri, $OutFile, [switch]$UseBasicParsing)
    if ($script:downloadFails) { throw 'Simulated download failure' }
}
function Get-Item { param($LiteralPath) [pscustomobject]@{ Length = $script:downloadLength } }
function Move-Item { param($LiteralPath, $Destination, [switch]$Force) $script:moved = $true }
function Test-Path { param($LiteralPath) $true }
function Remove-Item { param($LiteralPath, [switch]$Force) $script:removed += $LiteralPath }

$script:downloadLength = 100
$script:removed = @()
$script:moved = $false
if ((Install-LabFile 'LabLauncher.hta') -ne $true -or -not $script:moved) { throw 'Successful download was not installed.' }
$script:downloadFails = $true
$script:moved = $false
$messages = @(Install-LabFile 'LabLauncher.hta' 3>&1)
if ($messages[-1] -ne $false -or $script:moved -or $messages[0].Message -notlike '*Simulated download failure*') {
    throw 'Failed download was not surfaced.'
}
$script:downloadFails = $false
$script:downloadLength = 0
$messages = @(Install-LabFile 'LabLauncher.hta' 3>&1)
if ($messages[-1] -ne $false -or $messages[0].Message -notlike '*empty*') { throw 'Empty download was accepted.' }
Write-Host 'PASS: lab downloads reject errors and empty files'

$setup = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.IfStatementAst] -and
        $node.Extent.Text.StartsWith("if (Install-LabFile -FileName 'LabLauncher.hta')")
}, $true)
if (-not $setup) { throw 'Missing launcher setup.' }
$setupBlock = [scriptblock]::Create($setup.Extent.Text)
$script:saved = $false
$script:config = $null
$script:removed = @()
$UseManagedIdentity = $true
$shell = [pscustomobject]@{}
$shell | Add-Member ScriptMethod CreateShortcut {
    param($path)
    $shortcut = [pscustomobject]@{ TargetPath = ''; Arguments = ''; WorkingDirectory = ''; IconLocation = '' }
    $shortcut | Add-Member ScriptMethod Save {
        if ($script:saveFails) { throw 'Simulated shortcut failure' }
        $script:saved = $true
    }
    $script:shortcut = $shortcut
    $shortcut
}
function Install-LabFile {
    param($FileName)
    $script:installedFiles += $FileName
    $script:launcherInstalled -and $FileName -ne $script:failedFile
}
function Set-Content {
    param($LiteralPath, $Encoding, [Parameter(ValueFromPipeline)]$Value)
    process {
        if ($script:configFails) { throw 'Simulated configuration write failure' }
        $script:configPath = $LiteralPath
        $script:config = $Value
    }
}
$configStatement = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.PipelineAst] -and
        $node.Extent.Text.StartsWith('@{ useManagedIdentity = [bool]$UseManagedIdentity }')
}, $true)
if (-not $configStatement -or $configStatement.Extent.StartOffset -ge $setup.Extent.StartOffset) {
    throw 'Configuration must be written before optional launcher installation.'
}
$configBlock = [scriptblock]::Create($configStatement.Extent.Text)
foreach ($identityMode in @($false, $true)) {
    $UseManagedIdentity = $identityMode
    & $configBlock
    $actual = ($script:config | ConvertFrom-Json).useManagedIdentity
    if ($actual -isnot [bool] -or $actual -ne $identityMode -or
        $script:configPath -ne 'F:\VMS\Scenarios\LabLauncher.config.json') {
        throw 'Automatic launcher configuration has the wrong identity mode or path.'
    }
}
$script:configFails = $true
$writeFailed = $false
try { & $configBlock }
catch {
    if ($_.Exception.Message -notlike '*Simulated configuration write failure*') { throw }
    $writeFailed = $true
}
if (-not $writeFailed) { throw 'Configuration write failure was concealed.' }
$script:configFails = $false
Write-Host 'PASS: automatic identity configuration handles both modes and surfaces write failures'
$script:launcherInstalled = $false
$script:installedFiles = @()
& $setupBlock
if ($script:saved -or $script:removed.Count -or -not $script:config) {
    throw 'Failed launcher download changed shortcuts or lost the automatic configuration.'
}
$script:launcherInstalled = $true
$script:saveFails = $true
$messages = @(& $setupBlock 3>&1)
if ($script:removed.Count -or $messages[0].Message -notlike '*Simulated shortcut failure*') {
    throw 'Old shortcuts were removed after launcher shortcut creation failed.'
}
$script:saveFails = $false
$script:failedFile = 'Invoke-LabScenario.ps1'
$messages = @(& $setupBlock 3>&1)
if ($script:saved -or $script:removed.Count -or $messages[0].Message -notlike '*runner could not be installed*') {
    throw 'Missing runner was not surfaced or old shortcuts were removed.'
}
$script:failedFile = 'LabBanner.png'
$messages = @(& $setupBlock 3>&1)
if ($script:saved -or $script:removed.Count -or $messages[0].Message -notlike '*banner could not be installed*') {
    throw 'Missing banner was not surfaced or old shortcuts were removed.'
}
$script:failedFile = ''
& $setupBlock
if (-not $script:saved -or $script:removed.Count -ne 3 -or
    -not ($script:config | ConvertFrom-Json).useManagedIdentity -or
    $script:shortcut.Arguments -ne '"F:\VMS\Scenarios\LabLauncher.hta"' -or
    $script:shortcut.IconLocation -ne 'F:\VMS\Scenarios\LabLauncher.ico,0' -or
    'LabBanner.png' -notin $script:installedFiles -or 'Invoke-LabScenario.ps1' -notin $script:installedFiles) {
    throw 'Launcher installation or migration was incorrect.'
}
Write-Host 'PASS: launcher migration preserves old shortcuts on failure'
