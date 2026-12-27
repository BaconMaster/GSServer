# Runs the built GS Server on its simulator, slews through its ASCOM driver and takes pictures of the window.
param([string]$Build, [string]$Out, [string]$Parts = 'limits,page,night,window')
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
Add-Type @'
using System.Runtime.InteropServices;
public static class Mouse {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint flags, int x, int y, uint data, System.UIntPtr extra);
}
'@
Add-Type -ReferencedAssemblies System.Drawing, System @'
using System; using System.Diagnostics; using System.Drawing; using System.Drawing.Imaging; using System.Runtime.InteropServices;
public static class Flash {
  static byte[] Grab(Bitmap b, int x, int y) {
    using (var g = Graphics.FromImage(b)) g.CopyFromScreen(x, y, 0, 0, b.Size);
    var d = b.LockBits(new Rectangle(0, 0, b.Width, b.Height), ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
    var a = new byte[d.Stride * b.Height]; Marshal.Copy(d.Scan0, a, 0, a.Length); b.UnlockBits(d); return a;
  }
  // Highest number of pixels that changed from the desktop into something with green or blue in it
  public static string Watch(int x, int y, int w, int h, string exe, int ms, string file) {
    var b = new Bitmap(w, h, PixelFormat.Format32bppRgb);
    var empty = Grab(b, x, y); int worst = 0, frames = 0, red = 0; long at = 0; var clock = Stopwatch.StartNew();
    b.Save(file); Process.Start(exe);
    while (clock.ElapsedMilliseconds < ms) {
      var a = Grab(b, x, y); int bad = 0; int reds = 0; frames++;
      for (int i = 0; i < a.Length; i += 4) {
        if ((a[i] > 8 || a[i + 1] > 8) && (Math.Abs(a[i] - empty[i]) > 8 || Math.Abs(a[i + 1] - empty[i + 1]) > 8)) bad++;
        else if (a[i] <= 8 && a[i + 1] <= 8 && a[i + 2] > 20) reds++;
      }
      if (reds > red) red = reds;
      if (bad > worst) { worst = bad; at = clock.ElapsedMilliseconds; b.Save(file); }
    }
    return worst + " pixels not red at worst, at " + at + " ms, " + frames + " pictures, up to " + red + " red pixels";
  }
}
'@
function Find-Element([string]$name, [int]$index = 0) {
  $c = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::NameProperty), $name
  $found = @((Get-Window).FindAll('Descendants', $c) | Where-Object { -not $_.Current.IsOffscreen })
  if ($found.Count -le $index) { throw "'$name' is not on the screen" }
  $found[$index]
}
function Move-To($element) {
  $r = $element.Current.BoundingRectangle
  [void][Mouse]::SetCursorPos([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2))
  Start-Sleep -Milliseconds 300
}
function Click($element) {
  Move-To $element
  [Mouse]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
  [Mouse]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep 1
}
# In night mode no pixel of the window may have any green or blue in it
function Test-Red([string]$name) {
  Save-Picture $name
  $bmp = New-Object System.Drawing.Bitmap "$Out\$name.png"
  $data = $bmp.LockBits((New-Object System.Drawing.Rectangle 0, 0, $bmp.Width, $bmp.Height), 'ReadOnly', 'Format24bppRgb')
  $bytes = New-Object byte[] ($data.Stride * $bmp.Height)
  [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
  $bad = 0; $red = 0
  for ($y = 0; $y -lt $bmp.Height; $y++) {
    $i = $y * $data.Stride
    for ($x = 0; $x -lt $bmp.Width; $x++) {
      if ($bytes[$i] -gt 8 -or $bytes[$i + 1] -gt 8) { $bad++ }
      if ($bytes[$i + 2] -gt 200) { $red++ }
      $i += 3
    }
  }
  $bmp.UnlockBits($data); $bmp.Dispose()
  Write-Host "${name}: $bad pixels that are not red, $red bright red"
  if ($bad -or -not $red) { $script:notRed += $name }
}
$notRed = @()
function Get-Place {
  $w = Get-Window
  $r = $w.Current.BoundingRectangle
  "$($w.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Current.WindowVisualState) $([int]$r.X),$([int]$r.Y),$([int]$r.Width),$([int]$r.Height)"
}
function Set-State([string]$state) {
  (Get-Window).GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).SetWindowVisualState($state)
  Start-Sleep 2
}
function Restart-Server([scriptblock]$change) {
  $old = Get-Process GS.Server
  [void]$old.CloseMainWindow()
  if (-not $old.WaitForExit(20000)) { throw 'GS Server did not close' }
  & $change
  Start-Process "$Build\GS.Server.exe"
  Start-Sleep 12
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
Set-Default $config 'GS.Server.Properties.Server' 'Model3D' 'True'
Set-Default $config 'GS.Server.Properties.Server' 'DarkTheme' 'False'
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

  # The limits page: change something, cancel, then save and let it track the simulator into both limits
  if ($Parts -match 'page') {
  function Get-TestText {
    $c = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::AutomationIdProperty), 'LimitTestText'
    (Get-Window).FindFirst('Descendants', $c).Current.Name
  }
  function Start-Test {
    for ($i = 0; $i -lt 10 -and -not (Find-Element 'Save and test').Current.IsEnabled; $i++) { Start-Sleep 1 }
    if (-not (Find-Element 'Save and test').Current.IsEnabled) { throw 'The limit test can not be started' }
    Click (Find-Element 'Save and test')
  }
  function Wait-Test([string]$name) {
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    do { Start-Sleep 5; $text = Get-TestText } while ($text -notmatch 'Done|interrupted|failed to run' -and $clock.Elapsed.TotalSeconds -lt 420)
    Write-Host "limit test ${name} after $([int]$clock.Elapsed.TotalSeconds) s: $($text -replace '\s*\n', ' | ')"
    Save-Picture "page-$name"
    $text
  }
  # A choice and the text inside it have the same name
  function Find-Choice([string]$name, [int]$index) {
    $type = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ControlTypeProperty), ([System.Windows.Automation.ControlType]::RadioButton)
    @((Get-Window).FindAll('Descendants', $type) | Where-Object { $_.Current.Name -eq $name -and -not $_.Current.IsOffscreen })[$index]
  }
  Click (Find-Element 'Change limits')
  Save-Picture 'page-1-open'
  Click (Find-Element 'Only warn')
  Save-Picture 'page-2-only-warn'
  Click (Find-Element 'Cancel')
  Click (Find-Element 'Change limits')
  Start-Test
  Save-Picture 'page-3-testing'
  $text = Wait-Test 'stop-and-park'
  if ($text -notmatch 'Passed: tracking stopped at 20\.0.*past the meridian' -or $text -notmatch 'Passed: it parked at Default from 1[45]\.\d.*altitude') { throw 'The limits did not act as set' }
  # The other way round: park at the meridian, stop at the horizon
  Click (Find-Choice 'Park at' 0)
  Click (Find-Choice 'Stop tracking' 1)
  Start-Test
  $text = Wait-Test 'park-and-stop'
  if ($text -notmatch 'Passed: it parked at Default from (19\.9|20\.0).*past the meridian' -or $text -notmatch 'Passed: tracking stopped at 1[45]\.\d.*altitude') { throw 'The swapped limits did not act as set' }
  Click (Find-Element 'Only warn')
  Click (Find-Element 'Do nothing')
  Start-Test
  $text = Wait-Test 'warning-only'
  if ($text -notmatch 'Warning only: the warning came on') { throw 'The warning did not come on' }
  # Stopping halfway must leave the mount still
  Start-Test
  Start-Sleep 12
  Click (Find-Element 'Stop the test')
  $text = Wait-Test 'interrupted'
  if ($text -notmatch 'interrupted' -or $t.Tracking) { throw 'The test did not stop' }
  Click (Find-Element 'Save limits')
  Start-Sleep 1
  Write-Host "limits at the end: tracking $($t.Tracking) parked $($t.AtPark)"
  if ($t.AtPark) { $t.Unpark() }
  $t.Tracking = $true
  }

  if ($Parts -match 'night') {
  # Night mode, started from the light theme because that has the most to hide
  Click (Find-Element 'Red night mode')
  [void][Mouse]::SetCursorPos(0, 0)
  Test-Red 'night-1-main'
  Move-To (Find-Element 'Stop')
  Test-Red 'night-2-tooltip'
  Click (Find-Element 'Options')
  Test-Red 'night-3-options'
  $combo = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ControlTypeProperty), ([System.Windows.Automation.ControlType]::ComboBox)
  Click ((Get-Window).FindAll('Descendants', $combo) | Where-Object { -not $_.Current.IsOffscreen } | Select-Object -First 1)
  Test-Red 'night-4-list'
  [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
  Click (Find-Element '3D')
  Start-Sleep 3
  Test-Red 'night-5-3d'
  Click (Find-Element 'Main')
  Click (Find-Element 'Park')
  Test-Red 'night-6-park'
  # The open dialog would swallow a mouse click
  (Find-Element 'Red night mode').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Save-Picture 'night-7-off-again'
  }

  $t.Tracking = $false
  Save-Picture "$n-not-tracking"
  $t.Connected = $false
  [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($t)

  if ($Parts -match 'night') {
  # Starting with night mode on must not flash: compare quick pictures with the empty desktop
  $r = (Get-Window).Current.BoundingRectangle
  (Find-Element 'Red night mode').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Start-Sleep 1
  $old = Get-Process GS.Server
  [void]$old.CloseMainWindow()
  $old.WaitForExit(20000) | Out-Null
  if (-not $old.HasExited) { throw 'GS Server did not close' }
  Start-Sleep 2
  $worst = [Flash]::Watch([int]$r.X, [int]$r.Y, [int]$r.Width, [int]$r.Height, "$Build\GS.Server.exe", 15000, "$Out\night-8-start-worst.png")
  Write-Host "start: $worst"
  Save-Picture 'night-9-started'
  if ($worst -notmatch '^0 ') { $notRed += 'start' }
  }

  if ($Parts -match 'window') {
  # Closed maximized it must reopen maximized, and go back to the same place and size after that
  $before = Get-Place
  Write-Host "place at first: $before"
  Set-State 'Maximized'
  Restart-Server {}
  $reopened = Get-Place
  Write-Host "place reopened: $reopened"
  Save-Picture 'window-1-reopened'
  Set-State 'Normal'
  $after = Get-Place
  Write-Host "place restored: $after"
  if ($reopened -notmatch '^Maximized') { throw 'It did not reopen maximized' }
  if ($after -ne $before) { throw 'The normal size or place was lost' }
  Restart-Server {
    $c = [xml](Get-Content $path -Raw)
    Set-Default $c 'GS.Server.Properties.Server' 'WindowTop' '-40'
    Set-Default $c 'GS.Server.Properties.Server' 'WindowLeft' '100'
    $c.Save($path)
  }
  $place = Get-Place
  Write-Host "place from above the screen: $place"
  if ($place -notmatch '^Normal 100,0,') { throw 'The title bar is not on the screen' }
  # What earlier versions left behind: the size of the maximized window as the normal size
  $screen = [System.Windows.Forms.SystemInformation]::VirtualScreen
  Restart-Server {
    $c = [xml](Get-Content $path -Raw)
    $bad = @{ WindowTop = '-15'; WindowLeft = '-21'; WindowWidth = "$($screen.Width + 14)"; WindowHeight = "$($screen.Height + 14)"; WindowState = 'Maximized' }
    foreach ($k in $bad.Keys) { Set-Default $c 'GS.Server.Properties.Server' $k $bad[$k] }
    $c.Save($path)
  }
  $place = Get-Place
  Write-Host "place with bad settings: $place"
  if ($place -notmatch '^Maximized') { throw 'It did not reopen maximized' }
  Set-State 'Normal'
  $place = Get-Place
  Write-Host "place restored from bad settings: $place"
  if ($place -ne 'Normal 0,0,850,600') { throw 'The restored window does not fit the screen' }
  Save-Picture 'window-2-restored'
  Restart-Server {}
  $place = Get-Place
  Write-Host "place after another restart: $place"
  if ($place -ne 'Normal 0,0,850,600') { throw 'The corrected place was not kept' }
  }
  if ($notRed) { throw "Not all red: $($notRed -join ', ')" }
}
catch {
  Write-Host $_
  Save-Picture 'error'
  throw
}
