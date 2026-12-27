$ErrorActionPreference = 'Stop'
$type = Add-Type -Path (Join-Path $PSScriptRoot '../launcher/StatusPresentation.cs') -PassThru |
    Where-Object FullName -eq 'LabStudio.StatusPresentation'
$method = $type.GetMethod('Alert', [System.Reflection.BindingFlags]'Static, NonPublic')

$credential = $method.Invoke($null, @('running', '  Last error: The credential is invalid.'))
if ($credential -notlike '*may still be starting*' -or $credential -notlike '*password may be incorrect*' -or
    $credential -notlike '*retrying*' -or $credential -like '*Hyper-V Manager*') {
    throw 'Credential retries were not presented as an uncertain, ongoing condition.'
}
$legacy = 'WARNING: If LAB-SQL01 is waiting for Windows setup or sign-in, open it in Hyper-V Manager. The script will keep trying.'
$warning = $method.Invoke($null, @('running', $legacy))
if ($warning -notlike '*may be waiting for input*' -or $warning -notlike '*retrying*' -or $warning -like '*Hyper-V Manager*') {
    throw 'Legacy setup guidance was not safely summarized.'
}
$failure = 'LAB-SQL01 timed out. Last result: The credential is invalid. Check the guest console for setup prompts and verify the local Administrator password.'
$shown = $method.Invoke($null, @('failed', $failure))
if ($shown -notlike '*Last result: The credential is invalid*' -or $shown -notlike '*cannot resolve guest setup prompts yet*' -or
    $shown -like '*Check the guest console*') { throw 'Terminal failure lost diagnostics or retained external instructions.' }
$other = 'ERROR: Disk access denied at F:\VMS\Disks.'
if ($method.Invoke($null, @('running', $other)) -ne $other) { throw 'Unrecognized errors must remain visible.' }
if ($null -ne $method.Invoke($null, @('running', 'Creating virtual machine.'))) { throw 'Normal progress was incorrectly marked as an alert.' }
Write-Host 'PASS: retry guidance is contextual; terminal and unknown errors retain diagnostics'
