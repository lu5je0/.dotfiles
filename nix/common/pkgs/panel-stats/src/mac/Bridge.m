#import "Sensors.h"
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOKitKeys.h>
#import <libproc.h>
#import <CoreWLAN/CoreWLAN.h>
#import <sys/resource.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <ifaddrs.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <net/route.h>
#import <sys/mount.h>
#import <sys/sysctl.h>

static NSDictionary *cpuCounters(mach_port_t host) {
    host_cpu_load_info_data_t load;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&load, &count) != KERN_SUCCESS)
        return nil;
    return @{
        @"user": @((uint64_t)load.cpu_ticks[CPU_STATE_USER] + load.cpu_ticks[CPU_STATE_NICE]),
        @"system": @(load.cpu_ticks[CPU_STATE_SYSTEM]),
        @"idle": @(load.cpu_ticks[CPU_STATE_IDLE]),
    };
}

static NSDictionary *memoryUsage(mach_port_t host) {
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count) != KERN_SUCCESS)
        return nil;

    // 排除文件缓存和可清除的匿名页，压缩内存按实际占用页数计算。
    uint64_t pages = (uint64_t)vm.internal_page_count + vm.wire_count + vm.compressor_page_count;
    uint64_t total = NSProcessInfo.processInfo.physicalMemory;
    if (!total || pages < vm.purgeable_count)
        return nil;
    // 总量和分项来自同一次 VM 读数，避免差分时混用不同时间的页数。
    uint64_t page = vm_kernel_page_size;
    uint64_t used = MIN(total, (pages - vm.purgeable_count) * page);
    return @{@"used": @(used), @"total": @(total), @"breakdown": @{
        @"wired": @(vm.wire_count * page),
        @"compressed": @(vm.compressor_page_count * page),
        @"cached": @(((uint64_t)vm.external_page_count + vm.purgeable_count) * page),
    }};
}

static NSDictionary *networkLabels(void) {
    static NSDictionary *labels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *names = [NSMutableDictionary dictionary];
        NSArray *interfaces = CFBridgingRelease(SCNetworkInterfaceCopyAll());
        for (id item in interfaces) {
            SCNetworkInterfaceRef iface = (__bridge SCNetworkInterfaceRef)item;
            NSString *name = (__bridge NSString *)SCNetworkInterfaceGetBSDName(iface);
            if ([name hasPrefix:@"en"])
                names[name] = CFEqual(SCNetworkInterfaceGetInterfaceType(iface), kSCNetworkInterfaceTypeIEEE80211)
                    ? @"Wi-Fi" : @"以太网";
        }
        labels = names;
    });
    return labels;
}

static NSDictionary *networkCounters(void) {
    // NET_RT_IFLIST2 提供 64 位累计值。只取活动的 en 接口，跳过隧道和网桥。
    int mib[] = {CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0};
    size_t length = 0;
    if (sysctl(mib, 6, NULL, &length, NULL, 0) != 0)
        return nil;
    NSMutableData *buffer = [NSMutableData dataWithLength:length];
    if (sysctl(mib, 6, buffer.mutableBytes, &length, NULL, 0) != 0)
        return nil;
    // macOS 上未接线的端口也可能带有 IFF_RUNNING 标记。
    struct ifaddrs *addresses;
    if (getifaddrs(&addresses) != 0)
        return nil;
    NSMutableSet *active = [NSMutableSet set];
    NSMutableDictionary *names = [NSMutableDictionary dictionary];
    for (struct ifaddrs *a = addresses; a; a = a->ifa_next) {
        if (!a->ifa_addr || strncmp(a->ifa_name, "en", 2))
            continue;
        // if_indextoname 会为每个接口重新枚举所有地址。复用这次读取到的链路索引。
        if (a->ifa_addr->sa_family == AF_LINK) {
            const struct sockaddr_dl *link = (const struct sockaddr_dl *)a->ifa_addr;
            names[@(link->sdl_index)] = @(a->ifa_name);
        } else if (a->ifa_addr->sa_family == AF_INET || a->ifa_addr->sa_family == AF_INET6) {
            [active addObject:@(a->ifa_name)];
        }
    }
    freeifaddrs(addresses);
    NSMutableDictionary *interfaces = [NSMutableDictionary dictionary];
    const char *cursor = buffer.bytes;
    const char *end = cursor + length;
    while (end - cursor >= sizeof(struct if_msghdr)) {
        const struct if_msghdr2 *msg = (const void *)cursor;
        if (!msg->ifm_msglen || msg->ifm_msglen > end - cursor)
            break;
        cursor += msg->ifm_msglen;
        int flags = IFF_UP | IFF_RUNNING;
        if (msg->ifm_type != RTM_IFINFO2 || msg->ifm_msglen < sizeof(*msg) ||
            (msg->ifm_flags & flags) != flags)
            continue;
        NSString *name = names[@(msg->ifm_index)];
        if (name && [active containsObject:name])
            interfaces[name] = @{@"rx": @(msg->ifm_data.ifi_ibytes), @"tx": @(msg->ifm_data.ifi_obytes),
                                 @"label": networkLabels()[name] ?: @"以太网"};
    }
    return interfaces;
}

NSDictionary *ReadUsage(BOOL network) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    mach_port_t host = mach_host_self();
    result[@"cpu"] = cpuCounters(host);
    result[@"memory"] = memoryUsage(host);
    mach_port_deallocate(mach_task_self(), host);
    if (network)
        result[@"network"] = networkCounters();
    return result;
}

static NSDictionary *deviceStats(const char *className, CFStringRef key) {
    io_iterator_t iterator;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator))
        return nil;
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    io_service_t service;
    while ((service = IOIteratorNext(iterator))) {
        uint64_t identifier;
        NSDictionary *stats = CFBridgingRelease(IORegistryEntryCreateCFProperty(service, key, NULL, 0));
        if ([stats isKindOfClass:NSDictionary.class] && !IORegistryEntryGetRegistryEntryID(service, &identifier))
            result[@(identifier).stringValue] = stats;
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return result;
}

static NSString *cpuName(void) {
    static NSString *name;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        char brand[256] = {};
        size_t size = sizeof(brand) - 1;
        if (!sysctlbyname("machdep.cpu.brand_string", brand, &size, NULL, 0))
            name = [[NSString stringWithUTF8String:brand] stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
    });
    return name;
}

// 只按明确的逻辑 CPU 编号匹配类型，不能从枚举顺序推断性能核和能效核。
static NSArray *coreTypes(void) {
    static NSArray *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        io_registry_entry_t cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus");
        if (!cpus)
            return;
        io_iterator_t children = 0;
        kern_return_t status = IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &children);
        IOObjectRelease(cpus);
        if (status != KERN_SUCCESS)
            return;
        NSMutableDictionary *byID = [NSMutableDictionary dictionary];
        io_registry_entry_t child;
        while ((child = IOIteratorNext(children))) {
            NSNumber *index = CFBridgingRelease(IORegistryEntryCreateCFProperty(child, CFSTR("logical-cpu-id"), NULL, 0));
            NSData *type = CFBridgingRelease(IORegistryEntryCreateCFProperty(child, CFSTR("cluster-type"), NULL, 0));
            IOObjectRelease(child);
            if ([index isKindOfClass:NSNumber.class] && [type isKindOfClass:NSData.class] && type.length) {
                char kind = *(const char *)type.bytes;
                if (kind == 'P' || kind == 'E')
                    byID[index] = kind == 'P' ? @"P" : @"E";
            }
        }
        IOObjectRelease(children);
        NSMutableArray *ordered = [NSMutableArray array];
        for (NSUInteger i = 0; i < byID.count; ++i) {
            if (!byID[@(i)])
                return;
            [ordered addObject:byID[@(i)]];
        }
        types = ordered;
    });
    return types;
}

static void readSwapAndPressure(NSMutableDictionary *result) {
    struct xsw_usage swap;
    size_t size = sizeof(swap);
    if (!sysctlbyname("vm.swapusage", &swap, &size, NULL, 0))
        result[@"swap"] = @(swap.xsu_used);
    int level;
    size = sizeof(level);
    if (!sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, NULL, 0) &&
        (level == 1 || level == 2 || level == 4))
        result[@"pressure"] = @(level == 4 ? 3 : level);
}

static NSString *output(NSString *path, NSArray *arguments) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:path];
    task.arguments = arguments;
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:nil])
        return nil;
    // 外部工具卡住时也要释放唯一的设备采样队列。
    __weak NSTask *weakTask = task;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSTask *running = weakTask;
        if (running.running)
            [running terminate];
    });
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    return task.terminationStatus == 0 ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

// 只在首次打开内存页时查询静态规格。统一内存可能只提供类型，插槽机型会嵌套 _items。
static NSDictionary *memoryHardware(void) {
    static NSDictionary *hardware;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *text = output(@"/usr/sbin/system_profiler", @[@"SPMemoryDataType", @"-json"]);
        if (!text.length)
            return;
        id profile = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding]
                                                    options:0 error:nil];
        if (![profile isKindOfClass:NSDictionary.class] || ![profile[@"SPMemoryDataType"] isKindOfClass:NSArray.class])
            return;
        NSMutableArray *items = [profile[@"SPMemoryDataType"] mutableCopy];
        NSMutableSet *kinds = [NSMutableSet set], *speeds = [NSMutableSet set];
        while (items.count) {
            NSDictionary *item = items.lastObject;
            [items removeLastObject];
            if (![item isKindOfClass:NSDictionary.class] || [item[@"dimm_size"] isEqual:@"empty"])
                continue;
            if ([item[@"_items"] isKindOfClass:NSArray.class])
                [items addObjectsFromArray:item[@"_items"]];
            NSString *kind = item[@"dimm_type"] ?: item[@"memory_type"] ?: item[@"type"];
            if ([kind isKindOfClass:NSString.class] && [kind.uppercaseString containsString:@"DDR"])
                [kinds addObject:kind.uppercaseString];
            NSString *speed = item[@"dimm_speed"] ?: item[@"memory_speed"] ?: item[@"speed"];
            if ([speed isKindOfClass:NSString.class] && speed.integerValue > 0 &&
                ([speed hasSuffix:@"MHz"] || [speed hasSuffix:@"MT/s"]))
                [speeds addObject:speed];
        }
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        if (kinds.count == 1)
            result[@"memoryType"] = kinds.anyObject;
        if (speeds.count == 1) {
            NSString *speed = speeds.anyObject;
            // 保留系统报告的单位，不把标为 MHz 的数值当作 MT/s。
            NSString *key = [speed hasSuffix:@"MHz"] ? @"memoryMHz" : @"memoryMTs";
            result[key] = @(speed.integerValue);
        }
        hardware = result;
    });
    return hardware ?: @{};
}

static NSDictionary *networkState(NSString *key) {
    return CFBridgingRelease(SCDynamicStoreCopyValue(NULL, (__bridge CFStringRef)key));
}

static NSArray *readLinks(void) {
    NSMutableArray *links = [NSMutableArray array];
    NSDictionary *global = networkState(@"State:/Network/Global/IPv4");
    NSDictionary *labels = networkLabels();
    for (NSString *name in networkCounters()) {
        BOOL wifi = [labels[name] isEqual:@"Wi-Fi"];
        NSMutableDictionary *link = [@{@"name": name, @"wifi": @(wifi)} mutableCopy];
        NSString *prefix = [@"State:/Network/Interface/" stringByAppendingString:name];
        NSDictionary *ip = networkState([prefix stringByAppendingString:@"/IPv4"]);
        link[@"address"] = [ip[@"Addresses"] firstObject] ?:
            [networkState([prefix stringByAppendingString:@"/IPv6"])[@"Addresses"] firstObject];
        if ([global[@"PrimaryInterface"] isEqual:name])
            link[@"gateway"] = global[@"Router"];
        if (wifi) {
            CWInterface *iface = [CWWiFiClient.sharedWiFiClient interfaceWithName:name];
            link[@"ssid"] = iface.ssid;
            link[@"speed"] = @(iface.transmitRate);
            link[@"signal"] = @(iface.rssiValue);
        } else {
            // 只解析当前协商出的介质，不能把网卡支持的最高速率当作当前值。
            NSString *text = output(@"/sbin/ifconfig", @[name]) ?: @"";
            NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:
                @"media: [^\\n]*?([0-9]+(?:\\.[0-9]+)?)(G?)base" options:NSRegularExpressionCaseInsensitive error:nil];
            NSTextCheckingResult *media = [pattern firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
            if (media) {
                double speed = [[text substringWithRange:[media rangeAtIndex:1]] doubleValue];
                link[@"speed"] = @(speed * ([media rangeAtIndex:2].length ? 1000 : 1));
            }
        }
        [links addObject:link];
    }
    return links;
}

NSMutableDictionary *ReadTotals(BOOL disk, BOOL gpu) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    if (disk) {
        NSDictionary *stats = deviceStats("IOBlockStorageDriver", CFSTR("Statistics"));
        NSMutableDictionary *disks = [NSMutableDictionary dictionary];
        for (NSString *key in stats) {
            NSNumber *read = stats[key][@"Bytes (Read)"], *write = stats[key][@"Bytes (Write)"];
            if (read && write)
                disks[key] = @{@"read": read, @"write": write};
        }
        result[@"disks"] = disks;
    }
    if (gpu) {
        for (NSDictionary *stats in deviceStats("IOAccelerator", CFSTR("PerformanceStatistics")).allValues) {
            if (stats[@"Device Utilization %"]) {
                result[@"gpu"] = stats[@"Device Utilization %"];
                result[@"gpuMemory"] = stats[@"In use system memory"];
                break;
            }
        }
    }
    return result;
}

// The Rust sampler uses a single worker. Background temperature reads use SMC
// without subscribing to the IOReport power and frequency channels.
char *panel_sample(bool active, bool network, bool cpu, bool disk, bool gpu, bool fan,
                   bool cpuDetail, bool memory, bool connection, bool traffic) {
    @autoreleasepool {
        static PanelSensors *sensors;
        static unsigned mask;
        NSMutableDictionary *result = ReadTotals(disk, gpu);
        [result addEntriesFromDictionary:ReadUsage(network)];
        unsigned next = cpu | (gpu << 1) | (fan << 2) | (active << 3);
        if (mask != next) {
            sensors = (cpu || gpu || fan) ? [PanelSensors new] : nil;
            mask = next;
        }
        if (active && disk) {
            struct statfs fs;
            if (statfs("/", &fs) == 0) {
                result[@"free"] = @(fs.f_bavail * fs.f_bsize);
                result[@"total"] = @(fs.f_blocks * fs.f_bsize);
            }
        }
        if (active && cpu)
            result[@"coreTypes"] = coreTypes();
        if (cpuDetail)
            result[@"cpuName"] = cpuName();
        if (memory) {
            [result addEntriesFromDictionary:memoryHardware()];
            readSwapAndPressure(result);
        }
        if (connection)
            result[@"links"] = readLinks();
        if (traffic)
            result[@"traffic"] = output(@"/usr/bin/nettop", @[@"-P", @"-n", @"-x", @"-L", @"1", @"-J", @"bytes_in,bytes_out"]);
        [sensors sampleInto:result cpu:cpu gpu:gpu fan:fan details:active];
        NSData *data = [NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
        return data ? strndup(data.bytes, data.length) : NULL;
    }
}

uint64_t panel_process(int pid, uint64_t terminateStart) {
    @autoreleasepool {
        struct proc_bsdinfo info;
        if (pid <= 1 || pid == getpid() || pid == getppid() ||
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) ||
            info.pbi_uid != getuid()) return 0;
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if (!app.bundleURL || app.activationPolicy != NSApplicationActivationPolicyRegular) return 0;
        uint64_t start = info.pbi_start_tvsec * 1000000 + info.pbi_start_tvusec;
        if (terminateStart && (start != terminateStart || ![app terminate])) return 0;
        return start;
    }
}

void *panel_icon(int pid, size_t *len) {
    @autoreleasepool {
        NSImage *icon = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].icon;
        if (!icon) return NULL;
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:48
            pixelsHigh:48 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
            colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
        [icon drawInRect:NSMakeRect(0,0,48,48)];
        [NSGraphicsContext restoreGraphicsState];
        NSData *data = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (!data.length) return NULL;
        *len = data.length;
        void *copy = malloc(data.length);
        return copy ? memcpy(copy, data.bytes, data.length) : NULL;
    }
}

// GPUI 0.2.2 requests Regular before calling our launch callback. Override
// only the hosted process's GPUIApplication subclass, before AppKit launches.
void panel_prepare(void) {
    @autoreleasepool {
        Class appClass = NSClassFromString(@"GPUIApplication");
        if (!appClass || ![appClass isSubclassOfClass:NSApplication.class]) return;
        SEL selector = @selector(setActivationPolicy:);
        Method method = class_getInstanceMethod(appClass, selector);
        BOOL (*setPolicy)(id, SEL, NSApplicationActivationPolicy) = (void *)method_getImplementation(method);
        IMP accessory = imp_implementationWithBlock(^BOOL(NSApplication *app, NSApplicationActivationPolicy policy) {
            if (policy == NSApplicationActivationPolicyRegular)
                policy = NSApplicationActivationPolicyAccessory;
            return setPolicy(app, selector, policy);
        });
        if (!class_addMethod(appClass, selector, accessory, method_getTypeEncoding(method)))
            imp_removeBlock(accessory);
        [[appClass sharedApplication] setActivationPolicy:NSApplicationActivationPolicyAccessory];
    }
}

void panel_window(bool drag, double x, double y) {
    for (NSWindow *panel in NSApp.windows) {
        if (![panel isKindOfClass:NSPanel.class]) continue;
        if (drag) { [panel performWindowDragWithEvent:NSApp.currentEvent]; return; }
        NSScreen *screen = NSScreen.mainScreen;
        for (NSScreen *candidate in NSScreen.screens)
            if (NSPointInRect(NSMakePoint(x,y),candidate.frame)) screen = candidate;
        NSRect area = screen.visibleFrame;
        NSSize size = panel.frame.size;
        CGFloat margin = MIN(8, MAX(0, (NSWidth(area) - size.width) / 2));
        x = MAX(NSMinX(area) + margin, MIN(x - size.width/2, NSMaxX(area) - size.width - margin));
        y = MAX(NSMinY(area) + size.height, MIN(y, NSMaxY(area)));
        panel.animationBehavior = NSWindowAnimationBehaviorNone;
        panel.level = NSFloatingWindowLevel;
        panel.hidesOnDeactivate = NO;
        panel.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;
        [panel setFrameTopLeftPoint:NSMakePoint(round(x),round(y))];
        // AppKit may coalesce the initial alpha and the animator target when
        // ordering a new nonactivating panel. Animate after the first order.
        BOOL fade = !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
        panel.alphaValue = fade ? 0.01 : 1;
        [panel makeKeyAndOrderFront:nil];
        if (fade) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
                NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 / 120 repeats:YES block:^(NSTimer *timer) {
                    double elapsed = NSProcessInfo.processInfo.systemUptime - start;
                    double t = MIN(1, elapsed / 0.15);
                    panel.alphaValue = 1 - (1 - t) * (1 - t);
                    if (t >= 1 || !panel.visible) [timer invalidate];
                }];
                [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
            });
        }
        return;
    }
}
