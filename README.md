# Simple Disk Usage

Pokazuje, które pliki i foldery zajmują najwięcej miejsca na dysku, i pomaga je bezpiecznie zwolnić. Są dwie wersje, na Windows i na macOS. Żadna nie wymaga zewnętrznych bibliotek.

| | Windows | macOS |
|---|---|---|
| System | Windows 10 i 11, 64-bit | macOS 13 lub nowszy |
| Procesor | x64 | Apple, seria M (sprawdzone na M4 Pro) |
| Technologia | C#, WinForms, .NET Framework 4 | Objective-C, AppKit |
| Kod | główny folder repozytorium | [`macos/`](macos) |
| Instalator | `SimpleDiskUsage-Setup.exe` | `SimpleDiskUsage-1.4.0.pkg` |
| Stan dysków (SMART) | NVMe i SATA | NVMe |
| Opis | poniżej | [macos/README.md](macos/README.md) |

Dalsza część tego pliku dotyczy wersji na Windows.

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
| Co to jest? | F1 |
| Przeniesienie folderu na inny dysk | prawy przycisk myszy |

Widok wybiera się z listy nad tabelą. Każdy dotyczy otwartego folderu:

- **Foldery**: zawartość od największej.
- **Co urosło**: foldery, które najbardziej urosły od ostatniego skanu z wcześniejszego dnia. Działa dla całych dysków. Program zapisuje jeden skan dziennie i pamięta 12 ostatnich w `%LOCALAPPDATA%\Simple Disk Usage` na badanym komputerze. Są tam też historia dysków i wizyty serwisowe. Odinstalowanie ich nie usuwa.
- **Największe pliki**: 500 największych, razem z podfolderami.
- **Stare duże pliki**: od 50 MB, od roku nieotwierane, niezmieniane i nieskopiowane na ten dysk. Jeśli Windows nie zapisuje dat otwarcia, program to napisze.
- **Duplikaty**: identyczne pliki od 1 MB, porównane po zawartości. Pliki dostępne tylko w chmurze są pomijane.
- **Rodzaje plików**: wideo, gry, kopie telefonów i inne. Dwuklik pokazuje największe pliki danego rodzaju.
- **Mapa**: każdy prostokąt to plik. Dwuklik wchodzi do folderu.

Stare pliki i duplikaty pomijają Windows i foldery programów.

## Narzędzia

- **Zwolnij miejsce**: po przeskanowaniu całego dysku podajesz, ile GB potrzebujesz. Program układa listę od najbezpieczniejszych rzeczy i pisze, co się stanie po usunięciu. Sam zaznacza tylko to, co programy odtworzą. Stare instalatory, kopie plików i stare pliki zaznacza człowiek. Kopie są porównywane jeszcze raz tuż przed usunięciem. Gry rozpoznaje tylko ze Steam (nieuruchamiane od 180 dni) i odinstalowuje je przez Steam.
- **Co to jest?**: wyjaśnia zaznaczony plik lub folder. Przy hibernacji, `WinSxS` i `Windows.old` uruchamia właściwe narzędzie Windows, a przy punktach przywracania otwiera ich ustawienia.
- **Przenieś na inny dysk**: kopiuje folder, porównuje każdy plik z oryginałem i dopiero potem usuwa oryginał. Nie przenosi Windows, programów, danych programów, OneDrive ani gier ze Steam.
- **Czyszczenie**: pliki tymczasowe i pobrane aktualizacje starsze niż 7 dni, cache przeglądarek i Kosz. Usuwa trwale to, co jest zaznaczone. Pomija foldery archiwów otwartych w 7-Zip, WinRAR i Eksploratorze, bo ktoś mógł tam pracować na dokumentach. Podgląd pokazuje 500 największych plików każdej pozycji. Hasła, historia i ciasteczka zostają. Przeglądarka musi być zamknięta.
- **Stan dysków**: SMART z dysków NVMe i SATA. Dyski SATA w stacjach USB wymagają praw administratora. Obudowy USB z dyskiem NVMe zwykle nie podają danych. Każdy odczyt trafia do historii (jeden na dzień), więc widać, czy błędów przybywa.
- **Ostrzeżenia w tle**: włącza się je w oknie Stan dysków, tylko w zainstalowanym programie. Zadanie w Harmonogramie Windows działa raz dziennie i 5 minut po zalogowaniu. Ostrzega o nowych błędach, złym stanie dysku i końcu miejsca w ciągu 30 dni. Prognoza wymaga co najmniej 5 pomiarów z 7 dni.
- **Serwis, przyjęcie i wydanie**: przyjęcie zapisuje wolne miejsce i stan dysków. Wydanie tworzy raport z różnicą, listą prac i zaleceniami. Do listy trafia tylko to, co usunięto trwale lub przeniesiono tym programem.
- **Serwis, kontrola przed wymianą dysku**: ile danych trzeba przenieść, jaki dysk wystarczy i czego kopia nie obejmie (pliki tylko w chmurze, EFS, BitLocker, foldery bez dostępu).
- **Serwis, raport o dysku**: jeden plik HTML z polami na nazwę klienta i uwagi. PDF zapisuje się z przeglądarki (Ctrl+P). Własne logo: plik `logo.svg`, `logo.png` lub `logo.jpg` obok `SimpleDiskUsage.exe`.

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
