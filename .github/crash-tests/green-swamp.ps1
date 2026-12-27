# Crashes GS Server in several ways while it drives the pretend mount, and compares where the
# driver thinks the telescope points with where it really points.
param([string]$Build, [string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
$here = Split-Path $MyInvocation.MyCommand.Path
$results = New-Object System.Collections.ArrayList

function Start-Mount {
  if ($script:mount) { Stop-Process -Id $script:mount.Id -Force; Start-Sleep 1 }
  $script:mount = Start-Process python "$here\fake_mount.py" -PassThru -WindowStyle Hidden
  Start-Sleep 2
}
function Mount([string]$command = 'state') {
  $c = New-Object System.Net.Sockets.TcpClient '127.0.0.1', 11881
  $s = $c.GetStream()
  $w = New-Object System.IO.StreamWriter $s; $w.NewLine = "`n"; $w.WriteLine($command); $w.Flush()
  $line = (New-Object System.IO.StreamReader $s).ReadLine()
  $c.Close()
  $line | ConvertFrom-Json
}
# Home is 90, 90 in GS Server's own numbers, so this is the driver's error in degrees on each axis
function Get-PointingError {
  $m = Mount
  '{0:N2}, {1:N2}' -f ($m.register[0] - $m.true[0] - 90), ($m.register[1] - $m.true[1] - 90)
}
function Set-Settings([hashtable]$values) {
  $c = [xml](Get-Content $script:path -Raw)
  $section = 'GS.Server.Properties.SkyTelescope.algGermanPolar'
  foreach ($k in $values.Keys) {
    $node = $c.SelectSingleNode("//userSettings/$section/setting[@name='$k']")
    if (-not $node) {
      $node = $c.CreateElement('setting'); $node.SetAttribute('name', $k); $node.SetAttribute('serializeAs', 'String')
      [void]$node.AppendChild($c.CreateElement('value'))
      [void]$c.SelectSingleNode("//userSettings/$section").AppendChild($node)
    }
    $node.SelectSingleNode('value').InnerText = $values[$k]
  }
  $c.Save($script:path)
}
function Get-Setting([string]$name) {
  ([xml](Get-Content $script:path -Raw)).SelectSingleNode("//userSettings/GS.Server.Properties.SkyTelescope.algGermanPolar/setting[@name='$name']/value").InnerText
}
function Start-Driver { Start-Process "$Build\GS.Server.exe"; Start-Sleep 12 }
function Close-Driver {
  $p = Get-Process GS.Server
  [void]$p.CloseMainWindow()
  if (-not $p.WaitForExit(30000)) { throw 'GS Server did not close' }
}
function Kill-Driver { Get-Process GS.Server | Stop-Process -Force; Start-Sleep 2 }
function Connect-Driver {
  $script:t = New-Object -ComObject ASCOM.GS.Sky.Telescope
  $script:t.Connected = $true
  Start-Sleep 3
}
function Slew-ToHourAngle([double]$ha, [double]$dec) {
  $script:t.Tracking = $true
  $script:t.SlewToCoordinates((($script:t.SiderealTime - $ha + 24) % 24), $dec)
  Start-Sleep 3
}
function Show-State([string]$label) {
  $m = Mount
  $driver = 'not running'
  if (Get-Process GS.Server -ErrorAction SilentlyContinue) {
    try { $driver = "connected $($t.Connected), parked $($t.AtPark), at home $($t.AtHome), tracking $($t.Tracking), alt $([math]::Round($t.Altitude, 1)), pier $($t.SideOfPier)" }
    catch { $driver = "error: $($_.Exception.Message)" }
  }
  Write-Host ("  {0,-38} true {1} | motors {2} | driver error {3} | {4}" -f $label, ($m.true -join ', '), ($m.arcsecPerSecond -join ', '), (Get-PointingError), $driver)
}
function Test-Case([string]$name, [scriptblock]$body) {
  Write-Host "== $name"
  $answer = try { & $body } catch { "FAILED: $($_.Exception.Message) line $($_.InvocationInfo.ScriptLineNumber)" }
  Write-Host "  -> $answer"
  [void]$results.Add([pscustomobject]@{ Case = $name; Result = "$answer" })
  Get-Process GS.Server -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep 1
}
# A new night: mount at home, driver not parked
function New-Night([hashtable]$settings = @{}) {
  Start-Mount
  $all = @{ Mount = 'SkyWatcher'; Port = '127.0.0.1:11880'; AtPark = 'False'; HomeWarning = 'False'; Latitude = '40'; Longitude = '-100'
            LimitTracking = 'False'; LimitPark = 'False'; HourAngleLimit = '15'; AxisTrackingLimit = '0'; AutoTrack = 'False' }
  foreach ($k in $settings.Keys) { $all[$k] = $settings[$k] }
  Set-Settings $all
}

Start-Process "$Build\GS.Server.exe" /register -Wait
Start-Process "$Build\GS.Server.exe"
Start-Sleep 15
Close-Driver
$path = Get-ChildItem $env:LOCALAPPDATA -Recurse -Filter user.config -ErrorAction SilentlyContinue |
  Where-Object { $_.FullName -match 'GS' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
Copy-Item $path "$Out\user.config.first.xml"

Test-Case '1 Driver killed while tracking, mount keeps power' {
  New-Night; Start-Driver; Connect-Driver
  Show-State 'connected at home'
  Slew-ToHourAngle -2 30
  Show-State 'on target'
  Kill-Driver
  Show-State 'driver just killed'
  Start-Sleep 60
  Show-State 'one minute later'
  $moving = (Mount).arcsecPerSecond[0]
  Start-Driver
  Show-State 'driver open, not connected'
  Connect-Driver
  Show-State 'connected again'
  "mount kept moving at $moving arcsec/s without a driver; error after reconnecting $(Get-PointingError); tracking $($t.Tracking)"
}

Test-Case '2 As 1, but the driver was closed while parked the night before' {
  New-Night; Start-Driver; Connect-Driver
  Slew-ToHourAngle -2 30
  $t.Park(); while ($t.Slewing) { Start-Sleep 1 }; Start-Sleep 2
  Show-State 'parked'
  $t.Connected = $false; Close-Driver
  Write-Host "  AtPark in the settings file: $(Get-Setting AtPark)"
  Start-Driver; Connect-Driver
  Show-State 'next evening'
  $t.Unpark()
  Slew-ToHourAngle -2 30
  Show-State 'on target'
  Write-Host "  AtPark in the settings file while imaging: $(Get-Setting AtPark)"
  Kill-Driver
  Start-Driver; Connect-Driver
  Show-State 'connected again after the crash'
  "error after reconnecting $(Get-PointingError); parked $($t.AtPark)"
}

Test-Case '3 Mount loses power while tracking, driver stays open' {
  New-Night; Start-Driver; Connect-Driver
  Slew-ToHourAngle -2 30
  Show-State 'on target'
  [void](Mount 'off'); Start-Sleep 20
  Show-State 'power off'
  [void](Mount 'on'); Start-Sleep 20
  Show-State 'power back'
  try { $t.Connected = $false } catch { Write-Host "  disconnect: $($_.Exception.Message)" }
  Start-Sleep 2; $t.Connected = $true; Start-Sleep 3
  Show-State 'connected again'
  "error after reconnecting $(Get-PointingError); says at home $($t.AtHome)"
}

Test-Case '4 Everything loses power while tracking' {
  New-Night; Start-Driver; Connect-Driver
  Slew-ToHourAngle -2 30
  Show-State 'on target'
  [void](Mount 'off'); Kill-Driver; [void](Mount 'on')
  Start-Driver; Connect-Driver
  Show-State 'connected again'
  $e = Get-PointingError
  Slew-ToHourAngle -2 30
  Show-State 'after a slew to the same target'
  "error after reconnecting $e; says at home $($t.AtHome); a new slew ends with the scope at $((Mount).true -join ', ') from home"
}

Test-Case '5 Everything loses power while parked' {
  New-Night; Start-Driver; Connect-Driver
  Slew-ToHourAngle -2 30
  $t.Park(); while ($t.Slewing) { Start-Sleep 1 }; Start-Sleep 2
  Show-State 'parked'
  Write-Host "  AtPark in the settings file: $(Get-Setting AtPark)"
  [void](Mount 'off'); Kill-Driver; [void](Mount 'on')
  Start-Driver; Connect-Driver
  Show-State 'connected again'
  "error after reconnecting $(Get-PointingError); parked $($t.AtPark)"
}

foreach ($stop in 'True', 'False') {
  Test-Case "6 Meridian limit, stop tracking = $stop" {
    New-Night @{ HourAngleLimit = '0'; LimitTracking = $stop }
    Start-Driver; Connect-Driver
    Slew-ToHourAngle -0.02 30
    Show-State 'just before the limit'
    Start-Sleep 180
    Show-State 'three minutes later'
    "motors at $((Mount).arcsecPerSecond -join ', ') arcsec/s; driver tracking $($t.Tracking)"
  }
}

# N.I.N.A. starts the driver itself. This one plays N.I.N.A.: it is killed without disconnecting.
Test-Case '7 The program using the driver is killed' {
  New-Night
  $client = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', @'
$t = New-Object -ComObject ASCOM.GS.Sky.Telescope; $t.Connected = $true; Start-Sleep 5
$t.Tracking = $true; $t.SlewToCoordinates((($t.SiderealTime + 2) % 24), 30); Start-Sleep 9999
'@
  Start-Sleep 75
  Write-Host "  before: $((Mount) | ConvertTo-Json -Compress), driver running $([bool](Get-Process GS.Server -ErrorAction SilentlyContinue))"
  Stop-Process -Id $client.Id -Force
  $clock = [Diagnostics.Stopwatch]::StartNew()
  $stopped = 'motors still running after 15 minutes'
  while ($clock.Elapsed.TotalMinutes -lt 15) {
    Start-Sleep 5
    if ((Mount).arcsecPerSecond[0] -eq 0) { $stopped = "motors stopped after $([int]$clock.Elapsed.TotalSeconds) s"; break }
  }
  Start-Sleep 5
  "$stopped; driver running $([bool](Get-Process GS.Server -ErrorAction SilentlyContinue)); error $(Get-PointingError)"
}

$results | Format-Table -Wrap -AutoSize | Out-String -Width 200 | Tee-Object "$Out\green-swamp.txt"
Get-ChildItem ([Environment]::GetFolderPath('MyDocuments')) -Recurse -Filter '*.txt' -ErrorAction SilentlyContinue | Where-Object FullName -match 'GSServer' | Copy-Item -Destination $Out
if ($mount) { Stop-Process -Id $mount.Id -Force }
