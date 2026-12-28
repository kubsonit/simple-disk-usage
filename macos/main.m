// Simple Disk Usage for macOS: shows what takes up space on a disk. Build with build.sh.
#import "UI.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <sys/resource.h>

NSString *const AppName = @"Simple Disk Usage";
NSString *AppVersion(void) { return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0"; }

typedef NS_ENUM(NSInteger, View) { ViewFolders, ViewGrowth, ViewLargest, ViewOld, ViewDuplicates, ViewTypes, ViewMap }; // same order as the list in the window
enum { ListCount = 500 };

@interface KeyTable : NSTableView
@property (copy) BOOL (^key)(NSEvent *event);
@end
@implementation KeyTable
- (void)keyDown:(NSEvent *)event { if (!self.key || !self.key(event)) [super keyDown:event]; }
- (NSMenu *)menuForEvent:(NSEvent *)event {
    // A right click selects the row under the mouse, as in Finder.
    NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (row < 0) return nil;
    if (![self isRowSelected:row]) [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    return self.menu;
}
@end

@interface DiskCell : NSTableCellView
@property NSTextField *space;
@property BarView *bar;
@end
@implementation DiskCell
@end

@interface App : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSMenuItemValidation>
@end

@implementation App {
    NSWindow *window;
    NSTableView *drives;
    NSArray<Volume *> *volumes;
    KeyTable *list;
    NSScrollView *listScroll;
    Treemap *map;
    NSPathControl *path;
    NSMutableArray *pathTargets; // a Node to open or a folder name to scan
    NSTextField *hint, *status;
    NSPopUpButton *views;
    NSButton *up, *copy, *rescan, *pick, *freeUp, *cleaning, *health, *service, *update, *access, *what, *show, *trash;
    NSMenu *serviceMenu;
    NSTimer *progress;
    Release *available; // a newer version, or nil

    Node *folder; // the open folder, nil before the first scan
    Node *tree; // keeps the whole scan alive
    NSArray<Node *> *rows;
    Job *job; // not nil while something slow is running
    NSString *jobText;
    BOOL busy, warnedAboutAccess;
    Scanner *lastScan;
    Snapshot *before; // an earlier scan of the same disk, or nil
    int64_t outside; // used space of the disk that the scan does not show
    NSString *typeFilter; // the opened file type in the Types view
    NSArray<NSArray<Node *> *> *duplicates;
    Node *duplicatesFolder;
    NSHashTable<Node *> *shaded; // every second group of duplicates
}

#pragma mark Window

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    [self makeMainMenu];
    rows = @[];
    shaded = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    pathTargets = [NSMutableArray new];

    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1100, 680) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:YES];
    window.title = AppName;
    window.delegate = self;
    window.contentMinSize = NSMakeSize(860, 480);
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    [window center];
    window.frameAutosaveName = @"Main";

    drives = [NSTableView new];
    drives.accessibilityLabel = @"Dyski";
    drives.headerView = nil;
    drives.rowHeight = 64;
    drives.style = NSTableViewStyleInset;
    drives.backgroundColor = NSColor.clearColor;
    [drives addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"disk"]];
    drives.dataSource = self;
    drives.delegate = self;
    drives.target = self;
    drives.action = @selector(driveClicked:);
    NSScrollView *driveScroll = [NSScrollView new];
    driveScroll.documentView = drives;
    driveScroll.drawsBackground = NO;
    driveScroll.hasVerticalScroller = driveScroll.autohidesScrollers = YES;

    access = MakeButton(@"Daj pełny dostęp do dysku…", self, @selector(giveAccess:));
    access.bezelColor = Signal();
    pick = MakeButton(@"Wybierz folder…", self, @selector(pickFolder:));
    freeUp = MakeButton(@"Zwolnij miejsce…", self, @selector(freeUpSpace:));
    cleaning = MakeButton(@"Czyszczenie…", self, @selector(openCleaning:));
    health = MakeButton(@"Stan dysków…", self, @selector(openHealth:));
    service = MakeButton(@"Serwis ▾", self, @selector(openService:));
    update = MakeButton(@"Sprawdź aktualizacje", self, @selector(updateClicked:));
    NSStackView *tools = [NSStackView stackViewWithViews:@[access, pick, freeUp, cleaning, health, service, update]];
    tools.orientation = NSUserInterfaceLayoutOrientationVertical;
    tools.spacing = 6;
    for (NSView *b in tools.views) [b.widthAnchor constraintEqualToAnchor:tools.widthAnchor].active = YES;
    serviceMenu = [NSMenu new];
    serviceMenu.autoenablesItems = NO;
    for (NSArray *i in @[@[@"Przyjęcie komputera", @"startVisit:"], @[@"Wydanie komputera…", @"finishVisit:"], @[@"", @""], @[@"Raport o dysku…", @"makeReport:"], @[@"Kontrola przed wymianą dysku lub Maca", @"checkReplacement:"]]) {
        if (![i[0] length]) { [serviceMenu addItem:NSMenuItem.separatorItem]; continue; }
        [serviceMenu addItemWithTitle:i[0] action:NSSelectorFromString(i[1]) keyEquivalent:@""].target = self;
    }

    NSVisualEffectView *left = [NSVisualEffectView new];
    left.material = NSVisualEffectMaterialSidebar;
    for (NSView *v in @[driveScroll, tools]) { v.translatesAutoresizingMaskIntoConstraints = NO; [left addSubview:v]; }

    up = MakeButton(@"W górę", self, @selector(goUp:));
    path = [NSPathControl new];
    path.pathStyle = NSPathStyleStandard;
    path.accessibilityLabel = @"Ścieżka";
    path.target = self;
    path.action = @selector(pathClicked:);
    [path setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [path setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    copy = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"doc.on.doc" accessibilityDescription:@"Kopiuj ścieżkę"] target:self action:@selector(copyFolder:)];
    copy.bordered = NO;
    copy.toolTip = @"Kopiuj ścieżkę";
    views = [NSPopUpButton new];
    [views addItemsWithTitles:@[@"Foldery", @"Co urosło", @"Największe pliki", @"Stare duże pliki", @"Duplikaty", @"Rodzaje plików", @"Mapa"]];
    views.accessibilityLabel = @"Widok";
    views.target = self;
    views.action = @selector(viewChanged:);
    rescan = MakeButton(@"Skanuj", self, @selector(rescanOrStop:));
    NSStackView *top = [NSStackView stackViewWithViews:@[up, path, copy, views, rescan]];

    status = MakeLabel(@"", NO);
    status.textColor = NSColor.secondaryLabelColor;
    [status setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    what = MakeButton(@"Co to jest?", self, @selector(explain:));
    show = MakeButton(@"Pokaż w Finderze", self, @selector(showInFinder:));
    trash = MakeButton(@"Przenieś do Kosza", self, @selector(moveToTrash:));
    NSStackView *bottom = [NSStackView stackViewWithViews:@[status, what, show, trash]];

    list = [KeyTable new];
    list.accessibilityLabel = @"Zawartość folderu";
    list.allowsMultipleSelection = YES;
    list.rowHeight = 28;
    list.style = NSTableViewStyleFullWidth;
    list.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    NSArray *columns = @[@[@"name", @"Nazwa", @280], @[@"size", @"Rozmiar", @84], @[@"part", @"Udział", @160], @[@"files", @"Pliki", @84], @[@"date", @"Zmodyfikowano", @140], @[@"growth", @"Zmiana", @90]];
    for (NSArray *c in columns) {
        NSTableColumn *t = [[NSTableColumn alloc] initWithIdentifier:c[0]];
        t.title = c[1];
        t.width = [c[2] doubleValue];
        t.minWidth = 60;
        if ([@[@"size", @"files", @"growth"] containsObject:c[0]]) t.headerCell.alignment = NSTextAlignmentRight;
        [list addTableColumn:t];
    }
    [list tableColumnWithIdentifier:@"growth"].hidden = YES;
    list.dataSource = self;
    list.delegate = self;
    list.target = self;
    list.doubleAction = @selector(openSelected:);
    list.menu = [self makeItemMenu];
    __weak App *me = self;
    list.key = ^BOOL(NSEvent *e) { return [me handleKey:e]; };
    listScroll = [NSScrollView new];
    listScroll.documentView = list;
    listScroll.hasVerticalScroller = YES;
    listScroll.hidden = YES;
    map = [[Treemap alloc] initWithFrame:NSZeroRect];
    map.menu = [self makeItemMenu];
    map.hidden = YES;
    map.selectionChanged = ^{ [me updateButtons]; };
    map.opened = ^{ [me openSelected:nil]; };
    hint = MakeLabel(@"Kliknij dysk po lewej, aby sprawdzić, co zajmuje miejsce.", YES);
    hint.alignment = NSTextAlignmentCenter;
    hint.font = [NSFont systemFontOfSize:16];
    hint.textColor = NSColor.secondaryLabelColor;

    NSView *content = window.contentView;
    NSBox *line1 = [NSBox new], *line2 = [NSBox new];
    line1.boxType = line2.boxType = NSBoxSeparator;
    for (NSView *v in @[left, top, bottom, listScroll, map, hint, line1, line2]) { v.translatesAutoresizingMaskIntoConstraints = NO; [content addSubview:v]; }
    NSMutableArray *rules = [NSMutableArray arrayWithArray:@[
        [left.leadingAnchor constraintEqualToAnchor:content.leadingAnchor], [left.topAnchor constraintEqualToAnchor:content.topAnchor], [left.bottomAnchor constraintEqualToAnchor:content.bottomAnchor], [left.widthAnchor constraintEqualToConstant:250],
        [driveScroll.topAnchor constraintEqualToAnchor:left.topAnchor constant:8], [driveScroll.leadingAnchor constraintEqualToAnchor:left.leadingAnchor], [driveScroll.trailingAnchor constraintEqualToAnchor:left.trailingAnchor], [driveScroll.bottomAnchor constraintEqualToAnchor:tools.topAnchor constant:-8],
        [tools.leadingAnchor constraintEqualToAnchor:left.leadingAnchor constant:14], [tools.trailingAnchor constraintEqualToAnchor:left.trailingAnchor constant:-14], [tools.bottomAnchor constraintEqualToAnchor:left.bottomAnchor constant:-14],
        [top.topAnchor constraintEqualToAnchor:content.topAnchor constant:10], [bottom.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-10],
        [line1.topAnchor constraintEqualToAnchor:top.bottomAnchor constant:9], [line2.bottomAnchor constraintEqualToAnchor:bottom.topAnchor constant:-9],
        [hint.centerYAnchor constraintEqualToAnchor:content.centerYAnchor], [hint.leadingAnchor constraintEqualToAnchor:left.trailingAnchor constant:40], [hint.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-40]]];
    for (NSView *v in @[top, bottom]) { [rules addObject:[v.leadingAnchor constraintEqualToAnchor:left.trailingAnchor constant:12]]; [rules addObject:[v.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12]]; }
    for (NSView *v in @[line1, line2, listScroll, map]) { [rules addObject:[v.leadingAnchor constraintEqualToAnchor:left.trailingAnchor]]; [rules addObject:[v.trailingAnchor constraintEqualToAnchor:content.trailingAnchor]]; }
    for (NSView *v in @[listScroll, map]) { [rules addObject:[v.topAnchor constraintEqualToAnchor:line1.bottomAnchor]]; [rules addObject:[v.bottomAnchor constraintEqualToAnchor:line2.topAnchor]]; }
    [NSLayoutConstraint activateConstraints:rules];

    NSNotificationCenter *disks = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSNotificationName name in @[NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification]) [disks addObserver:self selector:@selector(loadDrives) name:name object:nil];
    [self loadDrives];
    [self updateButtons];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self checkForUpdate:NO];
    [NSTimer scheduledTimerWithTimeInterval:3600 repeats:YES block:^(NSTimer *t) { [me checkForUpdate:NO]; }];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a { return YES; }
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)a { return YES; }
- (void)applicationDidBecomeActive:(NSNotification *)n { access.hidden = Files.hasFullDiskAccess; }

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a {
    // Moving leaves the original alone until the end, so stopping is safe, but the unfinished copy has to be removed.
    if (!job) return NSTerminateNow;
    if (!Ask(@"Przerwać i zakończyć?", jobText, @"Zakończ", YES)) return NSTerminateCancel;
    job.cancel = YES;
    __block NSTimer *wait = [NSTimer timerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) { if (!self->job) { [wait invalidate]; [NSApp replyToApplicationShouldTerminate:YES]; } }];
    [NSRunLoop.mainRunLoop addTimer:wait forMode:NSRunLoopCommonModes];
    return NSTerminateLater;
}

- (BOOL)windowShouldClose:(NSWindow *)w { [NSApp terminate:nil]; return NO; }

- (void)windowDidResize:(NSNotification *)n { [self fitColumns]; }

// The name takes what the other columns leave.
- (void)fitColumns {
    CGFloat others = 0;
    for (NSTableColumn *c in list.tableColumns) if (!c.hidden) others += list.intercellSpacing.width + ([c.identifier isEqual:@"name"] ? 0 : c.width);
    [list tableColumnWithIdentifier:@"name"].width = MAX(200, listScroll.contentSize.width - others);
}

- (void)makeMainMenu {
    NSMenu *bar = [NSMenu new];
    NSMenu *(^add)(NSString *) = ^(NSString *title) { NSMenuItem *i = [bar addItemWithTitle:title action:nil keyEquivalent:@""]; i.submenu = [[NSMenu alloc] initWithTitle:title]; return i.submenu; };
    NSMenuItem *(^item)(NSMenu *, NSString *, SEL, NSString *, NSEventModifierFlags) = ^(NSMenu *m, NSString *title, SEL action, NSString *key, NSEventModifierFlags flags) {
        NSMenuItem *i = [m addItemWithTitle:title action:action keyEquivalent:key];
        i.keyEquivalentModifierMask = flags;
        return i;
    };
    const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
    NSString *back = @"\b", *arrow = [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey];
    NSMenu *app = add(AppName);
    item(app, [@"O programie " stringByAppendingString:AppName], @selector(orderFrontStandardAboutPanel:), @"", 0);
    item(app, @"Sprawdź aktualizacje", @selector(updateClicked:), @"", 0);
    [app addItem:NSMenuItem.separatorItem];
    item(app, [@"Ukryj " stringByAppendingString:AppName], @selector(hide:), @"h", cmd);
    item(app, @"Zakończ", @selector(terminate:), @"q", cmd);
    NSMenu *file = add(@"Plik");
    item(file, @"Wybierz folder…", @selector(pickFolder:), @"o", cmd);
    item(file, @"Skanuj ponownie", @selector(rescanOrStop:), @"r", cmd);
    [file addItem:NSMenuItem.separatorItem];
    item(file, @"Folder wyżej", @selector(goUp:), arrow, cmd);
    item(file, @"Co to jest?", @selector(explain:), @"i", cmd);
    item(file, @"Pokaż w Finderze", @selector(showInFinder:), @"r", cmd | NSEventModifierFlagShift);
    item(file, @"Przenieś na inny dysk…", @selector(moveSelected:), @"", 0);
    [file addItem:NSMenuItem.separatorItem];
    item(file, @"Przenieś do Kosza", @selector(moveToTrash:), back, cmd);
    item(file, @"Usuń trwale…", @selector(deleteForever:), back, cmd | NSEventModifierFlagOption);
    NSMenu *tools = add(@"Narzędzia");
    item(tools, @"Zwolnij miejsce…", @selector(freeUpSpace:), @"", 0);
    item(tools, @"Czyszczenie…", @selector(openCleaning:), @"", 0);
    item(tools, @"Stan dysków…", @selector(openHealth:), @"", 0);
    [tools addItem:NSMenuItem.separatorItem];
    item(tools, @"Przyjęcie komputera", @selector(startVisit:), @"", 0);
    item(tools, @"Wydanie komputera…", @selector(finishVisit:), @"", 0);
    item(tools, @"Raport o dysku…", @selector(makeReport:), @"", 0);
    item(tools, @"Kontrola przed wymianą dysku lub Maca", @selector(checkReplacement:), @"", 0);
    NSMenu *edit = add(@"Edycja");
    item(edit, @"Wytnij", @selector(cut:), @"x", cmd);
    item(edit, @"Kopiuj", @selector(copy:), @"c", cmd);
    item(edit, @"Wklej", @selector(paste:), @"v", cmd);
    item(edit, @"Zaznacz wszystko", @selector(selectAll:), @"a", cmd);
    NSMenu *win = add(@"Okno");
    item(win, @"Zminimalizuj", @selector(performMiniaturize:), @"m", cmd);
    item(win, @"Zamknij", @selector(performClose:), @"w", cmd);
    NSApp.mainMenu = bar;
    NSApp.windowsMenu = win;
}

- (NSMenu *)makeItemMenu {
    NSMenu *m = [NSMenu new];
    for (NSArray *i in @[@[@"Co to jest?", @"explain:"], @[@"Pokaż w Finderze", @"showInFinder:"], @[@"Kopiuj ścieżkę", @"copy:"], @[@"", @""], @[@"Przenieś na inny dysk…", @"moveSelected:"], @[@"Przenieś do Kosza", @"moveToTrash:"], @[@"Usuń trwale…", @"deleteForever:"]]) {
        if (![i[0] length]) [m addItem:NSMenuItem.separatorItem];
        else [m addItemWithTitle:i[0] action:NSSelectorFromString(i[1]) keyEquivalent:@""].target = self;
    }
    return m;
}

- (BOOL)validateMenuItem:(NSMenuItem *)i {
    SEL a = i.action;
    if (a == @selector(explain:) || a == @selector(moveSelected:)) return self.selection.count == 1;
    if (a == @selector(showInFinder:) || a == @selector(moveToTrash:) || a == @selector(deleteForever:) || a == @selector(copy:)) return self.selection.count > 0;
    if (a == @selector(goUp:)) return up.enabled;
    if (a == @selector(rescanOrStop:)) return rescan.enabled;
    if (a == @selector(pickFolder:) || a == @selector(updateClicked:) || a == @selector(openCleaning:) || a == @selector(openHealth:) || a == @selector(startVisit:)) return !busy;
    if (a == @selector(finishVisit:)) return !busy && Visit.current.started;
    if (a == @selector(makeReport:) || a == @selector(checkReplacement:)) return self.ready;
    if (a == @selector(freeUpSpace:)) return freeUp.enabled;
    return YES;
}

#pragma mark Disks

- (void)loadDrives {
    NSInteger row = drives.selectedRow;
    NSString *selected = row >= 0 && row < (NSInteger)volumes.count ? volumes[row].path : nil;
    volumes = Volume.all;
    [drives reloadData];
    for (NSUInteger i = 0; i < volumes.count; i++) if ([volumes[i].path isEqual:selected]) [drives selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
    access.hidden = Files.hasFullDiskAccess;
}

- (void)driveClicked:(id)sender {
    NSInteger i = drives.clickedRow;
    if (i >= 0 && i < (NSInteger)volumes.count) [self startScan:volumes[i].path];
}

- (NSView *)diskCell:(NSInteger)row {
    DiskCell *c = [drives makeViewWithIdentifier:@"disk" owner:nil];
    if (!c) {
        c = [DiskCell new];
        c.identifier = @"disk";
        NSTextField *name = MakeLabel(@"", NO), *space = MakeLabel(@"", NO);
        name.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
        space.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
        BarView *bar = [BarView new];
        c.textField = name;
        c.space = space;
        c.bar = bar;
        for (NSView *v in @[name, bar, space]) {
            v.translatesAutoresizingMaskIntoConstraints = NO;
            [c addSubview:v];
            [v.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:4].active = YES;
            [v.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-4].active = YES;
        }
        [NSLayoutConstraint activateConstraints:@[[name.topAnchor constraintEqualToAnchor:c.topAnchor constant:7], [bar.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:4], [bar.heightAnchor constraintEqualToConstant:6], [space.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:4]]];
    }
    Volume *v = volumes[row];
    c.textField.stringValue = v.name;
    c.space.stringValue = [NSString stringWithFormat:@"%@ wolne z %@", [Files format:v.available], [Files format:v.total]];
    double used = (double)v.taken / v.total;
    c.bar.color = used > 0.9 ? Signal() : NSColor.secondaryLabelColor;
    c.bar.part = used;
    return c;
}

- (void)giveAccess:(id)sender {
    if (!Ask(@"Pełny dostęp do dysku", @"Bez niego macOS ukrywa część folderów i pyta osobno o Biurko, Dokumenty czy Pobrane, a Kosza nie widać.\n\nW Ustawieniach systemowych włącz „Simple Disk Usage” na liście. Jeśli go tam nie ma, dodaj go przyciskiem +. Potem uruchom program ponownie.", @"Otwórz ustawienia", NO)) return;
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"]];
}

#pragma mark Scanning

// Runs the work in the background. The result is nil when it was stopped.
- (void)run:(Job *)j text:(NSString *)text work:(id (^)(void))work done:(void (^)(id result))done {
    job = j;
    jobText = text;
    hint.stringValue = text;
    [self setBusy:YES];
    progress = [NSTimer timerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) {
        int64_t files = j->files, bytes = j->bytes;
        self->hint.stringValue = bytes || files ? [NSString stringWithFormat:@"%@\n\n%@%@", text, [Files format:bytes], files ? [@", plików: " stringByAppendingString:[Files number:files]] : @""] : text;
    }];
    [NSRunLoop.mainRunLoop addTimer:progress forMode:NSRunLoopCommonModes];
    InBackground(^{
        id result = work();
        OnMain(^{
            [self->progress invalidate];
            self->job = nil;
            self->hint.stringValue = @"Zatrzymano. Kliknij dysk po lewej, aby zacząć od nowa.";
            [self setBusy:NO];
            done(j.cancel ? nil : result);
        });
    });
}

- (void)startScan:(NSString *)target {
    if (busy) return;
    if (!warnedAboutAccess && !Files.hasFullDiskAccess && [target isEqual:@"/"]) {
        warnedAboutAccess = YES;
        NSAlert *a = [NSAlert new];
        a.messageText = @"Program nie ma pełnego dostępu do dysku";
        a.informativeText = @"Skanowanie zadziała, ale macOS może pytać o kolejne foldery, a części miejsca nie będzie widać.";
        [a addButtonWithTitle:@"Skanuj mimo to"];
        [a addButtonWithTitle:@"Daj dostęp…"];
        if ([a runModal] == NSAlertSecondButtonReturn) { [self giveAccess:nil]; return; }
    }
    Scanner *s = [Scanner new];
    Volume *volume = [Volume at:target];
    __block Snapshot *earlier = nil;
    // A stopped scan has wrong totals, so the previous result stays.
    NSString *text = [@"Skanowanie: " stringByAppendingString:volume.name ?: target];
    if (!Files.hasFullDiskAccess) text = [text stringByAppendingString:@"\nJeśli macOS zapyta o dostęp do folderu, odpowiedz. Skan na to czeka."];
    [self run:s text:text work:^id {
        Node *t = [s scan:target];
        if (s.cancel || !volume) return t; // only whole disks are compared
        earlier = [Snapshot loadBefore:volume.key day:[Store today:0]];
        [Snapshot save:t key:volume.key day:[Store today:0]];
        return t;
    } done:^(Node *t) {
        [self loadDrives];
        if (!t) return;
        self->before = earlier;
        self->lastScan = s;
        self->duplicates = nil;
        self->typeFilter = nil;
        Volume *now = [Volume at:target];
        self->outside = now ? now.taken - t.size : 0;
        [self->list tableColumnWithIdentifier:@"growth"].hidden = earlier == nil;
        self->tree = t;
        [self open:t select:nil];
    }];
}

- (void)rescanOrStop:(id)sender {
    if (job) { job.cancel = YES; return; }
    if (folder) [self startScan:tree.name];
    else if (drives.selectedRow >= 0) [self startScan:volumes[drives.selectedRow].path]; // for the keyboard: the list only selects
}

- (void)pickFolder:(id)sender {
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.canChooseDirectories = YES;
    p.canChooseFiles = NO;
    p.message = @"Wybierz folder do sprawdzenia";
    p.prompt = @"Skanuj";
    if ([p runModal] != NSModalResponseOK) return;
    [drives deselectAll:nil];
    [self startScan:[Files realPath:p.URL.path]];
}

- (BOOL)ready { return folder && !busy; }
- (View)mode { return views.indexOfSelectedItem; }

- (void)setBusy:(BOOL)value {
    busy = value;
    listScroll.hidden = !self.ready || self.mode == ViewMap;
    map.hidden = !self.ready || self.mode != ViewMap;
    hint.hidden = self.ready;
    path.alphaValue = busy ? 0 : 1; // it belongs to the previous result
    for (NSControl *c in @[path, update, service, health, drives, pick, cleaning, views]) c.enabled = !busy;
    rescan.title = job ? @"Zatrzymaj" : folder ? @"Skanuj ponownie" : @"Skanuj";
    [self updateButtons];
}

#pragma mark Folder view

- (void)open:(Node *)target select:(Node *)select {
    folder = target;
    if (self.mode == ViewDuplicates && (!duplicates || duplicatesFolder != target)) { [self findDuplicates]; return; }
    rows = [self makeRows];
    [list tableColumnWithIdentifier:@"date"].title = self.mode == ViewOld ? @"Ostatnio używany" : @"Zmodyfikowano";
    [list deselectAll:nil];
    [list reloadData];
    [self fitColumns];
    [self showPath];
    [map showFolder:self.mode == ViewMap ? target : nil];
    [self setBusy:NO];
    NSUInteger i = select ? [rows indexOfObjectIdenticalTo:select] : NSNotFound;
    if (i != NSNotFound) [list selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
    if (rows.count) [list scrollRowToVisible:i == NSNotFound ? 0 : i];
    [window makeFirstResponder:self.mode == ViewMap ? map : list];
    [self showTotals];
}

// Every part of the path is a link to that folder.
- (void)showPath {
    [pathTargets removeAllObjects];
    NSMutableArray<NSPathControlItem *> *items = [NSMutableArray new];
    void (^add)(NSString *, id) = ^(NSString *title, id target) {
        NSPathControlItem *i = [NSPathControlItem new];
        i.title = title;
        [items addObject:i];
        [self->pathTargets addObject:target];
    };
    // Above the scanned folder there is nothing to show yet, so those parts start a scan.
    NSString *root = tree.name, *top = [Volume rootOf:root];
    NSString *(^disk)(NSString *) = ^(NSString *p) { return [Volume at:p].name ?: p.lastPathComponent; };
    if (![root isEqual:top]) {
        add(disk(top), top);
        NSString *at = top;
        NSArray *rest = [[root substringFromIndex:top.length] componentsSeparatedByString:@"/"];
        for (NSString *part in rest) {
            if (!part.length) continue;
            at = [Node join:at with:part];
            add(part, [at isEqual:root] ? (id)tree : at);
        }
    } else add(disk(root), tree);
    NSMutableArray *below = [NSMutableArray new];
    for (Node *n = folder; n.parent; n = n.parent) [below insertObject:n atIndex:0];
    for (Node *n in below) add(n.name, n);
    if (typeFilter) add(typeFilter, NSNull.null);
    path.pathItems = items;
    path.toolTip = folder.fullPath;
}

- (void)pathClicked:(id)sender {
    NSPathControlItem *clicked = path.clickedPathItem;
    NSUInteger i = clicked ? [path.pathItems indexOfObject:clicked] : NSNotFound;
    if (!self.ready || i == NSNotFound || i >= pathTargets.count) return;
    id target = pathTargets[i];
    if ([target isKindOfClass:NSString.class]) { [drives deselectAll:nil]; [self startScan:target]; return; }
    if (![target isKindOfClass:Node.class]) return;
    typeFilter = nil;
    Node *from = folder;
    while (from && from.parent != target) from = from.parent;
    [self open:target select:from]; // selects the folder we came from
}

- (void)copyText:(NSString *)text {
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
    status.stringValue = [@"Skopiowano: " stringByAppendingString:text];
}
- (void)copyFolder:(id)sender { if (folder) [self copyText:folder.fullPath]; }
- (void)copy:(id)sender {
    NSArray *s = [self.selection valueForKey:@"fullPath"];
    if (s.count) [self copyText:[s componentsJoinedByString:@"\n"]];
}

- (void)viewChanged:(id)sender { typeFilter = nil; if (self.ready) [self open:folder select:nil]; }

- (NSArray<Node *> *)makeRows {
    switch (self.mode) {
        case ViewGrowth: {
            if (!before) return @[];
            NSMutableArray *folders = [NSMutableArray new];
            for (Node *n in folder.children) if (n.isFolder) [folders addObject:n];
            return [folders sortedArrayUsingComparator:^(Node *a, Node *b) { return [@([self growth:b]) compare:@([self growth:a])]; }];
        }
        case ViewLargest: return [folder largestFiles:ListCount];
        case ViewOld: return [Analysis old:folder count:ListCount];
        case ViewDuplicates: {
            [shaded removeAllObjects];
            NSMutableArray *kept = [NSMutableArray new], *all = [NSMutableArray new];
            for (NSArray<Node *> *g in duplicates) {
                NSMutableArray *left = [NSMutableArray new];
                for (Node *n in g) if (n.parent) [left addObject:n]; // files deleted since the search have no parent any more
                if (left.count < 2) continue;
                if (kept.count % 2) for (Node *n in left) [shaded addObject:n];
                [kept addObject:left];
                [all addObjectsFromArray:left];
            }
            duplicates = kept;
            return all;
        }
        case ViewTypes: {
            NSDictionary<NSString *, NSArray<Node *> *> *types = [Analysis byType:folder];
            if (typeFilter && types[typeFilter]) return [Analysis largest:types[typeFilter] count:ListCount];
            typeFilter = nil;
            NSMutableArray *all = [NSMutableArray new];
            for (NSString *t in [Analysis sortedTypes:types]) {
                Node *n = [Node new];
                n.name = t;
                n.children = [NSMutableArray new];
                n.files = (int)types[t].count;
                n.size = Sum(types[t]);
                [all addObject:n];
            }
            return all;
        }
        case ViewMap: return @[];
        default: return folder.children.copy;
    }
}

- (void)findDuplicates {
    Node *target = folder;
    Job *j = [Job new];
    [self run:j text:@"Porównywanie plików od 1 MB" work:^id { return [Analysis duplicates:[Analysis allFiles:target skipSystem:YES] job:j]; } done:^(NSArray *found) {
        if (!found) { [self->views selectItemAtIndex:ViewFolders]; [self open:target select:nil]; return; }
        self->duplicates = found;
        self->duplicatesFolder = target;
        [self open:target select:nil];
    }];
}

- (int64_t)growth:(Node *)n {
    NSString *root = tree.name, *full = n.fullPath;
    return [before growth:n path:[full substringFromIndex:[root hasSuffix:@"/"] ? root.length : root.length + 1]];
}

- (NSString *)growthText:(Node *)n {
    if (!before || !n.isFolder || self.mode == ViewTypes) return @"";
    int64_t g = [self growth:n];
    return llabs(g) < MB ? @"" : [NSString stringWithFormat:@"%@%@", g > 0 ? @"+" : @"−", [Files format:llabs(g)]];
}

- (void)showTotals {
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@, plików: %@", [Files format:folder.size], [Files number:folder.files]];
    NSString *more = folder == tree && outside > 1000LL * MB ? @"Poza skanem: pamięć wymiany, migawki, ukryte dane macOS i foldery bez dostępu." : nil;
    if (folder.denied > 0) [text appendFormat:@". Bez dostępu: %@", [Files number:folder.denied]];
    if (folder == tree && outside > 1000LL * MB) [text appendFormat:@". Poza skanem: %@", [Files format:outside]];
    if (self.mode == ViewGrowth || (self.mode == ViewFolders && before)) {
        if (!before) [text setString:@"Brak wcześniejszego skanu tego dysku. Dzisiejszy jest zapisany, porównanie pojawi się przy skanie innego dnia."];
        else [text appendFormat:@". Zmiana od %@%@", [Store words:before.date], before.full != Files.hasFullDiskAccess ? @" (tamten skan miał inny dostęp, różnice mogą być pozorne)" : @""];
    } else if (self.mode == ViewDuplicates) {
        int64_t waste = 0;
        for (NSArray<Node *> *g in duplicates) waste += g[0].size * (int64_t)(g.count - 1);
        [text setString:[NSString stringWithFormat:@"Zbędne kopie: %@", [Files format:waste]]];
        more = @"Pominięto macOS, programy, biblioteki i klony APFS, które nie zajmują dodatkowego miejsca.";
    } else if (self.mode == ViewOld) {
        [text setString:[NSString stringWithFormat:@"Od 50 MB, nieużywane od roku: %@", [Files format:Sum(rows)]]];
        more = @"Pominięto macOS i programy. Daty otwarcia na Macu bywają niepełne.";
    }
    status.stringValue = text;
    status.toolTip = more ? [NSString stringWithFormat:@"%@\n%@", text, more] : text;
}

#pragma mark Tables

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return t == drives ? volumes.count : rows.count; }

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    if (t == drives) return [self diskCell:row];
    Node *n = rows[row];
    NSString *id = column.identifier;
    double part = folder.size ? (double)n.size / folder.size : 0;
    NSTableCellView *c = [t makeViewWithIdentifier:id owner:nil];
    BOOL name = [id isEqual:@"name"], share = [id isEqual:@"part"], number = !name && ![id isEqual:@"date"];
    if (!c) {
        c = [NSTableCellView new];
        c.identifier = id;
        NSTextField *l = MakeLabel(@"", NO);
        l.translatesAutoresizingMaskIntoConstraints = NO;
        [c addSubview:l];
        c.textField = l;
        [l.centerYAnchor constraintEqualToAnchor:c.centerYAnchor].active = YES;
        [l.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-4].active = YES;
        if (number) { l.alignment = NSTextAlignmentRight; l.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightRegular]; }
        if (name) {
            NSImageView *image = [NSImageView new];
            image.translatesAutoresizingMaskIntoConstraints = NO;
            image.contentTintColor = NSColor.secondaryLabelColor;
            [c addSubview:image];
            c.imageView = image;
            [NSLayoutConstraint activateConstraints:@[[image.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:4], [image.centerYAnchor constraintEqualToAnchor:c.centerYAnchor], [image.widthAnchor constraintEqualToConstant:20], [l.leadingAnchor constraintEqualToAnchor:image.trailingAnchor constant:6]]];
        } else if (share) {
            BarView *bar = [BarView new];
            bar.identifier = @"bar";
            bar.translatesAutoresizingMaskIntoConstraints = NO;
            [c addSubview:bar];
            [NSLayoutConstraint activateConstraints:@[[l.widthAnchor constraintEqualToConstant:56], [bar.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:4], [bar.trailingAnchor constraintEqualToAnchor:l.leadingAnchor constant:-2], [bar.heightAnchor constraintEqualToConstant:6], [bar.centerYAnchor constraintEqualToAnchor:c.centerYAnchor]]];
        } else [l.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:4].active = YES;
    }
    NSString *text = @"";
    if (name) {
        BOOL far = n.parent && n.parent != folder;
        text = far ? [n.fullPath substringFromIndex:[folder.fullPath hasSuffix:@"/"] ? folder.fullPath.length : folder.fullPath.length + 1] : n.name;
        c.imageView.image = [NSImage imageWithSystemSymbolName:n.isFolder ? ([Files isPackage:n.name] ? @"shippingbox" : @"folder") : @"doc" accessibilityDescription:n.isFolder ? @"Folder" : @"Plik"];
        c.textField.lineBreakMode = far ? NSLineBreakByTruncatingMiddle : NSLineBreakByTruncatingTail;
        c.textField.toolTip = text;
    } else if ([id isEqual:@"size"]) text = [Files format:n.size];
    else if (share) {
        text = [[NSString stringWithFormat:@"%.1f%%", 100 * part] stringByReplacingOccurrencesOfString:@"." withString:@","];
        for (NSView *v in c.subviews) if ([v isKindOfClass:BarView.class]) ((BarView *)v).part = part;
    } else if ([id isEqual:@"files"]) text = n.isFolder ? [Files number:n.files] : @"";
    else if ([id isEqual:@"date"]) text = [Files date:self.mode == ViewOld ? n.used : n.modified];
    else text = [self growthText:n];
    c.textField.stringValue = text;
    return c;
}

- (void)tableView:(NSTableView *)t didAddRowView:(NSTableRowView *)view forRow:(NSInteger)row {
    if (t == list) view.backgroundColor = self.mode == ViewDuplicates && row < (NSInteger)rows.count && [shaded containsObject:rows[row]] ? NSColor.unemphasizedSelectedContentBackgroundColor : NSColor.clearColor;
}

- (void)tableViewSelectionDidChange:(NSNotification *)n { [self updateButtons]; }

- (NSArray<Node *> *)selection {
    if (!self.ready || (self.mode == ViewTypes && !typeFilter)) return @[]; // file types are not files
    if (self.mode == ViewMap) return map.selected ? @[map.selected] : @[];
    NSIndexSet *s = list.selectedRowIndexes;
    return s.count && s.lastIndex < rows.count ? [rows objectsAtIndexes:s] : @[];
}

- (void)updateButtons {
    NSUInteger count = self.selection.count;
    up.enabled = self.ready && (folder.parent || typeFilter);
    copy.enabled = folder != nil;
    rescan.enabled = job || self.ready || (!busy && drives.selectedRow >= 0);
    freeUp.enabled = self.ready && [[Volume rootOf:tree.name] isEqual:tree.name];
    what.enabled = count == 1;
    show.enabled = trash.enabled = count > 0;
}

- (BOOL)handleKey:(NSEvent *)e {
    unichar key = e.charactersIgnoringModifiers.length ? [e.charactersIgnoringModifiers characterAtIndex:0] : 0;
    if (e.modifierFlags & NSEventModifierFlagCommand) {
        if (key == NSDownArrowFunctionKey) { [self openSelected:nil]; return YES; }
        return NO;
    }
    if (key == '\r' || key == NSEnterCharacter) [self openSelected:nil];
    else if (key == NSDeleteCharacter) [self goUp:nil];
    else if (key == NSDeleteFunctionKey) [self remove:(e.modifierFlags & NSEventModifierFlagShift) != 0];
    else if (key == NSF1FunctionKey) [self explain:nil];
    else if (key == NSF5FunctionKey) [self rescanOrStop:nil];
    else return NO;
    return YES;
}

- (void)goUp:(id)sender {
    if (!self.ready) return;
    if (typeFilter) { typeFilter = nil; [self open:folder select:nil]; }
    else if (folder.parent) [self open:folder.parent select:folder];
}

- (void)openSelected:(id)sender {
    if (sender == list && list.clickedRow < 0) return; // a double click on the header
    if (self.ready && self.mode == ViewTypes && !typeFilter) {
        NSInteger i = list.selectedRow;
        if (list.selectedRowIndexes.count == 1) { typeFilter = rows[i].name; [self open:folder select:nil]; }
        return;
    }
    NSArray<Node *> *s = self.selection;
    if (s.count != 1) return;
    if (self.mode == ViewMap) {
        // Go one level down, towards the clicked file.
        Node *n = s[0];
        while (n.parent && n.parent != folder) n = n.parent;
        if (n.isFolder) [self open:n select:nil];
    } else if (s[0].isFolder) [self open:s[0] select:nil];
    else [self showInFinder:nil]; // files are only shown, never started
}

- (void)showInFinder:(id)sender {
    NSMutableArray *urls = [NSMutableArray new];
    for (Node *n in self.selection) if (urls.count < 50) [urls addObject:[NSURL fileURLWithPath:n.fullPath]];
    if (urls.count) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:urls];
}

#pragma mark Tools

- (void)openCleaning:(id)sender { if (busy) return; [[[CleanDialog alloc] initWithRoot:nil] run]; [self loadDrives]; }
- (void)openHealth:(id)sender { if (!busy) [[[HealthDialog alloc] init] run]; }
- (void)openService:(id)sender {
    NSString *started = Visit.current.started;
    [serviceMenu itemAtIndex:0].title = started ? [NSString stringWithFormat:@"Przyjęcie od nowa (obecne: %@)", started] : @"Przyjęcie komputera";
    [serviceMenu itemAtIndex:1].enabled = started != nil;
    [serviceMenu itemAtIndex:3].enabled = [serviceMenu itemAtIndex:4].enabled = self.ready;
    [serviceMenu popUpMenuPositioningItem:nil atLocation:NSMakePoint(service.bounds.size.width + 4, 0) inView:service];
}

- (void)freeUpSpace:(id)sender {
    if (!self.ready) return;
    CleanDialog *d = [[CleanDialog alloc] initWithRoot:tree];
    [d run];
    [self loadDrives];
    if (d.changed) [self rescanOrStop:nil];
}

- (void)explain:(id)sender {
    NSArray<Node *> *s = self.selection;
    if (s.count != 1) return;
    Explanation *x = [Advice explain:s[0]];
    NSString *title = [@"Co to jest? " stringByAppendingString:s[0].name], *text = [NSString stringWithFormat:@"%@\n%@\n\n%@", s[0].fullPath, [Files format:s[0].size], x.text];
    if (!x.action) { Tell(title, text); return; }
    if (!Ask(title, [NSString stringWithFormat:@"%@\n\n%@?\n%@", text, x.action.name, x.action.effect], x.action.name, NO)) return;
    NSString *error = [x.action run];
    if (error.length) Tell(@"Nie udało się", error);
}

#pragma mark Service

- (void)saveReport:(NSString *)name build:(NSString *(^)(NSArray<Disk *> *disks, NSArray<NSString *> *advice))build then:(void (^)(void))then {
    NSSavePanel *p = [NSSavePanel savePanel];
    p.allowedContentTypes = @[UTTypeHTML];
    NSString *computer = [NSHost.currentHost.localizedName ?: @"Mac" stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    p.nameFieldStringValue = [NSString stringWithFormat:@"%@ %@ %@.html", name, computer, [Store day:NSDate.date]];
    p.directoryURL = [NSFileManager.defaultManager URLsForDirectory:NSDesktopDirectory inDomains:NSUserDomainMask].firstObject;
    if ([p runModal] != NSModalResponseOK) return;
    NSURL *file = p.URL;
    [self run:[Job new] text:@"Tworzenie raportu" work:^id {
        NSArray *disks = Monitor.readDisks;
        NSError *error = nil;
        return [build(disks, [Monitor advise:disks]) writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:&error] ? @"" : error.localizedDescription ?: @"Błąd zapisu.";
    } done:^(NSString *error) {
        if (error.length) { Tell(@"Nie udało się zapisać raportu", error); return; }
        if (!error) return;
        [NSWorkspace.sharedWorkspace openURL:file];
        if (then) then();
    }];
}

- (void)makeReport:(id)sender {
    if (!self.ready) return;
    Node *root = tree;
    Snapshot *earlier = before;
    [self saveReport:@"Raport" build:^(NSArray *disks, NSArray *advice) { return [Report build:root before:earlier disks:disks advice:advice]; } then:nil];
}

- (void)startVisit:(id)sender {
    if (busy) return;
    if (Visit.current.started && !Ask(@"Zacząć przyjęcie od nowa?", @"Dane obecnej wizyty przepadną.", @"Zacznij od nowa", YES)) return;
    [self run:[Job new] text:@"Zapisywanie stanu dysków" work:^id { return [Visit start:Monitor.readDisks now:NSDate.date] ?: (id)NSNull.null; } done:^(id v) {
        if ([v isKindOfClass:Visit.class]) self->status.stringValue = [NSString stringWithFormat:@"Przyjęto komputer. Zapisano wolne miejsce i stan dysków: %d.", (int)((Visit *)v).disks.count];
        else Tell(@"Nie udało się zapisać przyjęcia", nil);
    }];
}

- (void)finishVisit:(id)sender {
    Visit *v = Visit.current;
    if (busy || !v.started) return;
    [self saveReport:@"Raport z serwisu" build:^(NSArray *disks, NSArray *advice) {
        NSMutableDictionary *now = [NSMutableDictionary new];
        for (Volume *d in [Volume on:disks]) now[d.name] = @(d.available);
        return [Report buildVisit:v disks:disks available:now advice:advice];
    } then:^{
        if (Ask(@"Raport jest zapisany. Zakończyć wizytę?", @"Zakończona wizyta trafia do archiwum programu.", @"Zakończ wizytę", NO) && ![v finish]) Tell(@"Nie udało się zakończyć wizyty", nil);
    }];
}

- (void)checkReplacement:(id)sender {
    if (!self.ready) return;
    NSString *root = [Volume rootOf:tree.name], *scanned = tree.name;
    Scanner *scan = lastScan;
    [self run:[Job new] text:@"Sprawdzanie dysku" work:^id {
        for (Disk *d in Monitor.readDisks) for (Volume *v in d.volumes) {
            if (![v.path isEqual:root]) continue;
            int64_t used = 0;
            for (Volume *x in d.volumes) used += x.taken;
            return [Advice replacement:d used:used scan:scan scanned:scanned fileVault:Advice.fileVault];
        }
        return @"To nie jest dysk podłączony bezpośrednio do tego Maca, więc nie da się go sprawdzić.";
    } done:^(NSString *text) {
        if (!text) return;
        NSAlert *a = [NSAlert new];
        a.messageText = @"Kontrola przed wymianą dysku lub Maca";
        a.informativeText = text;
        [a addButtonWithTitle:@"OK"];
        [a addButtonWithTitle:@"Kopiuj tekst"];
        if ([a runModal] == NSAlertSecondButtonReturn) [self copyText:text];
    }];
}

#pragma mark Moving

- (void)moveSelected:(id)sender {
    NSArray<Node *> *s = self.selection;
    if (s.count != 1 || !s[0].isFolder) { Tell(@"Zaznacz jeden folder.", nil); return; }
    Node *n = s[0], *view = folder;
    NSString *source = n.fullPath, *refused = [Mover refuse:source];
    if (refused) { Tell(@"Tego folderu nie można przenieść", refused); return; }
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.canChooseDirectories = p.canCreateDirectories = YES;
    p.canChooseFiles = NO;
    p.message = [NSString stringWithFormat:@"Dokąd przenieść „%@”? Wybierz folder na innym dysku.", n.name];
    p.prompt = @"Wybierz";
    if ([p runModal] != NSModalResponseOK) return;
    NSString *chosen = [Files realPath:p.URL.path], *target = [Node join:chosen with:n.name], *disk = [Volume rootOf:chosen];
    if ([disk isEqual:[Volume rootOf:source]]) { Tell(@"Wybierz folder na innym dysku.", @"Przeniesienie w obrębie jednego dysku nie zwolni miejsca."); return; }
    NSNumber *room = nil;
    [p.URL getResourceValue:&room forKey:NSURLVolumeAvailableCapacityKey error:nil];
    if (room && room.longLongValue < n.size + n.size / 20) { Tell(@"Na docelowym dysku jest za mało miejsca.", nil); return; }
    if (!Ask([NSString stringWithFormat:@"Przenieść %@?", [Files format:n.size]], [NSString stringWithFormat:@"Z: %@\nDo: %@\n\nProgram skopiuje pliki, porówna każdy z oryginałem i dopiero wtedy usunie oryginał. Programy, które używają starego miejsca, trzeba potem poprawić.", source, target], @"Przenieś", NO)) return;
    Job *j = [Job new];
    __block NSString *left = nil, *error = nil;
    __block BOOL moved = NO;
    [self run:j text:[NSString stringWithFormat:@"Przenoszenie: %@, kopiowanie i porównywanie", n.name] work:^id {
        NSString *l = nil, *e = nil;
        moved = [Mover move:source to:target job:j left:&l error:&e];
        left = l;
        error = e;
        return l ? [[Scanner new] scan:source] : NSNull.null;
    } done:^(id rest) {
        if (!moved) {
            if (error.length) Tell(@"Nie udało się przenieść", [error stringByAppendingString:@"\n\nOryginał jest nienaruszony."]);
            [self open:view select:n];
            if (!error.length) self->status.stringValue = @"Przerwano. Oryginał jest nienaruszony.";
            return;
        }
        [Visit log:[@"Przeniesione na dysk " stringByAppendingString:[Volume at:disk].name ?: disk] bytes:n.size];
        [n.parent replace:n with:[rest isKindOfClass:Node.class] ? rest : nil];
        [self loadDrives];
        [self open:view select:nil];
        if (left) Tell(@"Przeniesiono, ale coś zostało", left); else self->status.stringValue = [@"Przeniesiono do " stringByAppendingString:target];
    }];
}

#pragma mark Deleting

- (void)moveToTrash:(id)sender { [self remove:NO]; }
- (void)deleteForever:(id)sender { [self remove:YES]; }

static NSString *NamesOf(NSArray<Node *> *items) {
    NSMutableArray *names = [NSMutableArray new];
    for (Node *n in items) if (names.count < 10) [names addObject:n.fullPath];
    if (items.count > 10) [names addObject:[NSString stringWithFormat:@"… i jeszcze %d", (int)items.count - 10]];
    return [names componentsJoinedByString:@"\n"];
}

- (void)remove:(BOOL)permanently {
    NSArray<Node *> *items = self.selection;
    if (!items.count) return;
    NSMutableArray *blocked = [NSMutableArray new], *inside = [NSMutableArray new];
    for (Node *n in items) { NSString *p = n.fullPath; if ([Files isProtected:p]) [blocked addObject:n]; else if ([Files isInsidePackage:p]) [inside addObject:n]; }
    if (blocked.count) { Tell(@"Tych elementów nie można tu usunąć, bo są częścią systemu lub folderu użytkownika", NamesOf(blocked)); return; }
    if (inside.count) { Tell(@"To część większej całości, na przykład programu lub biblioteki zdjęć. Usunięcie jednego pliku mogłoby ją uszkodzić", NamesOf(inside)); return; }
    int64_t bytes = Sum(items);
    NSString *size = [Files format:bytes], *text = NamesOf(items);
    if (permanently) text = [@"Tego nie da się cofnąć.\n\n" stringByAppendingString:text];
    for (Node *n in items) if ([Advice isCloud:n.fullPath]) { text = [@"UWAGA: to folder w chmurze. Pliki znikną też z chmury i innych urządzeń.\n\n" stringByAppendingString:text]; break; }
    if (self.mode == ViewDuplicates) {
        NSHashTable *chosen = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
        for (Node *n in items) [chosen addObject:n];
        for (NSArray<Node *> *g in duplicates) {
            BOOL all = YES;
            for (Node *n in g) all &= [chosen containsObject:n];
            if (all) { text = [@"UWAGA: co najmniej jeden plik ma zaznaczone WSZYSTKIE kopie. Nie zostanie żadna.\n\n" stringByAppendingString:text]; break; }
        }
    }
    if (!Ask([NSString stringWithFormat:permanently ? @"Usunąć TRWALE (%@)?" : @"Przenieść do Kosza (%@)?", size], text, permanently ? @"Usuń trwale" : @"Przenieś do Kosza", permanently)) return;

    Node *view = folder;
    NSArray<NSString *> *paths = [items valueForKey:@"fullPath"];
    [self setBusy:YES];
    rescan.enabled = NO;
    hint.stringValue = @"Usuwanie…";
    InBackground(^{
        NSString *error = [Files delete:paths permanently:permanently];
        NSMutableArray *fresh = [NSMutableArray new]; // what is left of every item: null when it is gone
        for (NSUInteger i = 0; i < items.count; i++) [fresh addObject:[Files isGone:paths[i]] ? NSNull.null : items[i].isFolder ? [[Scanner new] scan:paths[i]] : items[i]];
        OnMain(^{
            BOOL all = YES;
            for (NSUInteger i = 0; i < items.count; i++) {
                if (fresh[i] == NSNull.null) [items[i].parent replace:items[i] with:nil];
                else { all = NO; if (fresh[i] != items[i]) [items[i].parent replace:items[i] with:fresh[i]]; }
            }
            [self loadDrives];
            [self open:view select:nil];
            if (error || !all) Tell(@"Nie wszystko udało się usunąć", [error ?: @"" stringByAppendingString:@"\n\nPliki innych użytkowników i macOS usuniesz w Finderze, który zapyta o hasło administratora."]);
            else if (permanently) [Visit log:@"Usunięte wybrane pliki i foldery" bytes:bytes];
            else self->status.stringValue = [NSString stringWithFormat:@"Przeniesiono do Kosza: %@. Miejsce zwolni się po opróżnieniu Kosza.", size];
        });
    });
}

#pragma mark Updates

- (void)checkForUpdate:(BOOL)asked {
    InBackground(^{
        NSString *error = nil;
        Release *found = [Release check:&error];
        OnMain(^{
            // The hourly check stays quiet about problems and tries again later.
            if (!error) {
                self->available = found;
                self->update.title = found ? [NSString stringWithFormat:@"Nowa wersja %@: aktualizuj", found.version] : @"Sprawdź aktualizacje";
                self->update.bezelColor = found ? Signal() : nil;
            }
            if (asked) self->status.stringValue = error ? @"Nie udało się sprawdzić aktualizacji. Sprawdź połączenie z internetem." : found ? [NSString stringWithFormat:@"Dostępna jest wersja %@.", found.version] : [NSString stringWithFormat:@"Masz najnowszą wersję: %@.", AppVersion()];
        });
    });
}

- (void)updateClicked:(id)sender {
    if (busy) return;
    if (!available) { status.stringValue = @"Sprawdzanie aktualizacji…"; [self checkForUpdate:YES]; return; }
    if (!Release.isInstalled) {
        if (Ask(@"Ta kopia działa poza folderem Aplikacje", @"Nową wersję trzeba pobrać ręcznie. Otworzyć stronę pobierania?", @"Otwórz stronę", NO)) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:Release.page]];
        return;
    }
    Release *u = available;
    if (!Ask([NSString stringWithFormat:@"Zaktualizować z %@ do %@?", AppVersion(), u.version], Release.isInHome ? @"Program zamknie się i uruchomi ponownie." : @"Otworzy się instalator. Program zamknie się i uruchomi ponownie.", @"Aktualizuj", NO)) return;
    Job *j = [Job new];
    __block NSString *error = nil;
    [self run:j text:[@"Pobieranie wersji " stringByAppendingString:u.version] work:^id { NSString *e = nil; NSString *file = [u download:j error:&e]; error = e; return file; } done:^(NSString *file) {
        if (self->folder) [self open:self->folder select:nil];
        if (!file) { if (!j.cancel) Tell(@"Aktualizacja się nie udała", error); return; }
        if (!Release.isInHome) { [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:file]]; return; }
        // The installer closes this program and starts the new one.
        NSTask *t = [NSTask new];
        t.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/installer"];
        t.arguments = @[@"-pkg", file, @"-target", @"CurrentUserHomeDirectory"];
        t.terminationHandler = ^(NSTask *done) { OnMain(^{ Tell(@"Aktualizacja się nie udała", @"Pobierz nową wersję ze strony programu."); }); };
        NSError *e = nil;
        if (![t launchAndReturnError:&e]) Tell(@"Aktualizacja się nie udała", e.localizedDescription);
    }];
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // Show files in the cloud as they are: scanning must not download them. Reading must not change the opened dates.
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
        setiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_PROCESS, IOPOL_ATIME_UPDATES_OFF);
        if (argc == 2 && !strcmp(argv[1], "--selftest")) {
            NSString *problem = SelfTest();
            puts(problem ? [@"Self-test failed: " stringByAppendingString:problem].UTF8String : "Self-test passed");
            return problem != nil;
        }
        if (argc == 2 && !strcmp(argv[1], "--dump")) {
            for (Volume *v in Volume.all) printf("%s (%s): %s free of %s\n", v.name.UTF8String, v.path.UTF8String, [Files format:v.available].UTF8String, [Files format:v.total].UTF8String);
            for (Disk *d in Disk.readAll) printf("%s [%s], %s, %s, health %s, %s C, %s h, life %s%%, written %s, volumes: %s. %s\n", d.model.UTF8String, d.bus.UTF8String, d.ssd ? "SSD" : "-", [Files format:d.size].UTF8String, d.healthText.UTF8String,
                d.temperature.description.UTF8String ?: "-", d.hours.description.UTF8String ?: "-", d.lifeLeft.description.UTF8String ?: "-", d.written ? [Files format:d.written.longLongValue].UTF8String : "-", d.volumeNames.UTF8String, [d.notes componentsJoinedByString:@"; "].UTF8String);
            Scanner *s = [Scanner new];
            int64_t start = Now();
            Node *t = [s scan:@"/System/Library"];
            printf("Scanned /System/Library: %s, %d files, %d denied, %.1f s\n", [Files format:t.size].UTF8String, t.files, t.denied, (Now() - start) / 1e9);
            return 0;
        }
        if (argc == 2 && !strcmp(argv[1], "--check")) { [Monitor run]; return 0; }
        static App *app; // NSApplication does not keep its delegate alive
        app = [App new];
        NSApplication.sharedApplication.delegate = app;
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp run];
    }
    return 0;
}
