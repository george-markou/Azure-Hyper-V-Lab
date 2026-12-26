param([switch]$UseManagedIdentity)

$ErrorActionPreference = 'Stop'

Write-Host 'Installing package managers'
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072
$chocoPath = Join-Path $env:ProgramData 'chocolatey\bin\choco.exe'
if (-not (Test-Path -LiteralPath $chocoPath)) {
    $installer = (New-Object System.Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1')
    & ([scriptblock]::Create($installer))
}
if (-not (Test-Path -LiteralPath $chocoPath)) {
    throw "Chocolatey was not installed at $chocoPath."
}
Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force | Out-Null

Write-Host 'Configuring the Hyper-V network'
$switch = Get-VMSwitch | Where-Object Name -EQ 'Nat-Switch'
if ($switch) {
    if ($switch.SwitchType -ne 'Internal') {
        throw 'Nat-Switch exists but is not an internal switch.'
    }
}
else {
    New-VMSwitch -Name 'Nat-Switch' -SwitchType Internal | Out-Null
}

$interfaceAlias = 'vEthernet (Nat-Switch)'
$switchAddress = Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.InterfaceAlias -eq $interfaceAlias -and $_.IPAddress -eq '172.16.0.1' }
if ($switchAddress) {
    if ($switchAddress.PrefixLength -ne 24) {
        throw "$interfaceAlias has 172.16.0.1 with an unexpected prefix length."
    }
}
else {
    New-NetIPAddress -IPAddress '172.16.0.1' -PrefixLength 24 -InterfaceAlias $interfaceAlias | Out-Null
}

$nat = Get-NetNat | Where-Object Name -EQ 'Nat-Switch'
if ($nat) {
    if ($nat.InternalIPInterfaceAddressPrefix -ne '172.16.0.0/24') {
        throw 'Nat-Switch NAT exists with an unexpected address prefix.'
    }
}
else {
    New-NetNat -Name 'Nat-Switch' -InternalIPInterfaceAddressPrefix '172.16.0.0/24' | Out-Null
}

$dhcpGroups = @(Get-LocalGroup | Where-Object { $_.Name -in @('DHCP Administrators', 'DHCP Users') })
if ($dhcpGroups.Count -ne 2) {
    Add-DhcpServerSecurityGroup
}

$scope = Get-DhcpServerv4Scope | Where-Object { $_.ScopeId -eq '172.16.0.0' }
if ($scope) {
    if ($scope.StartRange -ne '172.16.0.10' -or $scope.EndRange -ne '172.16.0.100' -or $scope.SubnetMask -ne '255.255.255.0') {
        throw 'The 172.16.0.0 DHCP scope exists with unexpected settings.'
    }
}
else {
    Add-DhcpServerv4Scope -Name 'Nested VMs' -StartRange '172.16.0.10' -EndRange '172.16.0.100' -SubnetMask '255.255.255.0'
}
Set-DhcpServerv4OptionValue -DnsServer '168.63.129.16' -Router '172.16.0.1'
Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\ServerManager\Roles\12' -Name ConfigurationState -Value 2
Restart-Service -Name DHCPServer -Force

Write-Host 'Preparing the VM data volume'
$volume = Get-Volume | Where-Object DriveLetter -EQ 'F'
if ($volume) {
    if ($volume.FileSystem -ne 'ReFS' -or $volume.FileSystemLabel -ne 'VMS') {
        throw 'Drive F: already exists and is not the expected ReFS VMS volume.'
    }
}
else {
    $rawDisks = @(Get-Disk | Where-Object PartitionStyle -EQ 'RAW')
    if ($rawDisks.Count -ne 1) {
        throw "Expected exactly one RAW data disk, found $($rawDisks.Count); refusing to initialize disks."
    }
    $rawDisks[0] | Initialize-Disk -PartitionStyle GPT -PassThru |
        New-Volume -FileSystem ReFS -AllocationUnitSize 65536 -DriveLetter F -FriendlyName 'VMS' | Out-Null
}

foreach ($path in @('F:\VMS', 'F:\VMS\ISO', 'F:\VMS\Disks', 'F:\VMS\Templates', 'F:\VMS\Scenarios')) {
    New-Item -Path $path -ItemType Directory -Force | Out-Null
}
Set-VMHost -VirtualMachinePath 'F:\VMS' -VirtualHardDiskPath 'F:\VMS\Disks' -EnableEnhancedSessionMode $true

Write-Host 'Downloading the Windows Server 2025 evaluation ISO'
$isoUrl = 'https://go.microsoft.com/fwlink/?linkid=2293312&clcid=0x409&culture=en-us&country=us'
$isoDestination = 'F:\VMS\ISO\WindowsServer2025Eval.iso'
if (Test-Path -LiteralPath $isoDestination) {
    if ((Get-Item -LiteralPath $isoDestination).Length -eq 0) {
        throw "The existing ISO at $isoDestination is empty."
    }
}
else {
    $partialIso = "$isoDestination.partial"
    if (Test-Path -LiteralPath $partialIso) {
        Remove-Item -LiteralPath $partialIso -Force
    }
    Start-BitsTransfer -Source $isoUrl -Destination $partialIso
    if ((Get-Item -LiteralPath $partialIso).Length -eq 0) {
        throw "The downloaded ISO at $partialIso is empty."
    }
    Move-Item -LiteralPath $partialIso -Destination $isoDestination
}

Write-Host 'Installing software'
foreach ($package in @('microsoftazurestorageexplorer', 'az.powershell', 'azcopy10', 'windows-admin-center', 'azure-cli', 'powershell-core', '7zip')) {
    Write-Host "Installing $package"
    & $chocoPath install $package -y --no-progress
    if ($LASTEXITCODE -ne 0) {
        throw "Chocolatey installation of $package failed with exit code $LASTEXITCODE. If a reboot is required, reboot and rerun setup."
    }
}

Write-Host 'Creating desktop shortcuts'
$shell = New-Object -ComObject 'WScript.Shell'
$shortcut = $shell.CreateShortcut('C:\Users\Public\Desktop\Microsoft Evaluation Center.url')
$shortcut.TargetPath = 'https://www.microsoft.com/en-us/evalcenter/'
$shortcut.Save()

$shortcut = $shell.CreateShortcut('C:\Users\Public\Desktop\MSLAB GitHub Repository.url')
$shortcut.TargetPath = 'https://github.com/microsoft/MSLab'
$shortcut.Save()

Copy-Item -Path 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Administrative Tools\Hyper-V Manager.lnk' -Destination 'C:\Users\Public\Desktop\Hyper-V Manager.lnk' -Force

function Install-LabFile {
    param([string]$FileName)

    $scenarioUrl = "https://raw.githubusercontent.com/george-markou/Azure-Hyper-V-Lab/main/scenarios/$FileName"
    $scenarioPath = Join-Path 'F:\VMS\Scenarios' $FileName
    $scenarioPartial = "$scenarioPath.partial"
    try {
        Invoke-WebRequest -Uri $scenarioUrl -OutFile $scenarioPartial -UseBasicParsing
        if ((Get-Item -LiteralPath $scenarioPartial).Length -eq 0) {
            throw 'The downloaded scenario script is empty.'
        }
        Move-Item -LiteralPath $scenarioPartial -Destination $scenarioPath -Force

        return $true
    }
    catch {
        Write-Warning "Could not install the optional lab file ${FileName}: $($_.Exception.Message)"
        return $false
    }
    finally {
        if (Test-Path -LiteralPath $scenarioPartial) {
            Remove-Item -LiteralPath $scenarioPartial -Force -ErrorAction Continue
        }
    }
}

Write-Host 'Installing optional lab scenarios'
Write-Host 'Writing the lab launcher identity configuration'
@{ useManagedIdentity = [bool]$UseManagedIdentity } | ConvertTo-Json |
    Set-Content -LiteralPath 'F:\VMS\Scenarios\LabLauncher.config.json' -Encoding ASCII
foreach ($file in 'Deploy-ADScenario.ps1', 'Deploy-WebSqlScenario.ps1', 'Deploy-ArcScenario.ps1') {
    Install-LabFile -FileName $file | Out-Null
}
if (Install-LabFile -FileName 'LabLauncher.hta') {
    try {
        if (-not (Install-LabFile -FileName 'Invoke-LabScenario.ps1')) { throw 'The lab runner could not be installed.' }
        if (-not (Install-LabFile -FileName 'LabLauncher.ico')) { throw 'The launcher icon could not be installed.' }
        if (-not (Install-LabFile -FileName 'LabBanner.png')) { throw 'The launcher banner could not be installed.' }
        $htmlHost = Join-Path $env:SystemRoot 'System32\mshta.exe'
        if (-not (Test-Path -LiteralPath $htmlHost)) { throw "Windows HTML Application Host not found: $htmlHost" }
        $shortcut = $shell.CreateShortcut('C:\Users\Public\Desktop\Azure Hyper-V Lab.lnk')
        $shortcut.TargetPath = $htmlHost
        $shortcut.Arguments = '"F:\VMS\Scenarios\LabLauncher.hta"'
        $shortcut.WorkingDirectory = 'F:\VMS\Scenarios'
        $shortcut.IconLocation = 'F:\VMS\Scenarios\LabLauncher.ico,0'
        $shortcut.Save()
        foreach ($name in 'Deploy AD Lab', 'Deploy IIS and SQL Lab', 'Connect Lab to Azure Arc') {
            $oldShortcut = "C:\Users\Public\Desktop\$name.lnk"
            if (Test-Path -LiteralPath $oldShortcut) { Remove-Item -LiteralPath $oldShortcut -Force }
        }
    }
    catch { Write-Warning "Could not configure the optional lab launcher: $($_.Exception.Message)" }
}

Write-Host 'Host configuration completed successfully.'
