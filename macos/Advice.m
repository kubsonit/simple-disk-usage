// Explanations and recommendations in plain words. No UI here.
#import "Core.h"
#import <AppKit/NSWorkspace.h>

NSString *RunTool(NSString *tool, NSArray<NSString *> *arguments, int *status) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:tool];
    task.arguments = arguments;
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = pipe;
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:nil]) { if (status) *status = -1; return nil; }
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (status) *status = task.terminationStatus;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

@implementation SystemAction

+ (SystemAction *)snapshots {
    static SystemAction *a;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        a = [SystemAction new];
        a.name = @"Usuń lokalne migawki Time Machine";
        a.effect = @"Znikną lokalne kopie z ostatnich godzin. Kopie na dysku Time Machine zostają. macOS zapyta o hasło administratora.";
        a.command = @"/usr/bin/tmutil thinlocalsnapshots / 999999999999 4";
    });
    return a;
}

+ (SystemAction *)storageSettings {
    static SystemAction *a;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        a = [SystemAction new];
        a.name = @"Otwórz ustawienia pamięci masowej";
        a.effect = @"W Ustawieniach systemowych widać tam kopie iPhone'ów, duże pliki i aplikacje. macOS usuwa je we właściwy sposób.";
        a.url = @"x-apple.systempreferences:com.apple.settings.Storage";
    });
    return a;
}

- (NSString *)run {
    if (self.url) return [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:self.url]] ? nil : @"Nie udało się otworzyć ustawień.";
    int status = 0;
    NSString *out = RunTool(@"/usr/bin/osascript", @[@"-e", [NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges", self.command]], &status);
    if (status == 0) return nil;
    return [out containsString:@"-128"] ? @"" : out.length ? out : @"macOS nie wykonał tego zadania."; // -128: cancelled
}
@end

@implementation Explanation
@end

@implementation Advice

// Path below the disk (regular expression), explanation, action. The first match wins.
static NSArray<NSArray *> *Known(void) {
    static NSArray *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SystemAction *storage = SystemAction.storageSettings;
        id none = NSNull.null;
        known = @[
            @[@"private/var/vm(/.*)?", @"Pamięć wymiany i plik uśpienia. macOS używa ich, gdy brakuje pamięci RAM. Zostaw je w spokoju.", none],
            @[@"private/var/folders(/.*)?", @"Pliki tymczasowe i cache macOS oraz programów. Stare usuwa okno Czyszczenie, resztę macOS sprząta sam, najpewniej po ponownym uruchomieniu.", none],
            @[@"private/(var/)?tmp(/.*)?", @"Pliki tymczasowe. macOS sprząta je sam.", none],
            @[@"private/var/log(/.*)?|library/logs(/.*)?", @"Dzienniki macOS. macOS sam usuwa stare.", none],
            @[@"private/var/db(/.*)?|private(/.*)?", @"Dane i ustawienia macOS. Nie usuwaj ręcznie.", none],
            @[@"system(/.*)?", @"macOS. Ten folder jest chroniony i nie da się go zmienić.", none],
            @[@"(usr|bin|sbin|cores|dev)|usr/(?!local).*", @"Część macOS. Nie usuwaj.", none],
            @[@"(opt/homebrew|usr/local/(cellar|homebrew))(/.*)?", @"Programy zainstalowane przez Homebrew. Zbędne wersje usuwa polecenie brew cleanup, a cały program brew uninstall.", none],
            @[@"opt(/.*)?|usr/local(/.*)?|nix(/.*)?", @"Programy i narzędzia zainstalowane poza App Store. Odinstaluj je tak, jak zostały zainstalowane.", none],
            @[@"\\.(spotlight-v100|fseventsd|documentrevisions-v100|temporaryitems)(/.*)?", @"Indeks wyszukiwania i historia wersji dokumentów. Zarządza nimi macOS.", none],
            @[@"\\.trashes(/.*)?|users/[^/]+/\\.trash(/.*)?", @"Kosz. Opróżnisz go w oknie Czyszczenie albo w Finderze.", none],
            @[@".*/mobilesync(/.*)?", @"Kopie zapasowe iPhone'ów i iPadów. Mogą być jedyną kopią zdjęć i wiadomości. Usuwaj je w Finderze lub w ustawieniach pamięci, po rozmowie z właścicielem.", storage],
            @[@".*\\.photoslibrary(/.*)?", @"Biblioteka aplikacji Zdjęcia: wszystkie zdjęcia, filmy i albumy. Nie ruszaj plików w środku. Zdjęcia usuwa się w aplikacji Zdjęcia. Miejsce zwalnia też opcja „Optymalizuj pamięć Maca” w jej ustawieniach.", none],
            @[@".*\\.(musiclibrary|tvlibrary)(/.*)?", @"Biblioteka aplikacji Muzyka lub TV. Usuwaj utwory i filmy w tej aplikacji.", none],
            @[@".*\\.(fcpbundle|imovielibrary|logicx|band)(/.*)?", @"Projekt filmu lub muzyki razem z materiałami. Pliki tymczasowe projektu usuwa się w programie, który go utworzył.", none],
            @[@".*\\.(sparsebundle|backupbundle)(/.*)?", @"Obraz dysku, często kopia zapasowa Time Machine z innego Maca. Sprawdź, czy nie jest jedyna.", none],
            @[@"(.*/)?steamapps(/.*)?", @"Gry ze Steam. Odinstaluj je w Steam, wtedy nie zostaną resztki. Zapisy gier są zwykle w chmurze Steam, ale nie zawsze.", none],
            @[@"applications/[^/]+\\.app(/.*)?|users/[^/]+/applications/[^/]+\\.app(/.*)?", @"Zainstalowana aplikacja. Usuń całą aplikację, nie pliki w środku. Jeśli ma własny program do odinstalowania, użyj go. Jej dane zostaną w folderze Biblioteki użytkownika.", none],
            @[@"applications(/.*)?", @"Zainstalowane aplikacje.", none],
            @[@"library/updates(/.*)?", @"Pobrane aktualizacje macOS. Znikną po instalacji.", none],
            @[@"library/developer(/.*)?", @"Narzędzia programistyczne Apple. Xcode i jego symulatory usuwa się w ustawieniach pamięci lub w Xcode.", storage],
            @[@"library(/.*)?", @"Wspólne dane programów i dodatki do macOS. Bez wiedzy, do czego służy dany podfolder, lepiej go nie usuwać.", none],
            @[@"users/[^/]+/library/caches(/.*)?|users/[^/]+/library/containers/[^/]+/data/library/caches(/.*)?", @"Cache programów. Programy odtworzą te pliki. Najbezpieczniej usuwać je w oknie Czyszczenie, przy zamkniętym programie.", none],
            @[@"users/[^/]+/library/developer/xcode/deriveddata(/.*)?", @"Pliki pośrednie Xcode. Xcode zbuduje je ponownie. Usuwa je okno Czyszczenie.", none],
            @[@"users/[^/]+/library/developer/(coresimulator|xcode/ios devicesupport)(/.*)?", @"Symulatory iPhone'a i pliki do debugowania urządzeń. Zbędne usuwa się w Xcode, w oknie Devices and Simulators.", none],
            @[@"users/[^/]+/library/containers/com\\.docker\\.docker(/.*)?|.*/docker\\.raw", @"Dysk Dockera: obrazy, kontenery i ich dane. Zbędne usuwa polecenie docker system prune. Nie usuwaj tego pliku ręcznie, jeśli kontenery są potrzebne.", none],
            @[@"users/[^/]+/library/mobile documents(/.*)?", @"iCloud Drive. Usunięcie tutaj usuwa pliki także z chmury i innych urządzeń. Żeby zwolnić miejsce, kliknij plik prawym przyciskiem w Finderze i wybierz „Usuń pobrane”.", none],
            @[@"users/[^/]+/library/cloudstorage(/.*)?", @"Dysk w chmurze, na przykład OneDrive, Google Drive lub Dropbox. Usunięcie tutaj usuwa pliki także z chmury. Miejsce zwolnisz w Finderze: prawy przycisk i „Usuń pobrane” lub „Zwolnij miejsce”.", none],
            @[@"users/[^/]+/library/(mail|messages)(/.*)?", @"Poczta lub wiadomości tego użytkownika. Usuwaj je w aplikacji Mail lub Wiadomości.", none],
            @[@".*/node_modules(/.*)?", @"Biblioteki projektu programistycznego. Odtworzy je polecenie npm install, jeśli projekt nadal jest potrzebny.", none],
            @[@"users/[^/]+/library(/.*)?", @"Ustawienia i dane programów tego użytkownika. Usunięcie może skasować hasła, pocztę albo zapisy gier.", none],
            @[@"users/[^/]+", @"Folder domowy użytkownika: dokumenty, zdjęcia, biurko i ustawienia. Nie usuwaj całego folderu.", none],
            @[@"users", @"Foldery domowe wszystkich użytkowników tego Maca.", none],
            @[@".*\\.(pst|ost|olm)", @"Poczta Outlook. Taki plik bywa jedyną kopią wiadomości.", none],
            @[@".*\\.(vhdx?|vmdk|vdi|qcow2|hdd|utm|pvm|vmwarevm)(/.*)?", @"Maszyna wirtualna. W środku jest cały osobny system z danymi.", none],
            @[@".*\\.ipsw", @"Oprogramowanie iPhone'a lub iPada. macOS pobierze je ponownie, jeśli będzie potrzebne.", none],
            @[@".*\\.(dmg|iso|img|xip)", @"Obraz dysku, zwykle instalator. Jeśli program jest już zainstalowany albo da się go pobrać ponownie, zwykle można go usunąć.", none],
            @[@".*\\.m?pkg", @"Instalator programu. Jeśli program jest już zainstalowany, a plik leży w Pobranych, zwykle można go usunąć.", none],
            @[@".*\\.(bak|tib|tibx|mrimg|wim)", @"Kopia zapasowa lub obraz dysku. Sprawdź, czy nie jest jedyna.", none],
        ];
    });
    return known;
}

+ (Explanation *)explain:(Node *)n {
    NSString *path = n.fullPath, *below = [[Files partsBelowVolume:path] componentsJoinedByString:@"/"];
    Explanation *x = [Explanation new];
    if (!below.length) { x.text = @"Cały dysk."; return x; }
    for (NSArray *k in Known()) {
        NSRange all = NSMakeRange(0, below.length);
        NSRegularExpression *r = [NSRegularExpression regularExpressionWithPattern:[NSString stringWithFormat:@"^(?:%@)$", k[0]] options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators error:nil];
        if (![r firstMatchInString:below options:0 range:all]) continue;
        x.text = k[1];
        // The settings are about this Mac, not about the disk of another one.
        if (k[2] != NSNull.null && ![path hasPrefix:@"/Volumes/"]) x.action = k[2];
        return x;
    }
    if ([self isCloud:path]) { x.text = @"Folder synchronizowany z iCloud. Usunięcie tutaj usuwa pliki także z chmury i innych urządzeń. Żeby zwolnić miejsce, kliknij go prawym przyciskiem w Finderze i wybierz „Usuń pobrane”."; return x; }
    NSString *type = n.isFolder ? [Analysis sortedTypes:[Analysis byType:n]].firstObject : [Analysis typeOf:n inherited:[Analysis typeOfFolder:path.stringByDeletingLastPathComponent] level:0];
    __block int64_t used = n.isFolder ? 0 : n.used;
    if (n.isFolder) [Analysis eachFile:n skipSystem:NO do:^(Node *f) { used = MAX(used, f.used); }];
    x.text = [NSString stringWithFormat:@"Nie znam tego miejsca. %@ Ostatnio używane: %@. Zapytaj właściciela, zanim coś usuniesz.",
        type ? [NSString stringWithFormat:@"%@%@.", n.isFolder ? @"Najwięcej zajmuje tu: " : @"Rodzaj: ", type.lowercaseString] : @"Folder jest pusty.", [Files date:used ?: n.used]];
    return x;
}

+ (BOOL)isCloud:(NSString *)path {
    NSString *library = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"], *low = [path stringByAppendingString:@"/"].lowercaseString;
    for (NSString *place in @[@"Mobile Documents/", @"CloudStorage/"]) if ([low hasPrefix:[library stringByAppendingPathComponent:place].lowercaseString]) return YES;
    // Desktop and Documents can be kept in iCloud too.
    NSNumber *cloud = nil;
    [[NSURL fileURLWithPath:path] getResourceValue:&cloud forKey:NSURLIsUbiquitousItemKey error:nil];
    return cloud.boolValue;
}

// Recommendations for the customer. Never a made-up date: a healthy disk can fail tomorrow.
+ (NSArray<NSString *> *)recommend:(NSArray<Disk *> *)disks volumes:(NSArray<Volume *> *)volumes space:(NSDictionary *)space today:(NSDate *)today {
    NSMutableArray *r = [NSMutableArray new];
    BOOL allGood = YES;
    for (Disk *d in disks) {
        NSString *say = d.health == HealthBad ? (d.internal ? @"oddaj komputer do serwisu jak najszybciej. Najpierw skopiuj dane." : @"wymień dysk jak najszybciej. Najpierw skopiuj dane.")
            : d.worsening ? @"błędów przybywa. Zrób kopię danych i zaplanuj naprawę lub wymianę."
            : d.lifeLeft && d.lifeLeft.intValue <= 20 ? [NSString stringWithFormat:@"zaplanuj wymianę, zostało %@%% żywotności.", d.lifeLeft]
            : d.health == HealthWarning ? @"zrób kopię danych i skontroluj dysk za 3 miesiące."
            : d.health == HealthGood && !d.ssd && d.hours.longLongValue > 40000 ? [NSString stringWithFormat:@"działa bez błędów, ale ma %@ godzin pracy. Zaplanuj wymianę w ciągu roku.", [Files number:d.hours.longLongValue]] : nil;
        if (say) [r addObject:[NSString stringWithFormat:@"%@: %@", d.model, say]];
        if (d.health != HealthGood) allGood = NO;
    }
    for (Volume *v in volumes) {
        NSNumber *days = v.key ? [SpaceHistory daysLeft:space[v.key] today:today] : nil;
        if (days && days.intValue <= 180) [r addObject:[NSString stringWithFormat:@"Dysk %@ w obecnym tempie zapełni się %@.", v.name, [SpaceHistory inWords:days.intValue]]];
        else if (v.available < v.total / 10) [r addObject:[NSString stringWithFormat:@"Dysk %@ ma mało wolnego miejsca. Rozważ dysk zewnętrzny albo przeniesienie części danych.", v.name]];
    }
    if (!r.count) [r addObject:allGood && disks.count ? @"Dyski nie zgłaszają problemów. Następna kontrola za rok." : @"Nie wszystkie dyski podały dane o swoim stanie, więc nie da się ich ocenić."];
    [r addObject:@"Regularnie rób kopię ważnych danych, na przykład w Time Machine na innym dysku."];
    return r;
}

// --- before replacing a disk or a Mac ---

+ (int)newDiskSize:(int64_t)used {
    static const int sizes[] = { 256, 512, 1000, 2000, 4000, 8000, 12000, 16000, 20000, 24000 }; // GB as makers count them
    for (int i = 0; i < 10; i++) if (sizes[i] * 1e9 * 0.8 >= used) return sizes[i]; // keeps 20% free
    return 0;
}

+ (NSString *)replacement:(Disk *)disk used:(int64_t)used scan:(Scanner *)scan scanned:(NSString *)scanned fileVault:(NSNumber *)fileVault {
    int size = [self newDiskSize:used];
    NSMutableArray *t = [NSMutableArray arrayWithArray:@[
        [NSString stringWithFormat:@"%@ (%@)", disk.model, disk.volumeNames], @"",
        [@"Danych do przeniesienia: " stringByAppendingString:[Files format:used]],
        [NSString stringWithFormat:@"Najmniejszy sensowny dysk: %@ (zostawia 20%% wolnego)", size == 0 ? @"jeden dysk nie wystarczy" : size >= 1000 ? [NSString stringWithFormat:@"%d TB", size / 1000] : [NSString stringWithFormat:@"%d GB", size]],
        [@"Złącze obecnego dysku: " stringByAppendingString:disk.bus],
        [NSString stringWithFormat:@"Stan obecnego dysku: %@%@", disk.healthText, disk.notes.count ? [@". " stringByAppendingString:[disk.notes componentsJoinedByString:@"; "]] : @""],
        @"", [NSString stringWithFormat:@"Na co uważać (sprawdzono %@):", scanned]]];
    if (disk.internal) [t addObject:@"• To wbudowany dysk Maca z procesorem M. Zwykle nie da się go wymienić ani sklonować na inny. Dane przenosi na nowego Maca Asystent migracji."];
    if (disk.health == HealthBad || disk.worsening) [t addObject:@"• Dysk może zawieść w trakcie. Najpierw skopiuj najważniejsze dane."];
    int64_t cloud = scan->cloudFiles, cloudBytes = scan->cloudBytes;
    if (cloud > 0) [t addObject:[NSString stringWithFormat:@"• Pliki tylko w chmurze: %@ (%@). Kopia ich nie obejmie. Upewnij się, że klient zna hasło do konta.", [Files number:cloud], [Files format:cloudBytes]]];
    if (disk.internal) {
        if (fileVault.boolValue) [t addObject:@"• FileVault jest włączony. Przed pracą zapisz klucz odzyskiwania."];
        if (!fileVault) [t addObject:@"• Nie udało się sprawdzić FileVault. Sprawdź go w Ustawieniach systemowych."];
    }
    if (scan.deniedFolders > 0) [t addObject:[NSString stringWithFormat:@"• Foldery bez dostępu: %@. Zwykłe kopiowanie je pominie.", [Files number:scan.deniedFolders]]];
    [t addObject:@"• Skopiowanie samych plików nie przenosi programów i ustawień. Do tego służy Asystent migracji lub kopia Time Machine."];
    return [t componentsJoinedByString:@"\n"];
}

+ (NSNumber *)fileVault {
    NSString *out = RunTool(@"/usr/bin/fdesetup", @[@"status"], NULL);
    return [out containsString:@"FileVault is On"] ? @YES : [out containsString:@"FileVault is Off"] ? @NO : nil;
}

+ (BOOL)hasSnapshots { return [RunTool(@"/usr/bin/tmutil", @[@"listlocalsnapshots", @"/"], NULL) containsString:@"com.apple.TimeMachine."]; }
@end
