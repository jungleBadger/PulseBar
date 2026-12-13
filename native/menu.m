#import <AppKit/AppKit.h>
#import "performance.h"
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
    // AppKit can snapshot each status item several times. Draw the small template once at Retina scale.
    NSSize size = NSMakeSize(width, 20);
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:(NSInteger)width * 2 pixelsHigh:40 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
        isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    NSAffineTransform *scale = [NSAffineTransform transform];
    [scale scaleBy:2];
    [scale concat];
    draw();
    [NSGraphicsContext restoreGraphicsState];
    bitmap.size = size;
    NSImage *image = [[NSImage alloc] initWithSize:size];
    [image addRepresentation:bitmap];
    image.template = YES;
    return image;
}

static NSImage *cpuImage(NSData *heights) {
    return templateImage(70, ^{
        drawText(@"CPU", NSMakeRect(0, 4, 18, 11), [NSFont systemFontOfSize:8 weight:NSFontWeightSemibold],
                 NSTextAlignmentLeft);
        NSRect graph = NSMakeRect(20, 3, 50, 14);
        strokeOutline(graph);
        [NSColor.blackColor setFill];
        CGFloat x = NSMaxX(graph) - 1 - 2 * (NSInteger)heights.length;
        const uint8_t *bars = heights.bytes;
        for (NSUInteger i = 0; i < heights.length; i++) {
            if (bars[i]) NSRectFill(NSMakeRect(x, NSMinY(graph) + 1, 1.5, bars[i]));
            x += 2;
        }
    });
}

static const NSInteger memoryUnavailable = -1;

static NSImage *memoryImage(NSInteger height) {
    return templateImage(33, ^{
        drawText(@"MEM", NSMakeRect(0, 4, 23, 11), [NSFont systemFontOfSize:8 weight:NSFontWeightSemibold],
                 NSTextAlignmentLeft);
        strokeOutline(NSMakeRect(24, 2, 9, 16));
        [NSColor.blackColor setFill];
        if (height == memoryUnavailable) {
            NSRectFill(NSMakeRect(26, 9, 5, 2));
        } else if (height > 0) {
            NSRectFill(NSMakeRect(25, 3, 7, height));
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

static void addActions(NSMenu *menu, id target) {
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *open = [menu addItemWithTitle:@"Open Performance…" action:@selector(openPerformance:) keyEquivalent:@""];
    open.target = target;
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
    if ([item.button.toolTip isEqualToString:details]) return;
    item.button.toolTip = details;
    [item.button setAccessibilityValue:details];
}

static void setTitle(NSMenuItem *item, NSString *title) {
    if (![item.title isEqualToString:title]) item.title = title;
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

static void showUpdated(NSMenuItem *heading, NSString *title, NSDate *date) {
    if (heading.representedObject == date) return;
    heading.representedObject = date;
    NSString *time = date ? [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterShortStyle
        timeStyle:NSDateFormatterMediumStyle] : nil;
    setMenuHeading(heading, title, time ? [@"Last updated " stringByAppendingString:time] : nil);
}

@interface PulseProcessMenu : NSMenu <NSMenuDelegate>
@property(nonatomic, strong) NSMenuItem *totalRow;
@property(nonatomic, strong) NSMenuItem *pressureRow;
@property(nonatomic, strong) NSMenuItem *headingRow;
@property(nonatomic, copy) NSString *rankingTitle;
@property(nonatomic, strong) NSMutableArray<NSMenuItem *> *rankRows;
@property(nonatomic, copy) NSString *lastSampleText;
@property(nonatomic, weak) NSMenu *openDetails;
@property(nonatomic, copy) NSArray<NSArray<NSString *> *> *pendingGroups;
@property(nonatomic, copy) NSString *pendingStatus;
- (instancetype)initForCPU:(BOOL)cpu;
- (void)updateGroups:(NSArray<NSArray<NSString *> *> *)groups failed:(BOOL)failed;
@end

@implementation PulseProcessMenu
- (instancetype)initForCPU:(BOOL)cpu {
    self = [super initWithTitle:cpu ? @"CPU" : @"Memory"];
    if (self) {
        self.autoenablesItems = NO;
        self.totalRow = [self addItemWithTitle:self.title action:nil keyEquivalent:@""];
        if (!cpu) self.pressureRow = [self addItemWithTitle:@"Memory pressure" action:nil keyEquivalent:@""];
        [self addItem:NSMenuItem.separatorItem];
        self.rankingTitle = cpu ? @"Your top 10 by CPU · 100% = one core" : @"Your top 10 by resident memory";
        self.headingRow = [self addItemWithTitle:self.rankingTitle action:nil keyEquivalent:@""];
        setMenuHeading(self.headingRow, self.rankingTitle, @"Sampling…");
        self.rankRows = [NSMutableArray new];
    }
    return self;
}

- (void)applyPending {
    if (self.openDetails || !self.pendingStatus) return;
    NSArray<NSArray<NSString *> *> *groups = self.pendingGroups;
    if (groups) {
        while (self.rankRows.count < groups.count) {
            NSMenuItem *row = [self insertItemWithTitle:@"" action:nil keyEquivalent:@""
                                                atIndex:[self indexOfItem:self.headingRow] + 1 + self.rankRows.count];
            [self.rankRows addObject:row];
        }
        for (NSUInteger i = 0; i < self.rankRows.count; i++) {
            NSMenuItem *row = self.rankRows[i];
            row.hidden = i >= groups.count;
            if (row.hidden) { row.representedObject = nil; row.submenu = nil; continue; }

            NSArray<NSString *> *group = groups[i];
            setTitle(row, group.firstObject);
            if (group.count == 1) { row.representedObject = nil; row.submenu = nil; continue; }
            row.representedObject = group;
            if (!row.submenu) {
                NSMenu *details = [[NSMenu alloc] initWithTitle:row.title];
                details.autoenablesItems = NO;
                details.delegate = self;
                row.submenu = details;
            }
        }
    }
    setMenuHeading(self.headingRow, self.rankingTitle, self.pendingStatus);
    self.pendingGroups = nil;
    self.pendingStatus = nil;
}

- (void)updateGroups:(NSArray<NSArray<NSString *> *> *)groups failed:(BOOL)failed {
    if (groups) {
        self.pendingGroups = groups;
        self.lastSampleText = [@"Last sampled " stringByAppendingString:sampleTime()];
        self.pendingStatus = self.lastSampleText;
    } else {
        NSString *status = failed ? @"Refresh unavailable" : @"Measuring next interval…";
        self.pendingStatus = self.lastSampleText
            ? [NSString stringWithFormat:@"%@ · %@", status, self.lastSampleText] : status;
    }
    [self applyPending];
}

- (void)showFirstCPUEstimate:(NSTimeInterval)seconds {
    if (self.lastSampleText) return;
    NSString *status = seconds < 1 ? @"First CPU ranking due now…" :
        [NSString stringWithFormat:@"First CPU ranking in about %.0f s", ceil(seconds)];
    setMenuHeading(self.headingRow, self.rankingTitle, status);
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    NSInteger index = [self indexOfItemWithSubmenu:menu];
    if (index < 0) return;
    NSMenuItem *row = [self itemAtIndex:index];
    NSArray<NSString *> *group = row.representedObject;
    if (!group) return;
    row.representedObject = nil;
    menu.title = row.title;
    while (menu.numberOfItems > (NSInteger)group.count - 1)
        [menu removeItemAtIndex:menu.numberOfItems - 1];
    for (NSUInteger j = 1; j < group.count; j++) {
        if (j > (NSUInteger)menu.numberOfItems) [menu addItemWithTitle:group[j] action:nil keyEquivalent:@""];
        else setTitle([menu itemAtIndex:j - 1], group[j]);
    }
}

// Keep the group under the pointer stable while a person inspects its PIDs.
- (void)menuWillOpen:(NSMenu *)menu { self.openDetails = menu; }

- (void)menuDidClose:(NSMenu *)menu {
    if (menu != self.openDetails) return;
    self.openDetails = nil;
    // Let AppKit finish closing the submenu before its parent rows can move.
    dispatch_async(dispatch_get_main_queue(), ^{ [self applyPending]; });
}
@end

@interface PulseMenu : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property(nonatomic, strong) PulsePerformance *performance;
@property(nonatomic) double temperatureReading;
@property(nonatomic) BOOL sampledTemperature;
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
@property(nonatomic, copy) NSString *renderedTemperature;
@property(nonatomic, copy) NSString *cpuDetail;
@property(nonatomic, copy) NSString *memoryDetail;
@property(nonatomic, copy) NSString *pressureDetail;
@property(nonatomic, copy) NSString *temperatureDetail;
@property(nonatomic, copy) NSString *interfaceDetail;
@property(nonatomic, copy) NSData *cpuHeights;
@property(nonatomic) NSInteger memoryHeight;
@property(nonatomic, strong) NSDate *lastNetworkUpdate;
@property(nonatomic, strong) NSDate *lastTemperatureUpdate;
@property(nonatomic) BOOL trackingNetwork;
@property(nonatomic, strong) NSTimer *timer;
@property(nonatomic) NSTimeInterval nextTemperatureRead;
@property(nonatomic, strong) NSTimer *processTimer;
@property(nonatomic) NSTimeInterval nextProcessRead;
@property(nonatomic) NSTimeInterval firstCPUBaselineDue;
@property(nonatomic) NSTimeInterval firstCPURankingAt;
@property(nonatomic) NSTimeInterval systemInterval;
@property(nonatomic) NSTimeInterval temperatureInterval;
@property(nonatomic) NSTimeInterval processInterval;
- (void)updateNetworkButton:(BOOL)imageChanged;
- (void)showLatestReadings:(NSMenu *)menu;
@end

@implementation PulseMenu
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    NSMenu *main = [NSMenu new];
    NSMenuItem *windowCommands = [main addItemWithTitle:@"Window" action:nil keyEquivalent:@""];
    windowCommands.submenu = [[NSMenu alloc] initWithTitle:@"Window"];
    [windowCommands.submenu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
    NSApp.mainMenu = main;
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

    // Reuse the former combined item's saved position for the rightmost widget.
    NSString *positionKey = @"NSStatusItem Preferred Position PulseBar";
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults objectForKey:positionKey] == nil) [defaults setInteger:0 forKey:positionKey];
    self.networkItem = widget(@"PulseBar", @"PulseBar temperature and network", network);
    network.delegate = self;
    self.memoryMenu = [[PulseProcessMenu alloc] initForCPU:NO];
    self.memoryMenu.delegate = self;
    self.memoryItem = widget(@"PulseBar.Memory", @"PulseBar memory", self.memoryMenu);
    self.cpuMenu = [[PulseProcessMenu alloc] initForCPU:YES];
    self.cpuMenu.delegate = self;
    self.cpuItem = widget(@"PulseBar.CPU", @"PulseBar CPU", self.cpuMenu);

    self.performance = [PulsePerformance new];
    for (NSMenu *menu in @[self.cpuMenu, self.memoryMenu, network]) addActions(menu, self);
    self.timer = [NSTimer timerWithTimeInterval:self.systemInterval repeats:YES block:^(__unused NSTimer *timer) {
        [self refreshMeters:NO];
    }];
    self.timer.tolerance = 0.25;
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
    [self refreshMeters:YES];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(didWake:)
        name:NSWorkspaceDidWakeNotification object:nil];
}

- (IBAction)openPerformance:(id)sender {
    (void)sender;
    [self.performance showWindow];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    (void)app; (void)visible;
    [self.performance showWindow];
    return NO;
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

- (void)estimateFirstCPURanking {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval next = MAX(now, self.nextProcessRead);
    // Match the sampler's one-second allowance for run-loop jitter.
    BOOL hasBaseline = self.firstCPUBaselineDue > 0 && next <= self.firstCPUBaselineDue + 1;
    self.firstCPURankingAt = next + (hasBaseline ? 0 : self.processInterval);
    [self.cpuMenu showFirstCPUEstimate:self.firstCPURankingAt - now];
}

- (void)menuWillOpen:(NSMenu *)menu {
    if (menu == self.networkItem.menu) { self.trackingNetwork = YES; return; }
    if (menu == self.activeProcessMenu) return;
    if (menu != self.cpuMenu && menu != self.memoryMenu) return;
    [self.processTimer invalidate];
    self.activeProcessMenu = (PulseProcessMenu *)menu;
    if (menu == self.cpuMenu && !self.cpuMenu.lastSampleText) [self estimateFirstCPURanking];
    [self scheduleProcessRead];
}

- (void)showLatestReadings:(NSMenu *)menu {
    if (!self.interfaceDetail) return; // The first overall sample initializes the display strings.
    if (menu == self.cpuMenu) {
        setTitle(self.cpuMenu.totalRow, self.cpuDetail);
        if (self.firstCPURankingAt > 0 && self.activeProcessMenu == self.cpuMenu)
            [self.cpuMenu showFirstCPUEstimate:self.firstCPURankingAt - NSProcessInfo.processInfo.systemUptime];
    } else if (menu == self.memoryMenu) {
        setTitle(self.memoryMenu.totalRow, self.memoryDetail);
        setTitle(self.memoryMenu.pressureRow, self.pressureDetail);
    } else if (menu == self.networkItem.menu) {
        setTitle(self.networkTemperatureRow, self.temperatureDetail);
        setTitle(self.uploadRow, [@"Upload    " stringByAppendingString:self.upload]);
        setTitle(self.downloadRow, [@"Download    " stringByAppendingString:self.download]);
        setTitle(self.interfacesRow, self.interfaceDetail);
        showUpdated(self.networkHeading, @"Network", self.lastNetworkUpdate);
        showUpdated(self.temperatureHeading, @"Temperature", self.lastTemperatureUpdate);
    }
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [self showLatestReadings:menu];
}

- (void)menuDidClose:(NSMenu *)menu {
    if (menu == self.networkItem.menu) { self.trackingNetwork = NO; return; }
    if (menu != self.activeProcessMenu) return;
    [self.processTimer invalidate];
    self.processTimer = nil;
    self.activeProcessMenu = nil;
}

- (void)refreshTemperature {
    double celsius = pulse_cpu_die_max();
    self.temperatureReading = celsius;
    NSString *detail = @"CPU die max    Unavailable";
    NSString *text = @"—°C";
    if (isfinite(celsius)) {
        text = [NSString stringWithFormat:@"%.0f°C", celsius];
        detail = [NSString stringWithFormat:@"CPU die max    %.1f °C", celsius];
        self.lastTemperatureUpdate = NSDate.date;
    }
    self.temperatureText = text;
    self.temperatureDetail = detail;
}

- (void)refreshMeters:(BOOL)reset {
    // Temperature is due every other overall tick. Read it first so the shared status item draws once.
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (reset) [self.performance resetHistory];
    self.sampledTemperature = reset || now + self.timer.tolerance >= self.nextTemperatureRead;
    if (self.sampledTemperature) {
        [self refreshTemperature];
        self.nextTemperatureRead = reset ? now + self.temperatureInterval : self.nextTemperatureRead + self.temperatureInterval;
        if (self.nextTemperatureRead <= now) self.nextTemperatureRead = now + self.temperatureInterval;
    }
    self.refresh(self.context, reset);
}

- (void)updateNetworkButton:(BOOL)imageChanged {
    if (imageChanged || ![self.temperatureText isEqualToString:self.renderedTemperature]) {
        self.networkItem.button.image = networkImage(self.temperatureText, self.upload, self.download);
        self.renderedTemperature = self.temperatureText;
    }
    if (self.trackingNetwork) [self showLatestReadings:self.networkItem.menu];
    describeButton(self.networkItem, [NSString stringWithFormat:@"%@\nUpload    %@\nDownload    %@\n%@",
        self.temperatureDetail ?: @"CPU die max    Unavailable", self.upload, self.download, self.interfaceDetail]);
}

- (void)didWake:(NSNotification *)notification {
    (void)notification;
    self.firstCPUBaselineDue = 0;
    self.firstCPURankingAt = 0;
    [self refreshMeters:YES];
    self.timer.fireDate = [NSDate dateWithTimeIntervalSinceNow:self.systemInterval];
}
@end

void pulse_update_process_list(const char *const *titles, const uintptr_t *detail_counts,
                               uintptr_t group_count, bool failed, bool has_baseline) {
    PulseMenu *view = (PulseMenu *)NSApp.delegate;
    // A Memory scan can also supply the first observation for the CPU ranking.
    view.firstCPUBaselineDue = has_baseline ? view.nextProcessRead : 0;
    if (!titles || !detail_counts) {
        [view.activeProcessMenu updateGroups:nil failed:failed];
        if (view.activeProcessMenu == view.cpuMenu && !view.cpuMenu.lastSampleText) {
            if (failed) view.firstCPURankingAt = 0;
            else [view estimateFirstCPURanking];
        }
        return;
    }
    if (view.activeProcessMenu == view.cpuMenu) view.firstCPURankingAt = 0;
    NSMutableArray *groups = [NSMutableArray arrayWithCapacity:group_count];
    for (uintptr_t i = 0; i < group_count; i++) {
        NSMutableArray *group = [NSMutableArray arrayWithCapacity:detail_counts[i] + 1];
        for (uintptr_t j = 0; j <= detail_counts[i]; j++) {
            [group addObject:@(*titles)];
            titles++;
        }
        [groups addObject:group];
    }
    [view.activeProcessMenu updateGroups:groups failed:failed];
}

void pulse_update(const char *memory, double memory_fraction, const char *pressure, const char *cpu,
                  const double *history, uintptr_t history_count,
                  const char *upload, const char *download, const char *interfaces,
                  double upload_rate, double download_rate) {
    PulseMenu *view = (PulseMenu *)NSApp.delegate;
    NSMutableData *heights = [NSMutableData dataWithLength:history_count];
    uint8_t *bars = heights.mutableBytes;
    for (uintptr_t i = 0; i < history_count; i++)
        bars[i] = isfinite(history[i]) ? (uint8_t)MAX(1, round(12 * history[i])) : 0;
    view.cpuDetail = [@"CPU (all cores)    " stringByAppendingString:@(cpu)];
    if (![heights isEqualToData:view.cpuHeights]) {
        view.cpuHeights = heights;
        view.cpuItem.button.image = cpuImage(heights);
    }
    describeButton(view.cpuItem, view.cpuDetail);
    view.memoryDetail = [@"Memory    " stringByAppendingString:@(memory)];
    view.pressureDetail = [@"Memory pressure    " stringByAppendingString:@(pressure)];
    if (view.activeProcessMenu) [view showLatestReadings:view.activeProcessMenu];
    NSInteger height = isfinite(memory_fraction) ? lround(14 * memory_fraction) : memoryUnavailable;
    if (!view.memoryItem.button.image || height != view.memoryHeight) {
        view.memoryHeight = height;
        view.memoryItem.button.image = memoryImage(height);
    }
    describeButton(view.memoryItem, [@[view.memoryDetail, view.pressureDetail]
        componentsJoinedByString:@"\n"]);
    NSString *up = @(upload), *down = @(download);
    BOOL changed = ![up isEqualToString:view.upload] || ![down isEqualToString:view.download];
    view.upload = up;
    view.download = down;
    view.interfaceDetail = [@"Interfaces    " stringByAppendingString:@(interfaces)];
    if (isfinite(upload_rate) && isfinite(download_rate)) {
        view.lastNetworkUpdate = NSDate.date;
    }
    [view updateNetworkButton:changed];
    PulseSample sample = {
        .time = NSProcessInfo.processInfo.systemUptime, .wallTime = NSDate.timeIntervalSinceReferenceDate,
        .cpu = history_count ? history[history_count - 1] : NAN,
        .memory = memory_fraction, .upload = upload_rate, .download = download_rate,
        .temperature = view.sampledTemperature ? view.temperatureReading : NAN,
        .temperatureSampled = view.sampledTemperature
    };
    [view.performance record:sample memoryLabel:@(memory) pressure:@(pressure)];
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
