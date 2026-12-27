[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RequestBase64,
    [Parameter(Mandatory)][string]$OutputPath,
    [Parameter(Mandatory)][switch]$Confirmed
)

$ErrorActionPreference = 'Stop'
$diskRoot = 'F:\VMS\Disks'
$stoppedVMs = [System.Collections.Generic.List[string]]::new()
$removedVMs = [System.Collections.Generic.List[string]]::new()
$removedDisks = [System.Collections.Generic.List[string]]::new()
$mutex = $null
$mutexOwned = $false

function Write-ResetStatus([string]$Status, [string]$Message) {
    $result = @{
        status = $Status
        message = $Message
        stoppedVMs = @($stoppedVMs.ToArray())
        removedVMs = @($removedVMs.ToArray())
        removedDisks = @($removedDisks.ToArray())
    }
    $temporary = "$OutputPath.tmp"
    $json = ConvertTo-Json -InputObject $result -Depth 6
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        try {
            [IO.File]::WriteAllText($temporary, $json, [Text.Encoding]::Unicode)
            if ([IO.File]::Exists($OutputPath)) {
                if ($env:OS -eq 'Windows_NT') { [IO.File]::Replace($temporary, $OutputPath, [NullString]::Value) }
                else { [IO.File]::Move($temporary, $OutputPath, $true) }
            }
            else { [IO.File]::Move($temporary, $OutputPath) }
            return
        }
        catch [IO.IOException] {
            if ($attempt -eq 19) { throw }
            Start-Sleep -Milliseconds 100
        }
    }
}

function Get-ResetDiskPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'A physical or unavailable disk cannot be verified.' }
    $value = $Path.Replace('/', '\')
    if ($value -notmatch '\A[A-Za-z]:\\' -or $value -match '(^|\\)\.{1,2}(\\|$)') {
        throw "Cannot verify a non-canonical disk path: $Path"
    }
    return $value
}

function Assert-ResetTargetPath([string]$Path) {
    $path = Get-ResetDiskPath $Path
    $volume = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='F:'" -ErrorAction Stop)
    if ($volume.Count -ne 1 -or $volume[0].DriveType -ne 3) {
        throw 'F: is not a verified local fixed disk; refusing disk removal.'
    }
    if ($path -notmatch '\AF:\\VMS\\Disks\\[^\\/:*?"<>|]+\.vhdx\z' -or
        $path -match '[ .]\\' -or $path -match '[ .]$') {
        throw "Only VHDX files directly under $diskRoot can be removed: $path"
    }
    foreach ($itemPath in @('F:\', 'F:\VMS', $diskRoot, $path)) {
        $item = Get-Item -LiteralPath $itemPath -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "A link or reparse point cannot be verified: $itemPath"
        }
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Disk is not a file: $path" }
    return $path
}

function Get-ResetInventory {
    $rows = @()
    foreach ($vm in @(Get-VM -ErrorAction Stop)) {
        $drives = @(Get-VMHardDiskDrive -VM $vm -ErrorAction Stop)
        $snapshots = @(Get-VMSnapshot -VM $vm -ErrorAction Stop)
        $snapshotPaths = @()
        foreach ($snapshot in $snapshots) {
            $snapshotPaths += @(Get-VMHardDiskDrive -VMSnapshot $snapshot -ErrorAction Stop | ForEach-Object {
                Get-ResetDiskPath ([string]$_.Path)
            })
        }
        $rows += [pscustomobject]@{
            VM = $vm
            Drives = $drives
            Snapshots = $snapshots
            SnapshotPaths = $snapshotPaths
        }
    }
    return $rows
}

function Get-ResetTreeDisks {
    $queue = [System.Collections.Generic.Queue[string]]::new()
    $queue.Enqueue($diskRoot)
    while ($queue.Count -gt 0) {
        $directory = $queue.Dequeue()
        foreach ($item in @(Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop)) {
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "A link in the disk directory prevents dependency checks: $($item.FullName)"
            }
            if ($item.PSIsContainer) { $queue.Enqueue([string]$item.FullName) }
            elseif ($item.Extension -in @('.vhd', '.vhdx', '.vhds', '.avhd', '.avhdx')) {
                Get-ResetDiskPath ([string]$item.FullName)
            }
        }
    }
}

function Assert-ResetDiskSafety([string[]]$Candidates, [object[]]$Inventory, [string]$OwnerId, [bool]$AfterRemoval) {
    $references = [System.Collections.Generic.List[string]]::new()
    foreach ($row in $Inventory) {
        foreach ($drive in $row.Drives) {
            $path = Get-ResetDiskPath ([string]$drive.Path)
            $references.Add($path)
            if ($path -in $Candidates -and ($AfterRemoval -or [string]$row.VM.Id -ne $OwnerId)) {
                throw "Disk is attached to another VM: $path"
            }
        }
        foreach ($path in $row.SnapshotPaths) {
            $references.Add($path)
            if ($path -in $Candidates) { throw "Disk is used by a checkpoint: $path" }
        }
    }
    foreach ($path in @(Get-ResetTreeDisks)) { $references.Add($path) }
    foreach ($candidate in $Candidates) { $references.Add($candidate) }
    $visited = @{}
    foreach ($start in $references) {
        $path = $start
        $chain = @{}
        while ($path) {
            $path = Get-ResetDiskPath $path
            $key = $path.ToUpperInvariant()
            if ($chain.ContainsKey($key)) { throw "A virtual disk parent chain contains a cycle: $path" }
            if ($visited.ContainsKey($key)) { break }
            $chain[$key] = $true
            $vhd = Get-VHD -Path $path -ErrorAction Stop
            if ($AfterRemoval -and $path -in $Candidates -and $vhd.Attached) {
                throw "Disk is still attached or mounted: $path"
            }
            $parent = [string]$vhd.ParentPath
            if ($parent) {
                $parent = Get-ResetDiskPath $parent
                if ($parent -in $Candidates) { throw "Another virtual disk depends on $parent" }
            }
            $visited[$key] = $true
            $path = $parent
        }
    }
}

function Get-ResetTarget($Request, [object[]]$Inventory) {
    $id = [guid]::Empty
    if (-not [guid]::TryParse([string]$Request.id, [ref]$id) -or $id -eq [guid]::Empty) { throw 'Invalid VM ID.' }
    $matches = @($Inventory | Where-Object { [guid]$_.VM.Id -eq $id })
    if ($matches.Count -ne 1) { throw "Selected VM no longer exists or cannot be identified: $id" }
    $row = $matches[0]
    if ([string]$row.VM.Name -cne [string]$Request.name) { throw "Selected VM name changed: $id" }
    if ($row.Snapshots.Count -gt 0) { throw "VM $($row.VM.Name) has checkpoints; no VMs were removed by this check." }
    if ([string]$row.VM.State -notin @('Running', 'Off')) { throw "VM $($row.VM.Name) is in an unsupported state: $($row.VM.State)" }
    $actual = @($row.Drives | ForEach-Object { Assert-ResetTargetPath ([string]$_.Path) })
    $expected = @($Request.disks | ForEach-Object { Get-ResetDiskPath ([string]$_) })
    if ($actual.Count -ne $expected.Count -or
        ($actual.Count -gt 0 -and (Compare-Object -ReferenceObject $actual -DifferenceObject $expected))) {
        throw "Attached disks changed for $($row.VM.Name). Scan and review again."
    }
    $uniqueDisks = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($path in $actual) {
        if (-not $uniqueDisks.Add($path)) { throw "VM $($row.VM.Name) has a duplicate disk attachment." }
    }
    return [pscustomobject]@{ VM = $row.VM; Disks = $actual }
}

try {
    if (-not $Confirmed) { throw 'Explicit confirmation is required.' }
    $requestJson = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($RequestBase64))
    $requests = @((ConvertFrom-Json -InputObject $requestJson).vms)
    if ($requests.Count -lt 1 -or $requests.Count -gt 20) { throw 'Select between 1 and 20 VMs.' }
    $ids = [Collections.Generic.HashSet[guid]]::new()
    foreach ($request in $requests) {
        $id = [guid]::Empty
        if (-not [guid]::TryParse([string]$request.id, [ref]$id) -or $id -eq [guid]::Empty) { throw 'Invalid VM ID.' }
        if (-not $ids.Add($id)) { throw 'The selection contains duplicate VMs.' }
    }
    $mutexName = if ($env:OS -eq 'Windows_NT') { 'Global\AzureHyperVLab-ScenarioRunner' } else { 'AzureHyperVLab-ScenarioRunner' }
    $mutex = [Threading.Mutex]::new($false, $mutexName)
    try { $mutexOwned = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $mutexOwned = $true }
    if (-not $mutexOwned -or (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Runs\active-run.json'))) {
        throw 'A lab run may be active. Wait for it to finish before removal.'
    }

    Write-ResetStatus 'running' 'Checking selected VMs, disks, checkpoints, and dependencies.'
    $inventory = @(Get-ResetInventory)
    foreach ($request in $requests) {
        $target = Get-ResetTarget $request $inventory
        Assert-ResetDiskSafety $target.Disks $inventory ([string]$target.VM.Id) $false
    }
    foreach ($request in $requests) {
        $inventory = @(Get-ResetInventory)
        $target = Get-ResetTarget $request $inventory
        Assert-ResetDiskSafety $target.Disks $inventory ([string]$target.VM.Id) $false
        if ([string]$target.VM.State -eq 'Running') {
            Write-ResetStatus 'running' "Stopping $($target.VM.Name)."
            Stop-VM -VM $target.VM -TurnOff -Force -ErrorAction Stop
            $stoppedVMs.Add([string]$target.VM.Name)
            Write-ResetStatus 'running' "Stopped $($target.VM.Name); rechecking its configuration."
        }
        $inventory = @(Get-ResetInventory)
        $target = Get-ResetTarget $request $inventory
        if ([string]$target.VM.State -ne 'Off') { throw "VM did not stop: $($target.VM.Name)" }
        Assert-ResetDiskSafety $target.Disks $inventory ([string]$target.VM.Id) $false
        Write-ResetStatus 'running' "Removing VM $($target.VM.Name)."
        Remove-VM -VM $target.VM -Force -ErrorAction Stop
        $removedVMs.Add([string]$target.VM.Name)
        Write-ResetStatus 'running' "VM $($target.VM.Name) removed; checking its disks."
        foreach ($disk in $target.Disks) {
            $disk = Assert-ResetTargetPath $disk
            $inventory = @(Get-ResetInventory)
            Assert-ResetDiskSafety @($disk) $inventory '' $true
            Write-ResetStatus 'running' "Removing disk $disk."
            Remove-Item -LiteralPath $disk -Force -ErrorAction Stop
            $removedDisks.Add($disk)
            Write-ResetStatus 'running' "Removed disk $disk."
        }
    }
    Write-ResetStatus 'completed' 'Selected VM configurations and eligible attached disks were removed.'
}
catch {
    Write-ResetStatus 'failed' $_.Exception.Message
    exit 1
}
finally {
    if ($mutexOwned) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
}
