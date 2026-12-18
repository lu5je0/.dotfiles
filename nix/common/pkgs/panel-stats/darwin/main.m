#import "Rings.h"
#import "Login.h"
#import <CoreLocation/CoreLocation.h>
#import <unistd.h>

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

@interface PanelStats : NSObject <NSApplicationDelegate>
@end

@implementation PanelStats {
    NSStatusItem *_item;
    RingIcon *_rings;
    NSTask *_monitor;
    NSFileHandle *_commands;
    CLLocationManager *_wifiLocation;
    BOOL _visible;
}

- (void)send:(NSString *)line {
    if (!_monitor.running) return;
    NSData *data = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    NSError *error = nil;
    if (![_commands writeData:data error:&error])
        NSLog(@"Panel Stats command failed %@", error);
}

- (void)notifyLogin {
    [self send:LaunchAtLogin() ? @"login 1" : @"login 0"];
}

- (void)toggle {
    if (_visible) {
        [self send:@"hide"];
    } else {
        NSPoint point = menuAnchor(_item.button);
        [self send:[NSString stringWithFormat:@"show %.0f %.0f",point.x,point.y]];
        [self notifyLogin];
    }
    _visible = !_visible;
    [_item.button highlight:_visible];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    if (!_visible) [self toggle];
    return NO;
}

- (void)requestWifiAccess {
    if (!_wifiLocation) _wifiLocation = [CLLocationManager new];
    if (_wifiLocation.authorizationStatus == kCLAuthorizationStatusNotDetermined) {
        // 菜单栏使用非激活面板，系统授权弹窗需要应用在前台。
        if (@available(macOS 14.0, *))
            [NSApp activate];
        else
            [NSApp activateIgnoringOtherApps:YES];
        [_wifiLocation requestWhenInUseAuthorization];
    } else if (_wifiLocation.authorizationStatus == kCLAuthorizationStatusDenied) {
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"]];
    }
}

- (void)receive:(NSDictionary *)event {
    if (event[@"rings"]) {
        [_rings showRings:event[@"rings"] theme:event[@"theme"] animated:!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion];
        _item.button.accessibilityLabel = [NSString stringWithFormat:@"CPU %.0f%%，内存 %.0f%%",
            [event[@"cpu"] doubleValue], [event[@"memory"] doubleValue]];
    }
    if ([event[@"hide"] boolValue] || [event[@"pid"] isEqual:@0]) {
        _visible = NO;
        [_item.button highlight:NO];
    }
    NSString *action = event[@"action"];
    if ([action isEqual:@"quit"]) {
        [NSApp terminate:nil];
        return;
    }
    if ([action isEqual:@"wifi"])
        [self requestWifiAccess];
    if ([action isEqual:@"login"]) {
        NSError *error = nil;
        if (!SetLaunchAtLogin([event[@"enabled"] boolValue], &error))
            NSLog(@"无法设置登录启动 %@", error);
        [self notifyLogin];
    }
    if ([action isEqual:@"monitor"]) {
        NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.ActivityMonitor"];
        if (url) [NSWorkspace.sharedWorkspace openURL:url];
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSError *error = nil;
    if (!SetLaunchAtLogin(LaunchAtLogin(), &error))
        NSLog(@"无法设置登录启动 %@", error);
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    _item.button.target = self;
    _item.button.action = @selector(toggle);
    _rings = [[RingIcon alloc] initWithButton:_item.button width:2.2];
    _monitor = [NSTask new];
    _monitor.executableURL = [NSBundle.mainBundle.executableURL.URLByDeletingLastPathComponent
                              URLByAppendingPathComponent:@"panel-stats-gpui"];
    _monitor.arguments = @[@"--monitor"];
    NSPipe *inbox = [NSPipe pipe], *outbox = [NSPipe pipe];
    _monitor.standardInput = inbox;
    _monitor.standardOutput = outbox;
    _commands = inbox.fileHandleForWriting;
    if (![_monitor launchAndReturnError:&error]) {
        NSLog(@"Panel Stats %@", error);
        [NSApp terminate:nil];
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        FILE *file = fdopen(dup(outbox.fileHandleForReading.fileDescriptor), "r");
        if (file) {
            char *line = NULL;
            size_t capacity = 0;
            ssize_t length;
            while ((length = getline(&line, &capacity, file)) > 0) {
                @autoreleasepool {
                    NSData *data = [NSData dataWithBytes:line length:length];
                    NSDictionary *event = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
                    if ([event isKindOfClass:NSDictionary.class])
                        dispatch_async(dispatch_get_main_queue(), ^{ [self receive:event]; });
                }
            }
            free(line);
            fclose(file);
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
    });
    if (![NSProcessInfo.processInfo.arguments containsObject:@"--login"])
        [self toggle];
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [_commands closeFile];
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
