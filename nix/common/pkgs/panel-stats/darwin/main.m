#import "Dashboard.h"
#import "Login.h"
#import "Sampler.h"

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
@end

@interface PanelStats : NSObject <NSApplicationDelegate, NSPopoverDelegate>
@end

@implementation PanelStats {
    NSStatusItem *_item;
    NSPopover *_popover;
    FloatingPanel *_floating;
    Dashboard *_dashboard;
    NSString *_statusTheme;
    JSValue *_model, *_frame;
    NSDictionary *_last;
    NSTimer *_animation;
    BOOL _panelDue, _reading;
    NSUInteger _generation, _samples;
    double _nextDetail;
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
    if (context[@"createModel"].isUndefined) {
        NSLog(@"无法加载监控脚本");
        [NSApp terminate:nil];
        return;
    }
    NSData *data = [NSData dataWithContentsOfURL:preferencesURL()];
    id saved = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    _model = [context[@"createModel"] callWithArguments:@[saved ?: @{}]];
    _statusTheme = [_model[@"prefs"][@"statusTheme"] toString];
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    _item.button.target = self;
    _item.button.action = @selector(toggle);
    [self drawFrame:[self ringTargets]];

    __weak PanelStats *weakSelf = self;
    _dashboard = [[Dashboard alloc] initWithModel:_model onChange:^(BOOL save) {
        [weakSelf updatePresentation];
        if (save)
            [weakSelf preferencesChanged];
    }];
    _popover = [NSPopover new];
    _popover.behavior = NSPopoverBehaviorTransient;
    _popover.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _popover.contentViewController = _dashboard;
    _popover.delegate = self;

    _panelDue = YES;
    [self tick:nil];
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.5 target:self selector:@selector(tick:)
                                         userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    if (![NSProcessInfo.processInfo.arguments containsObject:@"--login"])
        [self applicationShouldHandleReopen:NSApp hasVisibleWindows:NO];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    if (_floating)
        [_floating makeKeyAndOrderFront:nil];
    else if (!_popover.shown)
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
        [_animation invalidate];
        [self drawFrame:[self ringTargets]];
        return;
    }
    [self resetDetails];
    [self poll];
}

- (BOOL)isOpen {
    return _popover.shown || _floating.visible;
}

- (void)closeFloating {
    [_floating orderOut:nil];
    _floating.contentViewController = nil;
    _floating = nil;
    _popover.contentViewController = _dashboard;
}

- (void)updatePresentation {
    NSSize size = _dashboard.preferredContentSize;
    if (!_dashboard.pinned) {
        BOOL unpinning = _floating != nil;
        if (unpinning)
            [self closeFloating];
        _popover.contentSize = size;
        if (!_popover.shown) {
            // 取消固定时直接接回视图，之后的正常收起仍使用系统动画。
            BOOL animate = !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
            _popover.animates = !unpinning && animate;
            [_popover showRelativeToRect:_item.button.bounds ofView:_item.button preferredEdge:NSRectEdgeMinY];
            _popover.animates = animate;
            // 菜单栏弹窗再次展开时，AppKit 不一定会自动把焦点交给它。
            NSWindow *window = _dashboard.view.window;
            if (window) {
                [window makeKeyWindow];
                [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(popoverLostFocus:)
                    name:NSWindowDidResignKeyNotification object:window];
            }
        }
        return;
    }

    // 固定时将同一个面板移到可拖动的独立窗口，保留图表和采样基线。
    NSRect old = _dashboard.view.window.frame;
    NSScreen *screen = _dashboard.view.window.screen ?: _item.button.window.screen;
    if (!_floating) {
        _floating = [[FloatingPanel alloc] initWithContentRect:old
            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
            backing:NSBackingStoreBuffered defer:NO];
        _floating.hidesOnDeactivate = NO;
        _floating.movableByWindowBackground = YES;
        _floating.level = NSFloatingWindowLevel;
        _floating.opaque = NO;
        _floating.backgroundColor = NSColor.clearColor;
        _floating.hasShadow = YES;
        _popover.animates = NO;
        [_popover close];
        _popover.contentViewController = nil;
        _floating.contentViewController = _dashboard;
    }
    NSRect area = screen.visibleFrame;
    CGFloat x = MAX(NSMinX(area), MIN(NSMidX(old) - size.width / 2, NSMaxX(area) - size.width));
    CGFloat y = MAX(NSMinY(area), MIN(NSMaxY(old), NSMaxY(area)) - size.height);
    [_floating setFrame:NSMakeRect(x, y, size.width, size.height) display:YES];
    [_floating makeKeyAndOrderFront:nil];
}

- (void)toggle {
    if (_floating) {
        [self closeFloating];
        [self resetDetails];
    } else if (_popover.shown) {
        [_popover performClose:nil];
    } else {
        [_dashboard prepareToShow];
        [self updatePresentation];
        [self poll];
    }
}

- (void)resetDetails {
    _generation++;
    _samples = 0;
    _nextDetail = 0;
    [_model invokeMethod:@"resetDetails" withArguments:@[]];
}

- (void)popoverLostFocus:(NSNotification *)notification {
    if (!_floating && _popover.shown)
        [_popover performClose:nil];
}

- (void)popoverWillClose:(NSNotification *)notification {
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowDidResignKeyNotification object:nil];
}

- (void)popoverDidClose:(NSNotification *)notification {
    if (!_floating)
        [self resetDetails];
}

- (JSValue *)ringTargets {
    return [_model invokeMethod:@"targets" withArguments:@[_last[@"cpu"] ?: @0, _last[@"memory"] ?: @0]];
}

- (void)drawFrame:(JSValue *)frame {
    _frame = frame;
    _item.button.image = RingImage(frame.toArray, [_model[@"width"] toDouble], _statusTheme);
}

- (void)updateRings:(NSDictionary *)values {
    if ([_last isEqual:values])
        return;
    _last = values;
    [_item.button setAccessibilityLabel:values[@"label"]];
    _item.button.toolTip = values[@"label"];
    [_animation invalidate];
    JSValue *from = _frame;
    JSValue *to = [self ringTargets];
    if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ||
        !(_item.button.window.occlusionState & NSWindowOcclusionStateVisible)) {
        [self drawFrame:to];
        return;
    }
    double start = NSProcessInfo.processInfo.systemUptime;
    _animation = [NSTimer timerWithTimeInterval:0.032 repeats:YES block:^(NSTimer *timer) {
        double progress = (NSProcessInfo.processInfo.systemUptime - start) / 0.25;
        [self drawFrame:[self->_model invokeMethod:@"frame" withArguments:@[from, to, @(progress)]]];
        if (progress >= 1)
            [timer invalidate];
    }];
    [NSRunLoop.mainRunLoop addTimer:_animation forMode:NSRunLoopCommonModes];
}

- (void)tick:(NSTimer *)timer {
    BOOL open = self.isOpen;
    JSValue *plan = [_model invokeMethod:@"plan" withArguments:@[@(_panelDue), @(open)]];
    NSDictionary *sample = ReadUsage([plan[@"cpu"] toBool], [plan[@"memory"] toBool], [plan[@"network"] toBool]);
    JSValue *values = [_model invokeMethod:@"usage" withArguments:@[
        sample, @(NSProcessInfo.processInfo.systemUptime), @(_panelDue), @(open)]];
    if (_panelDue)
        [self updateRings:values.toDictionary];
    _panelDue = !_panelDue;
    if (open) {
        [_dashboard refresh];
        [self poll];
    }
}

- (void)poll {
    double now = NSProcessInfo.processInfo.systemUptime;
    if (!self.isOpen || _reading || now < _nextDetail)
        return;
    JSValue *visible = _model[@"prefs"][@"visible"];
    BOOL disk = [visible[@"disk"] toBool], gpu = [visible[@"gpu"] toBool], processes = [visible[@"processes"] toBool];
    if (!disk && !gpu && !processes)
        return;

    _reading = YES;
    NSUInteger generation = _generation;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *sample = ReadDetails(disk, gpu, processes);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_reading = NO;
            // 采样期间可能已收起、重新展开或切换了项目。
            if (generation != self->_generation || !self.isOpen)
                return;
            [self->_model invokeMethod:@"details" withArguments:@[sample, @(now)]];
            double interval = [self->_model[@"prefs"][@"interval"] toDouble];
            self->_nextDetail = now + (self->_samples++ ? interval - 0.05 : 0.25);
            [self->_dashboard refresh];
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
