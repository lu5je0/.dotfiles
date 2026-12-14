#import "Dashboard.h"
#import "Login.h"
#import "Sampler.h"
#import <QuartzCore/QuartzCore.h>

static NSColor *rgb(unsigned hex) {
    return [NSColor colorWithSRGBRed:(hex >> 16) / 255.0 green:((hex >> 8) & 255) / 255.0
                              blue:(hex & 255) / 255.0 alpha:1];
}

static NSColor *hexColor(NSString *hex) {
    return rgb((unsigned)strtoul(hex.UTF8String + 1, NULL, 16));
}

@implementation RingView {
    NSArray<CAShapeLayer *> *_tracks;
    NSArray<CAShapeLayer *> *_arcs;
}

- (instancetype)initWithButton:(NSStatusBarButton *)button rings:(NSArray *)rings width:(CGFloat)width {
    NSRect frame = NSMakeRect(round(NSMidX(button.bounds) - 8), round(NSMidY(button.bounds) - 8), 16, 16);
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
        // 按钮有图像时，AppKit 才会在非活动屏幕上连同自绘双环一起淡化。
        button.image = [NSImage new];
        [button addSubview:self];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }

// 每次采样只提交目标弧长和颜色，交给 Core Animation 生成中间帧。
- (void)showRings:(NSArray *)rings theme:(NSString *)theme animated:(BOOL)animated {
    NSColor *track = [theme isEqual:@"dark"] ? rgb(0x4d555e) : [NSColor.whiteColor colorWithAlphaComponent:0.48];
    [CATransaction begin];
    [CATransaction setDisableActions:!animated];
    [CATransaction setAnimationDuration:0.25];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    for (NSUInteger i = 0; i < rings.count; i++) {
        NSArray *c = rings[i][@"color"];
        double sweep = [rings[i][@"sweep"] doubleValue];
        CAShapeLayer *arc = _arcs[i];
        if (!animated) {
            [arc removeAllAnimations];
            _tracks[i].strokeColor = track.CGColor;
        }
        arc.strokeColor = [NSColor colorWithSRGBRed:[c[0] doubleValue] / 255 green:[c[1] doubleValue] / 255
                                              blue:[c[2] doubleValue] / 255 alpha:1].CGColor;
        arc.strokeEnd = sweep / (2 * M_PI);
        arc.opacity = MIN(1, sweep / 0.05);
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

@interface DashboardBackground : FlippedView
@end

@implementation DashboardBackground
- (void)drawRect:(NSRect)dirtyRect {
    [[NSImage imageNamed:@"backdrop"] drawInRect:self.bounds fromRect:NSZeroRect
        operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
@end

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
    field.font = [NSFont monospacedDigitSystemFontOfSize:size weight:bold ? NSFontWeightSemibold : NSFontWeightRegular];
    field.textColor = colors[bold ? @"text" : @"muted"];
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    [parent addSubview:field];
    return field;
}

static NSImage *sectionImage(NSString *key) {
    NSString *name = @{@"cpu": @"cpu", @"memory": @"memorychip", @"network": @"wifi",
        @"disk": @"internaldrive", @"gpu": @"square.3.layers.3d", @"fan": @"fanblades",
        @"processes": @"list.bullet"}[key];
    return [[NSImage imageWithSystemSymbolName:name accessibilityDescription:nil]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium]];
}

static NSTimeInterval transitionDuration;

@interface Card : FlippedView
@property (nonatomic, strong) NSDictionary *data;
@end

@implementation Card {
    NSTextField *_title, *_value, *_detail, *_down;
    NSImageView *_icon;
    CALayer *_plot;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        CGFloat width = frame.size.width;
        self.wantsLayer = YES;
        self.layer.cornerRadius = 10;
        self.layer.masksToBounds = YES;
        self.layer.borderWidth = 0.6;
        self.layer.borderColor = colors[@"divider"].CGColor;
        CAGradientLayer *surface = [CAGradientLayer layer];
        surface.frame = self.bounds;
        surface.colors = @[(__bridge id)[NSColor.whiteColor colorWithAlphaComponent:0.083].CGColor,
                           (__bridge id)[NSColor.whiteColor colorWithAlphaComponent:0.038].CGColor];
        [self.layer addSublayer:surface];
        _plot = [CALayer layer];
        _plot.frame = CGRectMake(12, 32, width - 24, 16);
        [self.layer addSublayer:_plot];
        _icon = [[NSImageView alloc] initWithFrame:NSMakeRect(10, 8, 17, 17)];
        [self addSubview:_icon];
        _title = label(self, NSMakeRect(29, 8, 39, 18), 12, YES);
        _value = label(self, NSMakeRect(63, 5, width - 72, 23), 16, YES);
        _value.alignment = NSTextAlignmentRight;
        _detail = label(self, NSMakeRect(9, 51, width - 18, 17), 11, NO);
        _detail.allowsDefaultTighteningForTruncation = YES;
        _down = label(self, _detail.frame, 11, NO);
        _down.textColor = colors[@"down"];
        _down.alignment = NSTextAlignmentRight;
    }
    return self;
}

- (void)setData:(NSDictionary *)data {
    if (![_data[@"key"] isEqual:data[@"key"]]) {
        _icon.image = sectionImage(data[@"key"]);
        _icon.contentTintColor = colors[data[@"key"]];
        BOOL network = [data[@"key"] isEqual:@"network"];
        if (network) {
            _value.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold];
            [_value setFrameOrigin:NSMakePoint(63, 8)];
        }
        _detail.textColor = colors[network ? @"up" : @"muted"];
        if ([data[@"key"] isEqual:@"cpu"] || [data[@"key"] isEqual:@"gpu"])
            _detail.alignment = NSTextAlignmentCenter;
        if ([data[@"key"] isEqual:@"gpu"])
            self.toolTip = @"GPU 占用的共享内存、温度和功率";
        if ([data[@"key"] isEqual:@"cpu"])
            self.toolTip = @"温度、各核心按活跃时间加权的平均频率和功率";
    }
    if (data[@"chart"] && ![_data[@"chart"][@"time"] isEqual:data[@"chart"][@"time"]])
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
    BOOL changed = ![_data[@"detail"] isEqual:data[@"detail"]] || ![_data[@"down"] isEqual:data[@"down"]];
    _data = data;
    if (!changed)
        return;
    _detail.stringValue = data[@"detail"];
    _down.stringValue = data[@"down"];
    if (_down.stringValue.length) {
        _detail.font = _down.font = [NSFont systemFontOfSize:11];
        if (_detail.intrinsicContentSize.width + _down.intrinsicContentSize.width > NSWidth(_detail.frame))
            _detail.font = _down.font = [NSFont systemFontOfSize:10];
    } else if ([data[@"key"] isEqual:@"gpu"] || [data[@"key"] isEqual:@"cpu"]) {
        _detail.font = [NSFont systemFontOfSize:11];
        if (_detail.intrinsicContentSize.width > NSWidth(_detail.frame))
            _detail.font = [NSFont systemFontOfSize:10];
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
                shape.lineWidth = 1.25;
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
        _plot.frame = CGRectMake(12, 37, NSWidth(self.bounds) - 24, 5);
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
    self.contentTintColor = colors[selected ? @"link" : @"text"];
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)rect {
    BOOL hovered = _hover && self.enabled;
    if (!_plain || hovered || _selected) {
        CGFloat radius = MIN(9, NSHeight(self.bounds) / 2);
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

static void symbol(NSButton *button, NSString *name, NSString *description) {
    button.image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:description];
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
}

- (instancetype)initWithFrame:(NSRect)frame barWidth:(CGFloat)barWidth target:(id)target action:(SEL)action {
    if ((self = [super initWithFrame:frame])) {
        CGFloat width = frame.size.width;
        CGFloat barX = width - 106 - barWidth;
        NSView *track = box(self, NSMakeRect(barX, 16, barWidth, 4), @"track", 2);
        _fill = [CALayer layer];
        _fill.anchorPoint = CGPointZero;
        _fill.backgroundColor = [colors[@"link"] colorWithAlphaComponent:0.84].CGColor;
        _fill.cornerRadius = 2;
        [track.layer addSublayer:_fill];
        _icon = [[NSImageView alloc] initWithFrame:NSMakeRect(4, 5, 27, 27)];
        _icon.contentTintColor = colors[@"muted"];
        [self addSubview:_icon];
        _name = label(self, NSMakeRect(36, 2, barX - 42, 17), 12.5, YES);
        _name.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
        _pid = label(self, NSMakeRect(36, 19, barX - 42, 15), 10, NO);
        _pid.textColor = colors[@"pid"];
        _value = label(self, NSMakeRect(width - 103, 9, 67, 19), 12.5, YES);
        _value.alignment = NSTextAlignmentRight;
        _end = button(self, NSMakeRect(width - 30, 5, 26, 26), @"", target, action);
        _end.plain = YES;
        symbol(_end, @"xmark.circle", @"结束进程");
        _end.contentTintColor = colors[@"pid"];
    }
    return self;
}

- (void)show:(NSDictionary *)row {
    self.hidden = !row;
    if (!row) {
        _row = nil;
        _app = nil;
        return;
    }
    if (![_row[@"pid"] isEqual:row[@"pid"]] || ![_row[@"start"] isEqual:row[@"start"]]) {
        pid_t pid = [row[@"pid"] intValue];
        _app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        _icon.image = _app.icon ?: [NSImage imageWithSystemSymbolName:@"terminal.fill" accessibilityDescription:nil];
        _name.stringValue = _app.localizedName ?: row[@"name"];
        _name.toolTip = row[@"name"];
        _pid.stringValue = [NSString stringWithFormat:@"PID %d", pid];
        _end.enabled = _app && _app.activationPolicy == NSApplicationActivationPolicyRegular &&
            SameUserProcess(pid, [row[@"start"] unsignedLongLongValue]);
        _end.alphaValue = _end.enabled ? 1 : 0.34;
        _end.toolTip = _end.enabled ? @"请求应用正常退出" : @"仅支持退出当前用户的桌面应用";
    }
    if (![_row[@"width"] isEqual:row[@"width"]]) {
        [CATransaction begin];
        [CATransaction setDisableActions:!_row || !self.window.visible];
        [CATransaction setAnimationDuration:transitionDuration];
        [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
        _fill.bounds = CGRectMake(0, 0, [row[@"width"] doubleValue], 4);
        [CATransaction commit];
    }
    if (![_row[@"value"] isEqual:row[@"value"]])
        _value.stringValue = row[@"value"];
    _row = row;
}
@end

@implementation Dashboard {
    JSValue *_model;
    NSDictionary *_layout;
    void (^_onChange)(BOOL);
    NSScrollView *_scroll;
    FlippedView *_toolbar, *_body, *_footer;
    CGFloat _width;
    NSTextField *_search, *_empty, *_status;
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
        palette[@"active"] = [palette[@"link"] colorWithAlphaComponent:0.20];
        palette[@"track"] = [palette[@"link"] colorWithAlphaComponent:0.12];
        palette[@"segment"] = [NSColor.blackColor colorWithAlphaComponent:0.21];
        colors = palette;
    }
    return self;
}

- (void)loadView {
    self.view = [[DashboardBackground alloc] initWithFrame:NSMakeRect(0, 0, _width + 24, 647)];
    self.view.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.view.wantsLayer = YES;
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
    _showingSettings = _pinned = NO;
    _search.stringValue = @"";
    if (!self.isViewLoaded)
        [self loadView];
    [self layoutDashboard];
}

- (CGFloat)toolbar {
    CGFloat y = 14;
    if (_pinned) {
        box(_toolbar, NSMakeRect(_width / 2 - 5, 8, 34, 4), @"divider", 2);
        y += 6;
    }
    if (_showingSettings) {
        PanelButton *back = button(_toolbar, NSMakeRect(13, y, 28, 28), @"", self, @selector(settings));
        symbol(back, @"chevron.left", @"返回监控");
        NSTextField *title = label(_toolbar, NSMakeRect(48, y + 3, _width - 72, 22), 15, YES);
        title.stringValue = @"监控设置";
        title.alignment = NSTextAlignmentCenter;
    } else {
        NSImageView *logo = [[NSImageView alloc] initWithFrame:NSMakeRect(16, y + 1, 26, 26)];
        logo.image = [NSImage imageNamed:@"rings"];
        [_toolbar addSubview:logo];
        label(_toolbar, NSMakeRect(49, y + 2, 210, 24), 16, YES).stringValue = @"系统监控";
        PanelButton *pin = button(_toolbar, NSMakeRect(_width - 51, y, 28, 28), @"", self, @selector(pin));
        symbol(pin, _pinned ? @"pin.fill" : @"pin", _pinned ? @"取消固定" : @"固定面板");
        pin.selected = _pinned;
        PanelButton *settings = button(_toolbar, NSMakeRect(_width - 17, y, 28, 28), @"", self, @selector(settings));
        symbol(settings, @"gearshape", @"监控设置");
    }
    return y + 41;
}

- (void)processControls:(CGFloat)y {
    NSView *search = box(_body, NSMakeRect(12, y, _width - 114, 28), @"control", 10);
    search.layer.borderWidth = 0.6;
    search.layer.borderColor = colors[@"divider"].CGColor;
    NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(9, 7, 14, 14)];
    icon.image = [NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:@"搜索"];
    icon.contentTintColor = colors[@"muted"];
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

    NSView *sort = box(_body, NSMakeRect(_width - 92, y + 1, 104, 26), @"segment", 10);
    _cpu = button(sort, NSMakeRect(2, 2, 50, 22), @"CPU", self, @selector(sort:));
    _memory = button(sort, NSMakeRect(52, 2, 50, 22), @"内存", self, @selector(sort:));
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
        icon.image = sectionImage(key);
        icon.contentTintColor = colors[key];
        [items addSubview:icon];
        label(items, NSMakeRect(36, center - 9, 180, 19), 13, YES).stringValue = title;
        NSSwitch *control = settingSwitch(items, center, title, self, @selector(toggle:));
        control.identifier = key;
        control.state = [prefs[@"visible"][key] toBool];
    }
    y += NSHeight(items.frame) + 10;
    label(_body, NSMakeRect(12, y, _width, 16), 11, NO).stringValue = @"采样";
    y += 20;
    NSView *timing = groupBox(_body, y, height);
    label(timing, NSMakeRect(10, 14, 180, 19), 12, YES).stringValue = @"进程与设备刷新间隔";
    CGFloat x = _width - 12;
    for (NSNumber *time in [_model[@"intervals"].toArray reverseObjectEnumerator]) {
        PanelButton *choice = button(timing, NSMakeRect(x - 39, 12, 39, 22),
            [NSString stringWithFormat:@"%@ 秒", time], self, @selector(interval:));
        choice.tag = time.integerValue;
        choice.selected = [prefs[@"interval"] toInt32] == choice.tag;
        x -= 45;
    }
    y += height + 10;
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
    _toolbar.subviews = @[];
    _body.subviews = @[];
    _footer.subviews = @[];
    _cards = [NSMutableArray array];
    _rows = [NSMutableArray array];
    BOOL processes = [_model[@"prefs"][@"visible"][@"processes"] toBool];
    CGFloat header = [self toolbar];
    _toolbar.frame = NSMakeRect(0, 0, _width + 24, header);
    box(_footer, NSMakeRect(15, 8, _width - 6, 0.5), @"divider", 0);
    CGFloat y = _showingSettings ? [self settingsPage] : [self overview:processes];
    [_body setFrameSize:NSMakeSize(_width + 24, y)];
    NSSize size = NSMakeSize(_width + 24, header + y + 52);
    if (_showingSettings)
        size.height = MAX(size.height, self.preferredContentSize.height);
    NSScreen *screen = self.view.window.screen ?: NSScreen.mainScreen;
    if (screen)
        size.height = MIN(size.height, NSHeight(screen.visibleFrame) - 36);
    self.preferredContentSize = size;
    [self.view setFrameSize:size];
    self.view.needsLayout = YES;
    [self.view layoutSubtreeIfNeeded];
    [_body scrollPoint:NSZeroPoint];
}

- (CGFloat)overview:(BOOL)processes {
    CGFloat y = 0;
    NSArray *cards = [_model invokeMethod:@"cards" withArguments:@[]].toArray;
    if (cards.count) {
        CGFloat gap = [_layout[@"columnGap"] doubleValue];
        CGFloat width = (_width - gap) / 2;
        for (NSUInteger i = 0; i < cards.count; ++i) {
            if (i && i % 2 == 0)
                y += 72 + [_layout[@"cardGap"] doubleValue];
            BOOL full = i % 2 == 0 && i + 1 == cards.count;
            NSRect rect = NSMakeRect(12 + (i % 2) * (width + gap), y, full ? _width : width, 72);
            Card *card = [[Card alloc] initWithFrame:rect];
            card.data = cards[i];
            [_cards addObject:card];
            [_body addSubview:card];
        }
        y += 72;
    }
    if (processes) {
        if (cards.count)
            y += 15;
        [self processControls:y];
        y += 36;
        CGFloat h = [_layout[@"rowHeight"] doubleValue], gap = [_layout[@"rowGap"] doubleValue];
        NSInteger count = [_layout[@"rows"] integerValue];
        CGFloat height = count * (h + gap) - gap;
        FlippedView *list = [[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, _width, height)];
        _empty = label(list, NSMakeRect(0, 0, _width, 20), 11, NO);
        _empty.alignment = NSTextAlignmentCenter;
        for (NSInteger i = 0; i < count; ++i) {
            ProcessRow *row = [[ProcessRow alloc] initWithFrame:NSMakeRect(0, i * (h + gap), _width, h)
                barWidth:[_layout[@"processBarWidth"] doubleValue] target:self action:@selector(requestEnd:)];
            [list addSubview:row];
            [_rows addObject:row];
        }
        [list setFrameOrigin:NSMakePoint(12, y)];
        [_body addSubview:list];
        y += height;
    } else if (!cards.count) {
        label(_body, NSMakeRect(10, y + 8, _width, 19), 11, NO).stringValue = @"在设置中选择要显示的项目";
        y += 27;
    }
    CGFloat footerY = 17;
    _status = label(_footer, NSMakeRect(15, footerY + 4, _width - 112, 17), 11.5, NO);
    _cancel = button(_footer, NSMakeRect(_width - 90, footerY + 1, 36, 21), @"取消", self, @selector(cancelEnd));
    _confirm = button(_footer, NSMakeRect(_width - 48, footerY + 1, 60, 21), @"确认结束", self, @selector(endProcess));
    _confirm.contentTintColor = colors[@"warning"];
    _launch = [NSButton buttonWithTitle:@"活动监视器 ↗" target:self action:@selector(activityMonitor)];
    _launch.frame = NSMakeRect(_width - 70, footerY, 84, 23);
    _launch.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    _launch.bordered = NO;
    _launch.contentTintColor = colors[@"link"];
    [_footer addSubview:_launch];
    [self cancelEnd];

    return y;
}

- (void)settings {
    _showingSettings = !_showingSettings;
    [self layoutDashboard];
    _onChange(NO);
}

- (void)pin {
    _pinned = !_pinned;
    [self layoutDashboard];
    _onChange(NO);
}

- (void)toggle:(NSSwitch *)item {
    [_model invokeMethod:@"toggle" withArguments:@[item.identifier]];
    if ([item.identifier isEqual:@"processes"])
        _search.stringValue = @"";
    _onChange(YES);
}

- (void)interval:(PanelButton *)item {
    _model[@"prefs"][@"interval"] = @(item.tag);
    [self selectChoice:item];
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
    [self cancelEnd];
}

- (void)sort:(NSButton *)sender {
    _byMemory = sender == _memory;
    [self cancelEnd];
}

- (void)renderProcesses {
    if (!_rows.count || _pending)
        return;
    _cpu.selected = !_byMemory;
    _memory.selected = _byMemory;
    _cpu.title = _byMemory ? @"CPU" : @"CPU ↓";
    _memory.title = _byMemory ? @"内存 ↓" : @"内存";
    NSString *sort = _byMemory ? @"rss" : @"cpu";
    NSArray *rows = [_model invokeMethod:@"processes" withArguments:@[_search.stringValue, sort]].toArray;
    NSInteger total = [_model invokeMethod:@"count" withArguments:@[]].toInt32;
    _empty.hidden = rows.count > 0;
    _empty.stringValue = total ? @"没有匹配的进程" : @"正在读取进程…";
    _status.stringValue = [NSString stringWithFormat:@"%ld 个进程 · 显示前 %lu 项", (long)total, (unsigned long)rows.count];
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
    NSArray *data = [_model invokeMethod:@"cards" withArguments:@[details ? @"details" : @"usage"]].toArray;
    for (NSUInteger i = 0; i < _cards.count; ++i)
        _cards[i].data = data[i];
    if (details)
        [self renderProcesses];
}
@end
