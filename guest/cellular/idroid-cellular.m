// SPDX-License-Identifier: GPL-3.0-or-later

// Read-only Dual-SIM cellular compatibility daemon for iOS guests.
// Consumes 'IDCL' state via sysctl("net.idroid.cellular.wait") at 0% idle CPU
// and serves read-only CoreTelephony endpoints on NSXPC and raw XPC.
// Privacy: no IMSI, ICCID, IMEI, MSISDN, or cell IDs exist in this protocol.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <errno.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>
#include <xpc/xpc.h>

extern xpc_connection_t idroid_mach_listener(const char*, dispatch_queue_t, uint64_t)
    __asm__("_xpc_connection_create_mach_service");

static NSString* const kCellularServiceName = @"com.apple.commcenter.coretelephony.xpc";
static const char kRawXpcServiceName[] = "com.apple.commcenter.xpc";

enum {
  kFlagAirplaneMode = 1u << 1,
  kFlagMobileDataEnabled = 1u << 2,
  kFlagCellularActive = 1u << 3,
  kSimReady = 2,
  kSimLocked = 3,
  kTech2G = 1,
  kTech3G = 2,
  kTech4G = 3,
  kTech5G = 4,
  kServiceInService = 0,
};

struct __attribute__((packed)) SimSlot {
  uint8_t present, sim_state, signal_level, network_tech;
  uint8_t service_state, roaming, is_data_sim, reserved;
  int32_t dbm;
  uint8_t carrier_len, pad[3];
  char carrier[64];
};
_Static_assert(sizeof(struct SimSlot) == 80, "SimSlot layout");

struct __attribute__((packed)) Report {
  uint32_t version, flags, active_sim_count;
  int32_t default_data_slot, default_voice_slot;
  uint32_t reserved;
  struct SimSlot slots[2];
};
_Static_assert(sizeof(struct Report) == 184, "Report layout");

struct __attribute__((packed)) Value {
  uint32_t generation, zero;
  struct Report report;
};
_Static_assert(sizeof(struct Value) == 192, "net.idroid.cellular layout");

static pthread_mutex_t g_state_mu = PTHREAD_MUTEX_INITIALIZER;
static struct Value g_state;
static BOOL g_has_state = NO;
static dispatch_queue_t g_raw_xpc_queue = nil;
static NSMutableArray* g_raw_signal_peers = nil;

static NSString* g_sim_ready = @"kCTSIMSupportSIMStatusReady";
static NSString* g_sim_absent = @"kCTSIMSupportSIMStatusNotInserted";
static NSString* g_sim_locked = @"kCTSIMSupportSIMStatusPINLocked";
static NSString* g_sim_not_ready = @"kCTSIMSupportSIMStatusNotReady";
static NSString* g_reg_home = @"kCTRegistrationStatusRegisteredHome";
static NSString* g_reg_roam = @"kCTRegistrationStatusRegisteredRoaming";
static NSString* g_reg_none = @"kCTRegistrationStatusNotRegistered";
static NSString* g_rat_nr = @"CTRadioAccessTechnologyNR";
static NSString* g_rat_lte = @"CTRadioAccessTechnologyLTE";
static NSString* g_rat_3g = @"CTRadioAccessTechnologyWCDMA";
static NSString* g_rat_2g = @"CTRadioAccessTechnologyEdge";

static NSString* ct_const(void* ct, const char* sym, NSString* fallback) {
  if (!ct) return fallback;
  CFStringRef* p = (CFStringRef*)dlsym(ct, sym);
  return (p && *p) ? (__bridge NSString*)(*p) : fallback;
}

static void load_ct_constants(void* ct) {
  g_sim_ready = ct_const(ct, "kCTSIMSupportSIMStatusReady", g_sim_ready);
  g_sim_absent = ct_const(ct, "kCTSIMSupportSIMStatusNotInserted", g_sim_absent);
  g_sim_locked = ct_const(ct, "kCTSIMSupportSIMStatusPINLocked", g_sim_locked);
  g_sim_not_ready = ct_const(ct, "kCTSIMSupportSIMStatusNotReady", g_sim_not_ready);
  g_reg_home = ct_const(ct, "kCTRegistrationStatusRegisteredHome", g_reg_home);
  g_reg_roam = ct_const(ct, "kCTRegistrationStatusRegisteredRoaming", g_reg_roam);
  g_reg_none = ct_const(ct, "kCTRegistrationStatusNotRegistered", g_reg_none);
  g_rat_nr = ct_const(ct, "CTRadioAccessTechnologyNR", g_rat_nr);
  g_rat_lte = ct_const(ct, "CTRadioAccessTechnologyLTE", g_rat_lte);
  g_rat_3g = ct_const(ct, "CTRadioAccessTechnologyWCDMA", g_rat_3g);
  g_rat_2g = ct_const(ct, "CTRadioAccessTechnologyEdge", g_rat_2g);
}

static int default_slot_index(const struct Report* r) {
  int ds = r->default_data_slot;
  if (ds >= 0 && ds < 2 && r->slots[ds].present) return ds;
  return r->slots[0].present ? 0 : (r->slots[1].present ? 1 : 0);
}

static BOOL slot_in_service(const struct SimSlot* s, const struct Report* r) {
  return s->present && s->service_state == kServiceInService && !(r->flags & kFlagAirplaneMode);
}

static xpc_object_t make_signal_event(const struct Value* v) {
  if (!v) return NULL;
  const struct SimSlot* s = &v->report.slots[default_slot_index(&v->report)];
  int bars = slot_in_service(s, &v->report) ? (int)s->signal_level : 0;
  xpc_object_t ev = xpc_dictionary_create(NULL, NULL, 0);
  xpc_object_t info = xpc_dictionary_create(NULL, NULL, 0);
  xpc_dictionary_set_string(ev, "kEvent", "kCTEventIndicatorSignalStrength");
  xpc_dictionary_set_int64(info, "kCTIndicatorsGradedSignalStrength", bars);
  xpc_dictionary_set_int64(info, "kCTIndicatorsSignalStrengthDisplayValue", bars);
  xpc_dictionary_set_int64(info, "kCTIndicatorsSignalStrengthMaxDisplayValue", 4);
  xpc_dictionary_set_int64(info, "kCTIndicatorsRawSignalStrength", s->dbm);
  xpc_dictionary_set_value(ev, "kCTEventInfo", info);
  return ev;
}

static void broadcast_raw_signal_update(const struct Value* v) {
  if (!v || !g_raw_xpc_queue) return;
  struct Value copy = *v;
  dispatch_async(g_raw_xpc_queue, ^{
    if (!g_raw_signal_peers.count) return;
    xpc_object_t ev = make_signal_event(&copy);
    if (!ev) return;
    for (id obj in [g_raw_signal_peers copy]) {
      xpc_connection_send_message((xpc_connection_t)obj, ev);
    }
  });
}

static BOOL read_cellular(struct Value* v) {
  size_t len = sizeof *v;
  return sysctlbyname("net.idroid.cellular", v, &len, NULL, 0) == 0 && len == sizeof *v;
}

static BOOL wait_cellular(uint32_t seen_gen, int32_t timeout_ms, struct Value* v) {
  memset(v, 0, sizeof *v);
  uint32_t req[2] = {seen_gen, (uint32_t)timeout_ms};
  size_t len = sizeof *v;
  if (sysctlbyname("net.idroid.cellular.wait", v, &len, req, sizeof req) != 0) return NO;
  if (len != sizeof *v || v->generation == 0) {
    errno = ENOTSUP;
    return NO;
  }
  return YES;
}

static BOOL snapshot_state(struct Value* out) {
  pthread_mutex_lock(&g_state_mu);
  BOOL ok = g_has_state;
  if (ok) *out = g_state;
  pthread_mutex_unlock(&g_state_mu);
  return ok;
}

static NSString* carrier_of(const struct SimSlot* s) {
  uint8_t n = s->carrier_len;
  if (n == 0 || n >= sizeof(s->carrier)) return @"";
  return [[NSString alloc] initWithBytes:s->carrier length:n encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString* rat_of(uint8_t tech) {
  switch (tech) {
    case kTech5G: return g_rat_nr;
    case kTech4G: return g_rat_lte;
    case kTech3G: return g_rat_3g;
    case kTech2G: return g_rat_2g;
    default: return @"";
  }
}

static NSString* sim_status_of(const struct SimSlot* s) {
  if (!s->present) return g_sim_absent;
  return s->sim_state == kSimReady ? g_sim_ready : (s->sim_state == kSimLocked ? g_sim_locked : g_sim_not_ready);
}

static NSString* reg_status_of(const struct SimSlot* s, const struct Report* r) {
  return !slot_in_service(s, r) ? g_reg_none : (s->roaming ? g_reg_roam : g_reg_home);
}

static NSError* unsupported_error(SEL sel) {
  return [NSError errorWithDomain:NSPOSIXErrorDomain
                             code:ENOTSUP
                         userInfo:@{NSLocalizedDescriptionKey:
                             [NSString stringWithFormat:@"idroid-cellular: unsupported selector %@",
                                                        NSStringFromSelector(sel)]}];
}

static void safe_kvc(id obj, id value, NSString* key) {
  if (!obj || !value || !key) return;
  @try { [obj setValue:value forKey:key]; } @catch (NSException* e) { (void)e; }
}

static id make_context(int slot_idx, const struct SimSlot* s, const struct Report* r) {
  Class cls = NSClassFromString(@"CTXPCServiceSubscriptionContext");
  if (!cls) return nil;
  NSInteger slotID = (slot_idx == 0) ? 1 : 2;
  SEL initSel = NSSelectorFromString(@"initWithSlot:");
  id ctx = [cls instancesRespondToSelector:initSel]
               ? ((id (*)(id, SEL, NSInteger))objc_msgSend)([cls alloc], initSel, slotID)
               : [[cls alloc] init];
  if (!ctx) return nil;
  NSString* carrier = carrier_of(s);
  safe_kvc(ctx, @(slotID), @"slotID");
  safe_kvc(ctx, carrier.length ? carrier : [NSString stringWithFormat:@"SIM %d", slot_idx + 1], @"label");
  safe_kvc(ctx, [NSString stringWithFormat:@"idroid-slot-%d", slot_idx], @"labelID");
  safe_kvc(ctx, @(r->default_data_slot == slot_idx), @"userDataPreferred");
  safe_kvc(ctx, @(r->default_voice_slot == slot_idx), @"userDefaultVoice");
  safe_kvc(ctx, @(s->present == 0), @"isSimHidden");
  safe_kvc(ctx, @(s->present != 0), @"isSimPresent");
  return ctx;
}

static NSInteger slot_index_from_context(id ctx) {
  if (!ctx) return 0;
  @try {
    id v = [ctx valueForKey:@"slotID"];
    if ([v respondsToSelector:@selector(integerValue)] && [v integerValue] == 2) return 1;
  } @catch (NSException* e) { (void)e; }
  return 0;
}

static NSInteger slot_from_request(id req, const struct Report* r) {
  if (req) {
    @try {
      id ctx = [req valueForKey:@"context"];
      if (ctx) return slot_index_from_context(ctx);
    } @catch (NSException* e) { (void)e; }
  }
  return default_slot_index(r);
}

static id make_response(NSString* clsName, NSString* selName, id arg) {
  if (!arg) return nil;
  Class cls = NSClassFromString(clsName);
  SEL sel = NSSelectorFromString(selName);
  if (!cls || ![cls instancesRespondToSelector:sel]) return nil;
  return ((id (*)(id, SEL, id))objc_msgSend)([cls alloc], sel, arg);
}

static id make_contexts_object(const struct Report* r, BOOL infoMode) {
  Class cls = NSClassFromString(infoMode ? @"CTXPCServiceSubscriptionInfo" : @"CTXPCContexts");
  if (!cls) return nil;
  id obj = [[cls alloc] init];
  NSMutableArray* all = [NSMutableArray array];
  NSMutableArray* inUse = infoMode ? [NSMutableArray array] : nil;
  id dataCtx = nil, voiceCtx = nil;
  for (int i = 0; i < 2; i++) {
    if (!r->slots[i].present) continue;
    id ctx = make_context(i, &r->slots[i], r);
    if (!ctx) continue;
    [all addObject:ctx];
    if (inUse && r->slots[i].sim_state == kSimReady) [inUse addObject:ctx];
    if (r->default_data_slot == i) dataCtx = ctx;
    if (r->default_voice_slot == i) voiceCtx = ctx;
  }
  safe_kvc(obj, all, @"subscriptions");
  if (infoMode) {
    safe_kvc(obj, inUse, @"subscriptionsInUse");
    safe_kvc(obj, all, @"subscriptionsValid");
  } else {
    safe_kvc(obj, dataCtx, @"dataPreferred");
    safe_kvc(obj, voiceCtx, @"voicePreferred");
  }
  return obj;
}

static id make_signal_strength(const struct SimSlot* s, const struct Report* r) {
  Class cls = NSClassFromString(@"CTSignalStrengthInfo");
  if (!cls) return nil;
  id obj = [[cls alloc] init];
  int bars = slot_in_service(s, r) ? (int)s->signal_level : 0;
  bars = bars < 0 ? 0 : (bars > 4 ? 4 : bars);
  safe_kvc(obj, @(bars), @"bars");
  safe_kvc(obj, @(bars), @"displayBars");
  safe_kvc(obj, @(4), @"maxDisplayBars");
  return obj;
}

static id make_display_status(const struct SimSlot* s, const struct Report* r) {
  Class cls = NSClassFromString(@"CTRegistrationDisplayStatus");
  if (!cls) return nil;
  id obj = [[cls alloc] init];
  BOOL inService = slot_in_service(s, r);
  safe_kvc(obj, reg_status_of(s, r), @"registrationDisplayStatus");
  safe_kvc(obj, @(s->present && s->sim_state == kSimReady), @"isRegistrationForcedHome");
  safe_kvc(obj, @(inService && !s->roaming), @"isInHomeCountry");
  safe_kvc(obj, @(NO), @"isSatelliteSystem");
  return obj;
}

static id make_data_status(const struct Report* r, const struct SimSlot* s) {
  Class cls = NSClassFromString(@"CTDataStatus");
  if (!cls) return nil;
  id obj = [[cls alloc] init];
  BOOL attached = s->sim_state == kSimReady && slot_in_service(s, r);
  BOOL dataOn = (r->flags & kFlagMobileDataEnabled) != 0;
  int ind = 0, rt = 0;
  switch (s->network_tech) {
    case kTech5G: ind = 12; rt = 10; break;
    case kTech4G: ind = 7; rt = 7; break;
    case kTech3G: ind = 4; rt = 3; break;
    case kTech2G: ind = 2; rt = 2; break;
  }
  safe_kvc(obj, @(attached), @"attached");
  safe_kvc(obj, @(attached && !s->roaming), @"inHomeCountry");
  safe_kvc(obj, @(s->roaming != 0), @"roamAllowed");
  safe_kvc(obj, @(s->is_data_sim != 0), @"dataSim");
  safe_kvc(obj, @(attached && dataOn), @"cellularDataPossible");
  safe_kvc(obj, @(attached && dataOn && s->is_data_sim && (r->flags & kFlagCellularActive)),
           @"dataPlanSignalingReductionOverride");
  safe_kvc(obj, @(ind), @"indicator");
  safe_kvc(obj, @(rt), @"radioTechnology");
  safe_kvc(obj, @(0), @"reason");
  return obj;
}

static void notify0(id proxy, NSSet<NSString*>* sels, NSString* name) {
  if (![sels containsObject:name]) return;
  SEL s = NSSelectorFromString(name);
  if ([proxy respondsToSelector:s]) ((void (*)(id, SEL))objc_msgSend)(proxy, s);
}

static void notify1(id proxy, NSSet<NSString*>* sels, NSString* name, id arg) {
  if (!arg || ![sels containsObject:name]) return;
  SEL s = NSSelectorFromString(name);
  if ([proxy respondsToSelector:s]) ((void (*)(id, SEL, id))objc_msgSend)(proxy, s, arg);
}

static void notify2(id proxy, NSSet<NSString*>* sels, NSString* name, id a1, id a2) {
  if (!a1 || !a2 || ![sels containsObject:name]) return;
  SEL s = NSSelectorFromString(name);
  if ([proxy respondsToSelector:s]) ((void (*)(id, SEL, id, id))objc_msgSend)(proxy, s, a1, a2);
}

static Protocol* find_delegate_protocol(void) {
  const char* const kNames[] = {"CoreTelephonyClientDelegateProxyInterface",
                                "CTXPCServiceClientInterface",
                                "CoreTelephonyClientDelegate"};
  for (size_t i = 0; i < 3; i++) {
    Protocol* p = NSProtocolFromString([NSString stringWithUTF8String:kNames[i]]);
    if (p) return p;
  }
  return nil;
}

@interface IdroidCellularService : NSObject <NSXPCListenerDelegate>
@end

@implementation IdroidCellularService {
  NSMutableArray<NSXPCConnection*>* _clients;
  NSMapTable<NSXPCConnection*, NSSet<NSString*>*>* _clientSels;
  dispatch_queue_t _queue;
  Protocol* _delegateProto;
}

- (instancetype)init {
  if ((self = [super init])) {
    _clients = [NSMutableArray array];
    _clientSels = [NSMapTable weakToStrongObjectsMapTable];
    _queue = dispatch_queue_create("dev.idroid.cellular.xpc", DISPATCH_QUEUE_SERIAL);
    _delegateProto = find_delegate_protocol();
  }
  return self;
}

- (BOOL)listener:(NSXPCListener*)listener shouldAcceptNewConnection:(NSXPCConnection*)conn {
  (void)listener;
  Protocol* iface = NSProtocolFromString(@"CTXPCServiceInterface");
  if (iface) conn.exportedInterface = [NSXPCInterface interfaceWithProtocol:iface];
  if (_delegateProto) conn.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:_delegateProto];
  conn.exportedObject = self;
  __weak typeof(self) weakSelf = self;
  __weak NSXPCConnection* weakConn = conn;
  conn.invalidationHandler = ^{
    typeof(self) ss = weakSelf;
    NSXPCConnection* sc = weakConn;
    if (!ss || !sc) return;
    dispatch_async(ss->_queue, ^{
      [ss->_clients removeObject:sc];
      [ss->_clientSels removeObjectForKey:sc];
    });
  };
  dispatch_async(_queue, ^{ [self->_clients addObject:conn]; });
  [conn resume];
  return YES;
}

- (void)pushStateToConnection:(NSXPCConnection*)conn selectors:(NSSet<NSString*>*)sels {
  struct Value v;
  if (!conn || !_delegateProto || !snapshot_state(&v)) return;
  id proxy = [conn remoteObjectProxyWithErrorHandler:^(NSError* err) { (void)err; }];
  if (!proxy) return;
  notify0(proxy, sels, @"activeSubscriptionsDidChange");
  notify0(proxy, sels, @"subscriptionInfoDidChange");
  notify0(proxy, sels, @"dualSimCapabilityDidChange");
  for (int i = 0; i < 2; i++) {
    const struct SimSlot* slot = &v.report.slots[i];
    id ctx = slot->present ? make_context(i, slot, &v.report) : nil;
    if (!ctx) continue;
    notify2(proxy, sels, @"simStatusDidChange:status:", ctx, sim_status_of(slot));
    notify1(proxy, sels, @"servingNetworkChanged:", ctx);
    notify2(proxy, sels, @"operatorNameChanged:name:", ctx, carrier_of(slot));
    notify2(proxy, sels, @"signalStrengthChanged:info:", ctx, make_signal_strength(slot, &v.report));
    notify2(proxy, sels, @"displayStatusChanged:status:", ctx, make_display_status(slot, &v.report));
    notify2(proxy, sels, @"dataStatus:dataStatusInfo:", ctx, make_data_status(&v.report, slot));
    if (v.report.default_data_slot == i) {
      notify1(proxy, sels, @"currentDataSimChanged:", ctx);
      notify1(proxy, sels, @"preferredDataSimChanged:", ctx);
    }
  }
}

- (void)broadcastStateChange {
  dispatch_async(_queue, ^{
    for (NSXPCConnection* conn in [self->_clients copy]) {
      NSSet<NSString*>* sels = [self->_clientSels objectForKey:conn];
      if (sels.count) [self pushStateToConnection:conn selectors:sels];
    }
  });
}

// --- Read-only CoreTelephony handlers ---

- (void)getSubscriptionInfo:(void (^)(id, NSError*))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil]);
    return;
  }
  if (completion) completion(make_contexts_object(&v.report, YES), nil);
}

- (void)getActiveContexts:(void (^)(id, NSError*))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil]);
    return;
  }
  if (completion) completion(make_contexts_object(&v.report, NO), nil);
}

- (void)getCurrentDataSubscriptionContext:(void (^)(id, NSError*))completion {
  struct Value v;
  int slot = snapshot_state(&v) ? v.report.default_data_slot : -1;
  if (completion) completion((slot >= 0 && slot < 2) ? make_context(slot, &v.report.slots[slot], &v.report) : nil, nil);
}

- (void)getPreferredDataSubscriptionContext:(void (^)(id, NSError*))completion {
  [self getCurrentDataSubscriptionContext:completion];
}

- (void)getUserDefaultVoiceSubscriptionContext:(void (^)(id, NSError*))completion {
  struct Value v;
  int slot = snapshot_state(&v) ? v.report.default_voice_slot : -1;
  if (completion) completion((slot >= 0 && slot < 2) ? make_context(slot, &v.report.slots[slot], &v.report) : nil, nil);
}

- (void)getSIMStatus:(id)ctx completion:(void (^)(NSString*, NSError*))completion {
  struct Value v;
  if (completion) completion(snapshot_state(&v) ? sim_status_of(&v.report.slots[slot_index_from_context(ctx)]) : g_sim_not_ready, nil);
}

- (void)getSignalStrengthInfo:(id)ctx completion:(void (^)(id, NSError*))completion {
  struct Value v;
  if (completion) completion(snapshot_state(&v) ? make_signal_strength(&v.report.slots[slot_index_from_context(ctx)], &v.report) : nil, nil);
}

- (void)getDataStatus:(id)ctx completion:(void (^)(id, NSError*))completion {
  struct Value v;
  if (completion) completion(snapshot_state(&v) ? make_data_status(&v.report, &v.report.slots[slot_index_from_context(ctx)]) : nil, nil);
}

- (void)copyOperatorName:(id)ctx completion:(void (^)(NSString*, NSError*))completion {
  struct Value v;
  if (completion) completion(snapshot_state(&v) ? carrier_of(&v.report.slots[slot_index_from_context(ctx)]) : @"", nil);
}

- (void)copyRadioAccessTechnology:(id)ctx completion:(void (^)(NSString*, NSError*))completion {
  struct Value v;
  if (completion) completion(snapshot_state(&v) ? rat_of(v.report.slots[slot_index_from_context(ctx)].network_tech) : @"", nil);
}

- (void)registerForNotifications:(id)req completion:(void (^)(NSError*))completion {
  NSMutableSet<NSString*>* selSet = [NSMutableSet set];
  if ([req isKindOfClass:[NSArray class]]) {
    for (id item in (NSArray*)req) {
      NSString* str = [item description];
      if (str.length) [selSet addObject:str];
    }
  }
  if (completion) completion(nil);
  NSXPCConnection* conn = [NSXPCConnection currentConnection];
  if (conn && selSet.count) {
    dispatch_async(_queue, ^{
      NSSet<NSString*>* prev = [self->_clientSels objectForKey:conn];
      [self->_clientSels setObject:(prev ? [prev setByAddingObjectsFromSet:selSet] : selSet) forKey:conn];
      [self pushStateToConnection:conn selectors:selSet];
    });
  }
}

- (void)sendRequest:(id)req completionHandler:(void (^)(id, NSError*))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil]);
    return;
  }
  NSString* cls = req ? NSStringFromClass([req class]) : @"";
  NSInteger idx = slot_from_request(req, &v.report);
  const struct SimSlot* s = &v.report.slots[(idx == 1) ? 1 : 0];
  id resp = nil;
  if ([cls isEqualToString:@"CTXPCGetDefaultVoiceRequest"]) {
    int vs = v.report.default_voice_slot;
    id ctx = (vs >= 0 && vs < 2 && v.report.slots[vs].present) ? make_context(vs, &v.report.slots[vs], &v.report) : nil;
    if (completion) completion(ctx ? make_response(@"CTXPCGetDefaultVoiceResponse", @"initWithContext:", ctx) : nil, nil);
    return;
  }
  if ([cls isEqualToString:@"CTXPCGetSignalStrengthInfoRequest"]) {
    resp = make_response(@"CTXPCGetSignalStrengthInfoResponse", @"initWithSignalStrengthInfo:", make_signal_strength(s, &v.report));
  } else if ([cls isEqualToString:@"CTXPCGetOperatorNameRequest"]) {
    resp = make_response(@"CTXPCGetOperatorNameResponse", @"initWithOperatorName:", carrier_of(s));
  } else if ([cls isEqualToString:@"CTXPCGetRegistrationStatusRequest"]) {
    resp = make_response(@"CTXPCGetRegistrationStatusResponse", @"initWithStatus:", reg_status_of(s, &v.report));
  } else if ([cls isEqualToString:@"CTXPCGetRadioAccessTechnologyRequest"]) {
    resp = make_response(@"CTXPCGetRadioAccessTechnologyResponse", @"initWithRAT:", rat_of(s->network_tech));
  } else if ([cls isEqualToString:@"CTXPCSimStatusRequest"]) {
    resp = make_response(@"CTXPCSimCommonResultResponse", @"initWithResult:", sim_status_of(s));
  } else if ([cls isEqualToString:@"CTXPCShortLabelRequest"]) {
    NSString* c = carrier_of(s);
    resp = make_response(@"CTXPCSimCommonResultResponse", @"initWithResult:", c.length ? [c substringToIndex:1] : @"");
  }
  if (completion) completion(resp, resp ? nil : unsupported_error(_cmd));
}

- (void)isUnconditionalCallForwardingActive:(id)c completion:(void (^)(BOOL, NSError*))cb { (void)c; if (cb) cb(NO, nil); }
- (void)smartDataMode:(id)c completion:(void (^)(BOOL, NSError*))cb { (void)c; if (cb) cb(NO, nil); }
- (void)isHighDataModeSupported:(id)c completion:(void (^)(BOOL, NSError*))cb { (void)c; if (cb) cb(NO, nil); }
- (void)isLowDataModeSupported:(id)c completion:(void (^)(BOOL, NSError*))cb { (void)c; if (cb) cb(NO, nil); }
- (void)context:(id)c canSetCapability:(id)cap completion:(void (^)(BOOL, NSError*))cb { (void)c; (void)cap; if (cb) cb(NO, nil); }
- (void)context:(id)c getCapability:(id)cap completion:(void (^)(BOOL, id, NSError*))cb { (void)c; (void)cap; if (cb) cb(NO, nil, nil); }
- (void)getPrivateNetworkSimInfoForContext:(id)c completion:(void (^)(id, NSError*))cb { (void)c; if (cb) cb(nil, nil); }
- (void)getPrivateNetworkCapabilitiesForContext:(id)c completion:(void (^)(id, NSError*))cb { (void)c; if (cb) cb(nil, nil); }
- (void)getCallCapabilities:(id)c completion:(void (^)(id, NSError*))cb { (void)c; if (cb) cb(nil, nil); }
- (void)getStewieSupport:(void (^)(id, NSError*))cb { if (cb) cb(nil, unsupported_error(_cmd)); }

- (void)getCellularDataIsEnabled:(void (^)(BOOL, NSError*))cb {
  struct Value v;
  if (cb) cb(snapshot_state(&v) && (v.report.flags & kFlagMobileDataEnabled) != 0, nil);
}

- (void)getDualSimCapability:(void (^)(NSInteger, NSError*))cb {
  struct Value v;
  NSInteger cap = snapshot_state(&v) ? MIN(2, (NSInteger)v.report.active_sim_count) : 0;
  if (cb) cb(cap < 0 ? 0 : cap, nil);
}

- (void)setAssertionForConnectionType:(int)type enable:(BOOL)enable completion:(void (^)(NSError*))cb {
  (void)type; (void)enable;
  if (cb) cb(unsupported_error(_cmd));
}

- (void)setPacketContextActiveByServiceType:(id)s connectionType:(id)t active:(id)a completion:(void (^)(id, NSError*))cb {
  (void)s; (void)t; (void)a;
  if (cb) cb(nil, unsupported_error(_cmd));
}

static NSMethodSignature* protocol_signature_for_selector(SEL sel) {
  static Protocol* s_protos[3];
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    s_protos[0] = objc_getProtocol("CTXPCServiceInterface");
    s_protos[1] = objc_getProtocol("CoreTelephonyClientInterface");
    s_protos[2] = objc_getProtocol("CTXPCServiceBaseInterface");
  });
  for (size_t i = 0; i < 3; i++) {
    if (!s_protos[i]) continue;
    struct objc_method_description md = protocol_getMethodDescription(s_protos[i], sel, YES, YES);
    if (!md.types) md = protocol_getMethodDescription(s_protos[i], sel, NO, YES);
    if (md.types) return [NSMethodSignature signatureWithObjCTypes:md.types];
  }
  return nil;
}

- (NSMethodSignature*)methodSignatureForSelector:(SEL)sel {
  NSMethodSignature* sig = [super methodSignatureForSelector:sel];
  if (sig) return sig;
  sig = protocol_signature_for_selector(sel);
  if (sig) return sig;
  NSString* name = NSStringFromSelector(sel);
  NSMutableString* types = [NSMutableString stringWithString:@"v@:"];
  for (NSUInteger i = 0; i < name.length; i++) {
    if ([name characterAtIndex:i] == ':') [types appendString:@"@"];
  }
  return [NSMethodSignature signatureWithObjCTypes:types.UTF8String];
}

- (void)forwardInvocation:(NSInvocation*)inv {
  NSMethodSignature* ps = protocol_signature_for_selector(inv.selector);
  if (ps && ps.numberOfArguments >= 3) {
    const char* last = [ps getArgumentTypeAtIndex:ps.numberOfArguments - 1];
    if (!(last && last[0] == '@' && last[1] == '?')) return;  // verified one-way selector
  }
  // Never guess Block ABI / NSError* positions; invalidate cleanly instead.
  NSXPCConnection* conn = [NSXPCConnection currentConnection];
  if (conn) [conn invalidate];
}

@end

static void reader_loop(IdroidCellularService* service) {
  uint32_t seen_gen = 0;
  for (;;) {
    struct Value v;
    if (!wait_cellular(seen_gen, 60000, &v)) {
      if (errno == ENOENT || errno == EPERM) _exit(0);
      if (errno == ENOTSUP) {
        if (!read_cellular(&v)) {
          if (errno == ENOENT || errno == EPERM) _exit(0);
          sleep(2);
          continue;
        }
        sleep(1);
      } else {
        if (errno != EAGAIN && errno != EINTR) sleep(1);
        continue;
      }
    }
    if (v.generation == seen_gen) continue;
    seen_gen = v.generation;
    pthread_mutex_lock(&g_state_mu);
    g_state = v;
    g_has_state = YES;
    pthread_mutex_unlock(&g_state_mu);
    [service broadcastStateChange];
    broadcast_raw_signal_update(&v);
  }
}

static void start_raw_xpc_listener(void) {
  dispatch_queue_t q = dispatch_queue_create("dev.idroid.cellular.rawxpc", DISPATCH_QUEUE_SERIAL);
  g_raw_xpc_queue = q;
  g_raw_signal_peers = [NSMutableArray array];
  xpc_connection_t listener = idroid_mach_listener(kRawXpcServiceName, q, XPC_CONNECTION_MACH_SERVICE_LISTENER);
  if (!listener) return;
  xpc_connection_set_event_handler(listener, ^(xpc_object_t event) {
    if (xpc_get_type(event) != XPC_TYPE_CONNECTION) return;
    xpc_connection_t peer = (xpc_connection_t)event;
    xpc_connection_set_target_queue(peer, q);
    xpc_connection_set_event_handler(peer, ^(xpc_object_t msg) {
      if (xpc_get_type(msg) == XPC_TYPE_ERROR) {
        [g_raw_signal_peers removeObject:peer];
        return;
      }
      if (xpc_get_type(msg) != XPC_TYPE_DICTIONARY) return;
      xpc_object_t reply = xpc_dictionary_create_reply(msg);
      struct Value v;
      BOOL have = snapshot_state(&v);
      const char* req = xpc_dictionary_get_string(msg, "kRequest");
      if (req && strcmp(req, "kRegisterNotification") == 0) {
        const char* evName = xpc_dictionary_get_string(msg, "kEvent");
        if (evName && strcmp(evName, "kCTEventIndicatorSignalStrength") == 0) {
          if (![g_raw_signal_peers containsObject:peer]) [g_raw_signal_peers addObject:peer];
          if (have) {
            xpc_object_t ev = make_signal_event(&v);
            if (ev) xpc_connection_send_message(peer, ev);
          }
        }
        if (reply) xpc_connection_send_message(peer, reply);
        return;
      }
      if (!reply) return;
      if (have && req) {
        const struct SimSlot* s = &v.report.slots[default_slot_index(&v.report)];
        BOOL airplane = (v.report.flags & kFlagAirplaneMode) != 0;
        BOOL inService = slot_in_service(s, &v.report);
        BOOL dataOn = (v.report.flags & kFlagMobileDataEnabled) != 0;
        if (strcmp(req, "kRegistrationGetProperty") == 0) {
          if (xpc_dictionary_get_value(msg, "kRegistrationStatus"))
            xpc_dictionary_set_string(reply, "kRegistrationStatus", reg_status_of(s, &v.report).UTF8String);
          if (xpc_dictionary_get_value(msg, "kRegistrationOperatorName"))
            xpc_dictionary_set_string(reply, "kRegistrationOperatorName", carrier_of(s).UTF8String);
          if (xpc_dictionary_get_value(msg, "kRegistrationIsDataAttached"))
            xpc_dictionary_set_bool(reply, "kRegistrationIsDataAttached", inService && dataOn);
          if (xpc_dictionary_get_value(msg, "kRegistrationIsInHomeCountry"))
            xpc_dictionary_set_bool(reply, "kRegistrationIsInHomeCountry", s->present && !s->roaming);
          if (xpc_dictionary_get_value(msg, "kRegistrationEmergencyCallBackMode"))
            xpc_dictionary_set_bool(reply, "kRegistrationEmergencyCallBackMode", false);
        } else if (strcmp(req, "kPacketGetProperty") == 0) {
          if (xpc_dictionary_get_value(msg, "kCellularDataEnabled"))
            xpc_dictionary_set_bool(reply, "kCellularDataEnabled", dataOn);
          if (xpc_dictionary_get_value(msg, "kCellularDataCapable"))
            xpc_dictionary_set_bool(reply, "kCellularDataCapable", v.report.active_sim_count > 0);
          if (xpc_dictionary_get_value(msg, "kAirplaneMode"))
            xpc_dictionary_set_bool(reply, "kAirplaneMode", airplane);
        } else if (strcmp(req, "kSubscriberGetSimState") == 0) {
          xpc_dictionary_set_string(reply, "kSubscriberGetSimState", sim_status_of(s).UTF8String);
        } else if (strcmp(req, "kRegistrationProviderName") == 0) {
          xpc_dictionary_set_string(reply, "kRegistrationProviderName", carrier_of(s).UTF8String);
        } else if (strcmp(req, "kGetDataStatus") == 0) {
          xpc_dictionary_set_bool(reply, "kPacketContextAttached", inService && dataOn);
          xpc_dictionary_set_bool(reply, "kPacketContextRoamAllowed", s->roaming != 0);
        }
      }
      xpc_connection_send_message(peer, reply);
    });
    xpc_connection_resume(peer);
  });
  xpc_connection_resume(listener);
}

int main(void) {
  @autoreleasepool {
    signal(SIGPIPE, SIG_IGN);
    struct Value initial;
    if (read_cellular(&initial) && initial.generation > 0) {
      pthread_mutex_lock(&g_state_mu);
      g_state = initial;
      g_has_state = YES;
      pthread_mutex_unlock(&g_state_mu);
    }
    load_ct_constants(dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_NOW));
    IdroidCellularService* service = [[IdroidCellularService alloc] init];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{ reader_loop(service); });
    start_raw_xpc_listener();
    NSXPCListener* listener = ((NSXPCListener * (*)(id, SEL, NSString*))objc_msgSend)(
        [NSXPCListener alloc], NSSelectorFromString(@"initWithMachServiceName:"), kCellularServiceName);
    listener.delegate = service;
    [listener resume];
    [[NSRunLoop mainRunLoop] run];
  }
  return 0;
}
