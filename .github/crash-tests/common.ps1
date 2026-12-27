# Shared by the crash tests: the pretend mount, and what the driver says next to where the telescope really is.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$results = New-Object System.Collections.ArrayList

function Start-Mount([string[]]$extra = @()) {
  if ($script:mount) { Stop-Process -Id $script:mount.Id -Force; Start-Sleep 1 }
  $script:mount = Start-Process python (@("$here\fake_mount.py") + $extra) -PassThru -WindowStyle Hidden
  Start-Sleep 2
  $script:zero = @(0, 0)
}
function Ask-Mount([string]$command = 'state') {
  $c = New-Object System.Net.Sockets.TcpClient '127.0.0.1', 11881
  $s = $c.GetStream()
  $w = New-Object System.IO.StreamWriter $s; $w.NewLine = "`n"; $w.WriteLine($command); $w.Flush()
  $line = (New-Object System.IO.StreamReader $s).ReadLine()
  $c.Close()
  $line | ConvertFrom-Json
}
# Call once with the mount at home and the driver connected: what the driver calls home
function Set-Zero { $m = Ask-Mount; $script:zero = @(($m.register[0] - $m.true[0]), ($m.register[1] - $m.true[1])) }
# How far off the driver is on each axis, in degrees
function Get-PointingError {
  $m = Ask-Mount
  '{0:N2}, {1:N2}' -f ($m.register[0] - $m.true[0] - $script:zero[0]), ($m.register[1] - $m.true[1] - $script:zero[1])
}
function Get-Driver { Get-Process $process -ErrorAction SilentlyContinue }
function Kill-Driver { Get-Driver | Stop-Process -Force; Start-Sleep 2 }
function Connect-Driver {
  $script:t = New-Object -ComObject $progid
  $script:t.Connected = $true
  Start-Sleep 3
}
function Slew-ToHourAngle([double]$ha, [double]$dec) {
  $script:t.Tracking = $true
  $script:t.SlewToCoordinates((($script:t.SiderealTime - $ha + 24) % 24), $dec)
  Start-Sleep 3
}
function Park-Driver { $script:t.Park(); while ($script:t.Slewing) { Start-Sleep 1 }; Start-Sleep 3 }
function Show-State([string]$label) {
  $m = Ask-Mount
  $driver = 'not running'
  if (Get-Driver) {
    try { $driver = "connected $($t.Connected), parked $($t.AtPark), tracking $($t.Tracking), HA $([math]::Round((($t.SiderealTime - $t.RightAscension + 36) % 24) - 12, 2)), dec $([math]::Round($t.Declination, 1)), pier $($t.SideOfPier)" }
    catch { $driver = "error: $($_.Exception.Message)" }
  }
  Write-Host ("  {0,-38} true {1} | motors {2} | driver error {3} | {4}" -f $label, ($m.true -join ', '), ($m.arcsecPerSecond -join ', '), (Get-PointingError), $driver)
}
function Save-Screen([string]$name) {
  $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  [System.Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.X, $b.Y, 0, 0, $bmp.Size)
  $bmp.Save("$Out\$name.png")
}
# "[cases 2 5]" in the commit message runs only those
$only = if ("$env:COMMIT_MESSAGE" -match '\[cases ([\d ]+)\]') { $Matches[1] -split ' ' }
$wrong = New-Object System.Collections.ArrayList
function Test-Case([string]$name, [string]$expected, [scriptblock]$body) {
  if ($only -and $only -notcontains ($name -split ' ')[0]) { return }
  Write-Host "== $name"
  $answer = try { & $body } catch { "FAILED: $($_.Exception.Message) line $($_.InvocationInfo.ScriptLineNumber)" }
  Write-Host "  -> $answer"
  if ("$answer" -notmatch $expected) { Write-Host "  NOT AS EXPECTED: $expected"; [void]$wrong.Add($name) }
  Save-Screen ($name.Substring(0, 2).Trim())
  [void]$results.Add([pscustomobject]@{ Case = $name; Result = "$answer" })
  Kill-Driver
}
# Plays PHD2: only stays connected
function Start-Guider {
  $code = "`$t = New-Object -ComObject $progid; `$t.Connected = `$true; Start-Sleep 9999"
  $script:guider = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', $code
  Start-Sleep 5
}
# Plays N.I.N.A.: connects, slews and tracks in a process of its own, which can then be killed
function Start-Client([double]$before = 2) {
  $code = "`$t = New-Object -ComObject $progid; `$t.Connected = `$true; Start-Sleep 5; if (`$t.AtPark) { `$t.Unpark() }; `$t.Tracking = `$true; `$t.SlewToCoordinates(((`$t.SiderealTime + $before) % 24), 30); Start-Sleep 9999"
  $script:client = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', $code
  Start-Sleep 75
}
function Wait-MotorsStop([int]$minutes) {
  $clock = [Diagnostics.Stopwatch]::StartNew()
  while ($clock.Elapsed.TotalMinutes -lt $minutes) {
    Start-Sleep 5
    if ((Ask-Mount).arcsecPerSecond[0] -eq 0) { return "motors stopped after $([int]$clock.Elapsed.TotalSeconds) s" }
  }
  "motors still running after $minutes minutes"
}
function Write-Results([string]$name) {
  $results | Format-List | Out-String -Width 300 | Tee-Object "$Out\$name.txt"
  if ($mount) { Stop-Process -Id $mount.Id -Force }
  if ($wrong) { throw "Not as expected: $($wrong -join '; ')" }
}
