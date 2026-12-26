<#
.SYNOPSIS
    Creates an internal IIS and SQL Express lab using the existing AD lab.
.DESCRIPTION
    Creates <VmPrefix>-WEB01 and <VmPrefix>-SQL01 as domain-joined nested VMs. The IIS
    application uses the web server's machine account to access SQL Server.
    Run on the Hyper-V host in elevated Windows PowerShell.
#>
#Requires -RunAsAdministrator
#Requires -Modules Hyper-V
[CmdletBinding()]
param(
    [Parameter(Mandatory)][securestring]$Password,
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9.-]*$')][string]$DomainName = 'corp.lab.internal',
    [ValidatePattern('^[a-zA-Z0-9-]{1,15}$')][string]$NetBiosName = 'CORP',
    [string]$BaseVhd = 'F:\VMS\Templates\WS2025-Base.vhdx',
    [string]$DiskPath = 'F:\VMS\Disks',
    [string]$SwitchName = 'Nat-Switch',
    [ValidatePattern('\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,7}[a-zA-Z0-9])?\z')][string]$VmPrefix = 'LAB',
    [ValidatePattern('^(?:[0-9]{1,3}\.){3}[0-9]{1,3}$')][string]$DcIp = '172.16.0.5'
)

$ErrorActionPreference = 'Stop'
$VmPrefix = $VmPrefix.ToUpperInvariant()
$dcName = "$VmPrefix-DC01"
$webName = "$VmPrefix-WEB01"
$sqlName = "$VmPrefix-SQL01"
$domainAdmin = "$NetBiosName\Administrator"
$localCred = New-Object System.Management.Automation.PSCredential ('Administrator', $Password)
$domainCred = New-Object System.Management.Automation.PSCredential ($domainAdmin, $Password)
$labActivity = 'IIS and SQL lab'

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

function Wait-Guest ([string]$Name, [pscredential]$Credential, [scriptblock]$Test, [int]$Minutes = 20, [switch]$InitialSetup) {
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
            Write-Warning "If $Name is waiting for Windows setup or sign-in, open it in Hyper-V Manager, complete any setup prompts, and sign in as .\Administrator with the lab password. The script will keep trying. Invalid credentials can also mean the password is incorrect."
            $guidanceShown = $true
        }
        try {
            if (Invoke-Command -VMName $Name -Credential $Credential -ScriptBlock $Test -ErrorAction Stop) { return }
            $lastError = 'connected, but the check has not passed yet'
        }
        catch { $lastError = $_.Exception.Message }
        Start-Sleep -Seconds 10
    }
    $hint = if ($InitialSetup) { ' Check the guest console for setup prompts and verify the local Administrator password.' } else { '' }
    throw "$Name was not ready within $Minutes minutes. Last result: $lastError.$hint"
}

function New-LabGuest ([string]$Name, [int]$StartDelay) {
    $vhd = Join-Path $DiskPath "$Name.vhdx"
    New-VHD -Path $vhd -ParentPath $BaseVhd -Differencing | Out-Null
    $plain = [System.Security.SecurityElement]::Escape($localCred.GetNetworkCredential().Password)
    $component = 'processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"'
    $unattend = @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" $component><ComputerName>$Name</ComputerName></component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" $component>
      <InputLocale>en-US</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" $component>
      <OOBE><HideEULAPage>true</HideEULAPage><ProtectYourPC>3</ProtectYourPC></OOBE>
      <UserAccounts><AdministratorPassword><Value>$plain</Value><PlainText>true</PlainText></AdministratorPassword></UserAccounts>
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
    Set-VM -Name $Name -ProcessorCount 2 -DynamicMemory -MemoryMinimumBytes 2GB -MemoryMaximumBytes 4GB `
        -AutomaticCheckpointsEnabled $false -AutomaticStopAction ShutDown -AutomaticStartAction Start -AutomaticStartDelay $StartDelay
    Start-VM -Name $Name
}

function Restart-LabGuest ([string]$Name) {
    Stop-VM -Name $Name -Force
    Start-VM -Name $Name
}

function Assert-NewGuestsAvailable ([string[]]$Names, [string]$Directory) {
    foreach ($name in $Names) {
        if (Get-VM -Name $name -ErrorAction SilentlyContinue) { throw "VM $name already exists; it will not be changed." }
        if (Test-Path -LiteralPath (Join-Path $Directory "$name.vhdx")) { throw "Disk for $name already exists; it will not be changed." }
    }
}

Show-LabProgress -Completed 0 -Total 7 -Message 'Checking the AD lab and prerequisites'
if (-not (Test-Path -LiteralPath $BaseVhd)) {
    throw "Base disk not found at $BaseVhd. Complete the Active Directory lab first."
}
if (-not (Get-VM -Name $dcName -ErrorAction SilentlyContinue | Where-Object State -EQ 'Running')) {
    throw "$dcName must be running. Complete and start the Active Directory lab first."
}
if (-not (Get-VMNetworkAdapter -VMName $dcName | Where-Object { $_.IPAddresses -contains $DcIp -and $_.SwitchName -eq $SwitchName })) {
    throw "$dcName does not report the selected DC IP $DcIp on $SwitchName. Use the same network as the AD environment."
}
if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) { throw "Switch $SwitchName not found." }
Assert-NewGuestsAvailable -Names @($webName, $sqlName) -Directory $DiskPath
$domain = Invoke-Command -VMName $dcName -Credential $domainCred -ScriptBlock {
    Get-ADDomain -ErrorAction Stop | Select-Object DNSRoot, NetBIOSName
}
if ($domain.DNSRoot -ne $DomainName -or $domain.NetBIOSName -ne $NetBiosName) {
    throw "$dcName is not the expected $DomainName ($NetBiosName) domain."
}
Write-Host 'This scenario installs SQL Server Express and accepts its license and privacy terms:'
Write-Host 'https://aka.ms/useterms'
Write-Host 'https://learn.microsoft.com/sql/sql-server/sql-server-privacy'

foreach ($guest in @(@{ Name = $sqlName; Delay = 180; Completed = 1 }, @{ Name = $webName; Delay = 240; Completed = 2 })) {
    $name = $guest.Name
    Show-LabProgress -Completed $guest.Completed -Total 7 -Message "Creating and joining $name"
    New-LabGuest -Name $name -StartDelay $guest.Delay
    Wait-Guest -Name $name -Credential $localCred -Test { $true } -InitialSetup
    Write-Host "  ${name}: checking first-sign-in cleanup..."
    Invoke-Command -VMName $name -Credential $localCred -ScriptBlock {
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
    Invoke-Command -VMName $name -Credential $localCred -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        $nic = Get-NetAdapter | Where-Object Status -EQ 'Up' | Select-Object -First 1
        Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $using:DcIp
        Clear-DnsClientCache
    }
    Wait-Guest -Name $name -Credential $localCred -Test {
        Clear-DnsClientCache
        [bool](Resolve-DnsName -Name "_ldap._tcp.dc._msdcs.$using:DomainName" -Type SRV -ErrorAction Stop)
    }
    Write-Host "  ${name}: joining $DomainName and restarting..."
    Invoke-Command -VMName $name -Credential $localCred -ScriptBlock {
        Add-Computer -DomainName $using:DomainName -Credential $using:domainCred -Force -ErrorAction Stop
    }
    Restart-LabGuest $name
    Wait-Guest -Name $name -Credential $domainCred -Test { (Get-CimInstance Win32_ComputerSystem).PartOfDomain }
    Write-Host "  ${name}: domain join completed."
}

Show-LabProgress -Completed 3 -Total 7 -Message "Installing SQL Server Express on $sqlName"
$needsRestart = Invoke-Command -VMName $sqlName -Credential $domainCred -ScriptBlock {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    $root = 'C:\HyperVLabSqlSetup'
    Write-Host '  Downloading SQL Server Express. This may take several minutes.'
    New-Item -Path $root -ItemType Directory -Force | Out-Null
    $bootstrap = Join-Path $root 'SQLExpress.exe'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri 'https://go.microsoft.com/fwlink/p/?linkid=2216019&clcid=0x409&culture=en-us&country=us' -OutFile $bootstrap -UseBasicParsing
    $signature = Get-AuthenticodeSignature $bootstrap
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        throw 'The SQL Express downloader is not signed by Microsoft.'
    }
    $mediaDir = Join-Path $root 'Media'
    New-Item -Path $mediaDir -ItemType Directory -Force | Out-Null
    $download = Start-Process -FilePath $bootstrap -ArgumentList "/Quiet /Action=Download /MediaType=Core /MediaPath=`"$mediaDir`"" -Wait -PassThru
    if ($download.ExitCode -ne 0) { throw "SQL Express media download failed with exit code $($download.ExitCode)." }
    $media = @(Get-ChildItem -LiteralPath $mediaDir -Filter 'SQLEXPR*x64*.exe' -File)
    if ($media.Count -ne 1) { throw "Expected one SQL Express core installer in $mediaDir; found $($media.Count)." }
    $signature = Get-AuthenticodeSignature $media[0].FullName
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        throw 'The SQL Express installer is not signed by Microsoft.'
    }
    $extracted = Join-Path $root 'Extracted'
    $extract = Start-Process -FilePath $media[0].FullName -ArgumentList "/Q /X:`"$extracted`"" -Wait -PassThru
    if ($extract.ExitCode -ne 0) { throw "SQL Express extraction failed with exit code $($extract.ExitCode)." }
    $setup = Join-Path $extracted 'setup.exe'
    if (-not (Test-Path -LiteralPath $setup)) { throw "SQL Express setup not found at $setup." }
    $arguments = @('/Q', '/ACTION=Install', '/FEATURES=SQLENGINE', '/INSTANCENAME=SQLEXPRESS',
        '/IACCEPTSQLSERVERLICENSETERMS', '/SUPPRESSPRIVACYSTATEMENTNOTICE', '/TCPENABLED=1',
        "/SQLSYSADMINACCOUNTS=`"$using:domainAdmin`"")
    Write-Host '  Installing SQL Server Express. The installer may be quiet for several minutes.'
    $install = Start-Process -FilePath $setup -ArgumentList $arguments -Wait -PassThru
    if ($install.ExitCode -notin 0, 3010) { throw "SQL Express setup failed with exit code $($install.ExitCode). Check SQL Server Setup logs on $env:COMPUTERNAME." }
    $install.ExitCode -eq 3010
}
if ($needsRestart) {
    Restart-LabGuest $sqlName
    Wait-Guest -Name $sqlName -Credential $domainCred -Test { $true }
}

Show-LabProgress -Completed 4 -Total 7 -Message 'Configuring the database and internal firewall'
Invoke-Command -VMName $sqlName -Credential $domainCred -ScriptBlock {
    $ErrorActionPreference = 'Stop'
    $instanceId = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL').SQLEXPRESS
    if (-not $instanceId) { throw 'SQL Express instance registry entry was not found.' }
    $tcp = "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$instanceId\MSSQLServer\SuperSocketNetLib\Tcp"
    Set-ItemProperty -Path $tcp -Name Enabled -Value 1
    Set-ItemProperty -Path $tcp -Name ListenOnAllIPs -Value 1
    Set-ItemProperty -Path "$tcp\IPAll" -Name TcpDynamicPorts -Value ''
    Set-ItemProperty -Path "$tcp\IPAll" -Name TcpPort -Value '1433'
    Restart-Service 'MSSQL$SQLEXPRESS'
    New-NetFirewallRule -DisplayName 'Hyper-V Lab SQL Express' -Direction Inbound -Action Allow `
        -Protocol TCP -LocalPort 1433 -RemoteAddress '172.16.0.0/24' -Profile Domain,Private | Out-Null
    $connection = New-Object System.Data.SqlClient.SqlConnection 'Server=localhost\SQLEXPRESS;Integrated Security=SSPI;Encrypt=False'
    try {
        $connection.Open()
        $command = $connection.CreateCommand()
        $command.CommandText = 'CREATE DATABASE HyperVLabApp'
        $command.ExecuteNonQuery() | Out-Null
        $account = "$using:NetBiosName\$using:webName`$"
        $command.CommandText = "CREATE LOGIN [$account] FROM WINDOWS"
        $command.ExecuteNonQuery() | Out-Null
        $connection.ChangeDatabase('HyperVLabApp')
        $command.CommandText = "CREATE USER [$account] FOR LOGIN [$account]; CREATE TABLE dbo.Notes (Id int IDENTITY PRIMARY KEY, Note nvarchar(200) NOT NULL); GRANT SELECT, INSERT ON dbo.Notes TO [$account]"
        $command.ExecuteNonQuery() | Out-Null
    }
    finally { $connection.Dispose() }
}

Show-LabProgress -Completed 5 -Total 7 -Message "Installing IIS and the sample application on $webName"
$needsRestart = Invoke-Command -VMName $webName -Credential $domainCred -ScriptBlock {
    $ErrorActionPreference = 'Stop'
    $feature = Install-WindowsFeature Web-Server, Web-Asp-Net45 -IncludeManagementTools
    if (-not $feature.Success) { throw 'IIS or ASP.NET installation failed.' }
    $feature.RestartNeeded -eq 'Yes'
}
if ($needsRestart) {
    Restart-LabGuest $webName
    Wait-Guest -Name $webName -Credential $domainCred -Test { $true }
}
Invoke-Command -VMName $webName -Credential $domainCred -ScriptBlock {
    $ErrorActionPreference = 'Stop'
    Import-Module WebAdministration
    $sitePath = 'C:\inetpub\HyperVLabApp'
    New-Item -Path $sitePath -ItemType Directory -Force | Out-Null
    $sqlServer = [System.Security.SecurityElement]::Escape("tcp:$using:sqlName.$using:DomainName,1433")
    $config = @"
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <connectionStrings><add name="Lab" connectionString="Data Source=$sqlServer;Initial Catalog=HyperVLabApp;Integrated Security=SSPI;Encrypt=False" providerName="System.Data.SqlClient" /></connectionStrings>
  <system.web><compilation targetFramework="4.8" /><httpRuntime targetFramework="4.8" /><customErrors mode="On" /></system.web>
</configuration>
"@
    Set-Content -LiteralPath "$sitePath\web.config" -Value $config -Encoding UTF8
    $app = @'
<%@ Page Language="C#" %>
<%@ Import Namespace="System.Data" %>
<%@ Import Namespace="System.Data.SqlClient" %>
<%@ Import Namespace="System.Configuration" %>
<script runat="server">
    protected void Page_Load(object sender, EventArgs e) {
        if (!IsPostBack) LoadNotes();
    }
    protected void AddNote(object sender, EventArgs e) {
        string note = NoteInput.Text.Trim();
        if (note.Length == 0 || note.Length > 200) {
            Message.Text = "Enter a note of 1 to 200 characters.";
            LoadNotes();
            return;
        }
        using (var connection = new SqlConnection(ConfigurationManager.ConnectionStrings["Lab"].ConnectionString)) {
            connection.Open();
            using (var command = new SqlCommand("INSERT INTO dbo.Notes (Note) VALUES (@note)", connection)) {
                command.Parameters.Add("@note", SqlDbType.NVarChar, 200).Value = note;
                command.ExecuteNonQuery();
            }
        }
        Response.Redirect(Request.RawUrl, false);
        Context.ApplicationInstance.CompleteRequest();
    }
    private void LoadNotes() {
        using (var connection = new SqlConnection(ConfigurationManager.ConnectionStrings["Lab"].ConnectionString)) {
            connection.Open();
            using (var command = new SqlCommand("SELECT TOP (100) Note FROM dbo.Notes ORDER BY Id DESC", connection))
            using (var reader = command.ExecuteReader()) {
                Notes.DataSource = reader;
                Notes.DataBind();
                EmptyNotes.Visible = Notes.Items.Count == 0;
            }
        }
    }
</script>
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Hyper-V Lab Notes</title>
  <style>
    * { box-sizing: border-box; }
    body { margin: 0; background: #f3f6fb; color: #172b4d; font: 16px/1.6 "Segoe UI", sans-serif; }
    .topbar { background: #102a43; color: #fff; padding: 18px 24px; }
    .topbar-inner { max-width: 1040px; margin: auto; display: flex; align-items: center; gap: 12px; }
    .brand-mark { background: #0078d4; border-radius: 10px; padding: 5px 10px; font-weight: 700; }
    .brand { font-weight: 600; letter-spacing: .02em; }
    .lab-tag { margin-left: auto; color: #c7d9ee; font-size: 13px; }
    main { max-width: 1040px; margin: auto; padding: 48px 24px; }
    .eyebrow { color: #0067b8; font-size: 12px; font-weight: 700; letter-spacing: .12em; text-transform: uppercase; }
    h1 { margin: 8px 0 12px; font-size: clamp(28px, 5vw, 42px); line-height: 1.2; letter-spacing: -.03em; }
    .intro { max-width: 650px; color: #52657c; margin: 0 0 28px; }
    .architecture { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; margin-bottom: 32px; font-size: 13px; }
    .pill { padding: 6px 12px; background: #e5eef9; color: #234a73; border-radius: 20px; font-weight: 600; }
    .grid { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1.3fr); gap: 24px; align-items: start; }
    .card { padding: 28px; border: 1px solid #dde5ef; border-radius: 16px; background: #fff; box-shadow: 0 8px 24px #102a4308; }
    h2 { font-size: 20px; line-height: 1.3; margin: 0 0 8px; }
    .hint { font-size: 14px; color: #52657c; margin: 0 0 24px; }
    label { display: block; font-size: 14px; font-weight: 600; margin-bottom: 8px; }
    .note-input { width: 100%; border: 1px solid #8596ab; border-radius: 8px; padding: 12px; font: inherit; color: inherit; background: #fff; }
    .note-input:hover { border-color: #0067b8; }
    .note-input:focus-visible, .add-button:focus-visible { outline: 3px solid #0078d4; outline-offset: 3px; }
    .input-help { font-size: 12px; color: #52657c; margin: 8px 0 20px; }
    .add-button { padding: 11px 20px; border: 0; border-radius: 8px; background: #0067b8; color: #fff; font: inherit; font-weight: 600; cursor: pointer; }
    .add-button:hover { background: #005a9e; }
    .message { display: block; color: #a4262c; font-size: 14px; margin-top: 14px; }
    .note-list { padding: 0; margin: 24px 0 0; list-style: none; }
    .note { padding: 16px 18px; border: 1px solid #e2e9f2; border-left: 3px solid #0078d4; border-radius: 8px; background: #f8fafd; margin-bottom: 12px; overflow-wrap: anywhere; white-space: pre-wrap; }
    .empty { padding: 32px 16px; text-align: center; color: #52657c; border: 1px dashed #bdcbdc; border-radius: 10px; margin-top: 24px; }
    .empty strong { display: block; color: #172b4d; margin-bottom: 4px; }
    footer { margin-top: 32px; color: #52657c; font-size: 12px; }
    @media (max-width: 700px) { .grid { grid-template-columns: 1fr; } main { padding: 32px 16px; } .card { padding: 22px; } .lab-tag { display: none; } }
  </style>
</head>
<body>
  <header class="topbar">
    <div class="topbar-inner"><span class="brand-mark" aria-hidden="true">HV</span><span class="brand">Azure Hyper-V Lab</span><span class="lab-tag">IIS + SQL Express</span></div>
  </header>
  <main>
    <div class="eyebrow">Two-tier application lab</div>
    <h1>Hyper-V Lab Notes</h1>
    <p class="intro">A small idea, saved across two servers. Add a note below and see IIS and SQL Server Express working together.</p>
    <div class="architecture" aria-label="Application architecture"><span class="pill">Your browser</span><span aria-hidden="true">&rarr;</span><span class="pill">IIS web server</span><span aria-hidden="true">&rarr;</span><span class="pill">SQL Express database</span></div>
    <form runat="server">
      <div class="grid">
        <section class="card" aria-labelledby="add-heading">
          <h2 id="add-heading">Capture a note</h2>
          <p class="hint">Try a reminder, a test result, or your next lab idea.</p>
          <asp:Label runat="server" AssociatedControlID="NoteInput" Text="Your note" />
          <asp:TextBox ID="NoteInput" runat="server" MaxLength="200" CssClass="note-input" aria-describedby="input-help" />
          <p id="input-help" class="input-help">1 to 200 characters. Use sample data only.</p>
          <asp:Button ID="AddButton" runat="server" Text="Add note" OnClick="AddNote" CssClass="add-button" />
          <asp:Label ID="Message" runat="server" CssClass="message" role="status" aria-live="polite" />
        </section>
        <section class="card" aria-labelledby="notes-heading">
          <h2 id="notes-heading">Saved notes</h2>
          <p class="hint">Your latest 100 notes, newest first. Stored in SQL Server Express.</p>
          <asp:Panel ID="EmptyNotes" runat="server" CssClass="empty"><strong>No notes yet</strong>Your first note will appear here.</asp:Panel>
          <ul class="note-list"><asp:Repeater ID="Notes" runat="server"><ItemTemplate><li class="note"><%#: Eval("Note") %></li></ItemTemplate></asp:Repeater></ul>
        </section>
      </div>
    </form>
    <footer>Internal lab demo &middot; HTTP connection &middot; Do not enter sensitive information.</footer>
  </main>
</body></html>
'@
    Set-Content -LiteralPath "$sitePath\Default.aspx" -Value $app -Encoding UTF8
    New-WebAppPool -Name 'HyperVLabApp' | Out-Null
    Set-ItemProperty 'IIS:\AppPools\HyperVLabApp' -Name managedRuntimeVersion -Value 'v4.0'
    Set-ItemProperty 'IIS:\AppPools\HyperVLabApp' -Name processModel.identityType -Value 'ApplicationPoolIdentity'
    New-Website -Name 'HyperVLabApp' -Port 8080 -PhysicalPath $sitePath -ApplicationPool 'HyperVLabApp' | Out-Null
    New-NetFirewallRule -DisplayName 'Hyper-V Lab Web App' -Direction Inbound -Action Allow `
        -Protocol TCP -LocalPort 8080 -RemoteAddress '172.16.0.0/24' -Profile Domain,Private | Out-Null
}

Show-LabProgress -Completed 6 -Total 7 -Message 'Checking the application and SQL connection'
Invoke-Command -VMName $webName -Credential $domainCred -ScriptBlock {
    $uri = 'http://localhost:8080/'
    $response = Invoke-WebRequest -Uri $uri -UseBasicParsing -SessionVariable session
    if ($response.StatusCode -ne 200 -or $response.Content -notmatch 'Hyper-V Lab Notes') {
        throw 'The application did not return the expected page.'
    }
    $fields = @{}
    foreach ($inputTag in [regex]::Matches($response.Content, '<input\b[^>]*>')) {
        $tag = $inputTag.Value
        if ($tag -notmatch 'type="hidden"') { continue }
        $name = [regex]::Match($tag, 'name="([^"]+)"').Groups[1].Value
        $value = [regex]::Match($tag, 'value="([^"]*)"').Groups[1].Value
        if ($name) { $fields[$name] = [System.Net.WebUtility]::HtmlDecode($value) }
    }
    if (-not $fields.ContainsKey('__VIEWSTATE') -or -not $fields.ContainsKey('__EVENTVALIDATION')) {
        throw 'The application did not return the expected form fields.'
    }
    $note = "Setup check $([guid]::NewGuid().ToString('N'))"
    $fields.NoteInput = $note
    $fields.AddButton = 'Add note'
    $response = Invoke-WebRequest -Uri $uri -Method Post -Body $fields -WebSession $session -UseBasicParsing
    if ($response.StatusCode -ne 200 -or -not $response.Content.Contains($note)) {
        throw 'The application could not save and read a test note.'
    }
}
$addresses = @(Get-VMNetworkAdapter -VMName $webName | Select-Object -ExpandProperty IPAddresses |
    Where-Object { $_ -match '^172\.16\.0\.' })
if (-not $addresses) { throw "The application is running, but no lab network IPv4 address was reported for $webName." }
$hostResponse = Invoke-WebRequest -Uri "http://$($addresses[0]):8080/" -UseBasicParsing
if ($hostResponse.StatusCode -ne 200 -or $hostResponse.Content -notmatch 'Hyper-V Lab Notes') {
    throw 'The application is not reachable from the Hyper-V host.'
}
Show-LabProgress -Completed 7 -Total 7 -Message 'The lab is ready'
Write-Progress -Activity $labActivity -Completed
Write-Host "Done. Open http://$($addresses[0]):8080/ from the Hyper-V host or another lab guest."
