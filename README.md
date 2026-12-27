# Simple Disk Usage

Pokazuje, które pliki i foldery zajmują najwięcej miejsca na dysku. Windows 10 i 11, 64-bit. Nie wymaga niczego poza systemem.

## Instalacja

Uruchom `SimpleDiskUsage-Setup.exe`. Program odinstalujesz w Ustawieniach Windows, w sekcji Aplikacje.

Instalacja bez pytań, na przykład na komputerze klienta: `SimpleDiskUsage-Setup.exe /S`. Bez instalacji wystarczy skopiować samo `SimpleDiskUsage.exe` na pendrive.

## Aktualizacje

Program sprawdza wydania na GitHubie przy starcie i co godzinę. Gdy jest nowa wersja, dolny przycisk po lewej robi się czerwony i pobiera ją, instaluje i uruchamia program ponownie. Kopia bez instalacji otwiera tylko stronę pobierania.

## Obsługa

| Akcja | Klawisz lub mysz |
|---|---|
| Skanowanie dysku | kliknięcie dysku po lewej |
| Wejście do folderu | dwuklik lub Enter |
| Folder wyżej | Backspace |
| Dowolny folder nadrzędny | kliknięcie elementu ścieżki nad tabelą |
| Skopiowanie ścieżki | ikona obok ścieżki |
| Do Kosza | Delete |
| Usunięcie trwałe | Shift+Delete |
| Ponowne skanowanie | F5 |

Widok wybiera się z listy nad tabelą. Każdy dotyczy otwartego folderu:

- **Foldery**: zawartość od największej.
- **Co urosło**: foldery, które najbardziej urosły od ostatniego skanu z wcześniejszego dnia. Działa dla całych dysków. Program zapisuje jeden skan dziennie i pamięta 12 ostatnich w `%LOCALAPPDATA%\Simple Disk Usage` na badanym komputerze. Odinstalowanie ich nie usuwa.
- **Największe pliki**: 500 największych, razem z podfolderami.
- **Stare duże pliki**: od 50 MB, od roku nieotwierane, niezmieniane i nieskopiowane na ten dysk. Jeśli Windows nie zapisuje dat otwarcia, program to napisze.
- **Duplikaty**: identyczne pliki od 1 MB, porównane po zawartości. Pliki dostępne tylko w chmurze są pomijane.
- **Rodzaje plików**: wideo, gry, kopie telefonów i inne. Dwuklik pokazuje największe pliki danego rodzaju.
- **Mapa**: każdy prostokąt to plik. Dwuklik wchodzi do folderu.

Stare pliki i duplikaty pomijają Windows i foldery programów.

## Narzędzia

- **Czyszczenie**: pliki tymczasowe i pobrane aktualizacje starsze niż 7 dni, cache przeglądarek i Kosz. Usuwa trwale to, co jest zaznaczone. Pomija foldery archiwów otwartych w 7-Zip, WinRAR i Eksploratorze, bo ktoś mógł tam pracować na dokumentach. Podgląd pokazuje 500 największych plików każdej pozycji. Hasła, historia i ciasteczka zostają. Przeglądarka musi być zamknięta.
- **Stan dysków**: SMART z dysków NVMe i SATA. Dyski SATA w stacjach USB wymagają praw administratora. Obudowy USB z dyskiem NVMe zwykle nie podają danych.
- **Raport dla klienta**: jeden plik HTML z polami na nazwę klienta i uwagi. PDF zapisuje się z przeglądarki (Ctrl+P). Własne logo: plik `logo.svg`, `logo.png` lub `logo.jpg` obok `SimpleDiskUsage.exe`.

Folderów systemowych nie da się usunąć, także na dysku klienta podłączonym pod inną literą. W `Windows` można czyścić tylko zawartość `Temp`, `SoftwareDistribution\Download`, `Minidump`, `LiveKernelReports` i plik `MEMORY.DMP`.

## Skąd różnice w rozmiarach

- Pliki z OneDrive dostępne tylko w chmurze liczą się jako 0 B.
- Folder `Windows` wychodzi za duży, bo część jego plików ma kilka nazw (hard links) i każda liczy się osobno.
- Bez praw administratora część folderów jest niedostępna. Ich liczba jest na dole okna.

## Kompilacja

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
```

Używa kompilatora wbudowanego w Windows, uruchamia test i tworzy program oraz instalator. Numer wersji jest w `Version.cs`.

## Licencja

[MIT](LICENSE)

Licencja nie obejmuje logo kubson (plik `logo.svg`, także wbudowany w program). Wszelkie prawa do logo są zastrzeżone. Jeśli rozpowszechniasz własną wersję programu, podmień je na swoje.
