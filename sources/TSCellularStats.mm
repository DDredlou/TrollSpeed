//
//  TSCellularStats.mm
//  TrollSpeed
//
//  Cellular traffic accounting (daily / monthly) + quota enforcement.
//

#import <notify.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <sys/socket.h>
#import <sys/sysctl.h>
#import <stdlib.h>
#import <string.h>
#import <dlfcn.h>

#import "TSCellularStats.h"

/* Present since iOS 10, but keep local fallbacks so older SDK headers still compile. */
#ifndef NET_RT_IFLIST2
#define NET_RT_IFLIST2 6
#endif
#ifndef RTM_IFINFO2
#define RTM_IFINFO2 0x12
#endif

#define STATS_SAVE_INTERVAL 10.0
#define QUOTA_RETRY_INTERVAL 60.0

#pragma mark - CoreTelephony SPI (resolved at runtime)

typedef const void * CTServerConnectionRef;
typedef CTServerConnectionRef (*CTServerConnectionCreateFunc)(CFAllocatorRef, void *, int *);
typedef int (*CTServerConnectionSetCellularDataIsEnabledFunc)(CTServerConnectionRef, uint8_t);

static CTServerConnectionRef _ctConnection = NULL;
static CTServerConnectionSetCellularDataIsEnabledFunc _ctSetCellularDataIsEnabled = NULL;

static BOOL TSCellularDataSetEnabled(BOOL enabled)
{
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_LAZY);
        if (!handle) {
            log_error(OS_LOG_DEFAULT, "TSCellularStats: dlopen CoreTelephony failed: %s", dlerror());
            return;
        }
        CTServerConnectionCreateFunc create = (CTServerConnectionCreateFunc)dlsym(handle, "_CTServerConnectionCreate");
        _ctSetCellularDataIsEnabled = (CTServerConnectionSetCellularDataIsEnabledFunc)dlsym(handle, "_CTServerConnectionSetCellularDataIsEnabled");
        if (create && _ctSetCellularDataIsEnabled) {
            _ctConnection = create(kCFAllocatorDefault, NULL, NULL);
        }
        if (!_ctConnection) {
            log_error(OS_LOG_DEFAULT, "TSCellularStats: CTServerConnectionCreate failed");
        }
    });

    if (!_ctConnection || !_ctSetCellularDataIsEnabled) return NO;
    int ret = _ctSetCellularDataIsEnabled(_ctConnection, enabled ? 1 : 0);
    log_info(OS_LOG_DEFAULT, "TSCellularStats: SetCellularDataIsEnabled(%d) ret=%d", enabled, ret);
    return ret == 0;
}

#pragma mark - Helpers

NSString *TSFormattedBytes(uint64_t bytes)
{
    if (bytes < (1ULL << 10)) {
        return [NSString stringWithFormat:@"%llu B", bytes];
    } else if (bytes < (1ULL << 20)) {
        return [NSString stringWithFormat:@"%.1f KB", (double)bytes / (1ULL << 10)];
    } else if (bytes < (1ULL << 30)) {
        return [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1ULL << 20)];
    } else {
        return [NSString stringWithFormat:@"%.2f GB", (double)bytes / (1ULL << 30)];
    }
}

static NSString *TSCurrentDayKey(void)
{
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        [formatter setDateFormat:@"yyyy-MM-dd"];
        [formatter setLocale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    });
    return [formatter stringFromDate:[NSDate date]];
}

static NSString *TSCurrentMonthKey(void)
{
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        [formatter setDateFormat:@"yyyy-MM"];
        [formatter setLocale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    });
    return [formatter stringFromDate:[NSDate date]];
}

/// One reading of a cellular interface: byte counters plus the identity of
/// the kernel interface instance they came from.
typedef struct {
    uint64_t bytesIn;
    uint64_t bytesOut;
    uint32_t ifIndex;
    uint8_t wide;   /* 1 = if_data64 (64-bit counters), 0 = legacy if_data */
} TSIfSample;

/// 64-bit counters via sysctl(NET_RT_IFLIST2). Available to a root process and
/// immune to the 32-bit wrap that plagues getifaddrs on Darwin.
static BOOL TSSampleIfData64(const char *want, TSIfSample *out)
{
    int mib[6] = { CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
    size_t len = 0;
    if (sysctl(mib, 6, NULL, &len, NULL, 0) != 0 || len == 0) return NO;

    char *buf = (char *)malloc(len);
    if (!buf) return NO;
    if (sysctl(mib, 6, buf, &len, NULL, 0) != 0) {
        free(buf);
        return NO;
    }

    BOOL found = NO;
    char *end = buf + len;
    for (char *ptr = buf; ptr + sizeof(struct if_msghdr) <= end; ) {
        struct if_msghdr *ifm = (struct if_msghdr *)ptr;
        if (ifm->ifm_msglen == 0) break;
        if (ifm->ifm_type == RTM_IFINFO2) {
            struct if_msghdr2 *ifm2 = (struct if_msghdr2 *)ifm;
            char name[IFNAMSIZ] = { 0 };
            if (if_indextoname(ifm2->ifm_index, name) != NULL && strcmp(name, want) == 0) {
                out->bytesIn = ifm2->ifm_data.ifi_ibytes;
                out->bytesOut = ifm2->ifm_data.ifi_obytes;
                out->ifIndex = ifm2->ifm_index;
                out->wide = 1;
                found = YES;
                break;
            }
        }
        ptr += ifm->ifm_msglen;
    }
    free(buf);
    return found;
}

/// Legacy 32-bit fallback for when NET_RT_IFLIST2 is unavailable.
static BOOL TSSampleIfData32(const char *want, TSIfSample *out)
{
    struct ifaddrs *ifa_list = NULL;
    if (getifaddrs(&ifa_list) == -1) return NO;

    BOOL found = NO;
    for (struct ifaddrs *ifa = ifa_list; ifa; ifa = ifa->ifa_next) {
        if (ifa->ifa_name == NULL || ifa->ifa_addr == NULL || ifa->ifa_data == NULL)
            continue;
        if (AF_LINK != ifa->ifa_addr->sa_family)
            continue;
        if (strcmp(ifa->ifa_name, want) != 0)
            continue;

        struct if_data *if_data = (struct if_data *)ifa->ifa_data;
        out->bytesIn = if_data->ifi_ibytes;
        out->bytesOut = if_data->ifi_obytes;
        out->ifIndex = ((struct sockaddr_dl *)ifa->ifa_addr)->sdl_index;
        out->wide = 0;
        found = YES;
        break;
    }

    freeifaddrs(ifa_list);
    return found;
}

/// Sample the primary cellular data interface (pdp_ip0) only.
/// IMS/signaling bearers (pdp_ip1+) keep passing traffic even when cellular
/// data is switched off, so they are excluded to avoid phantom usage.
static NSMutableDictionary<NSString *, NSValue *> *TSSampleCellularCounters(void)
{
    NSMutableDictionary<NSString *, NSValue *> *result = [NSMutableDictionary dictionary];
    const char *want = "pdp_ip0";
    TSIfSample sample = { 0 };

    if (TSSampleIfData64(want, &sample) || TSSampleIfData32(want, &sample)) {
        NSString *name = [NSString stringWithUTF8String:want];
        [result setObject:[NSValue valueWithBytes:&sample objCType:@encode(TSIfSample)] forKey:name];
    }
    return result;
}

/// Counters only ever grow while the same kernel interface stays alive.
/// A shrink therefore means either a 32-bit wrap or a re-created interface:
/// - wrap: only possible for legacy 32-bit counters close to 2^32;
/// - re-created: the reading is the new interface's baseline, so the whole
///   value must NOT be accounted as traffic (this was the 10 KB phantom bug).
static uint64_t TSDelta(uint64_t prev, uint64_t cur, BOOL wide, BOOL sameInterface)
{
    if (!sameInterface) return 0;
    if (cur >= prev) return cur - prev;
    if (!wide && prev > 0xF0000000ULL)
        return (0xFFFFFFFFULL - prev) + 1ULL + cur;
    return 0;
}

#pragma mark - TSCellularStats

@implementation TSCellularStats {
    NSTimer *_timer;
    NSMutableDictionary<NSString *, NSValue *> *_baselines;
    NSMutableDictionary *_stats;
    NSTimeInterval _lastSaveTime;
    NSTimeInterval _lastQuotaAttemptTime;
    NSTimeInterval _lastDailyQuotaAttemptTime;
    BOOL _dirty;
    // Quota settings cached from the main preferences plist.
    BOOL _quotaEnabled;
    double _quotaMB;
    BOOL _dailyQuotaEnabled;
    double _dailyQuotaMB;
}

+ (instancetype)sharedInstance
{
    static TSCellularStats *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[TSCellularStats alloc] init];
    });
    return instance;
}

- (instancetype)init
{
    if (self = [super init]) {
        _baselines = [NSMutableDictionary dictionary];
        [self reloadFromDisk];
        [self reloadQuotaSettings];
    }
    return self;
}

- (uint64_t)todayBytes
{
    return [[_stats objectForKey:@"dayBytes"] unsignedLongLongValue];
}

- (uint64_t)monthBytes
{
    return [[_stats objectForKey:@"monthBytes"] unsignedLongLongValue];
}

- (BOOL)quotaTriggered
{
    return [[_stats objectForKey:@"quotaTriggered"] boolValue];
}

- (void)reloadFromDisk
{
    NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:JBROOT_PATH_NSSTRING(STATS_PATH)];
    _stats = disk ? [disk mutableCopy] : [NSMutableDictionary dictionary];
    [self rolloverIfNeeded];
}

- (void)reloadQuotaSettings
{
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:JBROOT_PATH_NSSTRING(USER_DEFAULTS_PATH)];
    BOOL newEnabled = [[prefs objectForKey:HUDUserDefaultsKeyCellularQuotaEnabled] boolValue];
    double newMB = [[prefs objectForKey:HUDUserDefaultsKeyCellularQuotaMB] doubleValue];

    // Re-arm the trigger when the quota configuration changes.
    if (newEnabled != _quotaEnabled || fabs(newMB - _quotaMB) > 1e-6) {
        [_stats setObject:@NO forKey:@"quotaTriggered"];
        _dirty = YES;
    }
    _quotaEnabled = newEnabled;
    _quotaMB = newMB;

    BOOL newDailyEnabled = [[prefs objectForKey:HUDUserDefaultsKeyDailyQuotaEnabled] boolValue];
    double newDailyMB = [[prefs objectForKey:HUDUserDefaultsKeyDailyQuotaMB] doubleValue];
    if (newDailyEnabled != _dailyQuotaEnabled || fabs(newDailyMB - _dailyQuotaMB) > 1e-6) {
        [_stats setObject:@NO forKey:@"dailyQuotaTriggered"];
        _dirty = YES;
    }
    _dailyQuotaEnabled = newDailyEnabled;
    _dailyQuotaMB = newDailyMB;
}

- (void)rolloverIfNeeded
{
    NSString *dayKey = TSCurrentDayKey();
    NSString *monthKey = TSCurrentMonthKey();

    if (![[ _stats objectForKey:@"dayKey"] isEqualToString:dayKey]) {
        [_stats setObject:dayKey forKey:@"dayKey"];
        [_stats setObject:@0 forKey:@"dayBytes"];
        // New day: re-arm the daily quota trigger.
        [_stats setObject:@NO forKey:@"dailyQuotaTriggered"];
        _dirty = YES;
    }
    if (![[_stats objectForKey:@"monthKey"] isEqualToString:monthKey]) {
        [_stats setObject:monthKey forKey:@"monthKey"];
        [_stats setObject:@0 forKey:@"monthBytes"];
        // New billing month: re-arm the quota trigger.
        [_stats setObject:@NO forKey:@"quotaTriggered"];
        _dirty = YES;
    }
}

- (void)start
{
    if (_timer) return;

    // Baseline = current counters; traffic before launch is not counted.
    _baselines = TSSampleCellularCounters();

    int token;
    notify_register_dispatch(NOTIFY_RELOAD_STATS, &token, dispatch_get_main_queue(), ^(int t) {
        [self reloadFromDisk];
    });
    notify_register_dispatch(NOTIFY_RELOAD_HUD, &token, dispatch_get_main_queue(), ^(int t) {
        [self reloadQuotaSettings];
    });

    _timer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)stop
{
    [_timer invalidate];
    _timer = nil;
    [self saveIfNeeded:YES];
}

- (void)tick
{
    @autoreleasepool {
        [self rolloverIfNeeded];

        NSMutableDictionary<NSString *, NSValue *> *current = TSSampleCellularCounters();
        uint64_t delta = 0;

        for (NSString *name in current) {
            TSIfSample cur = { 0 };
            [current[name] getValue:&cur];
            NSValue *baseValue = _baselines[name];
            if (!baseValue) continue;

            TSIfSample prev = { 0 };
            [baseValue getValue:&prev];

            BOOL sameInterface = (cur.ifIndex == prev.ifIndex) && (cur.wide == prev.wide);

            uint64_t dIn  = TSDelta(prev.bytesIn,  cur.bytesIn,  cur.wide, sameInterface);
            uint64_t dOut = TSDelta(prev.bytesOut, cur.bytesOut, cur.wide, sameInterface);

            /* Interface re-created or counters wrapped: TSDelta already drops
               the reading, so nothing from the new baseline is accounted. */
            delta += dIn + dOut;
        }
        _baselines = current;

        /* Record which counter path produced this sample: 1 = if_data64 (64-bit),
           0 = legacy getifaddrs fallback. Only stored when it actually changes,
           so an idle device never forces an extra write. */
        NSValue *latestValue = [current objectForKey:@"pdp_ip0"];
        if (latestValue) {
            TSIfSample latest = { 0 };
            [latestValue getValue:&latest];
            NSNumber *recorded = [_stats objectForKey:@"lastSampleWide"];
            NSNumber *nowWide = @(latest.wide ? 1 : 0);
            if (!recorded || ![recorded isEqualToNumber:nowWide]) {
                [_stats setObject:nowWide forKey:@"lastSampleWide"];
                _dirty = YES;
            }
        }

        if (delta > 0) {
            uint64_t day = [self todayBytes] + delta;
            uint64_t month = [self monthBytes] + delta;
            [_stats setObject:@(day) forKey:@"dayBytes"];
            [_stats setObject:@(month) forKey:@"monthBytes"];
            _dirty = YES;
        }

        [self enforceQuotaIfNeeded];
        [self saveIfNeeded:NO];
    }
}

- (void)enforceQuotaIfNeeded
{
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];

    /* Daily quota (daily-rental plans): fires once per day. */
    if (_dailyQuotaEnabled && _dailyQuotaMB > 0 &&
        ![[ _stats objectForKey:@"dailyQuotaTriggered"] boolValue]) {
        uint64_t dailyLimitBytes = (uint64_t)(_dailyQuotaMB * (1ULL << 20));
        if ([self todayBytes] >= dailyLimitBytes &&
            (now - _lastDailyQuotaAttemptTime >= QUOTA_RETRY_INTERVAL || _lastDailyQuotaAttemptTime == 0)) {
            _lastDailyQuotaAttemptTime = now;
            if (TSCellularDataSetEnabled(NO)) {
                [_stats setObject:@YES forKey:@"dailyQuotaTriggered"];
                _dirty = YES;
                [self saveIfNeeded:YES];
                log_info(OS_LOG_DEFAULT, "TSCellularStats: daily quota exceeded, cellular data disabled");
            }
        }
    }

    /* Monthly quota: fires once per month. */
    if (!_quotaEnabled || _quotaMB <= 0) return;
    if ([self quotaTriggered]) return;

    uint64_t limitBytes = (uint64_t)(_quotaMB * (1ULL << 20));
    if ([self monthBytes] < limitBytes) return;

    if (now - _lastQuotaAttemptTime < QUOTA_RETRY_INTERVAL && _lastQuotaAttemptTime > 0) return;
    _lastQuotaAttemptTime = now;

    if (TSCellularDataSetEnabled(NO)) {
        [_stats setObject:@YES forKey:@"quotaTriggered"];
        _dirty = YES;
        [self saveIfNeeded:YES];
        log_info(OS_LOG_DEFAULT, "TSCellularStats: quota exceeded, cellular data disabled");
    }
}

- (void)saveIfNeeded:(BOOL)force
{
    if (!_dirty) return;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!force && now - _lastSaveTime < STATS_SAVE_INTERVAL) return;
    _lastSaveTime = now;

    [_stats setObject:@(now) forKey:@"lastUpdate"];
    BOOL ok = [_stats writeToFile:JBROOT_PATH_NSSTRING(STATS_PATH) atomically:YES];
    if (ok) {
        [[NSFileManager defaultManager] setAttributes:@{
            NSFileOwnerAccountID: @501,
            NSFileGroupOwnerAccountID: @501,
        } ofItemAtPath:JBROOT_PATH_NSSTRING(STATS_PATH) error:nil];
        _dirty = NO;
        notify_post(NOTIFY_STATS_UPDATED);
    }
}

@end