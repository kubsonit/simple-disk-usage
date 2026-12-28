// The customer report: one HTML file with everything inside. The browser prints it or saves it as PDF.
#import "Core.h"

@implementation Report

// A file logo.svg, logo.png or logo.jpg next to the program, or in its data folder, replaces the built-in logo.
static NSString *Logo(void) {
    for (NSString *folder in @[Snapshot.folder, NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent, NSBundle.mainBundle.resourcePath ?: @""])
        for (NSString *name in @[@"logo.svg", @"logo.png", @"logo.jpg"]) {
            NSData *data = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:name]];
            if (data) return [NSString stringWithFormat:@"data:image/%@;base64,%@", [name hasSuffix:@"svg"] ? @"svg+xml" : [name hasSuffix:@"png"] ? @"png" : @"jpeg", [data base64EncodedStringWithOptions:0]];
        }
    return @"";
}

static NSString *E(NSString *s) {
    for (NSArray *r in @[@[@"&", @"&amp;"], @[@"<", @"&lt;"], @[@">", @"&gt;"], @[@"\"", @"&quot;"]]) s = [s stringByReplacingOccurrencesOfString:r[0] withString:r[1]];
    return s;
}

static NSString *Computer(void) { return NSHost.currentHost.localizedName ?: NSProcessInfo.processInfo.hostName; }

static NSString *Bar(double part, BOOL alarm) { return [NSString stringWithFormat:@"<div class=\"bar\"><i style=\"width:%d%%%@\"></i></div>", (int)round(100 * MAX(0, MIN(1, part))), alarm ? @";background:#d13438" : @""]; }

static void Table(NSMutableString *h, NSString *title, NSArray<NSString *> *heads, NSArray<NSArray<NSString *> *> *rows) {
    if (!rows.count) return;
    [h appendFormat:@"<h2>%@</h2><table><thead><tr><th>%@</th></tr></thead><tbody>", title, [heads componentsJoinedByString:@"</th><th>"]];
    for (NSArray *r in rows) [h appendFormat:@"<tr><td>%@</td></tr>", [r componentsJoinedByString:@"</td><td>"]];
    [h appendString:@"</tbody></table>"];
}

static NSString *Written(NSDate *date, NSString *format) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"pl_PL"];
    f.dateFormat = format;
    return [f stringFromDate:date];
}

static NSMutableString *Start(NSString *title) {
    NSMutableString *h = [NSMutableString new];
    [h appendFormat:@"<!DOCTYPE html><html lang=\"pl\"><head><meta charset=\"utf-8\"><title>%@ %@</title><style>", title, E(Computer())];
    [h appendString:@"body{font:15px/1.5 -apple-system,system-ui,sans-serif;color:#1e2126;background:#fff;max-width:900px;margin:40px auto;padding:0 24px}header{display:flex;justify-content:space-between;align-items:center;gap:24px}header img{height:40px;max-width:260px}"
        "h1{font-size:26px;margin:28px 0 4px}h2{font-size:18px;margin:32px 0 8px;break-after:avoid}table{width:100%;border-collapse:collapse}th{text-align:left;font-weight:600;color:#474c55}th,td{padding:6px 12px 6px 0;border-bottom:1px solid #d6d9de;vertical-align:top}td:first-child,td:last-child{overflow-wrap:anywhere}th,td:nth-child(2),td:nth-child(3){white-space:nowrap}tr{break-inside:avoid}"
        ".bar{background:#d6d9de;height:8px;width:160px;margin-top:8px}.bar i{display:block;height:8px;background:#1e2126}.edit{border:1px dashed #b9bec7;padding:4px 8px;min-width:240px;display:inline-block}.notes{display:block;min-height:80px}p{color:#474c55;margin:4px 0}.big{font-size:22px;font-weight:600;color:#1e2126;margin:20px 0 0}li{margin:4px 0}"
        "@media print{body{margin:0;max-width:none}.edit{border-color:transparent}.tip{display:none}*{print-color-adjust:exact;-webkit-print-color-adjust:exact}}</style></head><body>"];
    [h appendFormat:@"<header><img alt=\"Logo serwisu\" src=\"%@\"><div>%@</div></header><h1>%@</h1>", Logo(), Written(NSDate.date, @"d MMMM yyyy, HH:mm"), title];
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    [h appendFormat:@"<p>Komputer: %@, macOS %ld.%ld%@</p><p>Klient: <span class=\"edit\" contenteditable=\"true\" role=\"textbox\" aria-label=\"Klient\"></span></p>", E(Computer()), (long)v.majorVersion, (long)v.minorVersion, v.patchVersion ? [NSString stringWithFormat:@".%ld", (long)v.patchVersion] : @""];
    [h appendString:@"<p class=\"tip\">Pola w ramkach można wypełnić przed drukiem. PDF: ⌘P, a potem „Zapisz jako PDF”.</p>"];
    return h;
}

static NSString *End(NSMutableString *h, NSArray<NSString *> *advice) {
    [h appendString:@"<h2>Zalecenia</h2><ul>"];
    for (NSString *a in advice) [h appendFormat:@"<li>%@</li>", E(a)];
    [h appendString:@"</ul><h2>Uwagi serwisu</h2><div class=\"edit notes\" contenteditable=\"true\" role=\"textbox\" aria-multiline=\"true\" aria-label=\"Uwagi serwisu\"></div></body></html>"];
    return h;
}

// The handover report: how the computer came in, what was done and how it leaves.
+ (NSString *)buildVisit:(Visit *)v disks:(NSArray<Disk *> *)disks available:(NSDictionary<NSString *, NSNumber *> *)now advice:(NSArray<NSString *> *)advice {
    NSMutableString *h = Start(@"Raport z serwisu");
    [h appendFormat:@"<p>Przyjęto: %@</p>", E(v.started)];
    int64_t freed = 0;
    NSMutableArray *space = [NSMutableArray new];
    for (NSString *name in [v.available.allKeys sortedArrayUsingSelector:@selector(localizedCompare:)]) {
        if (!now[name]) continue;
        int64_t before = v.available[name].longLongValue, after = now[name].longLongValue, change = after - before;
        freed += change;
        [space addObject:@[E(name), [Files format:before], [Files format:after], [NSString stringWithFormat:@"%@%@", change < 0 ? @"−" : @"+", [Files format:llabs(change)]]]];
    }
    if (freed >= MB) [h appendFormat:@"<p class=\"big\">Przybyło wolnego miejsca: %@</p>", [Files format:freed]];
    Table(h, @"Wolne miejsce", @[@"Dysk", @"Przyjęcie", @"Wydanie", @"Zmiana"], space);
    NSMutableArray *health = [NSMutableArray new];
    NSMutableSet *present = [NSMutableSet new];
    for (Disk *d in disks) {
        [present addObject:d.key];
        [health addObject:@[E(d.model), v.disks[d.key] ? E(v.disks[d.key][@"health"]) : @"nowy dysk", [NSString stringWithFormat:@"<b>%@</b>", d.healthText], E([d.notes componentsJoinedByString:@"; "])]];
    }
    for (NSString *key in v.disks) if (![present containsObject:key]) [health addObject:@[E(v.disks[key][@"model"]), E(v.disks[key][@"health"]), @"odłączony", @""]];
    Table(h, @"Stan dysków", @[@"Dysk", @"Przyjęcie", @"Wydanie", @"Uwagi"], health);
    NSMutableArray *work = [NSMutableArray new];
    for (NSDictionary *w in v.work) [work addObject:@[E(w[@"what"]), [Files format:[w[@"bytes"] longLongValue]]]];
    Table(h, @"Wykonane prace", @[@"Co", @"Rozmiar"], work);
    return End(h, advice);
}

+ (NSString *)build:(Node *)root before:(Snapshot *)before disks:(NSArray<Disk *> *)disks advice:(NSArray<NSString *> *)advice {
    NSMutableString *h = Start(@"Raport o dyskach");
    NSMutableArray *rows = [NSMutableArray new];
    for (Disk *d in disks) [rows addObject:@[
        [NSString stringWithFormat:@"%@<br>%@%@, %@%@", E(d.model), E(d.bus), d.ssd ? @" SSD" : @"", [Files format:d.size], d.volumes.count ? [@", " stringByAppendingString:E(d.volumeNames)] : @""],
        [NSString stringWithFormat:@"<b>%@</b>", d.healthText], d.temperature ? [NSString stringWithFormat:@"%@ °C", d.temperature] : @"", d.hours ? [[Files number:d.hours.longLongValue] stringByAppendingString:@" h"] : @"",
        d.lifeLeft ? [NSString stringWithFormat:@"%@%%", d.lifeLeft] : @"", E([d.notes componentsJoinedByString:@"; "])]];
    Table(h, @"Stan dysków", @[@"Dysk", @"Stan", @"Temperatura", @"Czas pracy", @"Żywotność SSD", @"Uwagi"], rows);

    rows = [NSMutableArray new];
    for (Volume *v in Volume.all) {
        double used = (double)v.taken / v.total;
        [rows addObject:@[E(v.name), [NSString stringWithFormat:@"%@ z %@ (%.0f%%)", [Files format:v.taken], [Files format:v.total], 100 * used], Bar(used, used > 0.9), [Files format:v.available]]];
    }
    Table(h, @"Zajętość", @[@"Dysk", @"Zajęte", @"", @"Wolne"], rows);

    NSString *where = [NSString stringWithFormat:@" (%@)", E(root.name)];
    NSString *(^bar)(int64_t) = ^(int64_t size) { return Bar(root.size ? (double)size / root.size : 0, NO); };
    rows = [NSMutableArray new];
    for (NSArray *x in [Analysis topFolders:root value:^(Node *n, NSString *p) { return n.size; } count:20]) [rows addObject:@[E(((Node *)x[0]).fullPath), [Files format:[x[1] longLongValue]], bar([x[1] longLongValue])]];
    Table(h, [@"Największe foldery" stringByAppendingString:where], @[@"Folder", @"Rozmiar", @""], rows);
    rows = [NSMutableArray new];
    NSDictionary *types = [Analysis byType:root];
    for (NSString *t in [Analysis sortedTypes:types]) [rows addObject:@[t, [Files format:Sum(types[t])], bar(Sum(types[t]))]];
    Table(h, [@"Rodzaje plików" stringByAppendingString:where], @[@"Rodzaj", @"Rozmiar", @""], rows);
    rows = [NSMutableArray new];
    for (Node *n in [root largestFiles:15]) [rows addObject:@[E(n.fullPath), [Files format:n.size]]];
    Table(h, [@"Największe pliki" stringByAppendingString:where], @[@"Plik", @"Rozmiar"], rows);
    if (before) {
        rows = [NSMutableArray new];
        for (NSArray *x in [Analysis topFolders:root value:^(Node *n, NSString *p) { return [before growth:n path:p]; } count:10]) [rows addObject:@[E(((Node *)x[0]).fullPath), [@"+" stringByAppendingString:[Files format:[x[1] longLongValue]]], [Files format:((Node *)x[0]).size]]];
        Table(h, [NSString stringWithFormat:@"Co urosło od %@%@", Written(before.date, @"d MMMM yyyy"), where], @[@"Folder", @"Przyrost", @"Teraz"], rows);
    }
    if (root.denied > 0) [h appendFormat:@"<p>Foldery bez dostępu, niewliczone: %@</p>", [Files number:root.denied]];
    return End(h, advice);
}
@end
