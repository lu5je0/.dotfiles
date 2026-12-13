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

NSImage *RingImage(NSArray *rings, CGFloat width, NSString *theme) {
    NSColor *track = [theme isEqual:@"dark"] ? rgb(0x4d555e) : [NSColor.whiteColor colorWithAlphaComponent:0.48];
    return [NSImage imageWithSize:NSMakeSize(16, 16) flipped:YES drawingHandler:^BOOL(NSRect rect) {
        CGContextRef cr = NSGraphicsContext.currentContext.CGContext;
        CGContextSetLineWidth(cr, width);
        CGContextSetLineCap(cr, kCGLineCapRound);
        for (NSDictionary *ring in rings) {
            CGFloat radius = [ring[@"radius"] doubleValue], sweep = [ring[@"sweep"] doubleValue];
            CGContextSetStrokeColorWithColor(cr, track.CGColor);
            CGContextAddArc(cr, 8, 8, radius, 0, 2 * M_PI, 0);
            CGContextStrokePath(cr);
            if (sweep <= 0)
                continue;
            NSArray *c = ring[@"color"];
            CGContextSetRGBStrokeColor(cr, [c[0] doubleValue] / 255, [c[1] doubleValue] / 255,
                                       [c[2] doubleValue] / 255, MIN(1, sweep / 0.05));
            CGContextAddArc(cr, 8, 8, radius, -M_PI_2, sweep - M_PI_2, 0);
            CGContextStrokePath(cr);
        }
        return YES;
    }];
}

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
    field.font = [NSFont monospacedDigitSystemFontOfSize:size weight:bold ? NSFontWeightSemibold : NSFontWeightRegular];
    field.textColor = colors[bold ? @"text" : @"muted"];
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    [parent addSubview:field];
    return field;
}

static NSImage *sectionImage(NSString *key) {
    if ([key isEqual:@"processes"])
        return [NSImage imageWithSystemSymbolName:@"list.bullet" accessibilityDescription:nil];
    NSURL *url = [NSBundle.mainBundle URLForResource:key withExtension:@"svg" subdirectory:@"icons"];
    NSImage *image = [[NSImage alloc] initWithContentsOfURL:url];
    image.template = YES;
    return image;
}

@interface Card : FlippedView
@property (nonatomic, strong) NSDictionary *data;
@end

@implementation Card {
    NSTextField *_title, *_value, *_detail, *_down;
    NSImageView *_icon;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        CGFloat width = frame.size.width;
        _icon = [[NSImageView alloc] initWithFrame:NSMakeRect(9, 9, 15, 15)];
        _icon.contentTintColor = colors[@"icon"];
        [self addSubview:_icon];
        _title = label(self, NSMakeRect(27, 7, 39, 18), 13, YES);
        _value = label(self, NSMakeRect(61, 6, width - 68, 20), 14, YES);
        _value.alignment = NSTextAlignmentRight;
        _detail = label(self, NSMakeRect(7, 50, width - 14, 17), 11, NO);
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
        BOOL network = [data[@"key"] isEqual:@"network"];
        if (network)
            _value.font = [NSFont systemFontOfSize:12];
        _detail.textColor = colors[network ? @"up" : @"muted"];
        if ([data[@"key"] isEqual:@"cpu"] || [data[@"key"] isEqual:@"gpu"])
            _detail.alignment = NSTextAlignmentCenter;
        if ([data[@"key"] isEqual:@"gpu"])
            self.toolTip = @"GPU 占用的共享内存、温度和功率";
    }
    _data = data;
    _title.stringValue = data[@"title"];
    _value.stringValue = data[@"value"];
    _detail.stringValue = data[@"detail"];
    _down.stringValue = data[@"down"];
    if (_down.stringValue.length) {
        _detail.font = _down.font = [NSFont systemFontOfSize:11];
        if (_detail.intrinsicContentSize.width + _down.intrinsicContentSize.width > NSWidth(_detail.frame))
            _detail.font = _down.font = [NSFont systemFontOfSize:10];
    }
    self.needsDisplay = YES;
}

- (void)drawChart:(NSDictionary *)chart {
    CGFloat width = NSWidth(self.bounds) - 18;
    CGFloat base = 29 + 16 * [chart[@"base"] doubleValue];
    [[NSColor.whiteColor colorWithAlphaComponent:0.12] setFill];
    NSRectFillUsingOperation(NSMakeRect(9, base, width, 1), NSCompositingOperationSourceOver);
    for (NSDictionary *line in chart[@"lines"]) {
        NSBezierPath *path = [NSBezierPath bezierPath];
        CGFloat start = 0;
        for (NSArray *point in line[@"points"]) {
            NSPoint p = NSMakePoint(9 + width * [point[0] doubleValue], 29 + 16 * [point[1] doubleValue]);
            if (path.empty) {
                start = p.x;
                [path moveToPoint:p];
            } else {
                [path lineToPoint:p];
            }
        }
        NSColor *color = hexColor(line[@"color"]);
        [color setStroke];
        path.lineWidth = 1.6;
        path.lineJoinStyle = NSLineJoinStyleRound;
        [path stroke];
        [path lineToPoint:NSMakePoint(9 + width, base)];
        [path lineToPoint:NSMakePoint(start, base)];
        [[color colorWithAlphaComponent:[line[@"opacity"] doubleValue]] setFill];
        [path fill];
    }
}

- (void)drawRect:(NSRect)dirty {
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5)
                                                       xRadius:10 yRadius:10];
    [colors[@"card"] setFill];
    [card fill];
    [colors[@"cardBorder"] setStroke];
    [card stroke];
    if (_data[@"chart"]) {
        [self drawChart:_data[@"chart"]];
    } else {
        NSRect bar = NSMakeRect(9, 34, NSWidth(self.bounds) - 18, 8);
        [[NSColor.whiteColor colorWithAlphaComponent:0.16] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:4 yRadius:4] fill];
        [hexColor(_data[@"color"]) setFill];
        CGFloat usage = [_data[@"meter"] doubleValue];
        if (usage <= 0)
            return;
        bar.size.width = 8 + (bar.size.width - 8) * MIN(1, usage / 100);
        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:4 yRadius:4] fill];
    }
}
@end

@interface PanelButton : NSButton
@property (nonatomic) BOOL selected;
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
    self.contentTintColor = colors[selected ? @"selected" : @"text"];
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)rect {
    [colors[_selected ? @"active" : _hover && self.enabled ? @"hover" : @"control"] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:6 yRadius:6] fill];
    [super drawRect:rect];
}
@end

static PanelButton *button(NSView *parent, NSRect frame, NSString *title, id target, SEL action) {
    PanelButton *control = [[PanelButton alloc] initWithFrame:frame];
    control.title = title;
    control.target = target;
    control.action = action;
    control.bordered = NO;
    control.font = [NSFont systemFontOfSize:11];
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
    NSView *group = box(body, NSMakeRect(12, y, NSWidth(body.bounds) - 24, height), @"card", 10);
    group.layer.borderColor = colors[@"cardBorder"].CGColor;
    group.layer.borderWidth = 1;
    return group;
}

@interface ProcessRow : FlippedView
@property (nonatomic, readonly) NSDictionary *row;
@property (nonatomic, readonly) NSRunningApplication *app;
- (instancetype)initWithFrame:(NSRect)frame target:(id)target action:(SEL)action;
- (void)show:(NSDictionary *)row;
@end

@implementation ProcessRow {
    NSView *_fill;
    NSTextField *_name, *_pid, *_value;
    NSImageView *_icon;
    PanelButton *_end;
}

- (instancetype)initWithFrame:(NSRect)frame target:(id)target action:(SEL)action {
    if ((self = [super initWithFrame:frame])) {
        CGFloat width = frame.size.width;
        _fill = box(self, NSZeroRect, @"fill", 4);
        _icon = [[NSImageView alloc] initWithFrame:NSMakeRect(7, 9, 19, 18)];
        [self addSubview:_icon];
        _name = label(self, NSMakeRect(31, 2, width - 152, 17), 12, YES);
        _pid = label(self, NSMakeRect(31, 18, 150, 15), 10, NO);
        _pid.textColor = colors[@"pid"];
        _value = label(self, NSMakeRect(width - 122, 9, 79, 19), 13, YES);
        _value.alignment = NSTextAlignmentRight;
        _end = button(self, NSMakeRect(width - 38, 8, 36, 21), @"结束", target, action);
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
    _row = row;
    _value.stringValue = row[@"value"];
    _fill.frame = NSMakeRect(0, 0, [row[@"width"] doubleValue], NSHeight(self.bounds));
}
@end

@implementation Dashboard {
    JSValue *_model;
    NSDictionary *_layout;
    void (^_onChange)(BOOL);
    NSScrollView *_scroll;
    FlippedView *_toolbar, *_body, *_footer;
    CGFloat _width;
    NSTextField *_search, *_total, *_empty, *_status;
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
        NSMutableDictionary *palette = [NSMutableDictionary dictionary];
        [model[@"colors"].toDictionary enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *hex, BOOL *stop) {
            palette[key] = hexColor(hex);
        }];
        colors = palette;
    }
    return self;
}

- (void)loadView {
    self.view = [[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, _width + 24, 647)];
    self.view.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.view.wantsLayer = YES;
    self.view.layer.backgroundColor = colors[@"background"].CGColor;
    self.view.layer.borderColor = colors[@"border"].CGColor;
    self.view.layer.borderWidth = 1;
    self.view.layer.cornerRadius = 12;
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
    // AppKit 在菜单栏边缘可能压缩弹窗。按实际可见高度布局，只滚动监控内容。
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

- (CGFloat)toolbar:(CGFloat)y processes:(BOOL)processes {
    if (_pinned) {
        box(_toolbar, NSMakeRect(_width / 2 - 5, y - 2, 34, 4), @"muted", 2);
        y += 12;
    }
    if (_showingSettings) {
        PanelButton *back = button(_toolbar, NSMakeRect(12, y, 26, 26), @"", self, @selector(settings));
        symbol(back, @"chevron.left", @"返回监控");
        NSTextField *title = label(_toolbar, NSMakeRect(46, y + 3, _width - 68, 20), 14, YES);
        title.stringValue = @"监控设置";
        title.alignment = NSTextAlignmentCenter;
        return y + 26;
    }
    if (processes) {
        NSView *search = box(_toolbar, NSMakeRect(12, y, _width - 64, 26), @"control", 7);
        NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(8, 6, 14, 14)];
        icon.image = [NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:@"搜索"];
        icon.contentTintColor = colors[@"icon"];
        [search addSubview:icon];
        if (!_search) {
            _search = [[NSTextField alloc] initWithFrame:NSMakeRect(34, 5, NSWidth(search.bounds) - 40, 18)];
            _search.bordered = NO;
            _search.drawsBackground = NO;
            _search.focusRingType = NSFocusRingTypeNone;
            _search.font = [NSFont systemFontOfSize:12];
            _search.textColor = colors[@"text"];
            _search.placeholderAttributedString = [[NSAttributedString alloc] initWithString:@"搜索进程或 PID"
                attributes:@{NSForegroundColorAttributeName: colors[@"muted"]}];
            _search.usesSingleLineMode = YES;
            _search.delegate = self;
        }
        [search addSubview:_search];
    } else {
        _search = nil;
        label(_toolbar, NSMakeRect(10, y + 3, 230, 22), 14, YES).stringValue = @"系统监控";
    }
    PanelButton *pin = button(_toolbar, NSMakeRect(_width - 46, y, 26, 26), @"", self, @selector(pin));
    symbol(pin, @"pin.fill", _pinned ? @"取消固定" : @"固定面板");
    pin.selected = _pinned;
    PanelButton *settings = button(_toolbar, NSMakeRect(_width - 14, y, 26, 26), @"", self, @selector(settings));
    symbol(settings, @"wrench.and.screwdriver.fill", @"监控设置");
    return y + 26;
}

- (CGFloat)settingsPage {
    JSValue *prefs = _model[@"prefs"];
    NSArray *keys = _model[@"sectionKeys"].toArray;
    CGFloat height = [_layout[@"settingHeight"] doubleValue];
    CGFloat y = [self divider:0];
    label(_body, NSMakeRect(12, y, _width, 16), 11, NO).stringValue = @"显示项目";
    y += 20;
    NSView *items = groupBox(_body, y, height * keys.count);
    for (NSUInteger i = 0; i < keys.count; ++i) {
        NSString *key = keys[i], *title = [_model[@"sections"][key] toString];
        CGFloat center = (i + 0.5) * height;
        if (i)
            box(items, NSMakeRect(12, i * height, _width - 24, 1), @"divider", 0);
        NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(12, center - 8, 16, 16)];
        icon.image = sectionImage(key);
        icon.contentTintColor = colors[@"icon"];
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
    NSArray *themes = @[@"white", @"dark"];
    NSArray *titles = @[@"浅底", @"深底"];
    for (NSUInteger i = 0; i < themes.count; ++i) {
        PanelButton *choice = button(general, NSMakeRect(_width - 96 + i * 45, 12, 39, 22),
            titles[i], self, @selector(statusTheme:));
        choice.identifier = themes[i];
        choice.selected = [[prefs[@"statusTheme"] toString] isEqual:choice.identifier];
    }
    box(general, NSMakeRect(12, height, _width - 24, 1), @"divider", 0);
    label(general, NSMakeRect(10, height + 14, 160, 19), 12, YES).stringValue = @"登录时启动";
    _login = settingSwitch(general, height * 1.5, @"登录时启动", self, @selector(toggleLogin));
    _login.state = LaunchAtLogin();
    box(_footer, NSMakeRect(12, 8, _width, 1), @"divider", 0);
    PanelButton *quit = button(_footer, NSMakeRect(_width - 64, 17, 76, 23), @"退出监控", self, @selector(quit));
    quit.contentTintColor = colors[@"warning"];
    return y + NSHeight(general.frame);
}

- (CGFloat)divider:(CGFloat)y {
    box(_body, NSMakeRect(12, y + 8, _width, 1), @"divider", 0);
    return y + 17;
}

- (void)layoutDashboard {
    _pending = nil;
    _toolbar.subviews = @[];
    _body.subviews = @[];
    _footer.subviews = @[];
    _cards = [NSMutableArray array];
    _rows = [NSMutableArray array];
    BOOL processes = [_model[@"prefs"][@"visible"][@"processes"] toBool];
    CGFloat header = [self toolbar:12 processes:processes];
    _toolbar.frame = NSMakeRect(0, 0, _width + 24, header);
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
        y = [self divider:y];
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
        y = [self divider:y];
        label(_body, NSMakeRect(10, y + 1, 38, 20), 14, YES).stringValue = @"进程";
        _total = label(_body, NSMakeRect(48, y + 3, 100, 17), 11, NO);
        _cpu = button(_body, NSZeroRect, @"CPU", self, @selector(sort:));
        _memory = button(_body, NSZeroRect, @"内存", self, @selector(sort:));
        _cpu.frame = NSMakeRect(_width - 69, y, 42, 21);
        _memory.frame = NSMakeRect(_width - 24, y, 36, 21);
        y += 29;
        CGFloat h = [_layout[@"rowHeight"] doubleValue], gap = [_layout[@"rowGap"] doubleValue];
        NSInteger count = [_layout[@"rows"] integerValue];
        CGFloat height = count * (h + gap) - gap;
        FlippedView *list = [[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, _width, height)];
        _empty = label(list, NSMakeRect(0, 0, _width, 20), 11, NO);
        _empty.alignment = NSTextAlignmentCenter;
        for (NSInteger i = 0; i < count; ++i) {
            ProcessRow *row = [[ProcessRow alloc] initWithFrame:NSMakeRect(0, i * (h + gap), _width, h)
                target:self action:@selector(requestEnd:)];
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
    box(_footer, NSMakeRect(12, 8, _width, 1), @"divider", 0);
    CGFloat footerY = 17;
    _status = label(_footer, NSMakeRect(10, footerY + 4, _width - 112, 17), 11, NO);
    _cancel = button(_footer, NSMakeRect(_width - 90, footerY + 1, 36, 21), @"取消", self, @selector(cancelEnd));
    _confirm = button(_footer, NSMakeRect(_width - 48, footerY + 1, 60, 21), @"确认结束", self, @selector(endProcess));
    _confirm.contentTintColor = colors[@"warning"];
    _launch = [NSButton buttonWithTitle:@"活动监视器 ↗" target:self action:@selector(activityMonitor)];
    _launch.frame = NSMakeRect(_width - 70, footerY, 84, 23);
    _launch.font = [NSFont boldSystemFontOfSize:12];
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
    CGFloat split = _width - (_byMemory ? 34 : 27);
    _cpu.frame = NSMakeRect(_width - 69, NSMinY(_cpu.frame), split - (_width - 69), 21);
    _memory.frame = NSMakeRect(split + 3, NSMinY(_memory.frame), _width + 9 - split, 21);
    NSString *sort = _byMemory ? @"rss" : @"cpu";
    NSArray *rows = [_model invokeMethod:@"processes" withArguments:@[_search.stringValue, sort]].toArray;
    _total.stringValue = [_model invokeMethod:@"count" withArguments:@[]].toString;
    _empty.hidden = rows.count > 0;
    _empty.stringValue = _total.integerValue ? @"没有匹配的进程" : @"正在读取进程…";
    _status.stringValue = [NSString stringWithFormat:@"显示前 %lu 项", (unsigned long)rows.count];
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

- (void)refresh {
    if (_showingSettings)
        return;
    NSArray *data = [_model invokeMethod:@"cards" withArguments:@[]].toArray;
    for (NSUInteger i = 0; i < _cards.count; ++i)
        _cards[i].data = data[i];
    [self renderProcesses];
}
@end
