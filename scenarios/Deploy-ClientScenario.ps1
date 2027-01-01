<#
.SYNOPSIS
    Creates one or two Windows 11 clients in an existing AD lab.
.DESCRIPTION
    Builds a reusable read-only base disk once, downloading the Windows 11
    Enterprise evaluation ISO only if it is needed and missing. Each VM receives
    its own differencing disk, Secure Boot and a virtual TPM. Use disposable lab
    credentials; setup temporarily stores the password on each guest disk.
#>
#Requires -RunAsAdministrator
#Requires -Modules Hyper-V, Dism, BitsTransfer
[CmdletBinding()]
param(
    [Parameter(Mandatory)][securestring]$Password,
    [string]$DomainName = 'corp.lab.internal',
    [ValidateLength(1, 15)][string]$NetBiosName = 'CORP',
    [ValidateRange(1, 2)][int]$ClientCount = 1,
    [ValidatePattern('\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,7}[a-zA-Z0-9])?\z')][string]$VmPrefix = 'LAB',
    [string]$DcIp = '172.16.0.5',
    [string]$SwitchName = 'Nat-Switch',
    [string]$IsoPath = 'F:\VMS\ISO\Windows11EnterpriseEval.iso',
    [ValidatePattern('\.vhdx$')][string]$BaseVhd = 'F:\VMS\Templates\W11-Base.vhdx',
    [string]$DiskPath = 'F:\VMS\Disks'
)

$ErrorActionPreference = 'Stop'
$VmPrefix = $VmPrefix.ToUpperInvariant()
$dcName = "$VmPrefix-DC01"
$clients = @(1..$ClientCount | ForEach-Object { '{0}-PC{1:d2}' -f $VmPrefix, $_ })
$localCred = New-Object System.Management.Automation.PSCredential ('Administrator', $Password)
$domainCred = New-Object System.Management.Automation.PSCredential ("$NetBiosName\Administrator", $Password)
$labActivity = 'Windows 11 client lab'

function Show-LabProgress ([int]$Completed, [string]$Message) {
    $percent = [int][math]::Floor(100.0 * $Completed / 4)
    Write-Progress -Activity $labActivity -Status "$Message ($Completed of 4 stages complete)" -PercentComplete $percent
    Write-Host "[$percent%] $Message ($Completed of 4 stages complete)"
}

function Get-ClientIso {
    if (Test-Path -LiteralPath $IsoPath) {
        if (-not (Test-Path -LiteralPath $IsoPath -PathType Leaf) -or (Get-Item -LiteralPath $IsoPath).Length -eq 0) {
            throw "The existing ISO at $IsoPath is not a nonempty file. Inspect it before retrying."
        }
        Write-Host "Reusing the Windows 11 evaluation ISO at $IsoPath."
        return
    }

    $partialIso = "$IsoPath.partial"
    if (Test-Path -LiteralPath $partialIso) {
        throw "An unfinished ISO download exists at $partialIso. Inspect and remove it before retrying."
    }
    New-Item -Path (Split-Path -Parent $IsoPath) -ItemType Directory -Force | Out-Null
    $job = $null
    try {
        Write-Host 'Downloading the Windows 11 Enterprise evaluation ISO from Microsoft. This can take some time.'
        $job = Start-BitsTransfer -Source 'https://go.microsoft.com/fwlink/?LinkId=2382600&clcid=0x409&culture=en-us&country=us' `
            -Destination $partialIso -Asynchronous -DisplayName 'Hyper-V lab Windows 11 evaluation ISO'
        $deadline = (Get-Date).AddHours(2)
        $lastPercent = -1
        while ($job.JobState -ne 'Transferred') {
            if ($job.JobState -in 'Error', 'Cancelled', 'Acknowledged') { throw "Windows 11 ISO download failed: $($job.JobState). $($job.ErrorDescription)" }
            if ((Get-Date) -ge $deadline) { throw 'Windows 11 ISO download did not finish within two hours. Check internet access and retry.' }
            if ($job.BytesTotal -gt 0) {
                $percent = [int][math]::Floor(100.0 * $job.BytesTransferred / $job.BytesTotal)
                Write-Progress -Id 2 -ParentId 0 -Activity 'Downloading Windows 11 evaluation ISO' -Status "$percent% downloaded" -PercentComplete $percent
                if ($percent -ge $lastPercent + 5) { Write-Host "Windows 11 ISO: $percent% downloaded."; $lastPercent = $percent }
            }
            Start-Sleep -Seconds 1
            $job = Get-BitsTransfer -Id $job.JobId
        }
        Complete-BitsTransfer -BitsJob $job
        $job = $null
        if (-not (Test-Path -LiteralPath $partialIso -PathType Leaf) -or (Get-Item -LiteralPath $partialIso).Length -eq 0) {
            throw "The downloaded Windows 11 ISO is empty or missing: $partialIso."
        }
        Move-Item -LiteralPath $partialIso -Destination $IsoPath
        Write-Progress -Id 2 -Activity 'Downloading Windows 11 evaluation ISO' -Completed
    }
    finally {
        if ($job) { Remove-BitsTransfer -BitsJob $job }
    }
}

function New-ClientBaseVhd {
    $building = $BaseVhd -replace '\.vhdx$', '.building.vhdx'
    if (Test-Path -LiteralPath $building) {
        if ((Get-VHD -Path $building).Attached) { throw "The incomplete base disk at $building is mounted. Inspect it before retrying." }
        Remove-Item -LiteralPath $building -Force
    }
    Get-ClientIso
    if ((Get-DiskImage -ImagePath $IsoPath).Attached) { throw "The ISO is already mounted. Unmount it before continuing: $IsoPath" }
    $iso = Mount-DiskImage -ImagePath $IsoPath -PassThru
    try {
        $volume = $iso | Get-Volume
        if (-not $volume.DriveLetter) { throw 'The Windows 11 ISO has no accessible drive letter.' }
        $sources = "$($volume.DriveLetter):\sources"
        $imageFile = Join-Path $sources 'install.wim'
        if (-not (Test-Path -LiteralPath $imageFile)) { $imageFile = Join-Path $sources 'install.esd' }
        if (-not (Test-Path -LiteralPath $imageFile)) { throw 'The ISO has no sources\install.wim or install.esd.' }
        $images = @(Get-WindowsImage -ImagePath $imageFile | Where-Object { $_.ImageName -match '^Windows 11 Enterprise( Evaluation)?$' })
        if ($images.Count -ne 1) { throw 'The ISO must contain exactly one Windows 11 Enterprise image. Check the ISO edition.' }
        $imageIndex = $images[0].ImageIndex
        $imageDetails = Get-WindowsImage -ImagePath $imageFile -Index $imageIndex
        if ([string]$imageDetails.Architecture -notin @('9', 'amd64', 'x64')) {
            throw "The selected Windows image is not x64 (architecture: $($imageDetails.Architecture)). Download the x64 ISO."
        }

        Write-Host 'Building the reusable Windows 11 base disk. Applying Windows can take several minutes.'
        New-Item -ItemType Directory -Path (Split-Path -Parent $BaseVhd) -Force | Out-Null
        New-VHD -Path $building -SizeBytes 80GB -Dynamic | Out-Null
        $mounted = $false
        try {
            $mountedVhd = Mount-VHD -Path $building -Passthru
            $mounted = $true
            $disk = $mountedVhd | Get-Disk
            $disk | Initialize-Disk -PartitionStyle GPT
            $efi = $disk | New-Partition -Size 260MB -AssignDriveLetter
            $efi | Format-Volume -FileSystem FAT32 -Confirm:$false | Out-Null
            $os = $disk | New-Partition -UseMaximumSize -AssignDriveLetter
            $os | Format-Volume -FileSystem NTFS -Confirm:$false | Out-Null
            Expand-WindowsImage -ImagePath $imageFile -Index $imageIndex -ApplyPath "$($os.DriveLetter):\" | Out-Null
            & bcdboot.exe "$($os.DriveLetter):\Windows" /s "$($efi.DriveLetter):" /f UEFI | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "bcdboot failed with exit code $LASTEXITCODE." }
            $efi | Set-Partition -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
        }
        finally { if ($mounted) { Dismount-VHD -Path $building } }
    }
    finally { Dismount-DiskImage -ImagePath $IsoPath | Out-Null }
    # Published only once complete, so an interrupted build is never reused.
    Set-ItemProperty -LiteralPath $building -Name IsReadOnly -Value $true
    Move-Item -LiteralPath $building -Destination $BaseVhd
}

function Wait-Client ([string]$Name, [pscredential]$Credential, [scriptblock]$Test, [object[]]$Arguments = @(), [switch]$InitialSetup) {
    $started = Get-Date
    $nextUpdate = $started
    $lastError = 'no response yet'
    while ((Get-Date) -lt $started.AddMinutes(30)) {
        if ((Get-Date) -ge $nextUpdate) {
            Write-Host "  ${Name}: Waiting for Windows. Last result: $lastError"
            if ($InitialSetup) {
                Write-Host "  Guest setup may need input; the launcher cannot resolve guest setup prompts yet. Setup is retrying."
            }
            $nextUpdate = (Get-Date).AddMinutes(1)
        }
        try {
            if (Invoke-Command -VMName $Name -Credential $Credential -ScriptBlock $Test -ArgumentList $Arguments -ErrorAction Stop) { return }
            $lastError = 'connected, but the check has not passed yet'
        }
        catch { $lastError = $_.Exception.Message }
        Start-Sleep -Seconds 10
    }
    throw "$Name was not ready within 30 minutes. Guest setup may need input; the launcher cannot resolve guest setup prompts yet. Last result: $lastError"
}

Show-LabProgress 0 'Checking the AD lab and Windows 11 ISO'
if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) { throw "Switch $SwitchName not found." }
if (-not (Get-VM -Name $dcName -ErrorAction SilentlyContinue | Where-Object State -EQ 'Running')) {
    throw "$dcName must be running. Complete the matching AD lab first."
}
$domain = Invoke-Command -VMName $dcName -Credential $domainCred -ScriptBlock {
    Get-ADDomain -ErrorAction Stop | Select-Object DNSRoot, NetBIOSName
}
if ($domain.DNSRoot -ne $DomainName -or $domain.NetBIOSName -ne $NetBiosName) {
    throw "$dcName is not the expected $DomainName ($NetBiosName) domain."
}
if (-not (Get-VMNetworkAdapter -VMName $dcName | Where-Object { $_.IPAddresses -contains $DcIp -and $_.SwitchName -eq $SwitchName })) {
    throw "$dcName does not report DC IP $DcIp on $SwitchName."
}
foreach ($name in $clients) {
    if (Get-VM -Name $name -ErrorAction SilentlyContinue) { throw "VM $name already exists; it will not be changed." }
    if (Test-Path -LiteralPath (Join-Path $DiskPath "$name.vhdx")) { throw "Disk for $name already exists; it will not be changed." }
}

if (Test-Path -LiteralPath $BaseVhd) {
    $baseFile = Get-Item -LiteralPath $BaseVhd
    if ($baseFile.PSIsContainer -or $baseFile.Length -eq 0 -or -not $baseFile.IsReadOnly) {
        throw "The base disk at $BaseVhd must be a non-empty, read-only file. Inspect it before retrying."
    }
    Write-Host "Reusing the Windows 11 base disk at $BaseVhd."
}
else { New-ClientBaseVhd }

Show-LabProgress 1 'Creating Windows 11 client disks'
New-Item -ItemType Directory -Path $DiskPath -Force | Out-Null
foreach ($name in $clients) {
    $vhd = Join-Path $DiskPath "$name.vhdx"
    Write-Host "Preparing $name."
    New-VHD -Path $vhd -ParentPath $BaseVhd -Differencing | Out-Null
    $mounted = $false
    try {
        $mountedVhd = Mount-VHD -Path $vhd -Passthru
        $mounted = $true
        $os = $mountedVhd | Get-Disk | Get-Partition | Sort-Object Size -Descending | Select-Object -First 1
        if (-not $os.DriveLetter -or $os.DriveLetter -eq [char]0) {
            $os | Add-PartitionAccessPath -AssignDriveLetter
            $os = Get-Partition -DiskNumber $os.DiskNumber -PartitionNumber $os.PartitionNumber
        }
        $plain = [System.Security.SecurityElement]::Escape($localCred.GetNetworkCredential().Password)
        $component = 'processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"'
        $unattend = @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="specialize"><component name="Microsoft-Windows-Shell-Setup" $component><ComputerName>$name</ComputerName></component></settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" $component>
      <InputLocale>en-US</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" $component>
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts>
        <AdministratorPassword><Value>$plain</Value><PlainText>true</PlainText></AdministratorPassword>
        <LocalAccounts>
          <LocalAccount wcm:action="add">
            <Name>LabAdmin</Name><Group>Administrators</Group>
            <Password><Value>$plain</Value><PlainText>true</PlainText></Password>
          </LocalAccount>
        </LocalAccounts>
      </UserAccounts>
      <AutoLogon><Password><Value>$plain</Value><PlainText>true</PlainText></Password><Enabled>true</Enabled><LogonCount>1</LogonCount><Username>Administrator</Username></AutoLogon>
      <FirstLogonCommands><SynchronousCommand wcm:action="add"><Order>1</Order><CommandLine>cmd.exe /c C:\Windows\Setup\Scripts\HyperVLabFirstLogon.cmd</CommandLine></SynchronousCommand></FirstLogonCommands>
    </component>
  </settings>
</unattend>
"@
        $windows = "$($os.DriveLetter):\Windows"
        New-Item -ItemType Directory -Path "$windows\Panther", "$windows\Setup\Scripts" -Force | Out-Null
        Set-Content -LiteralPath "$windows\Panther\unattend.xml" -Value $unattend -Encoding UTF8
        $cleanup = @'
@echo off
net user Administrator /active:yes >nul || goto failed
set "key=HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"
reg add "%key%" /v AutoLogonCount /t REG_DWORD /d 0 /f >nul || goto failed
reg add "%key%" /v AutoAdminLogon /t REG_SZ /d 0 /f >nul || goto failed
reg query "%key%" /v DefaultPassword >nul 2>&1
if not errorlevel 1 (
    reg delete "%key%" /v DefaultPassword /f >nul || goto failed
)
echo complete > C:\Windows\Temp\HyperVLabFirstLogon.done
if errorlevel 1 goto failed
exit /b 0
:failed
echo failed > C:\Windows\Temp\HyperVLabFirstLogon.failed
exit /b 1
'@
        Set-Content -LiteralPath "$windows\Setup\Scripts\HyperVLabFirstLogon.cmd" -Value $cleanup -Encoding ASCII
    }
    finally { if ($mounted) { Dismount-VHD -Path $vhd } }
}

Show-LabProgress 2 'Starting clients with Secure Boot and virtual TPM'
foreach ($name in $clients) {
    $vhd = Join-Path $DiskPath "$name.vhdx"
    New-VM -Name $name -Generation 2 -MemoryStartupBytes 4GB -VHDPath $vhd -SwitchName $SwitchName | Out-Null
    Set-VM -Name $name -ProcessorCount 2 `
        -AutomaticCheckpointsEnabled $false -AutomaticStopAction ShutDown -AutomaticStartAction Start -AutomaticStartDelay 180
    Set-VMFirmware -VMName $name -EnableSecureBoot On
    Set-VMKeyProtector -VMName $name -NewLocalKeyProtector
    Enable-VMTPM -VMName $name
    Start-VM -Name $name
}

Show-LabProgress 3 'Joining clients to the domain'
foreach ($name in $clients) {
    Wait-Client -Name $name -Credential $localCred -Test { $true } -InitialSetup
    Invoke-Command -VMName $name -Credential $localCred -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        $deadline = (Get-Date).AddMinutes(5)
        $done = 'C:\Windows\Temp\HyperVLabFirstLogon.done'
        $failed = 'C:\Windows\Temp\HyperVLabFirstLogon.failed'
        while (-not (Test-Path -LiteralPath $done)) {
            if (Test-Path -LiteralPath $failed) { throw 'First-logon credential cleanup failed. Inspect the guest.' }
            if ((Get-Date) -ge $deadline) { throw 'First-logon credential cleanup did not complete. Inspect the guest.' }
            Start-Sleep -Seconds 5
        }
        $winlogon = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
        if ($winlogon.AutoAdminLogon -ne '0' -or $winlogon.AutoLogonCount -ne 0 -or
            $winlogon.PSObject.Properties.Name -contains 'DefaultPassword') {
            throw 'Automatic sign-in settings were not cleared. Inspect the guest.'
        }
        $answerFile = 'C:\Windows\Panther\unattend.xml'
        if (Test-Path -LiteralPath $answerFile) { Remove-Item -LiteralPath $answerFile -Force -ErrorAction Stop }
        Remove-Item -LiteralPath $done, 'C:\Windows\Setup\Scripts\HyperVLabFirstLogon.cmd' -Force -ErrorAction Stop
        $nic = Get-NetAdapter | Where-Object Status -EQ 'Up' | Select-Object -First 1
        if (-not $nic) { throw 'No active network adapter was found.' }
        Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $using:DcIp
        Clear-DnsClientCache
        Add-Computer -DomainName $using:DomainName -Credential $using:domainCred -Force -ErrorAction Stop
    }
    Stop-VM -Name $name -Force
    Start-VM -Name $name
    Wait-Client -Name $name -Credential $domainCred -Arguments @($DomainName) -Test {
        param($ExpectedDomain)
        $system = Get-CimInstance Win32_ComputerSystem
        $system.PartOfDomain -and $system.Domain -eq $ExpectedDomain
    }
}
Show-LabProgress 4 'Windows 11 clients are ready'
Write-Progress -Activity $labActivity -Completed
Write-Host "Done. Open $($clients -join ', ') in Hyper-V Manager and sign in with a lab domain user."
