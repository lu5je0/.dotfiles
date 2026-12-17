#import "Dashboard.h"
#import "Login.h"
#import "Sampler.h"
#import <CoreLocation/CoreLocation.h>
#import <QuartzCore/QuartzCore.h>

static NSColor *rgb(unsigned hex) {
    return [NSColor colorWithSRGBRed:(hex >> 16) / 255.0 green:((hex >> 8) & 255) / 255.0
                              blue:(hex & 255) / 255.0 alpha:1];
}

static NSColor *hexColor(NSString *hex) {
    return rgb((unsigned)strtoul(hex.UTF8String + 1, NULL, 16));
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

@interface FlippedView : NSView
@end
@implementation FlippedView
- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return YES; }
- (void)mouseDown:(NSEvent *)event {
    if (self.window.movableByWindowBackground && [self.window isKindOfClass:NSPanel.class])
        [self.window performWindowDragWithEvent:event];
    else
        [super mouseDown:event];
}
@end

static NSDictionary<NSString *, NSColor *> *colors;

static NSView *box(NSView *parent, NSRect frame, NSString *color, CGFloat radius) {
    NSView *view = [[FlippedView alloc] initWithFrame:frame];
    view.wantsLayer = YES;
    view.layer.backgroundColor = colors[color].CGColor;
    view.layer.cornerRadius = radius;
    [parent addSubview:view];
    return view;
}

static NSScrollView *scrollView(NSView *parent, NSView *document, NSRect frame) {
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:frame];
    scroll.drawsBackground = NO;
    scroll.automaticallyAdjustsContentInsets = NO;
    scroll.contentView.clipsToBounds = YES;
    scroll.hasVerticalScroller = YES;
    scroll.scrollerStyle = NSScrollerStyleOverlay;
    scroll.autohidesScrollers = YES;
    scroll.documentView = document;
    [parent addSubview:scroll];
    return scroll;
}

static NSTextField *label(NSView *parent, NSRect frame, CGFloat size, BOOL bold) {
    NSTextField *field = [NSTextField labelWithString:@""];
    field.frame = frame;
    field.font = [NSFont monospacedDigitSystemFontOfSize:size weight:bold ? NSFontWeightMedium : NSFontWeightRegular];
    field.textColor = colors[bold ? @"text" : @"muted"];
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    [parent addSubview:field];
    return field;
}

static NSTimeInterval transitionDuration;

static const CGFloat coreSectionHeight = 106;

static void updateCoreBars(CALayer *plot, NSArray *bars, BOOL animate) {
    CGFloat width = CGRectGetWidth(plot.bounds), height = CGRectGetHeight(plot.bounds);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (plot.sublayers.count != bars.count) {
        plot.sublayers = nil;
        animate = NO;
    }
    for (NSUInteger i = 0; i < bars.count; i++) {
        NSDictionary *bar = bars[i];
        CALayer *track;
        if (i < plot.sublayers.count) {
            track = plot.sublayers[i];
        } else {
            track = [CALayer layer];
            track.masksToBounds = YES;
            track.backgroundColor = [rgb(0xd5e6fa) colorWithAlphaComponent:0.13].CGColor;
            CALayer *fill = [CALayer layer];
            fill.anchorPoint = CGPointMake(0, 1);
            fill.position = CGPointMake(0, height);
            fill.backgroundColor = [rgb(0xe4edf7) colorWithAlphaComponent:0.94].CGColor;
            [track addSublayer:fill];
            [plot addSublayer:track];
        }
        CGFloat w = width * [bar[@"width"] doubleValue];
        track.frame = CGRectMake(width * [bar[@"x"] doubleValue], 0, w, height);
        track.cornerRadius = MIN(w / 3, height > 30 ? 2.4 : 1.3);
    }
    [CATransaction setDisableActions:!animate || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion];
    [CATransaction setAnimationDuration:transitionDuration];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    for (NSUInteger i = 0; i < bars.count; i++) {
        CALayer *track = plot.sublayers[i];
        CGFloat h = height * [bars[i][@"busy"] doubleValue] / 100;
        track.sublayers.firstObject.bounds = CGRectMake(0, 0, CGRectGetWidth(track.bounds), h);
    }
    [CATransaction commit];
}

@interface Card : FlippedView
@property (nonatomic, strong) NSDictionary *data;
@end

@implementation Card {
    NSTextField *_title, *_value, *_detail, *_leading, *_center;
    NSImageView *_icon;
    CALayer *_plot;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        CGFloat width = frame.size.width;
        self.wantsLayer = YES;
        self.layer.cornerRadius = 10;
        self.layer.masksToBounds = YES;
        _plot = [CALayer layer];
        _plot.frame = CGRectMake(11, 32, width - 22, 16);
        [self.layer addSublayer:_plot];
        CGFloat inset = 10;
        _icon = [[NSImageView alloc] initWithFrame:NSMakeRect(11, inset, 15, 15)];
        [self addSubview:_icon];
        _title = label(self, NSMakeRect(29, 9, 39, 18), 12, YES);
        _value = label(self, NSMakeRect(63, 6, width - 72, 23), 16, YES);
        _value.alignment = NSTextAlignmentRight;
        _detail = label(self, NSMakeRect(9, NSHeight(frame) - inset - 12, width - 18, 17), 11, NO);
        _detail.allowsDefaultTighteningForTruncation = YES;
        _leading = label(self, _detail.frame, 11, NO);
        _leading.alignment = NSTextAlignmentLeft;
    }
    return self;
}

- (void)setData:(NSDictionary *)data {
    if (![_data[@"key"] isEqual:data[@"key"]]) {
        NSString *key = data[@"key"];
        _icon.image = [NSImage imageNamed:key];
        NSString *surface = [key isEqual:@"cpu"] ? @"cpuCard" : [key isEqual:@"memory"] ? @"memoryCard" : @"card";
        self.layer.backgroundColor = colors[surface].CGColor;
        BOOL cpu = [key isEqual:@"cpu"];
        BOOL network = [key isEqual:@"network"];
        _leading.textColor = colors[network ? @"down" : @"muted"];
        _detail.alignment = [data[@"leading"] length] ? NSTextAlignmentRight : NSTextAlignmentLeft;
        _detail.textColor = colors[network ? @"network" : @"muted"];
        if (cpu) {
            _value.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
            _value.frame = NSMakeRect(61, 9, NSWidth(self.bounds) - 71, 18);
            _value.allowsDefaultTighteningForTruncation = YES;
            _plot.frame = CGRectMake(11, 29, NSWidth(self.bounds) - 22, 23);
        } else if (network) {
            _value.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
            [_value setFrameOrigin:NSMakePoint(63, 9)];
        } else if ([key isEqual:@"gpu"]) {
            _center = label(self, _detail.frame, 11, NO);
            _center.alignment = NSTextAlignmentCenter;
            _center.textColor = colors[@"muted"];
        }
    }
    if (data[@"cores"])
        updateCoreBars(_plot, data[@"cores"], self.window.visible);
    else if (data[@"chart"] && ![_data[@"chart"][@"time"] isEqual:data[@"chart"][@"time"]])
        [self updateChart:data[@"chart"]];
    else if (data[@"color"] && ![_data[@"meter"] isEqual:data[@"meter"]])
        [self updateMeter:data];
    if (![_data[@"title"] isEqual:data[@"title"]])
        _title.stringValue = data[@"title"];
    if (![_data[@"value"] isEqual:data[@"value"]]) {
        NSString *value = data[@"value"];
        NSRange space = [value rangeOfString:@" "];
        if (space.location != NSNotFound && ([data[@"key"] isEqual:@"disk"] || [data[@"key"] isEqual:@"fan"])) {
            NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
            style.alignment = NSTextAlignmentRight;
            NSMutableAttributedString *reading = [[NSMutableAttributedString alloc] initWithString:value
                attributes:@{NSFontAttributeName: _value.font, NSForegroundColorAttributeName: colors[@"text"],
                             NSParagraphStyleAttributeName: style}];
            [reading addAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium],
                NSForegroundColorAttributeName: colors[@"muted"]} range:NSMakeRange(space.location, value.length - space.location)];
            _value.attributedStringValue = reading;
        } else {
            _value.stringValue = value;
        }
    }
    BOOL changed = ![_data[@"detail"] isEqual:data[@"detail"]] || ![_data[@"leading"] isEqual:data[@"leading"]]
        || (_center && ![_data[@"center"] isEqual:data[@"center"]]);
    _data = data;
    if (!changed)
        return;
    _detail.stringValue = data[@"detail"];
    _leading.stringValue = data[@"leading"];
    _center.stringValue = data[@"center"];
    if (_leading.stringValue.length) {
        _center.font = _detail.font = _leading.font = [NSFont systemFontOfSize:11];
        CGFloat left = _leading.intrinsicContentSize.width, right = _detail.intrinsicContentSize.width;
        CGFloat needed = _center ? 2 * MAX(left, right) + _center.intrinsicContentSize.width + 8 : left + right;
        if (needed > NSWidth(_detail.frame))
            _center.font = _detail.font = _leading.font = [NSFont systemFontOfSize:10];
    }
}

// 每批采样只提交一次路径。两端的点已按时间对齐，由 Core Animation 补间。
static CGMutablePathRef linePath(NSArray *points, CGFloat width, CGFloat base, BOOL fill) {
    CGMutablePathRef path = CGPathCreateMutable();
    for (NSArray *point in points) {
        CGFloat x = [point[0] doubleValue] * width, y = [point[1] doubleValue] * 16;
        if (CGPathIsEmpty(path))
            CGPathMoveToPoint(path, NULL, x, y);
        else
            CGPathAddLineToPoint(path, NULL, x, y);
    }
    if (fill) {
        CGPathAddLineToPoint(path, NULL, width, base);
        CGPathAddLineToPoint(path, NULL, [points.firstObject[0] doubleValue] * width, base);
        CGPathCloseSubpath(path);
    }
    return path;
}

- (void)updateChart:(NSDictionary *)chart {
    CGFloat width = CGRectGetWidth(_plot.bounds), base = [chart[@"base"] doubleValue] * 16;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!_plot.sublayers.count) {
        CALayer *axis = [CALayer layer];
        axis.frame = CGRectMake(0, base, width, 0.5);
        axis.backgroundColor = [NSColor.whiteColor colorWithAlphaComponent:0.12].CGColor;
        [_plot addSublayer:axis];
    }
    NSUInteger index = 1;
    for (NSDictionary *line in chart[@"lines"]) {
        NSColor *color = hexColor(line[@"color"]);
        for (int part = 0; part < 2; part++) {
            BOOL fill = part == 0;
            CAShapeLayer *shape;
            if (index < _plot.sublayers.count) {
                shape = (CAShapeLayer *)_plot.sublayers[index];
            } else {
                shape = [CAShapeLayer layer];
                shape.frame = _plot.bounds;
                shape.lineJoin = kCALineJoinRound;
                shape.lineCap = kCALineCapRound;
                shape.lineWidth = 1.05;
                shape.strokeColor = fill ? NULL : color.CGColor;
                shape.fillColor = fill ? [color colorWithAlphaComponent:[line[@"opacity"] doubleValue]].CGColor : NULL;
                [_plot addSublayer:shape];
            }
            index++;
            CGPathRef path = linePath(line[@"points"], width, base, fill);
            if (!shape.path || !CGPathEqualToPath(shape.path, path)) {
                shape.path = path;
                if (_data && self.window.visible && line[@"from"]) {
                    CGPathRef from = linePath(line[@"from"], width, base, fill);
                    CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"path"];
                    move.fromValue = (__bridge id)from;
                    move.toValue = (__bridge id)path;
                    move.duration = transitionDuration;
                    move.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
                    [shape addAnimation:move forKey:@"path"];
                    CGPathRelease(from);
                }
            }
            CGPathRelease(path);
        }
    }
    while (_plot.sublayers.count > index)
        [_plot.sublayers.lastObject removeFromSuperlayer];
    [CATransaction commit];
}

- (void)updateMeter:(NSDictionary *)data {
    [CATransaction begin];
    [CATransaction setDisableActions:!_data || !self.window.visible];
    [CATransaction setAnimationDuration:transitionDuration];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    if (!_plot.sublayers.count) {
        NSColor *color = hexColor(data[@"color"]);
        _plot.frame = CGRectMake(11, 37.5, NSWidth(self.bounds) - 22, 5);
        _plot.cornerRadius = 2.5;
        _plot.backgroundColor = [color colorWithAlphaComponent:0.16].CGColor;
        CAGradientLayer *fill = [CAGradientLayer layer];
        fill.colors = @[(__bridge id)[color colorWithAlphaComponent:0.7].CGColor, (__bridge id)color.CGColor];
        fill.startPoint = CGPointMake(0, 0.5);
        fill.endPoint = CGPointMake(1, 0.5);
        fill.cornerRadius = 2.5;
        fill.anchorPoint = CGPointZero;
        [_plot addSublayer:fill];
    }
    CGFloat percent = [data[@"meter"] doubleValue];
    CGFloat width = NSWidth(_plot.bounds) * MAX(0, MIN(1, percent / 100));
    _plot.sublayers.firstObject.bounds = CGRectMake(0, 0, width, NSHeight(_plot.bounds));
    [CATransaction commit];
}
@end

@interface PanelButton : NSButton
@property (nonatomic) BOOL selected;
@property (nonatomic) BOOL plain;
@end

@implementation PanelButton {
    NSTrackingArea *_tracking;
    BOOL _hover;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking)
        [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingInVisibleRect | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways
        owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseEntered:(NSEvent *)event { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { _hover = NO; self.needsDisplay = YES; }

- (void)setSelected:(BOOL)selected {
    _selected = selected;
    self.contentTintColor = colors[selected ? @"link" : @"muted"];
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)rect {
    BOOL hovered = _hover && self.enabled;
    if (!_plain || hovered || _selected) {
        CGFloat radius = MIN(6, NSHeight(self.bounds) / 2);
        [colors[_selected ? @"active" : hovered ? @"hover" : @"control"] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:radius yRadius:radius] fill];
    }
    [super drawRect:rect];
}
@end

static PanelButton *button(NSView *parent, NSRect frame, NSString *title, id target, SEL action) {
    PanelButton *control = [[PanelButton alloc] initWithFrame:frame];
    control.title = title;
    control.target = target;
    control.action = action;
    control.bordered = NO;
    control.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    control.selected = NO;
    control.focusRingType = NSFocusRingTypeNone;
    [parent addSubview:control];
    return control;
}

static void buttonIcon(NSButton *button, NSString *name, NSString *description) {
    button.image = [NSImage imageNamed:name];
    button.imagePosition = NSImageOnly;
    button.toolTip = description;
    [button setAccessibilityLabel:description];
}

static NSSwitch *settingSwitch(NSView *group, CGFloat y, NSString *title, id target, SEL action) {
    NSSwitch *control = [NSSwitch new];
    control.target = target;
    control.action = action;
    [control setAccessibilityLabel:title];
    [control sizeToFit];
    [control setFrameOrigin:NSMakePoint(NSWidth(group.bounds) - NSWidth(control.frame) - 12,
                                       round(y - NSHeight(control.frame) / 2))];
    [group addSubview:control];
    return control;
}

static NSView *groupBox(NSView *body, CGFloat y, CGFloat height) {
    NSView *group = box(body, NSMakeRect(12, y, NSWidth(body.bounds) - 24, height), @"control", 10);
    group.layer.borderColor = colors[@"divider"].CGColor;
    group.layer.borderWidth = 0.6;
    return group;
}

@interface ProcessRow : FlippedView
@property (nonatomic, readonly) NSDictionary *row;
@property (nonatomic, readonly) NSRunningApplication *app;
- (instancetype)initWithFrame:(NSRect)frame barWidth:(CGFloat)barWidth target:(id)target action:(SEL)action;
- (void)show:(NSDictionary *)row;
@end

@implementation ProcessRow {
    CALayer *_fill;
    NSTextField *_name, *_pid, *_value;
    NSImageView *_icon;
    PanelButton *_end;
    BOOL _hover;
}

- (instancetype)initWithFrame:(NSRect)frame barWidth:(CGFloat)barWidth target:(id)target action:(SEL)action {
    if ((self = [super initWithFrame:frame])) {
        CGFloat width = frame.size.width;
        CGFloat barX = width - 70 - barWidth;
        NSView *track = box(self, NSMakeRect(barX, 13.5, barWidth, 3), @"track", 1.5);
        _fill = [CALayer layer];
        _fill.anchorPoint = CGPointZero;
        _fill.backgroundColor = [colors[@"link"] colorWithAlphaComponent:0.76].CGColor;
        _fill.cornerRadius = 1.5;
        [track.layer addSublayer:_fill];
        _icon = [[NSImageView alloc] initWithFrame:NSMakeRect(3, 4.5, 21, 21)];
        [self addSubview:_icon];
        _name = label(self, NSMakeRect(30, 6, barX - 114, 18), 12.5, YES);
        _name.font = [NSFont systemFontOfSize:12.5];
        _pid = label(self, NSMakeRect(barX - 83, 8, 76, 16), 10, NO);
        _pid.alignment = NSTextAlignmentRight;
        _pid.allowsDefaultTighteningForTruncation = YES;
        _pid.textColor = colors[@"pid"];
        _value = label(self, NSMakeRect(width - 67, 6, 64, 19), 12.5, YES);
        _value.alignment = NSTextAlignmentRight;
        _end = button(self, NSMakeRect(0, 2, 27, 26), @"", target, action);
        _end.plain = YES;
        buttonIcon(_end, @"end", @"结束进程");
        _end.hidden = YES;
        [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
            options:NSTrackingInVisibleRect | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways
            owner:self userInfo:nil]];
    }
    return self;
}

- (void)updateAction {
    BOOL showEnd = _hover && _end.enabled;
    _icon.hidden = showEnd;
    _end.hidden = !showEnd;
}

- (void)mouseEntered:(NSEvent *)event { _hover = YES; [self updateAction]; }
- (void)mouseExited:(NSEvent *)event { _hover = NO; [self updateAction]; }

- (void)show:(NSDictionary *)row {
    self.hidden = !row;
    if (!row) {
        _hover = NO;
        _row = nil;
        _app = nil;
        return;
    }
    if (![_row[@"pid"] isEqual:row[@"pid"]] || ![_row[@"start"] isEqual:row[@"start"]]) {
        pid_t pid = [row[@"pid"] intValue];
        _app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        _icon.image = _app.icon ?: [NSImage imageNamed:@"terminal"];
        _name.stringValue = _app.localizedName ?: row[@"name"];
        _name.toolTip = row[@"name"];
        _pid.stringValue = [NSString stringWithFormat:@"PID %d", pid];
        _end.enabled = _app && _app.activationPolicy == NSApplicationActivationPolicyRegular &&
            SameUserProcess(pid, [row[@"start"] unsignedLongLongValue]);
        [self updateAction];
    }
    if (![_row[@"width"] isEqual:row[@"width"]]) {
        [CATransaction begin];
        [CATransaction setDisableActions:!_row || !self.window.visible];
        [CATransaction setAnimationDuration:transitionDuration];
        [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
        _fill.bounds = CGRectMake(0, 0, [row[@"width"] doubleValue], 3);
        [CATransaction commit];
    }
    if (![_row[@"value"] isEqual:row[@"value"]])
        _value.stringValue = row[@"value"];
    _row = row;
}
@end

@interface DetailCanvas : FlippedView
@property (nonatomic, copy) NSDictionary *data;
@property (nonatomic, strong) PanelButton *wifiAccess;
@property (nonatomic, strong) CALayer *corePlot;
@property (nonatomic) NSInteger range;
@property (nonatomic) BOOL network;
@property (nonatomic, readonly) CGFloat tableTop;
@property (nonatomic, readonly) NSInteger rowCount;
@end

@implementation DetailCanvas
- (CGFloat)tableTop { return _network ? 248 : 210; }
- (CGFloat)rowsHeight { return NSHeight(self.bounds) - self.tableTop - 63; }
- (NSInteger)rowCount { return MAX(1, (NSInteger)(self.rowsHeight / 25)); }

static NSFont *detailFont(CGFloat size) {
    return [NSFont monospacedDigitSystemFontOfSize:size weight:size >= 14 ? NSFontWeightMedium : NSFontWeightRegular];
}

static void drawText(NSString *text, CGFloat x, CGFloat y, CGFloat width, CGFloat size, NSColor *color, BOOL right) {
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = right ? NSTextAlignmentRight : NSTextAlignmentLeft;
    style.lineBreakMode = NSLineBreakByTruncatingTail;
    [text drawInRect:NSMakeRect(x, y, width, size + 6) withAttributes:@{
        NSFontAttributeName: detailFont(size), NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: style}];
}

static const CGFloat tickSize = 10, tickGap = 8, chartPadding = 13;
static const CGFloat infoDividerHeight = 6 + 1 + 6;

- (CGFloat)infoRowTop:(NSUInteger)index {
    CGFloat top = self.tableTop + 10 + index * 24;
    for (NSNumber *divider in _data[@"infoDividers"]) {
        if (divider.unsignedIntegerValue > index)
            break;
        top += infoDividerHeight;
    }
    return top;
}

static void drawGraph(NSDictionary *chart, NSRect frame) {
    CGFloat base = [chart[@"base"] doubleValue] * frame.size.height;
    NSArray *ticks = chart[@"ticks"];
    for (NSUInteger i = 0; i < ticks.count; i++) {
        CGFloat y = frame.origin.y + frame.size.height * i / 4;
        drawText(ticks[i][@"text"], chartPadding, y - 6, frame.origin.x - chartPadding - tickGap,
                 tickSize, hexColor(ticks[i][@"color"]), YES);
        if (y == frame.origin.y + base)
            continue;
        NSBezierPath *grid = [NSBezierPath bezierPath];
        [grid moveToPoint:NSMakePoint(frame.origin.x, y)];
        [grid lineToPoint:NSMakePoint(NSMaxX(frame), y)];
        [grid setLineDash:(CGFloat[]){2.6, 3.4} count:2 phase:0];
        grid.lineWidth = 0.7;
        [[colors[@"text"] colorWithAlphaComponent:i % 2 ? 0.15 : 0.2] setStroke];
        [grid stroke];
    }
    NSColor *baseline = ticks.count ? [colors[@"text"] colorWithAlphaComponent:0.32] : colors[@"divider"];
    [baseline setFill];
    NSRectFill(NSMakeRect(frame.origin.x, frame.origin.y + base - (ticks.count ? 0.5 : 0), frame.size.width, 1));
    for (NSDictionary *line in chart[@"lines"]) {
        NSBezierPath *path = [NSBezierPath bezierPath];
        path.lineWidth = 1.4;
        path.lineJoinStyle = NSLineJoinStyleRound;
        CGFloat start = 0;
        for (NSArray *point in line[@"points"]) {
            NSPoint p = NSMakePoint(frame.origin.x + [point[0] doubleValue] * frame.size.width,
                                    frame.origin.y + [point[1] doubleValue] * frame.size.height);
            if ([path isEmpty]) {
                start = p.x;
                [path moveToPoint:p];
            } else {
                [path lineToPoint:p];
            }
        }
        if ([path isEmpty])
            continue;
        NSColor *color = hexColor(line[@"color"]);
        NSPoint end = path.currentPoint;
        [color setStroke];
        [path stroke];
        [path lineToPoint:NSMakePoint(NSMaxX(frame), frame.origin.y + base)];
        [path lineToPoint:NSMakePoint(start, frame.origin.y + base)];
        [path closePath];
        if (ticks.count) {
            NSGradient *fill = [[NSGradient alloc] initWithStartingColor:[color colorWithAlphaComponent:0.055]
                                                           endingColor:[color colorWithAlphaComponent:0.28]];
            [NSGraphicsContext saveGraphicsState];
            [path addClip];
            [fill drawFromPoint:NSMakePoint(start, frame.origin.y + base) toPoint:NSMakePoint(start, NSMinY(frame)) options:0];
            [NSGraphicsContext restoreGraphicsState];
            [color setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(end.x - 2.2, end.y - 2.2, 4.4, 4.4)] fill];
        } else {
            [[color colorWithAlphaComponent:0.16] setFill];
            [path fill];
        }
    }
}

- (void)drawRect:(NSRect)rect {
    NSDictionary *data = self.data;
    if (!data)
        return;
    CGFloat width = NSWidth(self.bounds);
    NSColor *tint = hexColor(data[@"tint"]), *other = hexColor(data[@"other"]);
    NSColor *text = colors[@"text"], *muted = colors[@"muted"];
    [colors[@"card"] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, width, 199) xRadius:10 yRadius:10] fill];
    drawText(_network ? @"全局网速" : @"实时趋势", 13, 14, 100, 13, text, NO);
    drawText(data[@"primary"], 13, 45, 158, 19, tint, NO);
    drawText(data[@"secondary"], 167, 50, width - 180, 13, other, YES);
    NSDictionary *attributes = @{NSFontAttributeName: detailFont(tickSize)};
    CGFloat tickWidth = 0;
    for (NSDictionary *tick in data[@"chart"][@"ticks"])
        tickWidth = MAX(tickWidth, [tick[@"text"] sizeWithAttributes:attributes].width);
    CGFloat left = chartPadding + ceil(tickWidth) + tickGap;
    BOOL hasNote = [data[@"note"] length] > 0;
    CGFloat axisY = hasNote ? 158 : 176;
    drawGraph(data[@"chart"], NSMakeRect(left, 79, width - left - 16, axisY - 79 - 7));
    drawText(_range == 60 ? @"1 分钟前" : _range == 300 ? @"5 分钟前" : @"1 小时前", left, axisY, 90, 10, muted, NO);
    drawText(@"现在", width - 63, axisY, 50, 10, muted, YES);
    if (hasNote)
        drawText(data[@"note"], 13, 176, width - 26, 11, muted, NO);
    CGFloat y = self.tableTop;
    if ([data[@"table"] boolValue]) {
        drawText(@"进程", 3, y + 37, 115, 11, muted, NO);
        drawText(@"PID", 119, y + 37, 49, 11, muted, YES);
        CGFloat rowHeight = self.rowsHeight / self.rowCount;
        y += 63;
        for (NSArray *row in data[@"rows"]) {
            drawText(row[0], 3, y, 115, 12, text, NO);
            drawText(row[1], 119, y + 1, 49, 11, muted, YES);
            drawText(row[2], 169, y, 83, 11.5, tint, YES);
            drawText(row[3], 253, y, 86, 11.5, other, YES);
            y += rowHeight;
        }
        return;
    }
    [colors[@"card"] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, y, width, NSHeight(self.bounds) - y)
                                     xRadius:10 yRadius:10] fill];
    y += 10;
    if (_corePlot) {
        NSArray *bars = data[@"cores"];
        NSUInteger split = 0;
        while (split < bars.count && ![bars[split][@"efficiency"] boolValue])
            ++split;
        CGFloat span = width - 24;
        CGFloat boundary = split < bars.count ? span * [bars[split][@"x"] doubleValue] : span;
        if (split && boundary >= 84 && span - boundary >= 76) {
            drawText(@"性能核", 12, y, 42, 12, text, NO);
            drawText([NSString stringWithFormat:@"%lu 核", (unsigned long)split], 12, y, boundary - 12, 11, muted, YES);
            drawText(@"能效核", 12 + boundary, y, 42, 12, text, NO);
            drawText([NSString stringWithFormat:@"%lu 核", (unsigned long)(bars.count - split)], width - 52, y, 40, 11, muted, YES);
        } else {
            drawText(@"核心占用", 12, y, 100, 12, text, NO);
            NSString *summary = bars.count ? [NSString stringWithFormat:@"%lu 个逻辑 CPU", (unsigned long)bars.count] : @"正在读取…";
            drawText(summary, width - 150, y, 138, 11, muted, YES);
        }
        NSUInteger stride = MAX(1, (NSUInteger)ceil(bars.count * 13 / span));
        for (NSUInteger i = 0; i < bars.count; i += stride) {
            NSDictionary *bar = bars[i];
            NSString *index = [bar[@"core"] stringValue];
            CGFloat center = 12 + span * ([bar[@"x"] doubleValue] + [bar[@"width"] doubleValue] / 2);
            CGFloat w = [index sizeWithAttributes:@{NSFontAttributeName:detailFont(9.5)}].width;
            drawText(index, center - w / 2, y + 89, ceil(w) + 2, 9.5, muted, NO);
        }
        return;
    }
    NSArray *info = data[@"info"];
    if ([info.firstObject[0] isEqual:@"内存压力"]) {
        drawText(info[0][0], 12, y, 120, 12, muted, NO);
        NSDictionary *pressure = data[@"pressure"];
        NSString *tint = [pressure isKindOfClass:NSDictionary.class] ? [pressure[@"lines"] firstObject][@"color"] : nil;
        drawText(info[0][1], width - 104, y, 92, 12, tint ? hexColor(tint) : text, YES);
        if ([pressure isKindOfClass:NSDictionary.class])
            drawGraph(pressure, NSMakeRect(12, y + 24, width - 24, 28));
        y += 60;
        for (NSUInteger i = 1; i < info.count; i++) {
            CGFloat x = 12 + ((i - 1) % 2) * width / 2;
            CGFloat top = y + ((i - 1) / 2) * 24;
            BOOL full = i == info.count - 1 && i % 2;
            CGFloat span = (full ? width : width / 2) - 24;
            drawText(info[i][0], x, top, span - 74, 11, muted, NO);
            drawText(info[i][1], x + span - 74, top, 74, 11, text, YES);
        }
        return;
    }
    for (NSUInteger i = 0; i < info.count; i++) {
        y = [self infoRowTop:i];
        if ([data[@"infoDividers"] containsObject:@(i)]) {
            // 文字从行顶起画，分隔线对齐相邻两行文字的中点。
            [[NSColor.whiteColor colorWithAlphaComponent:0.2] setFill];
            NSRectFill(NSMakeRect(12, y - infoDividerHeight - 4 + 6, width - 24, 1));
        }
        NSArray *pair = info[i];
        BOOL wide = [pair[0] isEqual:@"网卡累计"];
        drawText(pair[0], 12, y, wide ? 82 : 182, 12, [pair[1] length] ? muted : colors[@"link"], NO);
        if (_wifiAccess && !_wifiAccess.hidden && _wifiAccess.tag == i)
            continue;
        drawText(pair[1], wide ? 94 : 195, y, width - (wide ? 106 : 207), 12,
                 [pair[0] isEqual:@"协商速率"] ? colors[@"link"] : text, YES);
    }
}
@end

@implementation Dashboard {
    CLLocationManager *_wifiLocation;
    NSString *_detailKey;
    BOOL _connection;
    NSInteger _column, _range;
    DetailCanvas *_canvas;
    NSMutableArray<PanelButton *> *_periods;
    PanelButton *_left, *_right;
    NSSearchField *_detailSearch;
    JSValue *_model;
    NSDictionary *_layout;
    void (^_onChange)(BOOL);
    NSScrollView *_scroll;
    FlippedView *_toolbar, *_body, *_footer;
    NSView *_handle;
    CGFloat _width, _bodyHeight;
    NSTextField *_search, *_empty, *_status, *_cpuName;
    PanelButton *_cpu, *_memory, *_cancel, *_confirm;
    NSSwitch *_login;
    NSButton *_launch;
    NSMutableArray<Card *> *_cards;
    NSMutableArray<ProcessRow *> *_rows;
    ProcessRow *_pending;
    BOOL _byMemory;
}

- (instancetype)initWithModel:(JSValue *)model onChange:(void (^)(BOOL))onChange {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _model = model;
        _onChange = [onChange copy];
        _layout = model[@"panel"].toDictionary;
        _width = [_layout[@"width"] doubleValue];
        transitionDuration = [_layout[@"transitionMs"] doubleValue] / 1000;
        NSMutableDictionary *palette = [NSMutableDictionary dictionary];
        [model[@"colors"].toDictionary enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *hex, BOOL *stop) {
            palette[key] = hexColor(hex);
        }];
        palette[@"control"] = [NSColor.whiteColor colorWithAlphaComponent:0.07];
        palette[@"divider"] = [NSColor.whiteColor colorWithAlphaComponent:0.11];
        palette[@"hover"] = [NSColor.whiteColor colorWithAlphaComponent:0.14];
        palette[@"active"] = [palette[@"link"] colorWithAlphaComponent:0.16];
        palette[@"track"] = [palette[@"text"] colorWithAlphaComponent:0.095];
        palette[@"segment"] = [NSColor.blackColor colorWithAlphaComponent:0.165];
        colors = palette;
    }
    return self;
}

- (void)loadView {
    self.view = [[FlippedView alloc] initWithFrame:NSZeroRect];
    self.view.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.view.wantsLayer = YES;
    self.view.layer.backgroundColor = colors[@"background"].CGColor;
    self.view.layer.borderColor = [NSColor.whiteColor colorWithAlphaComponent:0.22].CGColor;
    self.view.layer.borderWidth = 0.75;
    self.view.layer.cornerRadius = 12;
    self.view.layer.cornerCurve = kCACornerCurveContinuous;
    self.view.layer.masksToBounds = YES;
    _toolbar = [[FlippedView alloc] initWithFrame:NSZeroRect];
    _footer = [[FlippedView alloc] initWithFrame:NSZeroRect];
    [self.view addSubview:_toolbar];
    [self.view addSubview:_footer];
    _body = [[FlippedView alloc] initWithFrame:self.view.bounds];
    _scroll = scrollView(self.view, _body, self.view.bounds);
}

- (void)viewDidLayout {
    [super viewDidLayout];
    // 屏幕高度不足时保持工具栏和底栏可见，只滚动监控内容。
    CGFloat top = NSMaxY(_toolbar.frame);
    CGFloat bottom = NSHeight(self.view.bounds) - 52;
    _footer.frame = NSMakeRect(0, bottom, NSWidth(self.view.bounds), 52);
    _scroll.frame = NSMakeRect(0, top, NSWidth(self.view.bounds), MAX(0, bottom - top));
}

- (void)prepareToShow {
    _showingSettings = _pinned = _connection = NO;
    _detailKey = nil;
    _search.stringValue = @"";
    if (!self.isViewLoaded)
        [self loadView];
    [self layoutDashboard];
}

- (CGFloat)toolbar {
    CGFloat y = 12;
    _handle = box(_toolbar, NSMakeRect(_width / 2 - 5, 5, 34, 4), @"divider", 2);
    _handle.hidden = !_pinned;
    if (_showingSettings) {
        PanelButton *back = button(_toolbar, NSMakeRect(13, y, 28, 28), @"", self, @selector(settings));
        buttonIcon(back, @"back", @"返回监控");
        NSTextField *title = label(_toolbar, NSMakeRect(48, y + 3, _width - 72, 22), 15, YES);
        title.stringValue = @"监控设置";
        title.alignment = NSTextAlignmentCenter;
    } else {
        if (_detailKey) {
            PanelButton *back = button(_toolbar, NSMakeRect(13, y, 28, 28), @"", self, @selector(backToOverview));
            buttonIcon(back, @"back", @"返回监控");
            NSTextField *title = label(_toolbar, NSMakeRect(50, y + 3, 200, 22), 15, YES);
            title.stringValue = [[_model[@"sections"][_detailKey] toString] stringByAppendingString:@" 详情"];
            if ([_detailKey isEqual:@"cpu"]) {
                CGFloat x = NSMinX(title.frame) + title.intrinsicContentSize.width + 9;
                _cpuName = label(_toolbar, NSMakeRect(x, y + 6, _width - 56 - x, 18), 12, NO);
            }
        } else {
            NSImageView *logo = [[NSImageView alloc] initWithFrame:NSMakeRect(15, y + 2, 24, 24)];
            logo.image = [NSImage imageNamed:@"rings"];
            [_toolbar addSubview:logo];
            label(_toolbar, NSMakeRect(44, y + 2, 210, 24), 15, YES).stringValue = @"系统监控";
        }
        PanelButton *pin = button(_toolbar, NSMakeRect(_width - 51, y, 28, 28), @"", self, @selector(pin:));
        pin.plain = YES;
        [self updatePin:pin];
        PanelButton *settings = button(_toolbar, NSMakeRect(_width - 17, y, 28, 28), @"", self, @selector(settings));
        settings.plain = YES;
        buttonIcon(settings, @"settings", @"监控设置");
    }
    return y + 38;
}

- (void)processControls:(CGFloat)y {
    NSView *search = box(_body, NSMakeRect(12, y, _width - 116, 28), @"control", 8);
    NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(9, 7, 14, 14)];
    icon.image = [NSImage imageNamed:@"search"];
    icon.accessibilityLabel = @"搜索";
    [search addSubview:icon];
    if (!_search) {
        _search = [[NSTextField alloc] initWithFrame:NSMakeRect(27, 5, NSWidth(search.bounds) - 38, 18)];
        _search.bordered = NO;
        _search.drawsBackground = NO;
        _search.focusRingType = NSFocusRingTypeNone;
        _search.font = [NSFont systemFontOfSize:12];
        _search.textColor = colors[@"text"];
        _search.placeholderAttributedString = [[NSAttributedString alloc] initWithString:@"搜索进程或 PID"
            attributes:@{NSForegroundColorAttributeName: colors[@"pid"]}];
        _search.usesSingleLineMode = YES;
        _search.delegate = self;
    }
    [search addSubview:_search];

    NSView *sort = box(_body, NSMakeRect(_width - 95, y, 107, 28), @"segment", 8);
    _cpu = button(sort, NSMakeRect(2, 2, 54, 24), @"CPU", self, @selector(sort:));
    _memory = button(sort, NSMakeRect(56, 2, 49, 24), @"内存", self, @selector(sort:));
    _cpu.plain = _memory.plain = YES;
}

- (CGFloat)settingsPage {
    JSValue *prefs = _model[@"prefs"];
    NSArray *keys = _model[@"sectionKeys"].toArray;
    CGFloat height = [_layout[@"settingHeight"] doubleValue];
    CGFloat y = 0;
    label(_body, NSMakeRect(12, y, _width, 16), 11, NO).stringValue = @"显示项目";
    y += 20;
    NSView *items = groupBox(_body, y, height * keys.count);
    for (NSUInteger i = 0; i < keys.count; ++i) {
        NSString *key = keys[i], *title = [_model[@"sections"][key] toString];
        CGFloat center = (i + 0.5) * height;
        if (i)
            box(items, NSMakeRect(12, i * height, _width - 24, 0.5), @"divider", 0);
        NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(12, center - 8, 16, 16)];
        icon.image = [NSImage imageNamed:key];
        [items addSubview:icon];
        label(items, NSMakeRect(36, center - 9, 180, 19), 13, YES).stringValue = title;
        NSSwitch *control = settingSwitch(items, center, title, self, @selector(toggle:));
        control.identifier = key;
        control.state = [prefs[@"visible"][key] toBool];
    }
    y += NSHeight(items.frame) + 10;
    label(_body, NSMakeRect(12, y, _width, 16), 11, NO).stringValue = @"通用";
    y += 20;
    NSView *general = groupBox(_body, y, 2 * height);
    label(general, NSMakeRect(10, 14, 140, 19), 12, YES).stringValue = @"状态栏主题";
    NSArray *themes = @[@"dark", @"white"];
    NSArray *titles = @[@"深底", @"浅底"];
    for (NSUInteger i = 0; i < themes.count; ++i) {
        PanelButton *choice = button(general, NSMakeRect(_width - 96 + i * 45, 12, 39, 22),
            titles[i], self, @selector(statusTheme:));
        choice.identifier = themes[i];
        choice.selected = [[prefs[@"statusTheme"] toString] isEqual:choice.identifier];
    }
    box(general, NSMakeRect(12, height, _width - 24, 0.5), @"divider", 0);
    label(general, NSMakeRect(10, height + 14, 160, 19), 12, YES).stringValue = @"登录时启动";
    _login = settingSwitch(general, height * 1.5, @"登录时启动", self, @selector(toggleLogin));
    _login.state = LaunchAtLogin();
    PanelButton *quit = button(_footer, NSMakeRect(_width - 64, 17, 76, 23), @"退出监控", self, @selector(quit));
    quit.contentTintColor = colors[@"warning"];
    return y + NSHeight(general.frame);
}

- (void)layoutDashboard {
    _pending = nil;
    _cpuName = nil;
    _toolbar.subviews = @[];
    _body.subviews = @[];
    _footer.subviews = @[];
    _cards = [NSMutableArray array];
    _rows = [NSMutableArray array];
    BOOL processes = [_model[@"prefs"][@"visible"][@"processes"] toBool];
    CGFloat header = [self toolbar];
    _toolbar.frame = NSMakeRect(0, 0, _width + 24, header);
    CGFloat height = [_layout[@"height"] doubleValue];
    NSScreen *screen = self.view.window.screen ?: NSScreen.mainScreen;
    if (screen)
        height = MIN(height, NSHeight(screen.visibleFrame) - 36);
    _bodyHeight = height - header - 52;
    box(_footer, NSMakeRect(15, 8, _width - 6, 0.5), @"divider", 0);
    _canvas = nil;
    _detailSearch = nil;
    _periods = nil;
    _left = _right = nil;
    CGFloat y = _showingSettings ? [self settingsPage] : _detailKey ? [self detailPage] : [self overview:processes];
    CGFloat bodyHeight = _canvas ? MAX(NSHeight(_canvas.frame), y) : y;
    [_body setFrameSize:NSMakeSize(_width + 24, bodyHeight)];
    NSSize size = NSMakeSize(_width + 24, height);
    self.preferredContentSize = size;
    [self.view setFrameSize:size];
    self.view.needsLayout = YES;
    [self.view layoutSubtreeIfNeeded];
    [_body scrollPoint:NSZeroPoint];
}

- (CGFloat)processRowsAt:(CGFloat)y {
    CGFloat h = [_layout[@"rowHeight"] doubleValue], available = _bodyHeight - y;
    NSInteger count = [[_model invokeMethod:@"processRowCount" withArguments:@[@(available)]] toInt32];
    CGFloat height = count > 1 ? available : h;
    CGFloat step = count > 1 ? (height - h) / (count - 1) : 0;
    FlippedView *list = [[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, _width, height)];
    _empty = label(list, NSMakeRect(0, 0, _width, 20), 11, NO);
    _empty.alignment = NSTextAlignmentCenter;
    for (NSInteger i = 0; i < count; ++i) {
        ProcessRow *row = [[ProcessRow alloc] initWithFrame:NSMakeRect(0, round(i * step), _width, h)
            barWidth:[_layout[@"processBarWidth"] doubleValue] target:self action:@selector(requestEnd:)];
        [list addSubview:row];
        [_rows addObject:row];
    }
    [list setFrameOrigin:NSMakePoint(12, y)];
    [_body addSubview:list];
    return y + height;
}

- (void)processFooter {
    CGFloat footerY = 18;
    _status = label(_footer, NSMakeRect(15, footerY + 4, _width - 112, 17), 11, NO);
    _status.textColor = colors[@"pid"];
    _cancel = button(_footer, NSMakeRect(_width - 90, footerY + 1, 36, 21), @"取消", self, @selector(cancelEnd));
    _confirm = button(_footer, NSMakeRect(_width - 48, footerY + 1, 60, 21), @"确认结束", self, @selector(endProcess));
    _confirm.contentTintColor = colors[@"warning"];
    _launch = [NSButton buttonWithTitle:@"活动监视器 ↗" target:self action:@selector(activityMonitor)];
    _launch.frame = NSMakeRect(_width - 70, footerY, 84, 23);
    _launch.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    _launch.bordered = NO;
    _launch.contentTintColor = colors[@"link"];
    [_footer addSubview:_launch];
    [self cancelEnd];
}

- (CGFloat)overview:(BOOL)processes {
    CGFloat y = 0;
    NSArray *cards = [_model invokeMethod:@"cards" withArguments:@[]].toArray;
    if (cards.count) {
        CGFloat gap = [_layout[@"columnGap"] doubleValue];
        CGFloat width = (_width - gap) / 2;
        CGFloat height = [_layout[@"cardHeight"] doubleValue];
        for (NSUInteger i = 0; i < cards.count; ++i) {
            if (i && i % 2 == 0)
                y += height + [_layout[@"cardGap"] doubleValue];
            BOOL full = i % 2 == 0 && i + 1 == cards.count;
            NSRect rect = NSMakeRect(12 + (i % 2) * (width + gap), y, full ? _width : width, height);
            Card *card = [[Card alloc] initWithFrame:rect];
            card.data = cards[i];
            [_cards addObject:card];
            [_body addSubview:card];
            PanelButton *open = button(card, card.bounds, @"", self, @selector(openCard:));
            open.plain = YES;
            open.identifier = cards[i][@"key"];
            [open setAccessibilityLabel:[cards[i][@"title"] stringByAppendingString:@"详情"]];
        }
        y += height;
    }
    if (processes) {
        if (cards.count)
            y += 10;
        [self processControls:y];
        y += 36;
        y = [self processRowsAt:y];
    } else if (!cards.count) {
        label(_body, NSMakeRect(10, y + 8, _width, 19), 11, NO).stringValue = @"在设置中选择要显示的项目";
        y += 27;
    }
    [self processFooter];
    return y;
}

- (NSString *)samplingPage {
    if (_showingSettings)
        return @"settings";
    return _connection ? @"connection" : _detailKey ?: @"";
}

- (void)openCard:(NSButton *)sender {
    _detailKey = sender.identifier;
    _connection = [_detailKey isEqual:@"network"];
    _column = 0;
    _range = 60;
    [self changePage];
}

- (void)changePage {
    if (_detailKey)
        [_model invokeMethod:@"select" withArguments:@[_detailKey, @(_connection)]];
    else
        [_model invokeMethod:@"select" withArguments:@[]];
    [self layoutDashboard];
    _onChange(NO);
}

- (void)backToOverview {
    _detailKey = nil;
    _connection = NO;
    [self changePage];
}

- (void)networkTab:(NSButton *)sender {
    if (_connection == sender.tag)
        return;
    _connection = sender.tag;
    [self changePage];
}

- (void)changeRange:(PanelButton *)sender {
    _range = sender.tag;
    for (PanelButton *control in _periods)
        control.selected = control == sender;
    [self renderDetail];
}

- (void)sortDetail:(NSButton *)sender {
    if (_column == sender.tag)
        return;
    _column = sender.tag;
    [self renderDetail];
}

- (CGFloat)detailPage {
    BOOL net = [_detailKey isEqual:@"network"];
    _canvas = [[DetailCanvas alloc] initWithFrame:NSMakeRect(12, 0, _width, _bodyHeight)];
    _canvas.network = net;
    [_body addSubview:_canvas];
    _periods = [NSMutableArray array];
    for (int i = 0; i < 3; ++i) {
        PanelButton *b = button(_canvas, NSMakeRect(_width - 166 + i * 52, 10, 49, 24),
            @[@"1 分钟", @"5 分钟", @"1 小时"][i], self, @selector(changeRange:));
        b.tag = (NSInteger[]){60, 300, 3600}[i];
        b.selected = b.tag == _range;
        [_periods addObject:b];
    }
    if (net) {
        for (int i = 0; i < 2; ++i) {
            BOOL connection = i == 0;
            PanelButton *tab = button(_canvas, NSMakeRect(i * 174, 208, 170, 30),
                connection ? @"连接信息" : @"进程流量", self, @selector(networkTab:));
            tab.tag = connection;
            tab.selected = _connection == connection;
        }
    }
    if ([_detailKey isEqual:@"cpu"] || [_detailKey isEqual:@"memory"]) {
        // 预留首个采样到达前的空间，避免进程列表跳动。
        BOOL cpu = [_detailKey isEqual:@"cpu"];
        CGFloat fields = cpu ? coreSectionHeight : 24 + 36 + 3 * 24;
        CGFloat height = _canvas.tableTop + 20 + fields;
        [_canvas setFrameSize:NSMakeSize(_width, height)];
        if (cpu) {
            _canvas.wantsLayer = YES;
            _canvas.corePlot = [CALayer layer];
            _canvas.corePlot.frame = CGRectMake(12, _canvas.tableTop + 32, _width - 24, 63);
            [_canvas.layer addSublayer:_canvas.corePlot];
        }
        CGFloat bottom = [self processRowsAt:height + 8];
        [self processFooter];
        [self renderDetail];
        return bottom;
    }
    _status = label(_footer, NSMakeRect(15, 22, 224, 18), 11, NO);
    _detailSearch = nil;
    if ([_detailKey isEqual:@"disk"] || (net && !_connection)) {
        CGFloat y = _canvas.tableTop;
        _detailSearch = [[NSSearchField alloc] initWithFrame:NSMakeRect(0, y, _width, 27)];
        _detailSearch.placeholderString = @"搜索进程或 PID";
        _detailSearch.delegate = self;
        [_canvas addSubview:_detailSearch];
        _left = button(_canvas, NSMakeRect(176, y + 32, 80, 24), @"", self, @selector(sortDetail:));
        _right = button(_canvas, NSMakeRect(263, y + 32, 80, 24), @"", self, @selector(sortDetail:));
        _left.plain = _right.plain = YES;
        _left.alignment = _right.alignment = NSTextAlignmentRight;
        _left.tag = 0;
        _right.tag = 1;
    }
    button(_footer, NSMakeRect(_width - 85, 18, 97, 24), @"活动监视器 ↗", self, @selector(activityMonitor)).plain = YES;
    [self renderDetail];
    return _bodyHeight;
}

- (void)requestWifiAccess {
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

- (void)updateWifiAccess {
    NSInteger row = [_canvas.data[@"missingSsidRow"] integerValue];
    if (row < 0) {
        _canvas.wifiAccess.hidden = YES;
        return;
    }
    if (!_wifiLocation)
        _wifiLocation = [CLLocationManager new];
    CLAuthorizationStatus status = _wifiLocation.authorizationStatus;
    if (status == kCLAuthorizationStatusAuthorized) {
        _canvas.wifiAccess.hidden = YES;
        return;
    }
    if (!_canvas.wifiAccess) {
        _canvas.wifiAccess = button(_canvas, NSZeroRect, @"", self, @selector(requestWifiAccess));
        _canvas.wifiAccess.plain = YES;
    }
    PanelButton *access = _canvas.wifiAccess;
    access.hidden = NO;
    access.tag = row;
    access.enabled = status != kCLAuthorizationStatusRestricted;
    access.contentTintColor = colors[access.enabled ? @"link" : @"muted"];
    access.title = status == kCLAuthorizationStatusNotDetermined ? @"授权定位以显示名称" :
        status == kCLAuthorizationStatusDenied ? @"打开定位设置 ↗" : @"定位权限受限";
    access.frame = NSMakeRect(_width - 128, [_canvas infoRowTop:row] - 3, 122, 22);
}

- (void)renderDetail {
    NSDictionary *data = [_model invokeMethod:@"view" withArguments:@[
        @(_range), _detailSearch.stringValue ?: @"", @(_column), @(_canvas.rowCount)]].toDictionary;
    if (!data)
        return;
    _canvas.range = _range;
    if (_canvas.corePlot && ![_canvas.data[@"cores"] isEqual:data[@"cores"]])
        updateCoreBars(_canvas.corePlot, data[@"cores"], _canvas.window.visible);
    _canvas.data = data;
    if (_connection)
        [self updateWifiAccess];
    _canvas.needsDisplay = YES;
    if (_rows.count) {
        _cpuName.stringValue = data[@"cpuName"];
        return;
    }
    CGFloat height = _bodyHeight;
    if (_detailSearch) {
        _left.title = data[@"columns"][0];
        _right.title = data[@"columns"][1];
        _left.selected = _column == 0;
        _right.selected = _column == 1;
        _status.stringValue = _canvas.network ? [@"TCP + UDP    " stringByAppendingString:data[@"status"]] : data[@"status"];
    } else {
        _status.stringValue = @"实时监控";
        height = MAX(height, _canvas.tableTop + 20 + [data[@"info"] count] * 24 +
            [data[@"infoDividers"] count] * infoDividerHeight +
            ([data[@"pressure"] isKindOfClass:NSDictionary.class] ? 36 : 0));
    }
    [_canvas setFrameSize:NSMakeSize(_width, height)];
    [_body setFrameSize:NSMakeSize(_width + 24, height)];
}

- (void)settings {
    _detailKey = nil;
    _connection = NO;
    _showingSettings = !_showingSettings;
    [self layoutDashboard];
    _onChange(NO);
}

- (void)updatePin:(PanelButton *)pin {
    buttonIcon(pin, _pinned ? @"pin-fill" : @"pin", _pinned ? @"取消固定" : @"固定面板");
    pin.selected = _pinned;
    _handle.hidden = !_pinned;
}

- (void)pin:(PanelButton *)pin {
    _pinned = !_pinned;
    [self updatePin:pin];
    _onChange(NO);
}

- (void)toggle:(NSSwitch *)item {
    [_model invokeMethod:@"toggle" withArguments:@[item.identifier]];
    if ([item.identifier isEqual:@"processes"])
        _search.stringValue = @"";
    _onChange(YES);
}

- (void)statusTheme:(PanelButton *)item {
    _model[@"prefs"][@"statusTheme"] = item.identifier;
    [self selectChoice:item];
}

- (void)selectChoice:(PanelButton *)item {
    if (item.selected)
        return;
    for (NSView *control in item.superview.subviews)
        if ([control isKindOfClass:PanelButton.class])
            ((PanelButton *)control).selected = control == item;
    _onChange(YES);
}

- (void)toggleLogin {
    NSError *error = nil;
    if (!SetLaunchAtLogin(_login.state == NSControlStateValueOn, &error))
        [NSApp presentError:error];
    _login.state = LaunchAtLogin();
}

- (void)activityMonitor {
    NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.ActivityMonitor"];
    if (!url || ![NSWorkspace.sharedWorkspace openURL:url])
        _status.stringValue = @"无法打开活动监视器";
}

- (void)quit {
    [NSApp terminate:nil];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object == _detailSearch) {
        [self renderDetail];
        return;
    }
    [self cancelEnd];
}

- (void)sort:(NSButton *)sender {
    _byMemory = sender == _memory;
    [self cancelEnd];
}

- (void)renderProcesses {
    if (!_rows.count || _pending)
        return;
    if (!_detailKey) {
        _cpu.selected = !_byMemory;
        _memory.selected = _byMemory;
        _cpu.title = _byMemory ? @"CPU" : @"CPU ↓";
        _memory.title = _byMemory ? @"内存 ↓" : @"内存";
    }
    NSString *sort = _byMemory ? @"rss" : @"cpu";
    NSArray *rows = [_model invokeMethod:@"processes" withArguments:@[_search.stringValue ?: @"", sort, @(_rows.count)]].toArray;
    NSInteger total = [_model invokeMethod:@"count" withArguments:@[]].toInt32;
    _empty.hidden = rows.count > 0;
    _empty.stringValue = total ? @"没有匹配的进程" : @"正在读取进程…";
    _status.stringValue = [NSString stringWithFormat:@"%ld 个进程", (long)total];
    for (NSUInteger i = 0; i < _rows.count; ++i)
        [_rows[i] show:i < rows.count ? rows[i] : nil];
}

- (void)requestEnd:(NSButton *)sender {
    _pending = (ProcessRow *)sender.superview;
    _status.stringValue = [NSString stringWithFormat:@"结束 PID %@（%@）？", _pending.row[@"pid"], _pending.row[@"name"]];
    _cancel.hidden = _confirm.hidden = NO;
    _launch.hidden = YES;
}

- (void)cancelEnd {
    _pending = nil;
    _cancel.hidden = _confirm.hidden = YES;
    _launch.hidden = NO;
    [self renderProcesses];
}

- (void)endProcess {
    NSRunningApplication *app = _pending.app;
    NSDictionary *row = _pending.row;
    [self cancelEnd];
    if (!app || app.terminated || app.activationPolicy != NSApplicationActivationPolicyRegular ||
        app.processIdentifier != [row[@"pid"] intValue] ||
        !SameUserProcess(app.processIdentifier, [row[@"start"] unsignedLongLongValue]) || ![app terminate])
        _status.stringValue = @"进程已变化或无法退出";
}

- (void)refreshDetails:(BOOL)details {
    if (_showingSettings)
        return;
    if (_detailKey) {
        // 内存页等压力、交换空间和进程返回后一起刷新，避免每秒绘制两次。
        if (!details && [_detailKey isEqual:@"memory"])
            return;
        [self renderDetail];
        if (details)
            [self renderProcesses];
        return;
    }
    NSArray *data = [_model invokeMethod:@"cards" withArguments:@[details ? @"details" : @"usage"]].toArray;
    for (NSUInteger i = 0; i < _cards.count; ++i)
        _cards[i].data = data[i];
    if (details)
        [self renderProcesses];
}
@end
