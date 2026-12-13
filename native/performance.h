#import <AppKit/AppKit.h>

// All updates and drawing take place on AppKit's main thread.
typedef NS_ENUM(uint8_t, PulsePressure) {
    PulsePressureUnknown, PulsePressureNormal, PulsePressureWarning, PulsePressureCritical
};
typedef struct {
    NSTimeInterval time, wallTime;
    double cpu, memory, upload, download, temperature;
    BOOL temperatureSampled;
    PulsePressure pressure;
} PulseSample;

@interface PulsePerformance : NSObject <NSWindowDelegate>
- (void)resetHistory;
- (void)record:(PulseSample)sample memoryLabel:(NSString *)memory pressure:(NSString *)pressure;
- (void)showWindow;
@end
