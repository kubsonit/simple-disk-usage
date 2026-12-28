// Shared by the windows.
#import <AppKit/AppKit.h>
#import "Core.h"

extern NSColor *Signal(void); // the accent color of the program
extern NSColor *Track(void); // the empty part of a bar
extern void OnMain(void (^block)(void)); // also runs while a dialog is open
extern void InBackground(void (^block)(void));
extern NSButton *MakeButton(NSString *title, id target, SEL action);
extern NSTextField *MakeLabel(NSString *text, BOOL wraps);
extern BOOL Ask(NSString *title, NSString *text, NSString *yes, BOOL dangerous); // Return means no when dangerous
extern void Tell(NSString *title, NSString *text);
extern void DrawBar(NSRect r, double part, NSColor *color);

@interface BarView : NSView
@property (nonatomic) double part;
@property (nonatomic) NSColor *color;
@end

// A plain table of texts.
@interface Grid : NSObject <NSTableViewDataSource, NSTableViewDelegate>
@property (readonly) NSScrollView *view;
@property (readonly) NSTableView *table;
@property (nonatomic) NSArray<NSArray<NSString *> *> *rows;
@property (nonatomic) NSMutableIndexSet *checked; // not nil: the first column has check boxes
@property NSArray<NSColor *> *colors; // of the rows, or nil
@property (copy) void (^selected)(NSInteger row);
@property (copy) void (^checksChanged)(void);
- (instancetype)initWithName:(NSString *)name columns:(NSArray<NSString *> *)titles widths:(NSArray<NSNumber *> *)widths right:(NSIndexSet *)right;
@end

@interface Treemap : NSView
@property (readonly) Node *selected;
@property (copy) void (^selectionChanged)(void);
@property (copy) void (^opened)(void);
- (void)showFolder:(Node *)folder;
@end

@interface Dialog : NSObject <NSWindowDelegate>
@property (readonly) NSWindow *window;
@property BOOL closed;
- (instancetype)initWithTitle:(NSString *)title size:(NSSize)size;
- (void)run; // returns after the window is closed
@end

@interface CleanDialog : Dialog
@property (readonly) BOOL changed; // something was deleted, the scan is out of date
- (instancetype)initWithRoot:(Node *)root; // the scanned disk for "free up space", or nil for plain cleaning
@end

@interface HealthDialog : Dialog
- (instancetype)init;
@end
