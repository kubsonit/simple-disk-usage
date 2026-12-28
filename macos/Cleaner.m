// Safe cleaning and "free 50 GB for me": finds what could go and deletes exactly what the preview showed. No UI here.
#import "Core.h"
#import <AppKit/NSRunningApplication.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>

@implementation CleanGroup
- (instancetype)init { self = [super init]; _note = @""; _files = [NSMutableArray new]; _trees = [NSMutableArray new]; _level = 1; return self; }
- (BOOL)inUse { return _process && [NSRunningApplication runningApplicationsWithBundleIdentifier:_process].count > 0; }
- (void)count_ { _size = Sum(_files); _count = (int)_files.count; }
@end

@implementation Cleaner

static NSString *const CacheNote = @"Strony przy pierwszym otwarciu wczytają się wolniej. Hasła i historia zostają.";

static NSArray<NSString *> *Subfolders(NSString *path) {
    NSMutableArray *found = [NSMutableArray new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil]) {
        NSString *full = [path stringByAppendingPathComponent:name];
        struct stat s;
        if (!lstat(full.UTF8String, &s) && S_ISDIR(s.st_mode)) [found addObject:full];
    }
    return found;
}

static NSString *TemporaryFolder(void) {
    char path[PATH_MAX];
    return confstr(_CS_DARWIN_USER_TEMP_DIR, path, sizeof path) ? [Files realPath:@(path)] : nil; // not $TMPDIR: that variable can point anywhere
}

+ (NSArray<NSString *> *)bins {
    NSMutableArray *all = [NSMutableArray arrayWithObject:[NSHomeDirectory() stringByAppendingPathComponent:@".Trash"]];
    for (Volume *v in Volume.all) if (![v.path isEqual:@"/"]) [all addObject:[v.path stringByAppendingFormat:@"/.Trashes/%d", getuid()]];
    return all;
}

+ (BOOL)binReadable {
    int fd = open([NSHomeDirectory() stringByAppendingPathComponent:@".Trash"].UTF8String, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd >= 0) close(fd);
    return fd >= 0;
}

// The current user only: other accounts may be in use.
+ (NSArray<CleanGroup *> *)find {
    NSString *library = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"], *caches = [library stringByAppendingPathComponent:@"Caches"];
    NSMutableArray<CleanGroup *> *groups = [NSMutableArray new];
    NSString *temporary = TemporaryFolder();
    if (temporary) {
        CleanGroup *g = [self group:@"Pliki tymczasowe" note:@"Starsze niż 7 dni i nieużywane przez otwarte programy. Programy utworzą nowe." process:nil level:1 olderThan:7 folders:@[temporary] skip:nil];
        g.checkOpen = YES;
        // A running program can need its lock file without keeping it open.
        [g.files filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(Node *n, NSDictionary *d) { NSString *name = n.name.lowercaseString; return ![name containsString:@"lock"] && ![name hasSuffix:@".pid"]; }]];
        [g count_];
        [groups addObject:g];
    }
    // Name, bundle identifier, folder below Caches, folder below Application Support.
    NSArray *browsers = @[
        @[@"Chrome", @"com.google.Chrome", @"Google/Chrome", @"Google/Chrome"], @[@"Edge", @"com.microsoft.edgemac", @"Microsoft Edge", @"Microsoft Edge"],
        @[@"Brave", @"com.brave.Browser", @"BraveSoftware/Brave-Browser", @"BraveSoftware/Brave-Browser"], @[@"Vivaldi", @"com.vivaldi.Vivaldi", @"Vivaldi", @"Vivaldi"],
        @[@"Opera", @"com.operasoftware.Opera", @"com.operasoftware.Opera", @"com.operasoftware.Opera"], @[@"Arc", @"company.thebrowser.Browser", @"Arc/User Data", @"Arc/User Data"]];
    for (NSArray *b in browsers) {
        // Only caches. Cookies, history, passwords and site data stay.
        NSMutableArray *folders = [NSMutableArray new];
        for (NSString *base in @[[caches stringByAppendingPathComponent:b[2]], [[library stringByAppendingPathComponent:@"Application Support"] stringByAppendingPathComponent:b[3]]])
            for (NSString *profile in [@[base] arrayByAddingObjectsFromArray:Subfolders(base)])
                for (NSString *c in @[@"Cache", @"Code Cache", @"GPUCache"]) [folders addObject:[profile stringByAppendingPathComponent:c]];
        [groups addObject:[self group:[@"Cache: " stringByAppendingString:b[0]] note:CacheNote process:b[1] level:1 olderThan:0 folders:folders skip:nil]];
    }
    NSMutableArray *firefox = [NSMutableArray new];
    for (NSString *p in Subfolders([caches stringByAppendingPathComponent:@"Firefox/Profiles"])) [firefox addObject:[p stringByAppendingPathComponent:@"cache2"]];
    [groups addObject:[self group:@"Cache: Firefox" note:CacheNote process:@"org.mozilla.firefox" level:1 olderThan:0 folders:firefox skip:nil]];
    [groups addObject:[self group:@"Cache: Safari" note:CacheNote process:@"com.apple.Safari" level:1 olderThan:0 folders:@[[library stringByAppendingPathComponent:@"Containers/com.apple.Safari/Data/Library/Caches"]] skip:nil]];
    [groups addObject:[self group:@"Xcode: pliki pośrednie" note:@"Xcode zbuduje je ponownie. Pierwsza kompilacja potrwa dłużej." process:@"com.apple.dt.Xcode" level:1 olderThan:0 folders:@[[library stringByAppendingPathComponent:@"Developer/Xcode/DerivedData"]] skip:nil]];
    // Other programs. Those of Apple are left to macOS, and browser engines for tests would have to be installed again by hand.
    NSMutableSet *skip = [NSMutableSet setWithArray:@[@"google", @"microsoft edge", @"bravesoftware", @"vivaldi", @"com.operasoftware.opera", @"arc", @"firefox", @"mozilla", @"ms-playwright", @"cypress", @"puppeteer", @"cloudkit", @"familycircle"]];
    NSMutableArray *others = [NSMutableArray new];
    for (NSString *p in Subfolders(caches)) {
        NSString *name = p.lastPathComponent.lowercaseString;
        if (![skip containsObject:name] && ![name hasPrefix:@"com.apple."] && ![name hasPrefix:@"."]) [others addObject:p];
    }
    CleanGroup *programs = [self group:@"Cache innych programów" note:@"Pliki nieużywane od 7 dni. Programy pobiorą je lub utworzą ponownie, więc niektóre uruchomią się raz wolniej." process:nil level:2 olderThan:7 folders:others skip:nil];
    programs.checkOpen = YES;
    [groups addObject:programs];
    CleanGroup *logs = [self group:@"Dzienniki programów" note:@"Starsze niż 30 dni. Przydają się tylko przy szukaniu błędów." process:nil level:2 olderThan:30 folders:@[[library stringByAppendingPathComponent:@"Logs"]] skip:nil];
    logs.checkOpen = YES;
    [groups addObject:logs];

    CleanGroup *bin = [self group:@"Kosz" note:@"Na wszystkich dyskach. Rzeczy z Kosza nie da się potem odzyskać." process:nil level:3 olderThan:0 folders:self.bins skip:nil];
    bin.isBin = YES;
    [groups addObject:bin];
    return [groups filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(CleanGroup *g, NSDictionary *d) { return g.count > 0; }]];
}

+ (CleanGroup *)group:(NSString *)name note:(NSString *)note process:(NSString *)process level:(int)level olderThan:(int)days folders:(NSArray<NSString *> *)folders skip:(NSSet<NSString *> *)skip {
    int64_t limit = days ? DaysAgo(days) : INT64_MAX;
    CleanGroup *g = [CleanGroup new];
    g.name = name;
    g.note = note;
    g.process = process;
    g.level = level;
    for (NSString *f in folders) {
        struct stat s;
        if (lstat(f.UTF8String, &s) || !S_ISDIR(s.st_mode)) continue;
        Node *tree = [[Scanner new] scan:f];
        [g.trees addObject:tree];
        for (Node *n in tree.children.copy) if ([skip containsObject:n.name]) [tree.children removeObjectIdenticalTo:n];
        [Analysis eachFile:tree skipSystem:NO do:^(Node *n) { if (n.used < limit) [g.files addObject:n]; }];
    }
    [g count_];
    return g;
}

// Every file that a program of this user has open now.
+ (NSSet<NSString *> *)openFiles {
    NSMutableSet *open = [NSMutableSet new];
    NSString *out = RunTool(@"/usr/sbin/lsof", @[@"-n", @"-P", @"-w", @"-F", @"n", @"-u", [NSString stringWithFormat:@"%d", getuid()]], NULL);
    [out enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) { 
        if (![line hasPrefix:@"n/"]) return;
        NSString *path = [line substringFromIndex:1], *data = @"/System/Volumes/Data/";
        [open addObject:[path hasPrefix:data] ? [path substringFromIndex:data.length - 1] : path];
    }];
    return open;
}

// Returns the freed bytes. Files in use are left alone and counted as skipped.
+ (int64_t)clean:(CleanGroup *)g skipped:(int *)skipped {
    if (g.inUse) { *skipped += g.count; return 0; }
    if (g.isBin) return [self emptyBin:g skipped:skipped];
    NSSet *open = g.checkOpen ? self.openFiles : nil;
    int64_t freed = 0;
    NSHashTable<Node *> *emptied = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    for (Node *n in g.files) @autoreleasepool {
        NSString *path = n.fullPath;
        Node *keep = [g.keep objectForKey:n];
        if (![open containsObject:path] && (!g.keep || (keep && [self same:n as:keep])) && [self deleteExact:path modified:n.modified]) {
            freed += n.size;
            if (n.parent) [emptied addObject:n.parent];
        } else (*skipped)++;
    }
    // Remove folders that we emptied, but never the starting folder. rmdir refuses when anything is left.
    NSArray<Node *> *deepest = [emptied.allObjects sortedArrayUsingComparator:^(Node *a, Node *b) { return [@(b.fullPath.length) compare:@(a.fullPath.length)]; }];
    if (g.trees.count) for (Node *start in deepest) // never in the folders of a person
        for (Node *n = start; n.parent && !rmdir(n.fullPath.UTF8String); n = n.parent) {}
    return freed;
}

+ (int64_t)emptyBin:(CleanGroup *)g skipped:(int *)skipped {
    int64_t freed = 0;
    for (Node *tree in g.trees) for (Node *n in tree.children) {
        // Removes links, not what they lead to.
        if ([NSFileManager.defaultManager removeItemAtPath:n.fullPath error:nil]) freed += n.size; else *skipped += MAX(1, n.files);
    }
    return freed;
}

+ (BOOL)same:(Node *)n as:(Node *)keep {
    Job *job = [Job new];
    NSString *kept = [Analysis fullHash:keep.fullPath job:job];
    return kept && [kept isEqual:[Analysis fullHash:n.fullPath job:job]];
}

// Opening the folder without following any link stops a folder swapped for a link from sending the deletion somewhere else.
+ (BOOL)deleteExact:(NSString *)path modified:(int64_t)modified {
    int folder = open(path.stringByDeletingLastPathComponent.UTF8String, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (folder < 0) return NO;
    const char *name = path.lastPathComponent.UTF8String;
    struct stat s;
    BOOL done = !fstatat(folder, name, &s, AT_SYMLINK_NOFOLLOW) && S_ISREG(s.st_mode)
        && (modified < 0 || s.st_mtimespec.tv_sec * 1000000000LL + s.st_mtimespec.tv_nsec == modified) // changed since we looked at it
        && !unlinkat(folder, name, 0);
    close(folder);
    return done;
}
@end

@implementation FreeSpace

+ (NSArray<NSString *> *)levels { return @[@"", @"Bezpieczne", @"Zwykle bezpieczne", @"Najpierw sprawdź", @"Decyzja właściciela"]; }

static CleanGroup *FromFiles(NSString *name, int level, NSString *effect, NSArray<Node *> *files) {
    CleanGroup *g = [CleanGroup new];
    g.name = name;
    g.level = level;
    g.note = effect;
    [g.files addObjectsFromArray:files];
    [g count_];
    return g;
}

static Node *FindNode(Node *root, NSString *path) {
    NSString *top = [root.name hasSuffix:@"/"] ? root.name : [root.name stringByAppendingString:@"/"];
    if (![path hasPrefix:top]) return nil;
    Node *n = root;
    for (NSString *part in [[path substringFromIndex:top.length] componentsSeparatedByString:@"/"]) {
        Node *next = nil;
        for (Node *c in n.children) if (c.isFolder && [c.name isEqual:part]) { next = c; break; }
        if (!next) return nil;
        n = next;
    }
    return n;
}

static BOOL IsInstaller(NSString *name) { return [@[@"dmg", @"pkg", @"mpkg", @"iso", @"xip"] containsObject:name.pathExtension.lowercaseString]; }

+ (NSArray<CleanGroup *> *)find:(Node *)root job:(Job *)job {
    NSMutableArray<CleanGroup *> *all = [NSMutableArray new];
    if ([root.name isEqual:@"/"]) {
        [all addObjectsFromArray:Cleaner.find];
        if (Advice.hasSnapshots) {
            CleanGroup *g = [CleanGroup new];
            g.name = @"Lokalne migawki Time Machine";
            g.level = 2;
            g.action = SystemAction.snapshots;
            g.note = g.action.effect;
            [all addObject:g];
        }
    }
    NSString *home = NSHomeDirectory();
    Node *downloads = FindNode(root, [home stringByAppendingPathComponent:@"Downloads"]);
    NSMutableSet<NSValue *> *known = [NSMutableSet new]; // by identity
    NSValue *(^id_)(Node *) = ^(Node *n) { return [NSValue valueWithNonretainedObject:n]; };
    if (downloads) {
        int64_t limit = DaysAgo(90);
        NSMutableArray *installers = [NSMutableArray new];
        [Analysis eachFile:downloads skipSystem:YES do:^(Node *n) { if (n.used < limit && IsInstaller(n.name)) { [installers addObject:n]; [known addObject:id_(n)]; } }];
        [all addObject:FromFiles(@"Stare instalatory w Pobranych", 2, @"Nieużywane od 90 dni. W razie potrzeby trzeba je pobrać ponownie.", installers)];
    }
    // Personal files only: programs and projects often need their second copies.
    NSMutableArray<Node *> *personal = [NSMutableArray new];
    for (NSString *f in @[@"Downloads", @"Documents", @"Desktop", @"Pictures", @"Movies", @"Music"]) {
        Node *n = FindNode(root, [home stringByAppendingPathComponent:f]);
        if (!n || [Advice isCloud:n.fullPath]) continue;
        [Analysis eachFile:n skipSystem:YES do:^(Node *x) {
            if (x.size < MB || [known containsObject:id_(x)] || ![Analysis isPersonal:x.name]) return;
            for (Node *p = x.parent; p != n && p; p = p.parent) { NSString *name = p.name; if ([name hasPrefix:@"."] || [name isEqual:@"node_modules"]) return; }
            [personal addObject:x];
        }];
    }
    NSArray<NSArray<Node *> *> *twins = [Analysis duplicates:personal job:job];
    if (!twins || job.cancel) return nil;
    CleanGroup *copies = FromFiles(@"Zbędne kopie plików", 3, @"Zostaje jedna, najstarsza kopia każdego pliku. Jeśli kopie były celowe, znikną.", @[]);
    copies.keep = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsObjectPointerPersonality valueOptions:NSPointerFunctionsStrongMemory];
    for (NSArray<Node *> *g in twins) {
        Node *keep = [g sortedArrayUsingComparator:^NSComparisonResult(Node *a, Node *b) {
            return a.modified != b.modified ? (a.modified < b.modified ? NSOrderedAscending : NSOrderedDescending) : [@(a.fullPath.length) compare:@(b.fullPath.length)];
        }].firstObject;
        for (Node *n in g) {
            [known addObject:id_(n)];
            if (n != keep) { [copies.keep setObject:keep forKey:n]; [copies.files addObject:n]; }
        }
    }
    [copies count_];
    [all addObject:copies];
    [all addObjectsFromArray:[self steamGames:root.name]];
    int found = 0;
    for (Node *n in [Analysis old:root count:60]) {
        NSString *path = n.fullPath;
        if (found == 30 || [known containsObject:id_(n)] || [Advice isCloud:path] || [Files isProtected:path]) continue;
        found++;
        [all addObject:FromFiles([@"Stary plik: " stringByAppendingString:n.name], 4, [NSString stringWithFormat:@"Nieużywany od %@. Po usunięciu nie da się go odzyskać.", [Files date:n.used]], @[n])];
    }
    NSPredicate *useful = [NSPredicate predicateWithBlock:^BOOL(CleanGroup *g, NSDictionary *d) { return g.size > 0 || g.action; }];
    return [[all filteredArrayUsingPredicate:useful] sortedArrayUsingComparator:^NSComparisonResult(CleanGroup *a, CleanGroup *b) {
        return a.level != b.level ? (a.level < b.level ? NSOrderedAscending : NSOrderedDescending) : a.size > b.size ? NSOrderedAscending : a.size < b.size ? NSOrderedDescending : NSOrderedSame;
    }];
}

// Preselects only what programs recreate by themselves. Everything else a person has to tick.
+ (NSArray<CleanGroup *> *)choose:(NSArray<CleanGroup *> *)groups goal:(int64_t)goal {
    NSMutableArray *chosen = [NSMutableArray new];
    int64_t sum = 0;
    for (CleanGroup *g in [groups sortedArrayUsingComparator:^(CleanGroup *a, CleanGroup *b) { return [@(b.size) compare:@(a.size)]; }]) {
        if (g.level != 1 || g.inUse || sum >= goal) continue;
        [chosen addObject:g];
        sum += g.size;
    }
    return chosen;
}

// --- Steam: the only store that writes down when a game was last played ---

static NSString *Value(NSString *text, NSString *key) {
    NSRegularExpression *r = [NSRegularExpression regularExpressionWithPattern:[NSString stringWithFormat:@"\"%@\"\\s+\"([^\"]*)\"", key] options:NSRegularExpressionCaseInsensitive error:nil];
    NSTextCheckingResult *m = [r firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    return m ? [text substringWithRange:[m rangeAtIndex:1]] : @"";
}

+ (NSArray<CleanGroup *> *)steamGames:(NSString *)disk {
    NSString *steam = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Steam"];
    NSString *list = [NSString stringWithContentsOfFile:[steam stringByAppendingPathComponent:@"steamapps/libraryfolders.vdf"] encoding:NSUTF8StringEncoding error:nil];
    if (!list) return @[];
    NSMutableArray *games = [NSMutableArray new];
    NSRegularExpression *r = [NSRegularExpression regularExpressionWithPattern:@"\"path\"\\s+\"([^\"]+)\"" options:0 error:nil];
    for (NSTextCheckingResult *m in [r matchesInString:list options:0 range:NSMakeRange(0, list.length)]) {
        NSString *apps = [[list substringWithRange:[m rangeAtIndex:1]] stringByAppendingPathComponent:@"steamapps"];
        if (![[Volume rootOf:apps] isEqual:disk]) continue;
        for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:apps error:nil]) {
            if (![f hasPrefix:@"appmanifest_"] || ![f hasSuffix:@".acf"]) continue;
            NSString *file = [apps stringByAppendingPathComponent:f], *text = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
            NSDate *installed = [NSFileManager.defaultManager attributesOfItemAtPath:file error:nil].fileModificationDate;
            CleanGroup *g = text && installed ? [self steamGame:text installed:installed notSince:[Store today:-180]] : nil;
            if (g) [games addObject:g];
        }
    }
    return games;
}

+ (CleanGroup *)steamGame:(NSString *)manifest installed:(NSDate *)installed notSince:(NSDate *)limit {
    int64_t app = Value(manifest, @"appid").longLongValue, size = Value(manifest, @"SizeOnDisk").longLongValue, played = Value(manifest, @"LastPlayed").longLongValue;
    NSDate *used = played > 0 ? [NSDate dateWithTimeIntervalSince1970:played] : installed;
    if (app <= 0 || size < 100 * (int64_t)MB || [used compare:limit] != NSOrderedAscending) return nil;
    CleanGroup *g = [CleanGroup new];
    g.name = [@"Gra: " stringByAppendingString:Value(manifest, @"name")];
    g.level = 4;
    g.size = size;
    g.url = [NSString stringWithFormat:@"steam://uninstall/%lld", app];
    g.note = [NSString stringWithFormat:@"%@. Steam sam zapyta o odinstalowanie. Grę można pobrać ponownie, zapisy nie zawsze są w chmurze.", played > 0 ? [@"Ostatnio uruchomiona " stringByAppendingString:[Store words:used]] : @"Nigdy nieuruchomiona"];
    return g;
}
@end
