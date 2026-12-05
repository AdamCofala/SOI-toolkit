<#
.SYNOPSIS
    SOI Toolkit - instalator srodowiska Minix dla WSL2 (Windows 10/11).

.DESCRIPTION
    Instaluje jadro WSL2 z obsluga systemu plikow Minix (bzImage-minix) oraz,
    opcjonalnie, gotowa dystrybucje Ubuntu z Minix Toolkit (ubuntu-minix.tar.gz).

    Fazy pracy:
      Faza 0 - sprawdzenie wymagan (o kazda brakujaca rzecz skrypt pyta),
      Faza 1 - wybor trybu (menu albo parametr -Mode),
      Faza 2 - instalacja jadra i wpis kernel= w pliku .wslconfig,
      Faza 3 - import dystrybucji (tylko tryb 'full'),
      Faza 4 - restart WSL, test i ekran koncowy.

.PARAMETER Mode
    'full'        - jadro + gotowe Ubuntu z toolkitem,
    'kernel-only' - tylko jadro (uzytkownik ma wlasne dystrybucje).
    Brak parametru = interaktywne menu.

.PARAMETER DistroName
    Nazwa dystrybucji WSL. Domyslnie 'SOI-toolkit'. Ta sama wartosc musi byc
    uzyta w uninstall.ps1.

.PARAMETER NoPause
    Nie czekaj na Enter przed zakonczeniem (do uruchamiania z innych skryptow).

.NOTES
    Kody wyjscia:
      0 - sukces
      1 - brak wymagan wstepnych (uprawnienia, wersja Windows, WSL, wirtualizacja,
          miejsce na dysku, curl) albo blad srodowiska (np. brak dostepu do .wslconfig)
      2 - blad pobierania lub niezgodna suma SHA256
      3 - import dystrybucji nie powiodl sie albo po restarcie WSL nie
          potwierdzono obslugi systemu plikow Minix (tryb pelny)
      4 - uzytkownik przerwal instalacje

    ZALOZENIE: plik jest celowo zapisany w czystym ASCII (komunikaty bez polskich
    znakow). Windows PowerShell 5.1 czyta pliki .ps1 bez znacznika BOM w stronie
    kodowej ANSI, wiec polskie litery w UTF-8 zamienilyby sie w krzaczki.

    ZALOZENIE: kolejnosc krokow 4 i 5 fazy 0 jest zamieniona wzgledem specyfikacji
    (najpierw skladniki Windows, potem domyslna wersja WSL), bo polecenie
    'wsl --set-default-version 2' nie dziala bez wlaczonego VirtualMachinePlatform.
#>

[CmdletBinding()]
param(
    [ValidateSet('full', 'kernel-only')]
    [string]$Mode,

    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*$')]
    [string]$DistroName = 'SOI-toolkit',

    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'

# ----------------------------------------------------------------------------
# Stale (te same nazwy i wartosci sa uzywane w uninstall.ps1)
# ----------------------------------------------------------------------------
$Version      = '1.0.0'
$KernelName   = 'bzImage-minix'
$PrebuildName = 'ubuntu-minix.tar.gz'
$KernelUrl    = 'https://github.com/AdamCofala/SOI-toolkit/releases/download/v1.0.0/bzImage-minix'
$PrebuildUrl  = 'https://github.com/AdamCofala/SOI-toolkit/releases/download/v1.0.0/ubuntu-minix.tar.gz'
$SumsUrl      = 'https://raw.githubusercontent.com/AdamCofala/SOI-toolkit/main/SHA256SUMS.txt'
$CurlHomeUrl  = 'https://curl.se/windows/'

$TempDir = $env:TEMP
if (-not $TempDir) { $TempDir = [System.IO.Path]::GetTempPath().TrimEnd('\') }

# Katalog profilu uzytkownika (bez niego nie da sie zbudowac zadnej sciezki)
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

$MinBuild   = 19041   # Windows 10 2004
$MinFreeGB  = 4       # twarde minimum (krok 9 fazy 0)
$RecFreeGB  = 6       # zalecane dla trybu 'full': archiwum ~2 GB + rozpakowany dysk
$LineWidth  = 72

# Stan wspoldzielony miedzy funkcjami
$script:StepNo         = 0
$script:StepTotal      = 0
$script:WslExe         = $null
$script:WslStore       = $false   # $true = WSL w wersji ze Store/MSI ('wsl --version' dziala)
$script:CurlExe        = $null
$script:Sums           = @{}      # nazwa pliku -> oczekiwana suma SHA256
$script:SelectedMode   = ''
$script:KernelSkipped  = $false   # $true = uzytkownik zostawil swoje jadro w .wslconfig
$script:LastNativeCode = -1       # kod wyjscia ostatniego Invoke-NativeLive

# ----------------------------------------------------------------------------
# Scenariusze przesledzone recznie w kodzie (pelny opis: TEST-REPORT.txt)
# ----------------------------------------------------------------------------
#  A  Jesli nie ma wsl.exe, to [WARN] + pytanie o wlaczenie skladnikow przez dism
#     (odmowa -> kod 1; zgoda -> dism, komunikat o restarcie, kod 1). Jesli wsl.exe
#     jest, ale WSL nie dziala, to [WARN] + pytanie o 'wsl --install'
#     (odmowa -> kod 1; zgoda -> instalacja, komunikat o restarcie, kod 1).
#  B  Jesli domyslna wersja WSL to 1, to pytanie o 'wsl --set-default-version 2'
#     (odmowa lub blad polecenia -> kod 1; sukces -> [OK] i dalej).
#  C  Jesli VirtualMachinePlatform jest wylaczony, to pytanie o dism
#     (zgoda -> dism, komunikat o restarcie, kod 1; odmowa -> kod 1).
#  D  Jesli brak curl.exe, a jest winget, to pytanie -> winget install ->
#     odswiezenie PATH -> ponowne szukanie -> [OK] i dalej.
#  E  Jesli brak curl.exe, winget i choco, to [ERROR] + link do curl.se, kod 1.
#  F  Jesli .wslconfig nie istnieje, to powstaje z [wsl2] + kernel=, bez kopii.
#  G  Jesli .wslconfig nie ma sekcji [wsl2], to kopia i sekcja dopisana na koncu.
#  H  Jesli jest [wsl2] bez kernel=, to kopia i kernel= dopisany pod naglowkiem
#     (druga sekcja [wsl2] nie powstaje).
#  I  Jesli kernel= wskazuje juz nasze jadro, to nic sie nie zmienia, bez kopii.
#  J  Jesli kernel= wskazuje inne jadro, to kopia i menu: [1] zakomentuj stare
#     i wpisz nasze; [2] zostaw stare, $script:KernelSkipped = $true;
#     [3] przerwij, kod 4 (domyslnie).
#  K  Jesli dystrybucja juz istnieje, to menu: [2] przerwij, kod 4 (domyslnie);
#     [1] + potwierdzenie -> NAJPIERW pobranie i weryfikacja obrazu, dopiero
#     potem wsl --terminate, wsl --unregister, import (zgoda zapamietana, by
#     blad pobierania nie zostawil uzytkownika bez dystrybucji).
#  L  Jesli SHA256 pobranego pliku sie nie zgadza, to plik jest usuwany, kod 2.
#  M  Jesli 'wsl --import' zwraca kod inny niz 0, to [ERROR], kod 3.

# ----------------------------------------------------------------------------
# Komunikaty
# ----------------------------------------------------------------------------

# Wypisuje linie z kolorowym prefiksem.
# Parametry: Tag - prefiks, np. '[OK]'; Color - kolor prefiksu; Text - tresc.
# Zwraca: nic.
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

# Rozpoczyna nowa faze: wypisuje naglowek i zeruje licznik krokow.
# Parametry: Title - nazwa fazy; Steps - liczba krokow w fazie. Zwraca: nic.
function Write-Phase {
    param([string]$Title, [int]$Steps)
    $script:StepNo = 0
    $script:StepTotal = $Steps
    Write-Host ''
    Write-Host ('-' * $LineWidth)
    Write-Host (' ' + $Title)
    Write-Host ('-' * $LineWidth)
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

# Zadaje pytanie z lista dozwolonych odpowiedzi; pyta do skutku.
# Parametry: Question - tresc; Valid - dozwolone odpowiedzi; Default - odpowiedz
# dla samego Enter (i gdy konsola nie jest interaktywna). Zwraca: wybrana odpowiedz.
function Read-Choice {
    param([string]$Question, [string[]]$Valid, [string]$Default)
    while ($true) {
        Write-Host '[PROMPT] ' -ForegroundColor Yellow -NoNewline
        $answer = $null
        try { $answer = Read-Host ('{0} [{1}]' -f $Question, $Default) } catch { return $Default }
        if ($null -eq $answer) { return $Default }
        $answer = $answer.Trim()
        if ($answer -eq '') { return $Default }
        if ($Valid -contains $answer) { return $answer }
        Write-Warn ("Nieprawidlowy wybor '{0}'. Dozwolone: {1}." -f $answer, ($Valid -join ', '))
    }
}

# ----------------------------------------------------------------------------
# Uruchamianie programow zewnetrznych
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

# Uruchamia program "na zywo": jego wyjscie (np. pasek postepu curl) trafia
# prosto do konsoli. Kod wyjscia ($LASTEXITCODE) zapisuje w $script:LastNativeCode.
# UWAGA: funkcji tej (ani funkcji, ktore ja wolaja) nie wolno przypisywac do
# zmiennej - wtedy PowerShell przechwycilby wyjscie programu.
# Parametry: FilePath - program; Arguments - argumenty. Zwraca: nic.
function Invoke-NativeLive {
    param([string]$FilePath, [string[]]$Arguments = @())
    # Lokalnie 'Continue': w PS 5.1 tekst na stderr programu przy 'Stop' bywa bledem.
    $ErrorActionPreference = 'Continue'
    $script:LastNativeCode = -1
    Write-Log ('Uruchamiam: {0} {1}' -f (Split-Path -Leaf $FilePath), ($Arguments -join ' '))
    try {
        & $FilePath @Arguments
        if ($null -ne $LASTEXITCODE) { $script:LastNativeCode = [int]$LASTEXITCODE }
    } catch {
        Write-Warn ("Nie udalo sie uruchomic '{0}': {1}" -f $FilePath, $_.Exception.Message)
        $script:LastNativeCode = -1
    }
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

# Szuka curl.exe: w PATH, w System32 oraz w typowych katalogach winget/choco.
# Zwraca: pelna sciezke albo $null.
function Find-CurlExe {
    $cmd = Get-Command 'curl.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Path }
    $candidates = @((Join-Path $env:SystemRoot 'System32\curl.exe'))
    if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\curl.exe') }
    if ($env:ProgramData)  { $candidates += (Join-Path $env:ProgramData 'chocolatey\bin\curl.exe') }
    foreach ($candidate in $candidates) {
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

# Zwraca ilosc wolnego miejsca (GB) na dysku, na ktorym lezy sciezka.
# Parametr: Path - dowolna sciezka na badanym dysku. Zwraca: liczbe GB albo -1.
function Get-FreeGB {
    param([string]$Path)
    try {
        $root = [System.IO.Path]::GetPathRoot($Path)
        $drive = New-Object System.IO.DriveInfo($root)
        return [Math]::Round($drive.AvailableFreeSpace / 1GB, 1)
    } catch {
        return -1
    }
}

# ----------------------------------------------------------------------------
# Faza 0 - sprawdzenie wymagan
# ----------------------------------------------------------------------------

# Krok 1: uprawnienia administratora (potrzebne do Get-WindowsOptionalFeature i dism).
# Brak uprawnien -> [ERROR], kod 1. Zwraca: nic.
function Test-Admin {
    Write-Step 'Sprawdzanie uprawnien administratora'
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Err 'Instalator musi byc uruchomiony jako Administrator.'
        Write-Info 'Kliknij prawym przyciskiem na menu Start -> "Terminal (Administrator)"'
        Write-Info 'albo "Windows PowerShell (Administrator)" i uruchom skrypt ponownie.'
        Pause-Exit 1
    }
    Write-Ok ('Uruchomiono jako Administrator ({0})' -f $identity.Name)

    # WSL i .wslconfig sa osobne dla kazdego konta. Jesli podniesiono uprawnienia
    # haslem INNEGO konta, instalacja trafilaby na to drugie konto.
    $consoleUser = $null
    try { $consoleUser = (Get-CimInstance -ClassName Win32_ComputerSystem).UserName } catch { $consoleUser = $null }
    if ($consoleUser -and ($consoleUser -ne $identity.Name)) {
        Write-Warn ('Zalogowany uzytkownik to {0}, a skrypt dziala jako {1}.' -f $consoleUser, $identity.Name)
        Write-Warn 'WSL jest osobny dla kazdego konta - srodowisko zostanie zainstalowane'
        Write-Warn ('na koncie {0} (katalog {1}).' -f $identity.Name, $UserHome)
        if (-not (Read-YesNo 'Czy mimo to kontynuowac?')) {
            Write-Info 'Przerwano na zyczenie uzytkownika.'
            Pause-Exit 4
        }
    }
}

# Krok 2: wersja i architektura Windows. Wymagane: 64-bit x64, build >= 19041.
# Niespelnione -> [ERROR], kod 1. Zwraca: nic.
function Test-WindowsVersion {
    Write-Step 'Sprawdzanie wersji Windows'
    $build = 0
    $caption = ''
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem
        $build = [int]$os.BuildNumber
        $caption = [string]$os.Caption
    } catch {
        $build = [int][Environment]::OSVersion.Version.Build
    }
    if ($caption) { Write-Log ('System: {0}' -f $caption.Trim()) }

    if (-not [Environment]::Is64BitOperatingSystem) {
        Write-Err 'WSL2 wymaga 64-bitowego systemu Windows.'
        Pause-Exit 1
    }
    if (-not [Environment]::Is64BitProcess) {
        Write-Err 'Skrypt dziala w 32-bitowym PowerShellu (x86), ktory nie widzi wsl.exe.'
        Write-Info 'Uruchom zwykly "Windows PowerShell" (nie "Windows PowerShell (x86)").'
        Pause-Exit 1
    }
    $arch = [Environment]::GetEnvironmentVariable('PROCESSOR_ARCHITECTURE', 'Machine')
    if (-not $arch) { $arch = $env:PROCESSOR_ARCHITECTURE }
    if ($arch -ne 'AMD64') {
        Write-Err ('Nieobslugiwana architektura procesora: {0}.' -f $arch)
        Write-Info 'Jadro bzImage-minix jest zbudowane tylko dla x86_64 (Intel/AMD 64-bit).'
        Pause-Exit 1
    }
    if ($build -lt $MinBuild) {
        Write-Err ('Zbyt stara wersja Windows (build {0}). Wymagany Windows 10 build {1} lub nowszy albo Windows 11.' -f $build, $MinBuild)
        Write-Info 'Zaktualizuj system przez Windows Update i uruchom instalator ponownie.'
        Pause-Exit 1
    }
    $name = 'Windows 10'
    if ($build -ge 22000) { $name = 'Windows 11' }
    Write-Ok ('{0} (build {1}), architektura {2}' -f $name, $build, $arch)
}

# Wlacza podane skladniki Windows przez dism.exe, informuje o restarcie i konczy
# skrypt kodem 1 (w tej sesji nie da sie kontynuowac). Nie wraca do wywolujacego.
# Parametr: Names - nazwy skladnikow.
function Enable-FeaturesAndExit {
    param([string[]]$Names)
    $dism = Join-Path $env:SystemRoot 'System32\dism.exe'
    $failed = @()
    foreach ($featureName in $Names) {
        Write-Info ('Wlaczam skladnik Windows: {0}' -f $featureName)
        Invoke-NativeLive $dism @('/online', '/enable-feature', ('/featurename:' + $featureName), '/all', '/norestart')
        # 0 = sukces, 3010 = sukces, wymagany restart
        if (($script:LastNativeCode -ne 0) -and ($script:LastNativeCode -ne 3010)) {
            Write-Err ('dism.exe zakonczyl sie kodem {0} dla skladnika {1}.' -f $script:LastNativeCode, $featureName)
            $failed += $featureName
        } else {
            Write-Ok ('Skladnik {0} wlaczony (dism kod {1}).' -f $featureName, $script:LastNativeCode)
        }
    }
    if ($failed.Count -gt 0) {
        Write-Err ('Nie udalo sie wlaczyc: {0}.' -f ($failed -join ', '))
        Write-Info 'Wlacz je recznie: Panel sterowania -> Programy -> Wlacz lub wylacz funkcje systemu Windows.'
    } else {
        Write-Warn 'Wymagany RESTART komputera. Po restarcie uruchom instalator ponownie.'
    }
    Pause-Exit 1
}

# Krok 3: obecnosc i sprawnosc WSL. Brak -> pytanie o 'wsl --install' (albo o dism,
# gdy nie ma nawet wsl.exe), potem restart i kod 1. Ustawia $script:WslExe i
# $script:WslStore. Zwraca: nic.
function Test-WslPresent {
    Write-Step 'Sprawdzanie obecnosci WSL'
    $script:WslExe = Find-WslExe
    if (-not $script:WslExe) {
        Write-Warn 'wsl.exe nie znaleziony'
        Write-Info "Bez wsl.exe nie da sie uruchomic 'wsl --install'. Moge zamiast tego wlaczyc"
        Write-Info 'skladniki Windows potrzebne dla WSL2 (przez dism.exe).'
        if (-not (Read-YesNo 'Czy wlaczyc skladniki WSL teraz? Wymaga restartu')) {
            Write-Err 'WSL jest wymagany. Instalacja przerwana.'
            Pause-Exit 1
        }
        Enable-FeaturesAndExit @('VirtualMachinePlatform', 'Microsoft-Windows-Subsystem-Linux')
    }
    Write-Log ('wsl.exe: {0}' -f $script:WslExe)

    # 'wsl --version' istnieje tylko w nowym WSL (Store/MSI).
    $ver = Invoke-Native $script:WslExe @('--version') -TimeoutSec 60
    if ($ver.ExitCode -eq 0) {
        $script:WslStore = $true
        $wslVersion = 'nieznana'
        foreach ($line in $ver.Output) {
            if ($line -match '(\d+\.\d+\.\d+(\.\d+)?)') { $wslVersion = $matches[1]; break }
        }
        Write-Ok ('WSL zainstalowany (wersja pakietu: {0})' -f $wslVersion)
        return
    }

    # Starszy WSL wbudowany w Windows: nie zna '--version', ale zna '--status'.
    $status = Invoke-Native $script:WslExe @('--status') -TimeoutSec 60
    if ($status.ExitCode -eq 0) {
        $script:WslStore = $false
        Write-Ok 'WSL zainstalowany (wersja wbudowana w Windows)'
        Write-Warn "To starsza wersja WSL. Zalecana aktualizacja poleceniem: wsl --update"
        return
    }

    # Przekroczenie czasu to NIE to samo co brak WSL: usluga moze byc zajeta
    # (zimny start, skan antywirusa, inna dystrybucja startuje). W takim razie
    # NIE proponujemy 'wsl --install' (moglby zepsuc dzialajacy WSL) - prosimy
    # o zamkniecie WSL i ponowienie.
    if ($ver.TimedOut -or $status.TimedOut) {
        Write-Err 'wsl.exe nie odpowiedzial w wyznaczonym czasie (usluga WSL moze byc zajeta).'
        Write-Info 'Zamknij inne dystrybucje WSL i Docker Desktop, wykonaj: wsl --shutdown,'
        Write-Info 'odczekaj chwile i uruchom instalator ponownie.'
        Pause-Exit 1
    }

    Write-Warn 'wsl.exe istnieje, ale WSL nie jest zainstalowany lub nie dziala'
    foreach ($line in ($status.Output | Select-Object -First 3)) { Write-Log $line }
    if (-not (Read-YesNo "Czy uruchomic 'wsl --install' teraz? Wymaga restartu")) {
        Write-Err 'WSL jest wymagany. Instalacja przerwana.'
        Pause-Exit 1
    }
    # Najpierw bez domyslnego Ubuntu; starsze wsl.exe nie znaja tej opcji.
    Invoke-NativeLive $script:WslExe @('--install', '--no-distribution')
    if ($script:LastNativeCode -ne 0) {
        Write-Warn ("'wsl --install --no-distribution' zwrocil kod {0}. Probuje 'wsl --install'." -f $script:LastNativeCode)
        Invoke-NativeLive $script:WslExe @('--install')
    }
    if ($script:LastNativeCode -ne 0) {
        Write-Err ("'wsl --install' zakonczyl sie kodem {0}." -f $script:LastNativeCode)
        Write-Info 'Zaktualizuj Windows (Windows Update) albo zainstaluj "Windows Subsystem for Linux"'
        Write-Info 'z Microsoft Store, zrestartuj komputer i uruchom instalator ponownie.'
        Pause-Exit 1
    }
    Write-Ok 'WSL zostal zainstalowany.'
    Write-Warn 'Wymagany RESTART komputera. Po restarcie uruchom instalator ponownie.'
    Pause-Exit 1
}

# Zwraca stan skladnika Windows jako tekst: 'Enabled', 'Disabled', 'EnablePending',
# 'Absent', ... albo 'Unknown', gdy nie da sie ustalic.
# Parametr: Name - nazwa skladnika.
function Get-FeatureState {
    param([string]$Name)
    try {
        $feature = Get-WindowsOptionalFeature -Online -FeatureName $Name -ErrorAction Stop
        if ($feature) { return [string]$feature.State }
    } catch {
        Write-Log ('Get-WindowsOptionalFeature nie zadzialal ({0}); probuje przez CIM.' -f $_.Exception.Message)
    }
    try {
        $cim = Get-CimInstance -ClassName Win32_OptionalFeature -Filter ("Name='{0}'" -f $Name) -ErrorAction Stop
        if ($cim) {
            $state = [int]$cim.InstallState
            if ($state -eq 1) { return 'Enabled' }
            if ($state -eq 2) { return 'Disabled' }
            if ($state -eq 3) { return 'Absent' }
        }
    } catch {
        Write-Log ('Zapytanie CIM o skladnik {0} nie zadzialalo: {1}' -f $Name, $_.Exception.Message)
    }
    return 'Unknown'
}

# Krok 4: skladniki Windows. VirtualMachinePlatform jest wymagany zawsze;
# Microsoft-Windows-Subsystem-Linux tylko przy starym, wbudowanym WSL
# (ZALOZENIE: nowy WSL ze Store go nie potrzebuje - sluzy tylko WSL1).
# Wylaczone -> pytanie -> dism -> restart, kod 1. Zwraca: nic.
function Test-WindowsFeatures {
    Write-Step 'Sprawdzanie skladnikow Windows (funkcje opcjonalne)'
    $toEnable = @()
    $pending = @()
    foreach ($featureName in @('VirtualMachinePlatform', 'Microsoft-Windows-Subsystem-Linux')) {
        $state = Get-FeatureState $featureName
        if ($state -eq 'Enabled') {
            Write-Ok ('{0}: wlaczony' -f $featureName)
        } elseif ($state -eq 'EnablePending') {
            Write-Warn ('{0}: wlaczony, ale czeka na restart' -f $featureName)
            $pending += $featureName
        } elseif ($state -eq 'Unknown') {
            Write-Warn ('{0}: nie udalo sie ustalic stanu - kontynuuje' -f $featureName)
        } elseif (($featureName -eq 'Microsoft-Windows-Subsystem-Linux') -and $script:WslStore) {
            Write-Info ('{0}: wylaczony - nie jest wymagany przy WSL ze Store' -f $featureName)
        } else {
            Write-Warn ('{0}: stan {1}' -f $featureName, $state)
            $toEnable += $featureName
        }
    }
    if ($toEnable.Count -gt 0) {
        if (-not (Read-YesNo ('Czy wlaczyc teraz: {0}? Wymaga restartu' -f ($toEnable -join ', ')))) {
            Write-Err 'Bez tych skladnikow WSL2 nie zadziala. Instalacja przerwana.'
            Pause-Exit 1
        }
        Enable-FeaturesAndExit $toEnable
    }
    if ($pending.Count -gt 0) {
        Write-Err 'Skladniki Windows czekaja na restart. Zrestartuj komputer i uruchom instalator ponownie.'
        Pause-Exit 1
    }
}

# Krok 5: domyslna wersja WSL (ma byc 2). Zrodla: rejestr (niezalezny od jezyka
# systemu), potem tekst 'wsl --status' (EN/PL). Inna niz 2 -> pytanie ->
# 'wsl --set-default-version 2'; odmowa lub blad -> kod 1. Zwraca: nic.
function Test-WslVersion {
    Write-Step 'Sprawdzanie domyslnej wersji WSL'
    $defaultVersion = $null
    try {
        $lxss = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -Name 'DefaultVersion' -ErrorAction Stop
        $defaultVersion = [int]$lxss.DefaultVersion
    } catch {
        $defaultVersion = $null
    }
    if ($null -eq $defaultVersion) {
        $status = Invoke-Native $script:WslExe @('--status') -TimeoutSec 30
        if ($status.ExitCode -eq 0) {
            foreach ($line in $status.Output) {
                if ($line -match '(default version|domy.{1,3}lna wersja|wersja domy.{1,3}lna)\D{0,5}([12])\s*$') {
                    $defaultVersion = [int]$matches[2]
                    break
                }
            }
        } else {
            Write-Log ("'wsl --status' zwrocil kod {0}." -f $status.ExitCode)
        }
    }
    if ($defaultVersion -eq 2) {
        Write-Ok 'Domyslna wersja WSL: 2'
        return
    }
    if (($null -eq $defaultVersion) -and $script:WslStore) {
        Write-Ok 'Domyslna wersja WSL: 2 (ustawienie fabryczne nowego WSL)'
        return
    }
    if ($null -eq $defaultVersion) {
        Write-Warn 'Nie udalo sie ustalic domyslnej wersji WSL'
    } else {
        Write-Warn ('Domyslna wersja WSL: {0} (wymagana 2)' -f $defaultVersion)
    }
    if (-not (Read-YesNo 'Czy ustawic WSL2 jako domyslny (wsl --set-default-version 2)?')) {
        Write-Err 'Srodowisko wymaga WSL2. Instalacja przerwana.'
        Pause-Exit 1
    }
    $r = Invoke-Native $script:WslExe @('--set-default-version', '2') -TimeoutSec 120
    if ($r.ExitCode -ne 0) {
        Write-Err ("'wsl --set-default-version 2' zakonczyl sie kodem {0}." -f $r.ExitCode)
        foreach ($line in ($r.Output | Select-Object -First 5)) { Write-Log $line }
        Write-Info "Sprobuj: wsl --update, a potem uruchom instalator ponownie."
        Pause-Exit 1
    }
    Write-Ok 'Ustawiono WSL2 jako wersje domyslna'
}

# Krok 6: wirtualizacja sprzetowa. Kolejnosc: CIM HypervisorPresent (hypervisor
# juz dziala), CIM VirtualizationFirmwareEnabled, na koniec systeminfo (EN/PL).
# ZALOZENIE: samo 'systeminfo' nie wystarcza - przy dzialajacym hypervisorze nie
# wypisuje linii "Virtualization Enabled In Firmware", a tekst zalezy od jezyka.
# Wylaczona -> [ERROR], kod 1. Zwraca: nic.
function Test-Virtualization {
    Write-Step 'Sprawdzanie wirtualizacji (Intel VT-x / AMD-V)'
    $hypervisor = $false
    try { $hypervisor = [bool](Get-CimInstance -ClassName Win32_ComputerSystem).HypervisorPresent } catch { $hypervisor = $false }
    if ($hypervisor) {
        Write-Ok 'Hypervisor jest aktywny (wirtualizacja sprzetowa wlaczona)'
        # Wewnatrz maszyny wirtualnej HypervisorPresent tez jest True (hypervisor
        # gospodarza). WSL2 potrzebuje wtedy zagniezdzonej wirtualizacji.
        $vmHint = ''
        try {
            $cs = Get-CimInstance -ClassName Win32_ComputerSystem
            $vmHint = ('{0} {1}' -f $cs.Manufacturer, $cs.Model)
        } catch { $vmHint = '' }
        if ($vmHint -match 'VMware|VirtualBox|innotek|QEMU|KVM|Xen|Bochs|Parallels|Virtual Machine|Hyper-V') {
            Write-Warn 'Wyglada na to, ze system dziala w maszynie wirtualnej.'
            Write-Warn 'WSL2 wymaga wlaczonej zagniezdzonej wirtualizacji (nested virtualization)'
            Write-Warn 'w ustawieniach tej maszyny - inaczej "wsl --import" moze sie nie udac.'
        }
        return
    }
    $firmware = $null
    try {
        $cpu = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
        if ($cpu -and ($null -ne $cpu.VirtualizationFirmwareEnabled)) { $firmware = [bool]$cpu.VirtualizationFirmwareEnabled }
    } catch {
        $firmware = $null
    }
    if ($firmware -eq $true) {
        Write-Ok 'Wirtualizacja wlaczona w BIOS/UEFI'
        return
    }

    Write-Info 'Sprawdzam przez systeminfo (moze potrwac kilkanascie sekund)...'
    $si = Invoke-Native (Join-Path $env:SystemRoot 'System32\systeminfo.exe') @() -TimeoutSec 180
    if ($si.ExitCode -ne 0) { Write-Log ('systeminfo zwrocil kod {0}.' -f $si.ExitCode) }
    $siText = ($si.Output -join "`n")
    if ($siText -match '(hypervisor has been detected|wykryto funkcj. hypervisor)') {
        Write-Ok 'Hypervisor Windows jest aktywny - wirtualizacja dziala'
        return
    }
    if ($siText -match '(Virtualization Enabled In Firmware|Wirtualizacja w..czona w oprogramowaniu uk.adowym)\s*:\s*(Yes|Tak)') {
        Write-Ok 'Wirtualizacja wlaczona w BIOS/UEFI'
        return
    }
    $siSaysNo = ($siText -match '(Virtualization Enabled In Firmware|Wirtualizacja w..czona w oprogramowaniu uk.adowym)\s*:\s*(No|Nie)')
    if (($firmware -eq $false) -or $siSaysNo) {
        Write-Err 'Wirtualizacja sprzetowa jest WYLACZONA.'
        Write-Info 'Wlacz Intel VT-x (Intel Virtualization Technology) albo AMD-V (SVM Mode)'
        Write-Info 'w ustawieniach BIOS/UEFI komputera i uruchom instalator ponownie.'
        Write-Info 'Jesli jest wlaczona, sprawdz w cmd: bcdedit /enum | findstr hypervisorlaunchtype'
        Write-Info '(powinno byc "Auto"; naprawa: bcdedit /set hypervisorlaunchtype auto + restart).'
        Pause-Exit 1
    }
    Write-Warn 'Nie udalo sie ustalic, czy wirtualizacja jest wlaczona w BIOS/UEFI.'
    if (-not (Read-YesNo 'Czy kontynuowac mimo to?')) {
        Write-Err 'Instalacja przerwana. Sprawdz ustawienie Intel VT-x / AMD-V w BIOS/UEFI.'
        Pause-Exit 4
    }
}

# Odswieza zmienna PATH biezacego procesu z rejestru (po instalacji programu).
# Zwraca: nic.
function Update-ProcessPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = (@($machine, $user) | Where-Object { $_ }) -join ';'
}

# Krok 7: curl.exe. Brak -> pytanie o instalacje przez winget, potem choco;
# po instalacji odswieza PATH i szuka ponownie. Nadal brak -> link, kod 1.
# Ustawia $script:CurlExe. Zwraca: nic.
function Test-Curl {
    Write-Step 'Sprawdzanie curl.exe'
    $script:CurlExe = Find-CurlExe
    if (-not $script:CurlExe) {
        Write-Warn 'curl.exe nie znaleziony'
        $winget = Get-Command 'winget.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        $choco = Get-Command 'choco.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ((-not $winget) -and (-not $choco)) {
            Write-Err 'Brak curl.exe, a nie ma winget ani Chocolatey, zeby go doinstalowac.'
            Write-Info ('Pobierz curl recznie: {0} i dodaj go do PATH.' -f $CurlHomeUrl)
            Pause-Exit 1
        }
        if ($winget) {
            if (Read-YesNo 'Czy doinstalowac curl przez winget?') {
                Invoke-NativeLive $winget.Path @('install', '--id', 'cURL.cURL', '-e', '--source', 'winget', '--accept-source-agreements', '--accept-package-agreements')
                if ($script:LastNativeCode -ne 0) { Write-Warn ('winget zakonczyl sie kodem {0}.' -f $script:LastNativeCode) }
                Update-ProcessPath
                $script:CurlExe = Find-CurlExe
            }
        }
        if ((-not $script:CurlExe) -and $choco) {
            if (Read-YesNo 'Czy doinstalowac curl przez Chocolatey (choco)?') {
                Invoke-NativeLive $choco.Path @('install', 'curl', '-y')
                if ($script:LastNativeCode -ne 0) { Write-Warn ('choco zakonczyl sie kodem {0}.' -f $script:LastNativeCode) }
                Update-ProcessPath
                $script:CurlExe = Find-CurlExe
            }
        }
        if (-not $script:CurlExe) {
            Write-Err 'curl.exe nadal niedostepny.'
            Write-Info ('Pobierz curl recznie: {0} i dodaj go do PATH.' -f $CurlHomeUrl)
            Pause-Exit 1
        }
    }
    $r = Invoke-Native $script:CurlExe @('--version') -TimeoutSec 30
    if ($r.ExitCode -ne 0) {
        Write-Err ('curl.exe istnieje ({0}), ale nie daje sie uruchomic (kod {1}).' -f $script:CurlExe, $r.ExitCode)
        Write-Info ('Pobierz curl recznie: {0}' -f $CurlHomeUrl)
        Pause-Exit 1
    }
    Write-Ok ('curl.exe: {0}' -f $script:CurlExe)
    if ($r.Output.Count -gt 0) { Write-Log $r.Output[0] }
}

# Krok 8: obecnosc winget i choco - tylko informacyjnie, niczego nie wymusza.
# Zwraca: nic.
function Test-PackageManagers {
    Write-Step 'Sprawdzanie menedzerow pakietow (informacyjnie)'
    foreach ($tool in @('winget.exe', 'choco.exe')) {
        $cmd = Get-Command $tool -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) {
            Write-Ok ('{0}: dostepny' -f $tool)
        } else {
            Write-Info ('{0}: brak (nie jest wymagany)' -f $tool)
        }
    }
}

# Krok 9: wolne miejsce na dysku profilu uzytkownika i dysku katalogu TEMP
# (zwykle oba to C:). Mniej niz $MinFreeGB -> [ERROR], kod 1. Zwraca: nic.
function Test-DiskSpace {
    Write-Step ('Sprawdzanie miejsca na dysku (minimum {0} GB)' -f $MinFreeGB)
    $roots = @()
    foreach ($path in @($WslDir, $TempDir)) {
        $root = ''
        try { $root = [System.IO.Path]::GetPathRoot($path) } catch { $root = '' }
        if ($root -and ($roots -notcontains $root)) { $roots += $root }
    }
    foreach ($root in $roots) {
        $free = Get-FreeGB $root
        if ($free -lt 0) {
            Write-Warn ('Nie udalo sie sprawdzic wolnego miejsca na {0} - kontynuuje' -f $root)
        } elseif ($free -lt $MinFreeGB) {
            Write-Err ('Za malo miejsca na {0}: {1} GB wolne, wymagane {2} GB.' -f $root, $free, $MinFreeGB)
            Write-Info 'Zwolnij miejsce na dysku i uruchom instalator ponownie.'
            Pause-Exit 1
        } else {
            Write-Ok ('{0} {1} GB wolne' -f $root, $free)
        }
    }
}

# Krok 10: pobiera SHA256SUMS.txt i parsuje go do $script:Sums (nazwa -> suma).
# Blad pobierania lub brak sumy jadra -> [ERROR], kod 2. Zwraca: nic.
function Get-Sha256Sums {
    Write-Step 'Pobieranie sum kontrolnych (SHA256SUMS.txt)'
    $sumsFile = Join-Path $TempDir ('soi-toolkit-SHA256SUMS-{0}.txt' -f $PID)
    $r = Invoke-Native $script:CurlExe @('-L', '--fail', '--silent', '--show-error', '--retry', '3', '--retry-delay', '2', '--connect-timeout', '20', '-o', $sumsFile, $SumsUrl) -TimeoutSec 180
    if (($r.ExitCode -ne 0) -or (-not (Test-Path -LiteralPath $sumsFile))) {
        Write-Err ('Nie udalo sie pobrac SHA256SUMS.txt (curl kod {0}).' -f $r.ExitCode)
        foreach ($line in ($r.Output | Select-Object -First 3)) { Write-Log $line }
        Write-Log ('URL: {0}' -f $SumsUrl)
        Write-Info 'Sprawdz polaczenie z Internetem (oraz proxy/zapore) i sprobuj ponownie.'
        Remove-Item -LiteralPath $sumsFile -Force -ErrorAction SilentlyContinue
        Pause-Exit 2
    }
    $script:Sums = @{}
    try {
        foreach ($line in [System.IO.File]::ReadAllLines($sumsFile)) {
            if ($line -match '^\s*([0-9a-fA-F]{64})\s+\*?(\S.*?)\s*$') {
                $hash = $matches[1].ToLower()
                $fileName = ($matches[2] -replace '^.*[\\/]', '')
                $script:Sums[$fileName] = $hash
            }
        }
    } catch {
        Write-Err ('Nie udalo sie odczytac pobranego pliku sum: {0}' -f $_.Exception.Message)
        Pause-Exit 2
    } finally {
        Remove-Item -LiteralPath $sumsFile -Force -ErrorAction SilentlyContinue
    }
    if (-not $script:Sums.ContainsKey($KernelName)) {
        Write-Err ("W SHA256SUMS.txt nie ma sumy dla pliku '{0}'." -f $KernelName)
        Write-Log ('URL: {0}' -f $SumsUrl)
        Pause-Exit 2
    }
    Write-Ok ('Wczytano sumy kontrolne: {0}' -f (($script:Sums.Keys | Sort-Object) -join ', '))
    if (-not $script:Sums.ContainsKey($PrebuildName)) {
        Write-Warn ("Brak sumy dla '{0}' - tryb pelny nie bedzie mozliwy." -f $PrebuildName)
    }
}

# ----------------------------------------------------------------------------
# Faza 1 - menu glowne
# ----------------------------------------------------------------------------

# Ustawia $script:SelectedMode: z parametru -Mode albo z menu (domyslnie [1]).
# Wybor [3] -> kod 4. Zwraca: nic.
function Select-Mode {
    if ($Mode) {
        $script:SelectedMode = $Mode
        Write-Host ''
        Write-Info ('Tryb instalacji z parametru -Mode: {0}' -f $Mode)
        return
    }
    Write-Host ''
    Write-Banner @('SOI Toolkit - instalator', ('wersja {0}' -f $Version))
    Write-Host ''
    Write-Info 'Wybierz tryb instalacji:'
    Write-Host ''
    Write-Host '  [1] Pelne srodowisko (jadro Minix + gotowe Ubuntu z toolkitem)  <- zalecane'
    Write-Host '  [2] Tylko jadro z obsluga Minix (masz juz swoje dystrybucje)'
    Write-Host '  [3] Wyjscie'
    Write-Host ''
    $choice = Read-Choice 'Wybor' @('1', '2', '3') '1'
    if ($choice -eq '1') {
        $script:SelectedMode = 'full'
    } elseif ($choice -eq '2') {
        $script:SelectedMode = 'kernel-only'
    } else {
        Write-Info 'Przerwano na zyczenie uzytkownika.'
        Pause-Exit 4
    }
}

# ----------------------------------------------------------------------------
# Pobieranie i weryfikacja plikow
# ----------------------------------------------------------------------------

# Porownuje sume SHA256 pliku z oczekiwana.
# Parametry: Path - plik; Expected - oczekiwana suma (hex); Quiet - nie wypisuj sum.
# Zwraca: $true gdy sumy sa zgodne.
function Test-FileHash {
    param([string]$Path, [string]$Expected, [switch]$Quiet)
    $actual = ''
    try {
        $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower()
    } catch {
        Write-Warn ('Nie udalo sie policzyc SHA256 pliku {0}: {1}' -f $Path, $_.Exception.Message)
        return $false
    }
    if (-not $Quiet) {
        Write-Log ('SHA256 oczekiwana: {0}' -f $Expected.ToLower())
        Write-Log ('SHA256 pliku:      {0}' -f $actual)
    }
    return ($actual -eq $Expected.ToLower())
}

# Pobiera artefakt z GitHub Releases i weryfikuje jego SHA256.
# Pobiera do pliku "<cel>.part" i dopiero po poprawnej weryfikacji zamienia go
# na plik docelowy (pod nazwa docelowa nigdy nie lezy niesprawdzony plik).
# Plik docelowy z poprawna suma -> pomija pobieranie. Niedokonczone pobieranie
# jest wznawiane (curl -C -). Blad pobierania lub zla suma -> kod 2.
# Parametry: Name - nazwa pliku w SHA256SUMS.txt; Url - adres; Destination - cel;
# ConfirmOverwrite - pytaj przed zastapieniem istniejacego pliku o innej sumie.
# Zwraca: nic.
function Get-Artifact {
    param([string]$Name, [string]$Url, [string]$Destination, [switch]$ConfirmOverwrite)
    if (-not $script:Sums.ContainsKey($Name)) {
        Write-Err ("W SHA256SUMS.txt nie ma sumy dla pliku '{0}'." -f $Name)
        Pause-Exit 2
    }
    $expected = $script:Sums[$Name]
    $part = $Destination + '.part'

    if (Test-Path -LiteralPath $Destination) {
        Write-Info ('Plik juz istnieje: {0} - sprawdzam SHA256' -f $Destination)
        if (Test-FileHash $Destination $expected) {
            Write-Ok ('{0}: suma SHA256 zgodna, pomijam pobieranie' -f $Name)
            return
        }
        Write-Warn ('Istniejacy plik {0} ma inna sume SHA256 (inna wersja albo uszkodzony).' -f $Name)
        if ($ConfirmOverwrite) {
            if (-not (Read-YesNo 'Czy pobrac plik ponownie i zastapic istniejacy?')) {
                Write-Info 'Przerwano na zyczenie uzytkownika. Istniejacy plik pozostal bez zmian.'
                Pause-Exit 4
            }
        }
    }

    # Jeden raz liczymy sume ewentualnego pliku .part (dla pliku ~2 GB kosztowne).
    $downloaded = $false
    if (Test-Path -LiteralPath $part) {
        if (Test-FileHash $part $expected -Quiet) {
            Write-Info 'Znaleziono kompletny plik z poprzedniego pobierania.'
            $downloaded = $true
        } else {
            Write-Info 'Znaleziono niedokonczone pobieranie - wznawiam.'
        }
    }
    $attempt = 0
    while ((-not $downloaded) -and ($attempt -lt 3)) {
        $attempt++
        $resume = Test-Path -LiteralPath $part
        # --speed-limit/--speed-time: zerwij, gdy transfer spadnie ponizej
        # 1 KB/s na 60 s (zwisajace polaczenie), zamiast czekac minutami.
        $curlArgs = @('-L', '--fail', '--retry', '3', '--retry-delay', '5', '--connect-timeout', '30', '--speed-limit', '1024', '--speed-time', '60')
        if ($resume) { $curlArgs += @('-C', '-') }
        # curl wymaga '-o <plik>' PRZED adresem URL
        $curlArgs += @('-o', $part, $Url)
        Write-Info ('Pobieranie {0} (proba {1}/3)' -f $Name, $attempt)
        Invoke-NativeLive $script:CurlExe $curlArgs
        $code = $script:LastNativeCode
        if ($code -eq 0) {
            $downloaded = $true
        } elseif ($resume -and (($code -eq 33) -or ($code -eq 36))) {
            # 33/36 = serwer nie obsluguje wznawiania (brak naglowka Range) -
            # trzeba pobrac od poczatku, wiec kasujemy niepelny plik.
            Write-Warn ('Wznowienie niemozliwe (curl kod {0}) - pobieram od poczatku.' -f $code)
            Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        } elseif ($code -eq 22) {
            # 22 = blad HTTP (>=400). Przy wznawianiu moze to oznaczac 416
            # (plik juz kompletny) albo przejsciowy blad serwera/proxy
            # (403/407/429/5xx). NIE kasujemy .part: jesli jest kompletny,
            # ponizsze sprawdzenie sumy go przyjmie; jesli nie, zachowany plik
            # pozwoli wznowic pobieranie przy nastepnym uruchomieniu.
            if ($resume -and (Test-Path -LiteralPath $part) -and (Test-FileHash $part $expected -Quiet)) {
                Write-Info 'Plik z wznawianego pobierania jest juz kompletny.'
                $downloaded = $true
            } else {
                Write-Warn 'Serwer zwrocil blad HTTP (curl kod 22).'
                break
            }
        } else {
            Write-Warn ('Pobieranie przerwane (curl kod {0}).' -f $code)
        }
    }
    if (-not $downloaded) {
        Write-Err ('Nie udalo sie pobrac {0} (ostatni kod curl: {1}).' -f $Name, $script:LastNativeCode)
        Write-Log ('URL: {0}' -f $Url)
        Write-Info 'Sprawdz polaczenie z Internetem i uruchom instalator ponownie -'
        Write-Info 'niedokonczone pobieranie zostanie wznowione.'
        Pause-Exit 2
    }

    Write-Info ('Weryfikacja SHA256: {0}' -f $Name)
    if (-not (Test-FileHash $part $expected)) {
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        Write-Err ('Suma SHA256 pobranego pliku {0} NIE zgadza sie z SHA256SUMS.txt.' -f $Name)
        Write-Info 'Pobrany plik zostal usuniety. Uruchom instalator ponownie; jesli blad sie'
        Write-Info 'powtarza, zglos go autorowi repozytorium.'
        Pause-Exit 2
    }
    try {
        Move-Item -LiteralPath $part -Destination $Destination -Force
    } catch {
        Write-Err ('Nie udalo sie zapisac pliku {0}: {1}' -f $Destination, $_.Exception.Message)
        Pause-Exit 2
    }
    Write-Ok ('{0}: pobrano, suma SHA256 zgodna' -f $Name)
}

# ----------------------------------------------------------------------------
# Obsluga pliku .wslconfig (te same funkcje pomocnicze sa w uninstall.ps1)
# ----------------------------------------------------------------------------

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

# Analizuje linie .wslconfig: szuka naglowka [wsl2] i aktywnych (niezakomentowanych)
# wpisow kernel= w sekcji [wsl2]. Linie '# kernel=...' oraz 'kernelCommandLine=...'
# NIE sa dopasowywane.
# Parametr: Lines - linie pliku.
# Zwraca: obiekt { Wsl2Header (indeks linii albo -1),
#                  Entries (lista { Index, Value, IsOurs }) }.
function Get-WslConfigInfo {
    param([string[]]$Lines)
    $ourPath = ConvertTo-PlainPath $KernelDest
    $section = ''
    $wsl2Header = -1
    $entries = @()
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $line = $Lines[$i]
        if ($line -match '^\s*\[([^\]]*)\]\s*(#.*)?$') {
            $section = $matches[1].Trim().ToLower()
            if (($section -eq 'wsl2') -and ($wsl2Header -lt 0)) { $wsl2Header = $i }
            continue
        }
        if (($section -eq 'wsl2') -and ($line -match '^\s*kernel\s*=\s*(.*?)\s*$')) {
            $value = $matches[1]
            $isOurs = ((ConvertTo-PlainPath $value) -ieq $ourPath)
            $entries += [pscustomobject]@{ Index = $i; Value = $value; IsOurs = $isOurs }
        }
    }
    return [pscustomobject]@{ Wsl2Header = $wsl2Header; Entries = $entries }
}

# Tworzy kopie .wslconfig z datownikiem: .wslconfig.bak.YYYYMMDD-HHMMSS.
# Blad kopii -> [ERROR], kod 1 (bez kopii nie modyfikujemy pliku). Zwraca: nic.
function Backup-WslConfig {
    $backup = '{0}.bak.{1}' -f $WslConfig, (Get-Date -Format 'yyyyMMdd-HHmmss')
    try {
        Copy-Item -LiteralPath $WslConfig -Destination $backup -Force
    } catch {
        Write-Err ('Nie udalo sie utworzyc kopii zapasowej .wslconfig: {0}' -f $_.Exception.Message)
        Write-Info 'Plik .wslconfig NIE zostal zmieniony.'
        Pause-Exit 1
    }
    Write-Ok ('Kopia zapasowa: {0}' -f $backup)
}

# Zapisuje .wslconfig w podanym kodowaniu. Blad zapisu -> [ERROR], kod 1.
# Parametry: Text - nowa tresc; Encoding - kodowanie. Zwraca: nic.
function Save-WslConfig {
    param([string]$Text, [System.Text.Encoding]$Encoding)
    # Sprawdz, czy docelowe kodowanie odda tekst bez strat. Inaczej np. polska
    # litera w sciezce jadra (...\Michal) przy starym kodowaniu ANSI zamienilaby
    # sie cicho na '?'/'l', a kernel= wskazywalby nieistniejacy plik.
    $roundTrip = $null
    try { $roundTrip = $Encoding.GetString($Encoding.GetBytes($Text)) } catch { $roundTrip = $null }
    if ($roundTrip -ne $Text) {
        Write-Err ('Kodowanie pliku {0} nie obsluguje wszystkich znakow sciezki.' -f $WslConfig)
        Write-Info 'Najczestsza przyczyna: polskie litery w nazwie konta i plik .wslconfig'
        Write-Info 'zapisany w starym kodowaniu ANSI. Przenies jadro do sciezki bez polskich'
        Write-Info 'znakow (np. C:\WSL) - patrz README, sekcja Troubleshooting.'
        Pause-Exit 1
    }
    # Zdejmij atrybut Ukryty/Tylko-do-odczytu na czas zapisu (WriteAllText rzuca
    # wyjatek przy pliku Hidden), a po zapisie przywroc poprzednie atrybuty.
    $savedAttrs = $null
    try {
        if ([System.IO.File]::Exists($WslConfig)) {
            $savedAttrs = [System.IO.File]::GetAttributes($WslConfig)
            $clear = [int]$savedAttrs -band (-bnot ([int][System.IO.FileAttributes]::Hidden -bor [int][System.IO.FileAttributes]::ReadOnly))
            [System.IO.File]::SetAttributes($WslConfig, [System.IO.FileAttributes]$clear)
        }
    } catch {
        $savedAttrs = $null
    }
    try {
        [System.IO.File]::WriteAllText($WslConfig, $Text, $Encoding)
    } catch {
        Write-Err ('Nie udalo sie zapisac {0}: {1}' -f $WslConfig, $_.Exception.Message)
        Pause-Exit 1
    } finally {
        if ($null -ne $savedAttrs) {
            try { [System.IO.File]::SetAttributes($WslConfig, $savedAttrs) } catch { }
        }
    }
}

# Wpisuje nasze jadro do .wslconfig. Tabela przejsc:
#   brak pliku                    -> utworz plik                 (bez kopii)
#   brak sekcji [wsl2]            -> dopisz sekcje na koncu      (kopia)
#   [wsl2] bez kernel=            -> dopisz kernel= pod [wsl2]   (kopia)
#   kernel= wskazuje nasze jadro  -> nic nie rob                 (bez kopii)
#   kernel= wskazuje inne jadro   -> kopia, potem menu:
#       [1] zakomentuj stare (z datownikiem) i wpisz nasze
#       [2] zostaw stare, $script:KernelSkipped = $true
#       [3] przerwij, kod 4 (domyslnie)
# Zwraca: nic.
function Set-WslConfigKernel {
    # W .wslconfig backslash trzeba podwoic: C:\Users\x -> C:\\Users\\x
    $kernelEscaped = $KernelDest.Replace('\', '\\')
    $ourLine = 'kernel=' + $kernelEscaped

    if ($KernelDest -match '[^\x20-\x7E]') {
        Write-Warn 'Sciezka do jadra zawiera znaki spoza ASCII (np. polskie litery w nazwie konta).'
        Write-Warn 'Starsze wersje WSL moga jej nie odczytac - w razie klopotow patrz README, Troubleshooting.'
    }

    if (-not (Test-Path -LiteralPath $WslConfig)) {
        $newText = "[wsl2]`r`n" + $ourLine + "`r`n"
        Save-WslConfig $newText (New-Object System.Text.UTF8Encoding($false))
        Write-Ok ('Utworzono {0}' -f $WslConfig)
        Write-Log $ourLine
        return
    }

    $file = $null
    try {
        $file = Read-TextFile $WslConfig
    } catch {
        Write-Err ('Nie udalo sie odczytac {0}: {1}' -f $WslConfig, $_.Exception.Message)
        Pause-Exit 1
    }
    $newLine = "`r`n"
    if ((-not $file.Text.Contains("`r`n")) -and $file.Text.Contains("`n")) { $newLine = "`n" }
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.AddRange([string[]][regex]::Split($file.Text, '\r?\n'))

    $info = Get-WslConfigInfo ($lines.ToArray())
    $foreign = @($info.Entries | Where-Object { -not $_.IsOurs })
    $ours = @($info.Entries | Where-Object { $_.IsOurs })

    if (($foreign.Count -eq 0) -and ($ours.Count -gt 0)) {
        Write-Ok '.wslconfig wskazuje juz na jadro Minix - bez zmian'
        return
    }

    if ($foreign.Count -eq 0) {
        Backup-WslConfig
        if ($info.Wsl2Header -ge 0) {
            $lines.Insert($info.Wsl2Header + 1, $ourLine)
            Write-Info 'Dopisuje kernel= do istniejacej sekcji [wsl2]'
        } else {
            while (($lines.Count -gt 0) -and ($lines[$lines.Count - 1].Trim() -eq '')) { $lines.RemoveAt($lines.Count - 1) }
            if ($lines.Count -gt 0) { $lines.Add('') }
            $lines.Add('[wsl2]')
            $lines.Add($ourLine)
            $lines.Add('')
            Write-Info 'Dopisuje sekcje [wsl2] na koncu pliku'
        }
        Save-WslConfig ($lines.ToArray() -join $newLine) $file.Encoding
        Write-Ok ('Zaktualizowano {0}' -f $WslConfig)
        Write-Log $ourLine
        return
    }

    # W pliku jest inne (wlasne) jadro uzytkownika - nic nie zmieniamy bez zgody.
    Backup-WslConfig
    Write-Warn 'W pliku .wslconfig jest juz ustawione INNE jadro WSL2:'
    foreach ($entry in $foreign) { Write-Log ('  kernel={0}' -f $entry.Value) }
    Write-Info 'Co chcesz zrobic?'
    Write-Host ''
    Write-Host '  [1] Zakomentuj stare jadro (zostanie w pliku z datownikiem) i wpisz jadro Minix'
    Write-Host '  [2] Zostaw stare jadro (jadro Minix NIE bedzie aktywne)'
    Write-Host '  [3] Przerwij instalacje'
    Write-Host ''
    $choice = Read-Choice 'Wybor' @('1', '2', '3') '3'
    if ($choice -eq '3') {
        Write-Info 'Przerwano na zyczenie uzytkownika. Plik .wslconfig pozostal bez zmian.'
        Pause-Exit 4
    }
    if ($choice -eq '2') {
        $script:KernelSkipped = $true
        Write-Warn 'Pozostawiono dotychczasowe jadro. Jadro Minix NIE jest aktywne.'
        return
    }

    # Wybor [1]. Format ponizszych linii MUSI zgadzac sie z uninstall.ps1:
    #   # [SOI-toolkit RRRR-MM-DD HH:MM] poprzednie jadro (zakomentowane przez instalator):
    #   # kernel=<stare>
    #   kernel=<nowe>
    $marker = '# [SOI-toolkit {0}] poprzednie jadro (zakomentowane przez instalator):' -f (Get-Date -Format 'yyyy-MM-dd HH:mm')
    $firstIndex = -1
    foreach ($entry in ($foreign | Sort-Object -Property Index -Descending)) {
        $original = $lines[$entry.Index].Trim()
        $lines[$entry.Index] = '# ' + $original
        $lines.Insert($entry.Index, $marker)
        $firstIndex = $entry.Index
    }
    if ($ours.Count -eq 0) {
        # $firstIndex = znacznik pierwszego starego wpisu, +1 = '# kernel=<stare>'
        $lines.Insert($firstIndex + 2, $ourLine)
    }
    Save-WslConfig ($lines.ToArray() -join $newLine) $file.Encoding
    Write-Ok 'Stare jadro zakomentowane, wpisano jadro Minix'
    Write-Log $ourLine
}

# ----------------------------------------------------------------------------
# Faza 2 - instalacja jadra
# ----------------------------------------------------------------------------

# Tworzy katalog %USERPROFILE%\WSL, pobiera i weryfikuje jadro, aktualizuje
# .wslconfig. Zwraca: nic.
function Install-Kernel {
    Write-Phase 'Faza 2: instalacja jadra z obsluga Minix' 3

    Write-Step ('Przygotowanie katalogu {0}' -f $WslDir)
    try {
        [void][System.IO.Directory]::CreateDirectory($WslDir)
    } catch {
        Write-Err ('Nie udalo sie utworzyc katalogu {0}: {1}' -f $WslDir, $_.Exception.Message)
        Pause-Exit 1
    }
    Write-Ok 'Katalog gotowy'

    Write-Step ('Pobieranie i weryfikacja jadra ({0})' -f $KernelName)
    Get-Artifact -Name $KernelName -Url $KernelUrl -Destination $KernelDest -ConfirmOverwrite

    Write-Step 'Konfiguracja pliku .wslconfig'
    Write-Log ('Plik: {0}' -f $WslConfig)
    Set-WslConfigKernel
}

# ----------------------------------------------------------------------------
# Faza 3 - import gotowej dystrybucji (tylko tryb 'full')
# ----------------------------------------------------------------------------

# Ustawia domyslnego uzytkownika dystrybucji na 'student' przez DefaultUid
# w rejestrze. Kazdy problem konczy sie tylko [WARN] z komenda zastepcza
# (obraz ma tez default=student w /etc/wsl.conf). Zwraca: nic.
function Set-DefaultUser {
    $fallback = ('wsl -d {0} -u student' -f $DistroName)
    $r = Invoke-Native $script:WslExe @('-d', $DistroName, '-u', 'root', '--', 'id', '-u', 'student') -TimeoutSec 180
    $userId = -1
    if ($r.ExitCode -eq 0) {
        foreach ($line in $r.Output) {
            if ($line -match '^\d+$') { $userId = [int]$line; break }
        }
    }
    if ($userId -lt 0) {
        Write-Warn ("Nie udalo sie odczytac UID uzytkownika 'student' (kod {0})." -f $r.ExitCode)
        foreach ($line in ($r.Output | Select-Object -First 3)) { Write-Log $line }
        Write-Info 'Obraz ma default=student w /etc/wsl.conf, wiec zwykle i tak startuje jako student.'
        Write-Info ('Jesli po starcie bedziesz rootem, uruchamiaj: {0}' -f $fallback)
        return
    }
    Write-Log ('UID uzytkownika student: {0}' -f $userId)

    $found = $false
    try {
        $keys = @(Get-ChildItem -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction Stop)
        foreach ($key in $keys) {
            $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
            if ($props -and ($props.DistributionName -eq $DistroName)) {
                Set-ItemProperty -LiteralPath $key.PSPath -Name 'DefaultUid' -Value $userId -Type DWord
                $found = $true
            }
        }
    } catch {
        Write-Log ('Rejestr Lxss: {0}' -f $_.Exception.Message)
        $found = $false
    }
    if ($found) {
        Write-Ok ('Domyslny uzytkownik: student (DefaultUid={0})' -f $userId)
    } else {
        Write-Warn 'Nie znaleziono wpisu dystrybucji w rejestrze - DefaultUid nie ustawiony.'
        Write-Info ('Jesli po starcie bedziesz rootem, uruchamiaj: {0}' -f $fallback)
    }
    # Zatrzymaj nasza dystrybucje, zeby nowe ustawienie zadzialalo przy starcie.
    $t = Invoke-Native $script:WslExe @('--terminate', $DistroName) -TimeoutSec 60
    if ($t.ExitCode -ne 0) { Write-Log ("'wsl --terminate' zwrocil kod {0} (to nie jest blad krytyczny)." -f $t.ExitCode) }
}

# Importuje ubuntu-minix.tar.gz jako dystrybucje WSL2.
# Istniejaca dystrybucja -> menu [1] usun i importuj / [2] przerwij (domyslnie),
# blad wyrejestrowania lub importu -> kod 3. Zwraca: nic.
function Install-Prebuild {
    Write-Phase 'Faza 3: import gotowego srodowiska Ubuntu + Minix Toolkit' 5

    # KOLEJNOSC MA ZNACZENIE: najpierw pytamy o zgode i pobieramy+weryfikujemy
    # obraz (operacje nieniszczace), a dopiero potem wyrejestrowujemy istniejaca
    # dystrybucje i kasujemy osierocony dysk. Dzieki temu brak sumy, blad
    # pobierania albo zla suma NIGDY nie zostawia uzytkownika bez dystrybucji.
    Write-Step ("Sprawdzanie, czy dystrybucja '{0}' juz istnieje" -f $DistroName)
    $distros = @(Get-WslDistros)
    $reimport = $false
    if ($distros -contains $DistroName) {
        Write-Warn ("Dystrybucja '{0}' jest juz zainstalowana." -f $DistroName)
        Write-Warn 'Ponowny import USUWA ja razem ze WSZYSTKIMI plikami w srodku (np. rozwiazaniami zadan).'
        Write-Host ''
        Write-Host '  [1] Usun istniejaca dystrybucje i zaimportuj ponownie (UTRATA DANYCH)'
        Write-Host '  [2] Przerwij - nic nie zmieniaj'
        Write-Host ''
        $choice = Read-Choice 'Wybor' @('1', '2') '2'
        if ($choice -ne '1') {
            Write-Info 'Przerwano na zyczenie uzytkownika. Istniejaca dystrybucja pozostala bez zmian.'
            Pause-Exit 4
        }
        if (-not (Read-YesNo ("Na pewno trwale usunac dystrybucje '{0}' i jej pliki?" -f $DistroName))) {
            Write-Info 'Przerwano na zyczenie uzytkownika. Istniejaca dystrybucja pozostala bez zmian.'
            Pause-Exit 4
        }
        # Zgoda zapamietana; faktyczne usuniecie dopiero po pobraniu obrazu.
        $reimport = $true
    } else {
        Write-Ok 'Dystrybucja nie istnieje - mozna importowac'
    }

    Write-Step ('Przygotowanie katalogu {0}' -f $InstallDir)
    $orphanDisk = Join-Path $InstallDir 'ext4.vhdx'
    $removeOrphan = $false
    if (Test-Path -LiteralPath $orphanDisk) {
        Write-Warn ('W katalogu docelowym lezy stary dysk wirtualny: {0}' -f $orphanDisk)
        Write-Warn 'Nie nalezy on do zadnej zarejestrowanej dystrybucji o tej nazwie; import go nie nadpisze.'
        if (-not (Read-YesNo 'Czy usunac ten plik (moga w nim byc stare dane)?')) {
            Write-Info 'Przerwano na zyczenie uzytkownika. Plik pozostal bez zmian.'
            Pause-Exit 4
        }
        # Zgoda zapamietana; faktyczne usuniecie dopiero po pobraniu obrazu.
        $removeOrphan = $true
    }
    try {
        [void][System.IO.Directory]::CreateDirectory($InstallDir)
    } catch {
        Write-Err ('Nie udalo sie utworzyc katalogu {0}: {1}' -f $InstallDir, $_.Exception.Message)
        Pause-Exit 3
    }
    Write-Ok 'Katalog gotowy'
    $free = Get-FreeGB $InstallDir
    if (($free -ge 0) -and ($free -lt $RecFreeGB)) {
        Write-Warn ('Na dysku jest {0} GB wolnego miejsca; dla pelnego srodowiska zalecane {1} GB' -f $free, $RecFreeGB)
        Write-Warn '(archiwum ~2 GB plus rozpakowany dysk dystrybucji). Import moze sie nie udac.'
        if (-not (Read-YesNo 'Czy kontynuowac mimo to?')) {
            Write-Info 'Przerwano na zyczenie uzytkownika.'
            Pause-Exit 4
        }
    }

    # Pobranie i weryfikacja obrazu PRZED jakakolwiek destrukcja. Get-Artifact
    # przy braku sumy konczy kodem 2, a przy bledzie pobierania/zlej sumie
    # kodem 2 - w obu przypadkach istniejaca dystrybucja jest nienaruszona.
    Write-Step ('Pobieranie i weryfikacja obrazu ({0}, ok. 2 GB)' -f $PrebuildName)
    Get-Artifact -Name $PrebuildName -Url $PrebuildUrl -Destination $TarPath

    # Obraz jest juz na dysku i zweryfikowany - teraz dopiero operacje niszczace.
    if ($reimport) {
        Write-Step ("Usuwanie poprzedniej dystrybucji '{0}'" -f $DistroName)
        $t = Invoke-Native $script:WslExe @('--terminate', $DistroName) -TimeoutSec 60
        Write-Log ("wsl --terminate: kod {0}" -f $t.ExitCode)
        $u = Invoke-Native $script:WslExe @('--unregister', $DistroName) -TimeoutSec 300
        if ($u.ExitCode -ne 0) {
            Write-Err ("'wsl --unregister {0}' zakonczyl sie kodem {1}." -f $DistroName, $u.ExitCode)
            foreach ($line in ($u.Output | Select-Object -First 5)) { Write-Log $line }
            Write-Info ('Pobrany obraz zostal zachowany: {0}' -f $TarPath)
            Pause-Exit 3
        }
        Write-Ok 'Poprzednia dystrybucja usunieta'
    }
    if ($removeOrphan) {
        try {
            Remove-Item -LiteralPath $orphanDisk -Force
            Write-Ok 'Usunieto osierocony dysk wirtualny'
        } catch {
            Write-Err ('Nie udalo sie usunac {0}: {1}' -f $orphanDisk, $_.Exception.Message)
            Write-Info ('Pobrany obraz zostal zachowany: {0}' -f $TarPath)
            Pause-Exit 3
        }
    }

    Write-Step 'Import dystrybucji do WSL2 (moze potrwac kilka minut)'
    Invoke-NativeLive $script:WslExe @('--import', $DistroName, $InstallDir, $TarPath, '--version', '2')
    if ($script:LastNativeCode -ne 0) {
        Write-Err ("'wsl --import' zakonczyl sie kodem {0}." -f $script:LastNativeCode)
        Write-Info 'Najczestsze przyczyny: brak miejsca na dysku, WSL wymaga aktualizacji (wsl --update),'
        Write-Info 'program antywirusowy blokujacy katalog docelowy.'
        Write-Info ('Pobrany obraz zostal zachowany: {0}' -f $TarPath)
        Pause-Exit 3
    }
    $distros = @(Get-WslDistros)
    if ($distros -notcontains $DistroName) {
        Write-Err ("Import zakonczyl sie kodem 0, ale dystrybucji '{0}' nie ma na liscie 'wsl -l'." -f $DistroName)
        Pause-Exit 3
    }
    Write-Ok ("Dystrybucja '{0}' zaimportowana do {1}" -f $DistroName, $InstallDir)

    Write-Step 'Ustawianie domyslnego uzytkownika (student)'
    Set-DefaultUser

    if (Test-Path -LiteralPath $TarPath) {
        Write-Host ''
        Write-Info ('Pobrany obraz nie jest juz potrzebny: {0}' -f $TarPath)
        if (Read-YesNo 'Czy usunac go, zeby zwolnic ok. 2 GB?') {
            try {
                Remove-Item -LiteralPath $TarPath -Force
                Write-Ok 'Usunieto pobrany obraz'
            } catch {
                Write-Warn ('Nie udalo sie usunac pliku: {0}' -f $_.Exception.Message)
            }
        } else {
            Write-Info 'Plik pozostal (przyda sie przy ponownym imporcie; usuwa go tez uninstall.ps1).'
        }
    }
}

# ----------------------------------------------------------------------------
# Faza 4 - finalizacja
# ----------------------------------------------------------------------------

# Restartuje WSL (pyta, jesli dzialaja inne dystrybucje), w trybie 'full'
# sprawdza obsluge Minix w nowej dystrybucji, wypisuje ekran koncowy i konczy
# skrypt. Kod 0, chyba ze mimo udanego restartu nie potwierdzono Minixa
# (tryb pelny) - wtedy kod 3. Nie wraca do wywolujacego.
function Complete-Installation {
    $isFull = ($script:SelectedMode -eq 'full')
    $stepCount = 1
    if ($isFull -and (-not $script:KernelSkipped)) { $stepCount = 2 }
    Write-Phase 'Faza 4: finalizacja' $stepCount

    Write-Step 'Restart WSL (wsl --shutdown)'
    $shutdownDone = $false
    $all = @(Get-WslDistros)
    # $DistroName pomijamy tylko w trybie 'full' (wlasnie go zaimportowalismy,
    # nic w nim nie pracuje). W trybie 'kernel-only' istniejaca dystrybucja
    # o tej nazwie moze miec niezapisana prace uzytkownika - wtedy pytamy.
    $running = @(Get-WslDistros -Running | Where-Object { ($all -contains $_) -and ((-not $isFull) -or ($_ -ne $DistroName)) })
    $doShutdown = $true
    if ($running.Count -gt 0) {
        Write-Warn ('Dzialaja teraz inne dystrybucje WSL: {0}' -f ($running -join ', '))
        Write-Warn "'wsl --shutdown' zamknie je wszystkie (takze Docker Desktop). Niezapisana praca przepadnie."
        $doShutdown = Read-YesNo 'Czy zamknac teraz wszystkie dystrybucje WSL?'
    }
    if ($doShutdown) {
        $r = Invoke-Native $script:WslExe @('--shutdown') -TimeoutSec 120
        if ($r.ExitCode -eq 0) {
            $shutdownDone = $true
            Write-Ok 'WSL zatrzymany - nowe jadro zaladuje sie przy nastepnym starcie'
        } else {
            Write-Warn ("'wsl --shutdown' zwrocil kod {0}." -f $r.ExitCode)
        }
    } else {
        Write-Warn "Pominieto 'wsl --shutdown'. Nowe jadro zadziala dopiero po recznym: wsl --shutdown"
    }

    $kernelVerified = $false
    if ($isFull -and (-not $script:KernelSkipped)) {
        Write-Step 'Test: obsluga systemu plikow Minix w nowej dystrybucji'
        $test = Invoke-Native $script:WslExe @('-d', $DistroName, '-u', 'root', '--', 'grep', '-w', 'minix', '/proc/filesystems') -TimeoutSec 180
        if ($test.ExitCode -eq 0) {
            $kernelVerified = $true
            Write-Ok 'Jadro obsluguje system plikow Minix'
            $uname = Invoke-Native $script:WslExe @('-d', $DistroName, '-u', 'root', '--', 'uname', '-r') -TimeoutSec 60
            if (($uname.ExitCode -eq 0) -and ($uname.Output.Count -gt 0)) { Write-Log ('Wersja jadra: {0}' -f $uname.Output[0]) }
        } else {
            Write-Warn ('Test nie potwierdzil obslugi Minix (kod {0}).' -f $test.ExitCode)
            foreach ($line in ($test.Output | Select-Object -First 3)) { Write-Log $line }
            if (-not $shutdownDone) {
                Write-Info "WSL nie byl restartowany - wykonaj: wsl --shutdown i sprawdz ponownie."
            } else {
                Write-Info 'Patrz README, sekcja Troubleshooting.'
            }
        }
    }

    Write-Host ''
    Write-Banner @('SOI Toolkit - instalacja zakonczona')
    Write-Host ''
    if ($isFull) {
        Write-Ok 'Zainstalowano: jadro Minix + srodowisko Ubuntu z Minix Toolkit'
        Write-Host ''
        Write-Info ('Uruchomienie:   wsl -d {0}' -f $DistroName)
        Write-Info 'Login:          student (sudo bez hasla)'
        Write-Info 'W srodowisku uruchom:  cd ~/minix-toolkit'
        Write-Info '                       sudo ./minix.sh'
        if ($kernelVerified) { Write-Ok 'Test jadra: system plikow Minix jest obslugiwany' }
    } else {
        Write-Ok 'Zainstalowano: jadro WSL2 z obsluga systemu plikow Minix'
        Write-Host ''
        Write-Info 'Uruchom dowolna dystrybucje WSL2 i sprawdz:'
        Write-Info '    grep minix /proc/filesystems'
    }
    Write-Host ''
    Write-Log ('Jadro:        {0}' -f $KernelDest)
    Write-Log ('Konfiguracja: {0}' -f $WslConfig)
    Write-Host ''
    if ($script:KernelSkipped) {
        Write-Warn 'Jadro Minix NIE jest aktywne - w .wslconfig pozostalo Twoje wlasne jadro.'
        Write-Warn 'Montowanie systemu plikow Minix nie zadziala, dopoki nie uruchomisz'
        Write-Warn 'instalatora ponownie i nie wybierzesz opcji [1] przy pytaniu o jadro.'
    } else {
        Write-Warn 'UWAGA: jadro jest GLOBALNE dla wszystkich dystrybucji WSL2 na tym koncie'
        Write-Warn '(takze Docker Desktop i Twoje wlasne Ubuntu). Powrot: uninstall.ps1'
        if (-not $shutdownDone) {
            Write-Warn "Nowe jadro zadziala dopiero po wykonaniu: wsl --shutdown"
        }
    }
    Write-Host ('=' * $LineWidth)
    # Jadro powinno byc aktywne (restart wykonany, nasz wpis w .wslconfig),
    # a test Minixa nie przeszedl - kod != 0, by wywolujacy (np. skrypt/CI)
    # wiedzial, ze instalacja nie osiagnela celu.
    if ($isFull -and (-not $script:KernelSkipped) -and $shutdownDone -and (-not $kernelVerified)) {
        Write-Warn 'Instalacja zakonczona, ale NIE potwierdzono obslugi Minix po restarcie WSL.'
        Pause-Exit 3
    }
    Pause-Exit 0
}

# ----------------------------------------------------------------------------
# Program glowny
# ----------------------------------------------------------------------------

# Wykonuje wszystkie fazy po kolei. Zwraca: nic (konczy przez Pause-Exit).
function Invoke-Main {
    Write-Banner @('SOI Toolkit - instalator', ('wersja {0}' -f $Version))

    if ($PSVersionTable.PSVersion -lt [Version]'5.1') {
        Write-Err ('Wymagany PowerShell 5.1 lub nowszy (wykryto {0}).' -f $PSVersionTable.PSVersion)
        Pause-Exit 1
    }
    if (-not (Test-Path -LiteralPath $UserHome)) {
        Write-Err ('Katalog profilu uzytkownika nie istnieje: {0}' -f $UserHome)
        Pause-Exit 1
    }

    Write-Phase 'Faza 0: sprawdzanie wymagan' 10
    Test-Admin
    Test-WindowsVersion
    Test-WslPresent
    Test-WindowsFeatures
    Test-WslVersion
    Test-Virtualization
    Test-Curl
    Test-PackageManagers
    Test-DiskSpace
    Get-Sha256Sums

    Select-Mode

    Install-Kernel
    if ($script:SelectedMode -eq 'full') {
        Install-Prebuild
    }
    Complete-Installation
}

try {
    Invoke-Main
} catch {
    Write-Host ''
    Write-Err ('Nieoczekiwany blad: {0}' -f $_.Exception.Message)
    if ($_.InvocationInfo) { Write-Log $_.InvocationInfo.PositionMessage }
    Write-Info 'Instalacja przerwana. Zglos ten komunikat autorowi repozytorium.'
    Pause-Exit 1
}
