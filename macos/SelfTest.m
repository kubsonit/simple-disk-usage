// SimpleDiskUsage --selftest: run by build.sh, exit code 0 when everything passes.
#import "Core.h"
#import <copyfile.h>
#import <sys/stat.h>
#import <unistd.h>

#define CHECK(ok, ...) do { if (!(ok)) @throw [NSException exceptionWithName:@"Test" reason:[NSString stringWithFormat:@"%@ (%s:%d)", [NSString stringWithFormat:__VA_ARGS__], __FILE_NAME__, __LINE__] userInfo:nil]; } while (0)

static void Put(NSString *file, NSUInteger size, int fill, int daysOld) {
    [NSFileManager.defaultManager createDirectoryAtPath:file.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableData *d = [NSMutableData dataWithLength:size];
    memset(d.mutableBytes, fill, size);
    CHECK([d writeToFile:file atomically:NO], @"cannot write %@", file);
    if (!daysOld) return;
    struct timespec t = { DaysAgo(daysOld) / 1000000000LL, 0 };
    [NSFileManager.defaultManager setAttributes:@{ NSFileCreationDate: [NSDate dateWithTimeIntervalSince1970:t.tv_sec] } ofItemAtPath:file error:nil];
    utimensat(AT_FDCWD, file.UTF8String, (struct timespec[]){ t, t }, 0);
}

static BOOL Exists(NSString *file) { return ![Files isGone:file]; }
static Node *Child(Node *n, NSString *name) { for (Node *c in n.children) if ([c.name isEqual:name]) return c; return nil; }

static void Rules(void) {
    for (NSString *p in @[@"/", @"/System/Library/x", @"/Library", @"/Library/Keychains/a", @"/Applications", @"/Users", @"/Users/jan", @"/Users/jan/Library", @"/Users/jan/Library/Mail", @"/Users/jan/Library/Keychains/a", @"/Users/jan/Documents", @"/Users/jan/.Trash", @"/usr/bin", @"/usr/lib/a/b", @"/private/var/db/x", @"/private/etc/hosts", @"/Volumes/Backup", @"/Volumes/Mac/System/a", @"/Volumes/Mac/Users/jan", @"/a/../System", @"/System/Volumes/Data/Users/jan", @"relative/path"])
        CHECK([Files isProtected:p], @"should be protected: %@", p);
    for (NSString *p in @[@"/Applications/Gra.app", @"/Users/jan/Downloads/a", @"/Users/jan/film.mov", @"/Users/jan/Library/Caches/x", @"/Volumes/Backup/film.mkv", @"/private/tmp/a", @"/private/var/folders/ab/cd/T/x", @"/usr/local/share/x", @"/opt/homebrew", @"/Library/Application Support/x"])
        CHECK(![Files isProtected:p], @"should not be protected: %@", p);
    CHECK([[Files format:0] isEqual:@"0 B"] && [[Files format:1500] isEqual:@"1,50 KB"] && [[Files format:1000000000000] isEqual:@"1,00 TB"] && [[Files format:999999] isEqual:@"1,00 MB"], @"format");
    CHECK([Files isSystemArea:@"/Users/jan/Library/x"] && [Files isSystemArea:@"/Volumes/Mac/Library"] && ![Files isSystemArea:@"/Users/jan/Documents"], @"system area");
    CHECK([Files isInsidePackage:@"/a/Zdjęcia.photoslibrary/x.jpg"] && ![Files isInsidePackage:@"/a/Zdjęcia.photoslibrary"], @"packages");
    CHECK([[Analysis typeOfFolder:@"/System/x"] isEqual:Programs] && ![Analysis typeOfFolder:@"/Users/jan/System"] && [[Analysis typeOfFolder:@"/Users/jan/Library/Application Support/Steam/steamapps"] isEqual:Games] && [[Analysis typeOfFolder:@"/Volumes/X/Foto.photoslibrary/a"] isEqual:@"Zdjęcia"], @"type of folder");
    CHECK([Analysis level:@"/"] == 1 && [Analysis level:@"/Volumes/X"] == 1 && [Analysis level:@"/a"] == 2, @"level");
    CHECK(![Analysis isPersonal:@"Docker.raw"] && [Analysis isPersonal:@"foto.RAW"] && ![Analysis isPersonal:@"a.pkg"], @"personal files");
}

static void Updating(NSString *root) {
    NSData *(^json)(NSString *, NSString *, NSString *) = ^(NSString *version, NSString *repo, NSString *digest) {
        NSString *mac = [NSString stringWithFormat:@"{\"name\":\"SimpleDiskUsage-%@.pkg\",\"browser_download_url\":\"https://github.com/%@/releases/download/x/a.pkg\",\"digest\":%@}", version, repo, digest];
        return [[NSString stringWithFormat:@"[{\"tag_name\":\"v9.0.0\",\"assets\":[{\"name\":\"SimpleDiskUsage-Setup.exe\"}]},{\"tag_name\":\"x\",\"assets\":[%@]}]", mac] dataUsingEncoding:NSUTF8StringEncoding];
    };
    NSString *const mine = @"kubsonit/simple-disk-usage", *const digest = @"\"sha256:AB\"";
    CHECK([[Release parse:json(@"1.10.0", mine, digest) current:@"1.9.0"].version isEqual:@"1.10.0"], @"newer version");
    CHECK(![Release parse:json(@"1.9.0", mine, digest) current:@"1.9.0"] && ![Release parse:json(@"1.8.0", mine, digest) current:@"1.9.0"], @"same or older version");
    CHECK(![Release parse:json(@"2.0.0", @"someone/else", digest) current:@"1.9.0"] && ![Release parse:json(@"2.0.0", mine, @"null") current:@"1.9.0"] && ![Release parse:json(@"../2", mine, digest) current:@"1.9.0"], @"unsafe release");
    Put([root stringByAppendingString:@"/u"], 0, 0, 0);
    [@"abc" writeToFile:[root stringByAppendingString:@"/u"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    Release *u = [Release new];
    u.sha256 = @"BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD";
    CHECK([u verify:[root stringByAppendingString:@"/u"]], @"good installer refused");
    [@"abd" writeToFile:[root stringByAppendingString:@"/u"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    CHECK(![u verify:[root stringByAppendingString:@"/u"]], @"damaged installer accepted");
}

static void Scanning(NSString *root, NSString *outside) {
    NSString *(^at)(NSString *) = ^(NSString *p) { return [root stringByAppendingPathComponent:p]; };
    Put(at(@"a/b/big"), 50000, 1, 0);
    Put(at(@"a/small"), 1000, 1, 0);
    Put(at(@"top"), 10000, 1, 0);
    Put([outside stringByAppendingPathComponent:@"foreign"], 9999, 1, 0);
    mkdir(at(@"empty").UTF8String, 0755);
    // One link back to the root (a loop) and one to files that must survive.
    symlink(root.UTF8String, at(@"a/loop").UTF8String);
    symlink(outside.UTF8String, at(@"a/out").UTF8String);

    Scanner *s = [Scanner new];
    Node *tree = [s scan:root];
    CHECK(tree.size == 61000 && tree.files == 3 && tree.denied == 0 && s->links == 2, @"totals: %lld B, %d files, %d denied, %lld links", tree.size, tree.files, tree.denied, (long long)s->links);
    Node *a = tree.children[0];
    CHECK([a.name isEqual:@"a"] && a.size == 51000, @"order");
    NSArray<Node *> *top = [tree largestFiles:1];
    CHECK(top.count == 1 && [top[0].fullPath isEqual:at(@"a/b/big")], @"largest file");
    CHECK([[Scanner new] scan:at(@"missing")].denied == 1, @"missing folder");
    mkdir(at(@"locked").UTF8String, 0);
    CHECK([[Scanner new] scan:root].denied == 1, @"folder without access");
    chmod(at(@"locked").UTF8String, 0755);

    Node *small = Child(a, @"small");
    CHECK(![Files delete:@[small.fullPath] permanently:YES] && [Files isGone:at(@"a/small")], @"delete file");
    [a replace:small with:nil];
    CHECK(tree.size == 60000 && tree.files == 2 && a.size == 50000 && !small.parent, @"totals after delete");
    CHECK(![Files delete:@[a.fullPath] permanently:YES] && [Files isGone:at(@"a")], @"delete folder");
    CHECK(Exists([outside stringByAppendingPathComponent:@"foreign"]) && Exists(at(@"top")), @"delete followed a link");
}

static void Questions(NSString *root) {
    NSString *(^at)(NSString *) = ^(NSString *p) { return [root stringByAppendingPathComponent:p]; };
    Put(at(@"steamapps/intro.mp4"), 2 * MB, 1, 0);
    Put(at(@"film.mp4"), 2 * MB, 2, 0);
    Put(at(@"a&b/film copy.mp4"), 2 * MB, 2, 0);
    Put(at(@"a&b/old.bin"), 60 * MB, 3, 500);
    Put(at(@"a&b/touched.bin"), 60 * MB, 4, 500);
    utimensat(AT_FDCWD, at(@"a&b/touched.bin").UTF8String, NULL, 0);
    Put(at(@"Foto.photoslibrary/film.mp4"), 2 * MB, 2, 0); // a copy inside a library is none of our business
    Put(at(@"almost.bin"), 2 * MB, 2, 0); // same size and start, different end
    NSFileHandle *f = [NSFileHandle fileHandleForUpdatingAtPath:at(@"almost.bin")];
    [f seekToFileOffset:2 * MB - 1];
    [f writeData:[NSData dataWithBytes:"\t" length:1]];
    [f closeFile];
    CHECK(!link(at(@"film.mp4").UTF8String, at(@"hard.mp4").UTF8String), @"hard link");
    copyfile(at(@"film.mp4").UTF8String, at(@"clone.mp4").UTF8String, NULL, COPYFILE_CLONE_FORCE); // takes no space

    Node *tree = [[Scanner new] scan:root];
    NSDictionary<NSString *, NSArray *> *types = [Analysis byType:tree];
    CHECK(types[Games].count == 1 && types[Video].count == 4 && types[OtherType].count == 3 && types[@"Zdjęcia"].count == 1, @"types: %@", [types.allKeys componentsJoinedByString:@","]);
    NSArray<Node *> *old = [Analysis old:tree count:10];
    CHECK(old.count == 1 && [old[0].name isEqual:@"old.bin"], @"old files: %d", (int)old.count);
    NSArray<NSArray<Node *> *> *twins = [Analysis duplicates:[Analysis allFiles:tree skipSystem:YES] job:[Job new]];
    CHECK(twins.count == 1 && twins[0].count == 2, @"duplicates: %d groups, %d files", (int)twins.count, twins.count ? (int)twins[0].count : 0);

    NSString *keep = Snapshot.folder;
    Snapshot.folder = at(@"snapshots");
    @try {
        Node *disk = [Node new], *x = [Node new];
        disk.name = @"/";
        disk.children = [NSMutableArray arrayWithObject:x];
        x.name = @"x";
        x.children = [NSMutableArray new];
        x.parent = disk;
        x.size = 50 * MB;
        [Snapshot save:disk key:@"K" day:[Store today:-9]];
        x.size = 70 * MB;
        [Snapshot save:disk key:@"K" day:[Store today:-2]];
        x.size = 100 * MB;
        [Snapshot save:disk key:@"K" day:[Store today:0]];
        Snapshot *s = [Snapshot loadBefore:@"K" day:[Store today:0]];
        CHECK([[Store day:s.date] isEqual:[Store day:[Store today:-2]]] && [s growth:x path:@"x"] == 30 * MB && [s growth:x path:@"new"] == 100 * MB, @"snapshot");
        CHECK(![Snapshot loadBefore:@"K" day:[Store today:-9]] && ![Snapshot loadBefore:@"other" day:[Store today:0]], @"no earlier snapshot");
        NSArray *grown = [Analysis topFolders:disk value:^(Node *n, NSString *p) { return [s growth:n path:p]; } count:5];
        CHECK(grown.count == 1 && [grown[0][1] longLongValue] == 30 * MB, @"growth");
    } @finally { Snapshot.folder = keep; }

    CHECK([((Node *)[Analysis topFolders:tree value:^(Node *n, NSString *p) { return n.size; } count:5][0][0]).name isEqual:@"a&b"], @"top folders");
    Disk *d = [Disk new];
    d.model = @"<x>";
    NSString *html = [Report build:tree before:nil disks:@[d] advice:@[@"<y>"]];
    CHECK([html containsString:@"a&amp;b"] && ![html containsString:@"a&b"] && [html containsString:@"&lt;x&gt;"] && [html containsString:@"&lt;y&gt;"], @"report");

    uint8_t nvme[512] = { 0 };
    nvme[1] = 0x3B; nvme[2] = 1; nvme[3] = 100; nvme[4] = 10; nvme[5] = 100; // 42 C, worn out
    Disk *worn = [Disk new];
    [worn parseNvme:[NSData dataWithBytes:nvme length:512]];
    CHECK(worn.health == HealthBad && worn.temperature.intValue == 42 && worn.lifeLeft.intValue == 0, @"NVMe");
}

static void Cleaning(NSString *root, NSString *outside) {
    NSString *(^at)(NSString *) = ^(NSString *p) { return [root stringByAppendingPathComponent:p]; };
    Put(at(@"sub/old.tmp"), 1000, 0, 30);
    Put(at(@"swapped/foreign"), 1000, 0, 30);
    Put(at(@"new.tmp"), 1000, 0, 0);
    Put(at(@"busy.tmp"), 1000, 0, 30);
    Put(at(@"changed.tmp"), 1000, 0, 30);
    CleanGroup *g = [Cleaner group:@"t" note:@"" process:nil level:1 olderThan:7 folders:@[root] skip:nil];
    g.checkOpen = YES;
    CHECK(g.count == 4 && g.size == 4000, @"cleaning preview %d", g.count);
    Put(at(@"changed.tmp"), 1000, 1, 0);
    // After the preview someone replaces a folder with a link to data that must survive.
    [NSFileManager.defaultManager removeItemAtPath:at(@"swapped") error:nil];
    symlink(outside.UTF8String, at(@"swapped").UTF8String);
    NSFileHandle *busy = [NSFileHandle fileHandleForReadingAtPath:at(@"busy.tmp")];
    int skipped = 0;
    int64_t freed = [Cleaner clean:g skipped:&skipped];
    [busy closeFile];
    CHECK(freed == 1000 && skipped == 3, @"cleaning freed %lld, skipped %d", freed, skipped);
    CHECK(Exists([outside stringByAppendingPathComponent:@"foreign"]) && Exists(at(@"new.tmp")) && Exists(at(@"busy.tmp")) && Exists(at(@"changed.tmp")) && !Exists(at(@"sub")) && Exists(root), @"cleaning result");
}

static void Moving(NSString *root) {
    NSString *(^at)(NSString *) = ^(NSString *p) { return [root stringByAppendingPathComponent:p]; };
    NSString *from = at(@"from"), *to = at(@"to"), *left = nil, *error = nil;
    Put(at(@"from/a/one.bin"), 3000, 1, 40);
    Put(at(@"from/two.bin"), 5000, 2, 0);
    Put(at(@"from/zero.bin"), 0, 0, 0);
    mkdir(at(@"from/empty").UTF8String, 0755);
    chmod(at(@"from/two.bin").UTF8String, 0444);
    struct stat before, after;
    stat(at(@"from/a/one.bin").UTF8String, &before);

    Job *stopped = [Job new];
    stopped.cancel = YES;
    CHECK(![Mover move:from to:to job:stopped left:&left error:&error], @"cancelled move finished");
    CHECK(Exists(at(@"from/two.bin")) && [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil].count == 1, @"cancelled move left something");
    // Another program keeps one file open: it stays where it is.
    NSFileHandle *busy = [NSFileHandle fileHandleForReadingAtPath:at(@"from/zero.bin")];
    CHECK([Mover move:from to:to job:[Job new] left:&left error:&error] && left, @"file in use was not reported: %@", error);
    [busy closeFile];
    CHECK(Exists(at(@"from/zero.bin")) && !Exists(at(@"from/two.bin")) && !Exists(at(@"from/a")), @"move left the wrong files");
    stat(at(@"to/a/one.bin").UTF8String, &after);
    CHECK(after.st_size == 3000 && after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec && Exists(at(@"to/zero.bin")) && Exists(at(@"to/empty")) && !stat(at(@"to/two.bin").UTF8String, &after) && (after.st_mode & 0777) == 0444, @"moved content");
    CHECK(![Mover move:from to:to job:[Job new] left:&left error:&error], @"move overwrote a folder");
    left = nil;
    CHECK([Mover move:from to:at(@"to2") job:[Job new] left:&left error:&error] && !left && [Files isGone:from], @"complete move: %@ %@", left, error);
    symlink(at(@"to2").UTF8String, at(@"to/link").UTF8String);
    CHECK(![Mover move:to to:at(@"to3") job:[Job new] left:&left error:&error] && Exists(at(@"to/two.bin")), @"moved a folder with links");
    for (NSString *p in @[@"/System/x", @"/Applications/Gra.app", @"/Users/jan/Library/x/y", @"/Volumes/D/steamapps/common/x", @"/Users/jan/Pictures/A.photoslibrary/x", @"/Users/jan/Documents"]) CHECK([Mover refuse:p], @"should not be moved: %@", p);
    CHECK(![Mover refuse:@"/Users/jan/Movies/Wakacje"] && ![Mover refuse:@"/Volumes/D/Filmy"], @"should be movable");

    // A duplicate goes only while its twin still exists unchanged.
    for (NSString *n in @[@"d/keep.jpg", @"d/copy1.jpg", @"d/copy2.jpg"]) Put(at(n), 2000, 5, 0);
    Node *d = [[Scanner new] scan:at(@"d")];
    CleanGroup *g = [CleanGroup new];
    g.keep = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsObjectPointerPersonality valueOptions:NSPointerFunctionsStrongMemory];
    for (NSString *n in @[@"copy1.jpg", @"copy2.jpg"]) [g.keep setObject:Child(d, @"keep.jpg") forKey:Child(d, n)];
    int skipped = 0;
    g.files = [NSMutableArray arrayWithObject:Child(d, @"copy1.jpg")];
    CHECK([Cleaner clean:g skipped:&skipped] == 2000 && skipped == 0, @"duplicate");
    unlink(at(@"d/keep.jpg").UTF8String);
    g.files = [NSMutableArray arrayWithObject:Child(d, @"copy2.jpg")];
    CHECK([Cleaner clean:g skipped:&skipped] == 0 && skipped == 1 && Exists(at(@"d/copy2.jpg")), @"deleted the last copy");
    CHECK(![Cleaner deleteExact:at(@"d/copy2.jpg") modified:1], @"deleted a changed file");
}

static Disk *Hdd(int64_t errors) {
    Disk *d = [Disk new];
    d.model = @"HDD";
    d.serial = @"1";
    d.size = 5;
    d.health = HealthGood;
    d.errors[@"Błędy odczytu danych"] = @(errors);
    return d;
}

static void Remembering(NSString *root) {
    NSString *keep = Snapshot.folder;
    Snapshot.folder = root;
    @try {
        NSDate *today = [Store today:0];
        CHECK([SmartHistory update:@[Hdd(8)] today:[Store today:-90]].count == 0, @"first reading");
        Disk *same = Hdd(8), *worse = Hdd(12), *again = Hdd(12);
        CHECK([SmartHistory update:@[same] today:[Store today:-30]].count == 0 && !same.worsening && same.health == HealthGood, @"stable disk");
        NSArray *news = [SmartHistory update:@[worse] today:today];
        CHECK(news.count == 1 && [news[0] hasSuffix:@"+4"] && worse.worsening && worse.health == HealthWarning, @"worsening disk");
        CHECK([SmartHistory update:@[again] today:today].count == 0 && again.worsening && [SmartHistory of:again].count == 3, @"second look the same day");

        const int64_t G = 1000LL * MB;
        NSArray *(^points)(int, int, int) = ^(int n, int start, int step) {
            NSMutableArray *p = [NSMutableArray new];
            for (int i = 0; i < n; i++) [p addObject:@{ @"date": [Store day:[Store today:i - n + 1]], @"free": @((start + i * step) * G) }];
            return p;
        };
        CHECK([SpaceHistory daysLeft:points(11, 30, -1) today:today].intValue == 20, @"days left");
        CHECK(![SpaceHistory daysLeft:points(11, 30, 0) today:today] && ![SpaceHistory daysLeft:points(11, 30, 1) today:today] && ![SpaceHistory daysLeft:points(4, 30, -1) today:today], @"no forecast");

        Disk *bad = [Disk new];
        bad.model = @"SSD";
        bad.health = HealthBad;
        Volume *full = [Volume new];
        full.name = @"Dane";
        full.key = @"k";
        full.total = 100 * G;
        full.available = 1 * G;
        NSMutableDictionary *warned = [NSMutableDictionary new];
        int (^alerts)(int) = ^(int day) { return (int)[Monitor alerts:@[bad] news:@[] volumes:@[full] space:@{} warned:warned today:[Store today:day]].count; };
        CHECK(alerts(0) == 2 && alerts(3) == 0 && alerts(7) == 2, @"alerts once a week");
        CHECK([NSPropertyListSerialization propertyList:[Monitor agent:@"/a & b/c"] isValidForFormat:NSPropertyListXMLFormat_v1_0], @"background task");

        [Visit log:@"nic" bytes:5];
        CHECK(!Visit.current.started, @"work outside a visit");
        NSDateComponents *c = [NSDateComponents new];
        c.year = 2026; c.month = 1; c.day = 2; c.hour = 10; c.minute = 30;
        CHECK(([Visit start:@[Hdd(8), bad] now:[NSCalendar.currentCalendar dateFromComponents:c]]), @"visit was not saved");
        [Visit log:@"Kosz <b>" bytes:3 * G];
        [Visit log:@"Kosz <b>" bytes:1 * G];
        Visit *v = Visit.current;
        CHECK(v.work.count == 1 && [v.work[0][@"bytes"] longLongValue] == 4 * G && v.disks.count == 2, @"visit");
        v.available = [@{ @"Dane": @(10 * G) } mutableCopy];
        Disk *fresh = [Disk new];
        fresh.model = @"NOWY";
        NSString *html = [Report buildVisit:v disks:@[Hdd(8), fresh] available:@{ @"Dane": @(94 * G) } advice:@[@"rada"]];
        for (NSString *text in @[[@"Przybyło wolnego miejsca: " stringByAppendingString:[Files format:84 * G]], @"Kosz &lt;b&gt;", @"nowy dysk", @"odłączony", @"rada"]) CHECK([html containsString:text], @"visit report: %@", text);
        CHECK([v finish] && !Visit.current.started && Exists([root stringByAppendingPathComponent:@"visit-2026-01-02-1030.json"]), @"finished visit");
        [@"{broken" writeToFile:[root stringByAppendingPathComponent:@"visit.json"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
        CHECK(!Visit.current.started, @"damaged file");
    } @finally { Snapshot.folder = keep; }
}

static void Advising(void) {
    NSMutableArray *alive = [NSMutableArray new]; // a node does not keep its parent
    Explanation *(^explain)(NSString *) = ^(NSString *path) {
        Node *n = [Node new];
        n.name = [path hasPrefix:@"/Volumes/X"] ? @"/Volumes/X" : @"/";
        n.children = [NSMutableArray new];
        [alive addObject:n];
        for (NSString *part in [[path substringFromIndex:n.name.length] componentsSeparatedByString:@"/"]) {
            if (!part.length) continue;
            Node *c = [Node new];
            c.name = part;
            c.parent = n;
            c.children = [part containsString:@".dmg"] ? nil : [NSMutableArray new];
            [alive addObject:c];
            n = c;
        }
        return [Advice explain:n];
    };
    NSString *const backup = @"/Users/jan/Library/Application Support/MobileSync/Backup";
    CHECK(explain(backup).action == SystemAction.storageSettings && !explain([@"/Volumes/X" stringByAppendingString:backup]).action, @"settings only for this Mac");
    NSDictionary *expected = @{ @"/System/Library": @"macOS.", @"/Users/jan": @"Folder domowy", @"/Users/jan/Library/Caches/a": @"Cache", @"/Users/jan/a.dmg": @"Obraz dysku", @"/Applications/Gra.app": @"Zainstalowana aplikacja", @"/Users/jan/Pictures/F.photoslibrary/x": @"Biblioteka aplikacji Zdjęcia", @"/Users/jan/cos": @"Nie znam", @"/Users/jan/Library/Mobile Documents/x": @"iCloud Drive", @"/usr/local/x": @"Programy i narzędzia", @"/usr/bin": @"Część macOS", @"/": @"Cały dysk" };
    for (NSString *p in expected) CHECK([explain(p).text hasPrefix:expected[p]], @"explanation of %@: %@", p, explain(p).text);

    NSMutableArray<CleanGroup *> *groups = [NSMutableArray new];
    for (int i = 0; i < 4; i++) { CleanGroup *g = [CleanGroup new]; g.level = (int[]){ 1, 1, 2, 4 }[i]; g.size = 10 + i; [groups addObject:g]; }
    CHECK([[FreeSpace choose:groups goal:5] isEqual:@[groups[1]]] && [FreeSpace choose:groups goal:1000].count == 2, @"preselected something risky");
    CleanGroup *(^game)(NSString *) = ^(NSString *played) { return [FreeSpace steamGame:[NSString stringWithFormat:@"\"appid\" \"620\" \"name\" \"Portal 2\" \"SizeOnDisk\" \"12000000000\" \"LastPlayed\" \"%@\"", played] installed:[NSDate dateWithTimeIntervalSince1970:1577836800] notSince:[NSDate dateWithTimeIntervalSince1970:1735689600]]; };
    CHECK([game(@"1500000000").url isEqual:@"steam://uninstall/620"] && [game(@"0").note hasPrefix:@"Nigdy"] && !game(@"1750000000"), @"Steam game");
    CHECK([Advice newDiskSize:150000000000] == 256 && [Advice newDiskSize:300000000000] == 512 && [Advice newDiskSize:900000000000] == 2000 && [Advice newDiskSize:INT64_MAX] == 0, @"new disk size");

    NSString *(^advice)(Health, BOOL, int) = ^(Health h, BOOL ssd, int hours) {
        Disk *d = [Disk new];
        d.health = h;
        d.ssd = ssd;
        if (hours) d.hours = @(hours);
        return [Advice recommend:@[d] volumes:@[] space:@{} today:[Store today:0]][0];
    };
    CHECK([advice(HealthBad, NO, 0) containsString:@"jak najszybciej"] && [advice(HealthGood, YES, 0) hasPrefix:@"Dyski nie"] && [advice(HealthUnknown, NO, 0) hasPrefix:@"Nie wszystkie"] && [advice(HealthGood, NO, 50000) containsString:@"w ciągu roku"], @"recommendations");
    Scanner *s = [Scanner new];
    s->cloudFiles = 3;
    Disk *d = [Disk new];
    d.internal = YES;
    NSString *text = [Advice replacement:d used:1 scan:s scanned:@"/" fileVault:nil];
    CHECK([text containsString:@"tylko w chmurze: 3"] && [text containsString:@"Asystent migracji"] && [text containsString:@"Nie udało się sprawdzić FileVault"], @"replacement check");
}

NSString *SelfTest(void) {
    // Not the temporary folder: the program treats it as a part of the system.
    NSString *root = [@"/Users/Shared/sdu-test-" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSString *(^part)(NSString *) = ^(NSString *name) {
        NSString *p = [root stringByAppendingPathComponent:name];
        [NSFileManager.defaultManager createDirectoryAtPath:p withIntermediateDirectories:YES attributes:nil error:nil];
        return p;
    };
    @try {
        NSString *outside = part(@"outside");
        Rules();
        Updating(part(@"updates"));
        Scanning(part(@"scan"), outside);
        Questions(part(@"questions"));
        Cleaning(part(@"clean"), outside);
        Moving(part(@"move"));
        Remembering(part(@"history"));
        Advising();
        return nil;
    } @catch (NSException *e) {
        return e.reason;
    } @finally {
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
    }
}
