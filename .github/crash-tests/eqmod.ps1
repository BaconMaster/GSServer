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
[void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($t)
Start-Sleep 3
Kill-Driver
function Get-Value([string]$name) { (Get-Ini | Select-String "^$name=(.*)$" | Select-Object -First 1).Matches[0].Groups[1].Value }
Write-Host "Limits out of the box: LIMIT_ENABLE $(Get-Value LIMIT_ENABLE), $((8388608 - (Get-Value RA_LIMIT_EAST)) * 360 / 9216000) degrees east and $(((Get-Value RA_LIMIT_WEST) - 8388608) * 360 / 9216000) west of home"

# EQMOD starts with its first client
function New-Night([hashtable]$settings = @{}) {
  Start-Mount '--serial', 'COM21'
  $all = @{ Port = 'COM20'; Baud = '9600'; LATITUDE_DEG = '40'; EQPARKSTATUS = '0'; LIMIT_ENABLE = '1' }
  foreach ($k in $settings.Keys) { $all[$k] = $settings[$k] }
  Set-Ini $all
}
function Start-Night([hashtable]$settings = @{}, [double]$ha = -2) {
  New-Night $settings; Connect-Driver; Set-Zero
  Slew-ToHourAngle $ha 30
  Show-State 'on target'
}
function Lose-Power { [void](Ask-Mount 'off'); Kill-Driver; [void](Ask-Mount 'on'); Start-Sleep 1 }

Test-Case '1 Driver killed while tracking, mount keeps power' 'error 0.00, 0.00; park ended 0.0, 0.0' {
  Start-Night
  Kill-Driver
  Start-Sleep 30
  Show-State 'half a minute without a driver'
  $moving = (Ask-Mount).arcsecPerSecond[0]
  Connect-Driver
  Show-State 'connected again'
  $e = Get-PointingError; $m = (Ask-Mount).arcsecPerSecond[0]
  Park-Driver; Start-Sleep 30
  Show-State 'parked'
  "mount kept moving at $moving arcsec/s without a driver and at $m after reconnecting; error $e; park ended $((Ask-Mount).true -join ', ') from home"
}

Test-Case '2 As 1, after a night that ended parked' '0.00, 0.00; parked False' {
  Start-Night
  Park-Driver; Start-Sleep 30
  Show-State 'parked'
  Write-Host "  EQPARKSTATUS: $(Get-Value EQPARKSTATUS)"
  $t.Connected = $false; [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($t); Start-Sleep 5; Kill-Driver
  Connect-Driver
  Show-State 'next evening'
  $t.Unpark(); Start-Sleep 5
  Slew-ToHourAngle -2 30
  Show-State 'on target'
  Write-Host "  EQPARKSTATUS while imaging: $(Get-Value EQPARKSTATUS)"
  Kill-Driver; Connect-Driver
  Show-State 'connected again after the crash'
  "error after reconnecting $(Get-PointingError); parked $($t.AtPark)"
}

Test-Case '4 Everything loses power while tracking' 'leaves the scope 120' {
  Start-Night
  Lose-Power; Connect-Driver
  Show-State 'connected again'
  $e = Get-PointingError
  if ($t.AtPark) { $t.Unpark(); Start-Sleep 5 }
  Slew-ToHourAngle -2 30
  Show-State 'slewed to the same target'
  "error after reconnecting $e; a new slew leaves the scope $((Ask-Mount).true -join ', ') from home"
}

Test-Case '5 Everything loses power while parked' '0.00, 0.00; parked True' {
  Start-Night
  Park-Driver; Start-Sleep 30
  Show-State 'parked'
  Lose-Power; Connect-Driver
  Show-State 'connected again'
  "error after reconnecting $(Get-PointingError); parked $($t.AtPark)"
}

Test-Case '8 Solve and sync after 4, before the meridian' 'refused' {
  Start-Night
  $ha = $t.SiderealTime - $t.RightAscension; $dec = $t.Declination
  Lose-Power; Connect-Driver
  if ($t.AtPark) { $t.Unpark(); Start-Sleep 5 }
  $t.Tracking = $true
  try { $t.SyncToCoordinates((($t.SiderealTime - $ha + 24) % 24), $dec); $said = 'accepted' } catch { $said = "refused ($($_.Exception.Message))" }
  Start-Sleep 3
  Show-State 'after the sync'
  $says = "driver says HA $([math]::Round((($t.SiderealTime - $t.RightAscension + 36) % 24) - 12, 2)), dec $([math]::Round($t.Declination, 1))"
  $from = (Ask-Mount).true -join ', '
  Slew-ToHourAngle -2 30
  Show-State 'slewed to the same target'
  "sync $said, $says; the next slew to the same spot moves the scope from $from to $((Ask-Mount).true -join ', ')"
}

foreach ($on in '1', '0') {
  Test-Case "6 Default limits, enabled = $on" $(if ($on -eq '1') { 'motors at 0' } else { 'motors at 15' }) {
    Start-Night @{ LIMIT_ENABLE = $on } -0.09
    Start-Sleep 100
    Show-State 'a while later'
    "motors at $((Ask-Mount).arcsecPerSecond -join ', ') arcsec/s, $((Ask-Mount).true[0]) degrees from home"
  }
}

Test-Case '7 The program using the driver is killed' 'still running.*driver running False' {
  New-Night; Start-Client
  Write-Host "  before: $((Ask-Mount) | ConvertTo-Json -Compress)"
  Stop-Process -Id $client.Id -Force
  "$(Wait-MotorsStop 15); driver running $([bool](Get-Driver))"
}

Test-Case '11 As 7, with a second program connected and a limit eight minutes away' 'motors stopped.*driver running True' {
  New-Night ; Start-Client 0.22; Start-Guider
  Write-Host "  before: $((Ask-Mount) | ConvertTo-Json -Compress)"
  Stop-Process -Id $client.Id -Force
  $r = "$(Wait-MotorsStop 14); driver running $([bool](Get-Driver)); scope $((Ask-Mount).true[0]) degrees from home"
  Stop-Process -Id $guider.Id -Force
  $r
}

Test-Case '3 Mount loses power while tracking, driver stays open' '.' {
  Start-Night
  [void](Ask-Mount 'off'); Start-Sleep 20
  Show-State 'power off'
  Save-Screen '3-power-off'
  [void](Ask-Mount 'on'); Start-Sleep 10
  Show-State 'power back'
  "connected $($t.Connected), tracking $($t.Tracking), error $(Get-PointingError), motors $((Ask-Mount).arcsecPerSecond -join ', ')"
}
Write-Results 'eqmod'
