<#
.SYNOPSIS
    Builds an Active Directory lab inside the Azure Hyper-V Lab host.
.DESCRIPTION
    Creates one domain controller and one or more domain-joined member servers
    as nested VMs. Run it on the lab host in an elevated Windows PowerShell session.
    Uses the host's Nat-Switch and 172.16.0.0/24 DHCP scope, and the reusable
    base disk prepared by Initialize-Lab.ps1.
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
    [string]$BaseVhd = 'F:\VMS\Templates\WS2025-Base.vhdx',
    [string]$DiskPath = 'F:\VMS\Disks',
    [string]$SwitchName = 'Nat-Switch',
    [string]$DcIp = '172.16.0.5',
    [string]$Gateway = '172.16.0.1',
    [string]$DnsForwarder = '168.63.129.16',
    [string]$DhcpScope = '172.16.0.0',
    [ValidatePattern('\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,7}[a-zA-Z0-9])?\z')][string]$VmPrefix = 'LAB'
)

$ErrorActionPreference = 'Stop'
$VmPrefix = $VmPrefix.ToUpperInvariant()
$dcName = "$VmPrefix-DC01"
$members = 1..$MemberCount | ForEach-Object { '{0}-SRV{1:d2}' -f $VmPrefix, $_ }
$localCred = New-Object System.Management.Automation.PSCredential ('Administrator', $Password)
$domainCred = New-Object System.Management.Automation.PSCredential ("$NetBiosName\Administrator", $Password)
$labActivity = 'Active Directory lab'

function Show-LabProgress ([int]$Completed, [int]$Total, [string]$Message) {
    $percent = [int][math]::Floor(100.0 * $Completed / $Total)
    Write-Progress -Activity $labActivity -Status "$Message ($Completed of $Total stages complete)" -PercentComplete $percent
    Write-Host "[$percent%] $Message ($Completed of $Total stages complete)"
}

function Get-GuestWaitMessage ([string]$LastError) {
    switch -Wildcard ($LastError) {
        'no response yet' { 'Waiting for the guest to start.'; break }
        'connected, but the check has not passed yet' { 'Connected; waiting for the guest to finish its checks.'; break }
        '*credential*invalid*' { 'Windows may still be starting, or the password may be incorrect.'; break }
        '*remote session might have ended*' { 'The guest may be starting, restarting, or not ready for PowerShell Direct.'; break }
        default { 'The guest is not ready yet.' }
    }
}

function New-LabGuest ([string]$Name) {
    Write-Host "Creating $Name..."
    $vhd = Join-Path $DiskPath "$Name.vhdx"
    New-VHD -Path $vhd -ParentPath $BaseVhd -Differencing | Out-Null

    $plain = [System.Security.SecurityElement]::Escape($localCred.GetNetworkCredential().Password)
    $component = 'processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"'
    $unattend = @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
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
      <AutoLogon>
        <Password><Value>$plain</Value><PlainText>true</PlainText></Password>
        <Enabled>true</Enabled><LogonCount>1</LogonCount><Username>Administrator</Username>
      </AutoLogon>
      <FirstLogonCommands>
        <SynchronousCommand wcm:action="add">
          <Order>1</Order><CommandLine>cmd.exe /c C:\Windows\Setup\Scripts\HyperVLabFirstLogon.cmd</CommandLine>
        </SynchronousCommand>
      </FirstLogonCommands>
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
        $scripts = "$($part.DriveLetter):\Windows\Setup\Scripts"
        New-Item -Path $scripts -ItemType Directory -Force | Out-Null
        $firstLogon = @'
@echo off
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
        Set-Content -Path "$scripts\HyperVLabFirstLogon.cmd" -Value $firstLogon -Encoding ASCII
    }
    finally { Dismount-VHD -Path $vhd }

    New-VM -Name $Name -Generation 2 -MemoryStartupBytes 4GB -VHDPath $vhd -SwitchName $SwitchName | Out-Null
    Set-VM -Name $Name -ProcessorCount 2 -DynamicMemory -MemoryMinimumBytes 2GB -MemoryMaximumBytes 4GB -AutomaticCheckpointsEnabled $false
    # Shut down with the host instead of saving state, and start the DC before the members
    $startDelay = if ($Name -eq $dcName) { 0 } else { 180 }
    Set-VM -Name $Name -AutomaticStopAction ShutDown -AutomaticStartAction Start -AutomaticStartDelay $startDelay
    Start-VM -Name $Name
}

function Wait-Guest ([string]$Name, [pscredential]$Credential, [scriptblock]$Test, [object[]]$Arguments, [int]$Minutes = 20, [switch]$InitialSetup) {
    # PowerShell Direct goes over VMBus, so it works before the guest has any network
    $started = Get-Date
    $deadline = $started.AddMinutes($Minutes)
    $lastError = 'no response yet'
    $nextUpdate = $started
    $guidanceShown = $false
    while ((Get-Date) -lt $deadline) {
        if ((Get-Date) -ge $nextUpdate) {
            $elapsed = [int][math]::Floor(((Get-Date) - $started).TotalMinutes)
            Write-Host "  ${Name}: $(Get-GuestWaitMessage $lastError) ($elapsed of $Minutes minutes)"
            if ($lastError -notin 'no response yet', 'connected, but the check has not passed yet') {
                Write-Host "  Last error: $lastError"
            }
            $nextUpdate = (Get-Date).AddMinutes(1)
        }
        if ($InitialSetup -and -not $guidanceShown -and (Get-Date) -ge $started.AddMinutes(1)) {
            Write-Warning "$Name is taking longer than expected. Guest setup may need input, or the lab password may be incorrect. Setup will keep retrying; the launcher cannot resolve guest setup prompts yet."
            $guidanceShown = $true
        }
        try {
            if (Invoke-Command -VMName $Name -Credential $Credential -ScriptBlock $Test -ArgumentList $Arguments -ErrorAction Stop) { return }
            $lastError = 'connected, but the check has not passed yet'
        }
        catch { $lastError = $_.Exception.Message }
        Start-Sleep -Seconds 10
    }
    $hint = if ($InitialSetup) { ' Guest setup may need input, or the lab password may be incorrect. The launcher cannot resolve guest setup prompts yet.' } else { '' }
    throw "$Name was not ready within $Minutes minutes. Last result: $lastError.$hint"
}

function Restart-LabGuest ([string]$Name) {
    # Restart-VM cuts the power. Stop-VM asks Windows to shut down cleanly first.
    Stop-VM -Name $Name -Force
    Start-VM -Name $Name
}

$cleanup = {
    $deadline = (Get-Date).AddMinutes(5)
    $done = 'C:\Windows\Temp\HyperVLabFirstLogon.done'
    $failed = 'C:\Windows\Temp\HyperVLabFirstLogon.failed'
    while (-not (Test-Path -LiteralPath $done)) {
        if (Test-Path -LiteralPath $failed) { throw 'First-logon credential cleanup failed. Inspect the guest before continuing.' }
        if ((Get-Date) -ge $deadline) { throw 'First-logon credential cleanup did not complete. Inspect the guest before continuing.' }
        Start-Sleep -Seconds 5
    }
    $winlogon = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    if ($winlogon.AutoAdminLogon -ne '0' -or $winlogon.AutoLogonCount -ne 0 -or
        $winlogon.PSObject.Properties.Name -contains 'DefaultPassword') {
        throw 'Automatic sign-in settings were not cleared. Inspect the guest before continuing.'
    }
    $answerFile = 'C:\Windows\Panther\unattend.xml'
    if (Test-Path -LiteralPath $answerFile) { Remove-Item -LiteralPath $answerFile -Force -ErrorAction Stop }
    Remove-Item -LiteralPath $done, 'C:\Windows\Setup\Scripts\HyperVLabFirstLogon.cmd' -Force -ErrorAction Stop
}

function Assert-LabDcAddress ([string]$DcIp, [string]$DcName, [string]$DhcpScope, [string]$Gateway) {
    $address = $null
    if (-not [System.Net.IPAddress]::TryParse($DcIp, [ref]$address) -or
        $address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork -or $DcIp -cne $address.ToString()) {
        throw 'DcIp must be a valid IPv4 address in standard dotted-decimal form.'
    }
    $scope = Get-DhcpServerv4Scope -ScopeId $DhcpScope
    $ipBytes = $address.GetAddressBytes()
    $scopeBytes = ([System.Net.IPAddress]$DhcpScope).GetAddressBytes()
    $maskBytes = ([System.Net.IPAddress]$scope.SubnetMask).GetAddressBytes()
    [byte[]]$broadcastBytes = @(0, 0, 0, 0)
    for ($index = 0; $index -lt 4; $index++) {
        if (($ipBytes[$index] -band $maskBytes[$index]) -ne $scopeBytes[$index]) {
            throw "DcIp $DcIp is outside DHCP scope $DhcpScope."
        }
        $broadcastBytes[$index] = $scopeBytes[$index] -bor (255 -bxor $maskBytes[$index])
    }
    $ipNumber = [uint32]0
    foreach ($octet in $ipBytes) { $ipNumber = $ipNumber * 256 + $octet }
    $startNumber = [uint32]0
    foreach ($octet in ([System.Net.IPAddress]$scope.StartRange).GetAddressBytes()) { $startNumber = $startNumber * 256 + $octet }
    $endNumber = [uint32]0
    foreach ($octet in ([System.Net.IPAddress]$scope.EndRange).GetAddressBytes()) { $endNumber = $endNumber * 256 + $octet }
    if (($ipNumber -ge $startNumber -and $ipNumber -le $endNumber) -or
        $DcIp -eq $Gateway -or $DcIp -eq $DhcpScope -or
        $DcIp -eq ([System.Net.IPAddress]::new($broadcastBytes)).ToString()) {
        throw "DcIp $DcIp must be a usable address outside the DHCP lease range and different from the gateway."
    }
    $otherDc = @(foreach ($vm in @(Get-VM | Where-Object Name -NE $DcName)) {
        Get-VMNetworkAdapter -VMName $vm.Name | Where-Object { $_.IPAddresses -contains $DcIp }
    })
    if ($otherDc -or (Get-NetIPAddress -AddressFamily IPv4 | Where-Object IPAddress -EQ $DcIp)) {
        throw "DcIp $DcIp is already reported in use on this host. Choose a unique address for this environment."
    }
}

### Checks ###
Show-LabProgress -Completed 0 -Total 6 -Message 'Checking for existing lab guests'
if (-not (Test-Path -LiteralPath $BaseVhd -PathType Leaf)) {
    throw "Base disk not found at $BaseVhd. Run Bootstrap lab in the launcher or Initialize-Lab.ps1 first."
}
if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) { throw "Switch $SwitchName not found." }
Assert-LabDcAddress -DcIp $DcIp -DcName $dcName -DhcpScope $DhcpScope -Gateway $Gateway
$existing = Get-VM | Where-Object Name -In $members
if ($existing) { throw "These VMs already exist: $($existing.Name -join ', '). Remove them and their disks first." }
$dcExists = [bool](Get-VM | Where-Object Name -EQ $dcName)
foreach ($name in @($members) + @($dcName)) {
    if (($name -ne $dcName -or -not $dcExists) -and (Test-Path -LiteralPath (Join-Path $DiskPath "$name.vhdx"))) {
        throw "Disk for $name already exists; it will not be changed."
    }
}
if ($dcExists) {
    $existingDomain = Invoke-Command -VMName $dcName -Credential $domainCred -ScriptBlock {
        Get-ADDomain -ErrorAction Stop | Select-Object DNSRoot, NetBIOSName
    }
    if ($existingDomain.DNSRoot -ne $DomainName -or $existingDomain.NetBIOSName -ne $NetBiosName) {
        throw "$dcName is not the expected $DomainName ($NetBiosName) domain."
    }
    if (-not (Get-VMNetworkAdapter -VMName $dcName | Where-Object { $_.IPAddresses -contains $DcIp -and $_.SwitchName -eq $SwitchName })) {
        throw "$dcName does not report the selected DC IP $DcIp on $SwitchName. Check the environment before continuing."
    }
}

### 1. Base disk ###
Show-LabProgress -Completed 1 -Total 6 -Message 'Using the prepared base disk'

### 2. Domain controller ###
Show-LabProgress -Completed 2 -Total 6 -Message 'Preparing the domain controller'
if ($dcExists) {
    Write-Host "$dcName already exists, so it is reused."
}
else {
    New-LabGuest -Name $dcName
    Wait-Guest -Name $dcName -Credential $localCred -Test { $true } -InitialSetup
    Write-Host "  ${dcName}: checking first-sign-in cleanup..."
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
Show-LabProgress -Completed 3 -Total 6 -Message 'Configuring DNS and DHCP'
Invoke-Command -VMName $dcName -Credential $domainCred -ScriptBlock {
    Set-DnsServerForwarder -IPAddress $using:DnsForwarder
}
Write-Host "Guests in $VmPrefix will use $DcIp for DNS. Shared DHCP options are unchanged."

### 4. Member servers ###
Show-LabProgress -Completed 4 -Total 6 -Message 'Creating and joining member servers'
foreach ($name in $members) { New-LabGuest -Name $name }
foreach ($name in $members) {
    Wait-Guest -Name $name -Credential $localCred -Test { $true } -InitialSetup
    Write-Host "  ${name}: checking first-sign-in cleanup..."
    Invoke-Command -VMName $name -Credential $localCred -ScriptBlock $cleanup
    Invoke-Command -VMName $name -Credential $localCred -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        $nic = Get-NetAdapter | Where-Object Status -EQ 'Up' | Select-Object -First 1
        Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $using:DcIp
        Clear-DnsClientCache
    }
}
foreach ($name in $members) {
    Wait-Guest -Name $name -Credential $localCred -Arguments $DomainName -Test {
        param($Domain)
        Clear-DnsClientCache
        [bool](Resolve-DnsName -Name "_ldap._tcp.dc._msdcs.$Domain" -Type SRV -ErrorAction Stop)
    }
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
Show-LabProgress -Completed 5 -Total 6 -Message 'Adding sample users and Group Policy'
Invoke-Command -VMName $dcName -Credential $domainCred -ScriptBlock {
    $ErrorActionPreference = 'Stop'
    $root = (Get-ADDomain).DistinguishedName
    $labOu = "OU=Lab,$root"
    foreach ($ou in @(@{ Name = 'Lab'; Path = $root }, @{ Name = 'Users'; Path = $labOu },
            @{ Name = 'Groups'; Path = $labOu }, @{ Name = 'Servers'; Path = $labOu })) {
        $existingOu = @(Get-ADOrganizationalUnit -LDAPFilter "(ou=$($ou.Name))" -SearchBase $ou.Path -SearchScope OneLevel)
        if ($existingOu.Count -gt 1) { throw "Multiple $($ou.Name) OUs found under $($ou.Path)." }
        if (-not $existingOu.Count) { New-ADOrganizationalUnit -Name $ou.Name -Path $ou.Path }
    }

    function Ensure-LabGroup ([string]$Name, [string]$SamAccountName, [string]$Description) {
        $existing = @(Get-ADGroup -Filter "SamAccountName -eq '$SamAccountName'" -Properties GroupCategory, GroupScope)
        if ($existing.Count -gt 1) { throw "Multiple groups found for $SamAccountName." }
        if ($existing.Count) {
            if ($existing[0].DistinguishedName -ine "CN=$Name,OU=Groups,$labOu" -or
                $existing[0].GroupCategory -ne 'Security' -or $existing[0].GroupScope -ne 'Global') {
                throw "Group $SamAccountName already exists but is not the expected lab security group."
            }
            return
        }
        New-ADGroup -Name $Name -SamAccountName $SamAccountName -GroupScope Global -GroupCategory Security `
            -Description $Description -Path "OU=Groups,$labOu"
    }

    function Ensure-LabMembership ([string]$Group, [string]$Member) {
        $user = Get-ADUser -Identity $Member
        $existing = @(Get-ADGroupMember -Identity $Group | Where-Object { $_.DistinguishedName -ieq $user.DistinguishedName })
        if (-not $existing.Count) { Add-ADGroupMember -Identity $Group -Members $Member }
    }

    $company = 'Helios Business Services SA'
    $address = @{
        Company = $company; Office = 'Athens HQ'; StreetAddress = '24 Helios Avenue'
        City = 'Athens'; State = 'Attica'; PostalCode = '10563'; Country = 'GR'
    }
    $departments = @(
        @{ Name = 'IT'; SamAccountName = 'LAB-IT'; Manager = 'nikos.papadopoulos' }
        @{ Name = 'Finance'; SamAccountName = 'LAB-FINANCE'; Manager = 'maria.georgiou' }
        @{ Name = 'Human Resources'; SamAccountName = 'LAB-HR'; Manager = 'anna.konstantinou' }
        @{ Name = 'Sales'; SamAccountName = 'LAB-SALES'; Manager = 'sofia.andreou' }
        @{ Name = 'Operations'; SamAccountName = 'LAB-OPERATIONS'; Manager = 'katerina.alexiou' }
    )
    $sampleUsers = @(
        @{ GivenName = 'Nikos'; Surname = 'Papadopoulos'; SamAccountName = 'nikos.papadopoulos'; Department = 'IT'; Title = 'IT Manager' }
        @{ GivenName = 'Eleni'; Surname = 'Dimitriou'; SamAccountName = 'eleni.dimitriou'; Department = 'IT'; Title = 'IT Support Specialist' }
        @{ GivenName = 'Maria'; Surname = 'Georgiou'; SamAccountName = 'maria.georgiou'; Department = 'Finance'; Title = 'Finance Manager' }
        @{ GivenName = 'Georgios'; Surname = 'Nikolaou'; SamAccountName = 'georgios.nikolaou'; Department = 'Finance'; Title = 'Financial Analyst' }
        @{ GivenName = 'Anna'; Surname = 'Konstantinou'; SamAccountName = 'anna.konstantinou'; Department = 'Human Resources'; Title = 'HR Manager' }
        @{ GivenName = 'Dimitris'; Surname = 'Ioannou'; SamAccountName = 'dimitris.ioannou'; Department = 'Human Resources'; Title = 'Recruitment Specialist' }
        @{ GivenName = 'Sofia'; Surname = 'Andreou'; SamAccountName = 'sofia.andreou'; Department = 'Sales'; Title = 'Sales Manager' }
        @{ GivenName = 'Kostas'; Surname = 'Pappas'; SamAccountName = 'kostas.pappas'; Department = 'Sales'; Title = 'Account Executive' }
        @{ GivenName = 'Katerina'; Surname = 'Alexiou'; SamAccountName = 'katerina.alexiou'; Department = 'Operations'; Title = 'Operations Manager' }
        @{ GivenName = 'Panagiotis'; Surname = 'Vasileiou'; SamAccountName = 'panagiotis.vasileiou'; Department = 'Operations'; Title = 'Service Coordinator' }
    )

    Ensure-LabGroup -Name 'Lab Users' -SamAccountName 'Lab Users' `
        -Description "All sample employees of $company (fictional lab)"
    $departmentGroups = @{}
    foreach ($department in $departments) {
        Ensure-LabGroup -Name "Lab - $($department.Name)" -SamAccountName $department.SamAccountName `
            -Description "$($department.Name) department at $company (fictional lab)"
        Ensure-LabGroup -Name "Lab - $($department.Name) Managers" -SamAccountName "$($department.SamAccountName)-MGR" `
            -Description "$($department.Name) managers at $company (fictional lab)"
        $departmentGroups[$department.Name] = $department.SamAccountName
    }
    foreach ($user in $sampleUsers) {
        $displayName = "$($user.GivenName) $($user.Surname)"
        $email = "$($user.SamAccountName)@$using:DomainName"
        $existingUser = @(Get-ADUser -Filter "SamAccountName -eq '$($user.SamAccountName)'")
        if ($existingUser.Count -gt 1) { throw "Multiple users found for $($user.SamAccountName)." }
        if ($existingUser.Count) {
            if ($existingUser[0].DistinguishedName -ine "CN=$displayName,OU=Users,$labOu") {
                throw "User $($user.SamAccountName) already exists but is not the expected lab user."
            }
        }
        else {
            New-ADUser @address -Name $displayName -GivenName $user.GivenName -Surname $user.Surname -DisplayName $displayName `
                -SamAccountName $user.SamAccountName -UserPrincipalName $email -EmailAddress $email `
                -Department $user.Department -Title $user.Title -Description "Fictional lab employee of $company" `
                -Path "OU=Users,$labOu" -AccountPassword $using:Password -Enabled $true
        }
        Ensure-LabMembership -Group 'Lab Users' -Member $user.SamAccountName
        Ensure-LabMembership -Group $departmentGroups[$user.Department] -Member $user.SamAccountName
    }
    foreach ($department in $departments) {
        Ensure-LabMembership -Group "$($department.SamAccountName)-MGR" -Member $department.Manager
    }
    foreach ($server in $using:members) {
        $computer = Get-ADComputer -Identity $server
        $serverOu = "OU=Servers,$labOu"
        if ($computer.DistinguishedName -ine "CN=$server,$serverOu") {
            $computer | Move-ADObject -TargetPath $serverOu
        }
    }

    $gpoName = 'Lab - Hide Server Manager at logon'
    $gpos = @(Get-GPO -All | Where-Object { $_.DisplayName -eq $gpoName })
    if ($gpos.Count -gt 1) { throw "Multiple GPOs named '$gpoName' exist; resolve the conflict before retrying." }
    $gpo = if ($gpos.Count) { $gpos[0] } else { New-GPO -Name $gpoName }
    Set-GPRegistryValue -Guid $gpo.Id -Key 'HKLM\Software\Policies\Microsoft\Windows\Server\ServerManager' `
        -ValueName 'DoNotOpenAtLogon' -Type DWord -Value 1 | Out-Null
    $target = "OU=Servers,$labOu"
    $links = @((Get-GPInheritance -Target $target).GpoLinks | Where-Object { $_.GpoId -eq $gpo.Id })
    if (-not $links.Count) { New-GPLink -Guid $gpo.Id -Target $target | Out-Null }
}

Show-LabProgress -Completed 6 -Total 6 -Message 'The lab is ready'
Write-Progress -Activity $labActivity -Completed
Write-Host "Done. Domain: $DomainName  DC: $dcName ($DcIp)  Members: $($members -join ', ')"
Write-Host "Sign in as $NetBiosName\Administrator."
