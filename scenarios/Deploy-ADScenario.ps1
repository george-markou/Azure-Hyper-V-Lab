<#
.SYNOPSIS
    Builds an Active Directory lab inside the Azure Hyper-V Lab host.
.DESCRIPTION
    Creates one domain controller and one or more domain-joined member servers
    as nested VMs. Run it on the lab host in an elevated Windows PowerShell session.
    Uses what HostConfig.ps1 already created: Nat-Switch, the 172.16.0.0/24 DHCP
    scope and the Windows Server 2025 evaluation ISO.
.EXAMPLE
    .\Deploy-ADScenario.ps1 -MemberCount 2
#>
#Requires -RunAsAdministrator
#Requires -Modules Hyper-V, DhcpServer
[CmdletBinding()]
param(
    [string]$DomainName = 'corp.lab.internal',
    [ValidateLength(1, 15)][string]$NetBiosName = 'CORP',
    [ValidateRange(1, 4)][int]$MemberCount = 2,
    [Parameter(Mandatory)][securestring]$Password,
    [string]$IsoPath = 'F:\VMS\ISO\WindowsServer2025Eval.iso',
    [string]$BaseVhd = 'F:\VMS\Templates\WS2025-Base.vhdx',
    [string]$DiskPath = 'F:\VMS\Disks',
    [string]$SwitchName = 'Nat-Switch',
    [string]$DcIp = '172.16.0.5',
    [string]$Gateway = '172.16.0.1',
    [string]$DnsForwarder = '168.63.129.16',
    [string]$DhcpScope = '172.16.0.0'
)

$ErrorActionPreference = 'Stop'
$dcName = 'LAB-DC01'
$members = 1..$MemberCount | ForEach-Object { 'LAB-SRV{0:d2}' -f $_ }
$localCred = New-Object System.Management.Automation.PSCredential ('Administrator', $Password)
$domainCred = New-Object System.Management.Automation.PSCredential ("$NetBiosName\Administrator", $Password)

function New-BaseVhd {
    # install.wim is already generalized, so no Sysprep is needed
    Write-Host 'Building the base disk from the ISO...'
    New-Item -Path (Split-Path $BaseVhd) -ItemType Directory -Force | Out-Null
    $building = $BaseVhd -replace '\.vhdx$', '.building.vhdx'
    Remove-Item -Path $building -Force -ErrorAction SilentlyContinue
    $iso = Mount-DiskImage -ImagePath $IsoPath -PassThru
    try {
        $wim = '{0}:\sources\install.wim' -f ($iso | Get-Volume).DriveLetter
        $image = Get-WindowsImage -ImagePath $wim |
            Where-Object ImageName -Like '*Datacenter*Desktop Experience*' | Select-Object -First 1
        if (-not $image) { throw "No Datacenter (Desktop Experience) image found in $wim" }

        New-VHD -Path $building -SizeBytes 80GB -Dynamic | Out-Null
        try {
            $disk = Mount-VHD -Path $building -Passthru | Get-Disk
            $disk | Initialize-Disk -PartitionStyle GPT
            $efi = $disk | New-Partition -Size 260MB -AssignDriveLetter
            $efi | Format-Volume -FileSystem FAT32 -Confirm:$false | Out-Null
            $os = $disk | New-Partition -UseMaximumSize -AssignDriveLetter
            $os | Format-Volume -FileSystem NTFS -Confirm:$false | Out-Null

            Expand-WindowsImage -ImagePath $wim -Index $image.ImageIndex -ApplyPath "$($os.DriveLetter):\" | Out-Null
            & bcdboot.exe "$($os.DriveLetter):\Windows" /s "$($efi.DriveLetter):" /f UEFI | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "bcdboot failed with exit code $LASTEXITCODE" }
            $efi | Set-Partition -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
        }
        finally { Dismount-VHD -Path $building }
    }
    finally { Dismount-DiskImage -ImagePath $IsoPath | Out-Null }
    # Renamed only when complete, so a failed build is never reused
    Move-Item -Path $building -Destination $BaseVhd
    Set-ItemProperty -Path $BaseVhd -Name IsReadOnly -Value $true
}

function New-LabGuest ([string]$Name) {
    Write-Host "Creating $Name..."
    $vhd = Join-Path $DiskPath "$Name.vhdx"
    New-VHD -Path $vhd -ParentPath $BaseVhd -Differencing | Out-Null

    $plain = [System.Security.SecurityElement]::Escape($localCred.GetNetworkCredential().Password)
    $component = 'processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"'
    $unattend = @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" $component>
      <ComputerName>$Name</ComputerName>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" $component>
      <InputLocale>en-US</InputLocale>
      <SystemLocale>en-US</SystemLocale>
      <UILanguage>en-US</UILanguage>
      <UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" $component>
      <OOBE><HideEULAPage>true</HideEULAPage><ProtectYourPC>3</ProtectYourPC></OOBE>
      <UserAccounts>
        <AdministratorPassword><Value>$plain</Value><PlainText>true</PlainText></AdministratorPassword>
      </UserAccounts>
    </component>
  </settings>
</unattend>
"@
    try {
        $part = Mount-VHD -Path $vhd -Passthru | Get-Disk | Get-Partition |
            Sort-Object Size -Descending | Select-Object -First 1
        if (-not $part.DriveLetter -or $part.DriveLetter -eq [char]0) {
            $part | Add-PartitionAccessPath -AssignDriveLetter
            $part = Get-Partition -DiskNumber $part.DiskNumber -PartitionNumber $part.PartitionNumber
        }
        $panther = "$($part.DriveLetter):\Windows\Panther"
        New-Item -Path $panther -ItemType Directory -Force | Out-Null
        Set-Content -Path "$panther\unattend.xml" -Value $unattend -Encoding UTF8
    }
    finally { Dismount-VHD -Path $vhd }

    New-VM -Name $Name -Generation 2 -MemoryStartupBytes 4GB -VHDPath $vhd -SwitchName $SwitchName | Out-Null
    Set-VM -Name $Name -ProcessorCount 2 -DynamicMemory -MemoryMinimumBytes 2GB -MemoryMaximumBytes 4GB -AutomaticCheckpointsEnabled $false
    # Shut down with the host instead of saving state, and start the DC before the members
    $startDelay = if ($Name -eq $dcName) { 0 } else { 180 }
    Set-VM -Name $Name -AutomaticStopAction ShutDown -AutomaticStartAction Start -AutomaticStartDelay $startDelay
    Start-VM -Name $Name
}

function Wait-Guest ([string]$Name, [pscredential]$Credential, [scriptblock]$Test, [object[]]$Arguments, [int]$Minutes = 20) {
    # PowerShell Direct goes over VMBus, so it works before the guest has any network
    $started = Get-Date
    $deadline = $started.AddMinutes($Minutes)
    $lastError = 'no response yet'
    $nextUpdate = $started
    while ((Get-Date) -lt $deadline) {
        if ((Get-Date) -ge $nextUpdate) {
            Write-Host ('  Waiting for {0}: {1:n0} of max {2} min. Last result: {3}' -f $Name, ((Get-Date) - $started).TotalMinutes, $Minutes, $lastError)
            $nextUpdate = (Get-Date).AddMinutes(1)
        }
        try {
            if (Invoke-Command -VMName $Name -Credential $Credential -ScriptBlock $Test -ArgumentList $Arguments -ErrorAction Stop) { return }
            $lastError = 'connected, but the check has not passed yet'
        }
        catch { $lastError = $_.Exception.Message }
        Start-Sleep -Seconds 10
    }
    throw "$Name was not ready within $Minutes minutes. Last result: $lastError"
}

function Restart-LabGuest ([string]$Name) {
    # Restart-VM cuts the power. Stop-VM asks Windows to shut down cleanly first.
    Stop-VM -Name $Name -Force
    Start-VM -Name $Name
}

$cleanup = {
    # The answer file holds the password in clear text
    Remove-Item -Path 'C:\Windows\Panther\unattend.xml' -Force -ErrorAction SilentlyContinue
}

### Checks ###
$existing = Get-VM | Where-Object Name -In $members
if ($existing) { throw "These VMs already exist: $($existing.Name -join ', '). Remove them and their disks first." }
$dcExists = [bool](Get-VM | Where-Object Name -EQ $dcName)

### 1. Base disk ###
if (-not (Test-Path $BaseVhd)) { New-BaseVhd }

### 2. Domain controller ###
if ($dcExists) {
    Write-Host "$dcName already exists, so it is reused."
}
else {
    New-LabGuest -Name $dcName
    Wait-Guest -Name $dcName -Credential $localCred -Test { $true }
    Invoke-Command -VMName $dcName -Credential $localCred -ScriptBlock $cleanup

    Write-Host "Promoting $dcName to domain controller for $DomainName..."
    Invoke-Command -VMName $dcName -Credential $localCred -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        $nic = Get-NetAdapter | Where-Object Status -EQ 'Up' | Select-Object -First 1
        Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Dhcp Disabled
        Remove-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Confirm:$false -ErrorAction SilentlyContinue
        Remove-NetRoute -InterfaceIndex $nic.ifIndex -DestinationPrefix '0.0.0.0/0' -Confirm:$false -ErrorAction SilentlyContinue
        New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $using:DcIp -PrefixLength 24 -DefaultGateway $using:Gateway | Out-Null
        Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $using:DcIp

        Install-WindowsFeature -Name AD-Domain-Services, DNS -IncludeManagementTools | Out-Null
        $result = Install-ADDSForest -DomainName $using:DomainName -DomainNetbiosName $using:NetBiosName `
            -SafeModeAdministratorPassword $using:Password -InstallDns -NoRebootOnCompletion -Force -WarningAction SilentlyContinue
        if ("$($result.Status)" -eq 'Error') { throw "Promotion failed: $($result.Message)" }
    }
    Restart-LabGuest -Name $dcName
}

Write-Host 'Waiting for Active Directory to come online...'
$adReady = {
    param($Domain, $Dns)
    (Get-ADDomain -ErrorAction Stop) -and
    (Get-SmbShare -Name SYSVOL -ErrorAction Stop) -and
    (Resolve-DnsName -Name "_ldap._tcp.dc._msdcs.$Domain" -Type SRV -Server $Dns -ErrorAction Stop)
}
$readyArgs = @($DomainName, $DcIp)
try {
    Wait-Guest -Name $dcName -Credential $domainCred -Minutes 8 -Test $adReady -Arguments $readyArgs
}
catch {
    # AD can be installed while its DNS zones are missing. Nothing can find the domain then.
    Write-Host "$($_.Exception.Message)"
    Write-Host "Repairing DNS and restarting the AD services on $dcName once..."
    Invoke-Command -VMName $dcName -Credential $domainCred -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        Restart-Service -Name DNS -Force -WarningAction SilentlyContinue
        Start-Sleep -Seconds 10
        $zones = (Get-DnsServerZone).ZoneName
        foreach ($zone in @(@($using:DomainName, 'Domain'), @("_msdcs.$using:DomainName", 'Forest'))) {
            if ($zones -contains $zone[0]) { continue }
            Write-Host "  Creating missing DNS zone $($zone[0])"
            try { Add-DnsServerPrimaryZone -Name $zone[0] -ReplicationScope $zone[1] -DynamicUpdate Secure }
            catch {
                Write-Host "  $($_.Exception.Message) Trying domain-wide legacy replication."
                Add-DnsServerPrimaryZone -Name $zone[0] -ReplicationScope Legacy -DynamicUpdate Secure
            }
        }
        'Netlogon', 'ADWS' | ForEach-Object { Restart-Service -Name $_ -Force -WarningAction SilentlyContinue }
        ipconfig.exe /registerdns | Out-Null
        nltest.exe /dsregdns | Out-Null
    }
    Wait-Guest -Name $dcName -Credential $domainCred -Minutes 20 -Test $adReady -Arguments $readyArgs
}

### 3. DNS and DHCP: guests must use the DC for DNS ###
Invoke-Command -VMName $dcName -Credential $domainCred -ScriptBlock {
    Set-DnsServerForwarder -IPAddress $using:DnsForwarder
}
Set-DhcpServerv4OptionValue -ScopeId $DhcpScope -DnsServer $DcIp -DnsDomain $DomainName -Force

### 4. Member servers ###
foreach ($name in $members) { New-LabGuest -Name $name }
foreach ($name in $members) {
    Wait-Guest -Name $name -Credential $localCred -Arguments $DomainName -Test {
        param($Domain)
        Clear-DnsClientCache
        [bool](Resolve-DnsName -Name "_ldap._tcp.dc._msdcs.$Domain" -Type SRV -ErrorAction Stop)
    }
    Invoke-Command -VMName $name -Credential $localCred -ScriptBlock $cleanup
    Write-Host "Joining $name to $DomainName..."
    Invoke-Command -VMName $name -Credential $localCred -ScriptBlock {
        Add-Computer -DomainName $using:DomainName -Credential $using:domainCred -Force -WarningAction SilentlyContinue -ErrorAction Stop
    }
    Restart-LabGuest -Name $name
}
foreach ($name in $members) {
    Wait-Guest -Name $name -Credential $domainCred -Test { (Get-CimInstance Win32_ComputerSystem).PartOfDomain }
}

### 5. Sample OUs, users and a GPO ###
Write-Host 'Adding sample OUs, users and a Group Policy...'
Invoke-Command -VMName $dcName -Credential $domainCred -ScriptBlock {
    $ErrorActionPreference = 'Stop'
    $root = (Get-ADDomain).DistinguishedName
    New-ADOrganizationalUnit -Name 'Lab' -Path $root
    'Users', 'Groups', 'Servers' | ForEach-Object { New-ADOrganizationalUnit -Name $_ -Path "OU=Lab,$root" }

    New-ADGroup -Name 'Lab Users' -GroupScope Global -Path "OU=Groups,OU=Lab,$root"
    foreach ($user in 'anna', 'nikos', 'maria') {
        New-ADUser -Name $user -SamAccountName $user -UserPrincipalName "$user@$using:DomainName" `
            -Path "OU=Users,OU=Lab,$root" -AccountPassword $using:Password -Enabled $true
        Add-ADGroupMember -Identity 'Lab Users' -Members $user
    }
    foreach ($server in $using:members) {
        Get-ADComputer -Identity $server | Move-ADObject -TargetPath "OU=Servers,OU=Lab,$root"
    }

    New-GPO -Name 'Lab - Hide Server Manager at logon' | Out-Null
    Set-GPRegistryValue -Name 'Lab - Hide Server Manager at logon' -Key 'HKLM\Software\Policies\Microsoft\Windows\Server\ServerManager' `
        -ValueName 'DoNotOpenAtLogon' -Type DWord -Value 1 | Out-Null
    New-GPLink -Name 'Lab - Hide Server Manager at logon' -Target "OU=Servers,OU=Lab,$root" | Out-Null
}

Write-Host "Done. Domain: $DomainName  DC: $dcName ($DcIp)  Members: $($members -join ', ')"
Write-Host "Sign in as $NetBiosName\Administrator."
