// 给没有高清屏的机器接一块虚拟的高清屏，截图更清楚。只在 GitHub 的机器上截图时用，不进 app。
// 用法：hidpi 宽 高（点），一直开着，结束进程就拔掉。
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property (retain) dispatch_queue_t queue;
@property (retain) NSString *name;
@property uint32_t maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum;
@property CGSize sizeInMillimeters;
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(CGFloat)rate;
@end
@interface CGVirtualDisplaySettings : NSObject
@property (retain) NSArray<CGVirtualDisplayMode *> *modes;
@property uint32_t hiDPI;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property (readonly) uint32_t displayID;
@end

int main(int argc, char **argv) {
  @autoreleasepool {
    uint32_t w = argc > 2 ? atoi(argv[1]) : 1440, h = argc > 2 ? atoi(argv[2]) : 900;
    CGDirectDisplayID old = CGMainDisplayID();
    CGVirtualDisplayDescriptor *d = [CGVirtualDisplayDescriptor new];
    d.queue = dispatch_get_main_queue();
    d.name = @"screenshots";
    d.maxPixelsWide = w * 2; d.maxPixelsHigh = h * 2;
    d.sizeInMillimeters = CGSizeMake(w * 0.2, h * 0.2);
    d.productID = 0x1234; d.vendorID = 0x3456; d.serialNum = 1;
    CGVirtualDisplay *display = [[CGVirtualDisplay alloc] initWithDescriptor:d];
    CGVirtualDisplaySettings *s = [CGVirtualDisplaySettings new];
    s.hiDPI = 1;
    s.modes = @[[[CGVirtualDisplayMode alloc] initWithWidth:w height:h refreshRate:60]];
    if (!display || ![display applySettings:s]) { printf("接不上\n"); return 1; }
    [NSThread sleepForTimeInterval:3];
    CGDirectDisplayID screen = display.displayID;
    // 挑两倍的那种显示模式。
    NSDictionary *all = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    for (id mode in CFBridgingRelease(CGDisplayCopyAllDisplayModes(screen, (__bridge CFDictionaryRef)all))) {
      CGDisplayModeRef m = (__bridge CGDisplayModeRef)mode;
      if (CGDisplayModeGetWidth(m) == w && CGDisplayModeGetPixelWidth(m) == w * 2) CGDisplaySetDisplayMode(screen, m, NULL);
    }
    CGDisplayConfigRef config;
    CGBeginDisplayConfiguration(&config);
    CGConfigureDisplayOrigin(config, screen, 0, 0);
    if (old != screen) CGConfigureDisplayMirrorOfDisplay(config, old, screen);
    CGError error = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    [NSThread sleepForTimeInterval:2];
    CGDisplayModeRef now = CGDisplayCopyDisplayMode(CGMainDisplayID());
    printf("主屏 %u（虚拟的是 %u，原来的是 %u），%zu×%zu 点，%zu 像素宽，结果 %d\n", CGMainDisplayID(), screen, old, CGDisplayModeGetWidth(now), CGDisplayModeGetHeight(now), CGDisplayModeGetPixelWidth(now), error);
    fflush(stdout);
    dispatch_main();
  }
}
