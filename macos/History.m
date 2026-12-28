// What we remember between runs: SMART readings, free space and the current service visit. No UI here.
#import "Core.h"

@implementation Store

static NSString *PathOf(NSString *name) { return [Snapshot.folder stringByAppendingPathComponent:[name stringByAppendingString:@".json"]]; }

+ (NSMutableDictionary *)load:(NSString *)name {
    NSData *data = [NSData dataWithContentsOfFile:PathOf(name)];
    id value = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
    return [value isKindOfClass:NSMutableDictionary.class] ? value : [NSMutableDictionary new];
}

+ (BOOL)save:(NSString *)name value:(NSDictionary *)value {
    [NSFileManager.defaultManager createDirectoryAtPath:Snapshot.folder withIntermediateDirectories:YES attributes:nil error:nil];
    return [[NSJSONSerialization dataWithJSONObject:value options:0 error:nil] writeToFile:PathOf(name) atomically:YES];
}

static NSDateFormatter *Formatter(NSString *format, NSString *locale) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:locale];
    f.dateFormat = format;
    return f;
}

+ (NSString *)day:(NSDate *)date { return [Formatter(@"yyyy-MM-dd", @"en_US_POSIX") stringFromDate:date]; }
+ (NSDate *)parse:(NSString *)day { return [day isKindOfClass:NSString.class] ? [Formatter(@"yyyy-MM-dd", @"en_US_POSIX") dateFromString:day] : nil; }
+ (NSString *)words:(NSDate *)date { return date ? [Formatter(@"d MMM yyyy", @"pl_PL") stringFromDate:date] : @""; }

+ (NSDate *)today:(int)offset {
    NSCalendar *c = NSCalendar.currentCalendar;
    return [c dateByAddingUnit:NSCalendarUnitDay value:offset toDate:[c startOfDayForDate:NSDate.date] options:0];
}
@end

static double DaysBetween(NSDate *a, NSDate *b) { return round([b timeIntervalSinceDate:a] / 86400); }

@implementation SmartHistory

+ (NSArray<NSDictionary *> *)of:(Disk *)d {
    NSArray *list = [Store load:@"smart"][d.key];
    return [list isKindOfClass:NSArray.class] ? list : @[];
}

// Stores today's readings and marks disks whose error counters grew.
+ (NSArray<NSString *> *)update:(NSArray<Disk *> *)disks today:(NSDate *)today {
    NSMutableDictionary *all = [Store load:@"smart"];
    NSMutableArray *news = [NSMutableArray new];
    NSString *day = [Store day:today];
    for (Disk *d in disks) {
        if (d.health == HealthUnknown) continue;
        NSMutableArray<NSDictionary *> *list = [all[d.key] isKindOfClass:NSMutableArray.class] ? all[d.key] : [NSMutableArray new];
        all[d.key] = list;
        NSDictionary *last = list.lastObject, *earlier = nil;
        for (NSDictionary *r in list) if (![r[@"date"] isEqual:day]) earlier = r;
        for (NSString *name in d.errors) {
            int64_t value = d.errors[name].longLongValue;
            NSNumber *then = last[@"errors"][name], *before = earlier[@"errors"][name];
            if (then && value > then.longLongValue) [news addObject:[NSString stringWithFormat:@"%@: %@ +%lld", d.model, name.lowercaseString, value - then.longLongValue]];
            if (before && value > before.longLongValue) {
                d.worsening = YES;
                [d raise:HealthWarning note:[NSString stringWithFormat:@"Od %@ przybyło: %@ +%lld", [Store words:[Store parse:earlier[@"date"]]], name.lowercaseString, value - before.longLongValue]];
            }
        }
        [list filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *r, NSDictionary *x) { return ![r[@"date"] isEqual:day]; }]];
        NSMutableDictionary *r = [@{ @"date": day, @"errors": d.errors.copy } mutableCopy];
        r[@"hours"] = d.hours;
        r[@"written"] = d.written;
        r[@"temperature"] = d.temperature;
        r[@"lifeLeft"] = d.lifeLeft;
        [list addObject:r];
        if (list.count > 400) [list removeObjectAtIndex:0];
    }
    [Store save:@"smart" value:all];
    return news;
}
@end

@implementation SpaceHistory

// Remembers today's free space.
+ (NSDictionary<NSString *, NSArray *> *)update:(NSArray<Volume *> *)volumes today:(NSDate *)today {
    NSMutableDictionary *all = [Store load:@"space"];
    NSString *day = [Store day:today];
    for (Volume *v in volumes) {
        if (!v.key) continue;
        NSMutableArray *list = [all[v.key] isKindOfClass:NSMutableArray.class] ? all[v.key] : [NSMutableArray new];
        all[v.key] = list;
        [list filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *p, NSDictionary *x) { return ![p[@"date"] isEqual:day]; }]];
        [list addObject:@{ @"date": day, @"free": @(v.available) }];
        if (list.count > 400) [list removeObjectAtIndex:0];
    }
    [Store save:@"space" value:all];
    return all;
}

// Days until the disk is full, from a straight line through the last 30 days.
+ (NSNumber *)daysLeft:(NSArray<NSDictionary *> *)points today:(NSDate *)today {
    double n = 0, sx = 0, sy = 0, sxx = 0, sxy = 0, min = 1, max = -1e9, last = 0;
    for (NSDictionary *p in points) {
        NSDate *date = [Store parse:p[@"date"]];
        if (!date) continue;
        double x = DaysBetween(today, date), y = [p[@"free"] doubleValue];
        if (x < -30) continue;
        n++; sx += x; sy += y; sxx += x * x; sxy += x * y;
        min = MIN(min, x);
        max = MAX(max, x);
        last = y;
    }
    if (n < 5 || max - min < 7) return nil;
    double slope = (n * sxy - sx * sy) / (n * sxx - sx * sx);
    if (slope >= -10.0 * MB) return nil; // 10 MB a day is noise
    double days = last / -slope;
    return days > 3650 ? nil : @((int)round(days));
}

+ (NSString *)inWords:(int)days {
    return days < 14 ? [NSString stringWithFormat:@"za około %d dni", MAX(2, days)] : days < 60 ? [NSString stringWithFormat:@"za około %d tyg.", days / 7] : [NSString stringWithFormat:@"za około %d mies.", days / 30];
}
@end

@implementation Visit

+ (Visit *)current {
    NSDictionary *d = [Store load:@"visit"];
    Visit *v = [Visit new];
    v.started = [d[@"started"] isKindOfClass:NSString.class] ? d[@"started"] : nil;
    v.available = [d[@"available"] isKindOfClass:NSMutableDictionary.class] ? d[@"available"] : [NSMutableDictionary new];
    v.disks = [d[@"disks"] isKindOfClass:NSMutableDictionary.class] ? d[@"disks"] : [NSMutableDictionary new];
    v.work = [d[@"work"] isKindOfClass:NSMutableArray.class] ? d[@"work"] : [NSMutableArray new];
    return v;
}

- (BOOL)save { return [Store save:@"visit" value:@{ @"started": self.started ?: @"", @"available": self.available, @"disks": self.disks, @"work": self.work }]; }

+ (Visit *)start:(NSArray<Disk *> *)disks now:(NSDate *)now {
    Visit *v = [Visit new];
    v.started = [Formatter(@"yyyy-MM-dd HH:mm", @"en_US_POSIX") stringFromDate:now];
    v.available = [NSMutableDictionary new];
    v.disks = [NSMutableDictionary new];
    v.work = [NSMutableArray new];
    for (Volume *d in [Volume on:disks]) v.available[d.name] = @(d.available);
    for (Disk *d in disks) v.disks[d.key] = @{ @"model": d.model, @"health": d.healthText, @"errors": d.errors.copy };
    return [v save] ? v : nil;
}

// Everything the program does during a visit ends up in the customer's report.
+ (void)log:(NSString *)what bytes:(int64_t)bytes {
    Visit *v = self.current;
    if (!v.started || bytes <= 0) return;
    NSMutableDictionary *found = nil;
    for (NSMutableDictionary *w in v.work) if ([w[@"what"] isEqual:what]) found = w;
    if (!found) { found = [@{ @"what": what, @"bytes": @0 } mutableCopy]; [v.work addObject:found]; }
    found[@"bytes"] = @([found[@"bytes"] longLongValue] + bytes);
    [v save];
}

// A finished visit stays on the disk under its date.
- (BOOL)finish {
    NSString *suffix = [[self.started stringByReplacingOccurrencesOfString:@":" withString:@""] stringByReplacingOccurrencesOfString:@" " withString:@"-"], *to = PathOf([@"visit-" stringByAppendingString:suffix]);
    [NSFileManager.defaultManager removeItemAtPath:to error:nil];
    return [NSFileManager.defaultManager moveItemAtPath:PathOf(@"visit") toPath:to error:nil];
}
@end
