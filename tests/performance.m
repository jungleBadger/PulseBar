#import "performance.h"
#include <assert.h>
#include <math.h>

// Run this AppKit regression in a logged-in desktop session. It opens its own window.
static NSString *timeLabel(NSTimeInterval wall) {
    return [NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSinceReferenceDate:wall]
        dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle];
}

static NSView *chartNamed(NSView *content, NSString *name) {
    for (NSView *view in content.accessibilityChildren)
        if ([view.accessibilityLabel isEqualToString:name]) return view;
    return nil;
}

static BOOL hasText(NSView *content, NSString *part) {
    for (NSView *view in content.subviews)
        if ([view isKindOfClass:NSTextField.class] && [((NSTextField *)view).stringValue containsString:part]) return YES;
    return NO;
}

static void key(NSView *chart, unichar character) {
    NSString *text = [NSString stringWithCharacters:&character length:1];
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:chart.window.windowNumber context:nil characters:text
        charactersIgnoringModifiers:text isARepeat:NO keyCode:0];
    [chart keyDown:event];
}

static NSEvent *hover(NSView *chart, double secondsFromLeft) {
    [chart updateTrackingAreas];
    NSRect plot = chart.trackingAreas.lastObject.rect;
    assert(NSWidth(plot) > 0);
    NSPoint local = NSMakePoint(NSMinX(plot) + NSWidth(plot)*secondsFromLeft/120, NSMidY(plot));
    NSEvent *move = [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:[chart convertPoint:local toView:nil]
        modifierFlags:0 timestamp:0 windowNumber:chart.window.windowNumber context:nil eventNumber:1 clickCount:0 pressure:0];
    [chart mouseMoved:move];
    return move;
}

// Probe between the grid lines, away from the memory curve and the marker.
static void checkPressure(NSView *chart, double seconds, NSString *pressure, BOOL shaded) {
    NSEvent *move = hover(chart, seconds);
    NSRect plot = chart.trackingAreas.lastObject.rect;
    NSView *content = chart.window.contentView;
    if (pressure) {
        assert(hasText(content, @"Sample at "));
        assert(hasText(content, [@"Pressure " stringByAppendingString:pressure]));
    } else {
        assert(hasText(content, @"Hover"));
    }
    [chart mouseExited:move];
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:ceil(NSWidth(chart.bounds)) pixelsHigh:ceil(NSHeight(chart.bounds))
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    [chart drawRect:chart.bounds];
    [NSGraphicsContext restoreGraphicsState];
    NSInteger x = floor(NSMinX(plot) + NSWidth(plot)*seconds/120);
    assert(([bitmap colorAtX:x y:bitmap.pixelsHigh/2].alphaComponent > 0.1) == shaded);
}

static PulseSample sample(NSTimeInterval start, NSTimeInterval wall, int i) {
    return (PulseSample){
        .time = start + i*5, .wallTime = wall + i*5, .cpu = i == 11 ? .92 : .12,
        .memory = .85, .upload = i == 3 ? 2e6 : 1200, .download = i == 9 ? 3e6 : 3400,
        .temperatureSampled = i%2 == 0, .temperature = i%2 == 0 && i != 14 ? 61 + i : NAN
    };
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        PulsePerformance *controller = [PulsePerformance new];
        [controller resetHistory];
        NSTimeInterval start = NSProcessInfo.processInfo.systemUptime - 120;
        NSTimeInterval wall = NSDate.timeIntervalSinceReferenceDate - 120;
        for (int i = 0; i < 25; i++) {
            NSString *pressure = i == 11 ? @"Warning" : i == 12 ? @"Critical" : @"Normal";
            [controller record:sample(start, wall, i) memoryLabel:@"30.6 of 36.0 GiB (85%)" pressure:pressure];
        }
        [controller showWindow];
        NSWindow *window = [NSApp.windows filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"title == %@", @"PulseBar Performance"]].firstObject;
        assert(window.visible);
        NSView *content = window.contentView;
        [content layoutSubtreeIfNeeded];
        NSView *cpu = chartNamed(content, @"CPU history"), *memory = chartNamed(content, @"Memory history");
        NSView *network = chartNamed(content, @"Network history"), *temp = chartNamed(content, @"CPU die temperature history");
        assert(cpu && memory && network && temp);
        assert([cpu.accessibilityValue containsString:timeLabel(wall)]);
        assert([cpu.accessibilityValue containsString:timeLabel(wall + 120)]);
        assert([cpu.accessibilityValue containsString:[@"Peak 92% at " stringByAppendingString:timeLabel(wall + 55)]]);
        assert([network.accessibilityValue containsString:@"Peak upload 2.0 MB/s"]);
        assert([network.accessibilityValue containsString:@"Peak download 3.0 MB/s"]);
        assert(cpu.accessibilityChildren.count == 25 && temp.accessibilityChildren.count == 13);
        assert([[temp.accessibilityChildren[7] accessibilityLabel] containsString:@"Unavailable"]);
        assert([[memory.accessibilityChildren[11] accessibilityLabel] containsString:@"Warning"]);
        assert([[memory.accessibilityChildren[12] accessibilityLabel] containsString:@"Critical"]);
        id spike = cpu.accessibilityChildren[11];

        checkPressure(memory, 51, @"Normal", NO);
        checkPressure(memory, 54, @"Warning", YES);
        checkPressure(memory, 56, @"Warning", YES);
        checkPressure(memory, 59, @"Critical", YES);
        checkPressure(memory, 61, @"Critical", YES);
        checkPressure(memory, 64, @"Normal", NO);

        // Drive a real tracking-area coordinate. All four headers must refer to this one time.
        NSEvent *move = hover(cpu, 55);
        assert(hasText(content, [@"Sample at " stringByAppendingString:timeLabel(wall + 55)]));
        assert(hasText(content, @"92%") && hasText(content, @"Pressure Warning"));
        assert(hasText(content, [@"71.0 °C at " stringByAppendingString:timeLabel(wall + 50)]));
        assert(hasText(content, @"1.2 KB/s") && hasText(content, @"3.4 KB/s"));
        key(cpu, NSRightArrowFunctionKey);
        assert(hasText(content, @"Pressure Critical"));
        [cpu mouseExited:move]; // Pointer exit must not discard a keyboard selection.
        [controller record:sample(start, wall, 25) memoryLabel:@"85%" pressure:@"Normal"];
        [controller showWindow];
        assert(hasText(content, @"Pressure Critical") && cpu.accessibilityChildren[10] == spike);
        NSString *range = [NSString stringWithFormat:@"Recorded %@ to %@.", timeLabel(wall + 10), timeLabel(wall + 120)];
        assert([temp.accessibilityValue containsString:range] && temp.accessibilityChildren.count == 12);
        key(cpu, NSLeftArrowFunctionKey);
        assert(hasText(content, @"92%"));
        key(cpu, 0x1b);
        assert(hasText(content, @"Hover") && hasText(content, @"Pressure Normal"));
        move = hover(memory, 60);
        for (int i = 26; i <= 31; i++) {
            [controller record:sample(start, wall, i) memoryLabel:@"85%" pressure:@"Normal"];
            // Force a refresh even if the test window is occluded.
            [controller showWindow];
            NSString *at = timeLabel(wall + i*5 - 60);
            assert(hasText(content, [@"Sample at " stringByAppendingString:at]));
        }
        [memory mouseExited:move];
        assert(hasText(content, @"Hover"));
        hover(cpu, 60);
        key(cpu, 0x1b);
        [controller record:sample(start, wall, 32) memoryLabel:@"85%" pressure:@"Normal"];
        [controller showWindow];
        assert(hasText(content, @"Hover"));
        [controller resetHistory];
        [controller record:sample(start+200, wall+200, 1) memoryLabel:@"85%" pressure:@"Unavailable"];
        assert(cpu.accessibilityChildren.count == 1 && temp.accessibilityChildren.count == 0);
        assert([temp.accessibilityValue isEqualToString:@"Waiting for samples"]);
        // AppKit delivers visibility changes on the run loop. Reopening also refreshes from cache.
        [controller showWindow];
        assert(hasText(content, @"Pressure Unavailable"));
        [controller record:sample(start+200, wall+200, 14) memoryLabel:@"85%" pressure:@"Warning"];
        [controller record:sample(start+200, wall+200, 17) memoryLabel:@"85%" pressure:@"Critical"];
        [controller showWindow];
        assert(temp.accessibilityChildren.count == 1);
        assert([temp.accessibilityValue containsString:timeLabel(wall + 270)]);
        assert([temp.accessibilityValue containsString:@"Peak unavailable"]);
        checkPressure(memory, 106, @"Warning", YES);
        checkPressure(memory, 113, nil, NO);
        checkPressure(memory, 119, @"Critical", YES);
        [window performClose:nil];
        assert(!window.visible);
        puts("PASS: four accessible histories, range/peaks/times, navigable cached samples, pressure transitions, shared mouse/keyboard inspection, temperature cadence, rollover, reset and close");
    }
}
