// Simple Disk Usage for macOS: everything shared between the files. Build with build.sh.
#import <Foundation/Foundation.h>
#import <stdatomic.h>

extern NSString *const AppName;
extern NSString *AppVersion(void);
enum { MB = 1000 * 1000 }; // decimal, as in Finder

// --- scanning (Scanner.m) ---

@interface Node : NSObject
@property (nonatomic) NSString *name; // the full path for the scanned root
@property (nonatomic, assign) Node *parent; // set to nil when the parent goes away
@property (nonatomic) NSMutableArray<Node *> *children; // nil for a file, otherwise sorted from the largest
@property (nonatomic) int64_t size, modified, used; // nanoseconds since 1970; used: the latest of opened, modified and created
@property (nonatomic) int files, denied; // denied: folders below (or this one) that could not be read
@property (nonatomic, readonly) BOOL isFolder;
@property (nonatomic, readonly) NSString *fullPath;
@property (nonatomic, readonly) Node *root;
+ (NSString *)join:(NSString *)folder with:(NSString *)name;
- (void)replace:(Node *)old with:(Node *)fresh; // nil = deleted; corrects the totals above
- (void)sort;
- (NSArray<Node *> *)largestFiles:(NSUInteger)count;
@end

// Something slow with a progress display and a stop button.
@interface Job : NSObject {
@public
    _Atomic(int64_t) files, bytes;
}
@property (atomic) BOOL cancel;
@end

@interface Scanner : Job {
@public
    _Atomic(int64_t) links, cloudFiles, cloudBytes; // things that a plain copy misses or breaks
}
@property int deniedFolders;
- (Node *)scan:(NSString *)path;
@end

@interface Files : NSObject
+ (BOOL)isSystemArea:(NSString *)path; // whole programs and macOS itself: their files look old or doubled, but are needed
+ (BOOL)isProtected:(NSString *)path;
+ (BOOL)isPackage:(NSString *)name; // a folder that Finder shows as one file
+ (BOOL)isInsidePackage:(NSString *)path;
+ (NSArray<NSString *> *)partsBelowVolume:(NSString *)path;
+ (NSString *)delete:(NSArray<NSString *> *)paths permanently:(BOOL)permanently; // nil on success; callers must check isGone
+ (BOOL)isGone:(NSString *)path;
+ (NSString *)date:(int64_t)time;
+ (NSString *)format:(int64_t)bytes;
+ (NSString *)number:(int64_t)value;
+ (NSString *)realPath:(NSString *)path;
+ (BOOL)hasFullDiskAccess;
@end

// --- questions about a scanned tree (Analysis.m) ---

extern NSString *const Video, *const Games, *const Phones, *const Programs, *const OtherType;

@interface Analysis : NSObject
+ (NSString *)typeOfFolder:(NSString *)path;
+ (NSString *)typeOf:(Node *)n inherited:(NSString *)inherited level:(int)level;
+ (BOOL)isPersonal:(NSString *)name;
+ (int)level:(NSString *)path; // level of the items inside: / -> 1
+ (NSDictionary<NSString *, NSMutableArray<Node *> *> *)byType:(Node *)folder;
+ (NSArray<NSString *> *)sortedTypes:(NSDictionary<NSString *, NSArray<Node *> *> *)types; // the biggest first
+ (void)eachFile:(Node *)folder skipSystem:(BOOL)skip do:(void (^)(Node *n))block;
+ (NSMutableArray<Node *> *)allFiles:(Node *)folder skipSystem:(BOOL)skip;
+ (NSArray<Node *> *)largest:(NSArray<Node *> *)files count:(NSUInteger)count;
+ (NSArray<Node *> *)old:(Node *)folder count:(NSUInteger)count;
+ (NSArray<NSArray<Node *> *> *)duplicates:(NSArray<Node *> *)files job:(Job *)job; // nil when stopped
+ (NSString *)fullHash:(NSString *)path job:(Job *)job; // nil when the file cannot be read
+ (NSArray<NSArray *> *)topFolders:(Node *)root value:(int64_t (^)(Node *n, NSString *path))value count:(NSUInteger)count; // pairs: node, number
@end

extern int64_t Sum(NSArray<Node *> *nodes);
extern int64_t Now(void); // nanoseconds since 1970
extern int64_t DaysAgo(int days);

// Folder sizes from one day. One file per disk and day, recognized by the volume identifier, because names change.
@interface Snapshot : NSObject
@property (class) NSString *folder; // where the program keeps its data
@property NSDate *date;
@property BOOL full; // made with Full Disk Access
- (int64_t)growth:(Node *)n path:(NSString *)path;
+ (void)save:(Node *)root key:(NSString *)key day:(NSDate *)day;
+ (Snapshot *)loadBefore:(NSString *)key day:(NSDate *)day;
@end

// --- disks (Disks.m) ---

@interface Volume : NSObject
@property NSString *path, *name, *key; // key: the same disk under any name
@property int64_t total, available;
@property uint64_t driver; // the physical disk it is on, 0 when unknown
@property (readonly) int64_t taken;
+ (NSArray<Volume *> *)all;
+ (Volume *)at:(NSString *)path; // nil when the path is not the top of a disk
+ (NSString *)rootOf:(NSString *)path;
+ (NSArray<Volume *> *)on:(NSArray *)disks;
@end

typedef NS_ENUM(int, Health) { HealthUnknown, HealthGood, HealthWarning, HealthBad };

@interface Disk : NSObject
@property NSString *model, *serial, *bus;
@property NSArray<Volume *> *volumes;
@property uint64_t driver;
@property int64_t size;
@property BOOL ssd, internal, worsening; // worsening: the error counters grew since an earlier day
@property NSNumber *temperature, *lifeLeft, *hours, *written; // nil when unknown
@property Health health;
@property NSMutableArray<NSString *> *notes;
@property NSMutableDictionary<NSString *, NSNumber *> *errors; // counters that should stay at zero
@property (readonly) NSString *key, *healthText, *volumeNames;
- (void)raise:(Health)level note:(NSString *)note;
- (void)parseNvme:(NSData *)log;
+ (NSArray<Disk *> *)readAll;
@end

// --- what we remember between runs (History.m) ---

@interface Store : NSObject
+ (NSMutableDictionary *)load:(NSString *)name; // empty when missing or damaged
+ (BOOL)save:(NSString *)name value:(NSDictionary *)value;
+ (NSString *)day:(NSDate *)date;
+ (NSDate *)parse:(NSString *)day;
+ (NSDate *)today:(int)offset; // the start of the day, some days from now
+ (NSString *)words:(NSDate *)date; // 2 sty 2026
@end

@interface SmartHistory : NSObject
+ (NSArray<NSDictionary *> *)of:(Disk *)d;
+ (NSArray<NSString *> *)update:(NSArray<Disk *> *)disks today:(NSDate *)today; // what grew since the last look
@end

@interface SpaceHistory : NSObject
+ (NSDictionary<NSString *, NSArray *> *)update:(NSArray<Volume *> *)volumes today:(NSDate *)today;
+ (NSNumber *)daysLeft:(NSArray<NSDictionary *> *)points today:(NSDate *)today; // nil: too little data or no decline
+ (NSString *)inWords:(int)days;
@end

// From taking a computer in to handing it back.
@interface Visit : NSObject
@property NSString *started; // nil: no visit is open
@property NSMutableDictionary<NSString *, NSNumber *> *available;
@property NSMutableDictionary<NSString *, NSDictionary *> *disks;
@property NSMutableArray<NSMutableDictionary *> *work;
+ (Visit *)current;
+ (Visit *)start:(NSArray<Disk *> *)disks now:(NSDate *)now; // nil when it could not be saved
+ (void)log:(NSString *)what bytes:(int64_t)bytes;
- (BOOL)finish;
@end

// --- advice (Advice.m) ---

// A change that must be made the macOS way, not by deleting files.
@interface SystemAction : NSObject
@property NSString *name, *effect, *command, *url; // command: runs as administrator after macOS asks for the password; url: opens settings
+ (SystemAction *)snapshots;
+ (SystemAction *)storageSettings;
- (NSString *)run; // nil on success, "" when the user cancelled, otherwise the error
@end

@interface Explanation : NSObject
@property NSString *text;
@property SystemAction *action;
@end

@interface Advice : NSObject
+ (Explanation *)explain:(Node *)n;
+ (BOOL)isCloud:(NSString *)path;
+ (NSArray<NSString *> *)recommend:(NSArray<Disk *> *)disks volumes:(NSArray<Volume *> *)volumes space:(NSDictionary *)space today:(NSDate *)today;
+ (int)newDiskSize:(int64_t)used; // GB, 0: too big for one disk
+ (NSString *)replacement:(Disk *)disk used:(int64_t)used scan:(Scanner *)scan scanned:(NSString *)scanned fileVault:(NSNumber *)fileVault;
+ (NSNumber *)fileVault; // nil when unknown
+ (BOOL)hasSnapshots;
@end

extern NSString *RunTool(NSString *tool, NSArray<NSString *> *arguments, int *status); // output of a command line tool

// --- cleaning (Cleaner.m) ---

@interface CleanGroup : NSObject
@property NSString *name, *note, *process; // process: bundle identifier that must not run while its files are deleted
@property NSMutableArray<Node *> *files;
@property NSMutableArray<Node *> *trees; // keeps the scanned folders alive
@property int64_t size;
@property int count, level; // level: index into FreeSpace.levels
@property BOOL isBin;
@property BOOL checkOpen; // skip files that a running program holds open
@property NSMapTable<Node *, Node *> *keep; // duplicates: the copy that must still exist and be identical
@property SystemAction *action;
@property NSString *url;
@property (readonly) BOOL inUse;
@end

@interface Cleaner : NSObject
+ (NSArray<CleanGroup *> *)find;
+ (BOOL)binReadable;
+ (CleanGroup *)group:(NSString *)name note:(NSString *)note process:(NSString *)process level:(int)level olderThan:(int)days folders:(NSArray<NSString *> *)folders skip:(NSSet<NSString *> *)skip;
+ (int64_t)clean:(CleanGroup *)g skipped:(int *)skipped;
+ (BOOL)deleteExact:(NSString *)path modified:(int64_t)modified; // modified -1: do not compare
+ (NSSet<NSString *> *)openFiles;
@end

@interface FreeSpace : NSObject
@property (class, readonly) NSArray<NSString *> *levels;
+ (NSArray<CleanGroup *> *)find:(Node *)root job:(Job *)job;
+ (NSArray<CleanGroup *> *)choose:(NSArray<CleanGroup *> *)groups goal:(int64_t)goal;
+ (CleanGroup *)steamGame:(NSString *)manifest installed:(NSDate *)installed notSince:(NSDate *)limit;
@end

@interface Mover : NSObject
+ (NSString *)refuse:(NSString *)path; // why this folder must not be moved, or nil
// NO: nothing was deleted, see error (empty when stopped). YES: left is nil when everything moved.
+ (BOOL)move:(NSString *)source to:(NSString *)target job:(Job *)job left:(NSString **)left error:(NSString **)error;
@end

// --- report, updates, background check ---

@interface Report : NSObject
+ (NSString *)build:(Node *)root before:(Snapshot *)before disks:(NSArray<Disk *> *)disks advice:(NSArray<NSString *> *)advice;
+ (NSString *)buildVisit:(Visit *)v disks:(NSArray<Disk *> *)disks available:(NSDictionary<NSString *, NSNumber *> *)now advice:(NSArray<NSString *> *)advice;
@end

@interface Release : NSObject
@property NSString *version, *url, *sha256, *asset;
@property (class, readonly) NSString *page;
@property (class, readonly) BOOL isInstalled, isInHome;
+ (Release *)check:(NSString **)error; // nil without error: this is the newest version
+ (Release *)parse:(NSData *)json current:(NSString *)current;
- (NSString *)download:(Job *)job error:(NSString **)error; // the checked installer, nil when stopped
- (BOOL)verify:(NSString *)file;
@end

@interface Monitor : NSObject
+ (NSArray<Disk *> *)readDisks;
+ (NSArray<NSString *> *)advise:(NSArray<Disk *> *)disks;
+ (void)run; // the background check
+ (NSArray<NSString *> *)alerts:(NSArray<Disk *> *)disks news:(NSArray<NSString *> *)news volumes:(NSArray<Volume *> *)volumes space:(NSDictionary *)space warned:(NSMutableDictionary *)warned today:(NSDate *)today;
@property (class, readonly) BOOL enabled;
+ (BOOL)enable:(BOOL)on;
+ (NSDictionary *)agent:(NSString *)program;
@end

extern NSString *SelfTest(void); // nil when everything passes
