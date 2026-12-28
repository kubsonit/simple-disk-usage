// Building blocks of the windows, and the cleaning and disk health windows.
#import "UI.h"
#import <UserNotifications/UserNotifications.h>

NSColor *Signal(void) { return [NSColor colorWithSRGBRed:1 green:67 / 255.0 blue:38 / 255.0 alpha:1]; }
NSColor *Track(void) { return [NSColor.labelColor colorWithAlphaComponent:0.14]; }

void OnMain(void (^block)(void)) {
    // Not the main queue: it stands still while a dialog opened from one of its blocks is on screen.
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, block);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}
void InBackground(void (^block)(void)) { dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ @autoreleasepool { block(); } }); }

NSButton *MakeButton(NSString *title, id target, SEL action) { return [NSButton buttonWithTitle:title target:target action:action]; }

NSTextField *MakeLabel(NSString *text, BOOL wraps) {
    NSTextField *l = wraps ? [NSTextField wrappingLabelWithString:text] : [NSTextField labelWithString:text];
    if (!wraps) l.lineBreakMode = NSLineBreakByTruncatingTail;
    [l setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    return l;
}

BOOL Ask(NSString *title, NSString *text, NSString *yes, BOOL dangerous) {
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = text;
    a.alertStyle = dangerous ? NSAlertStyleCritical : NSAlertStyleInformational;
    NSButton *ok = [a addButtonWithTitle:yes], *no = [a addButtonWithTitle:@"Anuluj"];
    if (dangerous) { ok.hasDestructiveAction = YES; ok.keyEquivalent = @""; no.keyEquivalent = @"\r"; }
    return [a runModal] == NSAlertFirstButtonReturn;
}

void Tell(NSString *title, NSString *text) {
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = text ?: @"";
    [a runModal];
}

void DrawBar(NSRect r, double part, NSColor *color) {
    [Track() set];
    NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
    r.size.width *= MAX(0, MIN(1, part));
    [color set];
    NSRectFill(r);
}

@implementation BarView
- (void)setPart:(double)part { _part = part; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)dirty { DrawBar(self.bounds, _part, _color ?: Signal()); }
@end

@implementation Grid {
    NSIndexSet *rightAligned;
    NSUInteger columns;
}

- (instancetype)initWithName:(NSString *)name columns:(NSArray<NSString *> *)titles widths:(NSArray<NSNumber *> *)widths right:(NSIndexSet *)right {
    self = [super init];
    rightAligned = right ?: [NSIndexSet indexSet];
    columns = titles.count;
    _table = [NSTableView new];
    _table.accessibilityLabel = name;
    _table.dataSource = self;
    _table.delegate = self;
    _table.rowHeight = 24;
    _table.usesAlternatingRowBackgroundColors = NO;
    _table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    for (NSUInteger i = 0; i < titles.count; i++) {
        NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@(i).stringValue];
        c.title = titles[i];
        c.width = widths[i].doubleValue;
        if ([rightAligned containsIndex:i]) c.headerCell.alignment = NSTextAlignmentRight;
        [_table addTableColumn:c];
    }
    _view = [NSScrollView new];
    _view.documentView = _table;
    _view.hasVerticalScroller = _view.hasHorizontalScroller = YES;
    _view.autohidesScrollers = YES;
    _view.borderType = NSBezelBorder;
    return self;
}

- (void)setRows:(NSArray<NSArray<NSString *> *> *)rows { _rows = rows; [_table reloadData]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _rows.count; }

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSInteger i = column.identifier.integerValue;
    NSString *text = _rows[row][i];
    if (i == 0 && _checked) {
        NSButton *box = [NSButton checkboxWithTitle:text target:self action:@selector(toggle:)];
        box.tag = row;
        box.state = [_checked containsIndex:row];
        box.lineBreakMode = NSLineBreakByTruncatingTail;
        box.toolTip = text;
        [box setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        return box;
    }
    NSTableCellView *cell = [t makeViewWithIdentifier:column.identifier owner:nil];
    if (!cell) {
        cell = [NSTableCellView new];
        cell.identifier = column.identifier;
        NSTextField *l = MakeLabel(@"", NO);
        l.translatesAutoresizingMaskIntoConstraints = NO;
        [cell addSubview:l];
        cell.textField = l;
        [NSLayoutConstraint activateConstraints:@[[l.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:2], [l.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-2], [l.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]]];
        if ([rightAligned containsIndex:i]) { l.alignment = NSTextAlignmentRight; l.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightRegular]; }
    }
    cell.textField.stringValue = text;
    cell.textField.toolTip = text.length > 12 ? text : nil;
    cell.textField.textColor = _colors ? _colors[row] : NSColor.labelColor;
    if (i == 0 && [text hasPrefix:@"/"]) cell.textField.lineBreakMode = NSLineBreakByTruncatingMiddle;
    return cell;
}

- (void)toggle:(NSButton *)box {
    if (box.state) [_checked addIndex:box.tag]; else [_checked removeIndex:box.tag];
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:box.tag] byExtendingSelection:NO];
    if (_checksChanged) _checksChanged();
}

- (void)tableViewSelectionDidChange:(NSNotification *)n { if (_selected) _selected(_table.selectedRow); }
@end

@implementation Dialog

- (instancetype)initWithTitle:(NSString *)title size:(NSSize)size {
    self = [super init];
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:YES];
    _window.title = title;
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    _window.contentMinSize = NSMakeSize(600, 420);
    [_window center];
    return self;
}

- (void)fillWith:(NSArray<NSView *> *)views {
    NSStackView *stack = [NSStackView stackViewWithViews:views];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 10;
    stack.edgeInsets = NSEdgeInsetsMake(14, 14, 14, 14);
    _window.contentView = stack;
    for (NSView *v in views) [v.widthAnchor constraintEqualToAnchor:stack.widthAnchor constant:-28].active = YES;
}

- (void)run { [NSApp runModalForWindow:_window]; [_window orderOut:nil]; }
- (void)close:(id)sender { [_window performClose:nil]; }
- (void)windowWillClose:(NSNotification *)n { self.closed = YES; [NSApp stopModal]; }
@end

@implementation CleanDialog {
    Node *root;
    Job *job;
    Grid *groups, *files;
    NSTextField *title, *goal;
    NSStepper *stepper;
    NSButton *clean, *close;
    NSArray<CleanGroup *> *found;
    BOOL busy;
}

enum { PreviewCount = 500 };

- (instancetype)initWithRoot:(Node *)r {
    self = [super initWithTitle:r ? [@"Zwolnij miejsce na dysku " stringByAppendingString:[Volume at:r.name].name ?: r.name] : @"Bezpieczne czyszczenie" size:NSMakeSize(1000, r ? 680 : 600)];
    root = r;
    job = [Job new];
    groups = [[Grid alloc] initWithName:@"Co wyczyścić" columns:@[@"Co", @"Rozmiar", @"Pliki", @"Ocena", @"Co się stanie"] widths:@[@260, @90, @80, @140, @380] right:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1, 2)]];
    groups.checked = [NSMutableIndexSet new];
    files = [[Grid alloc] initWithName:@"Podgląd plików" columns:@[@"Plik", @"Rozmiar", @"Zmodyfikowano"] widths:@[@670, @90, @140] right:[NSIndexSet indexSetWithIndex:1]];
    title = MakeLabel(@"", YES);
    clean = MakeButton(@"Wyczyść zaznaczone", self, @selector(clean:));
    close = MakeButton(@"Zamknij", self, @selector(close:));
    close.keyEquivalent = @"\e";
    NSView *space = [NSView new];
    [space setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *bar = [NSStackView stackViewWithViews:@[space, close, clean]];
    NSMutableArray *views = [NSMutableArray arrayWithArray:@[groups.view, title, files.view, bar]];
    if (root) {
        goal = [NSTextField textFieldWithString:@"50"];
        goal.alignment = NSTextAlignmentRight;
        goal.accessibilityLabel = @"Ile gigabajtów zwolnić";
        goal.target = self;
        goal.action = @selector(goalTyped:);
        [goal.widthAnchor constraintEqualToConstant:70].active = YES;
        stepper = [NSStepper new];
        stepper.minValue = 1;
        stepper.maxValue = 100000;
        stepper.doubleValue = 50;
        stepper.increment = 10;
        stepper.target = self;
        stepper.action = @selector(goalStepped:);
        [views insertObject:[NSStackView stackViewWithViews:@[MakeLabel(@"Ile miejsca zwolnić (GB):", NO), goal, stepper, MakeLabel(@"Program sam zaznacza tylko to, co odtworzy się samo. O reszcie decydujesz Ty.", NO)]] atIndex:0];
    }
    [self fillWith:views];
    [groups.view.heightAnchor constraintEqualToAnchor:files.view.heightAnchor multiplier:0.9].active = YES;
    __weak CleanDialog *me = self;
    groups.selected = ^(NSInteger row) { [me showFiles]; };
    groups.checksChanged = ^{ [me updateButton]; };
    OnMain(^{ [self loadGroups]; });
    return self;
}

- (int64_t)goalBytes { return MAX(1, goal.integerValue) * 1000LL * MB; }
- (void)goalStepped:(id)sender { goal.integerValue = stepper.integerValue; [self choose]; }
- (void)goalTyped:(id)sender { goal.integerValue = MAX(1, MIN(100000, goal.integerValue)); stepper.integerValue = goal.integerValue; [self choose]; }

- (void)loadGroups {
    busy = YES;
    groups.table.enabled = clean.enabled = NO;
    title.stringValue = root ? @"Szukam plików i porównuję kopie. Może to potrwać kilka minut…" : @"Szukam plików…";
    found = @[];
    [groups.checked removeAllIndexes];
    groups.rows = files.rows = @[];
    InBackground(^{
        NSArray *result = self->root ? [FreeSpace find:self->root job:self->job] : Cleaner.find;
        BOOL bin = Cleaner.binReadable;
        OnMain(^{
            if (self.closed || !result) return;
            self->busy = NO;
            self->found = result;
            NSMutableArray *rows = [NSMutableArray new];
            for (CleanGroup *g in result) {
                // Only what programs recreate by themselves is preselected.
                if (!self->root && g.level == 1 && !g.inUse) [self->groups.checked addIndex:rows.count];
                [rows addObject:@[g.name, g.size ? [Files format:g.size] : @"", g.count ? [Files number:g.count] : @"", FreeSpace.levels[g.level], g.inUse ? @"Najpierw zamknij ten program" : g.note]];
            }
            self->groups.rows = rows;
            self->groups.table.enabled = YES;
            if (self->root) [self choose];
            if (rows.count) [self->groups.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            [self showFiles];
            if (!bin) self->title.stringValue = [self->title.stringValue stringByAppendingString:@" Kosza nie widać, bo program nie ma pełnego dostępu do dysku."];
            [self updateButton];
        });
    });
}

- (void)choose {
    if (busy) return;
    [groups.checked removeAllIndexes];
    for (CleanGroup *g in [FreeSpace choose:found goal:self.goalBytes]) [groups.checked addIndex:[found indexOfObjectIdenticalTo:g]];
    NSIndexSet *selected = groups.table.selectedRowIndexes;
    [groups.table reloadData];
    [groups.table selectRowIndexes:selected byExtendingSelection:NO];
    [self updateButton];
}

- (NSArray<CleanGroup *> *)chosen { return [found objectsAtIndexes:groups.checked]; }

- (void)updateButton {
    int64_t sum = 0;
    for (CleanGroup *g in self.chosen) sum += g.size;
    clean.enabled = !busy && groups.checked.count > 0;
    clean.title = [NSString stringWithFormat:@"Wyczyść zaznaczone (%@%@)", [Files format:sum], root ? [NSString stringWithFormat:@" z %ld GB", (long)goal.integerValue] : @""];
}

- (void)showFiles {
    NSInteger i = groups.table.selectedRow;
    if (i < 0 || i >= (NSInteger)found.count) { files.rows = @[]; title.stringValue = found.count ? @"Zaznacz pozycję, aby zobaczyć jej pliki." : @"Nie ma nic do wyczyszczenia."; return; }
    CleanGroup *g = found[i];
    if (g.action || g.url) { files.rows = @[]; title.stringValue = [NSString stringWithFormat:@"%@: robi to %@. %@", g.name, g.url ? @"Steam" : @"narzędzie macOS", g.note]; return; }
    title.stringValue = [NSString stringWithFormat:@"%@: %@%@", g.name, g.note, g.count > PreviewCount ? [NSString stringWithFormat:@" Poniżej %d największych z %@ plików.", PreviewCount, [Files number:g.count]] : @""];
    NSMutableArray *rows = [NSMutableArray new];
    for (Node *n in [Analysis largest:g.files count:PreviewCount]) [rows addObject:@[n.fullPath, [Files format:n.size], [Files date:n.modified]]];
    files.rows = rows;
}

- (void)clean:(id)sender {
    NSArray<CleanGroup *> *chosen = self.chosen;
    int64_t sum = 0;
    NSMutableArray *names = [NSMutableArray new];
    for (CleanGroup *g in chosen) { sum += g.size; if (names.count < 15) [names addObject:[NSString stringWithFormat:@"• %@: %@", g.name, g.note]]; }
    if (chosen.count > 15) [names addObject:[NSString stringWithFormat:@"… i jeszcze %d", (int)chosen.count - 15]];
    if (!Ask([NSString stringWithFormat:@"Usunąć trwale %@?", [Files format:sum]], [names componentsJoinedByString:@"\n"], @"Usuń trwale", YES)) return;
    busy = YES;
    groups.table.enabled = clean.enabled = close.enabled = NO;
    [self.window standardWindowButton:NSWindowCloseButton].enabled = NO;
    title.stringValue = @"Usuwanie…";
    InBackground(^{
        int skipped = 0;
        int64_t freed = 0;
        NSMutableString *outside = [NSMutableString new], *problems = [NSMutableString new];
        for (CleanGroup *g in chosen) {
            if (g.action) {
                NSString *error = [g.action run];
                if (error.length) [problems appendFormat:@"\n%@: %@", g.name, error]; else if (!error) [outside appendFormat:@"\n• %@", g.name];
            } else if (g.url) {
                OnMain(^{ [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:g.url]]; });
                [outside appendFormat:@"\n• %@", g.name];
            } else {
                int64_t one = [Cleaner clean:g skipped:&skipped];
                [Visit log:g.level == 4 ? @"Usunięte stare pliki" : g.name bytes:one];
                freed += one;
            }
        }
        OnMain(^{
            self->_changed = YES;
            self->close.enabled = YES;
            [self.window standardWindowButton:NSWindowCloseButton].enabled = YES;
            Tell([NSString stringWithFormat:@"Zwolniono %@.", [Files format:freed]], [NSString stringWithFormat:@"%@%@%@",
                skipped ? [NSString stringWithFormat:@"Pominięto pliki w użyciu, zmienione lub bez dostępu: %@.", [Files number:skipped]] : @"", outside.length ? [@"\n\nTe zadania liczą się osobno:" stringByAppendingString:outside] : @"", problems]);
            [self loadGroups];
        });
    });
}

- (BOOL)windowShouldClose:(NSWindow *)w { return close.enabled; }
- (void)windowWillClose:(NSNotification *)n { job.cancel = YES; [super windowWillClose:n]; }
@end

@implementation HealthDialog {
    Grid *list, *past;
    NSTextField *title, *note;
    NSButton *watch;
    NSArray<Disk *> *disks;
}

static NSString *Unit(NSNumber *value, NSString *unit) { return value ? [[Files number:value.longLongValue] stringByAppendingString:unit] : @""; }

- (instancetype)init {
    self = [super initWithTitle:@"Stan dysków (SMART)" size:NSMakeSize(1080, 520)];
    list = [[Grid alloc] initWithName:@"Dyski" columns:@[@"Dysk", @"Woluminy", @"Typ", @"Rozmiar", @"Stan", @"Temperatura", @"Czas pracy", @"Żywotność SSD", @"Zapisano", @"Uwagi"] widths:@[@170, @110, @75, @65, @75, @85, @80, @95, @70, @110] right:nil];
    past = [[Grid alloc] initWithName:@"Historia zaznaczonego dysku" columns:@[@"Data", @"Temperatura", @"Czas pracy", @"Żywotność SSD", @"Zapisano", @"Błędy"] widths:@[@120, @100, @100, @110, @100, @500] right:nil];
    title = MakeLabel(@"Historia", NO);
    title.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    note = MakeLabel(@"Odczytywanie…", YES);
    watch = [NSButton checkboxWithTitle:@"Ostrzegaj w tle o błędach dysku i kończącym się miejscu (raz dziennie i po zalogowaniu)" target:self action:@selector(watchChanged:)];
    watch.enabled = NO;
    NSButton *close = MakeButton(@"Zamknij", self, @selector(close:));
    close.keyEquivalent = @"\e";
    NSView *space = [NSView new];
    [space setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self fillWith:@[list.view, title, past.view, watch, note, [NSStackView stackViewWithViews:@[space, close]]]];
    [list.view.heightAnchor constraintEqualToAnchor:past.view.heightAnchor].active = YES;
    __weak HealthDialog *me = self;
    list.selected = ^(NSInteger row) { [me showHistory:row]; };
    InBackground(^{ // a sleeping disk needs seconds to spin up
        NSArray *found = Monitor.readDisks;
        OnMain(^{ if (!self.closed) [self show:found]; });
    });
    return self;
}

- (void)show:(NSArray<Disk *> *)found {
    disks = found;
    NSMutableArray *rows = [NSMutableArray new], *colors = [NSMutableArray new];
    for (Disk *d in disks) {
        [rows addObject:@[d.model, d.volumeNames, [NSString stringWithFormat:@"%@%@", d.bus, d.ssd ? @" SSD" : @""], [Files format:d.size], d.healthText, Unit(d.temperature, @" °C"), Unit(d.hours, @" h"), Unit(d.lifeLeft, @"%"), d.written ? [Files format:d.written.longLongValue] : @"", [d.notes componentsJoinedByString:@"; "]]];
        [colors addObject:d.health == HealthBad ? NSColor.systemRedColor : d.health == HealthWarning ? NSColor.systemOrangeColor : NSColor.labelColor];
    }
    list.colors = colors;
    list.rows = rows;
    if (rows.count) [list.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    note.stringValue = @"„Dobry” znaczy, że dysk nie zgłasza problemów. Nie wyklucza to nagłej awarii. Dyski na USB zwykle nie podają na Macu swojego stanu.";
    watch.state = Monitor.enabled;
    // The check needs a program that stays in place.
    watch.enabled = Monitor.enabled || Release.isInstalled;
    if (!watch.enabled) watch.title = [watch.title stringByAppendingString:@": tylko w zainstalowanym programie"];
}

- (void)showHistory:(NSInteger)row {
    if (row < 0) { past.rows = @[]; return; }
    Disk *d = disks[row];
    title.stringValue = [@"Historia: " stringByAppendingString:d.model];
    NSMutableArray *rows = [NSMutableArray new];
    for (NSDictionary *r in [SmartHistory of:d].reverseObjectEnumerator) {
        NSMutableArray *errors = [NSMutableArray new];
        for (NSString *name in r[@"errors"]) if ([r[@"errors"][name] longLongValue] > 0) [errors addObject:[NSString stringWithFormat:@"%@: %@", name.lowercaseString, r[@"errors"][name]]];
        [rows addObject:@[[Store words:[Store parse:r[@"date"]]], Unit(r[@"temperature"], @" °C"), Unit(r[@"hours"], @" h"), Unit(r[@"lifeLeft"], @"%"), r[@"written"] ? [Files format:[r[@"written"] longLongValue]] : @"", [errors componentsJoinedByString:@", "]]];
    }
    past.rows = rows;
}

- (void)watchChanged:(id)sender {
    BOOL on = watch.state;
    if ([Monitor enable:on]) {
        if (on) [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound completionHandler:^(BOOL granted, NSError *e) {
            if (!granted) OnMain(^{ Tell(@"Powiadomienia są wyłączone", @"Włącz je w Ustawieniach systemowych, w sekcji Powiadomienia, bo inaczej ostrzeżenia się nie pokażą."); });
        }];
        return;
    }
    watch.state = !on;
    Tell(@"Nie udało się zmienić ustawienia.", @"macOS nie pozwolił dodać zadania w tle.");
}
@end
