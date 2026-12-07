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

static NSImage *templateImage(CGFloat width, void (^draw)(void)) {
    NSImage *image = [NSImage imageWithSize:NSMakeSize(width, 20) flipped:NO
        drawingHandler:^BOOL(__unused NSRect rect) { draw(); return YES; }];
    image.template = YES;
    return image;
}

static NSImage *cpuImage(NSArray<NSNumber *> *history) {
    return templateImage(70, ^{
        drawText(@"CPU", NSMakeRect(0, 4, 18, 11), [NSFont systemFontOfSize:8 weight:NSFontWeightSemibold],
                 NSTextAlignmentLeft);
        NSRect graph = NSMakeRect(20, 3, 50, 14);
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
    });
}

static NSImage *memoryImage(double fraction) {
    return templateImage(33, ^{
        drawText(@"MEM", NSMakeRect(0, 4, 23, 11), [NSFont systemFontOfSize:8 weight:NSFontWeightSemibold],
                 NSTextAlignmentLeft);
        strokeOutline(NSMakeRect(24, 2, 9, 16));
        if (isfinite(fraction)) {
            [NSColor.blackColor setFill];
            NSRectFill(NSMakeRect(25, 3, 7, round(14 * fraction)));
        }
    });
}

static NSImage *networkImage(NSString *temperature, NSString *up, NSString *down) {
    return templateImage(100, ^{
        NSFont *rate = [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightMedium];
        drawText(temperature, NSMakeRect(0, 3, 34, 14),
                 [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium], NSTextAlignmentCenter);
        drawText(@"↑", NSMakeRect(40, 10, 9, 11), rate, NSTextAlignmentLeft);
        drawText(@"↓", NSMakeRect(40, 0, 9, 11), rate, NSTextAlignmentLeft);
        drawText(up, NSMakeRect(50, 10, 50, 11), rate, NSTextAlignmentLeft);
        drawText(down, NSMakeRect(50, 0, 50, 11), rate, NSTextAlignmentLeft);
    });
}

static void addQuit(NSMenu *menu) {
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *quit = [menu addItemWithTitle:@"Quit PulseBar" action:@selector(terminate:) keyEquivalent:@"q"];
    quit.target = NSApp;
}

static NSStatusItem *widget(NSString *autosaveName, NSString *label, NSMenu *menu) {
    NSStatusItem *item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    item.autosaveName = autosaveName;
    item.menu = menu;
    item.button.imagePosition = NSImageOnly;
    [item.button setAccessibilityLabel:label];
    return item;
}

static void describeButton(NSStatusItem *item, NSString *details) {
    item.button.toolTip = details;
    [item.button setAccessibilityValue:details];
}

static NSString *sampleTime(void) {
    return [NSDateFormatter localizedStringFromDate:NSDate.date
        dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterMediumStyle];
}

static void setMenuHeading(NSMenuItem *item, NSString *title, NSString *status) {
    NSMutableAttributedString *heading = [[NSMutableAttributedString alloc] initWithString:title
        attributes:@{NSFontAttributeName:[NSFont boldSystemFontOfSize:NSFont.systemFontSize]}];
    if (status) {
        [heading appendAttributedString:[[NSAttributedString alloc] initWithString:[@"    " stringByAppendingString:status]
            attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:NSFont.smallSystemFontSize],
                         NSForegroundColorAttributeName:NSColor.secondaryLabelColor}]];
    }
    item.title = heading.string;
    item.attributedTitle = heading;
}

@interface PulseProcessMenu : NSMenu
@property(nonatomic, strong) NSMenuItem *totalRow;
@property(nonatomic, strong) NSMenuItem *pressureRow;
@property(nonatomic, strong) NSMenuItem *headingRow;
@property(nonatomic, copy) NSString *rankingTitle;
@property(nonatomic, strong) NSMutableArray<NSMenuItem *> *rankRows;
@property(nonatomic, copy) NSString *lastSampleText;
- (instancetype)initForCPU:(BOOL)cpu;
- (void)updateTitles:(const char *const *)titles count:(NSUInteger)count failed:(BOOL)failed;
@end

@implementation PulseProcessMenu
- (instancetype)initForCPU:(BOOL)cpu {
    self = [super initWithTitle:cpu ? @"CPU" : @"Memory"];
    if (self) {
        self.autoenablesItems = NO;
        self.totalRow = [self addItemWithTitle:self.title action:nil keyEquivalent:@""];
        if (!cpu) self.pressureRow = [self addItemWithTitle:@"Memory pressure" action:nil keyEquivalent:@""];
        [self addItem:NSMenuItem.separatorItem];
        self.rankingTitle = cpu ? @"Your top 10 CPU · 100% = one core" : @"Top 10 resident memory · your processes";
        self.headingRow = [self addItemWithTitle:self.rankingTitle action:nil keyEquivalent:@""];
        setMenuHeading(self.headingRow, self.rankingTitle, @"Sampling…");
        self.rankRows = [NSMutableArray new];
        addQuit(self);
    }
    return self;
}

- (void)updateTitles:(const char *const *)titles count:(NSUInteger)count failed:(BOOL)failed {
    if (titles) {
        while (self.rankRows.count < count) {
            NSMenuItem *row = [self insertItemWithTitle:@"" action:nil keyEquivalent:@""
                                                atIndex:[self indexOfItem:self.headingRow] + 1 + self.rankRows.count];
            [self.rankRows addObject:row];
        }
        for (NSUInteger i = 0; i < self.rankRows.count; i++) {
            NSMenuItem *row = self.rankRows[i];
            if (i < count) row.title = @(titles[i]);
            row.hidden = i >= count;
        }
        self.lastSampleText = [@"Last sampled " stringByAppendingString:sampleTime()];
    }
    if (failed) {
        setMenuHeading(self.headingRow, self.rankingTitle, self.lastSampleText
            ? [@"Refresh unavailable · " stringByAppendingString:self.lastSampleText] : @"Process data unavailable");
    } else if (!titles) {
        NSString *status = @"Measuring next interval…";
        if (self.lastSampleText) status = [NSString stringWithFormat:@"%@ · %@", status, self.lastSampleText];
        setMenuHeading(self.headingRow, self.rankingTitle, status);
    } else {
        setMenuHeading(self.headingRow, self.rankingTitle, self.lastSampleText);
    }
}
@end

@interface PulseMenu : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property(nonatomic) void *context;
@property(nonatomic) void (*refresh)(void *, bool);
@property(nonatomic) PulseProcessRefresh processes;
@property(nonatomic, strong) NSStatusItem *cpuItem;
@property(nonatomic, strong) NSStatusItem *memoryItem;
@property(nonatomic, strong) NSStatusItem *networkItem;
@property(nonatomic, strong) PulseProcessMenu *cpuMenu;
@property(nonatomic, strong) PulseProcessMenu *memoryMenu;
@property(nonatomic, strong) PulseProcessMenu *activeProcessMenu;
@property(nonatomic, strong) NSMenuItem *temperatureHeading;
@property(nonatomic, strong) NSMenuItem *networkHeading;
@property(nonatomic, strong) NSMenuItem *networkTemperatureRow;
@property(nonatomic, strong) NSMenuItem *uploadRow;
@property(nonatomic, strong) NSMenuItem *downloadRow;
@property(nonatomic, strong) NSMenuItem *interfacesRow;
@property(nonatomic, copy) NSString *upload;
@property(nonatomic, copy) NSString *download;
@property(nonatomic, copy) NSString *temperatureText;
@property(nonatomic, strong) NSTimer *timer;
@property(nonatomic, strong) NSTimer *temperatureTimer;
@property(nonatomic, strong) NSTimer *processTimer;
@property(nonatomic) NSTimeInterval nextProcessRead;
@property(nonatomic) NSTimeInterval systemInterval;
@property(nonatomic) NSTimeInterval temperatureInterval;
@property(nonatomic) NSTimeInterval processInterval;
- (void)updateNetworkButton;
@end

@implementation PulseMenu
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    NSMenu *network = [[NSMenu alloc] initWithTitle:@"Temperature and network"];
    network.autoenablesItems = NO;
    self.temperatureHeading = [network addItemWithTitle:@"" action:nil keyEquivalent:@""];
    setMenuHeading(self.temperatureHeading, @"Temperature", nil);
    self.networkTemperatureRow = [network addItemWithTitle:@"" action:nil keyEquivalent:@""];
    [network addItem:NSMenuItem.separatorItem];
    self.networkHeading = [network addItemWithTitle:@"" action:nil keyEquivalent:@""];
    setMenuHeading(self.networkHeading, @"Network", nil);
    self.uploadRow = [network addItemWithTitle:@"" action:nil keyEquivalent:@""];
    self.downloadRow = [network addItemWithTitle:@"" action:nil keyEquivalent:@""];
    self.interfacesRow = [network addItemWithTitle:@"" action:nil keyEquivalent:@""];
    addQuit(network);

    // Reuse the former combined item's saved position for the rightmost widget.
    NSString *positionKey = @"NSStatusItem Preferred Position PulseBar";
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults objectForKey:positionKey] == nil) [defaults setInteger:0 forKey:positionKey];
    self.networkItem = widget(@"PulseBar", @"PulseBar temperature and network", network);
    self.memoryMenu = [[PulseProcessMenu alloc] initForCPU:NO];
    self.memoryMenu.delegate = self;
    self.memoryItem = widget(@"PulseBar.Memory", @"PulseBar memory", self.memoryMenu);
    self.cpuMenu = [[PulseProcessMenu alloc] initForCPU:YES];
    self.cpuMenu.delegate = self;
    self.cpuItem = widget(@"PulseBar.CPU", @"PulseBar CPU", self.cpuMenu);

    self.temperatureText = @"—°C";
    self.refresh(self.context, true);
    [self refreshTemperature];
    self.timer = [NSTimer timerWithTimeInterval:self.systemInterval repeats:YES block:^(__unused NSTimer *timer) {
        self.refresh(self.context, false);
    }];
    self.timer.tolerance = 0.25;
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
    self.temperatureTimer = [NSTimer timerWithTimeInterval:self.temperatureInterval repeats:YES block:^(__unused NSTimer *timer) {
        [self refreshTemperature];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.temperatureTimer forMode:NSRunLoopCommonModes];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(didWake:)
        name:NSWorkspaceDidWakeNotification object:nil];
}

- (void)scheduleProcessRead {
    // Both lists share one monotonic deadline, including across closes and switches.
    NSTimeInterval delay = MAX(0, self.nextProcessRead - NSProcessInfo.processInfo.systemUptime);
    self.processTimer = [NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
        if (timer != self.processTimer || !self.activeProcessMenu) return;
        self.nextProcessRead = NSProcessInfo.processInfo.systemUptime + self.processInterval;
        self.processes(self.context, self.activeProcessMenu == self.cpuMenu);
        if (timer == self.processTimer) [self scheduleProcessRead];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.processTimer forMode:NSRunLoopCommonModes];
}

- (void)menuWillOpen:(NSMenu *)menu {
    if (menu == self.activeProcessMenu) return;
    if (menu != self.cpuMenu && menu != self.memoryMenu) return;
    [self.processTimer invalidate];
    self.activeProcessMenu = (PulseProcessMenu *)menu;
    [self scheduleProcessRead];
}

- (void)menuDidClose:(NSMenu *)menu {
    if (menu != self.activeProcessMenu) return;
    [self.processTimer invalidate];
    self.processTimer = nil;
    self.activeProcessMenu = nil;
}

- (void)refreshTemperature {
    double celsius = pulse_cpu_die_max();
    NSString *detail = @"CPU die max    Unavailable";
    self.temperatureText = @"—°C";
    if (isfinite(celsius)) {
        self.temperatureText = [NSString stringWithFormat:@"%.0f°C", celsius];
        detail = [NSString stringWithFormat:@"CPU die max    %.1f °C", celsius];
        setMenuHeading(self.temperatureHeading, @"Temperature", [@"Last updated " stringByAppendingString:sampleTime()]);
    }
    self.networkTemperatureRow.title = detail;
    [self updateNetworkButton];
}

- (void)updateNetworkButton {
    self.networkItem.button.image = networkImage(self.temperatureText, self.upload, self.download);
    describeButton(self.networkItem, [@[self.networkTemperatureRow.title, self.uploadRow.title,
        self.downloadRow.title, self.interfacesRow.title] componentsJoinedByString:@"\n"]);
}

- (void)didWake:(NSNotification *)notification {
    (void)notification;
    self.refresh(self.context, true);
    [self refreshTemperature];
    self.timer.fireDate = [NSDate dateWithTimeIntervalSinceNow:self.systemInterval];
    self.temperatureTimer.fireDate = [NSDate dateWithTimeIntervalSinceNow:self.temperatureInterval];
}
@end

void pulse_update_process_list(const char *const *titles, uintptr_t count, bool failed) {
    PulseMenu *view = (PulseMenu *)NSApp.delegate;
    [view.activeProcessMenu updateTitles:titles count:count failed:failed];
}

void pulse_update(const char *memory, double memory_fraction, const char *pressure, const char *cpu,
                  const double *history, uintptr_t history_count,
                  const char *upload, const char *download, const char *interfaces, bool has_network_rates) {
    PulseMenu *view = (PulseMenu *)NSApp.delegate;
    NSMutableArray *samples = [NSMutableArray arrayWithCapacity:history_count];
    for (uintptr_t i = 0; i < history_count; i++) [samples addObject:@(history[i])];
    view.cpuMenu.totalRow.title = [@"CPU (all cores)    " stringByAppendingString:@(cpu)];
    view.cpuItem.button.image = cpuImage(samples);
    describeButton(view.cpuItem, view.cpuMenu.totalRow.title);
    view.memoryMenu.totalRow.title = [@"Memory    " stringByAppendingString:@(memory)];
    view.memoryMenu.pressureRow.title = [@"Memory pressure    " stringByAppendingString:@(pressure)];
    view.memoryItem.button.image = memoryImage(memory_fraction);
    describeButton(view.memoryItem, [@[view.memoryMenu.totalRow.title, view.memoryMenu.pressureRow.title]
        componentsJoinedByString:@"\n"]);
    view.upload = @(upload);
    view.download = @(download);
    view.uploadRow.title = [@"Upload    " stringByAppendingString:view.upload];
    view.downloadRow.title = [@"Download    " stringByAppendingString:view.download];
    view.interfacesRow.title = [@"Interfaces    " stringByAppendingString:@(interfaces)];
    if (has_network_rates) {
        setMenuHeading(view.networkHeading, @"Network", [@"Last updated " stringByAppendingString:sampleTime()]);
    }
    [view updateNetworkButton];
}

void pulse_run(void *context, void (*refresh)(void *, bool), PulseProcessRefresh processes,
               double system_interval, double temperature_interval, double process_interval) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) PulseMenu *view = [PulseMenu new];
        view.context = context;
        view.refresh = refresh;
        view.processes = processes;
        view.systemInterval = system_interval;
        view.temperatureInterval = temperature_interval;
        view.processInterval = process_interval;
        app.delegate = view;
        [app run];
    }
}
