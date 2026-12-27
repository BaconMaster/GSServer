# The same crashes with EQMOD (EQASCOM 2.00w), which talks to the pretend mount over a pair of linked COM ports.
param([string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
$here = Split-Path $MyInvocation.MyCommand.Path
$process = 'eqmod'; $progid = 'EQMOD.Telescope'
. "$here\common.ps1"

$work = "$env:RUNNER_TEMP\eqmod"; New-Item -ItemType Directory -Force $work | Out-Null
curl.exe -sSL -o "$work\com0com.zip" 'https://sourceforge.net/projects/com0com/files/com0com/3.0.0.0/com0com-3.0.0.0-i386-and-x64-signed.zip/download'
curl.exe -sSL -o "$work\eqascom.exe" 'https://sourceforge.net/projects/eq-mod/files/EQASCOM/EQASCOM_V200w_Setup.exe/download'
Expand-Archive "$work\com0com.zip" "$work\com0com"
$setup = Get-ChildItem "$work\com0com" -Recurse -Filter '*x64*.exe' | Select-Object -First 1 -ExpandProperty FullName
# Without this Windows asks whether to trust the driver's publisher, and nobody is there to answer
$cert = (Get-AuthenticodeSignature $setup).SignerCertificate
$store = New-Object System.Security.Cryptography.X509Certificates.X509Store 'TrustedPublisher', 'LocalMachine'
$store.Open('ReadWrite'); $store.Add($cert); $store.Close()
$env:CNC_INSTALL_CNCA0_CNCB0_PORTS = 'YES'; $env:CNC_INSTALL_COMX_COMX_PORTS = 'NO'
$p = Start-Process $setup '/S' -PassThru
if (-not $p.WaitForExit(60000)) { Save-Screen 'com0com'; throw 'com0com installer still open' }
Push-Location 'C:\Program Files (x86)\com0com'
.\setupc.exe change CNCA0 PortName=COM20 | Out-Host
.\setupc.exe change CNCB0 PortName=COM21 | Out-Host
Pop-Location
Start-Sleep 3
Write-Host "Ports: $([System.IO.Ports.SerialPort]::GetPortNames() -join ', ')"
python -m pip install -q pyserial
$p = Start-Process "$work\eqascom.exe" '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -PassThru
if (-not $p.WaitForExit(60000)) { throw 'EQASCOM installer still open' }

$ini = "$env:APPDATA\EQMOD\EQMOD.ini"
function Get-Ini { if (Test-Path $ini) { Get-Content $ini } }
function Set-Ini([hashtable]$values) {
  $lines = @(Get-Ini)
  foreach ($k in $values.Keys) {
    $at = ($lines | Select-String "^$k=" | Select-Object -First 1).LineNumber
    if ($at) { $lines[$at - 1] = "$k=$($values[$k])" } else { $lines = @($lines[0]) + "$k=$($values[$k])" + $lines[1..$lines.Count] }
  }
  Set-Content $ini $lines -Encoding ASCII
}

# The first start writes the settings file
$t = New-Object -ComObject $progid
Start-Sleep 5
Save-Screen 'first-start'
[void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($t)
Start-Sleep 3
Kill-Driver
Write-Host "Settings after the first start ($ini, exists: $(Test-Path $ini)):"
Get-ChildItem "$env:APPDATA\EQMOD" -ErrorAction SilentlyContinue | Out-Host
Get-Ini | Out-Host

function New-Night { Start-Mount '--serial', 'COM21'; Set-Ini @{ Port = 'COM20'; Baud = '9600'; LATITUDE_DEG = '40'; EQPARKSTATUS = '0' } }
Test-Case '0 Connect and slew' {
  New-Night
  Connect-Driver; Set-Zero
  Show-State 'connected at home'
  Save-Screen 'connected'
  if ($t.AtPark) { $t.Unpark(); Start-Sleep 2 }
  Slew-ToHourAngle -2 30
  Show-State 'on target'
  "error $(Get-PointingError)"
}
Get-Ini | Set-Content "$Out\EQMOD.ini"
Get-Ini | Out-Host
Write-Results 'eqmod'
