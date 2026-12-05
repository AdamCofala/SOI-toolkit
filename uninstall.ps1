#!/bin/bash

######################################################
#
# Skrypt przygotowany do pracy prekompilowanym jądrem WSL
# z obrazem minixa oraz emulatorem qemu na laboratorium SOI
# 
# Copyright 2026, Adam Cofała <otwockadam@gmail.com>
#
######################################################

<#
.SYNOPSIS
    SOI Toolkit - deinstalator. Przywraca stan sprzed uruchomienia install.ps1.

.DESCRIPTION
    Kroki:
      1. usuwa dystrybucje WSL (po potwierdzeniu - kasuje to pliki w srodku),
      2. przywraca .wslconfig: odkomentowuje poprzednie jadro zakomentowane przez
         instalator albo usuwa nasza linie kernel= (zawsze z kopia zapasowa),
      3. opcjonalnie usuwa plik jadra, katalog dystrybucji i pobrany obraz,
      4. restartuje WSL (wsl --shutdown).

    Uprawnienia administratora NIE sa wymagane. Skrypt trzeba uruchomic na tym
    samym koncie Windows, na ktorym dzialal install.ps1.

.PARAMETER DistroName
    Nazwa dystrybucji WSL. Domyslnie 'SOI-toolkit' (tak jak w install.ps1).

.PARAMETER KeepKernel
    Nie ruszaj jadra: .wslconfig i plik bzImage-minix zostaja bez zmian.

.PARAMETER KeepData
    Nie ruszaj danych: dystrybucja i jej katalog zostaja bez zmian.

.PARAMETER NoPause
    Nie czekaj na Enter przed zakonczeniem.

.NOTES
    Kody wyjscia:
      0 - sukces (takze gdy uzytkownik odmowil usuniecia czegos)
      1 - co najmniej jedna operacja sie nie powiodla

    Plik celowo zapisany w czystym ASCII - patrz uwaga w install.ps1.
#>

[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*$')]
    [string]$DistroName = 'SOI-toolkit',

    [switch]$KeepKernel,

    [switch]$KeepData,

    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'

# ----------------------------------------------------------------------------
# Stale (te same nazwy i wartosci co w install.ps1)
# ----------------------------------------------------------------------------
$KernelName   = 'bzImage-minix'
$PrebuildName = 'ubuntu-minix.tar.gz'

$TempDir = $env:TEMP
if (-not $TempDir) { $TempDir = [System.IO.Path]::GetTempPath().TrimEnd('\') }

$UserHome = $env:USERPROFILE
if (-not $UserHome) { $UserHome = [Environment]::GetFolderPath('UserProfile') }
if (-not $UserHome) {
    Write-Host '[ERROR] Nie mozna ustalic katalogu profilu uzytkownika (USERPROFILE).' -ForegroundColor Red
    if (-not $NoPause) { try { [void](Read-Host 'Nacisnij Enter, aby zakonczyc') } catch { } }
    exit 1
}

$WslDir     = Join-Path $UserHome 'WSL'
$KernelDest = Join-Path $WslDir $KernelName
$InstallDir = Join-Path $WslDir $DistroName
$WslConfig  = Join-Path $UserHome '.wslconfig'
$TarPath    = Join-Path $TempDir $PrebuildName
$LineWidth  = 72

# Linia-znacznik wstawiana przez install.ps1 nad zakomentowanym starym jadrem:
#   # [SOI-toolkit RRRR-MM-DD HH:MM] poprzednie jadro (zakomentowane przez instalator):
$MarkerPattern = '^\s*#\s*\[SOI-toolkit [^\]]+\] poprzednie jadro'

$script:StepNo    = 0
$script:StepTotal = 4
$script:WslExe    = $null
$script:HadErrors = $false

# ----------------------------------------------------------------------------
# Scenariusze przesledzone recznie w kodzie
# ----------------------------------------------------------------------------
#  N  Jesli dystrybucja nie jest zarejestrowana (albo nie ma wsl.exe), to [WARN]
#     i skrypt idzie dalej; kod koncowy 0.
#  O  Jesli .wslconfig zawiera znacznik i '# kernel=<stare>', to kopia, stare
#     jadro jest odkomentowane, a znacznik i nasz wpis usuniete; kod 0.
#  P  Jesli nie ma zakomentowanego starego jadra, to kopia i usuniecie tylko
#     naszej linii kernel= (gdy zostaje sam [wsl2] - usuniecie pliku); kod 0.

# ----------------------------------------------------------------------------
# Komunikaty
# ----------------------------------------------------------------------------

# Wypisuje linie z kolorowym prefiksem.
# Parametry: Tag - prefiks; Color - kolor prefiksu; Text - tresc. Zwraca: nic.
function Write-Tagged {
    param([string]$Tag, [ConsoleColor]$Color, [string]$Text)
    Write-Host ($Tag.PadRight(8)) -ForegroundColor $Color -NoNewline
    Write-Host $Text
}

# Skroty dla poszczegolnych prefiksow. Parametr: Text - tresc. Zwracaja: nic.
function Write-Info { param([string]$Text) Write-Tagged '[INFO]'  'Cyan'     $Text }
function Write-Ok   { param([string]$Text) Write-Tagged '[OK]'    'Green'    $Text }
function Write-Warn { param([string]$Text) Write-Tagged '[WARN]'  'Yellow'   $Text }
function Write-Err  { param([string]$Text) Write-Tagged '[ERROR]' 'Red'      $Text }
function Write-Log  { param([string]$Text) Write-Tagged '[LOG]'   'DarkGray' $Text }

# Wypisuje naglowek kolejnego kroku: "[STEP n/N] tekst".
# Parametr: Text - opis kroku. Zwraca: nic.
function Write-Step {
    param([string]$Text)
    $script:StepNo++
    Write-Host ''
    Write-Host ('[STEP {0}/{1}] ' -f $script:StepNo, $script:StepTotal) -ForegroundColor Cyan -NoNewline
    Write-Host $Text
}

# Wypisuje banner: linia '=', wysrodkowane teksty, linia '='.
# Parametr: Lines - teksty do wysrodkowania. Zwraca: nic.
function Write-Banner {
    param([string[]]$Lines)
    Write-Host ('=' * $LineWidth)
    foreach ($line in $Lines) {
        $pad = [int][Math]::Floor(($LineWidth - $line.Length) / 2)
        if ($pad -lt 0) { $pad = 0 }
        Write-Host ((' ' * $pad) + $line)
    }
    Write-Host ('=' * $LineWidth)
}

# Konczy skrypt: czeka na Enter (zeby okno nie zniknelo) i wychodzi z kodem.
# Parametr: Code - kod wyjscia. Nie wraca do wywolujacego.
function Pause-Exit {
    param([int]$Code = 0)
    Write-Host ''
    if ($Code -ne 0) { Write-Log ('Kod wyjscia: {0}' -f $Code) }
    if (-not $NoPause) {
        try { [void](Read-Host 'Nacisnij Enter, aby zakonczyc') } catch { }
    }
    exit $Code
}

# Zadaje pytanie tak/nie. Domyslna odpowiedz (sam Enter) to zawsze NIE.
# Parametr: Question - tresc pytania. Zwraca: $true tylko dla t/tak/y/yes.
function Read-YesNo {
    param([string]$Question)
    Write-Host '[PROMPT] ' -ForegroundColor Yellow -NoNewline
    $answer = ''
    try { $answer = Read-Host ($Question + ' [t/N]') } catch { $answer = '' }
    if ($null -eq $answer) { $answer = '' }
    return ($answer.Trim() -match '^(t|tak|y|yes)$')
}

# ----------------------------------------------------------------------------
# Funkcje pomocnicze (wspolne z install.ps1)
# ----------------------------------------------------------------------------

# Uruchamia program, przechwytuje jego wyjscie i pilnuje limitu czasu.
# Usuwa znaki NUL (wsl.exe pisze w UTF-16) i puste linie.
# Parametry: FilePath - program; Arguments - argumenty; TimeoutSec - limit czasu.
# Zwraca: obiekt { ExitCode (int, -1 = nie uruchomiono lub limit czasu),
#                  Output (string[]), TimedOut (bool) }.
function Invoke-Native {
    param([string]$FilePath, [string[]]$Arguments = @(), [int]$TimeoutSec = 120)
    $result = [pscustomobject]@{ ExitCode = -1; Output = @(); TimedOut = $false }
    $proc = $null
    try {
        $quoted = @()
        foreach ($arg in $Arguments) {
            if ($arg -match '\s') { $quoted += ('"' + $arg + '"') } else { $quoted += $arg }
        }
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $FilePath
        $psi.Arguments = ($quoted -join ' ')
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = $psi
        [void]$proc.Start()
        try { $proc.StandardInput.Close() } catch { }
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if ($proc.WaitForExit($TimeoutSec * 1000)) {
            $proc.WaitForExit()
            $result.ExitCode = [int]$proc.ExitCode
        } else {
            $result.TimedOut = $true
            try { $proc.Kill() } catch { }
        }
        $text = ''
        if ($outTask.Wait(5000)) { $text += [string]$outTask.Result }
        if ($errTask.Wait(5000)) { $text += "`n" + [string]$errTask.Result }
        $lines = @()
        foreach ($line in [regex]::Split($text.Replace([string][char]0, ''), '\r?\n')) {
            $clean = $line.Trim()
            if ($clean -ne '') { $lines += $clean }
        }
        $result.Output = $lines
    } catch {
        $result.ExitCode = -1
        $result.Output = @(("Nie udalo sie uruchomic '{0}': {1}" -f $FilePath, $_.Exception.Message))
    } finally {
        if ($proc) { try { $proc.Dispose() } catch { } }
    }
    return $result
}

# Szuka wsl.exe: najpierw w PATH, potem w System32 i Sysnative.
# Zwraca: pelna sciezke albo $null.
function Find-WslExe {
    $cmd = Get-Command 'wsl.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Path }
    foreach ($sub in @('System32', 'Sysnative')) {
        $candidate = Join-Path (Join-Path $env:SystemRoot $sub) 'wsl.exe'
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    return $null
}

# Zwraca nazwy zarejestrowanych dystrybucji WSL (pusta tablica, gdy brak lub blad).
# Parametr: Running - tylko uruchomione dystrybucje.
function Get-WslDistros {
    param([switch]$Running)
    if (-not $script:WslExe) { return @() }
    $wslArgs = @('-l', '-q')
    if ($Running) { $wslArgs = @('-l', '--running', '-q') }
    $r = Invoke-Native $script:WslExe $wslArgs -TimeoutSec 60
    if ($r.ExitCode -ne 0) { return @() }
    return @($r.Output)
}

# Wczytuje plik tekstowy z zachowaniem kodowania: BOM UTF-8/UTF-16, UTF-8 bez
# BOM, a gdy bajty nie sa poprawnym UTF-8 - Latin-1 (zachowuje kazdy bajt 1:1).
# Parametr: Path - plik. Zwraca: obiekt { Text, Encoding }.
function Read-TextFile {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $offset = 0
    $encoding = $null
    if (($bytes.Length -ge 3) -and ($bytes[0] -eq 0xEF) -and ($bytes[1] -eq 0xBB) -and ($bytes[2] -eq 0xBF)) {
        $encoding = New-Object System.Text.UTF8Encoding($true)
        $offset = 3
    } elseif (($bytes.Length -ge 2) -and ($bytes[0] -eq 0xFF) -and ($bytes[1] -eq 0xFE)) {
        $encoding = New-Object System.Text.UnicodeEncoding($false, $true)
        $offset = 2
    } elseif (($bytes.Length -ge 2) -and ($bytes[0] -eq 0xFE) -and ($bytes[1] -eq 0xFF)) {
        $encoding = New-Object System.Text.UnicodeEncoding($true, $true)
        $offset = 2
    } else {
        try {
            $strict = New-Object System.Text.UTF8Encoding($false, $true)
            [void]$strict.GetString($bytes)
            $encoding = New-Object System.Text.UTF8Encoding($false)
        } catch {
            $encoding = [System.Text.Encoding]::GetEncoding(28591)
        }
    }
    $text = $encoding.GetString($bytes, $offset, $bytes.Length - $offset)
    return [pscustomobject]@{ Text = $text; Encoding = $encoding }
}

# Zamienia wartosc kernel= z .wslconfig na zwykla sciezke do porownan:
# usuwa cudzyslowy, zamienia '/' na '\' i podwojne backslashe na pojedyncze.
# Parametr: Value - wartosc z pliku albo zwykla sciezka. Zwraca: sciezke.
function ConvertTo-PlainPath {
    param([string]$Value)
    $plain = $Value.Trim().Trim('"').Trim("'").Trim()
    $plain = $plain.Replace('/', '\')
    $plain = $plain.Replace('\\', '\')
    return $plain.TrimEnd('\')
}

# Sprawdza, czy .wslconfig nadal zawiera aktywny wpis kernel= wskazujacy na
# nasze jadro. Zwraca: $true / $false (takze $true, gdy pliku nie da sie odczytac -
# wtedy bezpieczniej NIE kasowac pliku jadra).
function Test-KernelReferenced {
    if (-not (Test-Path -LiteralPath $WslConfig)) { return $false }
    $ourPath = ConvertTo-PlainPath $KernelDest
    try {
        $file = Read-TextFile $WslConfig
        foreach ($line in [regex]::Split($file.Text, '\r?\n')) {
            if ($line -match '^\s*kernel\s*=\s*(.*?)\s*$') {
                if ((ConvertTo-PlainPath $matches[1]) -ieq $ourPath) { return $true }
            }
        }
    } catch {
        return $true
    }
    return $false
}

# Usuwa plik lub katalog i wypisuje wynik. Blad -> [WARN] i $script:HadErrors.
# Parametry: Path - co usunac; Recurse - usun katalog z zawartoscia. Zwraca: nic.
function Remove-PathSafe {
    param([string]$Path, [switch]$Recurse)
    try {
        if ($Recurse) {
            Remove-Item -LiteralPath $Path -Recurse -Force
        } else {
            Remove-Item -LiteralPath $Path -Force
        }
        Write-Ok ('Usunieto: {0}' -f $Path)
    } catch {
        Write-Warn ('Nie udalo sie usunac {0}: {1}' -f $Path, $_.Exception.Message)
        $script:HadErrors = $true
    }
}

# ----------------------------------------------------------------------------
# Kroki deinstalacji
# ----------------------------------------------------------------------------

# Krok 1: wyrejestrowuje dystrybucje (wsl --terminate + wsl --unregister).
# Brak dystrybucji lub wsl.exe -> [WARN] i dalej. Pyta o zgode, bo kasuje dane.
# Zwraca: nic.
function Remove-Distro {
    Write-Step ("Usuwanie dystrybucji '{0}'" -f $DistroName)
    if ($KeepData) {
        Write-Info 'Pominieto (-KeepData): dystrybucja i jej dane zostaja.'
        return
    }
    if (-not $script:WslExe) {
        Write-Warn 'wsl.exe nie znaleziony - pomijam krok.'
        return
    }
    $distros = @(Get-WslDistros)
    if ($distros -notcontains $DistroName) {
        Write-Warn ("Dystrybucja '{0}' nie jest zarejestrowana - pomijam krok." -f $DistroName)
        return
    }
    Write-Warn 'Usuniecie dystrybucji kasuje WSZYSTKIE pliki w jej srodku (np. rozwiazania zadan).'
    Write-Info 'Jesli chcesz je zachowac, odpowiedz N i najpierw skopiuj je na dysk Windows.'
    if (-not (Read-YesNo ("Czy trwale usunac dystrybucje '{0}'?" -f $DistroName))) {
        Write-Info 'Dystrybucja pozostala bez zmian.'
        return
    }
    $t = Invoke-Native $script:WslExe @('--terminate', $DistroName) -TimeoutSec 60
    Write-Log ('wsl --terminate: kod {0}' -f $t.ExitCode)
    $u = Invoke-Native $script:WslExe @('--unregister', $DistroName) -TimeoutSec 300
    if ($u.ExitCode -ne 0) {
        Write-Err ("'wsl --unregister {0}' zakonczyl sie kodem {1}." -f $DistroName, $u.ExitCode)
        foreach ($line in ($u.Output | Select-Object -First 5)) { Write-Log $line }
        $script:HadErrors = $true
        return
    }
    Write-Ok 'Dystrybucja usunieta'
}

# Kroki 2-3 specyfikacji: kopia zapasowa .wslconfig i przywrocenie jadra.
#   jest znacznik + '# kernel=<stare>' -> odkomentuj stare, usun znacznik i nasz wpis
#   jest tylko nasz wpis kernel=       -> usun go
#   nie ma naszych wpisow              -> bez zmian, bez kopii
# Jesli po zmianach w pliku zostaje sam naglowek [wsl2], plik jest usuwany
# (instalator utworzyl go od zera). Zwraca: nic.
function Restore-WslConfig {
    Write-Step 'Przywracanie pliku .wslconfig'
    if ($KeepKernel) {
        Write-Info 'Pominieto (-KeepKernel): jadro Minix pozostaje aktywne.'
        return
    }
    if (-not (Test-Path -LiteralPath $WslConfig)) {
        Write-Warn 'Plik .wslconfig nie istnieje - nie ma czego przywracac.'
        return
    }
    $file = $null
    try {
        $file = Read-TextFile $WslConfig
    } catch {
        Write-Err ('Nie udalo sie odczytac {0}: {1}' -f $WslConfig, $_.Exception.Message)
        $script:HadErrors = $true
        return
    }
    $newLine = "`r`n"
    if ((-not $file.Text.Contains("`r`n")) -and $file.Text.Contains("`n")) { $newLine = "`n" }
    $lines = [string[]][regex]::Split($file.Text, '\r?\n')
    $ourPath = ConvertTo-PlainPath $KernelDest

    # Czy w pliku jest juz AKTYWNY (nie zakomentowany) wpis kernel= INNY niz nasz?
    # Jesli tak, nie odkomentowujemy starego wpisu spod znacznika - bylyby dwie
    # aktywne linie kernel=, a WSL wzialby ostatnia.
    $foreignActiveKernel = $false
    foreach ($l in $lines) {
        if ($l -match '^\s*kernel\s*=\s*(.*?)\s*$') {
            if ((ConvertTo-PlainPath $matches[1]) -ine $ourPath) { $foreignActiveKernel = $true; break }
        }
    }

    $out = New-Object 'System.Collections.Generic.List[string]'
    $restored = @()
    $removed = 0
    $skippedMarker = $false
    $i = 0
    while ($i -lt $lines.Count) {
        $line = $lines[$i]
        if (($line -match $MarkerPattern) -and (($i + 1) -lt $lines.Count) -and ($lines[$i + 1] -match '^\s*#\s*(kernel\s*=.*?)\s*$')) {
            if ($foreignActiveKernel) {
                # Zostaw znacznik i zakomentowana linie bez zmian - nastepna
                # iteracja obsluzy '# kernel=...' jako zwykla (zakomentowana) linie.
                $out.Add($line)
                $skippedMarker = $true
                $i++
                continue
            }
            $oldEntry = $matches[1]
            $out.Add($oldEntry)
            $restored += $oldEntry
            $i += 2
            continue
        }
        if ($line -match '^\s*kernel\s*=\s*(.*?)\s*$') {
            if ((ConvertTo-PlainPath $matches[1]) -ieq $ourPath) {
                $removed++
                $i++
                continue
            }
        }
        $out.Add($line)
        $i++
    }

    if (($restored.Count -eq 0) -and ($removed -eq 0)) {
        if ($skippedMarker) {
            Write-Warn 'W .wslconfig jest juz inne aktywne jadro (kernel=) niz Minix.'
            Write-Info 'Zostawiam zakomentowany oryginalny wpis spod znacznika bez zmian,'
            Write-Info 'zeby nie powstaly dwie aktywne linie kernel=. Sprawdz plik recznie.'
        } else {
            Write-Info 'W .wslconfig nie ma wpisow SOI Toolkit - bez zmian.'
        }
        return
    }

    $backup = '{0}.bak.{1}' -f $WslConfig, (Get-Date -Format 'yyyyMMdd-HHmmss')
    try {
        Copy-Item -LiteralPath $WslConfig -Destination $backup -Force
    } catch {
        Write-Err ('Nie udalo sie utworzyc kopii zapasowej .wslconfig: {0}' -f $_.Exception.Message)
        Write-Info 'Plik .wslconfig NIE zostal zmieniony.'
        $script:HadErrors = $true
        return
    }
    Write-Ok ('Kopia zapasowa: {0}' -f $backup)

    $meaningful = @($out | Where-Object { ($_.Trim() -ne '') -and ($_.Trim() -notmatch '^\[wsl2\]$') })
    try {
        if ($meaningful.Count -eq 0) {
            Remove-Item -LiteralPath $WslConfig -Force
            Write-Ok 'Plik .wslconfig zawieral tylko wpis instalatora - usunieto go.'
        } else {
            # Zdejmij atrybut Ukryty/Tylko-do-odczytu na czas zapisu (WriteAllText
            # rzuca wyjatek przy pliku Hidden), po zapisie przywroc poprzednie.
            $savedAttrs = $null
            try {
                $savedAttrs = [System.IO.File]::GetAttributes($WslConfig)
                $clear = [int]$savedAttrs -band (-bnot ([int][System.IO.FileAttributes]::Hidden -bor [int][System.IO.FileAttributes]::ReadOnly))
                [System.IO.File]::SetAttributes($WslConfig, [System.IO.FileAttributes]$clear)
            } catch { $savedAttrs = $null }
            [System.IO.File]::WriteAllText($WslConfig, ($out.ToArray() -join $newLine), $file.Encoding)
            if ($null -ne $savedAttrs) { try { [System.IO.File]::SetAttributes($WslConfig, $savedAttrs) } catch { } }
            Write-Ok ('Zaktualizowano {0}' -f $WslConfig)
        }
    } catch {
        Write-Err ('Nie udalo sie zapisac {0}: {1}' -f $WslConfig, $_.Exception.Message)
        $script:HadErrors = $true
        return
    }
    if ($removed -gt 0) { Write-Log ('Usunieto wpisow jadra Minix: {0}' -f $removed) }
    foreach ($entry in $restored) {
        Write-Ok ('Przywrocono poprzednie jadro: {0}' -f $entry)
        $oldPath = ConvertTo-PlainPath ($entry -replace '^\s*kernel\s*=\s*', '')
        if ($oldPath -and (-not [System.IO.File]::Exists($oldPath))) {
            Write-Warn ('Plik poprzedniego jadra nie istnieje: {0}' -f $oldPath)
            Write-Warn 'WSL moze nie wystartowac - popraw lub usun linie kernel= w .wslconfig.'
        }
    }
}

# Krok 4 specyfikacji: opcjonalne usuwanie plikow. Plik jadra jest usuwany tylko,
# gdy .wslconfig juz na niego nie wskazuje. O katalog z danymi zawsze pyta.
# Zwraca: nic.
function Remove-Files {
    Write-Step 'Usuwanie plikow'

    # Plik jadra
    if ($KeepKernel) {
        Write-Info 'Plik jadra pozostaje (-KeepKernel).'
    } elseif (Test-KernelReferenced) {
        Write-Warn 'Plik .wslconfig nadal wskazuje na jadro Minix - plik jadra pozostaje,'
        Write-Warn 'bo bez niego WSL by nie wystartowal.'
    } else {
        if (Test-Path -LiteralPath $KernelDest) {
            if (Read-YesNo ('Czy usunac plik jadra {0}?' -f $KernelDest)) {
                Remove-PathSafe $KernelDest
            } else {
                Write-Info 'Plik jadra pozostal.'
            }
        } else {
            Write-Info 'Plik jadra nie istnieje - nic do usuniecia.'
        }
        $kernelPart = $KernelDest + '.part'
        if (Test-Path -LiteralPath $kernelPart) { Remove-PathSafe $kernelPart }
    }

    # Katalog dystrybucji (moga w nim byc pliki studenta)
    if ($KeepData) {
        Write-Info 'Katalog dystrybucji pozostaje (-KeepData).'
    } elseif (-not (Test-Path -LiteralPath $InstallDir)) {
        Write-Info 'Katalog dystrybucji nie istnieje - nic do usuniecia.'
    } elseif (@(Get-WslDistros) -contains $DistroName) {
        Write-Warn ('Dystrybucja jest nadal zarejestrowana - katalog {0} pozostaje.' -f $InstallDir)
    } else {
        $items = @(Get-ChildItem -LiteralPath $InstallDir -Force -ErrorAction SilentlyContinue)
        if ($items.Count -eq 0) {
            Remove-PathSafe $InstallDir
        } else {
            Write-Warn ('Katalog {0} nie jest pusty ({1} elem.) - moga w nim byc Twoje pliki:' -f $InstallDir, $items.Count)
            foreach ($item in ($items | Select-Object -First 5)) { Write-Log ('  {0}' -f $item.Name) }
            if (Read-YesNo 'Czy usunac caly katalog razem z zawartoscia?') {
                Remove-PathSafe $InstallDir -Recurse
            } else {
                Write-Info 'Katalog pozostal bez zmian.'
            }
        }
    }

    # Pobrany obraz w katalogu TEMP (takze niedokonczone pobieranie)
    $foundTemp = $false
    foreach ($tempFile in @($TarPath, ($TarPath + '.part'))) {
        if (Test-Path -LiteralPath $tempFile) {
            $foundTemp = $true
            if (Read-YesNo ('Czy usunac pobrany obraz {0}?' -f $tempFile)) {
                Remove-PathSafe $tempFile
            } else {
                Write-Info 'Plik pozostal.'
            }
        }
    }
    if (-not $foundTemp) { Write-Info 'Brak pobranego obrazu w katalogu TEMP.' }

    # Katalog %USERPROFILE%\WSL usuwamy tylko, gdy jest calkiem pusty
    if (Test-Path -LiteralPath $WslDir) {
        $rest = @(Get-ChildItem -LiteralPath $WslDir -Force -ErrorAction SilentlyContinue)
        if ($rest.Count -eq 0) { Remove-PathSafe $WslDir }
    }
}

# Krok 5 specyfikacji: wsl --shutdown. Jesli dzialaja inne dystrybucje, pyta
# o zgode (shutdown zamyka je wszystkie). Zwraca: nic.
function Stop-Wsl {
    Write-Step 'Restart WSL (wsl --shutdown)'
    if (-not $script:WslExe) {
        Write-Warn 'wsl.exe nie znaleziony - pomijam krok.'
        return
    }
    $all = @(Get-WslDistros)
    $running = @(Get-WslDistros -Running | Where-Object { $all -contains $_ })
    $doShutdown = $true
    if ($running.Count -gt 0) {
        Write-Warn ('Dzialaja teraz dystrybucje WSL: {0}' -f ($running -join ', '))
        Write-Warn "'wsl --shutdown' zamknie je wszystkie (takze Docker Desktop). Niezapisana praca przepadnie."
        $doShutdown = Read-YesNo 'Czy zamknac teraz wszystkie dystrybucje WSL?'
    }
    if (-not $doShutdown) {
        Write-Warn "Pominieto. Zmiana jadra zadziala dopiero po recznym: wsl --shutdown"
        return
    }
    $r = Invoke-Native $script:WslExe @('--shutdown') -TimeoutSec 120
    if ($r.ExitCode -eq 0) {
        Write-Ok 'WSL zatrzymany - zmiany zadzialaja przy nastepnym starcie'
    } else {
        Write-Warn ("'wsl --shutdown' zwrocil kod {0}." -f $r.ExitCode)
        $script:HadErrors = $true
    }
}

# ----------------------------------------------------------------------------
# Program glowny
# ----------------------------------------------------------------------------

# Wykonuje wszystkie kroki po kolei. Zwraca: nic (konczy przez Pause-Exit).
function Invoke-Main {
    Write-Banner @('SOI Toolkit - deinstalator')
    Write-Host ''
    Write-Log ('Dystrybucja:  {0}' -f $DistroName)
    Write-Log ('Jadro:        {0}' -f $KernelDest)
    Write-Log ('Konfiguracja: {0}' -f $WslConfig)

    $script:WslExe = Find-WslExe

    Remove-Distro
    Restore-WslConfig
    Remove-Files
    Stop-Wsl

    Write-Host ''
    Write-Banner @('SOI Toolkit - deinstalacja zakonczona')
    Write-Host ''
    if ($script:HadErrors) {
        Write-Warn 'Czesc operacji sie nie powiodla - przejrzyj komunikaty [ERROR] i [WARN] powyzej.'
        Write-Host ('=' * $LineWidth)
        Pause-Exit 1
    }
    Write-Ok 'Gotowe.'
    Write-Info 'Kopie zapasowe .wslconfig (pliki .wslconfig.bak.*) pozostaly w katalogu profilu.'
    Write-Host ('=' * $LineWidth)
    Pause-Exit 0
}

try {
    Invoke-Main
} catch {
    Write-Host ''
    Write-Err ('Nieoczekiwany blad: {0}' -f $_.Exception.Message)
    if ($_.InvocationInfo) { Write-Log $_.InvocationInfo.PositionMessage }
    Pause-Exit 1
}
