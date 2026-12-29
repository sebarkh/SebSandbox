param([string]$Path, [string]$Folder)
# SebSandbox - test programów w Windows Sandbox.
#   bez -Path : okno główne (wybór pliku, przeciąganie, ostatnie testy)
#   z -Path   : okno opcji dla wskazanego pliku (menu kontekstowe, przeciągnięcie na skrót)
#   z -Folder : konsola PowerShell w piaskownicy z tym folderem podłączonym z pełnym dostępem (menu kontekstowe folderu)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
Add-Type -Namespace SebSbHost -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern int GetSystemMetrics(int nIndex);
[DllImport("user32.dll")] public static extern bool FlashWindow(IntPtr hWnd, bool bInvert);
'@

$root     = Split-Path -Parent $MyInvocation.MyCommand.Path
$tools    = Join-Path $root 'Tools'
$kit      = Join-Path $root 'Kit'
$runsDir  = Join-Path $root 'Runs'
$settings = Join-Path $root 'settings.json'
$font     = New-Object System.Drawing.Font('Segoe UI', 9)
$appIcon  = $null
try { $appIcon = New-Object System.Drawing.Icon (Join-Path $root 'SebSandbox.ico') } catch {}

function Esc([string]$s) { [System.Security.SecurityElement]::Escape($s) }
function Msg([string]$text, [string]$buttons = 'OK', [string]$icon = 'Information') {
    [System.Windows.Forms.MessageBox]::Show($text, 'SebSandbox', $buttons, $icon)
}
function Get-Opt {
    $o = @{ Internet = $false; Folder = $true; AutoExit = $true; Every = $false; Minutes = 5 }
    try {
        $j = Get-Content -LiteralPath $settings -Raw -ErrorAction Stop | ConvertFrom-Json
        foreach ($k in 'Internet', 'Folder', 'AutoExit', 'Every') { if ($null -ne $j.$k) { $o[$k] = [bool]$j.$k } }
        if ($j.Minutes) { $o.Minutes = [int]$j.Minutes }
    } catch {}
    $o
}
function Save-Opt($o) {
    try { $o | ConvertTo-Json | Set-Content -LiteralPath $settings -Encoding UTF8 } catch {}
}
# kontrolki "raport automatyczny" (wspólne dla okna opcji i okna głównego)
function Add-AutoControls($parent, [int]$x, [int]$y, $o) {
    $c = @{}
    $c.Exit = New-Object System.Windows.Forms.CheckBox
    $c.Exit.Text = 'Raport automatycznie po zamknięciu testowanego programu'
    $c.Exit.Location = New-Object System.Drawing.Point($x, $y); $c.Exit.Size = '440,24'; $c.Exit.Checked = $o.AutoExit
    $c.Every = New-Object System.Windows.Forms.CheckBox
    $c.Every.Text = 'Raport automatycznie co'
    $c.Every.Location = New-Object System.Drawing.Point($x, ($y + 26)); $c.Every.Size = '170,24'; $c.Every.Checked = $o.Every
    $c.Num = New-Object System.Windows.Forms.NumericUpDown
    $c.Num.Minimum = 1; $c.Num.Maximum = 120; $c.Num.Value = [Math]::Min(120, [Math]::Max(1, $o.Minutes))
    $c.Num.Location = New-Object System.Drawing.Point(($x + 172), ($y + 26)); $c.Num.Size = '55,24'; $c.Num.Enabled = $o.Every
    $c.Lbl = New-Object System.Windows.Forms.Label
    $c.Lbl.Text = 'min (skanowanie może dać krótkie przycięcia)'
    $c.Lbl.Location = New-Object System.Drawing.Point(($x + 232), ($y + 29)); $c.Lbl.AutoSize = $true
    $num = $c.Num
    $c.Every.Add_CheckedChanged({ $num.Enabled = $this.Checked }.GetNewClosure())
    $parent.Controls.AddRange(@($c.Exit, $c.Every, $c.Num, $c.Lbl))
    $c
}
function Test-Runnable([string]$p) {
    $p -and (Test-Path -LiteralPath $p -PathType Leaf) -and ([IO.Path]::GetExtension($p) -in '.exe', '.msi')
}

# ---------------------------------------------------------------- uruchomienie testu
# plik leży na napędzie z zamontowanego obrazu ISO? -> pełna ścieżka pliku .iso, inaczej $null
function Get-IsoImage([string]$p) {
    $d = $null; try { $d = New-Object System.IO.DriveInfo ([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($p))) } catch { }
    if (-not $d -or $d.DriveType -ne [System.IO.DriveType]::CDRom) { return $null }
    $letter = $d.Name.Substring(0, 1)
    $iso = $null
    try { $iso = (Get-Volume -DriveLetter $letter -ErrorAction Stop | Get-DiskImage -ErrorAction Stop).ImagePath } catch { }
    if (-not $iso) {
        try { $iso = (Get-CimInstance -Namespace root/Microsoft/Windows/Storage -ClassName MSFT_DiskImage -ErrorAction Stop | Where-Object { $_.Attached -and $_.ImagePath -and ((Get-DiskImage -ImagePath $_.ImagePath | Get-Volume -ErrorAction SilentlyContinue).DriveLetter -eq $letter) } | Select-Object -First 1).ImagePath } catch { }
    }
    if ($iso -and (Test-Path -LiteralPath $iso)) { return $iso }
    return $null
}
$isoFolderText = 'Plik z obrazu ISO - podłączę cały obraz (tylko do odczytu)'
function Start-Run([string]$File, $o) {
    $Internet = [bool]$o.Internet; $WholeFolder = [bool]$o.Folder
    $name = [IO.Path]::GetFileName($File)
    $full = [IO.Path]::GetFullPath($File)
    $appDir = $null; $rel = $null
    # plik z obrazu ISO: zawsze cały obraz, bez pytania o folder (piaskownica montuje ISO u siebie)
    $isoImg = Get-IsoImage $full
    if ($isoImg) { $WholeFolder = $true }
    if ($WholeFolder) {
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = "Wybierz folder, który ma być widoczny w piaskownicy (tylko do odczytu). Musi zawierać $name. Domyślnie: folder pliku."
        $dlg.SelectedPath = Split-Path -Parent $full
        $dlg.ShowNewFolderButton = $false
        if ($isoImg) { $appDir = $full.Substring(0, 2) }
        while (-not $isoImg) {
            if ($dlg.ShowDialog($owner) -ne 'OK') { return $null }
            $appDir = $dlg.SelectedPath.TrimEnd('\')
            if (-not $full.StartsWith($appDir + '\', [StringComparison]::OrdinalIgnoreCase)) {
                [void][System.Windows.Forms.MessageBox]::Show($owner, "Wybrany folder nie zawiera pliku:`n$full", 'SebSandbox')
                continue
            }
            $downloads = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
            if ($appDir.Length -le 2 -or $appDir -ieq $downloads.TrimEnd('\')) {
                $q = [System.Windows.Forms.MessageBox]::Show($owner, "Wybrałeś $appDir\ - cały ten folder będzie widoczny w piaskownicy. Kontynuować?", 'SebSandbox', 'YesNo', 'Warning')
                if ($q -ne 'Yes') { continue }
            }
            break
        }
        $rel = $full.Substring($appDir.Length + 1)
        if ($appDir.Length -le 2) { $appDir += '\' }
    }

    $safe = $name -replace '[^\w\.\-]', '_'
    $run  = Join-Path $runsDir ('{0}_{1}' -f (Get-Date -Format 'yyyyMMdd_HHmmss'), $safe)
    $in   = Join-Path $run 'In'
    $out  = Join-Path $run 'Out'
    New-Item -ItemType Directory -Path $in, $out -Force | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding $true

    # przycisk główny myszy w piaskownicy = jak na tym komputerze (SM_SWAPBUTTON = 23)
    $swap = if ([SebSbHost.Native]::GetSystemMetrics(23) -ne 0) { '1' } else { '0' }
    [IO.File]::WriteAllText((Join-Path $in 'mouse.txt'), $swap, $utf8)
    # raport automatyczny: po zamknięciu programu i/lub co N minut (0 = wyłączone)
    $min = if ($o.Every) { [int]$o.Minutes } else { 0 }
    [IO.File]::WriteAllText((Join-Path $in 'auto.txt'), "exit=$(if ($o.AutoExit) { 1 } else { 0 });minutes=$min", $utf8)

    $extra = ''
    if ($WholeFolder) {
        [IO.File]::WriteAllText((Join-Path $in 'target.txt'), $rel, $utf8)
        # Windows Sandbox nie umie podłączyć napędu CD/DVD ani zamontowanego ISO (błąd "Value does not fall within
        # the expected range"). Dla ISO: podłączamy folder z plikiem .iso, a piaskownica montuje go u siebie (Inside.ps1).
        if ($isoImg) {
            $iso = $isoImg
            $sub = $appDir.Substring(2).Trim('\')
            [IO.File]::WriteAllText((Join-Path $in 'iso.txt'), ([IO.Path]::GetFileName($iso) + '|' + $sub), $utf8)
            $extra += "<MappedFolder><HostFolder>$(Esc (Split-Path -Parent $iso))</HostFolder><SandboxFolder>C:\Test\Iso</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>"
            $appDir = $null
        } else {
            $drv = $null; try { $drv = New-Object System.IO.DriveInfo ([IO.Path]::GetPathRoot($appDir)) } catch { }
            if ($drv -and $drv.DriveType -eq [System.IO.DriveType]::CDRom) {
                # prawdziwa płyta (bez pliku .iso) - kopiujemy wybrany folder do folderu testu
                $copy = Join-Path $run 'App'
                $mb = [math]::Round(((Get-ChildItem -LiteralPath $appDir -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum / 1MB))
                $wait = New-Object System.Windows.Forms.Form
                $wait.Text = 'SebSandbox'; $wait.TopMost = $true; $wait.Size = '460,120'; $wait.StartPosition = 'CenterScreen'; $wait.FormBorderStyle = 'FixedDialog'; $wait.ControlBox = $false
                $wl = New-Object System.Windows.Forms.Label; $wl.Dock = 'Fill'; $wl.TextAlign = 'MiddleCenter'
                $wl.Text = "$appDir to napęd CD bez pliku ISO - Windows Sandbox nie umie go podłączyć.`nKopiuję $mb MB do folderu testu..."
                $wait.Controls.Add($wl); $wait.Show(); $wait.Refresh()
                robocopy $appDir $copy /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
                $rc = $LASTEXITCODE
                $wait.Close()
                if ($rc -ge 8) { [void][System.Windows.Forms.MessageBox]::Show("Kopiowanie z $appDir nie powiodło się (robocopy $rc).", 'SebSandbox'); return $null }
                $appDir = $copy
            }
        }
        if ($appDir) { $extra += "<MappedFolder><HostFolder>$(Esc $appDir)</HostFolder><SandboxFolder>C:\Test\App</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>" }
    } else {
        Copy-Item -LiteralPath $full -Destination (Join-Path $in $safe)
    }
    if (Test-Path -LiteralPath $kit) {
        $extra += "<MappedFolder><HostFolder>$(Esc $kit)</HostFolder><SandboxFolder>C:\Test\Kit</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>"
    }
    $net = if ($Internet) { 'Enable' } else { 'Disable' }
    $wsb = @"
<Configuration>
  <vGPU>Enable</vGPU>
  <MemoryInMB>8192</MemoryInMB>
  <Networking>$net</Networking>
  <ClipboardRedirection>Disable</ClipboardRedirection>
  <AudioInput>Disable</AudioInput>
  <VideoInput>Disable</VideoInput>
  <PrinterRedirection>Disable</PrinterRedirection>
  <MappedFolders>
    <MappedFolder><HostFolder>$(Esc $in)</HostFolder><SandboxFolder>C:\Test\In</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>
    <MappedFolder><HostFolder>$(Esc $tools)</HostFolder><SandboxFolder>C:\Test\Tools</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>
    <MappedFolder><HostFolder>$(Esc $out)</HostFolder><SandboxFolder>C:\Test\Out</SandboxFolder><ReadOnly>false</ReadOnly></MappedFolder>
    $extra
  </MappedFolders>
  <LogonCommand>
    <Command>powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\Test\Tools\Inside.ps1</Command>
  </LogonCommand>
</Configuration>
"@
    $wsbPath = Join-Path $run 'test.wsb'
    [IO.File]::WriteAllText($wsbPath, $wsb, (New-Object System.Text.UTF8Encoding $false))
    $mode = if ($Internet) { 'z internetem' } else { 'bez internetu' }
    if ($WholeFolder) { $mode += ', z folderem' }
    [IO.File]::WriteAllText((Join-Path $run 'info.txt'), "$full`r`n$mode", $utf8)

    try { Start-Process -FilePath $wsbPath -ErrorAction Stop }
    catch {
        [void](Msg "Nie udało się uruchomić Windows Sandbox. Sprawdź, czy funkcja jest włączona (instalator SebSandbox to sprawdza).`n`n$($_.Exception.Message)" 'OK' 'Error')
        Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue
        return $null
    }
    $run
}

# ---------------------------------------------------------------- konsola w piaskownicy z folderem (pełny dostęp)
function Start-ConsoleRun([string]$Dir, [bool]$Internet) {
    $full = [IO.Path]::GetFullPath($Dir)
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    $leaf = if ($full.Length -le 3) { 'Dysk_' + $full.Substring(0, 1) } else { Split-Path -Leaf $full }
    $safe = $leaf -replace '[^\w\.\-]', '_'
    $run  = Join-Path $runsDir ('{0}_konsola_{1}' -f (Get-Date -Format 'yyyyMMdd_HHmmss'), $safe)
    $in   = Join-Path $run 'In'
    New-Item -ItemType Directory -Path $in -Force | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding $true
    $sbDir = "C:\Users\WDAGUtilityAccount\Desktop\$leaf"
    $swap = if ([SebSbHost.Native]::GetSystemMetrics(23) -ne 0) { '1' } else { '0' }
    [IO.File]::WriteAllText((Join-Path $in 'mouse.txt'), $swap, $utf8)
    [IO.File]::WriteAllText((Join-Path $in 'console.txt'), $sbDir, $utf8)
    $net = if ($Internet) { 'Enable' } else { 'Disable' }
    $wsb = @"
<Configuration>
  <vGPU>Enable</vGPU>
  <MemoryInMB>8192</MemoryInMB>
  <Networking>$net</Networking>
  <ClipboardRedirection>Disable</ClipboardRedirection>
  <AudioInput>Disable</AudioInput>
  <VideoInput>Disable</VideoInput>
  <PrinterRedirection>Disable</PrinterRedirection>
  <MappedFolders>
    <MappedFolder><HostFolder>$(Esc $in)</HostFolder><SandboxFolder>C:\Test\In</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>
    <MappedFolder><HostFolder>$(Esc $tools)</HostFolder><SandboxFolder>C:\Test\Tools</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>
    <MappedFolder><HostFolder>$(Esc $full)</HostFolder><SandboxFolder>$(Esc $sbDir)</SandboxFolder><ReadOnly>false</ReadOnly></MappedFolder>
  </MappedFolders>
  <LogonCommand>
    <Command>powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\Test\Tools\Console.ps1</Command>
  </LogonCommand>
</Configuration>
"@
    $wsbPath = Join-Path $run 'test.wsb'
    [IO.File]::WriteAllText($wsbPath, $wsb, (New-Object System.Text.UTF8Encoding $false))
    $mode = 'konsola, folder z zapisem, ' + $(if ($Internet) { 'z internetem' } else { 'bez internetu' })
    [IO.File]::WriteAllText((Join-Path $run 'info.txt'), "$full`r`n$mode", $utf8)
    try { Start-Process -FilePath $wsbPath -ErrorAction Stop }
    catch {
        [void](Msg "Nie udało się uruchomić Windows Sandbox. Sprawdź, czy funkcja jest włączona (instalator SebSandbox to sprawdza).`n`n$($_.Exception.Message)" 'OK' 'Error')
        Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue
        return $null
    }
    $run
}

# ---------------------------------------------------------------- zabieranie zainstalowanego programu z piaskownicy
$takeDirs = @{ Games = 'E:\Games'; Programs = 'E:\Programs' }
function Select-TakeDest([bool]$game) {
    $f = New-Object System.Windows.Forms.Form
    $f.Text = 'SebSandbox'; $f.Font = $font; $f.TopMost = $true; $f.StartPosition = 'CenterScreen'
    $f.Size = New-Object System.Drawing.Size(520, 170); $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false; $f.MinimizeBox = $false
    $l = New-Object System.Windows.Forms.Label
    $l.Location = '15,15'; $l.Size = '480,40'
    $l.Text = "Dokąd przenieść zainstalowany program?$(if ($game) { '  (wygląda na grę)' })"
    $bg = New-Object System.Windows.Forms.Button; $bg.Text = "Games  ($($takeDirs.Games))"; $bg.Location = '15,65'; $bg.Size = '170,32'; $bg.DialogResult = 'Yes'
    $bp = New-Object System.Windows.Forms.Button; $bp.Text = "Programs  ($($takeDirs.Programs))"; $bp.Location = '195,65'; $bp.Size = '190,32'; $bp.DialogResult = 'No'
    $bc = New-Object System.Windows.Forms.Button; $bc.Text = 'Anuluj'; $bc.Location = '395,65'; $bc.Size = '95,32'; $bc.DialogResult = 'Cancel'
    $f.Controls.AddRange(@($l, $bg, $bp, $bc))
    $f.AcceptButton = $(if ($game) { $bg } else { $bp }); $f.CancelButton = $bc
    $f.Add_Shown({ $f.AcceptButton.Focus() })
    $r = $f.ShowDialog()
    if ($r -eq 'Yes') { return $takeDirs.Games }
    if ($r -eq 'No') { return $takeDirs.Programs }
    return $null
}

# Nazwy w done.txt pochodzą z piaskownicy, więc są niezaufane. Zwraca ścieżkę tylko dla zwykłego folderu
# leżącego bezpośrednio w Out\Take; ścieżki, "..", pliki i dowiązania (junction/symlink) dają $null.
function Get-TakeSource([string]$takeDir, [string]$n) {
    if ($n -match '[\\/:*?"<>|\x00-\x1f]' -or $n -match '[ .]$') { return $null }
    $link = [IO.FileAttributes]::ReparsePoint
    try {
        $root = Get-Item -LiteralPath $takeDir -Force -ErrorAction Stop
        $item = Get-Item -LiteralPath (Join-Path $takeDir $n) -Force -ErrorAction Stop
    } catch { return $null }
    if (-not $root.PSIsContainer -or ($root.Attributes -band $link)) { return $null }
    if (-not $item.PSIsContainer -or ($item.Attributes -band $link)) { return $null }
    $item.FullName
}

# ---------------------------------------------------------------- okno raportu
function Show-ReportWindow([string]$run, [switch]$Background) {
    $report = Join-Path $run 'Out\raport.txt'
    $info   = @('', '')
    try { $info = [IO.File]::ReadAllLines((Join-Path $run 'info.txt')) } catch {}
    $title  = if ($info[0]) { [IO.Path]::GetFileName($info[0]) } else { Split-Path -Leaf $run }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "SebSandbox - $title $(if ($info[1]) { "($($info[1]))" })"
    $form.Size = New-Object System.Drawing.Size(1100, 750)
    $form.StartPosition = 'CenterScreen'
    $form.Font = $font
    if ($appIcon) { $form.Icon = $appIcon }
    # nowy test: okno raportu startuje zminimalizowane, żeby nie zasłaniać piaskownicy;
    # gdy pojawi się raport, przycisk na pasku zadań zamiga
    if ($Background) { $form.WindowState = 'Minimized'; $form.ShowInTaskbar = $true }

    $status = New-Object System.Windows.Forms.Label
    $status.Dock = 'Top'
    $status.Height = 28
    $status.TextAlign = 'MiddleLeft'
    $status.Text = "  Raport pojawi się tutaj po kliknięciu 'Zrób raport' w piaskownicy."

    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true; $box.ReadOnly = $true; $box.ScrollBars = 'Both'; $box.WordWrap = $false; $box.Dock = 'Fill'
    $box.Font = New-Object System.Drawing.Font('Consolas', 9)

    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.Dock = 'Bottom'; $panel.Height = 42; $panel.FlowDirection = 'RightToLeft'

    $add = {
        param([string]$text, [scriptblock]$action)
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $text; $b.AutoSize = $true; $b.Add_Click($action)
        $panel.Controls.Add($b) | Out-Null
    }
    & $add 'Zamknij (zostaw folder testu)' { $form.Close() }
    & $add 'Usuń folder testu i zamknij' {
        if (-not (Test-Path -LiteralPath $run)) { $form.Close(); return }
        if ((Msg "Usunąć folder testu?`n$run`n`nNajpierw zamknij okno Windows Sandbox." 'YesNo' 'Question') -ne 'Yes') { return }
        try { Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction Stop } catch {}
        if (Test-Path -LiteralPath $run) { [void](Msg 'Folder testu jest jeszcze używany. Zamknij okno Windows Sandbox i kliknij ponownie.') }
        else { $form.Close() }
    }
    & $add 'Kopiuj zawartość logu' {
        if (-not (Test-Path -LiteralPath $report)) { [void](Msg "Brak raportu. Najpierw kliknij 'Zrób raport' w piaskownicy."); return }
        Set-Clipboard -Value ([IO.File]::ReadAllText($report))
        $status.Text = '  Zawartość raportu skopiowana do schowka.'
    }
    & $add 'Zabierz program (Games / Programs)' {
        if (-not (Test-Path -LiteralPath $report)) { [void](Msg "Brak raportu. Najpierw kliknij 'Zrób raport' w piaskownicy i sprawdź go."); return }
        $rep = ''; try { $rep = [IO.File]::ReadAllText($report) } catch {}
        $isGame = $rep -match 'UnityPlayer\.dll|GameAssembly\.dll|\\Engine\\Binaries\\|steam_api|EOSSDK|galaxy64\.dll|\\Games?\\'
        $dest = Select-TakeDest $isGame
        if (-not $dest) { return }
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        $take.Id = Get-Date -Format 'yyyyMMddHHmmssfff'; $take.Dest = $dest; $take.Btn = $this; $take.Start = Get-Date
        try { [IO.File]::WriteAllText((Join-Path $run 'In\take.txt'), $take.Id) }
        catch { [void](Msg "Nie udało się wysłać polecenia do piaskownicy.`n$($_.Exception.Message)" 'OK' 'Warning'); return }
        $this.Enabled = $false
        $status.Text = "  Piaskownica kopiuje zainstalowany program do Out - nie zamykaj jej. Potem przeniosę go do $dest."
        $takeTimer.Start()
    }
    & $add 'Otwórz folder Out' {
        $o = Join-Path $run 'Out'
        if (Test-Path -LiteralPath $o) { Start-Process explorer.exe -ArgumentList "`"$o`"" }
        else { [void](Msg 'Folder Out tego testu już nie istnieje.') }
    }
    & $add 'Otwórz folder testu' {
        if (Test-Path -LiteralPath $run) { Start-Process explorer.exe -ArgumentList "`"$run`"" }
        else { [void](Msg 'Folder testu został już usunięty.') }
    }

    $take = @{ Id = $null; Dest = $null; Btn = $null; Start = $null }
    $takeTimer = New-Object System.Windows.Forms.Timer
    $takeTimer.Interval = 1500
    $takeTimer.Add_Tick({
        $doneFile = Join-Path $run 'Out\Take\done.txt'
        $d = $null
        if (Test-Path -LiteralPath $doneFile) { try { $d = [IO.File]::ReadAllText($doneFile).Trim() } catch {} }
        if (-not $d -or -not $d.StartsWith($take.Id + '|')) {
            if (((Get-Date) - $take.Start).TotalSeconds -gt 20 -and -not (Test-Path -LiteralPath (Join-Path $run 'Out\Take'))) {
                $takeTimer.Stop(); $take.Btn.Enabled = $true
                $status.Text = '  Piaskownica nie odpowiada.'
                [void](Msg "Piaskownica nie zaczęła kopiowania. Czy jest jeszcze otwarta? Ten test mógł być uruchomiony starszą wersją SebSandbox - wtedy zabieranie nie działa." 'OK' 'Warning')
            }
            return
        }
        $takeTimer.Stop(); $take.Btn.Enabled = $true
        $parts = $d.Split('|', 3)
        if ($parts[1] -ne 'ok') { $status.Text = '  Zabieranie nie powiodło się.'; [void](Msg "Piaskownica nie skopiowała programu:`n$($parts[2])" 'OK' 'Warning'); return }
        $moved = @()
        foreach ($n in ($parts[2] -split ';' | Where-Object { $_ })) {
            $src = Get-TakeSource (Join-Path $run 'Out\Take') $n
            if (-not $src) { [void](Msg "Pominięto niedozwolony element z piaskownicy (przenoszę tylko zwykłe foldery):`n$n" 'OK' 'Warning'); continue }
            $dst = Join-Path $take.Dest $n
            if (Test-Path -LiteralPath $dst) { $dst = "$dst (piaskownica $(Get-Date -Format 'yyyy-MM-dd HHmm'))" }
            try { Move-Item -LiteralPath $src -Destination $dst -ErrorAction Stop; $moved += $dst }
            catch { [void](Msg "Nie udało się przenieść $n do $($take.Dest):`n$($_.Exception.Message)" 'OK' 'Warning') }
        }
        Remove-Item -LiteralPath $doneFile -Force -ErrorAction SilentlyContinue
        if ($moved) {
            $status.Text = '  Przeniesiono: ' + ($moved -join ', ')
            # /select tylko zaznacza element; sama ścieżka do pliku uruchomiłaby go na tym komputerze
            Start-Process explorer.exe -ArgumentList "/select,`"$($moved[0])`""
        } else { $status.Text = '  Niczego nie przeniesiono.' }
    })
    $form.Add_FormClosed({ $takeTimer.Stop() })

    $state = @{ Last = [datetime]::MinValue }
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 2000
    $tick = {
        if (Test-Path -LiteralPath $report) {
            $t = (Get-Item -LiteralPath $report).LastWriteTime
            if ($t -ne $state.Last) {
                try {
                    $box.Text = [IO.File]::ReadAllText($report)
                    $state.Last = $t
                    $status.Text = "  Raport z $($t.ToString('HH:mm:ss')). Kolejny raport możesz zrobić w piaskownicy."
                    if ($form.IsHandleCreated -and $form.WindowState -eq 'Minimized') { [void][SebSbHost.Native]::FlashWindow($form.Handle, $true) }
                } catch {}
            }
        }
    }
    $timer.Add_Tick($tick)
    $timer.Start()
    & $tick

    $form.Controls.Add($box); $form.Controls.Add($panel); $form.Controls.Add($status)
    $form.Add_FormClosed({ $timer.Stop() })
    [void]$form.ShowDialog()
}

# ---------------------------------------------------------------- tryb: folder wskazany (konsola w piaskownicy)
if ($Folder) {
    $Folder = $Folder.Trim().Trim('"')
    if ($Folder -match '^[A-Za-z]:$') { $Folder += '\' }
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { [void](Msg "To nie jest folder:`n$Folder" 'OK' 'Warning'); exit }
    $Folder = [IO.Path]::GetFullPath($Folder)
    $opt = Get-Opt
    $cf = New-Object System.Windows.Forms.Form
    $cf.Text = 'SebSandbox - konsola'; $cf.Font = $font
    if ($appIcon) { $cf.Icon = $appIcon }
    $cf.Size = New-Object System.Drawing.Size(560, 230)
    $cf.StartPosition = 'CenterScreen'; $cf.FormBorderStyle = 'FixedDialog'; $cf.MaximizeBox = $false; $cf.MinimizeBox = $false; $cf.TopMost = $true
    $l1 = New-Object System.Windows.Forms.Label
    $l1.Text = "Folder: $Folder"; $l1.Location = '15,15'; $l1.Size = '520,20'; $l1.AutoEllipsis = $true
    $l2 = New-Object System.Windows.Forms.Label
    $l2.Text = "Pełny dostęp: zmiany zrobione w piaskownicy w tym folderze (zapis, usuwanie) trafiają do prawdziwego folderu na komputerze. W piaskownicy folder jest na pulpicie, konsola PowerShell otworzy się w nim."
    $l2.Location = '15,40'; $l2.Size = '520,50'; $l2.ForeColor = [System.Drawing.Color]::DarkRed
    $cbNet3 = New-Object System.Windows.Forms.CheckBox
    $cbNet3.Text = 'Internet'; $cbNet3.Location = '15,95'; $cbNet3.Size = '430,24'; $cbNet3.Checked = $opt.Internet
    $bRun3 = New-Object System.Windows.Forms.Button
    $bRun3.Text = 'Uruchom'; $bRun3.Location = '15,140'; $bRun3.Size = '110,30'; $bRun3.DialogResult = 'OK'
    $bCancel3 = New-Object System.Windows.Forms.Button
    $bCancel3.Text = 'Anuluj'; $bCancel3.Location = '425,140'; $bCancel3.Size = '100,30'; $bCancel3.DialogResult = 'Cancel'
    $cf.Controls.AddRange(@($l1, $l2, $cbNet3, $bRun3, $bCancel3))
    $cf.AcceptButton = $bRun3; $cf.CancelButton = $bCancel3
    if ($cf.ShowDialog() -ne 'OK') { exit }
    $downloads = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
    if ($Folder.Length -le 3 -or $Folder.TrimEnd('\') -ieq $downloads.TrimEnd('\')) {
        if ((Msg "Wybrałeś $Folder - piaskownica dostanie pełny dostęp (zapis i usuwanie) do całego tego folderu. Kontynuować?" 'YesNo' 'Warning') -ne 'Yes') { exit }
    }
    [void](Start-ConsoleRun $Folder $cbNet3.Checked)
    exit
}

# ---------------------------------------------------------------- tryb: plik wskazany (menu kontekstowe)
if ($Path) {
    if (-not (Test-Runnable $Path)) { [void](Msg "To nie jest plik .exe ani .msi:`n$Path" 'OK' 'Warning'); exit }
    $opt = Get-Opt
    $of = New-Object System.Windows.Forms.Form
    $of.Text = 'SebSandbox'; $of.Font = $font
    if ($appIcon) { $of.Icon = $appIcon }
    $of.Size = New-Object System.Drawing.Size(560, 285)
    $of.StartPosition = 'CenterScreen'; $of.FormBorderStyle = 'FixedDialog'; $of.MaximizeBox = $false; $of.MinimizeBox = $false; $of.TopMost = $true

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = "Plik: $([IO.Path]::GetFileName($Path))"; $lbl.Location = '15,15'; $lbl.Size = '430,20'
    $cbNet = New-Object System.Windows.Forms.CheckBox
    $cbNet.Text = 'Internet (program może łączyć się z siecią)'; $cbNet.Location = '15,45'; $cbNet.Size = '430,24'; $cbNet.Checked = $opt.Internet
    $cbFolder = New-Object System.Windows.Forms.CheckBox
    $cbFolder.Text = 'Podłącz folder programu (wybierzesz który, tylko do odczytu)'; $cbFolder.Location = '15,72'; $cbFolder.Size = '430,24'; $cbFolder.Checked = $opt.Folder
    $isIso = [bool](Get-IsoImage $Path)
    if ($isIso) { $cbFolder.Checked = $true; $cbFolder.Enabled = $false; $cbFolder.Text = $isoFolderText }

    $bRun = New-Object System.Windows.Forms.Button
    $auto = Add-AutoControls $of 15 102 $opt
    $bRun.Text = 'Uruchom'; $bRun.Location = '15,195'; $bRun.Size = '110,30'; $bRun.DialogResult = 'OK'
    $bClean = New-Object System.Windows.Forms.Button
    $bClean.Text = 'Wyczyść stare testy'; $bClean.Location = '135,195'; $bClean.Size = '160,30'
    $bClean.Add_Click({ & (Join-Path $root 'Clean-Runs.ps1') })
    $bCancel = New-Object System.Windows.Forms.Button
    $bCancel.Text = 'Anuluj'; $bCancel.Location = '425,195'; $bCancel.Size = '100,30'; $bCancel.DialogResult = 'Cancel'

    $of.Controls.AddRange(@($lbl, $cbNet, $cbFolder, $bRun, $bClean, $bCancel))
    $of.AcceptButton = $bRun; $of.CancelButton = $bCancel
    if ($of.ShowDialog() -ne 'OK') { exit }
    $o = @{ Internet = $cbNet.Checked; Folder = $(if ($isIso) { $opt.Folder } else { $cbFolder.Checked }); AutoExit = $auto.Exit.Checked; Every = $auto.Every.Checked; Minutes = [int]$auto.Num.Value }
    Save-Opt $o
    $run = Start-Run $Path $o
    if ($run) { Show-ReportWindow $run -Background }
    exit
}

# ---------------------------------------------------------------- tryb: okno główne
$opt = Get-Opt
$mf = New-Object System.Windows.Forms.Form
$mf.Text = 'SebSandbox'; $mf.Font = $font
if ($appIcon) { $mf.Icon = $appIcon }
$mf.Size = New-Object System.Drawing.Size(860, 620)
$mf.MinimumSize = New-Object System.Drawing.Size(640, 460)
$mf.StartPosition = 'CenterScreen'
$mf.AllowDrop = $true

$grp = New-Object System.Windows.Forms.GroupBox
$grp.Text = 'Nowy test'; $grp.Dock = 'Top'; $grp.Height = 220; $grp.Padding = '10,8,10,8'

$tbFile = New-Object System.Windows.Forms.TextBox
$tbFile.Location = '15,28'; $tbFile.Size = '560,24'; $tbFile.Anchor = 'Top,Left,Right'
$tbFile.Text = 'Przeciągnij tu plik .exe / .msi albo kliknij "Wybierz plik..."'
$tbFile.ForeColor = [System.Drawing.Color]::Gray; $tbFile.ReadOnly = $true
$bPick = New-Object System.Windows.Forms.Button
$bPick.Text = 'Wybierz plik...'; $bPick.Location = '585,26'; $bPick.Size = '130,28'; $bPick.Anchor = 'Top,Right'

$cbNet2 = New-Object System.Windows.Forms.CheckBox
$cbNet2.Text = 'Internet (program może łączyć się z siecią)'; $cbNet2.Location = '15,62'; $cbNet2.Size = '500,24'; $cbNet2.Checked = $opt.Internet
$cbFolder2 = New-Object System.Windows.Forms.CheckBox
$cbFolder2.Text = 'Podłącz folder programu (wybierzesz który, tylko do odczytu)'; $cbFolder2.Location = '15,88'; $cbFolder2.Size = '500,24'; $cbFolder2.Checked = $opt.Folder

$bGo = New-Object System.Windows.Forms.Button
$bGo.Text = 'Uruchom w piaskownicy'; $bGo.Location = '15,175'; $bGo.Size = '200,32'; $bGo.Enabled = $false
$bGo.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$grp.Controls.AddRange(@($tbFile, $bPick, $cbNet2, $cbFolder2, $bGo))
$auto2 = Add-AutoControls $grp 15 116 $opt

$lblRuns = New-Object System.Windows.Forms.Label
$lblRuns.Text = '  Ostatnie testy (dwuklik = raport)'; $lblRuns.Dock = 'Top'; $lblRuns.Height = 26; $lblRuns.TextAlign = 'BottomLeft'

$lv = New-Object System.Windows.Forms.ListView
$lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.MultiSelect = $false; $lv.Dock = 'Fill'; $lv.HideSelection = $false
[void]$lv.Columns.Add('Data', 140); [void]$lv.Columns.Add('Plik', 260); [void]$lv.Columns.Add('Tryb', 190); [void]$lv.Columns.Add('Raport', 70)

$bp = New-Object System.Windows.Forms.FlowLayoutPanel
$bp.Dock = 'Bottom'; $bp.Height = 44; $bp.FlowDirection = 'RightToLeft'; $bp.Padding = '5,5,5,5'
$bClose = New-Object System.Windows.Forms.Button; $bClose.Text = 'Zamknij'; $bClose.AutoSize = $true
$bCleanAll = New-Object System.Windows.Forms.Button; $bCleanAll.Text = 'Wyczyść stare testy'; $bCleanAll.AutoSize = $true
$bDel = New-Object System.Windows.Forms.Button; $bDel.Text = 'Usuń zaznaczony'; $bDel.AutoSize = $true
$bOpenDir = New-Object System.Windows.Forms.Button; $bOpenDir.Text = 'Otwórz folder'; $bOpenDir.AutoSize = $true
$bShow = New-Object System.Windows.Forms.Button; $bShow.Text = 'Pokaż raport'; $bShow.AutoSize = $true
$bp.Controls.AddRange(@($bClose, $bCleanAll, $bDel, $bOpenDir, $bShow))

$mf.Controls.Add($lv); $mf.Controls.Add($lblRuns); $mf.Controls.Add($bp); $mf.Controls.Add($grp)

$sel = @{ File = $null }
function Set-File([string]$p) {
    if (-not (Test-Runnable $p)) { [void](Msg "To nie jest plik .exe ani .msi:`n$p" 'OK' 'Warning'); return }
    $sel.File = $p
    if (Get-IsoImage $p) {
        if ($cbFolder2.Enabled) { $sel.FolderUser = $cbFolder2.Checked }
        $cbFolder2.Checked = $true; $cbFolder2.Enabled = $false; $cbFolder2.Text = $isoFolderText
    } elseif (-not $cbFolder2.Enabled) {
        $cbFolder2.Enabled = $true; $cbFolder2.Checked = [bool]$sel.FolderUser; $cbFolder2.Text = 'Podłącz folder programu (wybierzesz który, tylko do odczytu)'
    }
    $tbFile.Text = $p; $tbFile.ForeColor = [System.Drawing.SystemColors]::WindowText
    $bGo.Enabled = $true
}
function Update-Runs {
    $lv.Items.Clear()
    if (-not (Test-Path -LiteralPath $runsDir)) { return }
    foreach ($d in (Get-ChildItem -LiteralPath $runsDir -Directory | Sort-Object Name -Descending)) {
        $date = ''
        if ($d.Name -match '^(\d{8}_\d{6})_') { try { $date = [datetime]::ParseExact($Matches[1], 'yyyyMMdd_HHmmss', $null).ToString('yyyy-MM-dd HH:mm') } catch {} }
        $info = @('', '')
        try { $info = [IO.File]::ReadAllLines((Join-Path $d.FullName 'info.txt')) } catch {}
        $file = if ($info[0]) { [IO.Path]::GetFileName($info[0]) } else { $d.Name -replace '^\d{8}_\d{6}_', '' }
        $has  = if (Test-Path -LiteralPath (Join-Path $d.FullName 'Out\raport.txt')) { 'tak' } else { 'nie' }
        $it = New-Object System.Windows.Forms.ListViewItem($date)
        [void]$it.SubItems.Add($file); [void]$it.SubItems.Add([string]$info[1]); [void]$it.SubItems.Add($has)
        $it.Tag = $d.FullName
        [void]$lv.Items.Add($it)
    }
}
function Get-SelRun { if ($lv.SelectedItems.Count) { $lv.SelectedItems[0].Tag } else { $null } }

$bPick.Add_Click({
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Filter = 'Programy (*.exe;*.msi)|*.exe;*.msi'
    $d.Title = 'Wybierz program do testu'
    if ($d.ShowDialog($mf) -eq 'OK') { Set-File $d.FileName }
})
$mf.Add_DragEnter({ param($s, $e) if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = 'Copy' } })
$mf.Add_DragDrop({ param($s, $e) $f = $e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop); if ($f) { Set-File $f[0] } })
$bGo.Add_Click({
    if (-not $sel.File) { return }
    $o = @{ Internet = $cbNet2.Checked; Folder = $(if ($cbFolder2.Enabled) { $cbFolder2.Checked } else { [bool]$sel.FolderUser }); AutoExit = $auto2.Exit.Checked; Every = $auto2.Every.Checked; Minutes = [int]$auto2.Num.Value }
    Save-Opt $o
    $r = Start-Run $sel.File $o
    Update-Runs
    if ($r) {
        $mf.WindowState = 'Minimized'
        Show-ReportWindow $r -Background
        $mf.WindowState = 'Normal'; $mf.Activate()
        Update-Runs
    }
})
$bShow.Add_Click({ $r = Get-SelRun; if ($r) { Show-ReportWindow $r; Update-Runs } })
$lv.Add_DoubleClick({ $r = Get-SelRun; if ($r) { Show-ReportWindow $r; Update-Runs } })
$bOpenDir.Add_Click({ $r = Get-SelRun; if ($r -and (Test-Path -LiteralPath $r)) { Start-Process explorer.exe -ArgumentList "`"$r`"" } })
$bDel.Add_Click({
    $r = Get-SelRun
    if (-not $r) { return }
    if ((Msg "Usunąć ten test?`n$r" 'YesNo' 'Question') -ne 'Yes') { return }
    try { Remove-Item -LiteralPath $r -Recurse -Force -ErrorAction Stop } catch {}
    if (Test-Path -LiteralPath $r) { [void](Msg 'Folder testu jest jeszcze używany. Zamknij okno Windows Sandbox i spróbuj ponownie.') }
    Update-Runs
})
$bCleanAll.Add_Click({ & (Join-Path $root 'Clean-Runs.ps1'); Update-Runs })
$bClose.Add_Click({ $mf.Close() })

Update-Runs
[void]$mf.ShowDialog()
