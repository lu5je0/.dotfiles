#import "Sensors.h"
#import <IOKit/IOKitLib.h>
#import <libkern/OSByteOrder.h>

// AppleSMC 的只读请求。版本和功率限制字段不参与读数，保留其 ABI 布局。
typedef struct {
    uint32_t key;
    uint8_t reserved[24];
    uint32_t size, type;
    uint8_t attributes, padding[3];
    uint8_t result, status, command;
    uint32_t index;
    uint8_t bytes[32];
} SMCMessage;
_Static_assert(sizeof(SMCMessage) == 80, "AppleSMC message layout");

enum { SMCRead = 5, SMCKeyAtIndex = 8, SMCKeyInfo = 9 };

static BOOL query(io_connect_t connection, SMCMessage input, SMCMessage *output) {
    size_t length = sizeof(*output);
    return IOConnectCallStructMethod(connection, 2, &input, sizeof(input), output, &length) == KERN_SUCCESS
        && length == sizeof(*output) && output->result == 0;
}

// 同一传感器的数据格式固定，枚举时准备好请求，每次刷新只读数值。
static SMCMessage readRequest(io_connect_t connection, uint32_t key) {
    SMCMessage request = {.key = key, .command = SMCKeyInfo}, info = {};
    if (!query(connection, request, &info) || !info.size || info.size > sizeof(info.bytes))
        return (SMCMessage){};
    request.command = SMCRead;
    request.size = info.size;
    request.type = info.type;
    request.attributes = info.attributes;
    return request;
}

static SMCMessage sensorRequest(NSValue *sensor) {
    SMCMessage request;
    [sensor getValue:&request size:sizeof(request)];
    return request;
}

// M2 reports the calibration offset alone on these channels when the base
// reading is zero. Match the exact SMC float for each key, not a temperature range.
static BOOL offsetOnly(uint32_t key, float value) {
    switch (key) {
        case 'Te05': case 'Tp0b': case 'Ts0X': return value == 5.450f;
        case 'Te06': case 'Ts0Y': return value == 6.550f;
        case 'Tp0c': return value == 3.625f;
        case 'Tp01': case 'Tp09': case 'Tp0f': case 'Tp0n': return value == 6.100f;
        case 'Tp02': case 'Tp0A': case 'Tp0g': case 'Tp0o': return value == 7.525f;
        case 'Tp05': case 'Tp0D': case 'Tp0j': case 'Tp0r': return value == 5.087f;
        case 'Tp06': case 'Tp0E': case 'Tp0k': case 'Tp0s': return value == 6.006f;
        case 'Tg0f': case 'Tg0n': case 'Tg0r': return value == 4.608f;
        default: return NO;
    }
}

static double reading(io_connect_t connection, SMCMessage request) {
    SMCMessage value = {};
    if (!query(connection, request, &value))
        return NAN;
    if (request.type == 'flt ' && request.size == sizeof(float)) {
        float number;
        memcpy(&number, value.bytes, sizeof(number));
        return offsetOnly(request.key, number) ? NAN : number;
    }
    if (request.size == 2 && request.type == 'fp1f')
        return OSReadBigInt16(value.bytes, 0) / 32768.0;
    if (request.size == 2 && request.type == 'fp2e')
        return OSReadBigInt16(value.bytes, 0) / 16384.0;
    if (request.size == 2 && request.type == 'fpe2')
        return OSReadBigInt16(value.bytes, 0) / 4.0;
    if (request.size == 2 && request.type == 'sp78')
        return (int16_t)OSReadBigInt16(value.bytes, 0) / 256.0;
    return NAN;
}

static NSDictionary<NSString *, NSArray<NSValue *> *> *sensorKeys(io_connect_t connection) {
    SMCMessage value = {};
    SMCMessage counter = readRequest(connection, '#KEY');
    if (counter.size != 4 || !query(connection, counter, &value))
        return nil;
    uint32_t count = OSReadBigInt32(value.bytes, 0);
    if (count > 65536)
        return nil;
    NSMutableArray *cpu = [NSMutableArray array], *gpu = [NSMutableArray array], *fans = [NSMutableArray array];
    NSMutableArray *voltage = [NSMutableArray array];
    for (uint32_t i = 0; i < count; ++i) {
        SMCMessage request = {.command = SMCKeyAtIndex, .index = i};
        if (!query(connection, request, &value))
            continue;
        uint32_t key = value.key;
        char family = (key >> 16) & 0xff;
        NSMutableArray *group = nil;
        if (key >> 24 == 'T') {
            if (family == 'p' || family == 'e' || family == 's' || key == 'TC0P')
                group = cpu;
            else if (family == 'g' || key == 'TG0P')
                group = gpu;
        } else if (key == 'VC0C') {
            group = voltage;
        } else if ((key & 0xff00ffff) == 'F\0Ac') {
            group = fans;
        }
        if (group) {
            SMCMessage sensor = readRequest(connection, key);
            if (sensor.size)
                [group addObject:[NSValue valueWithBytes:&sensor objCType:@encode(SMCMessage)]];
        }
    }
    return @{@"cpu": cpu, @"gpu": gpu, @"fans": fans, @"voltage": voltage};
}

static NSNumber *temperature(io_connect_t connection, NSArray<NSValue *> *keys) {
    double sum = 0;
    NSUInteger count = 0;
    BOOL hasCore = NO, validCore = NO;
    for (NSValue *key in keys) {
        SMCMessage request = sensorRequest(key);
        char family = (request.key >> 16) & 0xff;
        BOOL core = family == 'p' || family == 'e';
        hasCore |= core;
        double celsius = reading(connection, request);
        if (celsius > 0 && celsius < 150) {
            validCore |= core;
            sum += celsius;
            count++;
        }
    }
    // Ts1P and TsOP can keep reporting even when all CPU channels are offline.
    if (hasCore && !validCore)
        return nil;
    return count ? @(sum / count) : nil;
}

// IOReport 的能量接口没有公开头文件。系统未提供相应符号时只显示温度、转速。
extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t) __attribute__((weak_import));
extern CFTypeRef IOReportCreateSubscription(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef) __attribute__((weak_import));
extern CFDictionaryRef IOReportCreateSamples(CFTypeRef, CFMutableDictionaryRef, CFTypeRef) __attribute__((weak_import));
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef) __attribute__((weak_import));
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef) __attribute__((weak_import));
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef, int) __attribute__((weak_import));

extern int IOReportStateGetCount(CFDictionaryRef) __attribute__((weak_import));
extern CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef, int) __attribute__((weak_import));
extern int64_t IOReportStateGetResidency(CFDictionaryRef, int) __attribute__((weak_import));

// pmgr 以 8 字节为一组存储频率和电压。不同芯片的频率单位为 Hz 或 kHz。
static NSArray<NSNumber *> *frequencyTable(io_registry_entry_t pmgr, CFStringRef key) {
    NSData *table = CFBridgingRelease(IORegistryEntryCreateCFProperty(pmgr, key, NULL, 0));
    if (![table isKindOfClass:NSData.class] || !table.length || table.length % 8)
        return nil;
    NSMutableArray *mhz = [NSMutableArray array];
    double divisor = OSReadLittleInt32(table.bytes, 0) > 10000000 ? 1e6 : 1e3;
    for (NSUInteger i = 0; i < table.length; i += 8) {
        double value = OSReadLittleInt32(table.bytes, i) / divisor;
        if (value <= 0 || value > 10000)
            return nil;
        [mhz addObject:@(value)];
    }
    return mhz;
}

static NSDictionary *cpuFrequencies(void) {
    io_registry_entry_t pmgr = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr");
    if (!pmgr)
        return nil;
    NSMutableDictionary *tables = [NSMutableDictionary dictionary];
    tables[@"ECPU"] = frequencyTable(pmgr, CFSTR("voltage-states1-sram"));
    tables[@"PCPU"] = frequencyTable(pmgr, CFSTR("voltage-states5-sram"));
    IOObjectRelease(pmgr);
    return tables;
}

// macOS 27 部分机型的旧 CPU Energy 计数器停止更新，改用 AppleCLPC 的累计能量。
// 计数器 ID 来源为 macmon 0.11.0 的 src/clpc.rs，许可见 macmon-LICENSE。
static NSArray *clpcChannels(void) {
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion != 27)
        return nil;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleCLPC"));
    if (!service)
        return nil;
    NSString *bundle = CFBridgingRelease(IORegistryEntryCreateCFProperty(service, CFSTR("CFBundleIdentifier"), NULL, 0));
    uint64_t driver;
    kern_return_t status = IORegistryEntryGetRegistryEntryID(service, &driver);
    IOObjectRelease(service);
    if (status != KERN_SUCCESS || ![bundle isKindOfClass:NSString.class])
        return nil;
    NSDictionary *keys = @{
        @"AppleT6000CLPCv3": @[@0x47479059, @0x4519bf1e],
        @"AppleT6002CLPC": @[@0xb501816b, @0x9e2c3e8b],
        @"AppleT6020CLPC": @[@0xe301cd75, @0x8f34cc7a],
        @"AppleT6022CLPC": @[@0x76f5fd21, @0x90624499],
        @"AppleT6030CLPC": @[@0xbe03a01a, @0x472d6c9c],
        @"AppleT6031CLPC": @[@0xd81e0084, @0x1085f98b],
        @"AppleT6032CLPC": @[@0xf4a21308, @0x85e80513],
        @"AppleT6041CLPC": @[@0x263cf1f0, @0x22e4cf59],
        @"AppleT6050CLPC": @[@0xd3ab60bb, @0x27cd4ce5],
        @"AppleT6050dCLPC": @[@0x18b3010e, @0xedeca11a],
        @"AppleT8103CLPCv3": @[@0x2cdd31f2, @0x21becf42],
        @"AppleT8112CLPC": @[@0xb5435137, @0x638d9d52],
        @"AppleT8122CLPC": @[@0x54b51c99, @0xce2dd9dc],
        @"AppleT8132CLPC": @[@0x4a854d94, @0x3b3e3b79],
        @"AppleT8140CLPC": @[@0x9bf54436, @0xef70589c],
        @"AppleT8142CLPC": @[@0x43708744, @0x6a010933],
        @"AppleT8152CLPC": @[@0x485d4bfc, @0x11784654],
    };
    NSArray *ids = keys[bundle.pathExtension];
    if (!ids)
        return nil;
    NSMutableArray *channels = [NSMutableArray array];
    for (NSUInteger i = 0; i < 2; ++i) {
        uint64_t code = ((i ? 25ULL : 16ULL) << 32) | [ids[i] unsignedIntValue];
        // IOReport 按通道描述解析 64 位整数。功耗组 2，单个值，单位 nJ。
        NSNumber *format = @((1ULL << 32) | (2 << 16) | 1);
        NSNumber *unit = @((3ULL << 56) | (118ULL << 32));
        [channels addObject:[@{
            @"DriverID": @(driver), @"DriverName": @"AppleCLPC",
            @"IOReportGroupName": @"CLPC", @"IOReportSubGroupName": @"Energy Counters",
            @"IOReportChannelInfo": @{@"IOReportChannelUnit": unit},
            @"LegendChannel": @[@(code), format, i ? @"GPU Energy" : @"CPU Energy"],
        } mutableCopy]];
    }
    return channels;
}

@implementation PanelSensors {
    io_connect_t _smc;
    NSDictionary<NSString *, NSArray<NSValue *> *> *_keys;
    CFTypeRef _subscription;
    CFMutableDictionaryRef _channels;
    NSDictionary<NSString *, NSArray<NSNumber *> *> *_frequencies;
    NSMutableDictionary<NSString *, id> *_previousCores;
    BOOL _ready;
}

- (void)dealloc {
    if (_smc)
        IOServiceClose(_smc);
    if (_subscription)
        CFRelease(_subscription);
    if (_channels)
        CFRelease(_channels);
}

- (void)openSensorsForCPU:(BOOL)cpu gpu:(BOOL)gpu {
    _ready = YES;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (service) {
        if (IOServiceOpen(service, mach_task_self(), 0, &_smc) == KERN_SUCCESS) {
            static NSDictionary *keys;
            static dispatch_once_t once;
            dispatch_once(&once, ^{ keys = sensorKeys(self->_smc); });
            _keys = keys;
        }
        IOObjectRelease(service);
    }
    if ((!cpu && !gpu) || !IOReportCopyChannelsInGroup || !IOReportCreateSubscription || !IOReportCreateSamples ||
        !IOReportChannelGetChannelName || !IOReportChannelGetUnitLabel || !IOReportSimpleGetIntegerValue)
        return;
    NSArray *clpc = clpcChannels();
    NSDictionary *group = clpc ? @{@"IOReportChannels": clpc} :
        CFBridgingRelease(IOReportCopyChannelsInGroup(CFSTR("Energy Model"), NULL, 0, 0, 0));
    NSMutableDictionary *request = group.mutableCopy ?: [NSMutableDictionary dictionary];
    if (cpu && IOReportStateGetCount && IOReportStateGetNameForIndex && IOReportStateGetResidency) {
        _frequencies = cpuFrequencies();
        if (_frequencies.count) {
            NSDictionary *states = CFBridgingRelease(IOReportCopyChannelsInGroup(CFSTR("CPU Stats"),
                CFSTR("CPU Core Performance States"), 0, 0, 0));
            if ([states[@"IOReportChannels"] count]) {
                NSMutableArray *channels = [NSMutableArray arrayWithArray:group[@"IOReportChannels"]];
                [channels addObjectsFromArray:states[@"IOReportChannels"]];
                request[@"IOReportChannels"] = channels;
                _previousCores = [NSMutableDictionary dictionary];
            }
        }
    }
    if ([request[@"IOReportChannels"] count])
        _subscription = IOReportCreateSubscription(NULL, (__bridge CFMutableDictionaryRef)request, &_channels, 0, NULL);
}

- (void)sampleInto:(NSMutableDictionary *)result cpu:(BOOL)cpu gpu:(BOOL)gpu fan:(BOOL)fan details:(BOOL)details {
    if (!_ready)
        [self openSensorsForCPU:cpu && details gpu:gpu && details];
    if (cpu)
        result[@"cpuCelsius"] = temperature(_smc, _keys[@"cpu"]);
    if (cpu && result[@"cpuName"] && _keys[@"voltage"].count) {
        double volts = reading(_smc, sensorRequest(_keys[@"voltage"].firstObject));
        if (volts > 0 && volts < 3)
            result[@"cpuVolts"] = @(volts);
    }
    if (gpu)
        result[@"gpuCelsius"] = temperature(_smc, _keys[@"gpu"]);
    if (fan) {
        NSMutableArray *speeds = [NSMutableArray array];
        for (NSValue *key in _keys[@"fans"]) {
            double rpm = reading(_smc, sensorRequest(key));
            if (rpm >= 0 && rpm < 30000)
                [speeds addObject:@(lround(rpm))];
        }
        result[@"fans"] = speeds;
    }
    if (!_subscription || !_channels)
        return;
    NSDictionary *energy = CFBridgingRelease(IOReportCreateSamples(_subscription, _channels, NULL));
    result[@"energyTime"] = @(NSProcessInfo.processInfo.systemUptime);
    double weightedMHz = 0, active = 0;
    for (id item in energy[@"IOReportChannels"]) {
        CFDictionaryRef channel = (__bridge CFDictionaryRef)item;
        NSString *name = (__bridge NSString *)IOReportChannelGetChannelName(channel);
        NSString *key = nil;
        if (cpu && [name hasSuffix:@"CPU Energy"])
            key = @"cpuJoules";
        else if (gpu && [name hasSuffix:@"GPU Energy"])
            key = @"gpuJoules";
        else if (_previousCores && name) {
            NSArray *table = [name containsString:@"ECPU"] ? _frequencies[@"ECPU"] :
                             [name containsString:@"PCPU"] ? _frequencies[@"PCPU"] : nil;
            if (!table.count)
                continue;
            id previous = _previousCores[name];
            _previousCores[name] = item;
            CFDictionaryRef before = (__bridge CFDictionaryRef)previous;
            int count = IOReportStateGetCount(channel);
            if (!before || IOReportStateGetCount(before) != count)
                continue;
            // 排除 IDLE 和 DOWN，按各核心在每档频率的活跃时间加权。
            int first = 0;
            while (first < count) {
                NSString *state = (__bridge NSString *)IOReportStateGetNameForIndex(channel, first);
                if (![state isEqual:@"IDLE"] && ![state isEqual:@"DOWN"])
                    break;
                first++;
            }
            if (count - first != (int)table.count)
                continue;
            for (int i = first; i < count; i++) {
                int64_t delta = IOReportStateGetResidency(channel, i) - IOReportStateGetResidency(before, i);
                if (delta > 0) {
                    weightedMHz += delta * [table[i - first] doubleValue];
                    active += delta;
                }
            }
        }
        if (!key)
            continue;
        NSString *unit = (__bridge NSString *)IOReportChannelGetUnitLabel(channel);
        double scale = [unit isEqual:@"nJ"] ? 1e-9 : [unit isEqual:@"mJ"] ? 1e-3 :
            [unit isEqual:@"uJ"] || [unit isEqual:@"µJ"] ? 1e-6 : [unit isEqual:@"J"] ? 1 : 0;
        int64_t value = IOReportSimpleGetIntegerValue(channel, 0);
        if (scale && value >= 0)
            result[key] = @([result[key] doubleValue] + value * scale);
    }
    if (active > 0)
        result[@"cpuMHz"] = @(weightedMHz / active);
}
@end
