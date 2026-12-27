# Crashes GS Server in several ways while it drives the pretend mount, and compares where the
# driver thinks the telescope points with where it really points.
param([string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
$here = Split-Path $MyInvocation.MyCommand.Path
$process = 'GS.Server'; $progid = 'ASCOM.GS.Sky.Telescope'
. "$here\common.ps1"

$build = "$env:RUNNER_TEMP\gsserver"
$builds = (gh api "repos/$env:GITHUB_REPOSITORY/actions/artifacts?name=gsserver-release-build&per_page=50" | ConvertFrom-Json).artifacts
$run = ($builds | Where-Object { $_.workflow_run.head_branch -eq $env:GITHUB_REF_NAME } | Select-Object -First 1).workflow_run
Write-Host "Build of $($run.head_sha), run $($run.id)"
gh run download $run.id --repo $env:GITHUB_REPOSITORY --name gsserver-release-build --dir $build

function Get-Node($c, [string]$name) {
  $c.SelectSingleNode("//userSettings/GS.Server.Properties.SkyTelescope.algGermanPolar/setting[@name='$name']")
}
function Set-Settings([hashtable]$values) {
  $c = [xml](Get-Content $path -Raw)
  foreach ($k in $values.Keys) {
    $node = Get-Node $c $k
    if (-not $node) {
      $node = $c.CreateElement('setting'); $node.SetAttribute('name', $k); $node.SetAttribute('serializeAs', 'String')
      [void]$node.AppendChild($c.CreateElement('value'))
      [void]$c.SelectSingleNode('//userSettings/GS.Server.Properties.SkyTelescope.algGermanPolar').AppendChild($node)
    }
    $node.SelectSingleNode('value').InnerText = $values[$k]
  }
  $c.Save($path)
}
function Get-Setting([string]$name) { (Get-Node ([xml](Get-Content $path -Raw)) $name).value }
function Start-Driver { Start-Process "$build\GS.Server.exe"; Start-Sleep 12 }
function Close-Driver {
  $p = Get-Driver
  [void]$p.CloseMainWindow()
  if (-not $p.WaitForExit(30000)) { throw 'GS Server did not close' }
}
# A new night: the mount is at home and the driver does not think it is parked
function New-Night([hashtable]$settings = @{}) {
  Start-Mount
  $all = @{ Mount = 'SkyWatcher'; Port = '127.0.0.1:11880'; AtPark = 'False'; HomeWarning = 'False'; Latitude = '40'; Longitude = '-100'
            LimitTracking = 'False'; LimitPark = 'False'; HourAngleLimit = '15'; AxisTrackingLimit = '0'; AutoTrack = 'False'; SyncLimitOn = 'True' }
  foreach ($k in $settings.Keys) { $all[$k] = $settings[$k] }
  Set-Settings $all
}
function Start-Night([hashtable]$settings = @{}, [double]$ha = -2) {
  New-Night $settings; Start-Driver; Connect-Driver; Set-Zero
  Slew-ToHourAngle $ha 30
  Show-State 'on target'
}
function Lose-Power { [void](Ask-Mount 'off'); Kill-Driver; [void](Ask-Mount 'on') }

Start-Process "$build\GS.Server.exe" /register -Wait
Start-Driver
Close-Driver
$path = Get-ChildItem $env:LOCALAPPDATA -Recurse -Filter user.config -ErrorAction SilentlyContinue |
  Where-Object { $_.FullName -match 'GS' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
Write-Host "Limits out of the box: LimitTracking $(Get-Setting LimitTracking), LimitPark $(Get-Setting LimitPark), HourAngleLimit $(Get-Setting HourAngleLimit), AxisTrackingLimit $(Get-Setting AxisTrackingLimit)"

Test-Case '1 Driver killed while tracking, mount keeps power' 'error after reconnecting 0.00, 0.00.*ended 0.0, 0.0' {
  Start-Night
  Kill-Driver
  Start-Sleep 30
  Show-State 'half a minute without a driver'
  $moving = (Ask-Mount).arcsecPerSecond[0]
  Start-Driver; Connect-Driver
  Show-State 'connected again'
  $e = Get-PointingError
  Park-Driver
  Show-State 'parked'
  "mount kept moving at $moving arcsec/s without a driver; error after reconnecting $e; park ended $((Ask-Mount).true -join ', ') from home"
}

Test-Case '2 As 1, after a night that ended parked' 'error after reconnecting 0.00, 0.00; parked False' {
  Start-Night
  Park-Driver
  $t.Connected = $false; Close-Driver
  Write-Host "  AtPark in the settings file after closing: $(Get-Setting AtPark)"
  Start-Driver; Connect-Driver; $t.Unpark()
  Slew-ToHourAngle -2 30
  Show-State 'next evening, on target'
  Write-Host "  AtPark in the settings file while imaging: $(Get-Setting AtPark)"
  Kill-Driver
  Start-Driver; Connect-Driver
  Show-State 'connected again after the crash'
  $e = Get-PointingError; $p = $t.AtPark
  if ($t.AtPark) { $t.Unpark() }
  Slew-ToHourAngle -2 30
  Show-State 'slewed to the same target'
  "error after reconnecting $e; parked $p; error is still $(Get-PointingError) after a slew"
}

Test-Case '3 Mount loses power while tracking, driver stays open' '.' {
  Start-Night
  [void](Ask-Mount 'off'); Start-Sleep 20
  Show-State 'power off'
  [void](Ask-Mount 'on'); Start-Sleep 10
  Show-State 'power back'
  try { $t.Connected = $false } catch { Write-Host "  disconnect: $($_.Exception.Message)" }
  Start-Sleep 2; $t.Connected = $true; Start-Sleep 3
  Show-State 'connected again'
  $e = Get-PointingError
  try { Slew-ToHourAngle -2 30; $slew = 'accepted' } catch { $slew = "refused ($($_.Exception.Message))" }
  Show-State 'after asking for a slew'
  "error after reconnecting $e; says connected $($t.Connected); slew $slew, scope now $((Ask-Mount).true -join ', ') from home"
}

Test-Case '4 Everything loses power while tracking' 'says at home True' {
  Start-Night
  Lose-Power; Start-Driver; Connect-Driver
  Show-State 'connected again'
  $e = Get-PointingError; $h = $t.AtHome
  Slew-ToHourAngle -2 30
  Show-State 'slewed to the same target'
  "error after reconnecting $e; says at home $h; a new slew leaves the scope $((Ask-Mount).true -join ', ') from home"
}

Test-Case '5 Everything loses power while parked' 'error after reconnecting 0.00, 0.00; parked True' {
  Start-Night
  Park-Driver
  Show-State 'parked'
  Lose-Power; Start-Driver; Connect-Driver
  Show-State 'connected again'
  "error after reconnecting $(Get-PointingError); parked $($t.AtPark)"
}

# A plate solve says where the scope points. The sky has turned, the hour angle has not.
foreach ($case in @(@('8', 'True', -2, 0, 'refused'), @('9', 'False', -2, 0, 'accepted; error 0.00, 0.00'), @('10', 'False', -0.01, 100, 'accepted; error -180'))) {
  Test-Case "$($case[0]) Solve and sync after 4, sync limit $($case[1]), $(if ($case[3]) { 'past the meridian and not flipped' } else { 'before the meridian' })" $case[4] {
    Start-Night @{ SyncLimitOn = $case[1] } $case[2]
    Start-Sleep $case[3]
    $ha = $t.SiderealTime - $t.RightAscension; $dec = $t.Declination
    Show-State 'just before the power cut'
    Lose-Power; Start-Driver; Connect-Driver
    $t.Tracking = $true
    try { $t.SyncToCoordinates((($t.SiderealTime - $ha + 24) % 24), $dec); $said = 'accepted' } catch { $said = "refused ($($_.Exception.Message))" }
    Start-Sleep 3
    Show-State 'after the sync'
    "sync $said; error $(Get-PointingError)"
  }
}

foreach ($stop in 'True', 'False') {
  Test-Case "6 Meridian limit, stop tracking = $stop" $(if ($stop -eq 'True') { 'motors at 0.0, 0.0' } else { 'motors at 15' }) {
    Start-Night @{ HourAngleLimit = '0'; LimitTracking = $stop } -0.01
    Start-Sleep 90
    Show-State 'a minute and a half later'
    "motors at $((Ask-Mount).arcsecPerSecond -join ', ') arcsec/s; driver tracking $($t.Tracking)"
  }
}

Test-Case '7 The program using the driver is killed' 'motors stopped' {
  New-Night; Start-Client
  Write-Host "  before: $((Ask-Mount) | ConvertTo-Json -Compress)"
  Stop-Process -Id $client.Id -Force
  "$(Wait-MotorsStop 15); driver running $([bool](Get-Driver))"
}

Test-Case '11 As 7, with a second program connected and a limit eight minutes away' 'motors stopped.*driver running True' {
  New-Night @{ HourAngleLimit = '0'; LimitTracking = 'True' }; Start-Client 0.15; Start-Guider
  Write-Host "  before: $((Ask-Mount) | ConvertTo-Json -Compress)"
  Stop-Process -Id $client.Id -Force
  $r = "$(Wait-MotorsStop 14); driver running $([bool](Get-Driver)); scope $((Ask-Mount).true[0]) degrees from home"
  Stop-Process -Id $guider.Id -Force
  $r
}

Write-Results 'green-swamp'
