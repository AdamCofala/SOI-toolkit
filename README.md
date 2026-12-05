# SOI Toolkit - Minix w WSL2


Gotowe środowisko do laboratoriów z Systemów Operacyjnych: Minix uruchamiany
pod Windows 10/11 przez WSL2. Instalator jednym poleceniem ustawia jądro WSL2
z obsługą systemu plików Minix i importuje Ubuntu 26.04 z zainstalowanym Minix Toolkit
(projekt peku33), emulatorem QEMU, obrazem Minixa 2.0.3 i kontem `student`.

Nie musisz znać WSL - wystarczy przejść kroki poniżej.

## Spis treści

- [Wymagania](#wymagania)
- [Instalacja](#instalacja)
  - [Ścieżka szybka (zalecana)](#ścieżka-szybka-zalecana)
  - [Ścieżka ręczna](#ścieżka-ręczna)
- [Uruchomienie](#uruchomienie)
- [Aktualizacja](#aktualizacja)
- [Deinstalacja](#deinstalacja)
- [Troubleshooting](#troubleshooting)
- [Weryfikacja integralności](#weryfikacja-integralności)
- [Struktura repozytorium](#struktura-repozytorium)
- [Licencja i podziękowania](#licencja-i-podziękowania)

**Krótki słowniczek**
- WSL2 - wbudowany w Windows mechanizm uruchamiania Linuksa w lekkiej maszynie wirtualnej.
- dystrybucja - jeden zainstalowany Linux w WSL (np. Ubuntu). Możesz mieć ich kilka.
- jądro (kernel) - "silnik" Linuksa. Standardowe jądro WSL2 nie obsługuje systemu
  plików Minix, dlatego ten projekt dostarcza własne (`bzImage-minix`).
- `.wslconfig` - plik ustawień WSL2 w Twoim katalogu domowym
  (`C:\Users\<twoja_nazwa>\.wslconfig`). Instalator sam go utworzy lub uzupełni.

---

## Wymagania
- Windows 10 w wersji 2004 (build 19041) lub nowszy albo Windows 11, 64-bit (x64).
- Włączona wirtualizacja w BIOS/UEFI (Intel VT-x albo AMD-V / SVM).
- WSL2 - jeśli go nie masz, instalator zaproponuje instalację (wymaga restartu).
- Co najmniej 4 GB wolnego miejsca na dysku `C:`; dla pełnego środowiska zalecane 6 GB
- Połączenie z Internetem (do pobrania ok. 1 GB).
- Uprawnienia administratora (tylko dla instalatora).

Instalator sam sprawdza każdy z tych punktów i mówi, czego brakuje.

---

## Instalacja

### Ścieżka szybka (zalecana)

1. Otwórz PowerShell **jako Administrator**: kliknij prawym przyciskiem na menu Start
   i wybierz "Terminal (Administrator)" albo "Windows PowerShell (Administrator)".

2. Pobierz repozytorium i wejdź do katalogu:

   ```powershell
   cd $env:USERPROFILE
   git clone https://github.com/AdamCofala/SOI-toolkit.git
   cd SOI-toolkit
   ```

   Pierwsze `cd` przechodzi do Twojego katalogu domowego (okno administratora
   startuje czasem w `C:\Windows\System32` - tam nie wolno niczego pobierać),
   `git clone` kopiuje pliki projektu na Twój dysk, drugie `cd` przechodzi do pobranego
   katalogu. Nie masz gita? Na stronie repozytorium kliknij `Code -> Download ZIP`,
   rozpakuj archiwum i przejdź do niego poleceniem `cd`.

3. Uruchom instalator:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1
   ```

   `-ExecutionPolicy Bypass` pozwala jednorazowo uruchomić skrypt - Windows domyślnie
   blokuje skrypty PowerShell. Nie zmienia to ustawień systemu na stałe.

4. Instalator sprawdzi komputer, a potem pokaże menu:

   ```
     [1] Pelne srodowisko (jadro Minix + gotowe Ubuntu z toolkitem)  <- zalecane
     [2] Tylko jadro z obsluga Minix (masz juz swoje dystrybucje)
     [3] Wyjscie
   ```

   Wybierz `1` (albo po prostu naciśnij Enter). Pobieranie ok. 2 GB potrwa od kilku
   do kilkudziesięciu minut. Przerwane pobieranie zostanie wznowione przy następnym
   uruchomieniu.

Zasady działania instalatora:

- o wszystko pyta; sam Enter zawsze oznacza bezpieczną odpowiedź (Nie / przerwij),
- przed każdą zmianą pliku `.wslconfig` robi kopię `.wslconfig.bak.RRRRMMDD-GGMMSS`,
- nie nadpisze Twojego własnego jądra WSL2 bez wyraźnej zgody,
- można go uruchamiać wielokrotnie - nie zepsuje istniejącej instalacji.

Jeśli instalator włączy składniki Windows albo zainstaluje WSL, poprosi o restart
komputera. Po restarcie uruchom go ponownie tym samym poleceniem.

Tryb można też podać od razu, bez menu:

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Mode full
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Mode kernel-only
```

### Ścieżka ręczna

Dla osób, które wolą zrobić wszystko samodzielnie. Polecenia wpisuj w PowerShell.

1. Pobierz dwa pliki ze strony
   [Releases @latest](https://github.com/AdamCofala/SOI-toolkit/releases/):
   `bzImage-minix` (jądro) i `ubuntu-minix.tar.gz` (obraz Ubuntu, ok. 700 MB).
   Poniżej zakładamy, że trafiły do katalogu `Pobrane` (`Downloads`).

2. Sprawdź sumy kontrolne (opis w sekcji "Weryfikacja integralności").

3. Utwórz katalog na pliki WSL i przenieś do niego jądro:

   ```powershell
   mkdir $env:USERPROFILE\WSL
   move $env:USERPROFILE\Downloads\bzImage-minix $env:USERPROFILE\WSL\
   ```

   `$env:USERPROFILE` to Twój katalog domowy, np. `C:\Users\jan`.

4. Wskaż WSL-owi nowe jądro. Otwórz plik ustawień w Notatniku:

   ```powershell
   notepad $env:USERPROFILE\.wslconfig
   ```

   Jeśli Notatnik zapyta, czy utworzyć nowy plik - zgódź się. Wpisz (zamiast `jan`
   podaj swoją nazwę użytkownika; ukośniki muszą być **podwójne**):

   ```ini
   [wsl2]
   kernel=C:\\Users\\jan\\WSL\\bzImage-minix
   ```

   Jeśli plik już istniał i ma sekcję `[wsl2]`, dopisz samą linię `kernel=...` pod
   istniejącym nagłówkiem `[wsl2]` (nie twórz drugiej sekcji).

5. Zatrzymaj WSL, żeby wczytał nowe ustawienia:

   ```powershell
   wsl --shutdown
   ```

6. Zaimportuj obraz jako nową dystrybucję:

   ```powershell
   wsl --import SOI-toolkit $env:USERPROFILE\WSL\SOI-toolkit $env:USERPROFILE\Downloads\ubuntu-minix.tar.gz --version 2
   ```

   Znaczenie argumentów: nazwa dystrybucji -> katalog, w którym WSL utworzy jej dysk
   wirtualny -> pobrany plik z obrazem -> wersja WSL (ma być 2).

---

## Uruchomienie

```powershell
wsl -d SOI-toolkit
```

`wsl -d <nazwa>` uruchamia wskazaną dystrybucję i otwiera w niej terminal.

- login: `student`, hasło: `soi`(logowanie jest automatyczne)
- `sudo` działa bez pytania o hasło (konto ma wpis `NOPASSWD` w `/etc/sudoers.d/`),
  więc hasło użytkownika nie jest potrzebne do pracy z toolkitem

W środowisku uruchom toolkit:

```bash
cd ~/minix-toolkit
sudo ./minix.sh
```

`minix-toolkit` to **katalog** w katalogu domowym, a nie polecenie. `cd` wchodzi do
niego, a `sudo ./minix.sh` uruchamia skrypt toolkitu z uprawnieniami roota (są
potrzebne do montowania obrazu Minixa). Pojawi się menu:

```
== 1) Uruchom minixa
== 2) Stwórz backup obecnego obrazu
== 3) Rozpocznij od czystego obrazu
== 4) Przywróć poprzednią wersję
== 5) Wyeksportuj zmienione pliki do archiwum
== 6) Przenieś aktualny obraz na nośnik zewnętrzny
```

Dopóki menu jest otwarte, pliki Minixa są widoczne w katalogu
`~/minix-toolkit/minix_usr` i można je edytować z poziomu Ubuntu. Pełny opis
toolkitu: `~/minix-toolkit/README.md`.

Wyjście z dystrybucji: polecenie `exit`.

Pliki Windows są widoczne w Linuksie pod `/mnt/c/...`, a pliki z dystrybucji
w Eksploratorze Windows pod adresem `\\wsl$\SOI-toolkit`.

---

**UWAGA: jądro jest globalne**
```
========================================================================
 Wpis kernel= w pliku .wslconfig dotyczy WSZYSTKICH dystrybucji WSL2
 na Twoim koncie Windows - nie tylko SOI-toolkit.
========================================================================
```

Po instalacji z jądra `bzImage-minix` korzystają także:

- Docker Desktop (jego silnik działa w WSL2),
- Twoje własne Ubuntu, Debian i każda inna dystrybucja WSL2.

Zwykle niczego to nie zmienia - to standardowe jądro WSL2 z dodaną obsługą Minix.
Jeśli jednak coś przestanie działać:

- uruchom `.\uninstall.ps1` (przywraca poprzednie ustawienie jądra), albo
- usuń ręcznie linię `kernel=...` z pliku `.wslconfig` i wykonaj `wsl --shutdown`.

Jeśli miałeś już własne jądro w `.wslconfig`, instalator zapyta, co zrobić:
zakomentować je i wpisać jądro Minix, zostawić Twoje (wtedy Minix nie będzie
działał) albo przerwać. Bez Twojej zgody nic nie zmieni.

---

## Aktualizacja

Gdy w repozytorium pojawi się nowsza wersja:

```powershell
cd $env:USERPROFILE\SOI-toolkit
git pull
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

`git pull` pobiera aktualne skrypty i sumy kontrolne.

- **Jądro**: instalator wykryje, że plik na dysku ma inną sumę SHA256 niż aktualna,
  i zapyta, czy pobrać nową wersję.
- **Środowisko Ubuntu**: instalator wykryje istniejącą dystrybucję i zapyta, czy ją
  usunąć i zaimportować od nowa. To **kasuje wszystkie pliki w dystrybucji** (także
  Twój obraz Minixa ze zmianami), dlatego najpierw skopiuj swoją pracę na dysk
  Windows, np.:

  ```bash
  cp ~/minix-toolkit/minix203.img.cur /mnt/c/Users/jan/Desktop/
  ```

  Samo jądro można zaktualizować bez ruszania dystrybucji: wybierz w menu opcję `[2]`.

---

## Deinstalacja

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```

Uprawnienia administratora nie są potrzebne. Deinstalator:

1. usuwa dystrybucję `SOI-toolkit` (pyta o zgodę - kasuje to pliki w jej środku),
2. robi kopię zapasową `.wslconfig` i **przywraca poprzednie jądro**: jeśli instalator
   zakomentował Twoje wcześniejsze jądro, zostanie ono odkomentowane; w przeciwnym
   razie znika tylko linia `kernel=` dodana przez instalator,
3. pyta, czy usunąć plik jądra, katalog `C:\Users\<ty>\WSL\SOI-toolkit` i pobrany obraz,
4. wykonuje `wsl --shutdown`.

Opcje:

```powershell
.\uninstall.ps1 -KeepKernel   # zostaw jadro Minix i .wslconfig, usun tylko dystrybucje
.\uninstall.ps1 -KeepData     # zostaw dystrybucje i jej pliki, przywroc tylko jadro
```

---

## Troubleshooting

**1. `mount: unknown filesystem type 'minix'`**

Jądro Minix nie jest załadowane. Sprawdź w dystrybucji:

```bash
grep minix /proc/filesystems
```

Brak wyniku oznacza, że działa inne jądro. Sprawdź, czy plik
`C:\Users\<ty>\.wslconfig` zawiera linię `kernel=...bzImage-minix` w sekcji `[wsl2]`
(podwójne ukośniki!), a potem zrestartuj WSL:

```powershell
wsl --shutdown
```

Nowe jądro wczytuje się dopiero po pełnym zatrzymaniu WSL.

**2. WSL nie startuje po instalacji jądra**

Wyłącz własne jądro: otwórz `notepad $env:USERPROFILE\.wslconfig`, usuń linię
`kernel=...` (albo wstaw `#` na jej początku), zapisz i wykonaj `wsl --shutdown`.
WSL wróci do standardowego jądra. Możesz też przywrócić kopię zapasową
`.wslconfig.bak.*` z katalogu domowego. Jeśli Twoja nazwa użytkownika zawiera
polskie znaki lub spacje, a WSL zgłasza brak pliku jądra, przenieś `bzImage-minix`
do prostej ścieżki (np. `C:\WSL\bzImage-minix`) i popraw linię `kernel=`.

**3. Po uruchomieniu jesteś `root`, a nie `student`**

Uruchamiaj dystrybucję ze wskazaniem użytkownika:

```powershell
wsl -d SOI-toolkit -u student
```

Na stałe ustawia to wartość `DefaultUid` w rejestrze (instalator robi to sam).
Ręcznie: sprawdź numer użytkownika poleceniem `wsl -d SOI-toolkit -u root id -u student`
(zwykle 1000), a potem w PowerShell:

```powershell
Get-ChildItem HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss |
  Where-Object { (Get-ItemProperty $_.PSPath).DistributionName -eq 'SOI-toolkit' } |
  ForEach-Object { Set-ItemProperty $_.PSPath -Name DefaultUid -Value 1000 }
```

**4. Import się nie powiódł (`wsl --import` zgłasza błąd)**

- Sprawdź wolne miejsce na dysku `C:` - potrzeba kilku GB ponad sam pobrany plik.
- Sprawdź sumę SHA256 pobranego obrazu (sekcja niżej) - uszkodzony plik pobierz ponownie.
- Zaktualizuj WSL: `wsl --update`, potem `wsl --shutdown` i uruchom instalator jeszcze raz.

**5. `curl.exe` nie znaleziony**

Windows 10 (od wersji 1803) i Windows 11 mają `curl.exe` wbudowany. Jeśli go brakuje,
instalator zaproponuje instalację przez `winget` lub `choco`. Ręcznie: pobierz curl
z https://curl.se/windows/, rozpakuj i dodaj katalog `bin` do zmiennej PATH.

**6. `minix-toolkit: command not found`**

`minix-toolkit` to nazwa katalogu, nie polecenia. Uruchamiaj toolkit tak:

```bash
cd ~/minix-toolkit
sudo ./minix.sh
```

**7. "Nie można załadować pliku install.ps1, ponieważ uruchamianie skryptów jest wyłączone"**

Uruchamiaj skrypt dokładnie tak, jak w instrukcji:
`powershell -ExecutionPolicy Bypass -File .\install.ps1`.

**8. Instalator twierdzi, że wirtualizacja jest wyłączona**

Wejdź do BIOS/UEFI (zwykle klawisz F2, F10 lub Del przy starcie komputera) i włącz
opcję "Intel Virtualization Technology" (VT-x) albo "SVM Mode" (AMD-V).

**9. Po restarcie instalator znów prosi o restart**

Zainstaluj zaległe aktualizacje Windows (Windows Update), wykonaj `wsl --update`
i dopiero wtedy uruchom instalator ponownie.

---

## Weryfikacja integralności

Suma SHA256 to "odcisk palca" pliku - jeśli zgadza się z opublikowaną, plik pobrał
się poprawnie i nikt go nie podmienił. Instalator sprawdza sumy automatycznie.
Ręcznie:

```powershell
Get-FileHash $env:USERPROFILE\WSL\bzImage-minix -Algorithm SHA256
Get-FileHash $env:USERPROFILE\Downloads\ubuntu-minix.tar.gz -Algorithm SHA256
```

`Get-FileHash` wypisuje sumę pliku. Porównaj ją z wartością w pliku
[`SHA256SUMS.txt`](SHA256SUMS.txt) w tym repozytorium (wielkość liter nie ma
znaczenia). Podgląd pliku z sumami:

```powershell
curl.exe -L https://raw.githubusercontent.com/AdamCofala/SOI-toolkit/main/SHA256SUMS.txt
```

Jeśli sumy się różnią, usuń plik i pobierz go ponownie.

---

## Struktura repozytorium

```
install.ps1       instalator (interaktywny, mozna uruchamiac wielokrotnie)
uninstall.ps1     deinstalator (przywraca poprzednie jadro w .wslconfig)
SHA256SUMS.txt    sumy kontrolne artefaktow
README.md         ten plik
```

Duże pliki nie leżą w repozytorium, tylko w
[GitHub Releases](https://github.com/AdamCofala/SOI-toolkit/releases):

- `bzImage-minix` - jądro WSL2 zbudowane z `CONFIG_MINIX_FS=y`,
- `ubuntu-minix.tar.gz` - Ubuntu 26.04 z Minix Toolkit (`/home/student/minix-toolkit`),
  QEMU, obrazem Minixa 2.0.3 i użytkownikiem `student`.

Co instalator zostawia na dysku:

```
C:\Users\<ty>\WSL\bzImage-minix        jadro
C:\Users\<ty>\WSL\SOI-toolkit\         dysk wirtualny dystrybucji (tryb pelny)
C:\Users\<ty>\.wslconfig               wpis kernel= w sekcji [wsl2]
C:\Users\<ty>\.wslconfig.bak.*         kopie zapasowe sprzed kazdej zmiany
```

Kody wyjścia `install.ps1`: `0` sukces, `1` brak wymagań wstępnych, `2` błąd pobierania
lub sumy SHA256, `3` błąd importu, `4` przerwano przez użytkownika.

---

## Licencja i podziękowania

- Minix Toolkit: projekt autorstwa peku33 - dziękujemy za narzędzie, na którym
  opiera się to środowisko.
- Jądro powstało ze źródeł jądra WSL2 udostępnianych przez Microsoft
  (licencja GPL-2.0).
- Skrypty instalacyjne: jeśli w repozytorium jest plik `LICENSE`, obowiązują jego
  warunki; jeśli go nie ma, o zgodę na wykorzystanie poza zajęciami zapytaj autora.

Projekt dydaktyczny, bez gwarancji. Błędy i uwagi zgłaszaj w zakładce Issues.
