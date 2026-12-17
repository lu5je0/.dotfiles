#import "Dashboard.h"
#import "Login.h"
#import "Sampler.h"
#import "Sensors.h"

static NSURL *preferencesURL(void) {
    NSString *dir = NSProcessInfo.processInfo.environment[@"XDG_CONFIG_HOME"];
    if (!dir.isAbsolutePath)
        dir = [NSHomeDirectory() stringByAppendingPathComponent:@".config"];
    return [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"panel-stats.json"]];
}

@interface FloatingPanel : NSPanel
@end

@implementation FloatingPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)cancelOperation:(id)sender { [self close]; }
@end

static NSScreen *screenAt(NSPoint point) {
    for (NSScreen *screen in NSScreen.screens)
        if (NSPointInRect(point, screen.frame))
            return screen;
    return NSScreen.mainScreen;
}

static NSPoint menuAnchor(NSStatusBarButton *button) {
    NSRect rect = [button.window convertRectToScreen:[button convertRect:button.bounds toView:nil]];
    NSPoint mouse = NSEvent.mouseLocation;
    // 菜单栏镜像到另一块屏幕时，状态项窗口的坐标可能还留在原屏。
    BOOL mirrored = NSApp.currentEvent.type == NSEventTypeLeftMouseUp && !NSPointInRect(mouse, rect);
    NSScreen *screen = mirrored ? screenAt(mouse) : button.window.screen;
    if (mirrored || !screen || NSIsEmptyRect(rect) || NSMaxY(rect) < NSMaxY(screen.frame) - 48) {
        // 手动启动时状态项有时还没完成布局，先靠菜单栏右侧展开。
        if (!mirrored)
            screen = NSScreen.mainScreen;
        CGFloat x = mirrored ? mouse.x : NSMaxX(screen.visibleFrame) - 210;
        CGFloat bottom = NSMaxY(screen.frame) - NSStatusBar.systemStatusBar.thickness;
        return NSMakePoint(x, MIN(bottom, NSMaxY(screen.visibleFrame)) - 5);
    }
    return NSMakePoint(NSMidX(rect), NSMinY(rect) - 5);
}

@interface PanelStats : NSObject <NSApplicationDelegate, NSWindowDelegate>
@end

@implementation PanelStats {
    NSStatusItem *_item;
    FloatingPanel *_panel;
    NSPoint _anchor;
    Dashboard *_dashboard;
    NSString *_statusTheme, *_samplingPage;
    JSValue *_model;
    NSDictionary *_last;
    RingIcon *_rings;
    PanelSensors *_sensors;
    BOOL _reading, _closing;
    NSUInteger _transition, _generation, _tick;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSError *error = nil;
    if (!SetLaunchAtLogin(LaunchAtLogin(), &error))
        NSLog(@"无法设置登录启动: %@", error);
    JSContext *context = [JSContext new];
    context.exceptionHandler = ^(JSContext *ctx, JSValue *exception) {
        NSLog(@"Panel Stats: %@ %@", exception, exception[@"stack"]);
    };
    NSURL *url = [NSBundle.mainBundle URLForResource:@"panel-stats" withExtension:@"js"];
    NSString *script = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    if (script)
        [context evaluateScript:script];
    JSValue *createModel = context[@"PanelStats"][@"createModel"];
    if (createModel.isUndefined) {
        NSLog(@"无法加载监控脚本");
        [NSApp terminate:nil];
        return;
    }
    NSData *data = [NSData dataWithContentsOfURL:preferencesURL()];
    id saved = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    _model = [createModel callWithArguments:@[saved ?: @{}]];
    _statusTheme = [_model[@"prefs"][@"statusTheme"] toString];
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    _item.button.target = self;
    _item.button.action = @selector(toggle);
    _rings = [[RingIcon alloc] initWithButton:_item.button width:[_model[@"width"] toDouble]];

    __weak PanelStats *weakSelf = self;
    _dashboard = [[Dashboard alloc] initWithModel:_model onChange:^(BOOL save) {
        [weakSelf updatePresentation];
        if (save)
            [weakSelf preferencesChanged];
    }];
    _panel = [[FloatingPanel alloc] initWithContentRect:NSZeroRect
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    _panel.delegate = self;
    _panel.releasedWhenClosed = NO;
    _panel.hidesOnDeactivate = NO;
    _panel.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;
    _panel.opaque = NO;
    _panel.backgroundColor = NSColor.clearColor;
    _panel.hasShadow = YES;
    _panel.contentViewController = _dashboard;

    [self tick:nil];
    NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 target:self selector:@selector(tick:)
                                         userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    if (![NSProcessInfo.processInfo.arguments containsObject:@"--login"])
        [self applicationShouldHandleReopen:NSApp hasVisibleWindows:NO];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    if (self.isOpen)
        [_panel makeKeyAndOrderFront:nil];
    else
        [self toggle];
    return NO;
}

- (void)preferencesChanged {
    NSURL *url = preferencesURL();
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:[_model[@"prefs"] toDictionary] options:0 error:&error];
    if (!data || ![NSFileManager.defaultManager createDirectoryAtURL:url.URLByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:&error] ||
        ![data writeToURL:url options:NSDataWritingAtomic error:&error])
        NSLog(@"无法保存面板设置: %@", error);
    NSString *theme = [_model[@"prefs"][@"statusTheme"] toString];
    if (![_statusTheme isEqual:theme]) {
        _statusTheme = theme;
        [_rings showRings:[self ringTargets] theme:theme animated:NO];
        return;
    }
    [self resetDetails];
    [self poll];
}

- (BOOL)isOpen {
    return _panel.visible && !_closing;
}

- (void)updatePresentation {
    NSString *page = _dashboard.samplingPage;
    if (![_samplingPage isEqual:page]) {
        _samplingPage = page;
        _generation++;
        if (_dashboard.showingSettings)
            [self resetDetails];
        [self poll];
    }
    BOOL pinned = _dashboard.pinned;
    // 图钉只改变交互方式，重新打开面板时才回到菜单栏。
    BOOL keepPosition = _panel.visible;
    NSSize size = _dashboard.preferredContentSize;
    NSPoint top = keepPosition ? NSMakePoint(NSMidX(_panel.frame), NSMaxY(_panel.frame)) : _anchor;
    NSRect area = (keepPosition ? _panel.screen : screenAt(top)).visibleFrame;
    size.height = MIN(size.height, NSHeight(area) - 12);
    CGFloat x = MAX(NSMinX(area), MIN(top.x - size.width / 2, NSMaxX(area) - size.width));
    CGFloat y = MAX(NSMinY(area), MIN(top.y, NSMaxY(area)) - size.height);
    _panel.movableByWindowBackground = pinned;
    _panel.level = pinned ? NSFloatingWindowLevel : NSPopUpMenuWindowLevel;
    [_panel setFrame:NSMakeRect(round(x), round(y), size.width, size.height) display:YES];
    [_item.button highlight:!pinned];
}

// 连点反向时，上一轮淡出的回调不能再关闭面板。
- (void)fadeIn:(BOOL)opening {
    _closing = !opening;
    NSUInteger transition = ++_transition;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = opening ? 0.12 : 0.09;
        self->_panel.animator.alphaValue = opening ? 1 : 0;
    } completionHandler:^{
        if (!opening && transition == self->_transition)
            [self->_panel close];
    }];
}

- (void)toggle {
    if (_panel.visible) {
        [self fadeIn:_closing];
        return;
    }

    _anchor = menuAnchor(_item.button);
    [_dashboard prepareToShow];
    [self updatePresentation];
    _panel.alphaValue = 0;
    [_panel makeKeyAndOrderFront:nil];
    [self fadeIn:YES];
    [self poll];
}

- (void)resetDetails {
    _generation++;
    _sensors = nil;
    [_model invokeMethod:@"resetDetails" withArguments:@[]];
}

- (void)windowDidResignKey:(NSNotification *)notification {
    NSEvent *event = NSApp.currentEvent;
    BOOL toggling = event.type == NSEventTypeLeftMouseDown && event.window == _item.button.window;
    if (!_dashboard.pinned && self.isOpen && !toggling)
        [self fadeIn:NO];
}

- (void)windowWillClose:(NSNotification *)notification {
    _transition++;
    _closing = NO;
    [_item.button highlight:NO];
    [self resetDetails];
}

- (NSArray *)ringTargets {
    return [_model invokeMethod:@"targets" withArguments:@[_last[@"cpu"] ?: @0, _last[@"memory"] ?: @0]].toArray;
}

- (void)updateRings:(NSDictionary *)values {
    if ([_last isEqual:values])
        return;
    BOOL animate = _last && (_item.button.window.occlusionState & NSWindowOcclusionStateVisible) &&
        !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    _last = values;
    [_item.button setAccessibilityLabel:values[@"label"]];
    _item.button.toolTip = values[@"label"];
    [_rings showRings:[self ringTargets] theme:_statusTheme animated:animate];
}

- (void)tick:(NSTimer *)timer {
    BOOL open = self.isOpen && !_dashboard.showingSettings;
    JSValue *plan = [_model invokeMethod:@"plan" withArguments:@[@(_tick), @(open)]];
    NSDictionary *sample = ReadUsage([plan[@"network"] toBool]);
    double now = NSProcessInfo.processInfo.systemUptime;
    JSValue *values = [_model invokeMethod:@"usage" withArguments:@[sample, @(now), @(_tick), @(open)]];
    _tick = open ? 1 : _tick + 1;
    [self updateRings:values.toDictionary];
    if (open) {
        [_dashboard refreshDetails:NO];
        [self poll];
        return;
    }

    // 收起时只读 IOKit 总量，不启动传感器、进程遍历或外部工具。
    BOOL disk = [plan[@"disk"] toBool], gpu = [plan[@"gpu"] toBool];
    if (_reading || (!disk && !gpu))
        return;
    _reading = YES;
    NSUInteger generation = _generation;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *totals = ReadTotals(disk, gpu);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_reading = NO;
            if (generation == self->_generation)
                [self->_model invokeMethod:@"totals" withArguments:@[totals, @(now)]];
        });
    });
}

- (void)poll {
    double now = NSProcessInfo.processInfo.systemUptime;
    if (!self.isOpen || _dashboard.showingSettings || _reading)
        return;
    JSValue *visible = _model[@"prefs"][@"visible"];
    BOOL disk = [visible[@"disk"] toBool], gpu = [visible[@"gpu"] toBool], processes = [visible[@"processes"] toBool];
    BOOL cpu = [visible[@"cpu"] toBool], fan = [visible[@"fan"] toBool];
    NSString *page = _dashboard.samplingPage;
    if (!page.length && !disk && !gpu && !processes && !cpu && !fan)
        return;

    if (!_sensors && (cpu || gpu || fan))
        _sensors = [PanelSensors new];
    PanelSensors *sensors = _sensors;
    _reading = YES;
    NSUInteger generation = _generation;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableDictionary *sample = ReadDetails(cpu, disk, gpu, processes, page);
        [sensors sampleInto:sample cpu:cpu gpu:gpu fan:fan];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_reading = NO;
            // 采样期间可能已收起、重新展开或切换了项目。
            if (generation != self->_generation || !self.isOpen)
                return;
            [self->_model invokeMethod:@"details" withArguments:@[sample, @(now)]];
            [self->_dashboard refreshDetails:YES];
        });
    });
}
@end

int main(void) {
    @autoreleasepool {
        BOOL login = [NSProcessInfo.processInfo.arguments containsObject:@"--login"];
        if (login && !LaunchAtLogin())
            return 0;
        NSString *identifier = NSBundle.mainBundle.bundleIdentifier;
        for (NSRunningApplication *other in [NSRunningApplication runningApplicationsWithBundleIdentifier:identifier]) {
            if (other.processIdentifier != NSProcessInfo.processInfo.processIdentifier && !other.terminated) {
                if (!login)
                    [NSWorkspace.sharedWorkspace openURL:other.bundleURL];
                return 0;
            }
        }
        NSApplication *app = NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) PanelStats *delegate = [PanelStats new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
