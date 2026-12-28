// Questions about a scanned tree: file types, old files, duplicates, growth since an earlier scan. No UI here.
#import "Core.h"
#import <CommonCrypto/CommonDigest.h>
#import <CoreServices/CoreServices.h>
#import <sys/attr.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>

NSString *const Video = @"Wideo", *const Games = @"Gry", *const Phones = @"Kopie telefonów", *const Programs = @"Programy i system", *const OtherType = @"Inne";

int64_t Sum(NSArray<Node *> *nodes) { int64_t sum = 0; for (Node *n in nodes) sum += n.size; return sum; }
int64_t Now(void) { return clock_gettime_nsec_np(CLOCK_REALTIME); }
int64_t DaysAgo(int days) { return Now() - days * 86400LL * 1000000000LL; }

@implementation Analysis

static NSDictionary<NSString *, NSString *> *extensions, *folders, *bundles;

+ (void)initialize {
    if (self != Analysis.class) return;
    NSMutableDictionary *e = [NSMutableDictionary new], *f = [NSMutableDictionary new], *b = [NSMutableDictionary new];
    void (^add)(NSMutableDictionary *, NSString *, NSString *) = ^(NSMutableDictionary *map, NSString *type, NSString *names) { for (NSString *n in [names componentsSeparatedByString:@"|"]) map[n] = type; };
    add(e, Video, @"mp4|mkv|avi|mov|wmv|m4v|webm|mpg|mpeg|m2ts|mts|vob|flv|3gp|braw|r3d");
    add(e, @"Zdjęcia", @"jpg|jpeg|png|heic|heif|gif|bmp|tif|tiff|webp|avif|raw|cr2|cr3|nef|arw|dng|orf|rw2|psd");
    add(e, @"Muzyka", @"mp3|flac|wav|m4a|aac|ogg|opus|wma|aiff|aif|caf");
    add(e, @"Dokumenty i poczta", @"pdf|doc|docx|xls|xlsx|ppt|pptx|odt|ods|txt|csv|rtf|epub|pst|ost|olm|emlx|mbox|pages|numbers|key");
    add(e, @"Archiwa i obrazy dysków", @"zip|rar|7z|tar|gz|tgz|bz2|xz|zst|iso|img|dmg|sparseimage|asif|xip|vhd|vhdx|vmdk|vdi|qcow2|hdd|wim|bak|tib|tibx|mrimg|ipsw");
    add(e, Programs, @"exe|dll|msi|pkg|mpkg|dylib|so|o|a|ipa|apk");
    // A folder decides for everything in it, so a film inside a game counts as the game.
    add(f, Games, @"steamapps|epic games|gog games|battle.net|riot games|games|gry");
    add(f, Phones, @"mobilesync");
    add(b, Programs, @"app|framework|bundle|plugin|kext|xpc|appex|component|vst|vst3");
    add(b, @"Zdjęcia", @"photoslibrary|migratedphotolibrary|aplibrary|lrdata|lrlibrary");
    add(b, Video, @"fcpbundle|imovielibrary|theater|tvlibrary");
    add(b, @"Muzyka", @"musiclibrary|logicx|band");
    add(b, @"Archiwa i obrazy dysków", @"sparsebundle|backupbundle|pvm|vmwarevm|utm");
    extensions = e;
    folders = f;
    bundles = b;
}

static NSString *TypeForFolder(NSString *name, int level, NSString *inherited) {
    NSString *low = name.lowercaseString, *type = folders[low];
    if (type) return type;
    if (inherited) return inherited; // unlike a game folder, a program inside something else changes nothing
    if ((type = bundles[low.pathExtension])) return type;
    return level == 1 && [@[@"system", @"library", @"applications", @"usr", @"bin", @"sbin", @"opt", @"private"] containsObject:low] ? Programs : nil;
}

+ (NSString *)typeOfFolder:(NSString *)path {
    NSString *type = nil;
    int level = 1;
    for (NSString *part in [Files partsBelowVolume:path]) type = TypeForFolder(part, level++, type);
    return type;
}

static NSString *ExtensionType(NSString *name) {
    // The disk of Docker looks like a camera file.
    return [name isEqual:@"Docker.raw"] ? nil : extensions[name.pathExtension.lowercaseString];
}

+ (NSString *)typeOf:(Node *)n inherited:(NSString *)inherited level:(int)level {
    if (n.isFolder) return TypeForFolder(n.name, level, inherited);
    return inherited ?: ExtensionType(n.name) ?: OtherType;
}

// Photos, films, music, documents and archives, judged by the extension alone.
+ (BOOL)isPersonal:(NSString *)name {
    NSString *type = ExtensionType(name);
    return type && type != Programs;
}

+ (int)level:(NSString *)path { return (int)[Files partsBelowVolume:path].count + 1; }

+ (NSDictionary<NSString *, NSMutableArray<Node *> *> *)byType:(Node *)folder {
    NSMutableDictionary *result = [NSMutableDictionary new];
    NSString *path = folder.fullPath;
    NSMutableArray *pending = [NSMutableArray arrayWithObject:@[folder, [self typeOfFolder:path] ?: NSNull.null, @([self level:path])]];
    while (pending.count) @autoreleasepool {
        NSArray *t = pending.lastObject;
        [pending removeLastObject];
        NSString *inherited = t[1] == NSNull.null ? nil : t[1];
        int level = [t[2] intValue];
        for (Node *n in ((Node *)t[0]).children) {
            NSString *type = [self typeOf:n inherited:inherited level:level];
            if (n.isFolder) { [pending addObject:@[n, type ?: NSNull.null, @(level + 1)]]; continue; }
            NSMutableArray *list = result[type];
            if (!list) result[type] = list = [NSMutableArray new];
            [list addObject:n];
        }
    }
    return result;
}

+ (NSArray<NSString *> *)sortedTypes:(NSDictionary<NSString *, NSArray<Node *> *> *)types {
    NSMutableDictionary *sizes = [NSMutableDictionary new];
    for (NSString *t in types) sizes[t] = @(Sum(types[t]));
    return [sizes keysSortedByValueUsingComparator:^(NSNumber *a, NSNumber *b) { return [b compare:a]; }];
}

// Skipping the system also skips packages: the files in a photo library or a program belong together.
+ (void)eachFile:(Node *)folder skipSystem:(BOOL)skip do:(void (^)(Node *))block {
    NSString *top = folder.fullPath;
    if (skip && ([Files isSystemArea:top] || [Files isPackage:top.lastPathComponent] || [Files isInsidePackage:top])) return;
    int level = [self level:top];
    NSMutableArray *pending = [NSMutableArray arrayWithObject:folder], *levels = [NSMutableArray arrayWithObject:@(level)];
    while (pending.count) @autoreleasepool {
        Node *parent = pending.lastObject;
        int at = [levels.lastObject intValue];
        [pending removeLastObject];
        [levels removeLastObject];
        for (Node *n in parent.children) {
            if (!n.isFolder) { block(n); continue; }
            if (skip && ([Files isPackage:n.name] || (at <= 3 && [Files isSystemArea:n.fullPath]))) continue;
            [pending addObject:n];
            [levels addObject:@(at + 1)];
        }
    }
}

+ (NSMutableArray<Node *> *)allFiles:(Node *)folder skipSystem:(BOOL)skip {
    NSMutableArray *all = [NSMutableArray new];
    [self eachFile:folder skipSystem:skip do:^(Node *n) { [all addObject:n]; }];
    return all;
}

+ (NSArray<Node *> *)largest:(NSArray<Node *> *)files count:(NSUInteger)count {
    NSComparator bySize = ^NSComparisonResult(Node *a, Node *b) { return a.size > b.size ? NSOrderedAscending : a.size < b.size ? NSOrderedDescending : NSOrderedSame; };
    NSMutableArray<Node *> *top = [NSMutableArray new];
    int64_t min = -1;
    for (Node *n in files) {
        if (n.size <= min) continue;
        [top addObject:n];
        if (top.count == count * 2) {
            [top sortUsingComparator:bySize];
            [top removeObjectsInRange:NSMakeRange(count, count)];
            min = top.lastObject.size;
        }
    }
    [top sortUsingComparator:bySize];
    return top.count > count ? [top subarrayWithRange:NSMakeRange(0, count)] : top;
}

// --- old files ---

+ (NSArray<Node *> *)old:(Node *)folder count:(NSUInteger)count {
    int64_t limit = DaysAgo(365);
    NSMutableArray *found = [NSMutableArray new];
    [self eachFile:folder skipSystem:YES do:^(Node *n) { if (n.size >= 50 * MB && n.used < limit) [found addObject:n]; }];
    // macOS often leaves the opened date of a file alone; Spotlight remembers when a person opened it.
    NSMutableArray *old = [NSMutableArray new];
    for (Node *n in found) {
        MDItemRef item = MDItemCreate(NULL, (__bridge CFStringRef)n.fullPath);
        NSDate *last = item ? CFBridgingRelease(MDItemCopyAttribute(item, kMDItemLastUsedDate)) : nil;
        if (item) CFRelease(item);
        if ([last isKindOfClass:NSDate.class]) n.used = MAX(n.used, (int64_t)(last.timeIntervalSince1970 * 1e9));
        if (n.used < limit) [old addObject:n];
    }
    return [self largest:old count:count];
}

// --- duplicates ---

// Groups of identical files from 1 MB up, the most wasted space first.
+ (NSArray<NSArray<Node *> *> *)duplicates:(NSArray<Node *> *)files job:(Job *)job {
    NSMutableDictionary<NSNumber *, NSMutableArray *> *sizes = [NSMutableDictionary new];
    for (Node *n in files) {
        if (n.size < MB) continue;
        NSMutableArray *same = sizes[@(n.size)];
        if (!same) sizes[@(n.size)] = same = [NSMutableArray new];
        [same addObject:n];
    }
    NSMutableArray<NSArray<Node *> *> *result = [NSMutableArray new];
    for (NSArray *same in sizes.allValues) {
        if (same.count < 2) continue;
        NSMutableSet *ids = [NSMutableSet new]; // two names of one file, or a clone, are not two copies: deleting one frees nothing
        for (NSArray *start in [self group:same limit:65536 ids:ids job:job]) [result addObjectsFromArray:[self group:start limit:INT64_MAX ids:nil job:job]];
        if (job.cancel) return nil;
    }
    [result sortUsingComparator:^NSComparisonResult(NSArray<Node *> *a, NSArray<Node *> *b) {
        int64_t x = a[0].size * (int64_t)(a.count - 1), y = b[0].size * (int64_t)(b.count - 1);
        return x > y ? NSOrderedAscending : x < y ? NSOrderedDescending : NSOrderedSame;
    }];
    return result;
}

+ (NSArray<NSArray<Node *> *> *)group:(NSArray<Node *> *)files limit:(int64_t)limit ids:(NSMutableSet *)ids job:(Job *)job {
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary new];
    for (Node *n in files) @autoreleasepool {
        NSString *key = [self hash:n.fullPath limit:limit ids:ids job:job];
        if (job.cancel) break;
        if (!key) continue;
        if (!groups[key]) groups[key] = [NSMutableArray new];
        [groups[key] addObject:n];
    }
    return [groups.allValues filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray *g, NSDictionary *d) { return g.count > 1; }]];
}

+ (NSString *)fullHash:(NSString *)path job:(Job *)job { return [self hash:path limit:INT64_MAX ids:nil job:job]; }

// Clones share their data until one of them is changed.
static uint64_t CloneOf(int fd) {
    struct attrlist want = { .bitmapcount = ATTR_BIT_MAP_COUNT, .forkattr = ATTR_CMNEXT_CLONEID };
    struct { uint32_t length; uint64_t clone; } __attribute__((packed)) got = { 0 };
    return fgetattrlist(fd, &want, &got, sizeof got, FSOPT_ATTR_CMN_EXTENDED) || got.length < sizeof got ? 0 : got.clone;
}

+ (NSString *)hash:(NSString *)path limit:(int64_t)limit ids:(NSMutableSet *)ids job:(Job *)job {
    int fd = open(path.UTF8String, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return nil;
    struct stat s;
    NSString *result = nil;
    if (!fstat(fd, &s) && S_ISREG(s.st_mode) && !(s.st_flags & SF_DATALESS)) { // dataless: the content is only in the cloud
        BOOL fresh = YES;
        if (ids) {
            NSString *file = [NSString stringWithFormat:@"%d:%llu", s.st_dev, s.st_ino];
            uint64_t clone = CloneOf(fd);
            NSString *shared = clone ? [NSString stringWithFormat:@"%d:clone:%llu", s.st_dev, clone] : file;
            fresh = ![ids containsObject:file] && ![ids containsObject:shared];
            [ids addObject:file];
            [ids addObject:shared];
        }
        if (fresh) {
            atomic_fetch_add(&job->files, 1);
            CC_SHA256_CTX sha;
            CC_SHA256_Init(&sha);
            enum { Size = 1 << 20 };
            char *buffer = malloc(Size);
            int64_t left = limit;
            ssize_t got = 0;
            while (left > 0 && !job.cancel && (got = read(fd, buffer, MIN(left, Size))) > 0) {
                CC_SHA256_Update(&sha, buffer, (CC_LONG)got);
                left -= got;
                atomic_fetch_add(&job->bytes, got);
            }
            free(buffer);
            unsigned char digest[CC_SHA256_DIGEST_LENGTH];
            CC_SHA256_Final(digest, &sha);
            if (got >= 0) result = [NSString stringWithFormat:@"%lld:%@", s.st_size, [[NSData dataWithBytes:digest length:sizeof digest] base64EncodedStringWithOptions:0]];
        }
    }
    close(fd);
    return result;
}

// --- the folders that matter ---

// Skips a folder when nearly everything in it sits in one subfolder: that subfolder is the useful answer.
+ (NSArray<NSArray *> *)topFolders:(Node *)root value:(int64_t (^)(Node *, NSString *))value count:(NSUInteger)count {
    NSMutableArray<NSArray *> *found = [NSMutableArray new];
    [self collect:root path:@"" value:value into:found];
    [found sortUsingComparator:^(NSArray *a, NSArray *b) { return [b[1] compare:a[1]]; }];
    return found.count > count ? [found subarrayWithRange:NSMakeRange(0, count)] : found;
}

+ (void)collect:(Node *)folder path:(NSString *)path value:(int64_t (^)(Node *, NSString *))value into:(NSMutableArray *)found {
    int64_t own = path.length ? value(folder, path) : INT64_MAX, biggest = 0;
    for (Node *n in folder.children) {
        if (!n.isFolder || n.size < MB) continue;
        NSString *p = path.length ? [NSString stringWithFormat:@"%@/%@", path, n.name] : n.name;
        biggest = MAX(biggest, value(n, p));
        [self collect:n path:p value:value into:found];
    }
    if (path.length && own >= MB && biggest < own * 0.9) [found addObject:@[folder, @(own)]];
}
@end

@implementation Snapshot {
    NSMutableDictionary<NSString *, NSNumber *> *sizes;
}

enum { Keep = 12 };
static NSString *dataFolder;

+ (NSString *)folder {
    if (!dataFolder) dataFolder = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:AppName];
    return dataFolder;
}
+ (void)setFolder:(NSString *)folder { dataFolder = folder; }

// Path relative to the disk. Folders below 1 MB are not stored, so they count as 0.
- (int64_t)growth:(Node *)n path:(NSString *)path { return n.size - sizes[path].longLongValue; }

+ (NSArray<NSString *> *)filesFor:(NSString *)key {
    NSMutableArray *found = [NSMutableArray new];
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:self.folder error:nil])
        if ([f hasPrefix:[key stringByAppendingString:@"_"]] && [f hasSuffix:@".scan"]) [found addObject:f];
    return [found sortedArrayUsingComparator:^(NSString *a, NSString *b) { return [b compare:a]; }]; // the newest first
}

+ (void)save:(Node *)root key:(NSString *)key day:(NSDate *)day {
    if (!key) return;
    [NSFileManager.defaultManager createDirectoryAtPath:self.folder withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableData *text = [NSMutableData dataWithData:[Files.hasFullDiskAccess ? @"full\n" : @"part\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [self write:root path:@"" to:text];
    NSData *packed = [text compressedDataUsingAlgorithm:NSDataCompressionAlgorithmZlib error:nil];
    [packed writeToFile:[self.folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%@_%@.scan", key, [Store day:day]]] atomically:YES];
    NSArray *all = [self filesFor:key];
    for (NSUInteger i = Keep; i < all.count; i++) [NSFileManager.defaultManager removeItemAtPath:[self.folder stringByAppendingPathComponent:all[i]] error:nil];
}

+ (void)write:(Node *)folder path:(NSString *)path to:(NSMutableData *)text {
    for (Node *n in folder.children) @autoreleasepool {
        if (!n.isFolder || n.size < MB || [n.name containsString:@"\n"]) continue;
        NSString *p = path.length ? [NSString stringWithFormat:@"%@/%@", path, n.name] : n.name;
        [text appendData:[[NSString stringWithFormat:@"%lld\t%@\n", n.size, p] dataUsingEncoding:NSUTF8StringEncoding]];
        [self write:n path:p to:text];
    }
}

// The latest scan from an earlier day, or nil.
+ (Snapshot *)loadBefore:(NSString *)key day:(NSDate *)day {
    if (!key) return nil;
    NSString *today = [Store day:day];
    for (NSString *file in [self filesFor:key]) {
        NSString *date = [file.stringByDeletingPathExtension substringFromIndex:key.length + 1];
        if (![Store parse:date] || [date compare:today] != NSOrderedAscending) continue;
        NSData *packed = [NSData dataWithContentsOfFile:[self.folder stringByAppendingPathComponent:file]];
        NSData *data = [packed decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmZlib error:nil];
        NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        if (!text) continue; // damaged: use an older one
        Snapshot *s = [Snapshot new];
        s.date = [Store parse:date];
        s->sizes = [NSMutableDictionary new];
        s.full = [text hasPrefix:@"full"];
        [text enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
            NSRange tab = [line rangeOfString:@"\t"];
            if (tab.location != NSNotFound) s->sizes[[line substringFromIndex:tab.location + 1]] = @([line substringToIndex:tab.location].longLongValue);
        }];
        return s;
    }
    return nil;
}
@end
