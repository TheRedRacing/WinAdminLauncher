# AdminLauncher.ps1
# Col 1: Administrative Tools | Col 2: System Tools | Col 3: C:\temp | Col 4+: USB drives

$adminUsername = "a-$env:USERNAME"
$adminAppData  = "C:\Users\$adminUsername\AppData\Roaming"

$columns = @(
    @{ Label = "Administrative Tools"; Path = "C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Administrative Tools"; Recurse = $false }
    @{ Label = "System Tools";         Path = "$adminAppData\Microsoft\Windows\Start Menu\Programs\System Tools";          Recurse = $false }
    @{ Label = "C:\temp";              Path = "C:\temp";                                                                    Recurse = $true  }
)

function Get-ShortcutTarget {
    param ([string]$lnkPath)
    try {
        $shell    = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($lnkPath)
        return @{ Target = $shortcut.TargetPath; Args = $shortcut.Arguments }
    } catch {
        return $null
    }
}

function Get-UsbColumns {
    $usbCols  = [System.Collections.Generic.List[hashtable]]::new()
    $usbDatas = [System.Collections.Generic.List[object]]::new()

    $drives = Get-PSDrive -PSProvider FileSystem | Where-Object {
        $_.Root -match '^[A-Z]:\\$' -and $_.Root -ne 'C:\' -and (Test-Path $_.Root)
    }

    foreach ($drive in $drives) {
        try {
            $driveInfo = [System.IO.DriveInfo]::new($drive.Root)
            if ($driveInfo.DriveType -ne 'Removable') { continue }

            $label = if ($driveInfo.VolumeLabel -ne "") { $driveInfo.VolumeLabel } else { "USB" }
            $usbCols.Add(@{ Label = "$label ($($drive.Root))"; Path = $drive.Root; Recurse = $true })
            $usbDatas.Add((Build-ColList -folder $drive.Root -recurse $true))
        } catch { }
    }

    return @{ Columns = $usbCols; Data = $usbDatas }
}

function Build-ColList {
    param ([string]$folder, [bool]$recurse)
    $list = [System.Collections.Generic.List[hashtable]]::new()
    if (-not (Test-Path $folder)) { return $list }

    $files = Get-ChildItem -Path $folder -Recurse:$recurse -File -ErrorAction SilentlyContinue |
             Where-Object { $_.Extension -match '^\.(lnk|exe|msi)$' } |
             Sort-Object Name

    foreach ($file in $files) {
        $ext  = $file.Extension.TrimStart('.')   # "lnk", "exe", or "msi"
        $base = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
        $displayName = "$base .$ext"

        if ($file.Extension -eq ".lnk") {
            $info = Get-ShortcutTarget -lnkPath $file.FullName
            if ($info -and $info.Target -ne "") {
                $list.Add(@{ Name = $displayName; Path = $info.Target; Args = $info.Args })
            } else {
                $list.Add(@{ Name = $displayName; Path = "lnk"; Args = $file.FullName })
            }
        } elseif ($file.Extension -eq ".msi") {
            $list.Add(@{ Name = $displayName; Path = "msi"; Args = $file.FullName })
        } else {
            $list.Add(@{ Name = $displayName; Path = $file.FullName; Args = "" })
        }
    }
    return $list
}

function Launch-App {
    param ($app)
    try {
        if ($app.Path -eq "lnk") {
            Start-Process -FilePath "cmd.exe" -ArgumentList "/c start `"`" `"$($app.Args)`""
        } elseif ($app.Path -eq "msi") {
            Start-Process -FilePath "msiexec.exe" -ArgumentList "/i `"$($app.Args)`""
        } elseif ($app.Path -eq "RUNAS_CMD") {
            Start-Process cmd.exe -Verb RunAs
        } elseif ($app.Args -ne "") {
            Start-Process -FilePath $app.Path -ArgumentList $app.Args
        } else {
            Start-Process -FilePath $app.Path
        }
        return $true
    } catch {
        return "ERR: $_"
    }
}

function Build-AllData {
    $data    = @()
    $allCols = @()

    foreach ($col in $columns) {
        $data    += , (Build-ColList -folder $col.Path -recurse $col.Recurse)
        $allCols += $col
    }

    # System Tools: hardcoded entries (col index 1)
    $systemTools = [System.Collections.Generic.List[hashtable]]::new()
    $systemTools.Add(@{ Name = "CMD (Admin)";   Path = "RUNAS_CMD";    Args = "" })
    $systemTools.Add(@{ Name = "Control Panel"; Path = "control.exe";  Args = "" })
    $systemTools.Add(@{ Name = "Run";           Path = "explorer.exe"; Args = "shell:::{2559a1f3-21d7-11d4-bdaf-00c04f60b9f0}" })
    $data[1] = $systemTools

    # USB drives
    $usb = Get-UsbColumns
    foreach ($usbCol in $usb.Columns) { $allCols += $usbCol }
    foreach ($usbData in $usb.Data)   { $data    += , $usbData }

    return @{ Data = $data; AllCols = $allCols }
}

function Hide-Cursor { [Console]::CursorVisible = $false }
function Show-Cursor { [Console]::CursorVisible = $true }

# Fix window size to avoid glitch on resize
$windowWidth  = 220
$windowHeight = 55
$bufferHeight = 9999

try {
    $console = $Host.UI.RawUI
    $bufSize = New-Object System.Management.Automation.Host.Size($windowWidth, $bufferHeight)
    $console.BufferSize = $bufSize
    $winSize = New-Object System.Management.Automation.Host.Size($windowWidth, $windowHeight)
    $console.WindowSize = $winSize
} catch { }

$script:headerLines = 7
$script:lastSelCol  = -1
$script:lastSelRow  = -1
$script:colWidths   = @()

function Compute-ColWidths {
    param ($colData, $allCols)
    $widths = @()
    for ($c = 0; $c -lt $colData.Count; $c++) {
        $max = $allCols[$c].Label.Length + 2
        foreach ($item in $colData[$c]) {
            if ($item.Name.Length + 5 -gt $max) { $max = $item.Name.Length + 5 }
        }
        $widths += $max
    }
    return $widths
}

function Get-ColOffset {
    param([int]$colIdx)
    $offset = 0
    for ($i = 0; $i -lt $colIdx; $i++) { $offset += $script:colWidths[$i] }
    return $offset
}

function Draw-Cell {
    param([int]$colIdx, [int]$rowIdx, [string]$name, [bool]$isSelected)
    $screenCol = Get-ColOffset -colIdx $colIdx
    $screenRow = $script:headerLines + $rowIdx
    $w         = $script:colWidths[$colIdx]
    $padded    = $name.PadRight($w - 4)
    [Console]::SetCursorPosition($screenCol, $screenRow)
    if ($isSelected) {
        Write-Host " > $padded " -BackgroundColor Cyan -ForegroundColor Black -NoNewline
    } else {
        Write-Host "   $padded " -ForegroundColor Gray -NoNewline
    }
}

function Draw-Header {
    param ($allCols)
    [Console]::SetCursorPosition(0, 0)
    Write-Host ""
    Write-Host "  ADMIN LAUNCHER" -ForegroundColor Cyan -NoNewLine
    Write-Host " V2.0" -ForegroundColor DarkGray
    Write-Host "  ------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  " -NoNewline
    Write-Host "[UP/DOWN]" -ForegroundColor Yellow -NoNewline
    Write-Host " ligne   " -NoNewline
    Write-Host "[LEFT/RIGHT]" -ForegroundColor Yellow -NoNewline
    Write-Host " colonne   " -NoNewline
    Write-Host "[ENTER]" -ForegroundColor Green -NoNewline
    Write-Host " lancer   " -NoNewline
    Write-Host "[R]" -ForegroundColor Yellow -NoNewline
    Write-Host " refresh   " -NoNewline
    Write-Host "[ESC]" -ForegroundColor Red -NoNewline
    Write-Host " quitter"
    Write-Host "  ------------------------------------------------------" -ForegroundColor DarkGray

    for ($c = 0; $c -lt $allCols.Count; $c++) {
        $offset = Get-ColOffset -colIdx $c
        [Console]::SetCursorPosition($offset, 6)
        $label = " $($allCols[$c].Label)"

        # USB columns highlighted in yellow
        $isUsb = $allCols[$c].PSObject.Properties['Path'] -and
                 (Test-Path $allCols[$c].Path -ErrorAction SilentlyContinue) -and
                 ([System.IO.DriveInfo]::new($allCols[$c].Path).DriveType -eq 'Removable')
        $color = if ($isUsb) { "Yellow" } else { "Cyan" }

        Write-Host $label.PadRight($script:colWidths[$c]) -ForegroundColor $color -NoNewline
    }
    Write-Host ""
}

function Show-Menu {
    param ([int]$selCol, [int]$selRow, $colData, $allCols, [string]$statusMsg, [string]$statusType)

    $fullRedraw = ($script:lastSelCol -eq -1)

    if ($fullRedraw) {
        Clear-Host
        Draw-Header -allCols $allCols
        for ($c = 0; $c -lt $colData.Count; $c++) {
            for ($r = 0; $r -lt $colData[$c].Count; $r++) {
                $sel = ($c -eq $selCol -and $r -eq $selRow)
                Draw-Cell -colIdx $c -rowIdx $r -name $colData[$c][$r].Name -isSelected $sel
            }
        }
    } else {
        if ($script:lastSelCol -ge 0 -and $script:lastSelRow -ge 0) {
            $prevName = $colData[$script:lastSelCol][$script:lastSelRow].Name
            Draw-Cell -colIdx $script:lastSelCol -rowIdx $script:lastSelRow -name $prevName -isSelected $false
        }
        Draw-Cell -colIdx $selCol -rowIdx $selRow -name $colData[$selCol][$selRow].Name -isSelected $true
    }

    $script:lastSelCol = $selCol
    $script:lastSelRow = $selRow

    $maxRows   = ($colData | ForEach-Object { $_.Count } | Measure-Object -Maximum).Maximum
    $statusRow = $script:headerLines + $maxRows + 1
    [Console]::SetCursorPosition(0, $statusRow)
    Write-Host "  ------------------------------------------------------" -ForegroundColor DarkGray
    [Console]::SetCursorPosition(0, $statusRow + 1)
    if ($statusMsg -ne "") {
        $color = if ($statusType -eq "ok") { "Green" } else { "Red" }
        Write-Host "  $statusMsg                                        " -ForegroundColor $color
    } else {
        Write-Host "                                                      "
    }

    [Console]::SetCursorPosition(0, 0)
}

# Initial build
$built     = Build-AllData
$colData   = $built.Data
$allCols   = $built.AllCols

if (($colData | ForEach-Object { $_.Count } | Measure-Object -Sum).Sum -eq 0) {
    Write-Host ""
    Write-Host "  Aucune application trouvee. Verifie les chemins dans le script." -ForegroundColor Red
    Write-Host ""
    Write-Host "  Appuie sur une touche pour quitter..." -ForegroundColor DarkGray
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    exit
}

$script:colWidths = Compute-ColWidths -colData $colData -allCols $allCols

$selCol     = 0
$selRow     = 0
$statusMsg  = ""
$statusType = ""

Hide-Cursor

while ($true) {
    Show-Menu -selCol $selCol -selRow $selRow -colData $colData -allCols $allCols -statusMsg $statusMsg -statusType $statusType
    $statusMsg  = ""
    $statusType = ""

    # Force full redraw if window was resized
    $currentW = $Host.UI.RawUI.WindowSize.Width
    if ($currentW -ne $windowWidth) {
        $script:lastSelCol = -1
    }

    $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")

    switch ($key.VirtualKeyCode) {
        38 { if ($selRow -gt 0) { $selRow-- } }
        40 { if ($selRow -lt ($colData[$selCol].Count - 1)) { $selRow++ } }
        37 {
            $newCol = $selCol - 1
            while ($newCol -ge 0 -and $colData[$newCol].Count -eq 0) { $newCol-- }
            if ($newCol -ge 0) {
                $selCol = $newCol
                $selRow = [math]::Min($selRow, $colData[$selCol].Count - 1)
            }
        }
        39 {
            $newCol = $selCol + 1
            while ($newCol -lt $colData.Count -and $colData[$newCol].Count -eq 0) { $newCol++ }
            if ($newCol -lt $colData.Count) {
                $selCol = $newCol
                $selRow = [math]::Min($selRow, $colData[$selCol].Count - 1)
            }
        }
        13 {
            $app = $colData[$selCol][$selRow]
            $ok  = Launch-App -app $app
            if ($ok -eq $true) {
                $statusMsg  = "[OK] Lance : $($app.Name)"
                $statusType = "ok"
            } elseif ($ok -match "blocked by group policy") {
                $statusMsg  = "[BLOQUE] $($app.Name) est bloque par GPO - contacte ton admin IT"
                $statusType = "err"
            } else {
                $statusMsg  = "[ERREUR] $ok"
                $statusType = "err"
            }
        }
        # R key (VirtualKeyCode 82) = Refresh
        82 {
            $built   = Build-AllData
            $colData = $built.Data
            $allCols = $built.AllCols
            $script:colWidths = Compute-ColWidths -colData $colData -allCols $allCols
            $selCol  = [math]::Min($selCol, $colData.Count - 1)
            $selRow  = [math]::Min($selRow, $colData[$selCol].Count - 1)
            if ($selRow -lt 0) { $selRow = 0 }
            $script:lastSelCol = -1   # force full redraw
            $statusMsg  = "[REFRESH] Liste mise a jour"
            $statusType = "ok"
        }
        27 {
            Show-Cursor
            Clear-Host
            Write-Host ""
            Write-Host "  Bye." -ForegroundColor DarkGray
            Write-Host ""
            exit
        }
    }
}
