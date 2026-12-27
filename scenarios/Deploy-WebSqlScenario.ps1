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
            Write-Warning "$Name is taking longer than expected. Guest setup may need input, or the lab password may be incorrect. Setup will keep retrying; the launcher cannot resolve guest setup prompts yet."
            $guidanceShown = $true
        }
        try {
            if (Invoke-Command -VMName $Name -Credential $Credential -ScriptBlock $Test -ErrorAction Stop) { return }
            $lastError = 'connected, but the check has not passed yet'
        }
        catch { $lastError = $_.Exception.Message }
        Start-Sleep -Seconds 10
    }
    $hint = if ($InitialSetup) { ' Guest setup may need input, or the lab password may be incorrect. The launcher cannot resolve guest setup prompts yet.' } else { '' }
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
        NoteInput.Attributes["maxlength"] = "200";
        if (!IsPostBack) LoadNotes();
    }
    protected void AddNote(object sender, EventArgs e) {
        string note = NoteInput.Text.Trim();
        if (note.Length == 0 || note.Length > 200) {
            Message.Text = "Enter a meal request of 1 to 200 characters.";
            LoadNotes();
            NoteInput.Focus();
            return;
        }
        using (var connection = new SqlConnection(ConfigurationManager.ConnectionStrings["Lab"].ConnectionString)) {
            connection.Open();
            using (var command = new SqlCommand("INSERT INTO dbo.Notes (Note) VALUES (@note)", connection)) {
                command.Parameters.Add("@note", SqlDbType.NVarChar, 200).Value = note;
                command.ExecuteNonQuery();
            }
        }
        Response.Redirect(Request.RawUrl + "#office", false);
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
  <title>Zava - Meals and Greens</title>
  <style>
    :root { --ink:#233c30; --green:#244c37; --muted:#647164; --cream:#faf8f1; --line:#e1e5d9; --sage:#e9efdf; --orange:#be613c; }
    * { box-sizing:border-box; }
    html { scroll-behavior:smooth; }
    body { margin:0; color:var(--ink); background:var(--cream); font:15px/1.6 "Segoe UI",Arial,sans-serif; }
    button,input,textarea { font:inherit; }
    button,a { -webkit-tap-highlight-color:transparent; }
    a { color:inherit; text-decoration:none; }
    button { cursor:pointer; }
    button:focus-visible,a:focus-visible,input:focus-visible,textarea:focus-visible { outline:3px solid var(--orange); outline-offset:4px; }
    .lab-notice { padding:7px 20px; text-align:center; background:#e8ede2; color:#536149; font-size:11px; letter-spacing:.04em; }
    .wrap { max-width:1160px; margin:auto; padding:0 28px; }
    header { border-bottom:1px solid var(--line); background:var(--cream); }
    .nav { display:flex; align-items:center; justify-content:space-between; gap:24px; min-height:90px; }
    .brand { display:flex; align-items:center; gap:11px; font:700 25px/1 Georgia,serif; letter-spacing:-.6px; }
    .brand svg { width:33px; height:39px; }
    .brand-subtitle { display:block; margin-top:5px; font:600 10px/1.2 "Segoe UI",Arial,sans-serif; letter-spacing:1.1px; text-transform:uppercase; }
    .links { display:flex; align-items:center; gap:32px; font-size:13px; font-weight:600; }
    .button { display:inline-flex; align-items:center; justify-content:center; gap:10px; border:0; border-radius:8px; padding:13px 22px; color:white; background:var(--green); font-weight:600; font-size:13px; cursor:pointer; }
    .button:hover { background:#173d29; }
    .hero { display:grid; grid-template-columns:minmax(0,1.05fr) minmax(0,1fr); gap:40px; align-items:center; padding:58px 0 38px; }
    .eyebrow { color:#6c7950; font-size:11px; letter-spacing:.13em; text-transform:uppercase; font-weight:700; }
    .tiny-pill { display:inline-flex; align-items:center; gap:7px; border:1px solid #dbe1cf; border-radius:30px; padding:6px 12px; background:#f1f4e9; color:#617142; font-size:11px; font-weight:600; }
    .tiny-pill span { width:6px; height:6px; border-radius:50%; background:#78924e; }
    h1 { margin:22px 0 18px; font:400 71px/1.04 Georgia,serif; letter-spacing:-3px; }
    h1 em { color:#7b8d5b; font-weight:400; }
    .hero p { color:var(--muted); max-width:380px; margin:0 0 24px; font-size:16px; }
    .hero-actions { display:flex; flex-wrap:wrap; align-items:center; gap:13px; }
    .text-link { font-size:13px; font-weight:600; border-bottom:1px solid #a4b095; padding:3px 0; }
    .small-note { margin-top:23px; color:var(--muted); font-size:11px; }
    .hero-art { position:relative; min-height:420px; display:grid; place-items:center; }
    .hero-art:before { content:""; position:absolute; width:395px; height:395px; background:#e7ebd9; border-radius:48% 52% 57% 43%; transform:rotate(-12deg); }
    .hero-bowl { width:420px; height:420px; position:relative; filter:drop-shadow(0 21px 18px #3b442025); transform:rotate(-8deg); }
    .art-label { position:absolute; right:0; bottom:40px; display:flex; align-items:center; gap:12px; border:1px solid #e4e6db; background:#fffefa; border-radius:12px; padding:13px 17px; box-shadow:0 8px 25px #3445260b; font-size:12px; }
    .art-label .leaf { background:var(--sage); border-radius:50%; width:34px; height:34px; display:grid; place-items:center; color:#6b8245; }
    .art-label strong { display:block; font-size:12px; }
    .art-label small { color:var(--muted); }
    .art-caption { position:absolute; top:17px; right:7px; color:#84906b; font:italic 17px Georgia,serif; transform:rotate(7deg); }
    .promises { display:grid; grid-template-columns:repeat(3,1fr); gap:24px; padding:25px 0; border-top:1px solid var(--line); border-bottom:1px solid var(--line); }
    .promise { display:flex; justify-content:center; align-items:center; gap:11px; font-size:12px; font-weight:600; }
    .promise svg { width:22px; height:22px; color:#7b8d5b; }
    .section { padding:46px 0; scroll-margin-top:20px; }
    .section-head { display:flex; justify-content:space-between; align-items:end; gap:20px; margin-bottom:23px; }
    h2 { font:400 34px/1.2 Georgia,serif; letter-spacing:-.8px; margin:8px 0 0; }
    .section-head p { color:var(--muted); font-size:13px; margin:9px 0 0; }
    .filters { display:flex; flex-wrap:wrap; gap:7px; }
    .filter { border:1px solid var(--line); border-radius:25px; color:var(--muted); background:transparent; padding:7px 13px; font-size:11px; }
    .filter[aria-pressed="true"] { background:var(--green); color:white; border-color:var(--green); }
    .meals { display:grid; grid-template-columns:repeat(3,minmax(0,1fr)); gap:22px; }
    .meal { background:#fffefa; border:1px solid var(--line); border-radius:16px; overflow:hidden; }
    .meal[hidden] { display:none; }
    .meal-picture { height:192px; position:relative; display:grid; place-items:center; overflow:hidden; background:#edf0e4; }
    .meal:nth-child(2) .meal-picture { background:#f3ebdc; }
    .meal:nth-child(3) .meal-picture { background:#ecebdc; }
    .meal-picture svg { width:245px; height:245px; filter:drop-shadow(0 10px 9px #32402216); }
    .meal-tag { position:absolute; left:15px; top:15px; z-index:1; border-radius:20px; padding:4px 9px; background:#fffffff2; font-size:10px; font-weight:600; }
    .meal-body { padding:19px 20px; }
    .meal-title { display:flex; justify-content:space-between; align-items:center; gap:8px; }
    h3 { font-size:16px; letter-spacing:-.3px; margin:0; }
    .price { font-size:13px; font-weight:600; white-space:nowrap; }
    .ingredients { color:var(--muted); font-size:12px; margin:7px 0 18px; }
    .meal-bottom { display:flex; align-items:center; justify-content:space-between; gap:10px; border-top:1px solid var(--line); padding-top:14px; }
    .meal-bottom small { color:var(--muted); font-size:10px; }
    .choose { color:var(--green); border:0; background:transparent; padding:3px 0; font-size:11px; font-weight:700; }
    .choose:hover { text-decoration:underline; }
    .how { display:grid; grid-template-columns:repeat(3,1fr); gap:25px; padding:28px 32px; background:#edf1e6; border-radius:13px; }
    .how-item { display:flex; gap:13px; }
    .how-number { font:400 26px Georgia,serif; color:#7c8c62; }
    .how strong { font-size:12px; }
    .how p { color:var(--muted); font-size:11px; margin:4px 0 0; }
    .office { padding-top:43px; padding-bottom:48px; }
    .office-grid { display:grid; grid-template-columns:minmax(0,1fr) minmax(0,1fr); gap:24px; margin-top:24px; align-items:start; }
    .panel { background:#fffefa; border:1px solid var(--line); padding:25px; border-radius:14px; }
    .panel h3 { margin-bottom:7px; }
    .panel p { font-size:12px; color:var(--muted); margin:0 0 18px; }
    label { display:block; font-size:12px; font-weight:600; margin-bottom:8px; }
    textarea { width:100%; resize:vertical; min-height:92px; border:1px solid #cdd5c3; border-radius:8px; padding:12px; color:var(--ink); background:#fafbf6; font-size:13px; }
    textarea::placeholder { color:#8a9486; }
    .form-meta { display:flex; justify-content:space-between; gap:12px; margin:5px 0 17px; color:var(--muted); font-size:10px; }
    .message { display:block; font-size:12px; color:#a43c30; margin:12px 0 0; }
    .board-head { display:flex; justify-content:space-between; gap:15px; align-items:center; }
    .sql-chip { font-size:10px; color:#74845b; background:var(--sage); border-radius:20px; padding:3px 8px; }
    .requests { margin:18px 0 0; padding:0; list-style:none; }
    .request { padding:14px 0; border-top:1px solid var(--line); display:flex; align-items:start; gap:11px; font-size:12px; }
    .request-dot { margin-top:7px; width:6px; height:6px; border-radius:50%; background:#be764f; flex:none; }
    .request small { display:block; margin-top:4px; color:var(--muted); font-size:10px; }
    .request-text { white-space:pre-wrap; overflow-wrap:anywhere; }
    .request-details { min-width:0; }
    .empty { padding:22px 16px; margin-top:18px; border:1px dashed var(--line); border-radius:8px; color:var(--muted); font-size:12px; }
    .empty strong { display:block; color:var(--ink); margin-bottom:5px; }
    footer { border-top:1px solid var(--line); padding:24px 0; color:var(--muted); font-size:11px; }
    .footer-inner { display:flex; justify-content:space-between; gap:20px; flex-wrap:wrap; }
    .symbols { position:absolute; width:0; height:0; overflow:hidden; }
    @media(max-width:900px) { h1 { font-size:56px; } .hero { gap:15px; } .hero-art { min-height:340px; } .hero-art:before { width:310px; height:310px; } .hero-bowl { width:340px; height:340px; } .art-label { right:0; bottom:4px; } .links { gap:17px; } .meals { gap:14px; } .meal-body { padding:15px; } .meal-title { align-items:start; flex-direction:column; gap:3px; } }
    @media(max-width:650px) { .wrap { padding:0 20px; } .lab-notice { font-size:10px; } .nav { min-height:76px; gap:12px; } .brand { font-size:21px; } .brand svg { width:25px; } .links>a:not(.button) { display:none; } .links .button { padding:10px 12px; font-size:11px; } .hero { grid-template-columns:minmax(0,1fr); padding-top:34px; } h1 { font-size:59px; } .hero p { font-size:14px; } .hero-art { min-height:310px; min-width:0; } .hero-art:before { width:90%; height:auto; aspect-ratio:1; max-width:310px; } .hero-bowl { width:85%; height:auto; aspect-ratio:1; max-width:300px; } .art-caption { right:15px; } .art-label { right:8px; bottom:4px; } .promises { gap:8px; padding:19px 0; } .promise { font-size:10px; flex-direction:column; gap:5px; text-align:center; } .section { padding:34px 0; } h2 { font-size:29px; } .section-head { align-items:start; flex-direction:column; } .meals,.office-grid { grid-template-columns:minmax(0,1fr); } .meal-picture { height:208px; } .meal-title { flex-direction:row; align-items:center; } .how { grid-template-columns:1fr; padding:23px; gap:19px; } .panel { padding:20px; } .office { padding-top:33px; } }
    @media(prefers-reduced-motion:reduce) { html { scroll-behavior:auto; } }
  </style>
</head>
<body>
  <svg class="symbols" aria-hidden="true" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <radialGradient id="bowl-rim"><stop stop-color="#ffffff"/><stop offset=".82" stop-color="#f9f8f1"/><stop offset="1" stop-color="#e0e1d8"/></radialGradient>
      <radialGradient id="grain"><stop stop-color="#ebd9ad"/><stop offset="1" stop-color="#c7b67f"/></radialGradient>
      <symbol id="leaf" viewBox="0 0 30 30"><path d="M7 24C5 10 16 6 25 5c1 11-4 22-16 18M9 23l11-12" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/></symbol>
      <symbol id="bowl" viewBox="0 0 500 500">
        <circle cx="250" cy="250" r="214" fill="url(#bowl-rim)"/>
        <circle cx="250" cy="250" r="188" fill="#faf9ef" stroke="#e6e5da" stroke-width="2"/>
        <circle cx="250" cy="250" r="174" fill="url(#grain)"/>
        <g fill="#e9d9ac" stroke="#bfa66b" stroke-width="1.4">
          <ellipse cx="150" cy="246" rx="6" ry="3" transform="rotate(20 150 246)"/><ellipse cx="178" cy="270" rx="5" ry="3"/><ellipse cx="136" cy="280" rx="6" ry="3"/><ellipse cx="164" cy="314" rx="5" ry="3" transform="rotate(-40 164 314)"/><ellipse cx="200" cy="323" rx="6" ry="3"/><ellipse cx="189" cy="293" rx="6" ry="3"/><ellipse cx="130" cy="314" rx="5" ry="3"/><ellipse cx="222" cy="351" rx="6" ry="3"/><ellipse cx="198" cy="363" rx="5" ry="3"/><ellipse cx="249" cy="371" rx="6" ry="3"/><ellipse cx="256" cy="342" rx="5" ry="3"/><ellipse cx="290" cy="373" rx="6" ry="3"/><ellipse cx="156" cy="346" rx="6" ry="3"/><ellipse cx="132" cy="235" rx="5" ry="3"/><ellipse cx="182" cy="233" rx="6" ry="3"/>
        </g>
        <g stroke="#3e6532" stroke-width="2">
          <path d="M99 222c-25-28 14-58 34-39-11-33 29-54 48-29 4-32 42-27 44 0 25-20 52 18 26 36-19 30-31 43-61 49-42 10-69 6-91-17" fill="#5f853c"/>
          <path d="M124 194c7 19 16 34 47 34m-19-62 22 60m36-67-20 63" fill="none" stroke="#8faa5b" stroke-width="4"/>
          <path d="M315 113c-1-25 30-22 33-2 13-16 42-1 27 19 24-2 32 27 7 35 25 14 6 41-15 29-6 29-34 21-39 3-27 9-39-16-20-32-21-13-18-39 7-40" fill="#4f793b"/>
          <path d="m320 146 37 34m-28-45 16 24" fill="none" stroke="#a0b76f" stroke-width="3"/>
        </g>
        <g transform="rotate(-18 249 186)">
          <path d="M225 103c-50 2-77 36-71 78 8 48 57 69 111 23l-5-101z" fill="#66874a"/>
          <path d="M223 116c-35 7-52 28-52 59 4 34 38 47 75 21l-4-81z" fill="#c5d681"/>
          <path d="m222 130-43 29m49-13-46 32m49-12-38 27" stroke="#f4edb1" stroke-width="5" fill="none"/>
        </g>
        <g fill="#ca6341" stroke="#ad4930" stroke-width="2">
          <circle cx="318" cy="270" r="23"/><circle cx="353" cy="293" r="24"/><circle cx="310" cy="314" r="23"/><circle cx="366" cy="249" r="21"/>
        </g>
        <g stroke="#efb995" stroke-width="2" fill="none"><path d="m302 259 30 19m-24-22 19 32m9-5 29 21m-57 1 14 19m35-85 15 22"/></g>
        <g fill="#f4eee0" stroke="#ddd1ac" stroke-width="1"><rect x="194" y="192" width="17" height="15" rx="3" transform="rotate(17 194 192)"/><rect x="276" y="155" width="17" height="16" rx="3" transform="rotate(-21 276 155)"/><rect x="292" y="218" width="15" height="15" rx="3" transform="rotate(12 292 218)"/><rect x="205" y="250" width="16" height="16" rx="3" transform="rotate(-13 205 250)"/><rect x="278" y="328" width="16" height="15" rx="3"/></g>
        <g fill="#e1ba74" stroke="#bd9558" stroke-width="1.5"><circle cx="246" cy="244" r="12"/><circle cx="265" cy="264" r="12"/><circle cx="236" cy="277" r="11"/><circle cx="276" cy="238" r="11"/><circle cx="246" cy="303" r="12"/><circle cx="288" cy="279" r="11"/></g>
        <path d="m180 337 96 24" stroke="#faf3d6" stroke-width="9" stroke-linecap="round" fill="none" opacity=".85"/>
        <g fill="#41643a"><ellipse cx="221" cy="223" rx="8" ry="3" transform="rotate(35 221 223)"/><ellipse cx="287" cy="194" rx="7" ry="3" transform="rotate(-25 287 194)"/><ellipse cx="301" cy="353" rx="7" ry="3"/><ellipse cx="180" cy="287" rx="6" ry="3"/></g>
      </symbol>
      <symbol id="chicken" viewBox="0 0 500 500">
        <use href="#bowl"/>
        <g transform="rotate(20 250 252)"><rect x="173" y="220" width="150" height="70" rx="30" fill="#d2a16a" stroke="#ae7b46" stroke-width="3"/><path d="m196 223 3 65m25-69 3 71m25-72 3 74m25-70 3 66" stroke="#f4deae" stroke-width="9"/><path d="m186 239 135 2" stroke="#a47745" stroke-width="2" opacity=".5"/></g>
        <path d="M329 190a34 34 0 0 1 37 42l-37-8z" fill="#efd68a" stroke="#d1b253" stroke-width="3"/>
      </symbol>
      <symbol id="garden" viewBox="0 0 500 500">
        <use href="#bowl"/>
        <g fill="#a85d56" stroke="#813f3d" stroke-width="2"><rect x="218" y="211" width="34" height="31" rx="6" transform="rotate(18 218 211)"/><rect x="262" y="238" width="34" height="33" rx="6" transform="rotate(-14 262 238)"/><rect x="217" y="265" width="34" height="31" rx="6" transform="rotate(-9 217 265)"/></g>
        <g fill="#cb894b" stroke="#ac6b33" stroke-width="2"><path d="m202 316 23 22 33-12-21-24z"/><path d="m273 302 29 13 17-24-25-15z"/></g>
      </symbol>
    </defs>
  </svg>
  <div class="lab-notice">FICTIONAL COMPANY &middot; Internal IIS + SQL lab &middot; Sample meal requests only</div>
  <header>
    <div class="wrap nav">
      <a class="brand" href="#" aria-label="Zava - Meals and Greens home"><svg aria-hidden="true"><use href="#leaf"/></svg><span>Zava<span class="brand-subtitle">Meals and Greens</span></span></a>
      <nav class="links" aria-label="Main navigation"><a href="#menu">Our menu</a><a href="#how">How it works</a><a href="#office">Office lunches</a><a class="button" href="#menu">Find your lunch <span aria-hidden="true">&rarr;</span></a></nav>
    </div>
  </header>
  <main class="wrap">
    <section class="hero" aria-labelledby="hero-title">
      <div>
        <div class="tiny-pill"><span aria-hidden="true"></span>Fresh ideas for your lunch break</div>
        <h1 id="hero-title">Good food.<br><em>Better days.</em></h1>
        <p>Colourful bowls, honest ingredients, and a little more joy in your everyday lunch.</p>
        <div class="hero-actions"><a class="button" href="#menu">Explore the menu <span aria-hidden="true">&rarr;</span></a><a class="text-link" href="#office">Lunch for your team</a></div>
        <div class="small-note">Made with care. Packed fresh. Enjoyed together.</div>
      </div>
      <div class="hero-art">
        <span class="art-caption">a little bowl of sunshine</span>
        <svg class="hero-bowl" viewBox="0 0 500 500" role="img" aria-label="Illustrated Mediterranean bowl with greens, grains, avocado, tomatoes, and chickpeas"><use href="#bowl"/></svg>
        <div class="art-label"><span class="leaf" aria-hidden="true"><svg width="22" height="22"><use href="#leaf"/></svg></span><div><strong>Simple ingredients. Big flavour.</strong><small>Meet your new lunch favourite.</small></div></div>
      </div>
    </section>
    <div class="promises">
      <div class="promise"><svg aria-hidden="true"><use href="#leaf"/></svg>Seasonal ingredients</div>
      <div class="promise"><svg aria-hidden="true"><use href="#leaf"/></svg>Thoughtfully prepared</div>
      <div class="promise"><svg aria-hidden="true"><use href="#leaf"/></svg>Made for busy days</div>
    </div>
    <section class="section" id="menu" aria-labelledby="menu-title">
      <div class="section-head"><div><div class="eyebrow">Something fresh for you</div><h2 id="menu-title">This week's favourites</h2><p>A feel-good lunch starts with a bowl you love.</p></div><div class="filters" role="group" aria-label="Filter meals"><button type="button" class="filter" data-filter="all" aria-pressed="true">All meals</button><button type="button" class="filter" data-filter="plant" aria-pressed="false">Plant-based</button><button type="button" class="filter" data-filter="protein" aria-pressed="false">With chicken</button></div></div>
      <div class="meals">
        <article class="meal" data-category="plant"><div class="meal-picture"><span class="meal-tag">Vegetarian favourite</span><svg viewBox="0 0 500 500" role="img" aria-label="Illustrated Mediterranean bowl"><use href="#bowl"/></svg></div><div class="meal-body"><div class="meal-title"><h3>Mediterranean bowl</h3><span class="price">&euro;9.50</span></div><p class="ingredients">Quinoa, chickpeas, avocado &amp; lemon tahini</p><div class="meal-bottom"><small>Bright, fresh &amp; satisfying</small><button type="button" class="choose" data-meal="Mediterranean bowl">Choose this bowl &rarr;</button></div></div></article>
        <article class="meal" data-category="protein"><div class="meal-picture"><span class="meal-tag">A little extra protein</span><svg viewBox="0 0 500 500" role="img" aria-label="Illustrated lemon herb chicken bowl"><use href="#chicken"/></svg></div><div class="meal-body"><div class="meal-title"><h3>Lemon herb chicken</h3><span class="price">&euro;11.00</span></div><p class="ingredients">Grilled chicken, whole grains &amp; garden greens</p><div class="meal-bottom"><small>Your midday pick-me-up</small><button type="button" class="choose" data-meal="Lemon herb chicken">Choose this bowl &rarr;</button></div></div></article>
        <article class="meal" data-category="plant"><div class="meal-picture"><span class="meal-tag">Veggie-packed</span><svg viewBox="0 0 500 500" role="img" aria-label="Illustrated roasted vegetable bowl"><use href="#garden"/></svg></div><div class="meal-body"><div class="meal-title"><h3>Roasted garden bowl</h3><span class="price">&euro;9.00</span></div><p class="ingredients">Roasted roots, chickpeas &amp; herby grains</p><div class="meal-bottom"><small>Comfort food, made colourful</small><button type="button" class="choose" data-meal="Roasted garden bowl">Choose this bowl &rarr;</button></div></div></article>
      </div>
    </section>
    <section class="how" id="how" aria-label="How it works">
      <div class="how-item"><span class="how-number">01</span><div><strong>Find your favourite</strong><p>Pick a bowl that makes your day.</p></div></div>
      <div class="how-item"><span class="how-number">02</span><div><strong>Tell us your lunch plans</strong><p>One person or the whole team.</p></div></div>
      <div class="how-item"><span class="how-number">03</span><div><strong>Share a lunch idea</strong><p>Send a sample request to the kitchen board.</p></div></div>
    </section>
    <section class="office" id="office" aria-labelledby="office-title">
      <div class="eyebrow">Good lunches bring people together</div><h2 id="office-title">A better lunch for your team.</h2>
      <div class="office-grid">
        <form class="panel" id="RequestForm" runat="server">
          <h3>Plan an office lunch</h3><p>Tell our kitchen what you have in mind.</p>
          <asp:Label runat="server" AssociatedControlID="NoteInput" Text="Your meal request" />
          <asp:TextBox ID="NoteInput" runat="server" ClientIDMode="Static" TextMode="MultiLine" Rows="3" MaxLength="200" aria-describedby="request-help Message" placeholder="For example: 8 Mediterranean bowls for our Friday lunch." />
          <div class="form-meta" id="request-help"><span>1-200 characters. Sample data only; no personal information.</span><span id="count">0 / 200</span></div>
          <asp:Button ID="AddButton" runat="server" Text="Send meal request" OnClick="AddNote" CssClass="button" />
          <asp:Label ID="Message" runat="server" ClientIDMode="Static" CssClass="message" role="status" aria-live="polite" />
        </form>
        <section class="panel" aria-labelledby="board-title">
          <div class="board-head"><h3 id="board-title">The kitchen board</h3><span class="sql-chip">Saved in SQL</span></div><p>Your latest 100 meal requests, newest first.</p>
          <asp:Panel ID="EmptyNotes" runat="server" CssClass="empty"><strong>No meal requests yet</strong>Send a sample request to see it saved here.</asp:Panel>
          <ul class="requests" id="requests"><asp:Repeater ID="Notes" runat="server"><ItemTemplate><li class="request"><span class="request-dot" aria-hidden="true"></span><div class="request-details"><span class="request-text"><%#: Eval("Note") %></span><small>Saved meal request</small></div></li></ItemTemplate></asp:Repeater></ul>
        </section>
      </div>
    </section>
  </main>
  <footer><div class="wrap footer-inner"><span><strong>Zava - Meals and Greens</strong> &middot; A fresh take on everyday lunch.</span><span>Fictional company &middot; Sample menu and prices &middot; Internal HTTP lab</span></div></footer>
  <script>
    const input = document.getElementById('NoteInput');
    function updateCount() { document.getElementById('count').textContent = input.value.length + ' / 200'; }
    input.addEventListener('input', updateCount);
    updateCount();
    document.querySelectorAll('.filter').forEach(button => button.addEventListener('click', () => {
      document.querySelectorAll('.filter').forEach(item => item.setAttribute('aria-pressed', String(item === button)));
      document.querySelectorAll('.meal').forEach(card => { card.hidden = button.dataset.filter !== 'all' && card.dataset.category !== button.dataset.filter; });
    }));
    document.querySelectorAll('.choose').forEach(button => button.addEventListener('click', () => {
      input.value = "I'd like the " + button.dataset.meal + ' for our team lunch.';
      updateCount();
      document.getElementById('office').scrollIntoView({behavior:matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth'});
      input.focus({preventScroll:true});
    }));
  </script>
</body></html>
'@
    Set-Content -LiteralPath "$sitePath\Default.aspx" -Value $app -Encoding UTF8
    New-WebAppPool -Name 'HyperVLabApp' | Out-Null
    Set-ItemProperty 'IIS:\AppPools\HyperVLabApp' -Name managedRuntimeVersion -Value 'v4.0'
    Set-ItemProperty 'IIS:\AppPools\HyperVLabApp' -Name processModel.identityType -Value 'ApplicationPoolIdentity'
    New-Website -Name 'HyperVLabApp' -Port 8080 -PhysicalPath $sitePath -ApplicationPool 'HyperVLabApp' | Out-Null
    New-NetFirewallRule -DisplayName 'Hyper-V Lab Web App' -Direction Inbound -Action Allow `
        -Protocol TCP -LocalPort 8080 -RemoteAddress '172.16.0.0/24' -Profile Domain,Private | Out-Null
    $publicDesktop = [Environment]::GetFolderPath('CommonDesktopDirectory')
    if ([string]::IsNullOrWhiteSpace($publicDesktop)) { throw 'The public desktop path could not be resolved.' }
    $shortcutPath = Join-Path $publicDesktop 'Zava - Meals and Greens.url'
    Set-Content -LiteralPath $shortcutPath -Encoding ASCII -Value @(
        '[InternetShortcut]'
        'URL=http://localhost:8080/'
    )
}

Show-LabProgress -Completed 6 -Total 7 -Message 'Checking the application and SQL connection'
Invoke-Command -VMName $webName -Credential $domainCred -ScriptBlock {
    $uri = 'http://localhost:8080/'
    $response = Invoke-WebRequest -Uri $uri -UseBasicParsing -SessionVariable session
    if ($response.StatusCode -ne 200 -or $response.Content -notmatch 'Zava - Meals and Greens') {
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
    $note = "Zava setup check for meals & greens $([guid]::NewGuid().ToString('N'))"
    $fields.NoteInput = $note
    $fields.AddButton = 'Send meal request'
    $response = Invoke-WebRequest -Uri $uri -Method Post -Body $fields -WebSession $session -UseBasicParsing
    $savedRequest = '<span class="request-text">' + [System.Net.WebUtility]::HtmlEncode($note) + '</span>'
    if ($response.StatusCode -ne 200 -or -not $response.Content.Contains($savedRequest)) {
        throw 'The application could not save and read a test meal request.'
    }
}
$addresses = @(Get-VMNetworkAdapter -VMName $webName | Select-Object -ExpandProperty IPAddresses |
    Where-Object { $_ -match '^172\.16\.0\.' })
if (-not $addresses) { throw "The application is running, but no lab network IPv4 address was reported for $webName." }
$hostResponse = Invoke-WebRequest -Uri "http://$($addresses[0]):8080/" -UseBasicParsing
if ($hostResponse.StatusCode -ne 200 -or $hostResponse.Content -notmatch 'Zava - Meals and Greens') {
    throw 'The application is not reachable from the Hyper-V host.'
}
Show-LabProgress -Completed 7 -Total 7 -Message 'The lab is ready'
Write-Progress -Activity $labActivity -Completed
Write-Host "Done. Open http://$($addresses[0]):8080/ from the Hyper-V host or another lab guest."
