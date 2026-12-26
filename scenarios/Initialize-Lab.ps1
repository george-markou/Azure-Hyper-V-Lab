<#
.SYNOPSIS
    Downloads the evaluation ISO and prepares the reusable nested guest base disk.
.DESCRIPTION
    Run on the Hyper-V lab host in elevated Windows PowerShell before building AD.
    Existing valid files are reused. No VMs are created and no password is required.
#>
#Requires -RunAsAdministrator
#Requires -Modules Hyper-V, BitsTransfer, Dism
[CmdletBinding()]
param(
    [string]$IsoPath = 'F:\VMS\ISO\WindowsServer2025Eval.iso',
    [ValidatePattern('\.vhdx$')][string]$BaseVhd = 'F:\VMS\Templates\WS2025-Base.vhdx'
)

$ErrorActionPreference = 'Stop'
$labActivity = 'Lab bootstrap'

function Show-LabProgress ([int]$Completed, [string]$Message) {
    $percent = [int][math]::Floor(100.0 * $Completed / 3)
    Write-Progress -Id 1 -Activity $labActivity -Status $Message -PercentComplete $percent
    Write-Host "[$percent%] $Message"
}

function Get-LabIso {
    if (Test-Path -LiteralPath $IsoPath) {
        if ((Get-Item -LiteralPath $IsoPath).Length -eq 0) { throw "The existing ISO at $IsoPath is empty. Inspect it before retrying." }
        Write-Host "Reusing the evaluation ISO at $IsoPath."
        return
    }
    New-Item -Path (Split-Path -Parent $IsoPath) -ItemType Directory -Force | Out-Null
    $partialIso = "$IsoPath.partial"
    if (Test-Path -LiteralPath $partialIso) { Remove-Item -LiteralPath $partialIso -Force }
    $job = $null
    try {
        $job = Start-BitsTransfer -Source 'https://go.microsoft.com/fwlink/?linkid=2293312&clcid=0x409&culture=en-us&country=us' `
            -Destination $partialIso -Asynchronous -DisplayName 'Hyper-V lab evaluation ISO'
        $deadline = (Get-Date).AddHours(2)
        $lastPercent = -1
        while ($job.JobState -ne 'Transferred') {
            if ($job.JobState -in 'Error', 'Cancelled', 'Acknowledged') { throw "Evaluation ISO download failed: $($job.JobState). $($job.ErrorDescription)" }
            if ((Get-Date) -ge $deadline) { throw 'Evaluation ISO download did not finish within two hours. Check internet access and retry Bootstrap.' }
            if ($job.BytesTotal -gt 0) {
                $percent = [int][math]::Floor(100.0 * $job.BytesTransferred / $job.BytesTotal)
                Write-Progress -Id 2 -ParentId 1 -Activity 'Downloading evaluation ISO' -Status "$percent% downloaded" -PercentComplete $percent
                if ($percent -ge $lastPercent + 5) { Write-Host "Evaluation ISO: $percent% downloaded."; $lastPercent = $percent }
            }
            Start-Sleep -Seconds 1
            $job = Get-BitsTransfer -Id $job.JobId
        }
        Complete-BitsTransfer -BitsJob $job
        $job = $null
        if ((Get-Item -LiteralPath $partialIso).Length -eq 0) { throw 'The downloaded evaluation ISO is empty.' }
        Move-Item -LiteralPath $partialIso -Destination $IsoPath
        Write-Progress -Id 2 -Activity 'Downloading evaluation ISO' -Completed
    }
    finally {
        if ($job) { Remove-BitsTransfer -BitsJob $job }
    }
}

function New-BaseVhd {
    Write-Host 'Building the reusable base disk from the ISO. Applying Windows can take several minutes.'
    New-Item -Path (Split-Path -Parent $BaseVhd) -ItemType Directory -Force | Out-Null
    $building = $BaseVhd -replace '\.vhdx$', '.building.vhdx'
    if (Test-Path -LiteralPath $building) {
        if ((Get-VHD -Path $building).Attached) { throw "The incomplete base disk at $building is mounted. Inspect it before retrying." }
        Remove-Item -LiteralPath $building -Force
    }
    $iso = Mount-DiskImage -ImagePath $IsoPath -PassThru
    try {
        $wim = '{0}:\sources\install.wim' -f ($iso | Get-Volume).DriveLetter
        $image = Get-WindowsImage -ImagePath $wim |
            Where-Object ImageName -Like '*Datacenter*Desktop Experience*' | Select-Object -First 1
        if (-not $image) { throw "No Datacenter (Desktop Experience) image found in $wim." }

        # install.wim is already generalized; the base disk is published only after preparation succeeds.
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
            Expand-WindowsImage -ImagePath $wim -Index $image.ImageIndex -ApplyPath "$($os.DriveLetter):\" | Out-Null
            & bcdboot.exe "$($os.DriveLetter):\Windows" /s "$($efi.DriveLetter):" /f UEFI | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "bcdboot failed with exit code $LASTEXITCODE." }
            $efi | Set-Partition -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
        }
        finally { if ($mounted) { Dismount-VHD -Path $building } }
    }
    finally { Dismount-DiskImage -ImagePath $IsoPath | Out-Null }
    Get-VHD -Path $building -ErrorAction Stop | Out-Null
    Set-ItemProperty -LiteralPath $building -Name IsReadOnly -Value $true
    Move-Item -LiteralPath $building -Destination $BaseVhd
}

Show-LabProgress -Completed 0 -Message 'Preparing the evaluation ISO'
Get-LabIso
Show-LabProgress -Completed 1 -Message 'Preparing the reusable Windows Server base disk'
if (Test-Path -LiteralPath $BaseVhd) {
    Write-Host "Reusing the base disk at $BaseVhd."
}
else { New-BaseVhd }
Show-LabProgress -Completed 2 -Message 'Verifying bootstrap files'
if ((Get-Item -LiteralPath $BaseVhd).Length -eq 0 -or -not (Get-Item -LiteralPath $BaseVhd).IsReadOnly) {
    throw "The base disk at $BaseVhd must be non-empty and read-only. Inspect it before building guests."
}
$base = Get-VHD -Path $BaseVhd
if ($base.VhdType -ne 'Dynamic' -or $base.ParentPath -or $base.Attached) {
    throw "The base disk at $BaseVhd must be an unmounted standalone dynamic VHDX."
}
Show-LabProgress -Completed 3 -Message 'Bootstrap complete. You can now build an Active Directory lab.'
Write-Progress -Id 1 -Activity $labActivity -Completed
