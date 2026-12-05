//
//  TSCellularStats.mm
//  TrollSpeed
//
//  Cellular traffic accounting (daily / monthly) + quota enforcement.
//

#import <notify.h>
#import <net/if.h>
#import <sys/socket.h>
#import <sys/sysctl.h>
#import <stdlib.h>
#import <string.h>
#import <dlfcn.h>

#ifndef NET_RT_IFLIST2
#define NET_RT_IFLIST2 6
#endif
#ifndef RTM_IFINFO2
#define RTM_IFINFO2 0x12
#endif

#import "TSCellularStats.h"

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

/// Read the 64-bit counters of the primary cellular data interface (pdp_ip0)
/// via sysctl(NET_RT_IFLIST2). IMS/signaling bearers (pdp_ip1+) keep passing
/// traffic even when cellular data is switched off, so they are excluded to
/// avoid phantom usage. if_data64 counters cannot wrap in practice, so the
/// legacy 32-bit wrap guard is unnecessary.
static NSMutableDictionary<NSString *, NSValue *> *TSSampleCellularCounters(void)
{
    NSMutableDictionary<NSString *, NSValue *> *result = [NSMutableDictionary dictionary];

    int mib[6] = { CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
    size_t len = 0;
    if (sysctl(mib, 6, NULL, &len, NULL, 0) != 0 || len == 0) return result;

    char *buf = (char *)malloc(len);
    if (!buf) return result;
    if (sysctl(mib, 6, buf, &len, NULL, 0) != 0) {
        free(buf);
        return result;
    }

    char *end = buf + len;
    for (char *ptr = buf; ptr + sizeof(struct if_msghdr) <= end; ) {
        struct if_msghdr *ifm = (struct if_msghdr *)ptr;
        if (ifm->ifm_msglen == 0) break;
        if (ifm->ifm_type == RTM_IFINFO2) {
            struct if_msghdr2 *ifm2 = (struct if_msghdr2 *)ifm;
            char name[IFNAMSIZ] = { 0 };
            if (if_indextoname(ifm2->ifm_index, name) != NULL && strcmp(name, "pdp_ip0") == 0) {
                uint64_t pair[2] = { ifm2->ifm_data.ifi_ibytes, ifm2->ifm_data.ifi_obytes };
                [result setObject:[NSValue valueWithBytes:pair objCType:@encode(uint64_t[2])]
                           forKey:[NSString stringWithUTF8String:name]];
                break;
            }
        }
        ptr += ifm->ifm_msglen;
    }
    free(buf);

    return result;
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
            uint64_t cur[2] = {0, 0};
            [current[name] getValue:cur];
            uint64_t prev[2] = {0, 0};
            NSValue *baseValue = _baselines[name];
            if (baseValue) {
                [baseValue getValue:prev];
                // Counter reset (interface re-created / reboot): count from zero.
                delta += (cur[0] >= prev[0]) ? (cur[0] - prev[0]) : cur[0];
                delta += (cur[1] >= prev[1]) ? (cur[1] - prev[1]) : cur[1];
            }
        }
        _baselines = current;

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