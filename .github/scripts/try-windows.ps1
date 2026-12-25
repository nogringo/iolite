# Installs iolite without a word, starts it and takes a picture of the screen.
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force screen | Out-Null

$setup = (Get-ChildItem dist/*/*-setup.exe).FullName
$install = Start-Process $setup '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
if ($install.ExitCode -ne 0) { throw "The setup ended with $($install.ExitCode)" }
$folder = "$env:LOCALAPPDATA\Programs\iolite"
Get-ChildItem $folder | Format-Table Name, Length
foreach ($library in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
  if (-not (Test-Path "$folder\$library")) { throw "$library is missing" }
}

$iolite = Start-Process "$folder\iolite.exe" -PassThru
Start-Sleep 20
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$picture = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
[System.Drawing.Graphics]::FromImage($picture).CopyFromScreen(0, 0, 0, 0, $picture.Size)
$picture.Save("$PWD\screen\screen.png")
if ($iolite.HasExited) { throw "iolite ended with $($iolite.ExitCode)" }

Start-Process "$folder\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES' -Wait
Start-Sleep 3
if (Get-Process iolite -ErrorAction SilentlyContinue) { throw 'iolite still runs once uninstalled' }
if (Test-Path "$folder\iolite.exe") { throw 'iolite is still there once uninstalled' }
