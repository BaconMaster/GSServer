# Runs the built GS Server on its simulator, slews through its ASCOM driver and takes pictures of the window.
param([string]$Build, [string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes

function Set-Default([xml]$config, [string]$section, [string]$name, [string]$value) {
  $node = $config.SelectSingleNode("//userSettings/$section/setting[@name='$name']")
  if (-not $node) {
    $node = $config.CreateElement('setting')
    $node.SetAttribute('name', $name)
    $node.SetAttribute('serializeAs', 'String')
    [void]$node.AppendChild($config.CreateElement('value'))
    [void]$config.SelectSingleNode("//userSettings/$section").AppendChild($node)
  }
  $node.SelectSingleNode('value').InnerText = $value
}
function Get-Window {
  $p = Get-Process GS.Server
  [System.Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
}
function Save-Picture([string]$name) {
  Start-Sleep 3
  $r = (Get-Window).Current.BoundingRectangle
  $bmp = New-Object System.Drawing.Bitmap ([int]$r.Width), ([int]$r.Height)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen([int]$r.X, [int]$r.Y, 0, 0, $bmp.Size)
  $bmp.Save("$Out\$name.png")
}
# The home position reminder covers the screen until it is answered
function Close-Reminder {
  $type = [System.Windows.Automation.AutomationElement]::ControlTypeProperty
  $button = New-Object System.Windows.Automation.PropertyCondition $type, ([System.Windows.Automation.ControlType]::Button)
  $ok = (Get-Window).FindAll('Descendants', $button) | Where-Object { $_.Current.Name -eq 'Ok' -and -not $_.Current.IsOffscreen } | Select-Object -First 1
  if ($ok) { $ok.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() } else { Write-Host 'No reminder found' }
}

Start-Process "$Build\GS.Server.exe" /register -Wait
# The first run writes the settings file, the second one uses the test values
Start-Process "$Build\GS.Server.exe" /autoconnect
Start-Sleep 15
Save-Picture '0-first-run'
[void](Get-Process GS.Server).CloseMainWindow()
Wait-Process GS.Server -Timeout 20
$path = Get-ChildItem $env:LOCALAPPDATA -Recurse -Filter user.config -ErrorAction SilentlyContinue |
  Where-Object { $_.FullName -match 'GS' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
Write-Host "Settings: $path"
$config = [xml](Get-Content $path -Raw)
# Settings are kept per mount type
Write-Host ($config.SelectNodes('//userSettings/*').Name -join ', ')
$values = @{ HomeWarning = 'False'; AxisTrackingLimit = '5'; LimitTracking = 'True'; HzLimitPark = 'True'; AxisHzTrackingLimit = '15' }
foreach ($k in $values.Keys) { Set-Default $config 'GS.Server.Properties.SkyTelescope.algGermanPolar' $k $values[$k] }
$config.Save($path)
Start-Process "$Build\GS.Server.exe" /autoconnect
Start-Sleep 15
Close-Reminder

try {
  $t = New-Object -ComObject ASCOM.GS.Sky.Telescope
  $t.Connected = $true
  if ($t.AtPark) { $t.Unpark() }
  $t.Tracking = $true
  $n = 1
  foreach ($case in @(@(-1.2, -5.4, 'before-meridian'), @(2, 20, 'after-meridian'))) {
    $ra = ($t.SiderealTime - $case[0] + 24) % 24
    $t.SlewToCoordinates($ra, $case[1])
    Write-Host "$($case[2]): HA $($t.SiderealTime - $t.RightAscension) Alt $($t.Altitude) Pier $($t.SideOfPier) Tracking $($t.Tracking)"
    Save-Picture "$n-$($case[2])"
    $n++
  }
  $t.Tracking = $false
  Save-Picture "$n-not-tracking"
}
catch {
  Write-Host $_
  Save-Picture 'error'
  throw
}
