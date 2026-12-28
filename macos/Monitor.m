// The background check that warns before a disk fails or fills up. No windows here.
#import "Core.h"
#import <UserNotifications/UserNotifications.h>

@implementation Monitor

static NSString *const Label = @"io.github.kubsonit.simple-disk-usage.check";

// Every reading also goes to the history, so growth shows up at the next one.
+ (NSArray<Disk *> *)readDisks { return [self readDisks:nil]; }

+ (NSArray<Disk *> *)readDisks:(NSArray<NSString *> **)news {
    NSArray *disks = Disk.readAll;
    NSArray *found = [SmartHistory update:disks today:[Store today:0]];
    if (news) *news = found;
    return disks;
}

+ (NSArray<NSString *> *)advise:(NSArray<Disk *> *)disks {
    NSArray *volumes = [Volume on:disks];
    return [Advice recommend:disks volumes:volumes space:[SpaceHistory update:volumes today:[Store today:0]] today:[Store today:0]];
}

+ (void)run {
    NSArray<NSString *> *news;
    NSArray *disks = [self readDisks:&news], *volumes = [Volume on:disks];
    NSMutableDictionary *warned = [Store load:@"warned"];
    NSArray *alerts = [self alerts:disks news:news volumes:volumes space:[SpaceHistory update:volumes today:[Store today:0]] warned:warned today:[Store today:0]];
    [Store save:@"warned" value:warned];
    if (!alerts.count) return;
    UNMutableNotificationContent *content = [UNMutableNotificationContent new];
    content.title = @"Sprawdź dyski";
    content.body = [alerts componentsJoinedByString:@"\n"];
    content.sound = UNNotificationSound.defaultSound;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    // Clicking the notification opens the program.
    [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:[UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString content:content trigger:nil] withCompletionHandler:^(NSError *e) { dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
}

// New errors are reported at once, lasting problems once a week.
+ (NSArray<NSString *> *)alerts:(NSArray<Disk *> *)disks news:(NSArray<NSString *> *)news volumes:(NSArray<Volume *> *)volumes space:(NSDictionary *)space warned:(NSMutableDictionary *)warned today:(NSDate *)today {
    NSMutableArray *alerts = [NSMutableArray arrayWithArray:news];
    void (^weekly)(NSString *, NSString *) = ^(NSString *key, NSString *text) {
        NSDate *last = [Store parse:warned[key]];
        if (last && [today timeIntervalSinceDate:last] < 6.5 * 86400) return;
        warned[key] = [Store day:today];
        [alerts addObject:text];
    };
    for (Disk *d in disks) if (d.health == HealthBad) weekly(d.key, [d.model stringByAppendingString:@": zły stan. Zrób kopię danych."]);
    for (Volume *v in volumes) {
        NSNumber *days = v.key ? [SpaceHistory daysLeft:space[v.key] today:today] : nil;
        NSString *key = [@"space " stringByAppendingString:v.key ?: v.name];
        if (days && days.intValue <= 30) weekly(key, [NSString stringWithFormat:@"Dysk %@ zapełni się %@.", v.name, [SpaceHistory inWords:days.intValue]]);
        else if (v.available < v.total / 20) weekly(key, [NSString stringWithFormat:@"Dysk %@ jest prawie pełny: wolne %@.", v.name, [Files format:v.available]]);
    }
    return alerts;
}

// --- turning it on and off: a LaunchAgent, the task scheduler of macOS ---

static NSString *AgentFile(void) { return [NSHomeDirectory() stringByAppendingFormat:@"/Library/LaunchAgents/%@.plist", Label]; }
static NSString *Domain(void) { return [NSString stringWithFormat:@"gui/%d", getuid()]; }

+ (BOOL)enabled { return [NSFileManager.defaultManager fileExistsAtPath:AgentFile()]; }

+ (NSDictionary *)agent:(NSString *)program {
    return @{ @"Label": Label, @"ProgramArguments": @[program, @"--check"], @"RunAtLoad": @YES, @"StartCalendarInterval": @{ @"Hour": @12, @"Minute": @0 }, @"ProcessType": @"Background" };
}

+ (BOOL)enable:(BOOL)on {
    int status = 0;
    RunTool(@"/bin/launchctl", @[@"bootout", [Domain() stringByAppendingFormat:@"/%@", Label]], NULL);
    [NSFileManager.defaultManager removeItemAtPath:AgentFile() error:nil];
    if (!on) return !self.enabled;
    [NSFileManager.defaultManager createDirectoryAtPath:AgentFile().stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (![[self agent:NSBundle.mainBundle.executablePath] writeToURL:[NSURL fileURLWithPath:AgentFile()] error:nil]) return NO;
    RunTool(@"/bin/launchctl", @[@"bootstrap", Domain(), AgentFile()], &status);
    if (status) [NSFileManager.defaultManager removeItemAtPath:AgentFile() error:nil];
    return status == 0;
}
@end
