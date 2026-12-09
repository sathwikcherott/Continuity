#import <AppKit/AppKit.h>
#include <stdio.h>
#include "Chrome.h"

static const CGFloat ToolbarWidth = 46;
static const CGFloat ToolbarHeight = 255;

@interface ContinuityDragHandle : NSImageView
@end

@implementation ContinuityDragHandle
- (void)mouseDown:(NSEvent *)event {
    if (self.window.isMovableByWindowBackground) {
        [self.window performWindowDragWithEvent:event];
    } else {
        [super mouseDown:event];
    }
}
@end

@interface ContinuityChrome : NSObject
@property(nonatomic, weak) NSWindow *parent;
@property(nonatomic, strong) NSView *toolbar;
@property(nonatomic, strong) NSPanel *panel;
@property(nonatomic, strong) NSMenuItem *dockItem;
@property(nonatomic, strong) ContinuityDragHandle *handle;
@property(nonatomic, assign, getter=isDocked) BOOL docked;
- (instancetype)initWithWindow:(NSWindow *)window;
- (void)attach;
- (void)close;
- (void)toggleDock:(id)sender;
@end

@implementation ContinuityChrome
- (instancetype)initWithWindow:(NSWindow *)window {
    self = [super init];
    if (!self) return nil;

    _parent = window;
    _docked = YES;
    _toolbar = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, ToolbarWidth, ToolbarHeight)];
    _toolbar.wantsLayer = YES;
    _toolbar.layer.cornerRadius = 10;
    _toolbar.layer.masksToBounds = YES;
    _toolbar.layer.backgroundColor = [NSColor colorWithSRGBRed:36/255.0 green:39/255.0 blue:46/255.0 alpha:1].CGColor;

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Phone Controls"];
    _dockItem = [[NSMenuItem alloc] initWithTitle:@"Undock" action:@selector(toggleDock:) keyEquivalent:@""];
    _dockItem.target = self;
    [menu addItem:_dockItem];
    _toolbar.menu = menu;

    _handle = [[ContinuityDragHandle alloc] initWithFrame:NSMakeRect(15, ToolbarHeight - 20, 16, 14)];
    _handle.image = [NSImage imageWithSystemSymbolName:@"ellipsis" accessibilityDescription:@"Phone controls"];
    _handle.contentTintColor = NSColor.lightGrayColor;
    _handle.toolTip = @"Right-click to undock";
    _handle.menu = menu;
    [_toolbar addSubview:_handle];

    NSArray<NSString *> *labels = @[@"Back", @"Home", @"Recents", @"Volume Up", @"Volume Down", @"Screenshot",
                                   @"Toggle Phone Screen"];
    NSArray<NSString *> *symbols = @[@"chevron.left", @"house", @"square.on.square",
                                    @"speaker.plus", @"speaker.minus", @"camera", @"power"];
    for (NSUInteger index = 0; index < labels.count; ++index) {
        NSImage *image = [NSImage imageWithSystemSymbolName:symbols[index] accessibilityDescription:labels[index]];
        NSButton *button = [NSButton buttonWithImage:image target:self action:@selector(press:)];
        button.frame = NSMakeRect(6, ToolbarHeight - 52 - index * 31, 34, 27);
        button.tag = index;
        button.bezelStyle = NSBezelStyleAccessoryBarAction;
        button.contentTintColor = NSColor.whiteColor;
        button.toolTip = labels[index];
        button.accessibilityLabel = labels[index];
        button.menu = menu;
        [_toolbar addSubview:button];
    }

    _panel = [[NSPanel alloc] initWithContentRect:_toolbar.frame
                                        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                          backing:NSBackingStoreBuffered defer:NO];
    _panel.title = @"Phone Controls";
    _panel.releasedWhenClosed = NO;
    _panel.opaque = NO;
    _panel.backgroundColor = NSColor.clearColor;
    _panel.hasShadow = YES;
    _panel.hidesOnDeactivate = NO;
    _panel.becomesKeyOnlyIfNeeded = YES;
    _panel.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
    _panel.contentView = _toolbar;
    [self attach];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(parentFrameChanged:)
                                               name:NSWindowDidResizeNotification object:window];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(parentFrameChanged:)
                                               name:NSWindowDidMoveNotification object:window];
    return self;
}

- (void)positionAtRightEdge {
    NSWindow *parent = self.parent;
    if (!parent) return;
    NSView *content = parent.contentView;
    NSRect contentFrame = [parent convertRectToScreen:[content convertRect:content.bounds toView:nil]];
    CGFloat x = NSMaxX(parent.frame) - 1;
    CGFloat y = round(NSMidY(contentFrame) - ToolbarHeight / 2);
    NSPoint origin = NSMakePoint(x, y);
    if (!NSEqualPoints(self.panel.frame.origin, origin)) [self.panel setFrameOrigin:origin];
}

- (void)parentFrameChanged:(NSNotification *)notification {
    (void)notification;
    if (self.isDocked) [self positionAtRightEdge];
}

- (void)attach {
    self.toolbar.layer.maskedCorners = kCALayerMaxXMinYCorner | kCALayerMaxXMaxYCorner;
    self.panel.movableByWindowBackground = NO;
    self.panel.level = self.parent.level;
    [self positionAtRightEdge];
    [self.parent addChildWindow:self.panel ordered:NSWindowAbove];
}

- (void)close {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self.panel.parentWindow removeChildWindow:self.panel];
    [self.panel close];
}

- (void)press:(NSButton *)sender {
    printf("continuity-control:%ld\n", (long)sender.tag);
    fflush(stdout);
}

- (void)toggleDock:(id)sender {
    (void)sender;
    self.docked = !self.isDocked;
    if (self.isDocked) {
        [self attach];
    } else {
        [self.parent removeChildWindow:self.panel];
        self.toolbar.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner |
                                          kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
        self.panel.movableByWindowBackground = YES;
        self.panel.level = NSFloatingWindowLevel;
        [self.panel orderFrontRegardless];
    }
    self.dockItem.title = self.isDocked ? @"Undock" : @"Dock";
    self.handle.toolTip = self.isDocked ? @"Right-click to undock" : @"Drag to move. Right-click to dock.";
}
@end

void *continuity_chrome_create(SDL_Window *window) {
    NSWindow *host = (__bridge NSWindow *)SDL_GetPointerProperty(
        SDL_GetWindowProperties(window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, NULL);
    if (!host) return NULL;
    return (__bridge_retained void *)[[ContinuityChrome alloc] initWithWindow:host];
}

void continuity_chrome_destroy(void *opaque) {
    ContinuityChrome *chrome = (__bridge_transfer ContinuityChrome *)opaque;
    [chrome close];
}
