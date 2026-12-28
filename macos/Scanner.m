// Disk scanning and the folder tree. No UI here.
#import "Core.h"
#import <sys/attr.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/vnode.h>
#import <fcntl.h>
#import <unistd.h>

@implementation Node {
    char *text; // millions of nodes: plain bytes take less memory than string objects
}

- (void)setName:(NSString *)name { free(text); text = strdup(name.UTF8String ?: "?"); }
- (void)setBytes:(const char *)bytes { free(text); text = strdup(bytes); }
- (NSString *)name { return @(text) ?: [[NSString alloc] initWithBytes:text length:strlen(text) encoding:NSISOLatin1StringEncoding]; }
- (BOOL)isFolder { return _children != nil; }
- (Node *)root { Node *n = self; while (n.parent) n = n.parent; return n; }
- (NSString *)fullPath { return _parent ? [Node join:_parent.fullPath with:self.name] : self.name; }

+ (NSString *)join:(NSString *)folder with:(NSString *)name { return [folder hasSuffix:@"/"] ? [folder stringByAppendingString:name] : [NSString stringWithFormat:@"%@/%@", folder, name]; }

- (void)dealloc {
    for (Node *n in _children) n.parent = nil;
    free(text);
}

- (void)replace:(Node *)old with:(Node *)fresh {
    [_children removeObjectIdenticalTo:old];
    old.parent = nil; // lists made earlier can tell that it is gone
    if (fresh) { fresh.name = old.name; fresh.modified = old.modified; fresh.parent = self; [_children addObject:fresh]; }
    for (Node *n = self; n; n = n.parent) {
        n.size += fresh.size - old.size;
        n.files += fresh.files - old.files;
        n.denied += fresh.denied - old.denied;
        [n sort];
    }
}

- (void)sort {
    [_children sortUsingComparator:^NSComparisonResult(Node *a, Node *b) { return a->_size > b->_size ? NSOrderedAscending : a->_size < b->_size ? NSOrderedDescending : NSOrderedSame; }];
}

- (NSArray<Node *> *)largestFiles:(NSUInteger)count { return [Analysis largest:[Analysis allFiles:self skipSystem:NO] count:count]; }
@end

@implementation Job
@end

// shortcut: files with several names (hard links) are counted once per name, and APFS clones as if they were full copies
@implementation Scanner {
    NSSet<NSString *> *mounts; // other disks live in folders of this one and are not a part of it
    BOOL exactSizes; // the file system knows how much space a file really takes
}

- (Node *)scan:(NSString *)path {
    Node *root = [Node new];
    root.name = path;
    root.children = [NSMutableArray new];
    struct statfs *all;
    NSMutableSet *points = [NSMutableSet new];
    int count = getmntinfo_r_np(&all, MNT_NOWAIT);
    for (int i = 0; i < count; i++) [points addObject:@(all[i].f_mntonname) ?: @""];
    if (count > 0) free(all);
    mounts = points;
    struct statfs own;
    exactSizes = !statfs(path.UTF8String, &own) && (!strcmp(own.f_fstypename, "apfs") || !strcmp(own.f_fstypename, "hfs"));
    [self fill:root path:path depth:0];
    self.deniedFolders = root.denied;
    return root;
}

static int64_t TimeAt(const char *at) {
    struct timespec t;
    memcpy(&t, at, sizeof t);
    return t.tv_sec < -(1LL << 32) || t.tv_sec > (1LL << 33) ? 0 : t.tv_sec * 1000000000LL + t.tv_nsec; // a damaged file system can hold impossible dates
}

- (void)fill:(Node *)folder path:(NSString *)path depth:(int)depth {
    if (self.cancel) return;
    int fd = open(path.UTF8String, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        if (errno == EDEADLK) atomic_fetch_add(&cloudFiles, 1); // a folder that is only in the cloud
        else if (errno != ENOENT || depth == 0) folder.denied = 1;
        return;
    }
    struct attrlist want = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME | ATTR_CMN_FLAGS,
        .fileattr = ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH,
    };
    enum { Size = 128 * 1024 };
    char *buffer = malloc(Size);
    int64_t total = 0, count = 0;
    NSMutableArray<Node *> *folders = [NSMutableArray new];
    for (;;) {
        int got = getattrlistbulk(fd, &want, buffer, Size, 0);
        if (got == 0) break;
        if (got < 0) {
            if (errno == EINTR) continue;
            if (errno == EDEADLK) atomic_fetch_add(&cloudFiles, 1); else folder.denied = 1;
            break;
        }
        char *entry = buffer;
        for (int i = 0; i < got; i++) {
            char *p = entry;
            uint32_t length;
            memcpy(&length, p, 4);
            entry += length;
            p += 4;
            attribute_set_t has;
            memcpy(&has, p, sizeof has);
            p += sizeof has;
            uint32_t error = 0;
            if (has.commonattr & ATTR_CMN_ERROR) { memcpy(&error, p, 4); p += 4; }
            if (!(has.commonattr & ATTR_CMN_NAME)) continue;
            attrreference_t ref;
            memcpy(&ref, p, sizeof ref);
            const char *name = p + ref.attr_dataoffset;
            p += sizeof ref;
            if (error) continue; // it disappeared in the meantime, or cannot be described
            fsobj_type_t type = VNON;
            if (has.commonattr & ATTR_CMN_OBJTYPE) { memcpy(&type, p, sizeof type); p += sizeof type; }
            int64_t created = 0, modified = 0, opened = 0;
            if (has.commonattr & ATTR_CMN_CRTIME) { created = TimeAt(p); p += sizeof(struct timespec); }
            if (has.commonattr & ATTR_CMN_MODTIME) { modified = TimeAt(p); p += sizeof(struct timespec); }
            if (has.commonattr & ATTR_CMN_ACCTIME) { opened = TimeAt(p); p += sizeof(struct timespec); }
            uint32_t flags = 0;
            if (has.commonattr & ATTR_CMN_FLAGS) { memcpy(&flags, p, 4); p += 4; }
            off_t allocated = -1, size = 0;
            if (has.fileattr & ATTR_FILE_ALLOCSIZE) { memcpy(&allocated, p, sizeof allocated); p += sizeof allocated; }
            if (has.fileattr & ATTR_FILE_DATALENGTH) { memcpy(&size, p, sizeof size); p += sizeof size; }

            if (type == VLNK) { atomic_fetch_add(&links, 1); continue; } // leads elsewhere
            if (type != VREG && type != VDIR) continue; // sockets and devices
            Node *n = [Node new];
            [n setBytes:name];
            n.parent = folder;
            n.modified = modified;
            n.used = MAX(modified, MAX(created, opened));
            if (type == VDIR) {
                if ([mounts containsObject:[Node join:path with:n.name]]) continue;
                n.children = [NSMutableArray new];
                [folders addObject:n];
            } else {
                n.files = 1;
                if (flags & SF_DATALESS) { atomic_fetch_add(&cloudFiles, 1); atomic_fetch_add(&cloudBytes, size); }
                // Compressed, sparse and cloud-only files take less space than their length.
                n.size = (flags & SF_DATALESS) ? 0 : exactSizes && (allocated > 0 || (flags & UF_COMPRESSED)) ? MIN(size, allocated) : size;
                total += n.size;
                count++;
            }
            [folder.children addObject:n];
        }
    }
    free(buffer);
    close(fd);
    atomic_fetch_add(&files, count);
    atomic_fetch_add(&bytes, total);

    void (^one)(size_t) = ^(size_t i) { @autoreleasepool { Node *n = folders[i]; [self fill:n path:[Node join:path with:n.name] depth:depth + 1]; } };
    if (depth < 8 && folders.count > 1) dispatch_apply(folders.count, DISPATCH_APPLY_AUTO, one);
    else for (size_t i = 0; i < folders.count; i++) one(i);

    int64_t sum = 0;
    int number = 0, denied = folder.denied;
    for (Node *n in folder.children) { sum += n.size; number += n.files; denied += n.denied; }
    folder.size = sum;
    folder.files = number;
    folder.denied = denied;
    [folder sort];
}
@end

@implementation Files

// The rules look at the path below the disk only, so they also cover the system disk of another Mac.
+ (NSArray<NSString *> *)partsBelowVolume:(NSString *)path {
    NSMutableArray *parts = [NSMutableArray new];
    for (NSString *x in [path componentsSeparatedByString:@"/"]) if (x.length) [parts addObject:x];
    if (parts.count >= 2 && [[parts[0] lowercaseString] isEqual:@"volumes"]) [parts removeObjectsInRange:NSMakeRange(0, 2)];
    else if (parts.count >= 3 && [[path lowercaseString] hasPrefix:@"/system/volumes/data/"]) [parts removeObjectsInRange:NSMakeRange(0, 3)];
    return parts;
}

static NSSet *Set(NSString *names) { return [NSSet setWithArray:[names componentsSeparatedByString:@"|"]]; }

+ (BOOL)isSystemArea:(NSString *)path {
    static NSSet *areas;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ areas = Set(@"system|library|applications|usr|bin|sbin|private|opt|cores|dev|.spotlight-v100|.fseventsd|.documentrevisions-v100|.trashes|.temporaryitems|network|nix"); });
    NSArray *p = [self partsBelowVolume:path];
    if (!p.count) return NO;
    if ([areas containsObject:[p[0] lowercaseString]]) return YES;
    // The data of programs in a user's folder.
    return p.count >= 3 && [[p[0] lowercaseString] isEqual:@"users"] && [Set(@"library|applications|.trash") containsObject:[p[2] lowercaseString]];
}

+ (BOOL)isProtected:(NSString *)path {
    static NSSet *trees, *items, *homes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        trees = Set(@"system|bin|sbin|cores|dev|etc|var|tmp|network|volumes|.vol|.file|.nofollow|.resolve|.spotlight-v100|.fseventsd|.documentrevisions-v100|.temporaryitems|.trashes|.pkinstallsandboxmanager|.pkinstallsandboxmanager-systemsoftware");
        items = Set(@"library|applications|users|opt|usr|private|home|nix");
        homes = Set(@"library|applications|desktop|documents|downloads|movies|music|pictures|public|.trash");
    });
    NSMutableArray<NSString *> *p = [NSMutableArray new];
    for (NSString *x in [self partsBelowVolume:path]) {
        if ([x isEqual:@"."] || [x isEqual:@".."]) return YES;
        [p addObject:x.lowercaseString];
    }
    if (!p.count || ![path hasPrefix:@"/"]) return YES;
    if ([trees containsObject:p[0]]) return YES;
    if (p.count == 1) return [items containsObject:p[0]];
    if ([p[0] isEqual:@"usr"]) return !([p[1] isEqual:@"local"] && p.count > 2);
    // Only the places where macOS keeps disposable files.
    if ([p[0] isEqual:@"private"]) return !(p.count > 2 && [p[1] isEqual:@"tmp"]) && !(p.count > 3 && [p[1] isEqual:@"var"] && [p[2] isEqual:@"tmp"]) && !(p.count > 6 && [p[1] isEqual:@"var"] && [p[2] isEqual:@"folders"]);
    if ([p[0] isEqual:@"library"]) return p.count == 2 || [@[@"apple", @"keychains", @"systemextensions", @"staged extensions"] containsObject:p[1]];
    if ([p[0] isEqual:@"users"]) {
        if (p.count == 2) return YES;
        if (p.count == 3) return [homes containsObject:p[2]];
        if ([p[2] isEqual:@"library"]) return p.count == 4 || [p[3] isEqual:@"keychains"] || (p.count == 5 && [p[3] isEqual:@"cloudstorage"]);
    }
    return NO;
}

+ (BOOL)isPackage:(NSString *)name {
    static NSSet *packages;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ packages = Set(@"app|photoslibrary|musiclibrary|tvlibrary|aplibrary|migratedphotolibrary|imovielibrary|theater|fcpbundle|fcpcache|logicx|band|lrdata|lrlibrary|bundle|framework|plugin|kext|xcodeproj|xcworkspace|playground|rtfd|pages|numbers|key|sparsebundle|backupbundle|pvm|vmwarevm|utm|download|component|vst|vst3|appex|xpc|cocatalog"); });
    NSString *extension = name.pathExtension.lowercaseString;
    return extension.length && [packages containsObject:extension];
}

+ (BOOL)isInsidePackage:(NSString *)path {
    NSArray<NSString *> *p = path.pathComponents;
    for (NSUInteger i = 0; i + 1 < p.count; i++) if ([self isPackage:p[i]]) return YES;
    return NO;
}

+ (NSString *)delete:(NSArray<NSString *> *)paths permanently:(BOOL)permanently {
    NSString *problem = nil;
    for (NSString *path in paths) {
        if ([self isProtected:path]) { problem = @"Tego elementu nie można usunąć."; continue; }
        NSError *error = nil;
        BOOL done = permanently ? [NSFileManager.defaultManager removeItemAtPath:path error:&error] // removes links, not what they lead to
                                : [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:path] resultingItemURL:nil error:&error];
        if (!done && !problem) problem = error.localizedDescription ?: @"Nie wszystko udało się usunąć.";
    }
    return problem;
}

+ (BOOL)isGone:(NSString *)path {
    struct stat s;
    return lstat(path.UTF8String, &s) && (errno == ENOENT || errno == ENOTDIR);
}

+ (NSString *)date:(int64_t)time {
    if (!time) return @"";
    static NSDateFormatter *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ f = [NSDateFormatter new]; f.locale = [NSLocale localeWithLocaleIdentifier:@"pl_PL"]; f.dateFormat = @"dd.MM.yyyy HH:mm"; });
    return [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:time / 1e9]];
}

// Same units as Finder: 1 GB = 1000 MB.
+ (NSString *)format:(int64_t)bytes {
    static NSString *const units[] = { @"B", @"KB", @"MB", @"GB", @"TB" };
    double v = bytes;
    int u = 0;
    while (v >= 999.5 && u < 4) { v /= 1000; u++; }
    NSString *text = [NSString stringWithFormat:@"%.*f %@", u == 0 || v >= 100 ? 0 : v >= 10 ? 1 : 2, v, units[u]];
    return [text stringByReplacingOccurrencesOfString:@"." withString:@","];
}

+ (NSString *)number:(int64_t)value {
    static NSNumberFormatter *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ f = [NSNumberFormatter new]; f.locale = [NSLocale localeWithLocaleIdentifier:@"pl_PL"]; f.numberStyle = NSNumberFormatterDecimalStyle; });
    @synchronized (f) { return [f stringFromNumber:@(value)]; }
}

+ (NSString *)realPath:(NSString *)path {
    char *real = realpath(path.UTF8String, NULL);
    NSString *result = real ? @(real) : path;
    free(real);
    return result;
}

// macOS has no question for this; a file that only Full Disk Access opens gives the answer.
+ (BOOL)hasFullDiskAccess {
    int fd = open([NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/com.apple.TCC/TCC.db"].UTF8String, O_RDONLY | O_CLOEXEC);
    if (fd >= 0) close(fd);
    return fd >= 0;
}
@end
