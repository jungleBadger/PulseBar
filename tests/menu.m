// Exercise the private menu delegate with controlled readings and no hardware access.
#import "../native/menu.m"
#include <assert.h>

double pulse_cpu_die_max(void) { return NAN; }

static NSImage *updateMemory(PulseMenu *view, const char *label, double fraction) {
    pulse_update(label, fraction, "Normal", "20%", (double[]){.2}, 1, "0 B/s", "0 B/s", "en0", 0, 0);
    assert([view.memoryMenu.totalRow.title hasSuffix:@(label)]);
    assert([view.memoryItem.button.toolTip containsString:view.memoryMenu.totalRow.title]);
    return view.memoryItem.button.image;
}

static void checkGauge(PulseMenu *view) {
    // Login initializes the display strings before the menu opens.
    pulse_update("60%", .60, "Normal", "—", (double[]){NAN}, 1, "—", "—", "en0", NAN, NAN);
    [view menuWillOpen:view.memoryMenu];
    [view menuNeedsUpdate:view.memoryMenu];
    NSImage *normal = updateMemory(view, "60%", .60);
    NSImage *sameHeight = updateMemory(view, "59%", .59);
    assert(view.memoryHeight == 8 && sameHeight == normal);
    NSImage *missing = updateMemory(view, "—", NAN);
    NSImage *stillMissing = updateMemory(view, "—", NAN);
    assert(missing != normal && stillMissing == missing);
    NSBitmapImageRep *dash = (NSBitmapImageRep *)missing.representations.firstObject;
    assert([dash colorAtX:56 y:20].alphaComponent > .9);
    assert([dash colorAtX:56 y:30].alphaComponent < .1);
    NSImage *zero = updateMemory(view, "0%", 0);
    NSBitmapImageRep *empty = (NSBitmapImageRep *)zero.representations.firstObject;
    assert(zero != missing && [empty colorAtX:56 y:20].alphaComponent < .1);
    updateMemory(view, "—", NAN);
    NSImage *restored = updateMemory(view, "80%", .80);
    assert(view.memoryHeight == 11 && restored != missing);
    [view menuDidClose:view.memoryMenu];
}

static void readProcesses(void *context, bool cpu) {
    int *calls = context;
    (*calls)++;
    assert(!cpu);
    pulse_update_process_list((const char *[]){"Test process"}, (uintptr_t[]){0}, 1, false, true);
}

static void checkSwitch(PulseMenu *view) {
    int calls = 0;
    view.context = &calls;
    view.processes = readProcesses;
    [view menuWillOpen:view.memoryMenu];
    [view.processTimer fire];
    NSTimeInterval due = view.nextProcessRead;
    assert(calls == 1 && view.memoryMenu.lastSampleText && !view.cpuMenu.lastSampleText);
    [view menuDidClose:view.memoryMenu];
    for (int i = 0; i < 3; i++) {
        [view menuWillOpen:view.cpuMenu];
        assert(view.firstCPURankingAt == due && view.nextProcessRead == due);
        NSTimer *timer = view.processTimer;
        [view menuDidClose:view.cpuMenu];
        assert(!timer.valid && !view.processTimer && !view.activeProcessMenu && calls == 1);
    }
    // A failed scan leaves the last Memory ranking in place but clears the CPU baseline.
    [view menuWillOpen:view.memoryMenu];
    pulse_update_process_list(NULL, NULL, 0, true, false);
    [view menuDidClose:view.memoryMenu];
    [view menuWillOpen:view.cpuMenu];
    assert(view.memoryMenu.lastSampleText && view.firstCPURankingAt == due + view.processInterval);
    [view menuDidClose:view.cpuMenu];
    view.context = NULL;
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        PulseMenu *view = [PulseMenu new];
        NSApp.delegate = view;
        view.processInterval = 10;
        view.cpuMenu = [[PulseProcessMenu alloc] initForCPU:YES];
        view.memoryMenu = [[PulseProcessMenu alloc] initForCPU:NO];
        view.memoryItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        view.memoryItem.visible = NO;
        checkGauge(view);
        checkSwitch(view);
        [NSStatusBar.systemStatusBar removeStatusItem:view.memoryItem];
        puts("PASS memory gauge pixels, caching and recovery, shared deadline and CPU estimate");
    }
}
