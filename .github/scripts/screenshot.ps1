# Runs the built GS Server on its simulator, slews through its ASCOM driver and takes pictures of the window.
param([string]$Build, [string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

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
function Save-Picture([string]$name) {
  Start-Sleep 3
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $bmp.Save("$Out\$name.png")
}

# Test values only: they go in this copy of the build, never in the uploaded one
$path = "$Build\GS.Server.exe.config"
$config = [xml](Get-Content $path -Raw)
$sky = 'GS.Server.Properties.SkyTelescope'
$values = @{ HomeWarning = 'False'; HomeDialog = 'False'; Latitude = '40'; Longitude = '-75'; HourAngleLimit = '5'
             AxisTrackingLimit = '5'; LimitTracking = 'True'; HzLimitPark = 'True'; AxisHzTrackingLimit = '15' }
foreach ($k in $values.Keys) { Set-Default $config $sky $k $values[$k] }
$config.Save($path)

Start-Process "$Build\GS.Server.exe" /register -Wait
Start-Process "$Build\GS.Server.exe" /autoconnect
Start-Sleep 20
Save-Picture '0-connected'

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
