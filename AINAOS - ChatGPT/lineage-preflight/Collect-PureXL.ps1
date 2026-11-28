[CmdletBinding()]
param(
    [string]$Adb = 'D:\Users\user\Documents\AINAOS\STUFF\TOOLS\platform-tools-latest-windows\platform-tools\adb.exe',
    [string]$Serial = 'FAQCJZGYSGQW6HEA',
    [string]$OutputDirectory = (Join-Path $PSScriptRoot ('phone-audit-' + (Get-Date -Format 'yyyyMMdd-HHmmss')))
)
$ErrorActionPreference = 'Stop'
if (!(Test-Path -LiteralPath $Adb -PathType Leaf)) { throw "ADB not found: $Adb" }
if (Test-Path -LiteralPath $OutputDirectory) { throw 'Choose a new output directory; existing reports are never overwritten.' }
function Invoke-Capture([string[]]$Arguments, [int]$TimeoutSeconds = 25) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $Adb
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($argument in $Arguments) { [void]$info.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $info
    [void]$process.Start()
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if (!$process.WaitForExit($TimeoutSeconds * 1000)) {
        $process.Kill()
        $process.WaitForExit()
        $process.Dispose()
        throw 'ADB command timed out. Check the USB connection and authorization.'
    }
    $result = [pscustomobject]@{ ExitCode=$process.ExitCode; Output=$stdout.GetAwaiter().GetResult(); Error=$stderr.GetAwaiter().GetResult() }
    $process.Dispose()
    return $result
}
$state = Invoke-Capture -Arguments @('-s',$Serial,'get-state')
if ($state.ExitCode -ne 0 -or $state.Output.Trim() -ne 'device') { throw "Phone is not authorized/available: $($state.Error) $($state.Output)" }
$identity = Invoke-Capture -Arguments @('-s',$Serial,'shell','getprop ro.product.device')
if ($identity.ExitCode -ne 0 -or $identity.Output.Trim() -ne 'BLU_PURE_XL') { throw 'Device identity does not match BLU_PURE_XL.' }
[void](New-Item -ItemType Directory -Path $OutputDirectory)
# Only selected public hardware properties: no account data, SMS, IMEI or partition contents.
$checks = [ordered]@{
    'identity' = 'getprop ro.product.model; getprop ro.product.device; getprop ro.board.platform; getprop ro.build.version.release; getprop ro.build.display.id; getprop ro.product.cpu.abilist; uname -a'
    'partition-map' = 'cat /proc/partitions; cat /proc/dumchar_info; cat /proc/partinfo; ls -l /dev/block/platform/mtk-msdc.0/11230000.MSDC0/by-name'
    'mounts' = 'cat /proc/mounts; df /system /data /cache'
    'memory-display' = 'cat /proc/meminfo; wm size; wm density; cat /sys/class/graphics/fb0/virtual_size; cat /sys/class/graphics/fb0/name'
    'kernel-boot' = 'cat /proc/cmdline; ls -l /proc/config.gz; getprop ro.boot.verifiedbootstate; getprop ro.boot.flash.locked; getprop ro.boot.secureboot; getenforce'
    'input-hardware' = 'cat /proc/bus/input/devices'
    'vendor-inventory' = 'ls /system/lib/hw; ls /system/lib64/hw; ls /system/vendor/lib/egl; ls /system/vendor/lib64/egl; ls /system/etc/firmware'
}
$results = @()
foreach ($check in $checks.GetEnumerator()) {
    Write-Host "Reading $($check.Key)..."
    $result = Invoke-Capture -Arguments @('-s',$Serial,'shell',$check.Value)
    $result.Output + "`nSTDERR:`n" + $result.Error | Set-Content -LiteralPath (Join-Path $OutputDirectory ($check.Key+'.txt')) -Encoding utf8
    $results += [pscustomobject]@{Check=$check.Key;ExitCode=$result.ExitCode}
}
$results | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutputDirectory 'command-status.json') -Encoding utf8
@'
Read-only collection complete. Missing files and permission-denied messages are evidence, not a reason to guess values.
No root command, partition write, reboot, unlock, flashing, or backup extraction was performed.
ADB command status reflects the final command in each shell group; also review each report for errors.
This report is not a backup and does not prove bootloader unlock status when properties are blank.
'@ | Set-Content -LiteralPath (Join-Path $OutputDirectory 'README.txt') -Encoding utf8
$zipPath = $OutputDirectory + '.zip'
if (Test-Path -LiteralPath $zipPath) { throw "ZIP already exists: $zipPath" }
Compress-Archive -LiteralPath $OutputDirectory -DestinationPath $zipPath
Write-Host "Audit ready: $zipPath"
