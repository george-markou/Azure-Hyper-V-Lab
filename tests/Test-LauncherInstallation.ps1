$ErrorActionPreference = 'Stop'
$source = Get-Content -Raw (Join-Path $PSScriptRoot '../HostConfig.ps1')
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors }
$installer = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Install-LabLauncher'
}, $true)
if (-not $installer) { throw 'Launcher installer is missing.' }
. ([scriptblock]::Create($installer.Extent.Text))

$root = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-launcher-test-' + [guid]::NewGuid().ToString('N'))
$fixture = Join-Path $root 'fixture'
$scenarioDirectory = Join-Path $root 'host-scenarios'
$installDirectory = Join-Path $root 'install'
$script:archive = Join-Path $root 'release.zip'
$script:checksum = Join-Path $root 'release.sha256'
$files = @('Initialize-Lab.ps1', 'Deploy-ADScenario.ps1', 'Deploy-WebSqlScenario.ps1',
    'Deploy-ArcScenario.ps1', 'Deploy-ClientScenario.ps1', 'Get-LabResetInventory.ps1',
    'Remove-LabSelectedVMs.ps1', 'Invoke-LabScenario.ps1')
$shell = [pscustomobject]@{}
$shell | Add-Member ScriptMethod CreateShortcut {
    param($path)
    $shortcut = [pscustomobject]@{ Path = $path; TargetPath = ''; WorkingDirectory = ''; IconLocation = '' }
    $shortcut | Add-Member ScriptMethod Save { $script:shortcuts += $this }
    $shortcut
}
function Invoke-WebRequest {
    param($Uri, $OutFile, [switch]$UseBasicParsing)
    if ($script:downloadFails) { throw 'Simulated download failure' }
    $source = if ($Uri -like '*.zip') { $script:archive } else { $script:checksum }
    Microsoft.PowerShell.Management\Copy-Item -LiteralPath $source -Destination $OutFile
}
function Copy-Item {
    param($LiteralPath, $Destination, [switch]$Force)
    if ($script:failRollback -and $LiteralPath -like '*backup*Initialize-Lab.ps1') {
        throw 'Simulated rollback failure'
    }
    if ($script:failCopy -and $LiteralPath -like '*launcher-vtest*Deploy-WebSqlScenario.ps1') {
        $script:failCopy = $false
        throw 'Simulated scenario copy failure'
    }
    Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force:$Force
}
function New-TestArchive {
    if (Test-Path -LiteralPath $script:archive) { Remove-Item -LiteralPath $script:archive }
    Compress-Archive -Path (Join-Path $fixture '*') -DestinationPath $script:archive
    (Get-FileHash -LiteralPath $script:archive -Algorithm SHA256).Hash |
        Set-Content -LiteralPath $script:checksum -Encoding ASCII
}
function Install-TestLauncher {
    Install-LabLauncher -ScenarioDirectory $scenarioDirectory -InstallDirectory $installDirectory `
        -ReleaseUrl 'https://example.invalid/release' -Version 'launcher-vtest' -Shell $shell `
        -DesktopShortcut 'desktop.lnk' -StartMenuShortcut 'start.lnk'
}
function Assert-Failure {
    param([string]$Expected)
    try { Install-TestLauncher; throw 'Installation unexpectedly succeeded.' }
    catch {
        if ($_.Exception.Message -notlike "*$Expected*") { throw }
    }
}
try {
    New-Item -ItemType Directory -Path (Join-Path $fixture 'app'), (Join-Path $fixture 'scenarios'), $scenarioDirectory -Force | Out-Null
    foreach ($file in @('LabStudio.exe', 'LabStudio.dll', 'LabStudio.runtimeconfig.json')) {
        Set-Content -LiteralPath (Join-Path $fixture "app/$file") -Value 'test application file'
    }
    foreach ($file in $files) { Set-Content -LiteralPath (Join-Path $fixture "scenarios/$file") -Value "new $file" }
    New-TestArchive

    $script:shortcuts = @()
    $script:downloadFails = $true
    Assert-Failure 'Simulated download failure'
    $script:downloadFails = $false
    Set-Content -LiteralPath $script:checksum -Value ('0' * 64)
    Assert-Failure 'checksum'
    if ($script:shortcuts.Count) { throw 'A shortcut was created after a failed download.' }

    Remove-Item -LiteralPath (Join-Path $fixture 'app/LabStudio.dll')
    New-TestArchive
    Assert-Failure 'missing a required file'
    Set-Content -LiteralPath (Join-Path $fixture 'app/LabStudio.dll') -Value 'test application file'
    New-TestArchive
    New-Item -ItemType Directory -Path (Join-Path $scenarioDirectory 'Runs') | Out-Null
    Set-Content -LiteralPath (Join-Path $scenarioDirectory 'Runs/active-run.json') -Value '{}'
    Assert-Failure 'active'
    Remove-Item -LiteralPath (Join-Path $scenarioDirectory 'Runs/active-run.json')

    foreach ($file in $files) { Set-Content -LiteralPath (Join-Path $scenarioDirectory $file) -Value "old $file" }
    $script:failCopy = $true
    Assert-Failure 'previous files were restored'
    foreach ($file in $files) {
        if ((Get-Content -LiteralPath (Join-Path $scenarioDirectory $file) -Raw).Trim() -ne "old $file") {
            throw "Previous scenario was not restored: $file"
        }
    }
    if ($script:shortcuts.Count) { throw 'A shortcut was created after a scenario installation failure.' }

    Install-TestLauncher
    if ($script:shortcuts.Count -ne 2 -or
        @($script:shortcuts | Where-Object { $_.TargetPath -notlike '*launcher-vtest*app*LabStudio.exe' -or
            $_.WorkingDirectory -ne $scenarioDirectory }).Count -ne 0) {
        throw 'The desktop and Start menu shortcuts do not target the installed application.'
    }
    foreach ($file in $files) {
        if ((Get-Content -LiteralPath (Join-Path $scenarioDirectory $file) -Raw).Trim() -ne "new $file") {
            throw "Scenario was not installed: $file"
        }
    }
    Install-TestLauncher
    if ($script:shortcuts.Count -ne 4) { throw 'Reinstallation did not recreate both shortcuts.' }
    $script:failCopy = $true
    $script:failRollback = $true
    Assert-Failure 'Backups retained'
    $stages = @(Get-ChildItem -LiteralPath $installDirectory -Directory -Force | Where-Object Name -like '.staging-*')
    if ($stages.Count -ne 1 -or -not (Test-Path -LiteralPath (Join-Path $stages[0].FullName 'backup/Initialize-Lab.ps1'))) {
        throw 'Rollback failure did not preserve the backup for recovery.'
    }
    Write-Host 'PASS: release verification, active-run protection, rollback, shortcuts, and reinstall'
}
finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
