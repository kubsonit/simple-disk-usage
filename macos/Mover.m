// Moves a folder to another disk: copy, compare every file, and only then delete the original. No UI here.
#import "Core.h"
#import <copyfile.h>
#import <sys/stat.h>
#import <unistd.h>

@implementation Mover

+ (NSString *)refuse:(NSString *)path {
    NSMutableArray<NSString *> *p = [NSMutableArray new];
    for (NSString *x in [Files partsBelowVolume:path]) [p addObject:x.lowercaseString];
    if (p.count > 2 && [p[0] isEqual:@"users"] && [p[2] isEqual:@"library"]) return [p containsObject:@"mobile documents"] || [p containsObject:@"cloudstorage"]
        ? @"Ten folder synchronizuje się z chmurą. Przeniesienie usunęłoby pliki z chmury." : @"To dane programów. Po przeniesieniu programy by ich nie znalazły.";
    if ([p containsObject:@"steamapps"]) return @"Gry ze Steam przenieś w Steam: Właściwości gry, Zainstalowane pliki, Przenieś folder instalacji.";
    if ([Files isProtected:path] || [Files isSystemArea:path]) return @"To część macOS, zainstalowany program albo standardowy folder użytkownika. Nie da się go bezpiecznie przenieść.";
    if ([Files isInsidePackage:path]) return @"To część większej całości, na przykład programu lub biblioteki. Przenieś całość.";
    if ([Advice isCloud:path]) return @"Ten folder synchronizuje iCloud. Przeniesienie usunęłoby pliki z chmury.";
    return nil;
}

static int Progress(int what, int stage, copyfile_state_t state, const char *from, const char *to, void *context) { return ((__bridge Job *)context).cancel ? COPYFILE_QUIT : COPYFILE_CONTINUE; }

// Parents before children.
static NSArray<Node *> *FoldersOf(Node *tree) {
    NSMutableArray<Node *> *all = [NSMutableArray arrayWithObject:tree];
    for (NSUInteger i = 0; i < all.count; i++) for (Node *n in all[i].children) if (n.isFolder) [all addObject:n];
    return all;
}

static NSString *Problem(NSString *path) { return [NSString stringWithFormat:@"%@: %s", path, strerror(errno)]; }

+ (BOOL)move:(NSString *)source to:(NSString *)target job:(Job *)job left:(NSString **)left error:(NSString **)error {
    if (![Files isGone:target]) { *error = [NSString stringWithFormat:@"W miejscu docelowym jest już „%@”.", target]; return NO; }
    Scanner *scan = [Scanner new];
    Node *tree = [scan scan:source];
    if (tree.denied > 0) { *error = @"Części folderu nie da się odczytać, więc kopia byłaby niepełna."; return NO; }
    if (scan->links > 0) { *error = @"Folder zawiera dowiązania do innych miejsc. Przenieś go ręcznie."; return NO; }
    if (scan->cloudFiles > 0) { *error = @"Część plików jest tylko w chmurze."; return NO; }
    NSString *partial = [target stringByAppendingString:@".przenoszenie"];
    if (![Files isGone:partial]) { *error = [NSString stringWithFormat:@"Został folder po przerwanym przenoszeniu: %@. Sprawdź go i usuń.", partial]; return NO; }

    NSArray<Node *> *files = [Analysis allFiles:tree skipSystem:NO], *folders = FoldersOf(tree);
    NSString *(^copyOf)(Node *) = ^(Node *n) { return [partial stringByAppendingString:[n.fullPath substringFromIndex:source.length]]; };
    NSString *problem = nil;
    BOOL made = NO;
    for (Node *f in folders) {
        if (mkdir(copyOf(f).UTF8String, 0700)) { problem = Problem(copyOf(f)); break; }
        made = YES;
    }
    for (Node *n in files) {
        if (problem || job.cancel) break;
        @autoreleasepool {
            copyfile_state_t state = copyfile_state_alloc();
            copyfile_state_set(state, COPYFILE_STATE_STATUS_CB, (const void *)Progress);
            copyfile_state_set(state, COPYFILE_STATE_STATUS_CTX, (__bridge const void *)job);
            if (copyfile(n.fullPath.UTF8String, copyOf(n).UTF8String, state, COPYFILE_DATA | COPYFILE_XATTR | COPYFILE_EXCL | COPYFILE_NOFOLLOW)) problem = Problem(n.fullPath); // never overwrites
            // Permissions and dates; a disk that cannot store them still gets the content.
            else copyfile(n.fullPath.UTF8String, copyOf(n).UTF8String, NULL, COPYFILE_SECURITY | COPYFILE_NOFOLLOW);
            if (!problem) {
                struct stat s;
                if (!lstat(n.fullPath.UTF8String, &s)) utimensat(AT_FDCWD, copyOf(n).UTF8String, (struct timespec[]){ s.st_atimespec, s.st_mtimespec }, AT_SYMLINK_NOFOLLOW);
            }
            copyfile_state_free(state);
        }
    }
    for (Node *n in files) {
        if (problem || job.cancel) break;
        @autoreleasepool {
            NSString *a = [Analysis fullHash:n.fullPath job:job], *b = [Analysis fullHash:copyOf(n) job:job];
            if (!job.cancel && (!a || ![a isEqual:b])) problem = [@"Kopia różni się od oryginału: " stringByAppendingString:n.fullPath];
        }
    }
    if (!problem && !job.cancel) {
        for (Node *f in folders.reverseObjectEnumerator) {
            copyfile(f.fullPath.UTF8String, copyOf(f).UTF8String, NULL, COPYFILE_SECURITY | COPYFILE_XATTR | COPYFILE_NOFOLLOW);
            struct stat s;
            if (!lstat(f.fullPath.UTF8String, &s)) utimensat(AT_FDCWD, copyOf(f).UTF8String, (struct timespec[]){ s.st_atimespec, s.st_mtimespec }, AT_SYMLINK_NOFOLLOW);
        }
        if (![Files isGone:target] || rename(partial.UTF8String, target.UTF8String)) problem = Problem(target);
    }
    if (problem || job.cancel) {
        // Our own unfinished copy. The original has not been touched.
        if (made) [NSFileManager.defaultManager removeItemAtPath:partial error:nil];
        *error = job.cancel ? @"" : problem;
        return NO;
    }

    NSSet *open = Cleaner.openFiles;
    int remaining = 0;
    for (Node *n in files) @autoreleasepool {
        if ([open containsObject:n.fullPath] || ![Cleaner deleteExact:n.fullPath modified:n.modified]) remaining++; // in use, or changed after the copy was made
    }
    for (Node *f in folders.reverseObjectEnumerator) {
        [Cleaner deleteExact:[f.fullPath stringByAppendingString:@"/.DS_Store"] modified:-1]; // Finder makes it again at any moment
        rmdir(f.fullPath.UTF8String); // refuses when a folder holds anything new
    }
    *left = [Files isGone:source] ? nil : [NSString stringWithFormat:@"Kopia jest gotowa i sprawdzona, ale w starym miejscu zostały pliki w użyciu, zablokowane lub zmienione w trakcie: %d.", remaining];
    return YES;
}
@end
