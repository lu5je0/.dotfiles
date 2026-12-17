#import "Sampler.h"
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

BOOL SameUserProcess(pid_t pid, uint64_t start) {
    struct proc_bsdinfo bsd;
    return pid > 1 && pid != getpid() && pid != getppid() &&
        proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, sizeof(bsd)) == sizeof(bsd) &&
        bsd.pbi_uid == getuid() && bsd.pbi_start_tvsec * 1000000 + bsd.pbi_start_tvusec == start;
}

static NSArray *processCounters(BOOL io) {
    int capacity = proc_listallpids(NULL, 0) + 64;
    NSMutableData *buffer = [NSMutableData dataWithLength:capacity * sizeof(pid_t)];
    pid_t *pids = buffer.mutableBytes;
    int count = proc_listallpids(pids, (int)buffer.length);
    NSMutableArray *rows = [NSMutableArray array];
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    for (int i = 0; i < count; ++i) {
        struct proc_taskallinfo info;
        if (proc_pidinfo(pids[i], PROC_PIDTASKALLINFO, 0, &info, sizeof(info)) != sizeof(info))
            continue;
        struct proc_bsdinfo bsd = info.pbsd;
        struct proc_taskinfo task = info.ptinfo;
        if (!task.pti_resident_size)
            continue;
        const char *name = bsd.pbi_name[0] ? bsd.pbi_name : bsd.pbi_comm;
        double seconds = (task.pti_total_user + task.pti_total_system) * 1e-9 * timebase.numer / timebase.denom;
        NSMutableDictionary *row = [@{
            @"pid": @(pids[i]), @"name": @(name) ?: @"–", @"rss": @(task.pti_resident_size),
            @"start": @(bsd.pbi_start_tvsec * 1000000 + bsd.pbi_start_tvusec), @"seconds": @(seconds),
        } mutableCopy];
        if (io) {
            struct rusage_info_v2 usage;
            if (!proc_pid_rusage(pids[i], RUSAGE_INFO_V2, (rusage_info_t *)&usage)) {
                row[@"read"] = @(usage.ri_diskio_bytesread);
                row[@"write"] = @(usage.ri_diskio_byteswritten);
            }
        }
        [rows addObject:row];
    }
    return rows;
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

static void readCores(NSMutableDictionary *result) {
    mach_port_t host = mach_host_self();
    natural_t count = 0;
    mach_msg_type_number_t length = 0;
    processor_info_array_t buffer = NULL;
    kern_return_t status = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &buffer, &length);
    mach_port_deallocate(mach_task_self(), host);
    if (status != KERN_SUCCESS)
        return;
    NSMutableArray *cores = [NSMutableArray array];
    processor_cpu_load_info_t loads = (processor_cpu_load_info_t)buffer;
    for (natural_t i = 0; i < count; ++i) {
        natural_t *ticks = loads[i].cpu_ticks;
        [cores addObject:@{@"user": @((uint64_t)ticks[CPU_STATE_USER] + ticks[CPU_STATE_NICE]),
                           @"system": @(ticks[CPU_STATE_SYSTEM]), @"idle": @(ticks[CPU_STATE_IDLE])}];
    }
    vm_deallocate(mach_task_self(), (vm_address_t)buffer, length * sizeof(integer_t));
    result[@"cores"] = cores;
    NSArray *types = coreTypes();
    if (types.count == count)
        result[@"coreTypes"] = types;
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

NSMutableDictionary *ReadDetails(BOOL cpu, BOOL disk, BOOL gpu, BOOL processes, NSString *page) {
    NSMutableDictionary *result = ReadTotals(disk, gpu);
    if (disk) {
        struct statfs fs;
        if (statfs("/", &fs) == 0) {
            result[@"free"] = @(fs.f_bavail * fs.f_bsize);
            result[@"total"] = @(fs.f_blocks * fs.f_bsize);
        }
    }
    if (cpu)
        readCores(result);
    if ([page isEqual:@"cpu"])
        result[@"cpuName"] = cpuName();
    if ([page isEqual:@"memory"]) {
        [result addEntriesFromDictionary:memoryHardware()];
        readSwapAndPressure(result);
    }
    if ([page isEqual:@"connection"])
        result[@"links"] = readLinks();
    if ([page isEqual:@"network"])
        result[@"traffic"] = output(@"/usr/bin/nettop", @[@"-P", @"-n", @"-x", @"-L", @"1", @"-J", @"bytes_in,bytes_out"]);
    if (processes || [page isEqual:@"cpu"] || [page isEqual:@"disk"] || [page isEqual:@"memory"])
        result[@"processes"] = processCounters([page isEqual:@"disk"]);
    return result;
}
