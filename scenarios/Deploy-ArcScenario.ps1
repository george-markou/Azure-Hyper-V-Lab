<#
.SYNOPSIS
    Connects nested lab VMs to Azure Arc, and optionally monitors them.
.DESCRIPTION
    Run it on the lab host in an elevated Windows PowerShell session, after
    Deploy-ADScenario.ps1 or with your own Windows Server guests.
    You sign in to Azure on the host. Each guest gets a short-lived access token
    to connect with, so no Azure password or secret is stored in the guests.
    The Arc servers are placed in the lab host's own resource group and region, unless
    you use -ResourceGroup or -Location. Deleting that group also deletes the Arc servers.
    The approach follows Microsoft's Azure Arc Jumpstart ArcBox.
.EXAMPLE
    .\Deploy-ArcScenario.ps1
    Connects every guest whose name begins LAB-. All matching guests must be running.
    Use -VmPrefix for another prefix or -VMName to select explicit guests.
.EXAMPLE
    .\Deploy-ArcScenario.ps1 -EnableMonitoring
    Also collects the 10 default OpenTelemetry metrics, which are free to ingest.
.EXAMPLE
    .\Deploy-ArcScenario.ps1 -UseManagedIdentity
    Uses the lab host's managed identity, so there is no Azure sign-in. The identity needs
    Azure Connected Machine Resource Administrator and Monitoring Contributor on the resource group.
.EXAMPLE
    .\Deploy-ArcScenario.ps1 -Remove
    Disconnects the guests and deletes what this script created in Azure.
#>
#Requires -RunAsAdministrator
#Requires -Modules Hyper-V, Az.Accounts
[CmdletBinding()]
param(
    [string[]]$VMName,
    [Parameter(Mandatory, HelpMessage = 'Local Administrator password of the guests')][securestring]$Password,
    [string]$ResourceGroup,
    [string]$Location,
    [string]$SubscriptionId,
    [string]$TenantId,
    [switch]$UseDeviceCode,
    [switch]$UseManagedIdentity,
    [switch]$EnableMonitoring,
    [switch]$Remove,
    [switch]$Force,
    [ValidatePattern('\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,7}[a-zA-Z0-9])?\z')][string]$VmPrefix = 'LAB'
)

$ErrorActionPreference = 'Stop'
$VmPrefix = $VmPrefix.ToUpperInvariant()
$tagName = 'Project'
$tagValue = 'Azure-Hyper-V-Lab'
$ownerTag = 'LabHostId'
$workspaceName = 'amw-hypervlab'
$associationName = 'hypervlab-otel'
$machineApi = '2024-07-10'
$dcrApi = '2024-03-11'
$associationApi = '2022-06-01'
$workspaceApi = '2023-04-03'

### Helpers ###
function Show-LabProgress ([int]$Completed, [string]$Message) {
    if ($Remove) { return }
    $total = if ($EnableMonitoring) { 5 } else { 4 }
    Write-Progress -Activity 'Azure Arc lab' -Status "$Message ($Completed of $total stages complete)" `
        -PercentComplete ([int][math]::Floor(100.0 * $Completed / $total))
}

function Invoke-Arm ([string]$Method, [string]$Path, $Body, [int[]]$Allow = @()) {
    $request = @{ Method = $Method; Path = $Path }
    if ($Body) { $request.Payload = ConvertTo-Json -InputObject $Body -Depth 20 }
    $response = Invoke-AzRestMethod @request
    $content = $null
    if ($response.Content) {
        try { $content = $response.Content | ConvertFrom-Json }
        catch {
            if ($response.StatusCode -lt 400) { throw "Azure returned invalid JSON for $Method $($Path.Split('?')[0])." }
        }
    }
    if ($response.StatusCode -ge 400 -and $Allow -notcontains $response.StatusCode) {
        $message = if ($content.error.message) { $content.error.message } else { $response.Content }
        throw "Azure returned $($response.StatusCode) for $Method $($Path.Split('?')[0]): $message"
    }
    [pscustomobject]@{ Status = [int]$response.StatusCode; Body = $content }
}

function Assert-ScenarioOwned ($Resource, [string]$Description) {
    if ($Resource.tags.$tagName -ne $tagValue -or $Resource.tags.$ownerTag -ne $hostId) {
        throw "$Description is not owned by this lab host. It will not be changed or deleted."
    }
}

function Get-ArmList ([string]$Path) {
    do {
        $response = Invoke-Arm GET $Path
        $response.Body.value
        $next = $response.Body.nextLink
        if ($next) {
            $uri = [Uri]$next
            if ($uri.Scheme -ne 'https' -or $uri.Host -ne 'management.azure.com') {
                throw 'Azure returned an unexpected continuation URL.'
            }
            $Path = $uri.PathAndQuery
        }
    } while ($next)
}

function Wait-Until ([string]$What, [scriptblock]$Test, [int]$Minutes = 15) {
    $started = Get-Date
    $nextUpdate = $started.AddMinutes(1)
    while ((Get-Date) -lt $started.AddMinutes($Minutes)) {
        if (& $Test) { return }
        if ((Get-Date) -ge $nextUpdate) {
            Write-Host ('  Waiting for {0}: {1:n0} of max {2} min' -f $What, ((Get-Date) - $started).TotalMinutes, $Minutes)
            $nextUpdate = (Get-Date).AddMinutes(1)
        }
        Start-Sleep -Seconds 10
    }
    throw "Timed out after $Minutes minutes waiting for $What."
}

function Test-Provisioned ([string]$Path) {
    $body = (Invoke-Arm GET $Path).Body
    $state = $body.properties.provisioningState
    if ($state -in 'Failed', 'Canceled') {
        $detail = $body.properties.instanceView.status.message
        throw "Azure reports '$state' for $($Path.Split('?')[0]). $detail"
    }
    $state -eq 'Succeeded'
}

function Get-ArmToken {
    $token = (Get-AzAccessToken).Token
    # Az 14 and later return a SecureString, older versions return plain text
    if ($token -is [securestring]) { return (New-Object System.Net.NetworkCredential('', $token)).Password }
    $token
}

function Get-GuestCredential ([string]$Name) {
    $lastError = $null
    foreach ($user in "$Name\Administrator", 'Administrator') {
        $candidate = New-Object System.Management.Automation.PSCredential ($user, $Password)
        try {
            Invoke-Command -VMName $Name -Credential $candidate -ScriptBlock { $true } -ErrorAction Stop | Out-Null
            return $candidate
        }
        catch { $lastError = $_.Exception.Message }
    }
    throw "Cannot sign in to $Name as its local Administrator: $lastError"
}

function Get-MachinePath ([string]$Name) { "$groupPath/providers/Microsoft.HybridCompute/machines/$Name" }

function Get-AgentState ([string]$Name, [pscredential]$Credential) {
    # Returns nothing when the agent is not installed or not connected
    Invoke-Command -VMName $Name -Credential $Credential -ScriptBlock {
        $exe = "$env:ProgramFiles\AzureConnectedMachineAgent\azcmagent.exe"
        if (-not (Test-Path $exe)) { return }
        $ErrorActionPreference = 'Continue'
        $output = & $exe show -j 2>$null | Out-String
        if ($LASTEXITCODE -ne 0) { throw "Could not read the Azure Connected Machine agent state on $env:COMPUTERNAME." }
        try { $state = $output | ConvertFrom-Json -ErrorAction Stop }
        catch { throw "The Azure Connected Machine agent returned invalid state on $env:COMPUTERNAME." }
        if ($state.resourceName -and $state.status -ne 'Disconnected') {
            [pscustomobject]@{ Status = $state.status; ResourceName = $state.resourceName; ResourceGroup = $state.resourceGroup; SubscriptionId = $state.subscriptionId }
        }
    }
}

function Get-HostInfo {
    # The lab host is an Azure VM, so it can look up its own subscription, group and region
    try {
        Invoke-RestMethod -Uri 'http://169.254.169.254/metadata/instance/compute?api-version=2021-02-01' -Headers @{ Metadata = 'true' } -TimeoutSec 10
    }
    catch { $null }
}

function Get-SubscriptionTenant ([string]$Id) {
    # An unauthenticated request to a subscription is refused with the name of its tenant
    try {
        Add-Type -AssemblyName System.Net.Http
        $client = New-Object System.Net.Http.HttpClient
        $reply = $client.GetAsync("https://management.azure.com/subscriptions/${Id}?api-version=2021-04-01").GetAwaiter().GetResult()
        if ("$($reply.Headers.WwwAuthenticate)" -match 'authorization_uri="?[^",\s]*?/([0-9a-fA-F-]{36})') { $matches[1] }
    }
    catch { $null }
}

### Sign in to Azure ###
$hostInfo = Get-HostInfo
if (-not $hostInfo -or -not $hostInfo.vmId) {
    throw 'Could not identify this Azure lab host. Azure Instance Metadata Service must be available to protect resources belonging to other hosts.'
}
$hostId = [string]$hostInfo.vmId
$scenarioTags = @{ $tagName = $tagValue; $ownerTag = $hostId }
if (-not $SubscriptionId -or -not $ResourceGroup -or -not $Location) {
    if (-not $SubscriptionId) { $SubscriptionId = $hostInfo.subscriptionId }
    if (-not $ResourceGroup) {
        if ($SubscriptionId -ne $hostInfo.subscriptionId) { throw 'Use -ResourceGroup as well when you choose another subscription.' }
        $ResourceGroup = $hostInfo.resourceGroupName
    }
    if (-not $Location) { $Location = $hostInfo.location }
}
$dcrName = "MSVMOtel-$Location-hypervlab"
if (-not $TenantId -and -not $UseManagedIdentity) {
    $TenantId = Get-SubscriptionTenant $SubscriptionId
    if (-not $TenantId) { throw 'Could not determine the subscription tenant. Run again with -TenantId.' }
}

Show-LabProgress -Completed 0 -Message 'Checking Azure access'
$context = Get-AzContext
$usable = $context -and $context.Subscription.Id -eq $SubscriptionId -and (-not $TenantId -or $context.Tenant.Id -eq $TenantId)
$usable = $usable -and (($context.Account.Type -eq 'ManagedService') -eq [bool]$UseManagedIdentity)
if ($usable) { try { Get-AzAccessToken | Out-Null } catch { $usable = $false } }
if (-not $usable -and $UseManagedIdentity) {
    Write-Host "Signing in with this host's managed identity..."
    try { Connect-AzAccount -Identity -Subscription $SubscriptionId -Scope Process | Out-Null }
    catch { throw "The managed identity sign-in failed. Check that the identity is turned on for this VM and has a role on $ResourceGroup. New roles can take several minutes to work. $($_.Exception.Message)" }
    $context = Get-AzContext
}
elseif (-not $usable) {
    Write-Host 'Sign in to Azure...'
    # Naming the tenant avoids sign-in failures in every other tenant the account belongs to
    $login = @{ Subscription = $SubscriptionId; Scope = 'Process' }
    if ($TenantId) { $login.Tenant = $TenantId }
    if ($UseDeviceCode) { $login.UseDeviceAuthentication = $true }
    Connect-AzAccount @login | Out-Null
    $context = Get-AzContext
}
if ($context.Subscription.Id -ne $SubscriptionId) {
    throw "This account cannot use subscription $SubscriptionId$(if ($TenantId) { " in tenant $TenantId" }). Sign in with another account, or use -SubscriptionId and -TenantId."
}
if ($TenantId -and $context.Tenant.Id -ne $TenantId) {
    throw "This account is signed in to a different tenant than $TenantId."
}
$TenantId = $context.Tenant.Id
$groupPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup"
$workspacePath = "$groupPath/providers/Microsoft.Monitor/accounts/$workspaceName"
$dcrPath = "$groupPath/providers/Microsoft.Insights/dataCollectionRules/$dcrName"

Write-Host "Account:        $($context.Account.Id)"
Write-Host "Subscription:   $($context.Subscription.Name) ($SubscriptionId)"
Write-Host "Resource group: $ResourceGroup ($Location)"

### Remove ###
if ($Remove) {
    $machines = @(Get-ArmList "$groupPath/providers/Microsoft.HybridCompute/machines?api-version=$machineApi" |
        Where-Object { $_.tags.$tagName -eq $tagValue -and $_.tags.$ownerTag -eq $hostId })
    if ($VMName) { $machines = @($machines | Where-Object { $VMName -contains $_.name }) }
    elseif ($PSBoundParameters.ContainsKey('VmPrefix')) {
        $environmentPattern = '^' + [regex]::Escape($VmPrefix) + '-(?:DC|SRV|WEB|SQL)[0-9]+$'
        $machines = @($machines | Where-Object { $_.name -match $environmentPattern })
        $VMName = @($machines | Select-Object -ExpandProperty name)
        if (-not $VMName) {
            Write-Host "No owned Arc servers were found for $VmPrefix. Shared monitoring resources were kept."
            return
        }
    }
    Write-Host "Servers to disconnect: $(if ($machines) { $machines.name -join ', ' } else { 'none' })"
    if ($VMName) { Write-Host 'Shared monitoring resources will be kept.' }
    else { Write-Host "Also deletes, if present: $workspaceName, $dcrName" }
    Write-Host 'Disconnecting a server also removes its Azure Arc resource and associated settings.'
    if (-not $Force -and (Read-Host 'Type yes to continue') -ne 'yes') { Write-Host 'Stopped. Nothing was changed.'; return }

    if (-not $VMName) {
        foreach ($resource in @(@{ Path = "${dcrPath}?api-version=$dcrApi"; Name = $dcrName }, @{ Path = "${workspacePath}?api-version=$workspaceApi"; Name = $workspaceName })) {
            $existing = Invoke-Arm GET $resource.Path -Allow 404
            if ($existing.Status -ne 404) { Assert-ScenarioOwned $existing.Body $resource.Name }
        }
    }

    foreach ($machine in $machines) {
        $name = $machine.name
        $path = Get-MachinePath $name
        Assert-ScenarioOwned $machine $name
        $guest = Get-VM | Where-Object { $_.Name -eq $name -and $_.State -eq 'Running' }
        if (-not $guest) { throw "$name must be running on this host to disconnect it safely." }
        foreach ($extension in @(Get-ArmList "$path/extensions?api-version=$machineApi")) {
            Assert-ScenarioOwned $extension "Extension $($extension.name) on $name"
        }
        foreach ($association in @(Get-ArmList "$path/providers/Microsoft.Insights/dataCollectionRuleAssociations?api-version=$associationApi")) {
            if ($association.name -ne $associationName -or $association.properties.dataCollectionRuleId -ne $dcrPath) {
                throw "An unrelated data collection association exists on $name. It will not be disconnected."
            }
        }
        Get-GuestCredential $name | Out-Null
    }

    foreach ($machine in $machines) {
        $name = $machine.name
        $path = Get-MachinePath $name
        Write-Host "Removing $name..."
        Assert-ScenarioOwned $machine $name
        $association = "$path/providers/Microsoft.Insights/dataCollectionRuleAssociations/${associationName}?api-version=$associationApi"
        $existingAssociation = Invoke-Arm GET $association -Allow 404
        if ($existingAssociation.Status -ne 404 -and $existingAssociation.Body.properties.dataCollectionRuleId -ne $dcrPath) {
            throw "Association $associationName on $name points to another rule and will not be removed."
        }
        $extension = "$path/extensions/AzureMonitorWindowsAgent?api-version=$machineApi"
        $existingExtension = Invoke-Arm GET $extension -Allow 404
        if ($existingExtension.Status -ne 404) { Assert-ScenarioOwned $existingExtension.Body "Azure Monitor Agent on $name" }
        Invoke-Arm DELETE $association -Allow 404 | Out-Null

        $guest = Get-VM | Where-Object { $_.Name -eq $name -and $_.State -eq 'Running' }
        if ($guest) {
            $credential = Get-GuestCredential $name
            if ($existingExtension.Status -ne 404) {
                Write-Host '  Removing the Azure Monitor Agent...'
                Invoke-Arm DELETE $extension -Allow 404 | Out-Null
                Wait-Until "the agent to be removed from $name" { (Invoke-Arm GET $extension -Allow 404).Status -eq 404 }
            }
            $token = Get-ArmToken
            Invoke-Command -VMName $name -Credential $credential -ScriptBlock {
                $ErrorActionPreference = 'Continue'
                $output = & "$env:ProgramFiles\AzureConnectedMachineAgent\azcmagent.exe" disconnect --access-token $using:token 2>&1 | Out-String
                if ($LASTEXITCODE -ne 0) { throw "Disconnect failed with exit code $LASTEXITCODE. Check the Azure Connected Machine agent logs." }
            }
        }
        else { throw "$name stopped before it could be disconnected." }
    }
    if (-not $VMName) {
        Invoke-Arm DELETE "${dcrPath}?api-version=$dcrApi" -Allow 404 | Out-Null
        Invoke-Arm DELETE "${workspacePath}?api-version=$workspaceApi" -Allow 404 | Out-Null
    }
    Write-Host "Done. The resource group $ResourceGroup and everything else in it were kept."
    return
}

### 1. Choose and check the guests ###
Show-LabProgress -Completed 1 -Message 'Reviewing and checking the selected guests'
if (-not $VMName) {
    $prefixPattern = '^' + [regex]::Escape($VmPrefix) + '-.+'
    $guests = @(Get-VM | Where-Object { $_.Name -match $prefixPattern } | Sort-Object Name)
    if (-not $guests) { throw "No VMs named $VmPrefix-* were found. Check the prefix or use -VMName." }
    $VMName = @($guests | Select-Object -ExpandProperty Name)
    $notRunning = @($guests | Where-Object { $_.State -ne 'Running' } | Select-Object -ExpandProperty Name)
    if ($notRunning) { throw "All VMs matching $VmPrefix-* must be running. Start or resume: $($notRunning -join ', ')." }
}
Write-Host "Servers:        $($VMName -join ', ')"
Write-Host "Monitoring:     $(if ($EnableMonitoring) { 'default OpenTelemetry metrics' } else { 'off' })"
if (-not $Force -and (Read-Host 'Type yes to continue') -ne 'yes') { Write-Host 'Stopped. Nothing was changed.'; return }

$credentials = @{}
foreach ($name in $VMName) {
    Write-Host "Checking $name..."
    $credentials[$name] = Get-GuestCredential $name
    Invoke-Command -VMName $name -Credential $credentials[$name] -ScriptBlock {
        foreach ($address in 'management.azure.com', 'login.microsoftonline.com', 'gbl.his.arc.azure.com') {
            $client = New-Object System.Net.Sockets.TcpClient
            try { $client.Connect($address, 443) }
            catch { throw "$env:COMPUTERNAME cannot reach $address on port 443. Check its DNS and internet access. $($_.Exception.Message)" }
            finally { $client.Close() }
        }
    }
}

### 2. Prepare Azure ###
$providers = @('Microsoft.HybridCompute', 'Microsoft.GuestConfiguration', 'Microsoft.HybridConnectivity')
if ($EnableMonitoring) { $providers += 'Microsoft.Monitor', 'Microsoft.Insights' }
foreach ($provider in $providers) {
    $providerPath = "/subscriptions/$SubscriptionId/providers/$provider"
    # An identity with a role on one resource group cannot read or register providers
    $registration = Invoke-Arm GET "${providerPath}?api-version=2021-04-01" -Allow $(if ($UseManagedIdentity) { 403 } else { @() })
    if ($registration.Status -eq 403) {
        Write-Host "Cannot check $provider with this identity. It must already be registered."
        continue
    }
    if ($registration.Body.registrationState -eq 'Registered') { continue }
    Write-Host "Registering $provider..."
    if ((Invoke-Arm POST "$providerPath/register?api-version=2021-04-01" -Allow 403).Status -eq 403) {
        throw "$($context.Account.Id) is not allowed to register $provider. Ask someone with Contributor on the subscription to run: az provider register --namespace $provider"
    }
    Wait-Until "$provider to register" { (Invoke-Arm GET "${providerPath}?api-version=2021-04-01").Body.registrationState -eq 'Registered' }
}
$group = Invoke-Arm GET "${groupPath}?api-version=2021-04-01" -Allow 403, 404
if ($group.Status -eq 403) {
    throw "$($context.Account.Id) has no access to the resource group $ResourceGroup. Give it Azure Connected Machine Resource Administrator and Monitoring Contributor on that group. New roles can take up to 10 minutes to work."
}
if ($group.Status -eq 404) {
    Write-Host "Creating resource group $ResourceGroup..."
    $created = Invoke-Arm PUT "${groupPath}?api-version=2021-04-01" @{ location = $Location; tags = @{ $tagName = $tagValue } } -Allow 403
    if ($created.Status -eq 403) {
        throw "The resource group $ResourceGroup does not exist, and $($context.Account.Id) is not allowed to create it. Create it first and give this account access to it."
    }
}

### 3. Connect the guests ###
Show-LabProgress -Completed 2 -Message 'Connecting guests to Azure Arc'
foreach ($name in $VMName) {
    $state = Get-AgentState $name $credentials[$name]
    if ($state) {
        if ($state.ResourceName -ne $name -or $state.ResourceGroup -ne $ResourceGroup -or $state.SubscriptionId -ne $SubscriptionId) {
            throw "$name is already connected to Arc as $($state.ResourceName) in $($state.ResourceGroup), subscription $($state.SubscriptionId). Disconnect it there first."
        }
        $existing = Invoke-Arm GET "$(Get-MachinePath $name)?api-version=$machineApi"
        Assert-ScenarioOwned $existing.Body $name
        Write-Host "$name is already connected."
        continue
    }

    # A disconnected record may still belong to another guest or have associated resources.
    $machinePath = "$(Get-MachinePath $name)?api-version=$machineApi"
    $old = Invoke-Arm GET $machinePath -Allow 404
    if ($old.Status -ne 404) {
        throw "An Arc server called $name already exists in $ResourceGroup, but this VM is not connected to it. Verify the record and its associated resources, remove it manually if appropriate, and run this again."
    }

    Write-Host "Installing the Arc agent on $name..."
    Invoke-Command -VMName $name -Credential $credentials[$name] -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        $ProgressPreference = 'SilentlyContinue'
        if (Test-Path "$env:ProgramFiles\AzureConnectedMachineAgent\azcmagent.exe") { return }
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $msi = "$env:TEMP\AzureConnectedMachineAgent.msi"
        $log = "$env:TEMP\AzureConnectedMachineAgent.log"
        Invoke-WebRequest -Uri 'https://aka.ms/AzureConnectedMachineAgent' -OutFile $msi -UseBasicParsing
        $signature = Get-AuthenticodeSignature $msi
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') { throw 'The downloaded agent is not signed by Microsoft.' }
        $install = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart /l*v `"$log`"" -Wait -PassThru
        if ($install.ExitCode -notin 0, 3010) { throw "Agent setup failed with exit code $($install.ExitCode). See $log on $env:COMPUTERNAME." }
        Remove-Item $msi
    }

    Write-Host "Connecting $name to Azure Arc..."
    $token = Get-ArmToken
    Invoke-Command -VMName $name -Credential $credentials[$name] -ScriptBlock {
        $ErrorActionPreference = 'Continue'
        $connect = @(
            'connect', '--access-token', $using:token, '--subscription-id', $using:SubscriptionId, '--tenant-id', $using:TenantId,
            '--resource-group', $using:ResourceGroup, '--location', $using:Location, '--resource-name', $using:name,
            '--cloud', 'AzureCloud', '--tags', "$using:tagName=$using:tagValue,$using:ownerTag=$using:hostId"
        )
        $output = & "$env:ProgramFiles\AzureConnectedMachineAgent\azcmagent.exe" @connect 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) { throw "azcmagent connect failed with exit code $LASTEXITCODE. Check the Azure Connected Machine agent logs." }
    }
}

### 4. Monitoring ###
if ($EnableMonitoring) {
    Show-LabProgress -Completed 3 -Message 'Configuring monitoring'
    Write-Host 'Creating the Azure Monitor workspace and collection rule...'
    $workspace = Invoke-Arm GET "${workspacePath}?api-version=$workspaceApi" -Allow 404
    if ($workspace.Status -eq 404) {
        Invoke-Arm PUT "${workspacePath}?api-version=$workspaceApi" @{ location = $Location; tags = $scenarioTags } | Out-Null
    }
    else { Assert-ScenarioOwned $workspace.Body $workspaceName }
    Wait-Until 'the Azure Monitor workspace' { Test-Provisioned "${workspacePath}?api-version=$workspaceApi" }

    $existingRule = Invoke-Arm GET "${dcrPath}?api-version=$dcrApi" -Allow 404
    if ($existingRule.Status -ne 404) { Assert-ScenarioOwned $existingRule.Body $dcrName }

    # Only these 10 metrics are free. Adding others is charged.
    $rule = @{
        location   = $Location
        tags       = $scenarioTags
        properties = @{
            dataSources  = @{
                performanceCountersOTel = @(@{
                        name                       = 'OtelDataSource'
                        streams                    = @('Microsoft-OtelPerfMetrics')
                        samplingFrequencyInSeconds = 60
                        counterSpecifiers          = @(
                            'system.uptime', 'system.cpu.time', 'system.memory.usage', 'system.network.io', 'system.network.dropped',
                            'system.network.errors', 'system.disk.io', 'system.disk.operations', 'system.disk.operation_time', 'system.filesystem.usage'
                        )
                    })
            }
            destinations = @{ monitoringAccounts = @(@{ name = 'MonitoringAccountDestination'; accountResourceId = $workspacePath }) }
            dataFlows    = @(@{ streams = @('Microsoft-OtelPerfMetrics'); destinations = @('MonitoringAccountDestination') })
        }
    }
    Invoke-Arm PUT "${dcrPath}?api-version=$dcrApi" $rule | Out-Null

    foreach ($name in $VMName) {
        Write-Host "Adding the Azure Monitor Agent to $name..."
        $extensionPath = "$(Get-MachinePath $name)/extensions/AzureMonitorWindowsAgent?api-version=$machineApi"
        $existingExtension = Invoke-Arm GET $extensionPath -Allow 404
        if ($existingExtension.Status -ne 404) { Assert-ScenarioOwned $existingExtension.Body "Azure Monitor Agent on $name" }
        $associationPath = "$(Get-MachinePath $name)/providers/Microsoft.Insights/dataCollectionRuleAssociations/${associationName}?api-version=$associationApi"
        $existingAssociation = Invoke-Arm GET $associationPath -Allow 404
        if ($existingAssociation.Status -ne 404 -and $existingAssociation.Body.properties.dataCollectionRuleId -ne $dcrPath) {
            throw "Association $associationName on $name points to another rule and will not be overwritten."
        }
        Invoke-Arm PUT $extensionPath @{
            location   = $Location
            tags       = $scenarioTags
            properties = @{ publisher = 'Microsoft.Azure.Monitor'; type = 'AzureMonitorWindowsAgent'; autoUpgradeMinorVersion = $true; enableAutomaticUpgrade = $true }
        } | Out-Null
        Invoke-Arm PUT $associationPath @{
            properties = @{ dataCollectionRuleId = $dcrPath }
        } | Out-Null
    }
    foreach ($name in $VMName) {
        $extensionPath = "$(Get-MachinePath $name)/extensions/AzureMonitorWindowsAgent?api-version=$machineApi"
        Wait-Until "the Azure Monitor Agent on $name" { Test-Provisioned $extensionPath } 30
    }
}

### 5. Check the result in Azure ###
Show-LabProgress -Completed $(if ($EnableMonitoring) { 4 } else { 3 }) -Message 'Verifying Azure connections'
$result = foreach ($name in $VMName) {
    $machinePath = "$(Get-MachinePath $name)?api-version=$machineApi"
    Wait-Until "$name to show as Connected" { (Invoke-Arm GET $machinePath).Body.properties.status -eq 'Connected' }
    $properties = (Invoke-Arm GET $machinePath).Body.properties
    [pscustomobject]@{ Server = $name; Status = $properties.status; Agent = $properties.agentVersion; OS = $properties.osSku }
}
$result | Format-Table -AutoSize | Out-String -Width 120 | Write-Host
Write-Host "Done. In the portal: Azure Arc > Machines, or https://portal.azure.com/#@$TenantId/resource$groupPath"
if ($EnableMonitoring) { Write-Host "Metrics can take several minutes to appear in the Azure Monitor workspace $workspaceName." }
Write-Host 'Before you delete these VMs, run this script with -Remove.'
Show-LabProgress -Completed $(if ($EnableMonitoring) { 5 } else { 4 }) -Message 'Azure connections verified'
Write-Progress -Activity 'Azure Arc lab' -Completed
