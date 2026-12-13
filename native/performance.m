#import "performance.h"
#include <math.h>
#include <string.h>

static const NSTimeInterval span = 120;
static const NSTimeInterval hoverRadius = 3;
// At five seconds per tick the window spans at most 25 readings, plus timer jitter.
enum { capacity = 32 };
typedef struct {
    PulseSample samples[capacity];
    NSUInteger count;
} History;

static void append(History *history, PulseSample sample) {
    NSUInteger skip = history->count == capacity ? 1 : 0;
    while (skip < history->count && sample.time - history->samples[skip].time > span) skip++;
    if (skip) {
        history->count -= skip;
        memmove(history->samples, history->samples + skip, history->count * sizeof(sample));
    }
    history->samples[history->count++] = sample;
}

typedef NS_ENUM(NSUInteger, Metric) { CPU, Memory, Network, Temperature, MetricCount };
typedef NS_ENUM(NSUInteger, Series) { Busy, Used, Upload, Download, Die };

static double reading(PulseSample s, Series series) {
    switch (series) {
        case Busy: return 100 * s.cpu;
        case Used: return 100 * s.memory;
        case Upload: return s.upload;
        case Download: return s.download;
        case Die: return s.temperature;
    }
}

static NSString *rate(double bytes) {
    if (!isfinite(bytes)) return @"—";
    NSArray *units = @[@"B/s", @"KB/s", @"MB/s", @"GB/s", @"TB/s"];
    NSUInteger unit = 0;
    while (bytes >= 1000 && unit + 1 < units.count) { bytes /= 1000; unit++; }
    return [NSString stringWithFormat:bytes >= 10 || !unit ? @"%.0f %@" : @"%.1f %@", bytes, units[unit]];
}

static NSString *metricName(Metric metric) {
    return @[@"CPU", @"Memory", @"Network", @"CPU die temperature"][metric];
}

static NSString *pressureName(PulsePressure pressure) {
    return @[@"Unavailable", @"Normal", @"Warning", @"Critical"][pressure];
}

static NSString *clockTime(PulseSample sample) {
    return [NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSinceReferenceDate:sample.wallTime]
        dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle];
}

static NSString *valueText(Series series, double value) {
    if (!isfinite(value)) return @"Unavailable";
    if (series == Upload || series == Download) return rate(value);
    return [NSString stringWithFormat:series == Die ? @"%.1f °C" : @"%.0f%%", value];
}

static NSString *sampleText(Metric metric, PulseSample s) {
    switch (metric) {
        case CPU: return valueText(Busy, reading(s, Busy));
        case Memory: return [NSString stringWithFormat:@"%@ · Pressure %@", valueText(Used, reading(s, Used)), pressureName(s.pressure)];
        case Network: return [NSString stringWithFormat:@"Upload %@, download %@", rate(s.upload), rate(s.download)];
        case Temperature: return valueText(Die, s.temperature);
        case MetricCount: return @"";
    }
}

static NSInteger nearestIndex(const History *history, NSTimeInterval time) {
    if (!isfinite(time) || !history->count) return -1;
    NSUInteger best = 0;
    for (NSUInteger i = 1; i < history->count; i++)
        if (fabs(history->samples[i].time - time) <= fabs(history->samples[best].time - time)) best = i;
    return (NSInteger)best;
}

static NSInteger hoverIndex(const History *history, NSTimeInterval offset) {
    if (!history->count) return -1;
    NSTimeInterval time = history->samples[history->count - 1].time - offset;
    if (time < history->samples[0].time) return -1;
    NSInteger i = nearestIndex(history, time);
    return i >= 0 && fabs(history->samples[i].time - time) <= hoverRadius ? i : -1;
}

static BOOL includesSample(Metric metric, PulseSample sample) {
    return metric != Temperature || sample.temperatureSampled;
}

static double ceilingFor(Metric metric, const History *history) {
    if (metric == CPU || metric == Memory) return 100;
    double peak = metric == Temperature ? 100 : 1;
    for (NSUInteger i = 0; i < history->count; i++) {
        PulseSample s = history->samples[i];
        peak = fmax(peak, metric == Network ? fmax(s.upload, s.download) : s.temperature);
    }
    if (metric == Temperature) return 20 * ceil(peak / 20);
    double step = pow(10, floor(log10(peak)));
    return step * ceil(peak / step);
}

static void axisLabel(NSString *text, NSRect rect, NSTextAlignment alignment) {
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = alignment;
    [text drawInRect:rect withAttributes:@{NSParagraphStyleAttributeName:style,
        NSForegroundColorAttributeName:NSColor.secondaryLabelColor,
        NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightRegular]}];
}

@interface PulsePerformance (Inspection)
- (void)hoverAtOffset:(NSTimeInterval)offset;
- (void)endHover;
- (void)stepBy:(NSInteger)direction;
- (void)returnToLive;
@end

@interface PulseChart : NSView
@property(nonatomic) const History *history;
@property(nonatomic) Metric metric;
@property(nonatomic, weak) PulsePerformance *controller;
@property(nonatomic) NSTimeInterval markerTime;
@end

@implementation PulseChart {
    NSTrackingArea *_tracking;
    NSMutableDictionary<NSNumber *, NSAccessibilityElement *> *_axSamples;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isAccessibilityElement { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return [metricName(self.metric) stringByAppendingString:@" history"]; }
- (NSString *)accessibilityHelp { return @"Interact to read the individual samples in chronological order."; }

- (NSString *)peakForSeries:(Series)series {
    double peak = -INFINITY;
    NSUInteger index = 0;
    for (NSUInteger i = 0; i < self.history->count; i++) {
        PulseSample s = self.history->samples[i];
        if (series == Die && !s.temperatureSampled) continue;
        double value = reading(s, series);
        if (isfinite(value) && value > peak) { peak = value; index = i; }
    }
    if (!isfinite(peak)) return @"unavailable";
    return [NSString stringWithFormat:@"%@ at %@", valueText(series, peak), clockTime(self.history->samples[index])];
}

- (id)accessibilityValue {
    const History *h = self.history;
    if (!h || !h->count) return @"Waiting for samples";
    NSUInteger first = 0, last = h->count - 1;
    while (first < h->count && !includesSample(self.metric, h->samples[first])) first++;
    if (first == h->count) return @"Waiting for samples";
    while (last > first && !includesSample(self.metric, h->samples[last])) last--;
    NSString *range = [NSString stringWithFormat:@"Last two minutes. Recorded %@ to %@.",
        clockTime(h->samples[first]), clockTime(h->samples[last])];
    if (self.metric == Network) return [NSString stringWithFormat:@"%@ Peak upload %@. Peak download %@.",
        range, [self peakForSeries:Upload], [self peakForSeries:Download]];
    Series series = self.metric == CPU ? Busy : self.metric == Memory ? Used : Die;
    return [NSString stringWithFormat:@"%@ Peak %@.", range, [self peakForSeries:series]];
}

- (NSRect)plot {
    CGFloat bottom = self.metric == Temperature ? 31 : self.metric == Memory ? 24 : 13;
    return NSMakeRect(65, 6, self.bounds.size.width - 75, self.bounds.size.height - bottom);
}

- (NSArray *)accessibilityChildren {
    const History *h = self.history;
    if (!h || !h->count) return @[];
    // Preserve the identity of each navigable sample as the window advances.
    NSMutableDictionary *visible = [NSMutableDictionary dictionaryWithCapacity:h->count];
    NSMutableArray *children = [NSMutableArray arrayWithCapacity:h->count];
    NSRect plot = self.plot;
    NSTimeInterval end = h->samples[h->count - 1].time;
    for (NSUInteger i = 0; i < h->count; i++) {
        PulseSample s = h->samples[i];
        if (!includesSample(self.metric, s)) continue;
        NSNumber *key = @(s.time);
        NSAccessibilityElement *element = _axSamples[key];
        if (!element) {
            NSString *label = [NSString stringWithFormat:@"%@, %@", clockTime(s), sampleText(self.metric, s)];
            element = [NSAccessibilityElement accessibilityElementWithRole:NSAccessibilityStaticTextRole
                frame:NSZeroRect label:label parent:self];
        }
        CGFloat x = NSMaxX(plot) - (end - s.time) * plot.size.width / span;
        element.accessibilityFrameInParentSpace = NSMakeRect(x - 2, NSMinY(plot), 4, NSHeight(plot));
        visible[key] = element;
        [children addObject:element];
    }
    _axSamples = visible;
    return children;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = nil;
    if (NSIsEmptyRect(self.plot)) return;
    _tracking = [[NSTrackingArea alloc] initWithRect:self.plot
        options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveInKeyWindow
        owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseMoved:(NSEvent *)event {
    if (!self.history->count) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSRect plot = self.plot;
    if (NSIsEmptyRect(plot) || !NSPointInRect(point, plot)) { [self.controller endHover]; return; }
    [self.controller hoverAtOffset:(NSMaxX(plot) - point.x) * span / NSWidth(plot)];
}
- (void)mouseEntered:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseExited:(NSEvent *)event { (void)event; [self.controller endHover]; }
- (void)mouseDown:(NSEvent *)event { [self.window makeFirstResponder:self]; [self mouseMoved:event]; }

- (void)keyDown:(NSEvent *)event {
    NSString *chars = event.charactersIgnoringModifiers;
    if (chars.length == 1 && !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption))) {
        switch ([chars characterAtIndex:0]) {
            case NSLeftArrowFunctionKey: [self.controller stepBy:-1]; return;
            case NSRightArrowFunctionKey: [self.controller stepBy:1]; return;
            case 0x1b: [self.controller returnToLive]; return;
        }
    }
    [super keyDown:event];
}

- (void)drawPressure:(NSRect)plot end:(NSTimeInterval)end {
    BOOL warning = NO, critical = NO;
    for (NSUInteger i = 0; i < self.history->count; i++) {
        PulseSample s = self.history->samples[i];
        if (s.pressure != PulsePressureWarning && s.pressure != PulsePressureCritical) continue;
        BOOL severe = s.pressure == PulsePressureCritical;
        critical |= severe; warning |= !severe;
        CGFloat x = NSMaxX(plot) - (end - s.time) * NSWidth(plot) / span;
        NSColor *color = severe ? NSColor.systemRedColor : NSColor.systemOrangeColor;
        [color setFill];
        CGFloat y = NSMaxY(plot) - 4;
        // Match nearest-sample inspection on each side, leaving sampling gaps unshaded.
        NSTimeInterval left = i ? MIN(hoverRadius, (s.time - self.history->samples[i-1].time) / 2) : 0;
        NSTimeInterval right = i + 1 < self.history->count
            ? MIN(hoverRadius, (self.history->samples[i+1].time - s.time) / 2) : 0;
        if (left + right > 0) {
            CGFloat scale = NSWidth(plot) / span;
            [[color colorWithAlphaComponent:0.2] setFill];
            NSRectFill(NSMakeRect(x - left * scale, NSMinY(plot), (left + right) * scale, NSHeight(plot)));
            [color setFill];
        }
        NSBezierPath *mark = [NSBezierPath bezierPath];
        [mark moveToPoint:NSMakePoint(x, y - 4)];
        [mark lineToPoint:NSMakePoint(x + 4, severe ? y : y + 3)];
        if (severe) [mark lineToPoint:NSMakePoint(x, y + 4)];
        [mark lineToPoint:NSMakePoint(x - 4, severe ? y : y + 3)];
        [mark closePath]; [mark fill];
    }
    if (warning || critical) {
        NSString *legend = warning && critical ? @"▲ Warning    ◆ Critical" : warning ? @"▲ Warning" : @"◆ Critical";
        axisLabel(legend, NSMakeRect(NSMinX(plot), NSMaxY(plot) + 1, NSWidth(plot), 14), NSTextAlignmentLeft);
    }
}

- (void)drawSeries:(Series)series plot:(NSRect)plot end:(NSTimeInterval)end
            ceiling:(double)maximum color:(NSColor *)color {
    NSBezierPath *line = [NSBezierPath bezierPath];
    NSBezierPath *points = [NSBezierPath bezierPath];
    NSTimeInterval previous = -INFINITY;
    for (NSUInteger i = 0; i < self.history->count; i++) {
        PulseSample s = self.history->samples[i];
        if (s.time < end - span || (series == Die && !s.temperatureSampled)) continue;
        double value = reading(s, series);
        if (!isfinite(value)) { previous = -INFINITY; continue; }
        NSPoint point = NSMakePoint(NSMaxX(plot) - (end - s.time) / span * plot.size.width,
            NSMaxY(plot) - value / maximum * plot.size.height);
        if (s.time - previous > (series == Die ? 15 : 7.5)) [line moveToPoint:point];
        else [line lineToPoint:point];
        [points appendBezierPathWithOvalInRect:NSMakeRect(point.x - 1.5, point.y - 1.5, 3, 3)];
        previous = s.time;
    }
    if (series == Upload) {
        CGFloat dash[] = {4, 3};
        [line setLineDash:dash count:2 phase:0];
    }
    line.lineWidth = 1.75;
    [color setStroke]; [line stroke];
    [color setFill]; [points fill];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    BOOL last = self.metric == Temperature;
    NSRect plot = self.plot;
    if (plot.size.width <= 0 || plot.size.height <= 0) return;
    double maximum = ceilingFor(self.metric, self.history);
    NSString *top = self.metric == Network ? rate(maximum) :
        [NSString stringWithFormat:self.metric == Temperature ? @"%.0f°C" : @"%.0f%%", maximum];
    axisLabel(top, NSMakeRect(0, 0, 58, 15), NSTextAlignmentRight);
    axisLabel(@"0", NSMakeRect(0, NSMaxY(plot) - 7, 58, 15), NSTextAlignmentRight);
    [NSColor.separatorColor setStroke];
    NSBezierPath *grid = [NSBezierPath bezierPath];
    for (NSUInteger i = 0; i < 5; i++) {
        CGFloat x = NSMinX(plot) + i * plot.size.width / 4;
        [grid moveToPoint:NSMakePoint(x, NSMinY(plot))]; [grid lineToPoint:NSMakePoint(x, NSMaxY(plot))];
    }
    [grid appendBezierPathWithRect:plot];
    grid.lineWidth = 0.5;
    [grid stroke];
    if (last) {
        CGFloat y = NSMaxY(plot) + 4;
        axisLabel(@"2 min ago", NSMakeRect(NSMinX(plot), y, 72, 16), NSTextAlignmentLeft);
        axisLabel(@"1 min ago", NSMakeRect(NSMidX(plot) - 36, y, 72, 16), NSTextAlignmentCenter);
        axisLabel(@"Now", NSMakeRect(NSMaxX(plot) - 40, y, 40, 16), NSTextAlignmentRight);
    }
    if (!self.history->count) return;
    NSTimeInterval end = self.history->samples[self.history->count - 1].time;
    if (self.metric == Memory) [self drawPressure:plot end:end];
    switch (self.metric) {
        case CPU: [self drawSeries:Busy plot:plot end:end ceiling:maximum color:NSColor.systemBlueColor]; break;
        case Memory: [self drawSeries:Used plot:plot end:end ceiling:maximum color:NSColor.systemPurpleColor]; break;
        case Network:
            [self drawSeries:Download plot:plot end:end ceiling:maximum color:NSColor.systemBlueColor];
            [self drawSeries:Upload plot:plot end:end ceiling:maximum color:NSColor.systemOrangeColor]; break;
        case Temperature: [self drawSeries:Die plot:plot end:end ceiling:maximum color:NSColor.systemOrangeColor]; break;
        case MetricCount: break;
    }
    if (isfinite(self.markerTime)) {
        CGFloat x = NSMaxX(plot) - (end - self.markerTime) * NSWidth(plot) / span;
        [NSColor.labelColor setStroke];
        [NSBezierPath strokeLineFromPoint:NSMakePoint(x, NSMinY(plot)) toPoint:NSMakePoint(x, NSMaxY(plot))];
    }
}
@end

@implementation PulsePerformance {
    History _history;
    NSString *_memory;
    NSTimeInterval _selectedTime;
    BOOL _hovering;
    NSTimeInterval _hoverOffset;
    NSWindow *_window;
    NSTextField *_inspection;
    NSTextField *_values[MetricCount];
    PulseChart *_charts[MetricCount];
}

- (void)resetHistory {
    _history.count = 0;
    _selectedTime = NAN;
    _hovering = NO;
}

- (void)record:(PulseSample)sample memoryLabel:(NSString *)memory pressure:(NSString *)pressure {
    if ([pressure isEqualToString:@"Normal"]) sample.pressure = PulsePressureNormal;
    else if ([pressure isEqualToString:@"Warning"]) sample.pressure = PulsePressureWarning;
    else if ([pressure isEqualToString:@"Critical"]) sample.pressure = PulsePressureCritical;
    else sample.pressure = PulsePressureUnknown;
    append(&_history, sample);
    _memory = memory;
    if (_hovering) {
        // A pointer follows its position in the rolling plot. Arrow keys pin a timestamp.
        NSInteger i = hoverIndex(&_history, _hoverOffset);
        _selectedTime = i >= 0 ? _history.samples[i].time : NAN;
    } else if (_selectedTime < _history.samples[0].time) {
        _selectedTime = NAN;
    }
    if (_window.visible && (_window.occlusionState & NSWindowOcclusionStateVisible)) {
        [self refreshDisplay];
        if (NSWorkspace.sharedWorkspace.voiceOverEnabled)
            for (NSUInteger i = 0; i < MetricCount; i++)
                NSAccessibilityPostNotification(_charts[i], NSAccessibilityLayoutChangedNotification);
    }
}

- (void)selectIndex:(NSInteger)index {
    NSTimeInterval time = index >= 0 ? _history.samples[index].time : NAN;
    if (time == _selectedTime || (!isfinite(time) && !isfinite(_selectedTime))) return;
    _selectedTime = time;
    [self refreshDisplay];
}

- (void)hoverAtOffset:(NSTimeInterval)offset {
    _hoverOffset = offset;
    _hovering = YES;
    [self selectIndex:hoverIndex(&_history, offset)];
}

- (void)endHover {
    if (_hovering) [self returnToLive];
}

- (void)returnToLive {
    _hovering = NO;
    [self selectIndex:-1];
}

- (void)stepBy:(NSInteger)direction {
    if (!_history.count) return;
    _hovering = NO;
    NSInteger last = (NSInteger)_history.count - 1;
    NSInteger from = isfinite(_selectedTime) ? nearestIndex(&_history, _selectedTime) : last;
    NSInteger next = MAX(0, from + direction);
    [self selectIndex:next > last ? -1 : next];
}

- (void)refreshDisplay {
    if (!_history.count || !_window) return;
    BOOL inspecting = isfinite(_selectedTime);
    NSInteger index = inspecting ? nearestIndex(&_history, _selectedTime) : (NSInteger)_history.count - 1;
    PulseSample s = _history.samples[index];
    NSString *hint = inspecting ? [NSString stringWithFormat:@"Sample at %@    ·    Esc to return to live", clockTime(s)]
        : @"Last 2 minutes    ·    Hover or use ← → to inspect";
    if (![_inspection.stringValue isEqualToString:hint]) _inspection.stringValue = hint;
    NSString *temperature = @"Unavailable";
    for (NSInteger i = index; i >= 0; i--) {
        PulseSample t = _history.samples[i];
        if (!t.temperatureSampled) continue;
        if (s.time - t.time <= 15) {
            temperature = sampleText(Temperature, t);
            if (inspecting) temperature = [NSString stringWithFormat:@"%@ at %@", temperature, clockTime(t)];
        }
        break;
    }
    NSArray *labels = @[sampleText(CPU, s),
        inspecting ? sampleText(Memory, s) : [NSString stringWithFormat:@"%@   ·   Pressure %@", _memory, pressureName(s.pressure)],
        [NSString stringWithFormat:@"↑ %@ (dashed)    ↓ %@ (solid)", rate(s.upload), rate(s.download)],
        temperature];
    for (NSUInteger i = 0; i < MetricCount; i++) {
        if (![_values[i].stringValue isEqualToString:labels[i]]) _values[i].stringValue = labels[i];
        _charts[i].markerTime = _selectedTime;
        _charts[i].needsDisplay = YES;
    }
}

- (void)createWindow {
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 680, 540)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    _window.title = @"PulseBar Performance";
    _window.subtitle = @"Last 2 minutes";
    _window.releasedWhenClosed = NO;
    _window.acceptsMouseMovedEvents = YES;
    _window.contentMinSize = NSMakeSize(540, 440);
    _window.delegate = self;
    NSView *content = _window.contentView;
    _inspection = [NSTextField labelWithString:@"Last 2 minutes"];
    _inspection.font = [NSFont systemFontOfSize:12];
    _inspection.textColor = NSColor.secondaryLabelColor;
    _inspection.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:_inspection];
    [_inspection.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20].active = YES;
    [_inspection.topAnchor constraintEqualToAnchor:content.topAnchor constant:10].active = YES;
    for (NSUInteger i = 0; i < MetricCount; i++) {
        NSTextField *name = [NSTextField labelWithString:metricName(i)];
        name.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
        NSTextField *value = [NSTextField labelWithString:@"—"];
        value.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
        _values[i] = value;
        PulseChart *chart = [PulseChart new];
        chart.metric = i; chart.history = &_history; chart.controller = self; chart.markerTime = NAN;
        _charts[i] = chart;
        for (NSView *view in @[name, value, chart]) {
            view.translatesAutoresizingMaskIntoConstraints = NO;
            [content addSubview:view];
        }
        [NSLayoutConstraint activateConstraints:@[
            [name.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
            [name.topAnchor constraintEqualToAnchor:i ? _charts[i-1].bottomAnchor : _inspection.bottomAnchor constant:8],
            [value.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-24],
            [value.leadingAnchor constraintGreaterThanOrEqualToAnchor:name.trailingAnchor constant:8],
            [value.firstBaselineAnchor constraintEqualToAnchor:name.firstBaselineAnchor],
            [chart.leadingAnchor constraintEqualToAnchor:name.leadingAnchor],
            [chart.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
            [chart.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:4]
        ]];
        if (i) [chart.heightAnchor constraintEqualToAnchor:_charts[0].heightAnchor
            constant:i == Temperature ? 18 : 0].active = YES;
    }
    [_charts[Temperature].bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-8].active = YES;
    [_window center];
}

- (void)showWindow {
    if (!_window) [self createWindow];
    [self refreshDisplay];
    if (_window.miniaturized) [_window deminiaturize:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:_charts[CPU]];
}

- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    _selectedTime = NAN;
    _hovering = NO;
}

- (void)windowDidChangeOcclusionState:(NSNotification *)notification {
    (void)notification;
    if (_window.occlusionState & NSWindowOcclusionStateVisible) [self refreshDisplay];
}
@end
