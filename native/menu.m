#import <AppKit/AppKit.h>
#include "pulse.h"
#include <math.h>

static void drawText(NSString *text, NSRect rect, NSFont *font, NSTextAlignment alignment) {
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = alignment;
    style.lineBreakMode = NSLineBreakByClipping;
    [text drawInRect:rect withAttributes:@{NSFontAttributeName: font,
        NSForegroundColorAttributeName: NSColor.blackColor, NSParagraphStyleAttributeName: style}];
}

static void strokeOutline(NSRect rect) {
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, 0.5, 0.5)
                                                        xRadius:1.5 yRadius:1.5];
    [[NSColor colorWithWhite:0 alpha:0.45] setStroke];
    path.lineWidth = 1;
    [path stroke];
}

static NSImage *statusImage(double memory, NSArray<NSNumber *> *history,
                            NSString *temperature, NSString *up, NSString *down) {
    const CGFloat gap = 6;
    NSRect graph = NSMakeRect(20, 3, 50, 14);
    NSRect memoryLabel = NSMakeRect(NSMaxX(graph) + gap, 4, 23, 11);
    NSRect gauge = NSMakeRect(NSMaxX(memoryLabel) + 1, 2, 9, 16);
    NSRect degrees = NSMakeRect(NSMaxX(gauge) + gap, 3, 34, 14);
    CGFloat arrowX = NSMaxX(degrees) + gap;
    CGFloat rateX = arrowX + 10;
    const CGFloat rateWidth = 50;
    NSImage *image = [NSImage imageWithSize:NSMakeSize(rateX + rateWidth, 20) flipped:NO
        drawingHandler:^BOOL(__unused NSRect rect) {
        NSFont *label = [NSFont systemFontOfSize:8 weight:NSFontWeightSemibold];
        NSFont *rate = [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightMedium];
        NSFont *temperatureFont = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
        drawText(@"CPU", NSMakeRect(0, 4, 18, 11), label, NSTextAlignmentLeft);
        strokeOutline(graph);
        [NSColor.blackColor setFill];
        CGFloat x = NSMaxX(graph) - 1 - 2 * (NSInteger)history.count;
        for (NSNumber *sample in history) {
            if (isfinite(sample.doubleValue)) {
                CGFloat height = MAX(1, round(sample.doubleValue * (graph.size.height - 2)));
                NSRectFill(NSMakeRect(x, NSMinY(graph) + 1, 1.5, height));
            }
            x += 2;
        }
        drawText(@"MEM", memoryLabel, label, NSTextAlignmentLeft);
        strokeOutline(gauge);
        if (isfinite(memory)) {
            [NSColor.blackColor setFill];
            NSRectFill(NSMakeRect(NSMinX(gauge) + 1, NSMinY(gauge) + 1, 7, round(14 * memory)));
        }
        drawText(temperature, degrees, temperatureFont, NSTextAlignmentCenter);
        drawText(@"↑", NSMakeRect(arrowX, 10, 9, 11), rate, NSTextAlignmentLeft);
        drawText(@"↓", NSMakeRect(arrowX, 0, 9, 11), rate, NSTextAlignmentLeft);
        drawText(up, NSMakeRect(rateX, 10, rateWidth, 11), rate, NSTextAlignmentLeft);
        drawText(down, NSMakeRect(rateX, 0, rateWidth, 11), rate, NSTextAlignmentLeft);
        return YES;
    }];
    image.template = YES;
    return image;
}

@interface PulseMenu : NSObject <NSApplicationDelegate>
@property(nonatomic) void *context;
@property(nonatomic) void (*refresh)(void *, bool);
@property(nonatomic, strong) NSStatusItem *item;
@property(nonatomic, strong) NSArray<NSMenuItem *> *rows;
@property(nonatomic, strong) NSMenuItem *temperatureRow;
@property(nonatomic) double memoryFraction;
@property(nonatomic, copy) NSArray<NSNumber *> *history;
@property(nonatomic, copy) NSString *upload;
@property(nonatomic, copy) NSString *download;
@property(nonatomic, copy) NSString *temperatureText;
@property(nonatomic, strong) NSTimer *timer;
@property(nonatomic, strong) NSTimer *temperatureTimer;
@property(nonatomic) NSTimeInterval temperatureInterval;
- (void)updateButton;
@end

@implementation PulseMenu
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    NSString *itemName = @"PulseBar";
    NSString *positionKey = [@"NSStatusItem Preferred Position " stringByAppendingString:itemName];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    // AppKit reads this position from the right edge. Keep any later Command-drag.
    if ([defaults objectForKey:positionKey] == nil) {
        [defaults setInteger:0 forKey:positionKey];
    }
    self.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    self.item.autosaveName = itemName;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"PulseBar"];
    menu.autoenablesItems = NO;
    NSMenuItem *heading = [menu addItemWithTitle:@"PulseBar" action:nil keyEquivalent:@""];
    heading.attributedTitle = [[NSAttributedString alloc] initWithString:@"PulseBar"
        attributes:@{NSFontAttributeName:[NSFont boldSystemFontOfSize:NSFont.systemFontSize]}];
    [menu addItem:NSMenuItem.separatorItem];
    NSMutableArray *rows = [NSMutableArray new];
    for (NSUInteger i = 0; i < 5; i++) {
        [rows addObject:[menu addItemWithTitle:@"" action:nil keyEquivalent:@""]];
    }
    self.rows = rows;
    self.temperatureRow = [menu addItemWithTitle:@"" action:nil keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *quit = [menu addItemWithTitle:@"Quit PulseBar" action:@selector(terminate:) keyEquivalent:@"q"];
    quit.target = NSApp;
    self.item.menu = menu;
    self.item.button.imagePosition = NSImageOnly;
    self.temperatureText = @"—°C";
    [self.item.button setAccessibilityLabel:@"PulseBar system monitor"];
    self.refresh(self.context, true);
    [self refreshTemperature];
    self.timer = [NSTimer timerWithTimeInterval:2 repeats:YES block:^(__unused NSTimer *timer) {
        self.refresh(self.context, false);
    }];
    self.timer.tolerance = 0.25;
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
    self.temperatureTimer = [NSTimer timerWithTimeInterval:self.temperatureInterval
        repeats:YES block:^(__unused NSTimer *timer) {
            [self refreshTemperature];
        }];
    [NSRunLoop.mainRunLoop addTimer:self.temperatureTimer forMode:NSRunLoopCommonModes];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(didWake:)
        name:NSWorkspaceDidWakeNotification object:nil];
}

- (void)refreshTemperature {
    double celsius = pulse_cpu_die_max();
    if (isfinite(celsius)) {
        self.temperatureText = [NSString stringWithFormat:@"%.0f°C", celsius];
        self.temperatureRow.title = [NSString stringWithFormat:@"CPU die max    %.1f °C", celsius];
    } else {
        self.temperatureText = @"—°C";
        self.temperatureRow.title = @"CPU die max    Unavailable";
    }
    [self updateButton];
}

- (void)updateButton {
    self.item.button.image = statusImage(self.memoryFraction, self.history, self.temperatureText,
                                         self.upload, self.download);
    NSArray *titles = [[self.rows valueForKey:@"title"] arrayByAddingObject:self.temperatureRow.title];
    NSString *summary = [titles componentsJoinedByString:@"\n"];
    self.item.button.toolTip = summary;
    [self.item.button setAccessibilityValue:summary];
}

- (void)didWake:(NSNotification *)notification {
    (void)notification;
    self.refresh(self.context, true);
    [self refreshTemperature];
    self.temperatureTimer.fireDate = [NSDate dateWithTimeIntervalSinceNow:self.temperatureInterval];
}
@end

void pulse_update(const char *memory, double memory_fraction, const char *cpu,
                  const double *history, uintptr_t history_count,
                  const char *upload, const char *download, const char *interfaces) {
    PulseMenu *view = (PulseMenu *)NSApp.delegate;
    NSMutableArray *samples = [NSMutableArray arrayWithCapacity:history_count];
    for (uintptr_t i = 0; i < history_count; i++) [samples addObject:@(history[i])];
    NSString *up = @(upload), *down = @(download);
    view.memoryFraction = memory_fraction;
    view.history = samples;
    view.upload = up;
    view.download = down;
    NSArray<NSString *> *lines = @[
        [@"Memory    " stringByAppendingString:@(memory)],
        [@"CPU    " stringByAppendingString:@(cpu)],
        [@"Upload    " stringByAppendingString:up],
        [@"Download    " stringByAppendingString:down],
        [@"Interfaces    " stringByAppendingString:@(interfaces)]];
    for (NSUInteger i = 0; i < lines.count; i++) view.rows[i].title = lines[i];
    [view updateButton];
}

void pulse_run(void *context, void (*refresh)(void *, bool), double temperature_interval) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) PulseMenu *view = [PulseMenu new];
        view.context = context;
        view.refresh = refresh;
        view.temperatureInterval = temperature_interval;
        app.delegate = view;
        [app run];
    }
}
