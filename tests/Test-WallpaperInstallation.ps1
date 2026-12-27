$ErrorActionPreference = 'Stop'
$source = Get-Content -Raw (Join-Path $PSScriptRoot '../HostConfig.ps1')
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors }
$setup = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.TryStatementAst] -and
        $node.Extent.Text -like "*Install-LabFile -FileName 'LabWallpaper.bmp'*"
}, $true)
if (-not $setup) { throw 'Wallpaper installation is missing.' }
$block = [scriptblock]::Create($setup.Extent.Text)

function Install-LabFile {
    param($FileName, $DestinationDirectory)
    $script:downloads += $FileName
    $script:destinations += $DestinationDirectory
    return $FileName -ne $script:failedFile
}
function New-Item { param($Path, $ItemType, [switch]$Force) $script:created += $Path }
function Set-ItemProperty {
    param($Path, $Name, $Value)
    if ($script:registryFails) { throw 'Registry unavailable' }
    $script:properties[$Name] = $Value
}
function New-ItemProperty { param($Path, $Name, $PropertyType, $Value, [switch]$Force) $script:properties[$Name] = $Value }
$oldProgramFiles = $env:ProgramFiles
$oldSystemRoot = $env:SystemRoot
$env:ProgramFiles = $PSScriptRoot
$env:SystemRoot = $PSScriptRoot
try {
    $script:downloads = @(); $script:destinations = @(); $script:created = @(); $script:properties = @{}
    & $block
    if (($script:downloads -join ',') -ne 'LabWallpaper.bmp,Set-LabWallpaper.ps1' -or
        @($script:destinations | Where-Object { $_ -notlike '*Azure Hyper-V Lab' }).Count -ne 0 -or
        $script:properties.IsInstalled -ne 1 -or
        $script:properties.StubPath -notlike '*Azure Hyper-V Lab*Set-LabWallpaper.ps1*' -or
        $script:properties.StubPath -like '*ExecutionPolicy*') {
        throw 'Wallpaper installation did not register the protected user-session script.'
    }
    foreach ($missing in @('LabWallpaper.bmp', 'Set-LabWallpaper.ps1')) {
        $script:failedFile = $missing; $script:properties = @{}
        & $block
        if ($script:properties.Count) { throw "Registered wallpaper with missing $missing." }
    }
    $script:failedFile = $null; $script:registryFails = $true
    $warnings = @(& $block 3>&1)
    if ($warnings[0].Message -notlike '*Registry unavailable*') { throw 'Wallpaper registration failure was not surfaced.' }
}
finally { $env:ProgramFiles = $oldProgramFiles; $env:SystemRoot = $oldSystemRoot }
Write-Host 'PASS: wallpaper installation registers only after downloads and reports optional failures'
