# Simple Disk Usage na macOS

Wersja programu na Maca: pokazuje, co zajmuje miejsce na dysku. Dla Maców z procesorem z serii M i macOS 13 lub nowszym. Natywny program w Objective-C, kompilowany narzędziami Apple, bez zewnętrznych bibliotek.

## Co umie

- **Foldery, największe pliki, rodzaje plików i mapa** całego dysku lub wybranego folderu.
- **Co urosło** od wcześniejszego skanu tego samego dysku.
- **Stare duże pliki** (od 50 MB, nieużywane od roku) i **duplikaty** (porównywane całą zawartością). Klony APFS nie liczą się jako duplikaty, bo nie zajmują dodatkowego miejsca.
- **Zwolnij miejsce** i **Czyszczenie**: cache przeglądarek i programów, pliki tymczasowe, dzienniki, Kosz, stare instalatory, zbędne kopie, dawno nieużywane gry ze Steam, migawki Time Machine. Program sam zaznacza tylko to, co odtworzy się samo.
- **Co to jest?**: wyjaśnia, do czego służy folder i co się stanie po jego usunięciu.
- **Przenieś na inny dysk**: kopiuje, porównuje każdy plik z oryginałem i dopiero wtedy usuwa oryginał.
- **Stan dysków** z danych SMART i ostrzeżenia w tle o błędach i kończącym się miejscu.
- **Serwis**: przyjęcie i wydanie komputera, raport dla klienta (HTML, do druku lub PDF), kontrola przed wymianą dysku lub Maca.

Części macOS, głównych folderów użytkownika i plików z wnętrza bibliotek (na przykład Zdjęć) nie da się usunąć.

## Instalacja

```sh
xcode-select --install   # tylko jeśli brakuje narzędzi Apple
sh macos/build.sh
open macos/build/SimpleDiskUsage-1.4.0.pkg
```

Instalator pyta, czy zainstalować program dla wszystkich (wymaga hasła administratora), czy tylko dla Ciebie (folder `~/Applications`). `build.sh` uruchamia też testy automatyczne i nie tworzy instalatora, jeśli któryś się nie uda.

Pakiet nie ma podpisu Apple Developer ID. Pobrany z internetu zostanie najpierw zablokowany. Dopuść go w **Ustawienia systemowe > Prywatność i ochrona**.

## Pełny dostęp do dysku

Bez tej zgody macOS ukrywa część folderów i Kosz. Włącz program w **Ustawienia systemowe > Prywatność i ochrona > Pełny dostęp do dysku** i uruchom go ponownie. Po aktualizacji zgodę trzeba nadać od nowa, bo program nie ma stałego podpisu.

## Skróty

| Klawisz | Działanie |
|---|---|
| Enter, ⌘↓ | otwórz folder |
| Backspace, ⌘↑ | folder wyżej |
| ⌘R | skanuj ponownie lub zatrzymaj |
| ⌘I | co to jest? |
| ⌘C | kopiuj ścieżkę |
| ⌘Backspace | przenieś do Kosza |
| ⌥⌘Backspace | usuń trwale |

## Czego nie umie

- SMART działa dla dysków NVMe. Dyski na USB zwykle nie podają na Macu swojego stanu.
- Pliki z kilkoma nazwami (twarde dowiązania) i klony APFS liczą się w rozmiarach folderów wielokrotnie.
- „Poza skanem” to miejsce, którego nie widać w folderach: pamięć wymiany, migawki, ukryte dane macOS i foldery bez dostępu.

Dane programu są w `~/Library/Application Support/Simple Disk Usage`. Plik `logo.svg`, `logo.png` lub `logo.jpg` w tym folderze zastąpi logo w raportach.

## Odinstalowanie

Wyłącz ostrzeganie w oknie **Stan dysków**, zamknij program i przenieś go z Aplikacji do Kosza.
