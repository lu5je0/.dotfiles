#import "Rings.h"
#import <QuartzCore/QuartzCore.h>

static NSColor *rgb(unsigned hex) {
    return [NSColor colorWithSRGBRed:(hex >> 16) / 255.0 green:((hex >> 8) & 255) / 255.0
                              blue:(hex & 255) / 255.0 alpha:1];
}

@interface RingView : NSView
@property (nonatomic, readonly) NSArray<CAShapeLayer *> *tracks;
@property (nonatomic, readonly) NSArray<CAShapeLayer *> *arcs;
@end

@implementation RingView
- (instancetype)initWithHost:(NSView *)host rings:(NSArray *)rings width:(CGFloat)width {
    NSRect frame = NSMakeRect(round(NSMidX(host.bounds) - 8), round(NSMidY(host.bounds) - 8), 16, 16);
    if ((self = [super initWithFrame:frame])) {
        self.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMinYMargin | NSViewMaxYMargin;
        self.wantsLayer = YES;
        NSMutableArray *tracks = [NSMutableArray array], *arcs = [NSMutableArray array];
        for (NSDictionary *ring in rings) {
            CGMutablePathRef path = CGPathCreateMutable();
            CGPathAddArc(path, NULL, 8, 8, [ring[@"radius"] doubleValue], -M_PI_2, 3 * M_PI_2, false);
            for (NSMutableArray *layers in @[tracks, arcs]) {
                CAShapeLayer *circle = [CAShapeLayer layer];
                circle.frame = self.bounds;
                circle.path = path;
                circle.lineWidth = width;
                circle.lineCap = kCALineCapRound;
                circle.fillColor = NULL;
                [self.layer addSublayer:circle];
                [layers addObject:circle];
            }
            CGPathRelease(path);
        }
        _tracks = tracks;
        _arcs = arcs;
        [host addSubview:self];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

@implementation RingIcon {
    NSStatusBarButton *_button;
    CGFloat _width;
    NSArray<RingView *> *_views;
    NSArray *_targets;
    NSString *_theme;
}

- (instancetype)initWithButton:(NSStatusBarButton *)button width:(CGFloat)width {
    if ((self = [super init])) {
        _button = button;
        _width = width;
        // 按钮只负责占位和点击，双环在各菜单栏窗口中独立绘制。
        button.image = [[NSImage alloc] initWithSize:NSMakeSize(16, 16)];
        for (NSString *name in @[NSWindowDidChangeScreenNotification, NSWindowDidChangeOcclusionStateNotification,
                                NSApplicationDidChangeScreenParametersNotification])
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(syncWindows:) name:name object:nil];
    }
    return self;
}

- (void)syncWindows:(NSNotification *)note {
    NSWindow *active = _button.window;
    if (!active || !_targets || ([note.object isKindOfClass:NSWindow.class] && [note.object class] != active.class))
        return;

    NSMutableArray *views = [NSMutableArray array], *added = [NSMutableArray array];
    // 本应用只有一个状态项。AppKit 的副本窗口可能被标为遮挡，甚至没有关联的 screen。
    for (NSWindow *window in NSApp.windows) {
        if (window.class != active.class || window.level != active.level || !window.contentView)
            continue;
        NSView *host = window.contentView;
        RingView *view = nil;
        for (NSView *child in host.subviews) {
            if ([child isKindOfClass:RingView.class]) {
                view = (RingView *)child;
                break;
            }
        }
        if (!view)
            view = [[RingView alloc] initWithHost:host rings:_targets width:_width];
        if (![_views containsObject:view])
            [added addObject:view];
        CGFloat alpha = window == active ? 1 : 0.46;
        if (view.alphaValue != alpha)
            view.alphaValue = alpha;
        [views addObject:view];
    }
    _views = views;
    if (added.count)
        [self updateViews:added previous:nil animated:NO];
}

- (void)showRings:(NSArray *)rings theme:(NSString *)theme animated:(BOOL)animated {
    NSArray *previous = [_theme isEqual:theme] ? _targets : nil;
    _targets = rings;
    _theme = theme;
    if (!_views)
        [self syncWindows:nil];
    else
        [self updateViews:_views previous:previous animated:animated];
}

// 所有窗口共享同一次动画提交，未变化的环不写图层。
- (void)updateViews:(NSArray<RingView *> *)views previous:(NSArray *)previous animated:(BOOL)animated {
    NSColor *track = nil;
    if (!previous)
        track = [_theme isEqual:@"dark"] ? rgb(0x4d555e) : [NSColor.whiteColor colorWithAlphaComponent:0.48];
    [CATransaction begin];
    [CATransaction setDisableActions:!animated];
    [CATransaction setAnimationDuration:0.25];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    for (NSUInteger i = 0; i < _targets.count; i++) {
        if ([_targets[i] isEqual:previous[i]])
            continue;
        NSArray *c = _targets[i][@"color"];
        double sweep = [_targets[i][@"sweep"] doubleValue];
        NSColor *color = [NSColor colorWithSRGBRed:[c[0] doubleValue] / 255 green:[c[1] doubleValue] / 255
                                              blue:[c[2] doubleValue] / 255 alpha:1];
        for (RingView *view in views) {
            CAShapeLayer *arc = view.arcs[i];
            if (!animated)
                [arc removeAllAnimations];
            if (track)
                view.tracks[i].strokeColor = track.CGColor;
            arc.strokeColor = color.CGColor;
            arc.strokeEnd = sweep / (2 * M_PI);
            arc.opacity = MIN(1, sweep / 0.05);
        }
    }
    [CATransaction commit];
}
@end
