[CmdletBinding()]
param(
 [string]$Adb='D:\Users\user\Documents\AINAOS\STUFF\TOOLS\platform-tools-latest-windows\platform-tools\adb.exe',
 [string]$Serial='FAQCJZGYSGQW6HEA',
 [string]$OutputDirectory=(Join-Path $PSScriptRoot ('private\graphics-'+(Get-Date -Format yyyyMMdd-HHmmss)))
)
$ErrorActionPreference='Stop'
if(!(Test-Path -LiteralPath $Adb)){throw 'ADB executable not found'}
$model=(& $Adb -s $Serial shell getprop ro.product.device) -join ''
if($LASTEXITCODE -ne 0 -or $model.Trim() -ne 'BLU_PURE_XL'){throw 'Expected authorized BLU_PURE_XL'}
$build=(& $Adb -s $Serial shell getprop ro.build.display.id) -join ''
if($LASTEXITCODE -ne 0 -or $build.Trim() -ne 'BLU_P0010UU_V19_GENERIC'){throw 'Expected verified V19 firmware'}
if(Test-Path -LiteralPath $OutputDirectory){throw 'Output already exists; choose a new directory'}
[void](New-Item -ItemType Directory -Path $OutputDirectory)
# Read software libraries only, never calibration partitions or user data.
# Both lib directories are needed to resolve transitive DT_NEEDED dependencies.
$paths=@('system/lib','system/lib64','system/vendor','system/build.prop')
$status=@()
foreach($relative in $paths){
 $destination=Join-Path $OutputDirectory $relative
 [void](New-Item -ItemType Directory -Path (Split-Path $destination) -Force)
 Write-Host "Copying /$relative ..."
 & $Adb -s $Serial pull "/$relative" $destination
 $status += [pscustomobject]@{Path="/$relative";ExitCode=$LASTEXITCODE}
}
$status | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutputDirectory 'pull-status.json') -Encoding utf8
$manifest=Get-ChildItem -LiteralPath $OutputDirectory -Recurse -File | Where-Object {$_.Name -ne 'sha256.csv'} | ForEach-Object {
 [pscustomobject]@{Path=[IO.Path]::GetRelativePath($OutputDirectory,$_.FullName);Bytes=$_.Length;SHA256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash}
}
$manifest | Export-Csv -LiteralPath (Join-Path $OutputDirectory 'sha256.csv') -NoTypeInformation
Write-Host "Saved to: $OutputDirectory"
if($status.ExitCode | Where-Object {$_ -ne 0}){Write-Warning 'Some pulls failed. Keep this directory and report the errors.'}
Write-Host 'Keep these proprietary files local; do not commit them or upload them publicly.'
