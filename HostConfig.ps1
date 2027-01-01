param([switch]$UseManagedIdentity)

$ErrorActionPreference = 'Stop'

Write-Host 'Disabling automatic Server Manager startup at logon'
& reg.exe add 'HKLM\SOFTWARE\Policies\Microsoft\Windows\Server\ServerManager' /v DoNotOpenAtLogon /t REG_DWORD /d 1 /f
if ($LASTEXITCODE -ne 0) { throw "Could not configure Server Manager startup policy (reg.exe exit code $LASTEXITCODE)." }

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

Write-Host 'Installing software'
foreach ($package in @('az.powershell', 'azure-cli', 'powershell-core')) {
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

$mslabShortcut = 'C:\Users\Public\Desktop\MSLAB GitHub Repository.url'
if (Test-Path -LiteralPath $mslabShortcut) { Remove-Item -LiteralPath $mslabShortcut -Force }

Copy-Item -Path 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Administrative Tools\Hyper-V Manager.lnk' -Destination 'C:\Users\Public\Desktop\Hyper-V Manager.lnk' -Force

function Install-LabFile {
    param([string]$FileName, [string]$DestinationDirectory = 'F:\VMS\Scenarios')

    $scenarioUrl = "https://raw.githubusercontent.com/george-markou/Azure-Hyper-V-Lab/main/scenarios/$FileName"
    $scenarioPath = Join-Path $DestinationDirectory $FileName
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

try {
    $wallpaperDirectory = Join-Path $env:ProgramFiles 'Azure Hyper-V Lab'
    New-Item -Path $wallpaperDirectory -ItemType Directory -Force | Out-Null
    if ((Install-LabFile -FileName 'LabWallpaper.bmp' -DestinationDirectory $wallpaperDirectory) -and
        (Install-LabFile -FileName 'Set-LabWallpaper.ps1' -DestinationDirectory $wallpaperDirectory)) {
        $wallpaperScript = Join-Path $wallpaperDirectory 'Set-LabWallpaper.ps1'
        $windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $wallpaperSetup = 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{D0B99F8E-04E7-4B17-9F1D-CC6D5602E88A}'
        New-Item -Path $wallpaperSetup -Force | Out-Null
        Set-ItemProperty -Path $wallpaperSetup -Name 'Version' -Value '1,0,0,0'
        Set-ItemProperty -Path $wallpaperSetup -Name 'StubPath' -Value "`"$windowsPowerShell`" -NoProfile -NonInteractive -File `"$wallpaperScript`""
        New-ItemProperty -Path $wallpaperSetup -Name 'IsInstalled' -PropertyType DWord -Value 1 -Force | Out-Null
    }
}
catch {
    Write-Warning "Could not configure the optional desktop wallpaper: $($_.Exception.Message)"
}

if (Install-LabFile -FileName 'EvaluationCenter.ico') {
    Set-Content -LiteralPath 'C:\Users\Public\Desktop\Microsoft Evaluation Center.url' -Encoding ASCII -Value @(
        '[InternetShortcut]'
        'URL=https://www.microsoft.com/en-us/evalcenter/'
        'IconFile=F:\VMS\Scenarios\EvaluationCenter.ico'
        'IconIndex=0'
    )
}

function Install-LabLauncher {
    param(
        [string]$ScenarioDirectory,
        [string]$InstallDirectory,
        [string]$ReleaseUrl,
        [string]$Version,
        $Shell,
        [string]$DesktopShortcut,
        [string]$StartMenuShortcut
    )

    $files = @('Initialize-Lab.ps1', 'Deploy-ADScenario.ps1', 'Deploy-WebSqlScenario.ps1',
        'Deploy-ArcScenario.ps1', 'Deploy-ClientScenario.ps1', 'Get-LabResetInventory.ps1',
        'Remove-LabSelectedVMs.ps1', 'Invoke-LabScenario.ps1')
    $staging = Join-Path $InstallDirectory ('.staging-' + [guid]::NewGuid().ToString('N'))
    $versionDirectory = Join-Path $InstallDirectory $Version
    $mutex = $null
    $owned = $false
    $keepStaging = $false
    try {
        New-Item -Path $staging -ItemType Directory -Force | Out-Null
        $archive = Join-Path $staging 'launcher.zip'
        $checksum = Join-Path $staging 'launcher.sha256'
        Invoke-WebRequest -Uri "$ReleaseUrl/LabStudio-win-x64.zip" -OutFile $archive -UseBasicParsing
        Invoke-WebRequest -Uri "$ReleaseUrl/LabStudio-win-x64.sha256" -OutFile $checksum -UseBasicParsing
        $expectedHash = (Get-Content -LiteralPath $checksum -Raw).Trim()
        if ($expectedHash -notmatch '^[0-9a-fA-F]{64}$' -or
            (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expectedHash) {
            throw 'Launcher release checksum is invalid or does not match the download.'
        }

        $contents = Join-Path $staging 'contents'
        Expand-Archive -LiteralPath $archive -DestinationPath $contents
        $appFiles = @('LabStudio.exe', 'LabStudio.dll', 'LabStudio.runtimeconfig.json')
        $appDirectory = Join-Path $contents 'app'
        $scripts = Join-Path $contents 'scenarios'
        foreach ($path in @($appFiles | ForEach-Object { Join-Path $appDirectory $_ }) + @($files | ForEach-Object { Join-Path $scripts $_ })) {
            if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -eq 0) {
                throw "Launcher release is missing a required file: $path"
            }
        }

        $mutexName = if ($env:OS -eq 'Windows_NT') { 'Global\AzureHyperVLab-ScenarioRunner' } else { 'AzureHyperVLab-ScenarioRunner' }
        $mutex = [System.Threading.Mutex]::new($false, $mutexName)
        try { $owned = $mutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned -or (Test-Path -LiteralPath (Join-Path $ScenarioDirectory 'Runs\active-run.json'))) {
            throw 'A lab run may be active. Wait for it to finish before installing the launcher.'
        }

        if (Test-Path -LiteralPath $versionDirectory) {
            $installedHash = Join-Path $versionDirectory 'release.sha256'
            if (-not (Test-Path -LiteralPath $installedHash -PathType Leaf) -or
                (Get-Content -LiteralPath $installedHash -Raw).Trim() -ne $expectedHash) {
                throw "The installed launcher version differs from the release: $versionDirectory"
            }
        }
        else {
            Set-Content -LiteralPath (Join-Path $contents 'release.sha256') -Value $expectedHash -Encoding ASCII
            Move-Item -LiteralPath $contents -Destination $versionDirectory
        }

        $installedApp = Join-Path $versionDirectory 'app\LabStudio.exe'
        $installedScripts = Join-Path $versionDirectory 'scenarios'
        $installedAppDirectory = Join-Path $versionDirectory 'app'
        foreach ($path in @($appFiles | ForEach-Object { Join-Path $installedAppDirectory $_ }) + @($files | ForEach-Object { Join-Path $installedScripts $_ })) {
            if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -eq 0) {
                throw "Installed launcher is missing a required file: $path"
            }
        }
        $backup = Join-Path $staging 'backup'
        New-Item -Path $backup -ItemType Directory | Out-Null
        foreach ($file in $files) {
            $destination = Join-Path $ScenarioDirectory $file
            if (Test-Path -LiteralPath $destination) {
                if (-not (Test-Path -LiteralPath $destination -PathType Leaf)) { throw "Scenario path is not a file: $destination" }
                Copy-Item -LiteralPath $destination -Destination (Join-Path $backup $file)
            }
        }
        $changed = [System.Collections.Generic.List[string]]::new()
        try {
            foreach ($file in $files) {
                $changed.Add($file)
                Copy-Item -LiteralPath (Join-Path $installedScripts $file) -Destination (Join-Path $ScenarioDirectory $file) -Force
            }
        }
        catch {
            $failure = $_.Exception.Message
            $rollbackErrors = @()
            foreach ($file in $changed) {
                $destination = Join-Path $ScenarioDirectory $file
                $previous = Join-Path $backup $file
                try {
                    if (Test-Path -LiteralPath $previous) { Copy-Item -LiteralPath $previous -Destination $destination -Force }
                    elseif (Test-Path -LiteralPath $destination) { Remove-Item -LiteralPath $destination -Force }
                }
                catch { $rollbackErrors += "${file}: $($_.Exception.Message)" }
            }
            if ($rollbackErrors.Count) {
                $keepStaging = $true
                throw "Scenario installation failed: $failure. Rollback failed: $($rollbackErrors -join '; '). Backups retained in $backup"
            }
            throw "Scenario installation failed and previous files were restored: $failure"
        }

        foreach ($shortcutPath in @($StartMenuShortcut, $DesktopShortcut)) {
            $shortcut = $Shell.CreateShortcut($shortcutPath)
            $shortcut.TargetPath = $installedApp
            $shortcut.WorkingDirectory = $ScenarioDirectory
            $shortcut.IconLocation = "$installedApp,0"
            $shortcut.Save()
        }
    }
    finally {
        if ($owned) { $mutex.ReleaseMutex() }
        if ($mutex) { $mutex.Dispose() }
        if (-not $keepStaging -and (Test-Path -LiteralPath $staging)) { Remove-Item -LiteralPath $staging -Recurse -Force }
    }
}

Write-Host 'Writing the lab launcher identity configuration'
@{ useManagedIdentity = [bool]$UseManagedIdentity } | ConvertTo-Json |
    Set-Content -LiteralPath 'F:\VMS\Scenarios\LabLauncher.config.json' -Encoding ASCII

Write-Host 'Installing the C# launcher and lab scenarios'
Install-LabLauncher -ScenarioDirectory 'F:\VMS\Scenarios' `
    -InstallDirectory (Join-Path $env:ProgramFiles 'Azure Hyper-V Lab\Launcher') `
    -ReleaseUrl 'https://github.com/george-markou/Azure-Hyper-V-Lab/releases/download/launcher-v0.1.6' `
    -Version 'launcher-v0.1.6' -Shell $shell `
    -DesktopShortcut 'C:\Users\Public\Desktop\Hyper-V Lab Studio.lnk' `
    -StartMenuShortcut (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Hyper-V Lab Studio.lnk')

foreach ($name in 'Azure Hyper-V Lab', 'Deploy AD Lab', 'Deploy IIS and SQL Lab', 'Connect Lab to Azure Arc') {
    $oldShortcut = "C:\Users\Public\Desktop\$name.lnk"
    if (Test-Path -LiteralPath $oldShortcut) { Remove-Item -LiteralPath $oldShortcut -Force }
}
$oldStartMenuShortcut = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Azure Hyper-V Lab.lnk'
if (Test-Path -LiteralPath $oldStartMenuShortcut) { Remove-Item -LiteralPath $oldStartMenuShortcut -Force }

Write-Host 'Host configuration completed successfully.'
