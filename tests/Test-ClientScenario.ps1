$ErrorActionPreference = 'Stop'
$path = Join-Path (Split-Path -Parent $PSScriptRoot) 'scenarios/Deploy-ClientScenario.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }

# The deployment requires Windows modules; isolate the preflight with mocked host commands.
$source = (Get-Content -LiteralPath $path -Raw) -replace '(?m)^#Requires .*\r?\n', ''
$scenario = [scriptblock]::Create($source)
$root = Join-Path ([System.IO.Path]::GetTempPath()) ("lab-client-test-" + [guid]::NewGuid().ToString('N'))
$iso = Join-Path $root 'client.iso'
$disks = Join-Path $root 'disks'
$base = Join-Path $root 'W11-Base.vhdx'
$password = ConvertTo-SecureString 'lab-test-password' -AsPlainText -Force

function Get-DiskImage { param($ImagePath) [pscustomobject]@{ Attached = $false } }
function Get-VMSwitch { param($Name) [pscustomobject]@{ Name = $Name } }
function Get-VM {
    param($Name)
    if ($Name -eq 'LAB-DC01') { return [pscustomobject]@{ State = 'Running' } }
    if ($script:vmCollision -and $Name -eq 'LAB-PC01') { return [pscustomobject]@{ Name = $Name } }
}
function Get-VMNetworkAdapter { [pscustomobject]@{ IPAddresses = @('172.16.0.5'); SwitchName = 'Nat-Switch' } }
function Invoke-Command { [pscustomobject]@{ DNSRoot = 'corp.lab.internal'; NetBIOSName = 'CORP' } }
function Mount-DiskImage { $script:isoMounted = $true; [pscustomobject]@{} }
function Dismount-DiskImage { $script:isoUnmounted = $true }
function Get-Volume { [pscustomobject]@{ DriveLetter = 'X' } }
function Get-WindowsImage {
    param($ImagePath, $Index)
    if ($Index) { return [pscustomobject]@{ Architecture = $script:architecture } }
    if ($script:imagePresent) { return [pscustomobject]@{ ImageName = 'Windows 11 Enterprise Evaluation'; ImageIndex = 1 } }
    return [pscustomobject]@{ ImageName = 'Windows 11 Pro'; ImageIndex = 1 }
}
function New-VHD {
    param($Path, $SizeBytes, [switch]$Dynamic, $ParentPath, [switch]$Differencing)
    if ($Differencing) { $script:childParent = $ParentPath }
    else { Set-Content -LiteralPath $Path -Value 'vhd' }
}
function Get-VHD { param($Path) [pscustomobject]@{ Attached = $false } }
function Mount-VHD { param($Path, [switch]$Passthru) [pscustomobject]@{ Path = $Path } }
function Get-Disk { throw 'Synthetic disk lookup failure' }
function Get-Partition {}
function Dismount-VHD { param($Path) $script:vhdUnmounted = $true }
function New-VM {
    param($Name, $Generation, $MemoryStartupBytes, $VHDPath, $SwitchName)
    if ($Generation -ne 2 -or $MemoryStartupBytes -ne 4GB) { throw 'Incorrect client VM generation or memory.' }
    $script:vmActions += "$Name`:create"
}
function Set-VM { param($Name) $script:vmActions += "$Name`:configure" }
function Set-VMFirmware {
    param($VMName, $EnableSecureBoot)
    if ($EnableSecureBoot -ne 'On') { throw 'Secure Boot was not enabled.' }
    $script:vmActions += "$VMName`:secureboot"
}
function Set-VMKeyProtector {
    param($VMName, [switch]$NewLocalKeyProtector)
    if (-not $NewLocalKeyProtector) { throw 'Local key protector was not requested.' }
    $script:vmActions += "$VMName`:protector"
}
function Enable-VMTPM { param($VMName) $script:vmActions += "$VMName`:tpm" }
function Start-VM { param($Name) $script:vmActions += "$Name`:start" }
function Start-BitsTransfer {
    param($Source, $Destination, [switch]$Asynchronous, $DisplayName)
    $script:bitsStarted++
    $script:bitsSource = $Source
    $script:bitsDestination = $Destination
    [pscustomobject]@{ JobState = $script:bitsState; ErrorDescription = 'synthetic error' }
}
function Complete-BitsTransfer {
    param($BitsJob)
    if ($script:writeDownload) { Set-Content -LiteralPath $script:bitsDestination -Value 'downloaded ISO' }
}
function Remove-BitsTransfer { param($BitsJob) $script:bitsRemoved++ }

function Assert-Failure ([string]$Expected) {
    try { & $scenario -Password $password -IsoPath $iso -BaseVhd $base -DiskPath $disks; throw 'Scenario unexpectedly succeeded.' }
    catch { if ($_.Exception.Message -notlike "*$Expected*") { throw } }
}

try {
    [void](New-Item -ItemType Directory -Path $root)
    $script:bitsStarted = 0
    $script:vmCollision = $true
    Assert-Failure 'VM LAB-PC01 already exists'
    if ($script:bitsStarted) { throw 'Downloaded the ISO despite an existing VM.' }
    $script:vmCollision = $false
    [void](New-Item -ItemType Directory -Path $disks)
    Set-Content -LiteralPath (Join-Path $disks 'LAB-PC01.vhdx') -Value 'existing'
    Assert-Failure 'Disk for LAB-PC01 already exists'
    Remove-Item -LiteralPath (Join-Path $disks 'LAB-PC01.vhdx')
    [void](New-Item -ItemType File -Path $iso)
    Assert-Failure 'not a nonempty file'
    Set-Content -LiteralPath $iso -Value 'test'
    [void](New-PSDrive -Name X -PSProvider FileSystem -Root $root)
    [void](New-Item -ItemType Directory -Path (Join-Path $root 'sources'))
    Set-Content -LiteralPath (Join-Path $root 'sources/install.wim') -Value 'test'
    $script:imagePresent = $false
    $script:isoUnmounted = $false
    Assert-Failure 'exactly one Windows 11 Enterprise image'
    if (-not $script:isoUnmounted) { throw 'ISO was not unmounted after invalid edition.' }
    $script:imagePresent = $true
    $script:architecture = 'ARM64'
    $script:isoUnmounted = $false
    Assert-Failure 'not x64'
    if (-not $script:isoUnmounted) { throw 'ISO was not unmounted after invalid architecture.' }
    $script:architecture = 9
    $script:vhdUnmounted = $false
    $script:isoUnmounted = $false
    Assert-Failure 'Synthetic disk lookup failure'
    if (-not $script:vhdUnmounted -or -not $script:isoUnmounted) { throw 'Mounted VHD or ISO was left attached after a disk lookup failure.' }
    if ($script:bitsStarted) { throw 'An existing ISO was unexpectedly downloaded again.' }
    if (Test-Path -LiteralPath $base) { throw 'A failed build was published as a base disk.' }
    Write-Host 'PASS: client preflight rejects collisions and unsuitable images, and unmounts after failure'
    Set-Content -LiteralPath $base -Value 'base'
    Set-ItemProperty -LiteralPath $base -Name IsReadOnly -Value $true
    Remove-Item -LiteralPath $iso
    $script:isoMounted = $false
    $script:childParent = $null
    # Fails when opening the client disk, which is after the base disk decision.
    Assert-Failure 'Synthetic disk lookup failure'
    if ($script:isoMounted -or $script:bitsStarted -or $script:childParent -ne $base) {
        throw 'An existing base disk was not reused, or the ISO was still used.'
    }
    Set-ItemProperty -LiteralPath $base -Name IsReadOnly -Value $false
    Assert-Failure 'must be a non-empty, read-only file'
    Remove-Item -LiteralPath $base
    Write-Host 'PASS: an existing base disk is reused without the ISO'
    $downloadFunction = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-ClientIso'
    }, $true)
    if (-not $downloadFunction) { throw 'Client ISO download function not found.' }
    . ([scriptblock]::Create($downloadFunction.Extent.Text))
    $IsoPath = Join-Path $root 'download.iso'
    $script:bitsState = 'Transferred'
    $script:writeDownload = $true
    Get-ClientIso
    if (-not (Test-Path -LiteralPath $IsoPath) -or (Test-Path -LiteralPath "$IsoPath.partial") -or
        $script:bitsSource -ne 'https://go.microsoft.com/fwlink/?LinkId=2382600&clcid=0x409&culture=en-us&country=us') {
        throw 'Download did not use the Microsoft link or publish the ISO.'
    }
    Get-ClientIso
    if ($script:bitsStarted -ne 1) { throw 'A completed download was not reused.' }
    Remove-Item -LiteralPath $IsoPath
    Set-Content -LiteralPath "$IsoPath.partial" -Value 'previous partial'
    try { Get-ClientIso; throw 'Existing partial was overwritten.' }
    catch { if ($_.Exception.Message -notlike '*unfinished ISO download exists*') { throw } }
    Remove-Item -LiteralPath "$IsoPath.partial"
    $script:bitsState = 'Error'
    $script:bitsRemoved = 0
    try { Get-ClientIso; throw 'Failed BITS job was accepted.' }
    catch { if ($_.Exception.Message -notlike '*Windows 11 ISO download failed*') { throw } }
    if ($script:bitsRemoved -ne 1 -or (Test-Path -LiteralPath $IsoPath)) { throw 'Failed download was not cancelled safely.' }
    $script:bitsState = 'Transferred'
    $script:writeDownload = $false
    try { Get-ClientIso; throw 'Missing download was accepted.' }
    catch { if ($_.Exception.Message -notlike '*empty or missing*') { throw } }
    if (Test-Path -LiteralPath $IsoPath) { throw 'Missing download was published as a completed ISO.' }
    Write-Host 'PASS: Windows 11 ISO downloads, reuses existing files, and surfaces failed or unfinished downloads'
    $vmLoop = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.ForEachStatementAst] -and $node.Extent.Text -like '*New-VM -Name*'
    }, $true)
    if (-not $vmLoop) { throw 'Client VM creation loop not found.' }
    $clients = @('LAB-PC01', 'LAB-PC02')
    $DiskPath = $disks
    $SwitchName = 'Nat-Switch'
    $script:vmActions = @()
    & ([scriptblock]::Create($vmLoop.Extent.Text))
    $expected = foreach ($name in $clients) { foreach ($action in 'create', 'configure', 'secureboot', 'protector', 'tpm', 'start') { "$name`:$action" } }
    if (($script:vmActions -join ',') -ne ($expected -join ',')) { throw 'Client VM security/startup sequence was incorrect.' }
    Write-Host 'PASS: client VMs enable Secure Boot and TPM before starting'
    $assignment = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$unattend'
    }, $true)
    if (-not $assignment) { throw 'Client answer file not found.' }
    $plain = [System.Security.SecurityElement]::Escape('a<&b')
    $name = 'LAB-PC01'
    $component = 'processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"'
    . ([scriptblock]::Create($assignment.Extent.Text))
    $shell = ([xml]$unattend).unattend.settings.component | Where-Object { $_.OOBE }
    foreach ($setting in 'HideEULAPage', 'HideOEMRegistrationScreen', 'HideOnlineAccountScreens', 'HideWirelessSetupInOOBE') {
        if ($shell.OOBE.$setting -ne 'true') { throw "Client setup would stop for input: $setting is not set." }
    }
    $account = $shell.UserAccounts.LocalAccounts.LocalAccount
    if ($account.Group -ne 'Administrators' -or $account.Password.Value -ne 'a<&b' -or $shell.AutoLogon.Username -ne 'Administrator') {
        throw 'Client setup does not create a local account or sign in as Administrator.'
    }
    Write-Host 'PASS: client answer file skips OOBE prompts and defines the sign-in accounts'
    $build = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'New-ClientBaseVhd'
    }, $true)
    . ([scriptblock]::Create($build.Extent.Text))
    function Get-Disk { [pscustomobject]@{} }
    function Initialize-Disk {}
    function New-Partition { [pscustomobject]@{ DriveLetter = 'X' } }
    function Format-Volume {}
    function Expand-WindowsImage {}
    function bcdboot.exe { $global:LASTEXITCODE = 0 }
    function Set-Partition {}
    $IsoPath = Join-Path $root 'client.iso'
    Set-Content -LiteralPath $IsoPath -Value 'test'
    $BaseVhd = $base
    New-ClientBaseVhd
    if (-not (Get-Item -LiteralPath $base).IsReadOnly -or (Test-Path -LiteralPath (Join-Path $root 'W11-Base.building.vhdx'))) {
        throw 'The finished base disk was not published read-only.'
    }
    Set-ItemProperty -LiteralPath $base -Name IsReadOnly -Value $false
    Write-Host 'PASS: a completed build is published as a read-only base disk'
}
finally {
    if (Get-PSDrive -Name X -ErrorAction SilentlyContinue) { Remove-PSDrive -Name X }
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
