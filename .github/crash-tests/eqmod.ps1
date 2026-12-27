# The same crashes with EQMOD (EQASCOM 2.00w), which talks to the pretend mount over a pair of linked COM ports.
param([string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
$here = Split-Path $MyInvocation.MyCommand.Path
Write-Host "Ports before: $([System.IO.Ports.SerialPort]::GetPortNames() -join ', ')"

$work = "$env:RUNNER_TEMP\eqmod"; New-Item -ItemType Directory -Force $work | Out-Null
curl.exe -sSL -o "$work\com0com.zip" 'https://sourceforge.net/projects/com0com/files/com0com/3.0.0.0/com0com-3.0.0.0-i386-and-x64-signed.zip/download'
curl.exe -sSL -o "$work\eqascom.exe" 'https://sourceforge.net/projects/eq-mod/files/EQASCOM/EQASCOM_V200w_Setup.exe/download'
Get-ChildItem $work | Format-Table Name, Length
Expand-Archive "$work\com0com.zip" "$work\com0com"
$setup = Get-ChildItem "$work\com0com" -Recurse -Filter '*x64*.exe' | Select-Object -First 1
Write-Host "com0com: $($setup.FullName) signed by $((Get-AuthenticodeSignature $setup.FullName).SignerCertificate.Subject)"
$env:CNC_INSTALL_CNCA0_CNCB0_PORTS = 'YES'; $env:CNC_INSTALL_COMX_COMX_PORTS = 'NO'; $env:CNC_INSTALL_SKIP_SETUP_PREINSTALL = 'NO'
$p = Start-Process $setup.FullName '/S' -PassThru; if (-not $p.WaitForExit(120000)) { Write-Host 'com0com installer still open' }
Push-Location 'C:\Program Files (x86)\com0com'
.\setupc.exe change CNCA0 PortName=COM20 | Write-Host
.\setupc.exe change CNCB0 PortName=COM21 | Write-Host
.\setupc.exe list | Write-Host
Pop-Location
Write-Host "Ports after: $([System.IO.Ports.SerialPort]::GetPortNames() -join ', ')"
Get-PnpDevice -FriendlyName '*com0com*' -ErrorAction SilentlyContinue | Format-Table Status, Problem, FriendlyName | Out-String | Write-Host

$sig = Get-AuthenticodeSignature "$work\eqascom.exe"; Write-Host "EQASCOM installer: $($sig.Status) $((Get-Item "$work\eqascom.exe").VersionInfo.FileDescription)"
$p = Start-Process "$work\eqascom.exe" '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /S' -PassThru
if (-not $p.WaitForExit(120000)) { Write-Host 'EQASCOM installer still open' }
Get-ChildItem 'C:\Program Files (x86)\Common Files\ASCOM\Telescope' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 40 | Format-Table FullName | Out-String -Width 200 | Write-Host
Get-ChildItem 'Registry::HKEY_CLASSES_ROOT' | Where-Object PSChildName -match 'eqmod' | ForEach-Object { Write-Host $_.PSChildName }
Get-ChildItem "$env:APPDATA" -Directory | Where-Object Name -match 'EQ' | ForEach-Object { Get-ChildItem $_.FullName | ForEach-Object { Write-Host $_.FullName } }
