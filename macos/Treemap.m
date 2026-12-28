// The map: every rectangle is a file, its area is the file's size.
#import "UI.h"

@interface Cell : NSObject {
@public
    NSRect area;
    Node *node;
    NSString *type;
}
@end
@implementation Cell
@end

typedef struct { NSRect area; NSUInteger fill; } Box;

@implementation Treemap {
    Node *folder, *hovered;
    NSMutableArray<Cell *> *cells;
    NSMutableData *boxes; // what to paint: file rectangles and title bars
    NSMutableArray<NSArray *> *texts;
    NSSize drawn;
}

enum { CaptionFill = 4, FolderFill = 5 };

// Only three colors can lie next to each other in any order and stay distinct for color-blind people. The rest is gray.
static NSColor *Fill(NSUInteger i) {
    static const int rgb[] = { 0x257DE0, 0xF47230, 0x00B894, 0xC8CCD2, 0xF1F2F4 };
    if (i == FolderFill) return [NSColor.labelColor colorWithAlphaComponent:0.12]; // shows through where the files are too small to draw
    return [NSColor colorWithSRGBRed:(rgb[i] >> 16) / 255.0 green:(rgb[i] >> 8 & 255) / 255.0 blue:(rgb[i] & 255) / 255.0 alpha:1];
}
static NSArray<NSString *> *Legend(void) { return @[Video, Games, Phones, @"Pozostałe"]; }

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    self.accessibilityLabel = @"Mapa, te same dane pokazuje widok Foldery";
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
    return self;
}

- (void)showFolder:(Node *)n {
    folder = n;
    _selected = hovered = nil;
    self.toolTip = nil;
    cells = nil;
    self.needsDisplay = YES;
}

- (void)layOut {
    drawn = self.bounds.size;
    cells = [NSMutableArray new];
    boxes = [NSMutableData new];
    texts = [NSMutableArray new];
    NSString *path = folder.fullPath;
    NSRect r = NSMakeRect(0, 28, drawn.width, drawn.height - 28);
    [self fill:folder in:r inherited:[Analysis typeOfFolder:path] level:[Analysis level:path] depth:0];
}

- (void)drawRect:(NSRect)dirty {
    if (!folder || self.bounds.size.width < 20 || self.bounds.size.height < 60) return;
    if (!cells || !NSEqualSizes(drawn, self.bounds.size)) [self layOut];
    NSMutableParagraphStyle *cut = [NSMutableParagraphStyle new];
    cut.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *ink = @{ NSFontAttributeName: [NSFont systemFontOfSize:11], NSForegroundColorAttributeName: [NSColor colorWithSRGBRed:0.12 green:0.13 blue:0.15 alpha:1], NSParagraphStyleAttributeName: cut };
    NSMutableDictionary *legend = ink.mutableCopy;
    legend[NSForegroundColorAttributeName] = NSColor.labelColor;
    CGFloat x = 8;
    for (NSUInteger i = 0; i < 4; i++) {
        [Fill(i) set];
        NSRectFill(NSMakeRect(x, 9, 11, 11));
        NSString *t = Legend()[i];
        [t drawAtPoint:NSMakePoint(x + 16, 7) withAttributes:legend];
        x += 32 + [t sizeWithAttributes:legend].width;
    }
    const Box *b = boxes.bytes;
    NSUInteger count = boxes.length / sizeof(Box), last = NSNotFound;
    for (NSUInteger i = 0; i < count; i++) {
        if (b[i].fill != last) [Fill(last = b[i].fill) set];
        NSRectFillUsingOperation(b[i].area, NSCompositingOperationSourceOver);
    }
    for (NSArray *t in texts) [(NSString *)t[1] drawInRect:NSInsetRect([t[0] rectValue], 4, 2) withAttributes:ink];
    for (Cell *c in cells) if (c->node == _selected) {
        [NSColor.labelColor set];
        NSFrameRectWithWidth(NSInsetRect(c->area, -1, -1), 3);
        break;
    }
}

// Squarified layout: rows of rectangles kept as close to squares as possible. Children are sorted from the largest.
- (void)fill:(Node *)parent in:(NSRect)r inherited:(NSString *)inherited level:(int)level depth:(int)depth {
    if (parent.size == 0) return;
    double k = r.size.width * r.size.height / parent.size;
    NSArray<Node *> *items = parent.children;
    for (NSUInteger i = 0; i < items.count && r.size.width >= 1 && r.size.height >= 1;) {
        double side = MIN(r.size.width, r.size.height), sum = 0, worst = DBL_MAX, first = items[i].size * k;
        if (first < 1) return; // less than one point, and the rest is smaller still
        NSUInteger end = i;
        for (; end < items.count; end++) {
            double s = items[end].size * k, total = sum + s;
            if (s <= 0) break;
            double ratio = MAX(side * side * first / (total * total), total * total / (side * side * s));
            if (ratio > worst) break;
            worst = ratio;
            sum = total;
        }
        double thick = sum / side, at = 0;
        BOOL column = r.size.width >= r.size.height;
        for (; i < end; i++) {
            double len = items[i].size * k / thick;
            [self draw:items[i] in:column ? NSMakeRect(r.origin.x, r.origin.y + at, thick, len) : NSMakeRect(r.origin.x + at, r.origin.y, len, thick) inherited:inherited level:level depth:depth];
            at += len;
        }
        if (column) { r.origin.x += thick; r.size.width -= thick; } else { r.origin.y += thick; r.size.height -= thick; }
    }
}

- (void)draw:(Node *)n in:(NSRect)r inherited:(NSString *)inherited level:(int)level depth:(int)depth {
    NSString *type = [Analysis typeOf:n inherited:inherited level:level];
    Cell *c = [Cell new];
    c->area = r;
    c->node = n;
    c->type = type ?: @"Folder";
    [cells addObject:c];
    CGFloat gap = depth == 0 ? 2 : 1;
    NSRect inner = NSMakeRect(r.origin.x, r.origin.y, r.size.width - gap, r.size.height - gap);
    if (inner.size.width < 0.5 || inner.size.height < 0.5) return;
    BOOL titled = inner.size.width > 70 && inner.size.height > 34;
    NSString *title = titled ? [NSString stringWithFormat:@"%@  %@", n.name, [Files format:n.size]] : nil;
    NSRect bar = NSMakeRect(inner.origin.x, inner.origin.y, inner.size.width, 19);
    if (n.isFolder && inner.size.width > 4 && inner.size.height > 4) {
        if (titled && depth < 2) {
            [boxes appendBytes:&(Box){ bar, CaptionFill } length:sizeof(Box)];
            [texts addObject:@[[NSValue valueWithRect:bar], title]];
            inner.origin.y += 19;
            inner.size.height -= 19;
        }
        if (depth < 3) [boxes appendBytes:&(Box){ inner, FolderFill } length:sizeof(Box)];
        [self fill:n in:inner inherited:type level:level + 1 depth:depth + 1];
        return;
    }
    NSUInteger fill = [Legend() indexOfObject:type ?: @""];
    [boxes appendBytes:&(Box){ inner, fill == NSNotFound ? 3 : fill } length:sizeof(Box)];
    if (titled) [texts addObject:@[[NSValue valueWithRect:bar], title]];
}

- (Cell *)find:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    for (Cell *c in cells.reverseObjectEnumerator) if (NSPointInRect(p, c->area)) return c; // the deepest one was added last
    return nil;
}

- (void)mouseMoved:(NSEvent *)event {
    Cell *c = [self find:event];
    if (c && c->node == hovered) return;
    hovered = c ? c->node : nil;
    self.toolTip = c ? [NSString stringWithFormat:@"%@\n%@, %@", c->node.fullPath, [Files format:c->node.size], c->type] : nil;
}

- (void)select:(NSEvent *)event {
    Cell *c = [self find:event];
    _selected = c ? c->node : nil;
    self.needsDisplay = YES;
    if (self.selectionChanged) self.selectionChanged();
}

- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    [self select:event];
    if (event.clickCount == 2 && self.opened) self.opened();
}

- (NSMenu *)menuForEvent:(NSEvent *)event { [self select:event]; return _selected ? self.menu : nil; }
- (void)keyDown:(NSEvent *)event { [self.nextResponder keyDown:event]; }
@end
