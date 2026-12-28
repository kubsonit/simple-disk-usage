// Volumes, and disk health read from the NVMe health log. No UI here.
#import "Core.h"
#import <IOKit/IOBSD.h>
#import <IOKit/IOCFPlugIn.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/storage/IOBlockStorageDriver.h>
#import <IOKit/storage/IOMedia.h>
#import <sys/mount.h>

// The registry entry of the physical disk under a device such as disk3s1.
static uint64_t DriverOf(const char *device) {
    if (!strncmp(device, "/dev/", 5)) device += 5;
    if (strncmp(device, "disk", 4)) return 0;
    io_registry_entry_t entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, device));
    uint64_t found = 0;
    while (entry) {
        if (IOObjectConformsTo(entry, kIOBlockStorageDriverClass)) IORegistryEntryGetRegistryEntryID(entry, &found);
        io_registry_entry_t parent = 0;
        if (!found) IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent);
        IOObjectRelease(entry);
        entry = parent;
    }
    return found;
}

@implementation Volume

- (int64_t)taken { return _total - _available; }

+ (Volume *)read:(NSURL *)url {
    [url removeAllCachedResourceValues];
    NSDictionary *v = [url resourceValuesForKeys:@[NSURLVolumeLocalizedNameKey, NSURLVolumeUUIDStringKey, NSURLVolumeTotalCapacityKey, NSURLVolumeAvailableCapacityKey, NSURLVolumeAvailableCapacityForImportantUsageKey, NSURLVolumeIsLocalKey] error:nil];
    if (![v[NSURLVolumeIsLocalKey] boolValue] || [v[NSURLVolumeTotalCapacityKey] longLongValue] <= 0) return nil;
    Volume *d = [Volume new];
    d.path = url.path;
    d.name = v[NSURLVolumeLocalizedNameKey] ?: url.lastPathComponent;
    d.key = v[NSURLVolumeUUIDStringKey];
    d.total = [v[NSURLVolumeTotalCapacityKey] longLongValue];
    // The same number as in Finder: it includes what macOS removes by itself when space is needed.
    d.available = MAX([v[NSURLVolumeAvailableCapacityForImportantUsageKey] longLongValue], [v[NSURLVolumeAvailableCapacityKey] longLongValue]);
    struct statfs s;
    if (!statfs(d.path.UTF8String, &s)) d.driver = DriverOf(s.f_mntfromname);
    return d;
}

// shortcut: no network disks, a disconnected one can freeze the window; "Wybierz folder" opens them
+ (NSArray<Volume *> *)all {
    NSMutableArray *found = [NSMutableArray new];
    for (NSURL *url in [NSFileManager.defaultManager mountedVolumeURLsIncludingResourceValuesForKeys:nil options:NSVolumeEnumerationSkipHiddenVolumes]) {
        struct statfs s;
        if (statfs(url.path.UTF8String, &s) || !(s.f_flags & MNT_LOCAL)) continue;
        Volume *v = [self read:url];
        if (v) [found addObject:v];
    }
    return found;
}

+ (NSString *)rootOf:(NSString *)path {
    struct statfs s;
    if (statfs(path.UTF8String, &s)) return @"/";
    NSString *root = @(s.f_mntonname);
    return [root hasPrefix:@"/System/Volumes/"] ? @"/" : root; // the data half of the system disk
}

+ (Volume *)at:(NSString *)path { return [[self rootOf:path] isEqual:path] ? [self read:[NSURL fileURLWithPath:path]] : nil; }

+ (NSArray<Volume *> *)on:(NSArray<Disk *> *)disks {
    NSMutableArray *all = [NSMutableArray new];
    for (Disk *d in disks) [all addObjectsFromArray:d.volumes];
    return all;
}
@end

// The plug-in of macOS for reading NVMe health. Apple gives no header for it; other SMART tools use it in the same way.
typedef struct {
    IUNKNOWN_C_GUTS;
    UInt16 version, revision;
    IOReturn (*readSmart)(void *self, void *log); // 512 bytes
    IOReturn (*identify)(void *self, void *data, unsigned int name);
} NvmeSmart;

@implementation Disk

- (instancetype)init {
    self = [super init];
    _model = _serial = _bus = @"";
    _volumes = @[];
    _notes = [NSMutableArray new];
    _errors = [NSMutableDictionary new];
    return self;
}

- (NSString *)key { return [NSString stringWithFormat:@"%@|%@|%lld", _model, _serial, _size]; } // the same disk in any computer
- (NSString *)healthText { return @[@"Brak danych", @"Dobry", @"Uwaga", @"Zły"][_health]; }
- (NSString *)volumeNames { return [[_volumes valueForKey:@"name"] componentsJoinedByString:@", "]; }
- (void)raise:(Health)level note:(NSString *)note { if (level > _health) _health = level; [_notes addObject:note]; }

static NSDictionary *Dictionary(io_registry_entry_t entry, CFStringRef key) {
    id value = CFBridgingRelease(IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key, NULL, kIORegistryIterateRecursively | kIORegistryIterateParents));
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static NSString *Text(id value) { return [value isKindOfClass:NSString.class] ? [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @""; }

+ (NSArray<Disk *> *)readAll {
    NSMutableArray<Disk *> *disks = [NSMutableArray new];
    NSArray<Volume *> *volumes = Volume.all;
    CFMutableDictionaryRef match = IOServiceMatching(kIOMediaClass);
    CFDictionarySetValue(match, CFSTR(kIOMediaWholeKey), kCFBooleanTrue);
    io_iterator_t all;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &all)) return disks;
    for (io_service_t media; (media = IOIteratorNext(all)); IOObjectRelease(media)) {
        io_registry_entry_t driver = 0;
        IORegistryEntryGetParentEntry(media, kIOServicePlane, &driver);
        // The containers of APFS are "whole disks" too, but only a real disk hangs directly on a driver.
        BOOL real = driver && IOObjectConformsTo(driver, kIOBlockStorageDriverClass);
        NSDictionary *device = real ? Dictionary(driver, CFSTR("Device Characteristics")) : nil, *protocol = real ? Dictionary(driver, CFSTR("Protocol Characteristics")) : nil;
        NSString *link = Text(protocol[@"Physical Interconnect"]);
        if (real && ![link isEqual:@"Virtual Interface"]) { // disk images
            Disk *d = [Disk new];
            NSString *vendor = Text(device[@"Vendor Name"]), *product = Text(device[@"Product Name"]);
            d.model = [[NSString stringWithFormat:@"%@ %@", vendor, product] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            d.serial = Text(device[@"Serial Number"]);
            d.internal = [Text(protocol[@"Physical Interconnect Location"]) isEqual:@"Internal"];
            d.ssd = [Text(device[@"Medium Type"]) isEqual:@"Solid State"];
            d.bus = [link isEqual:@"Apple Fabric"] ? @"Apple" : [link hasPrefix:@"PCI"] ? @"NVMe" : [link isEqual:@"Secure Digital"] ? @"Karta pamięci" : link.length ? link : @"Inne";
            NSNumber *size = CFBridgingRelease(IORegistryEntryCreateCFProperty(media, CFSTR(kIOMediaSizeKey), NULL, 0));
            d.size = size.longLongValue;
            uint64_t driverId = 0;
            IORegistryEntryGetRegistryEntryID(driver, &driverId);
            d.driver = driverId;
            d.volumes = [volumes filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(Volume *v, NSDictionary *x) { return v.driver == driverId; }]];
            if (!d.model.length) d.model = @"Dysk";
            if (d.size > 0) { // an empty card reader has no size
                [d readSmartFrom:driver];
                [disks addObject:d];
            }
        }
        if (driver) IOObjectRelease(driver);
    }
    IOObjectRelease(all);
    [disks sortUsingComparator:^NSComparisonResult(Disk *a, Disk *b) { return a.internal == b.internal ? [a.model compare:b.model] : a.internal ? NSOrderedAscending : NSOrderedDescending; }];
    return disks;
}

- (void)readSmartFrom:(io_registry_entry_t)driver {
    // Some device above the driver offers the health log.
    io_registry_entry_t entry = driver;
    IOObjectRetain(entry);
    NSData *log = nil;
    while (entry && !log) {
        NSNumber *capable = CFBridgingRelease(IORegistryEntryCreateCFProperty(entry, CFSTR("NVMe SMART Capable"), NULL, 0));
        if ([capable isKindOfClass:NSNumber.class] && capable.boolValue) log = [Disk smartLog:entry];
        io_registry_entry_t parent = 0;
        IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent);
        IOObjectRelease(entry);
        entry = parent;
    }
    if (entry) IOObjectRelease(entry);
    if (log) [self parseNvme:log];
    else [self.notes addObject:self.internal ? @"Dysk nie podał danych SMART" : @"macOS nie odczytuje SMART z dysków zewnętrznych podłączonych w ten sposób"];
}

+ (NSData *)smartLog:(io_service_t)service {
    CFUUIDRef client = CFUUIDGetConstantUUIDWithBytes(NULL, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, 0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F);
    CFUUIDRef interface = CFUUIDGetConstantUUIDWithBytes(NULL, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, 0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6);
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(service, client, kIOCFPlugInInterfaceID, &plugin, &score) || !plugin) return nil;
    NvmeSmart **smart = NULL;
    NSMutableData *log = nil;
    if (!(*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(interface), (LPVOID *)&smart) && smart) {
        log = [NSMutableData dataWithLength:4096]; // larger than the log, in case the plug-in writes more
        if ((*smart)->readSmart(smart, log.mutableBytes)) log = nil;
        (*smart)->Release(smart);
    }
    IODestroyPlugInInterface(plugin);
    return log;
}

- (void)parseNvme:(NSData *)log {
    const uint8_t *d = log.bytes;
    BOOL empty = YES;
    for (int i = 0; i < 512 && empty; i++) empty = d[i] == 0;
    if (log.length < 512 || empty) { [_notes addObject:@"Dysk nie podał danych SMART"]; return; }
    _health = HealthGood;
    int kelvin = OSReadLittleInt16(d, 1);
    if (kelvin > 0) _temperature = @(kelvin - 273);
    _lifeLeft = @(MAX(0, 100 - d[5]));
    _written = @((int64_t)MIN(INT64_MAX / 2, OSReadLittleInt64(d, 48) * 512000.0));
    _hours = @(OSReadLittleInt64(d, 128));
    int64_t errors = OSReadLittleInt64(d, 160);
    if (d[0] & ~2) [self raise:HealthBad note:@"Dysk zgłasza stan krytyczny"]; // bit 1 is temperature only
    if (d[3] < d[4]) [self raise:HealthBad note:[NSString stringWithFormat:@"Kończą się komórki zapasowe: %d%%", d[3]]];
    _errors[@"Błędy odczytu danych"] = @(errors);
    if (errors > 0) [self raise:HealthWarning note:[NSString stringWithFormat:@"Błędy odczytu danych: %lld", errors]];
    if (_lifeLeft.intValue <= 10) [self raise:_lifeLeft.intValue == 0 ? HealthBad : HealthWarning note:@"Dysk SSD jest prawie zużyty"];
    if (_temperature.intValue >= 70) [self raise:HealthWarning note:@"Wysoka temperatura"];
}
@end
