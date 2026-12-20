// SPDX-License-Identifier: GPL-3.0-or-later

// Read-only Dual-SIM cellular compatibility daemon for iOS guest.
//
// The Android app reads SubscriptionManager / TelephonyManager / TelephonyCallback
// (app/src/dev/idroid/panel/CellularLink.java) and sends a validated 188-byte 'IDCL'
// record to ikernel over battery.sock (kernel/cellular.h). This daemon blocks in
// ikernel on sysctl("net.idroid.cellular.wait") at 0% idle CPU and exposes strictly
// read-only endpoints on com.apple.commcenter.coretelephony.xpc (NSXPC) and
// com.apple.commcenter.xpc (raw XPC) backed by that real host state.
//
// Privacy & security boundary:
//   - No fake overlays, no fabricated SIM credentials, no baseband hardware spoofing.
//   - No IMSI, ICCID, IMEI, MSISDN/phone number, or cell location IDs exist anywhere
//     in the wire protocol or in this daemon.
//   - Calling, emergency calling, SMS, Personal Hotspot, satellite, and write/control
//     selectors return explicit unsupported errors (ENOTSUP) or NO/nil.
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

static const uint32_t kFlagAirplaneMode = 1u << 1;
static const uint32_t kFlagMobileDataEnabled = 1u << 2;
static const uint32_t kFlagCellularActive = 1u << 3;

static const uint8_t kSimReady = 2;
static const uint8_t kSimLocked = 3;
static const uint8_t kTech2G = 1;
static const uint8_t kTech3G = 2;
static const uint8_t kTech4G = 3;
static const uint8_t kTech5G = 4;
static const uint8_t kServiceInService = 0;

// Must match kernel/cellular.h wire layout exactly.
struct __attribute__((packed)) SimSlot {
  uint8_t present;
  uint8_t sim_state;
  uint8_t signal_level;
  uint8_t network_tech;
  uint8_t service_state;
  uint8_t roaming;
  uint8_t is_data_sim;
  uint8_t reserved;
  int32_t dbm;
  uint8_t carrier_len;
  uint8_t pad[3];
  char carrier[64];
};
_Static_assert(sizeof(struct SimSlot) == 80, "SimSlot layout");

struct __attribute__((packed)) Report {
  uint32_t version;
  uint32_t flags;
  uint32_t active_sim_count;
  int32_t default_data_slot;
  int32_t default_voice_slot;
  uint32_t reserved;
  struct SimSlot slots[2];
};
_Static_assert(sizeof(struct Report) == 184, "Report layout");

struct __attribute__((packed)) Value {
  uint32_t generation;
  uint32_t zero;
  struct Report report;
};
_Static_assert(sizeof(struct Value) == 192, "net.idroid.cellular layout");

static pthread_mutex_t g_state_mu = PTHREAD_MUTEX_INITIALIZER;
static struct Value g_state;
static BOOL g_has_state = NO;
static dispatch_queue_t g_raw_xpc_queue = nil;
static NSMutableArray* g_raw_signal_peers = nil;

static xpc_object_t make_signal_event(const struct Value* v) {
  if (!v) return NULL;
  int ds = v->report.default_data_slot;
  if (ds < 0 || ds >= 2 || !v->report.slots[ds].present) {
    ds = v->report.slots[0].present ? 0 : (v->report.slots[1].present ? 1 : 0);
  }
  const struct SimSlot* s = &v->report.slots[ds];
  BOOL airplane = (v->report.flags & kFlagAirplaneMode) != 0;
  BOOL inService = s->present && s->service_state == kServiceInService && !airplane;
  int bars = inService ? (int)s->signal_level : 0;

  // Private CoreTelephony raw indicator dictionary keys observed in iOS 27.2.1
  // SpringBoard / ControlCenterUI (see docs/cellular-architecture.md).
  xpc_object_t ev = xpc_dictionary_create(NULL, NULL, 0);
  xpc_dictionary_set_string(ev, "kEvent", "kCTEventIndicatorSignalStrength");
  xpc_object_t info = xpc_dictionary_create(NULL, NULL, 0);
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
    if (!g_raw_signal_peers || g_raw_signal_peers.count == 0) return;
    xpc_object_t ev = make_signal_event(&copy);
    if (!ev) return;
    for (id obj in [g_raw_signal_peers copy]) {
      xpc_connection_t peer = (xpc_connection_t)obj;
      xpc_connection_send_message(peer, ev);
    }
  });
}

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
  if (ct) {
    CFStringRef* p = (CFStringRef*)dlsym(ct, sym);
    if (p && *p) return (__bridge NSString*)(*p);
  }
  return fallback;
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
  if (s->sim_state == kSimReady) return g_sim_ready;
  if (s->sim_state == kSimLocked) return g_sim_locked;
  return g_sim_not_ready;
}

static NSError* unsupported_error(SEL sel) {
  return [NSError errorWithDomain:NSPOSIXErrorDomain
                             code:ENOTSUP
                         userInfo:@{
                           NSLocalizedDescriptionKey:
                               [NSString stringWithFormat:@"idroid-cellular: unsupported selector %@",
                                                          NSStringFromSelector(sel)]
                         }];
}

static void safe_kvc(id obj, id value, NSString* key) {
  if (!obj || !value || !key) return;
  @try {
    [obj setValue:value forKey:key];
  } @catch (NSException* e) {
    (void)e;
  }
}

static id make_context(int slot_idx, const struct SimSlot* s, const struct Report* r) {
  Class cls = NSClassFromString(@"CTXPCServiceSubscriptionContext");
  if (!cls) return nil;
  id ctx = nil;
  SEL initSel = NSSelectorFromString(@"initWithSlot:");
  if ([cls instancesRespondToSelector:initSel]) {
    NSInteger slotID = (slot_idx == 0) ? 1 : 2;
    id raw = [cls alloc];
    ctx = ((id (*)(id, SEL, NSInteger))objc_msgSend)(raw, initSel, slotID);
  }
  if (!ctx) ctx = [[cls alloc] init];
  if (!ctx) return nil;

  NSString* carrier = carrier_of(s);
  NSString* label = carrier.length ? carrier : [NSString stringWithFormat:@"SIM %d", slot_idx + 1];
  safe_kvc(ctx, @((slot_idx == 0) ? 1 : 2), @"slotID");
  safe_kvc(ctx, label, @"label");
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
    if ([v respondsToSelector:@selector(integerValue)]) {
      NSInteger sid = [v integerValue];
      if (sid == 2) return 1;
      if (sid == 1) return 0;
    }
  } @catch (NSException* e) {
    (void)e;
  }
  return 0;
}

static NSInteger slot_from_request(id req, const struct Report* r) {
  if (req) {
    @try {
      id ctx = [req valueForKey:@"context"];
      if (ctx) return slot_index_from_context(ctx);
    } @catch (NSException* e) {
      (void)e;
    }
  }
  return (r->default_data_slot == 1) ? 1 : 0;
}

static id make_response(NSString* respClsName, NSString* initSelName, id arg) {
  if (!arg) return nil;
  Class respCls = NSClassFromString(respClsName);
  if (!respCls) return nil;
  SEL sel = NSSelectorFromString(initSelName);
  if (![respCls instancesRespondToSelector:sel]) return nil;
  id raw = [respCls alloc];
  return ((id (*)(id, SEL, id))objc_msgSend)(raw, sel, arg);
}

static id make_subscription_info(const struct Report* r) {
  Class infoCls = NSClassFromString(@"CTXPCServiceSubscriptionInfo");
  if (!infoCls) return nil;
  id info = [[infoCls alloc] init];
  NSMutableArray* all = [NSMutableArray array];
  NSMutableArray* inUse = [NSMutableArray array];
  for (int i = 0; i < 2; i++) {
    if (!r->slots[i].present) continue;
    id ctx = make_context(i, &r->slots[i], r);
    if (!ctx) continue;
    [all addObject:ctx];
    if (r->slots[i].sim_state == kSimReady) [inUse addObject:ctx];
  }
  safe_kvc(info, all, @"subscriptions");
  safe_kvc(info, inUse, @"subscriptionsInUse");
  safe_kvc(info, all, @"subscriptionsValid");
  return info;
}

static id make_active_contexts(const struct Report* r) {
  Class cls = NSClassFromString(@"CTXPCContexts");
  if (!cls) return nil;
  id obj = [[cls alloc] init];
  NSMutableArray* subs = [NSMutableArray array];
  id dataCtx = nil;
  id voiceCtx = nil;
  for (int i = 0; i < 2; i++) {
    if (!r->slots[i].present) continue;
    id ctx = make_context(i, &r->slots[i], r);
    if (!ctx) continue;
    [subs addObject:ctx];
    if (r->default_data_slot == i) dataCtx = ctx;
    if (r->default_voice_slot == i) voiceCtx = ctx;
  }
  safe_kvc(obj, subs, @"subscriptions");
  if (dataCtx) safe_kvc(obj, dataCtx, @"dataPreferred");
  if (voiceCtx) safe_kvc(obj, voiceCtx, @"voicePreferred");
  return obj;
}

static id make_signal_strength(const struct SimSlot* s) {
  Class cls = NSClassFromString(@"CTSignalStrengthInfo");
  if (!cls) return nil;
  id obj = [[cls alloc] init];
  int bars = (s->present && s->service_state == kServiceInService) ? (int)s->signal_level : 0;
  if (bars < 0) bars = 0;
  if (bars > 4) bars = 4;
  safe_kvc(obj, @(bars), @"bars");
  safe_kvc(obj, @(bars), @"displayBars");
  safe_kvc(obj, @(4), @"maxDisplayBars");
  return obj;
}

static id make_display_status(const struct SimSlot* s, const struct Report* r) {
  Class cls = NSClassFromString(@"CTRegistrationDisplayStatus");
  if (!cls) return nil;
  id obj = [[cls alloc] init];
  BOOL airplane = (r->flags & kFlagAirplaneMode) != 0;
  BOOL inService = s->present && s->service_state == kServiceInService && !airplane;
  NSString* status = !inService ? g_reg_none : s->roaming ? g_reg_roam : g_reg_home;
  safe_kvc(obj, status, @"registrationDisplayStatus");
  safe_kvc(obj, @(s->present && s->sim_state == kSimReady), @"isRegistrationForcedHome");
  safe_kvc(obj, @(inService && !s->roaming), @"isInHomeCountry");
  safe_kvc(obj, @(NO), @"isSatelliteSystem");
  return obj;
}

static id make_data_status(const struct Report* r, const struct SimSlot* s) {
  Class cls = NSClassFromString(@"CTDataStatus");
  if (!cls) return nil;
  id obj = [[cls alloc] init];
  BOOL attached = s->present && s->sim_state == kSimReady && s->service_state == kServiceInService &&
                  !(r->flags & kFlagAirplaneMode);
  BOOL dataOn = (r->flags & kFlagMobileDataEnabled) != 0;
  BOOL active = attached && dataOn && s->is_data_sim && (r->flags & kFlagCellularActive);
  safe_kvc(obj, @(attached), @"attached");
  safe_kvc(obj, @(attached && !s->roaming), @"inHomeCountry");
  safe_kvc(obj, @(s->roaming != 0), @"roamAllowed");
  safe_kvc(obj, @(s->is_data_sim != 0), @"dataSim");
  safe_kvc(obj, @(attached && dataOn), @"cellularDataPossible");
  safe_kvc(obj, @(active), @"dataPlanSignalingReductionOverride");
  int indicator = 0;
  int radioTech = 0;
  switch (s->network_tech) {
    case kTech5G: indicator = 12; radioTech = 10; break;  // NR
    case kTech4G: indicator = 7; radioTech = 7; break;    // LTE
    case kTech3G: indicator = 4; radioTech = 3; break;    // 3G
    case kTech2G: indicator = 2; radioTech = 2; break;    // EDGE
    default: indicator = 0; radioTech = 0; break;
  }
  safe_kvc(obj, @(indicator), @"indicator");
  safe_kvc(obj, @(radioTech), @"radioTechnology");
  safe_kvc(obj, @(0), @"reason");
  return obj;
}

static Protocol* find_delegate_protocol(void) {
  static const char* const kCandidates[] = {
      "CoreTelephonyClientDelegateProxyInterface",
      "CTXPCServiceClientInterface",
      "CoreTelephonyClientDelegate",
  };
  for (size_t i = 0; i < sizeof(kCandidates) / sizeof(kCandidates[0]); i++) {
    Protocol* p = NSProtocolFromString([NSString stringWithUTF8String:kCandidates[i]]);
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
  Protocol* ifaceProto = NSProtocolFromString(@"CTXPCServiceInterface");
  if (ifaceProto) conn.exportedInterface = [NSXPCInterface interfaceWithProtocol:ifaceProto];
  if (_delegateProto) conn.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:_delegateProto];
  conn.exportedObject = self;

  __weak typeof(self) weakSelf = self;
  __weak NSXPCConnection* weakConn = conn;
  conn.invalidationHandler = ^{
    typeof(self) strongSelf = weakSelf;
    NSXPCConnection* strongConn = weakConn;
    if (!strongSelf || !strongConn) return;
    dispatch_async(strongSelf->_queue, ^{
      [strongSelf->_clients removeObject:strongConn];
      [strongSelf->_clientSels removeObjectForKey:strongConn];
    });
  };
  dispatch_async(_queue, ^{
    [self->_clients addObject:conn];
  });
  [conn resume];
  return YES;
}

- (void)pushStateToConnection:(NSXPCConnection*)conn selectors:(NSSet<NSString*>*)sels {
  if (!conn || !_delegateProto) return;
  struct Value v;
  if (!snapshot_state(&v)) return;
  id proxy = [conn remoteObjectProxyWithErrorHandler:^(NSError* err) {
    (void)err;
  }];
  if (!proxy) return;

  if ([sels containsObject:@"activeSubscriptionsDidChange"]) {
    SEL s = NSSelectorFromString(@"activeSubscriptionsDidChange");
    if ([proxy respondsToSelector:s]) ((void (*)(id, SEL))objc_msgSend)(proxy, s);
  }
  if ([sels containsObject:@"subscriptionInfoDidChange"]) {
    SEL s = NSSelectorFromString(@"subscriptionInfoDidChange");
    if ([proxy respondsToSelector:s]) ((void (*)(id, SEL))objc_msgSend)(proxy, s);
  }
  if ([sels containsObject:@"dualSimCapabilityDidChange"]) {
    SEL s = NSSelectorFromString(@"dualSimCapabilityDidChange");
    if ([proxy respondsToSelector:s]) ((void (*)(id, SEL))objc_msgSend)(proxy, s);
  }
  for (int i = 0; i < 2; i++) {
    const struct SimSlot* slot = &v.report.slots[i];
    if (!slot->present) continue;
    id ctx = make_context(i, slot, &v.report);
    if (!ctx) continue;
    if ([sels containsObject:@"simStatusDidChange:status:"]) {
      SEL s = NSSelectorFromString(@"simStatusDidChange:status:");
      if ([proxy respondsToSelector:s])
        ((void (*)(id, SEL, id, id))objc_msgSend)(proxy, s, ctx, sim_status_of(slot));
    }
    if ([sels containsObject:@"servingNetworkChanged:"]) {
      SEL s = NSSelectorFromString(@"servingNetworkChanged:");
      if ([proxy respondsToSelector:s])
        ((void (*)(id, SEL, id))objc_msgSend)(proxy, s, ctx);
    }
    if ([sels containsObject:@"operatorNameChanged:name:"]) {
      SEL s = NSSelectorFromString(@"operatorNameChanged:name:");
      if ([proxy respondsToSelector:s])
        ((void (*)(id, SEL, id, id))objc_msgSend)(proxy, s, ctx, carrier_of(slot));
    }
    if ([sels containsObject:@"signalStrengthChanged:info:"]) {
      SEL s = NSSelectorFromString(@"signalStrengthChanged:info:");
      id info = make_signal_strength(slot);
      if (info && [proxy respondsToSelector:s])
        ((void (*)(id, SEL, id, id))objc_msgSend)(proxy, s, ctx, info);
    }
    if ([sels containsObject:@"displayStatusChanged:status:"]) {
      SEL s = NSSelectorFromString(@"displayStatusChanged:status:");
      id ds = make_display_status(slot, &v.report);
      if (ds && [proxy respondsToSelector:s])
        ((void (*)(id, SEL, id, id))objc_msgSend)(proxy, s, ctx, ds);
    }
    if ([sels containsObject:@"dataStatus:dataStatusInfo:"]) {
      SEL s = NSSelectorFromString(@"dataStatus:dataStatusInfo:");
      id ds = make_data_status(&v.report, slot);
      if (ds && [proxy respondsToSelector:s])
        ((void (*)(id, SEL, id, id))objc_msgSend)(proxy, s, ctx, ds);
    }
    if ([sels containsObject:@"currentDataSimChanged:"] && v.report.default_data_slot == i) {
      SEL s = NSSelectorFromString(@"currentDataSimChanged:");
      if ([proxy respondsToSelector:s])
        ((void (*)(id, SEL, id))objc_msgSend)(proxy, s, ctx);
    }
    if ([sels containsObject:@"preferredDataSimChanged:"] && v.report.default_data_slot == i) {
      SEL s = NSSelectorFromString(@"preferredDataSimChanged:");
      if ([proxy respondsToSelector:s])
        ((void (*)(id, SEL, id))objc_msgSend)(proxy, s, ctx);
    }
  }
}

- (void)broadcastStateChange {
  dispatch_async(_queue, ^{
    for (NSXPCConnection* conn in [self->_clients copy]) {
      NSSet<NSString*>* sels = [self->_clientSels objectForKey:conn];
      if (sels && sels.count > 0) [self pushStateToConnection:conn selectors:sels];
    }
  });
}

// --- Read-only CoreTelephony handlers ---

- (void)getSubscriptionInfo:(void (^)(id info, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil]);
    return;
  }
  if (completion) completion(make_subscription_info(&v.report), nil);
}

- (void)getActiveContexts:(void (^)(id contexts, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil]);
    return;
  }
  if (completion) completion(make_active_contexts(&v.report), nil);
}

- (void)getCurrentDataSubscriptionContext:(void (^)(id ctx, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v) || v.report.default_data_slot < 0 || v.report.default_data_slot > 1) {
    if (completion) completion(nil, nil);
    return;
  }
  int slot = v.report.default_data_slot;
  if (completion) completion(make_context(slot, &v.report.slots[slot], &v.report), nil);
}

- (void)getPreferredDataSubscriptionContext:(void (^)(id ctx, NSError* error))completion {
  [self getCurrentDataSubscriptionContext:completion];
}

- (void)getUserDefaultVoiceSubscriptionContext:(void (^)(id ctx, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v) || v.report.default_voice_slot < 0 || v.report.default_voice_slot > 1) {
    if (completion) completion(nil, nil);
    return;
  }
  int slot = v.report.default_voice_slot;
  if (completion) completion(make_context(slot, &v.report.slots[slot], &v.report), nil);
}

- (void)getSIMStatus:(id)ctx completion:(void (^)(NSString* status, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(g_sim_not_ready, nil);
    return;
  }
  NSInteger idx = slot_index_from_context(ctx);
  if (completion) completion(sim_status_of(&v.report.slots[idx]), nil);
}

- (void)getSignalStrengthInfo:(id)ctx completion:(void (^)(id info, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(nil, nil);
    return;
  }
  NSInteger idx = slot_index_from_context(ctx);
  if (completion) completion(make_signal_strength(&v.report.slots[idx]), nil);
}

- (void)getDataStatus:(id)ctx completion:(void (^)(id status, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(nil, nil);
    return;
  }
  NSInteger idx = slot_index_from_context(ctx);
  if (completion) completion(make_data_status(&v.report, &v.report.slots[idx]), nil);
}

- (void)copyOperatorName:(id)ctx completion:(void (^)(NSString* name, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(@"", nil);
    return;
  }
  NSInteger idx = slot_index_from_context(ctx);
  if (completion) completion(carrier_of(&v.report.slots[idx]), nil);
}

- (void)copyRadioAccessTechnology:(id)ctx completion:(void (^)(NSString* rat, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(@"", nil);
    return;
  }
  NSInteger idx = slot_index_from_context(ctx);
  if (completion) completion(rat_of(v.report.slots[idx].network_tech), nil);
}

- (void)registerForNotifications:(id)req completion:(void (^)(NSError* error))completion {
  NSMutableSet<NSString*>* selSet = [NSMutableSet set];
  if ([req isKindOfClass:[NSArray class]]) {
    for (id item in (NSArray*)req) {
      NSString* str = [item description];
      if (str.length) [selSet addObject:str];
    }
  }
  if (completion) completion(nil);
  NSXPCConnection* conn = [NSXPCConnection currentConnection];
  if (conn && selSet.count > 0) {
    dispatch_async(_queue, ^{
      NSSet<NSString*>* prev = [self->_clientSels objectForKey:conn];
      NSSet<NSString*>* merged = prev ? [prev setByAddingObjectsFromSet:selSet] : selSet;
      [self->_clientSels setObject:merged forKey:conn];
      [self pushStateToConnection:conn selectors:selSet];
    });
  }
}

- (void)sendRequest:(id)req completionHandler:(void (^)(id response, NSError* error))completion {
  NSString* clsName = req ? NSStringFromClass([req class]) : @"nil";
  struct Value v;
  BOOL have = snapshot_state(&v);
  NSInteger idx = have ? slot_from_request(req, &v.report) : 0;
  if (idx < 0 || idx > 1) idx = 0;
  if (!have) {
    if (completion) completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil]);
    return;
  }
  const struct SimSlot* s = &v.report.slots[idx];
  BOOL airplane = (v.report.flags & kFlagAirplaneMode) != 0;
  BOOL inService = s->present && s->service_state == kServiceInService && !airplane;

  if ([clsName isEqualToString:@"CTXPCGetSignalStrengthInfoRequest"]) {
    id resp = make_response(@"CTXPCGetSignalStrengthInfoResponse", @"initWithSignalStrengthInfo:",
                            make_signal_strength(s));
    if (completion) completion(resp, resp ? nil : unsupported_error(_cmd));
    return;
  }
  if ([clsName isEqualToString:@"CTXPCGetOperatorNameRequest"]) {
    id resp = make_response(@"CTXPCGetOperatorNameResponse", @"initWithOperatorName:",
                            carrier_of(s));
    if (completion) completion(resp, resp ? nil : unsupported_error(_cmd));
    return;
  }
  if ([clsName isEqualToString:@"CTXPCGetRegistrationStatusRequest"]) {
    NSString* st = !inService ? g_reg_none : s->roaming ? g_reg_roam : g_reg_home;
    id resp = make_response(@"CTXPCGetRegistrationStatusResponse", @"initWithStatus:", st);
    if (completion) completion(resp, resp ? nil : unsupported_error(_cmd));
    return;
  }
  if ([clsName isEqualToString:@"CTXPCGetRadioAccessTechnologyRequest"]) {
    id resp = make_response(@"CTXPCGetRadioAccessTechnologyResponse", @"initWithRAT:",
                            rat_of(s->network_tech));
    if (completion) completion(resp, resp ? nil : unsupported_error(_cmd));
    return;
  }
  if ([clsName isEqualToString:@"CTXPCGetDefaultVoiceRequest"]) {
    int vs = v.report.default_voice_slot;
    id ctx = (vs >= 0 && vs < 2 && v.report.slots[vs].present)
                 ? make_context(vs, &v.report.slots[vs], &v.report)
                 : nil;
    id resp = ctx ? make_response(@"CTXPCGetDefaultVoiceResponse", @"initWithContext:", ctx) : nil;
    if (completion) completion(resp, nil);
    return;
  }
  if ([clsName isEqualToString:@"CTXPCSimStatusRequest"]) {
    id resp = make_response(@"CTXPCSimCommonResultResponse", @"initWithResult:", sim_status_of(s));
    if (completion) completion(resp, resp ? nil : unsupported_error(_cmd));
    return;
  }
  if ([clsName isEqualToString:@"CTXPCShortLabelRequest"]) {
    NSString* c = carrier_of(s);
    NSString* shortLabel = c.length ? [c substringToIndex:1] : @"";
    id resp = make_response(@"CTXPCSimCommonResultResponse", @"initWithResult:", shortLabel);
    if (completion) completion(resp, resp ? nil : unsupported_error(_cmd));
    return;
  }
  // Explicitly refuse unsupported device-identity (IMEI/MEID) and other requests.
  if (completion) completion(nil, unsupported_error(_cmd));
}

- (void)isUnconditionalCallForwardingActive:(id)ctx completion:(void (^)(BOOL active, NSError* error))completion {
  (void)ctx;
  if (completion) completion(NO, nil);
}

- (void)smartDataMode:(id)ctx completion:(void (^)(BOOL active, NSError* error))completion {
  (void)ctx;
  if (completion) completion(NO, nil);
}

- (void)getStewieSupport:(void (^)(id support, NSError* error))completion {
  if (completion) completion(nil, unsupported_error(_cmd));
}

- (void)getPrivateNetworkSimInfoForContext:(id)ctx completion:(void (^)(id info, NSError* error))completion {
  (void)ctx;
  if (completion) completion(nil, nil);
}

- (void)getPrivateNetworkCapabilitiesForContext:(id)ctx completion:(void (^)(id caps, NSError* error))completion {
  (void)ctx;
  if (completion) completion(nil, nil);
}

- (void)getCallCapabilities:(id)ctx completion:(void (^)(id caps, NSError* error))completion {
  (void)ctx;
  if (completion) completion(nil, nil);
}

- (void)context:(id)ctx getCapability:(id)cap completion:(void (^)(BOOL capable, id info, NSError* error))completion {
  (void)ctx;
  (void)cap;
  if (completion) completion(NO, nil, nil);
}

- (void)context:(id)ctx canSetCapability:(id)cap completion:(void (^)(BOOL allowed, NSError* error))completion {
  (void)ctx;
  (void)cap;
  if (completion) completion(NO, nil);
}

- (void)isHighDataModeSupported:(id)ctx completion:(void (^)(BOOL supported, NSError* error))completion {
  (void)ctx;
  if (completion) completion(NO, nil);
}

- (void)isLowDataModeSupported:(id)ctx completion:(void (^)(BOOL supported, NSError* error))completion {
  (void)ctx;
  if (completion) completion(NO, nil);
}

- (void)getCellularDataIsEnabled:(void (^)(BOOL enabled, NSError* error))completion {
  struct Value v;
  BOOL on = snapshot_state(&v) && (v.report.flags & kFlagMobileDataEnabled) != 0;
  if (completion) completion(on, nil);
}

- (void)getDualSimCapability:(void (^)(NSInteger cap, NSError* error))completion {
  struct Value v;
  NSInteger cap = 0;
  if (snapshot_state(&v)) {
    cap = (v.report.active_sim_count >= 2) ? 2 : (v.report.active_sim_count == 1 ? 1 : 0);
  }
  if (completion) completion(cap, nil);
}

- (void)setPacketContextActiveByServiceType:(id)svc
                             connectionType:(id)type
                                     active:(id)active
                                 completion:(void (^)(id status, NSError* error))completion {
  (void)svc;
  (void)type;
  (void)active;
  if (completion) completion(nil, unsupported_error(_cmd));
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
    struct objc_method_description md =
        protocol_getMethodDescription(s_protos[i], sel, YES, YES);
    if (!md.types) md = protocol_getMethodDescription(s_protos[i], sel, NO, YES);
    if (md.types) return [NSMethodSignature signatureWithObjCTypes:md.types];
  }
  return nil;
}

- (NSMethodSignature*)methodSignatureForSelector:(SEL)sel {
  NSMethodSignature* sig = [super methodSignatureForSelector:sel];
  if (sig) return sig;
  NSMethodSignature* ps = protocol_signature_for_selector(sel);
  if (ps) return ps;
  // Fallback preserves exact arity so forwardInvocation: can invalidate the
  // connection cleanly without guessing argument types or reading non-blocks.
  NSString* name = NSStringFromSelector(sel);
  NSUInteger colons = 0;
  for (NSUInteger i = 0; i < name.length; i++) {
    if ([name characterAtIndex:i] == ':') colons++;
  }
  NSMutableString* types = [NSMutableString stringWithString:@"v@:"];
  for (NSUInteger i = 0; i < colons; i++) [types appendString:@"@"];
  return [NSMethodSignature signatureWithObjCTypes:types.UTF8String];
}

// Apple Block ABI layout (clang Block-ABI-Apple.txt) used strictly for
// arguments confirmed to be blocks ("@?") by the real protocol signature.
struct idroid_block_descriptor_1 {
  unsigned long int reserved;
  unsigned long int size;
};
struct idroid_block_descriptor_2 {
  void (*copy_helper)(void* dst, void* src);
  void (*dispose_helper)(void* src);
};
struct idroid_block_layout {
  void* isa;
  volatile int32_t flags;
  int32_t reserved;
  void (*invoke)(void*, ...);
  struct idroid_block_descriptor_1* descriptor;
};

static const char* idroid_block_signature(id block) {
  if (!block) return NULL;
  struct idroid_block_layout* b = (__bridge struct idroid_block_layout*)block;
  if (!(b->flags & (1 << 30))) return NULL;  // BLOCK_HAS_SIGNATURE
  uintptr_t ptr = (uintptr_t)b->descriptor + sizeof(struct idroid_block_descriptor_1);
  if (b->flags & (1 << 25)) ptr += sizeof(struct idroid_block_descriptor_2);  // BLOCK_HAS_COPY_DISPOSE
  return *(const char**)ptr;
}

- (void)forwardInvocation:(NSInvocation*)inv {
  NSError* err = unsupported_error(inv.selector);
  NSMethodSignature* protoSig = protocol_signature_for_selector(inv.selector);
  BOOL replied = NO;
  if (protoSig && protoSig.numberOfArguments >= 3) {
    NSUInteger lastIdx = protoSig.numberOfArguments - 1;
    const char* lastType = [protoSig getArgumentTypeAtIndex:lastIdx];
    // Only treat the last argument as a reply block when the verified protocol
    // signature explicitly encodes it as a block ("@?").
    if (lastType && lastType[0] == '@' && lastType[1] == '?') {
      __unsafe_unretained id maybeBlock = nil;
      [inv getArgument:&maybeBlock atIndex:(NSInteger)lastIdx];
      const char* blockSig = maybeBlock ? idroid_block_signature(maybeBlock) : NULL;
      if (blockSig) {
        @try {
          NSMethodSignature* bsig = [NSMethodSignature signatureWithObjCTypes:blockSig];
          if (bsig && bsig.methodReturnType && bsig.methodReturnType[0] == 'v') {
            NSUInteger bargs = bsig.numberOfArguments;
            const char* errType = bargs >= 2 ? [bsig getArgumentTypeAtIndex:bargs - 1] : NULL;
            // Verify final reply parameter is an object (NSError*) before passing err.
            if (errType && errType[0] == '@' && errType[1] != '?') {
              if (bargs == 2) {
                ((void (^)(NSError*))maybeBlock)(err);
                replied = YES;
              } else if (bargs == 3) {
                const char* t1 = [bsig getArgumentTypeAtIndex:1];
                if (t1 && (t1[0] == 'B' || t1[0] == 'c')) {
                  ((void (^)(BOOL, NSError*))maybeBlock)(NO, err);
                  replied = YES;
                } else if (t1 && t1[0] == '@' && t1[1] != '?') {
                  ((void (^)(id, NSError*))maybeBlock)(nil, err);
                  replied = YES;
                } else if (t1 && (t1[0] == 'q' || t1[0] == 'i' || t1[0] == 'Q' || t1[0] == 'I')) {
                  ((void (^)(NSInteger, NSError*))maybeBlock)(0, err);
                  replied = YES;
                }
              } else if (bargs == 4) {
                const char* t1 = [bsig getArgumentTypeAtIndex:1];
                const char* t2 = [bsig getArgumentTypeAtIndex:2];
                if (t1 && t2 && (t1[0] == 'B' || t1[0] == 'c') &&
                    t2[0] == '@' && t2[1] != '?') {
                  ((void (^)(BOOL, id, NSError*))maybeBlock)(NO, nil, err);
                  replied = YES;
                } else if (t1 && t2 && t1[0] == '@' && t1[1] != '?' &&
                           t2[0] == '@' && t2[1] != '?') {
                  ((void (^)(id, id, NSError*))maybeBlock)(nil, nil, err);
                  replied = YES;
                }
              }
            }
          }
        } @catch (NSException* e) {
          (void)e;
        }
      }
    } else {
      // Verified one-way selector (no reply block).
      return;
    }
  }
  if (!replied) {
    // Unknown selector or unsupported reply block shape: always close the
    // connection so callers never hang regardless of selector spelling.
    NSXPCConnection* conn = [NSXPCConnection currentConnection];
    if (conn) [conn invalidate];
  }
}

@end

static void reader_loop(IdroidCellularService* service) {
  uint32_t seen_gen = 0;
  for (;;) {
    struct Value v;
    BOOL ok = wait_cellular(seen_gen, 60000, &v);
    if (!ok) {
      if (errno == ENOENT || errno == EPERM) {
        // Unsupported guest (e.g. Wi-Fi-only iPad) or unauthorized caller: exit
        // cleanly (KeepAlive.SuccessfulExit=false prevents respawn spinning).
        _exit(0);
      }
      if (errno == ENOTSUP) {
        if (!read_cellular(&v)) {
          if (errno == ENOENT || errno == EPERM) _exit(0);
          sleep(2);
          continue;
        }
        sleep(1);
      } else {
        // Back off briefly on unexpected errors so the loop never busy-spins.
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
      xpc_type_t mtype = xpc_get_type(msg);
      if (mtype == XPC_TYPE_ERROR) {
        [g_raw_signal_peers removeObject:peer];
        return;
      }
      if (mtype != XPC_TYPE_DICTIONARY) return;
      xpc_object_t reply = xpc_dictionary_create_reply(msg);
      struct Value v;
      BOOL have = snapshot_state(&v);
      const char* reqName = xpc_dictionary_get_string(msg, "kRequest");
      if (reqName && strcmp(reqName, "kRegisterNotification") == 0) {
        const char* evName = xpc_dictionary_get_string(msg, "kEvent");
        if (evName && strcmp(evName, "kCTEventIndicatorSignalStrength") == 0) {
          if (![g_raw_signal_peers containsObject:peer]) {
            [g_raw_signal_peers addObject:peer];
          }
          if (have) {
            xpc_object_t ev = make_signal_event(&v);
            if (ev) xpc_connection_send_message(peer, ev);
          }
        }
        if (reply) xpc_connection_send_message(peer, reply);
        return;
      }
      if (!reply) return;
      if (have && reqName) {
        const struct SimSlot* s = &v.report.slots[(v.report.default_data_slot == 1) ? 1 : 0];
        BOOL airplane = (v.report.flags & kFlagAirplaneMode) != 0;
        BOOL inService = s->present && s->service_state == kServiceInService && !airplane;
        BOOL dataOn = (v.report.flags & kFlagMobileDataEnabled) != 0;
        if (strcmp(reqName, "kRegistrationGetProperty") == 0) {
          if (xpc_dictionary_get_value(msg, "kRegistrationStatus")) {
            const char* st = (!inService ? g_reg_none : s->roaming ? g_reg_roam : g_reg_home).UTF8String;
            xpc_dictionary_set_string(reply, "kRegistrationStatus", st);
          }
          if (xpc_dictionary_get_value(msg, "kRegistrationOperatorName")) {
            xpc_dictionary_set_string(reply, "kRegistrationOperatorName", carrier_of(s).UTF8String);
          }
          if (xpc_dictionary_get_value(msg, "kRegistrationIsDataAttached")) {
            xpc_dictionary_set_bool(reply, "kRegistrationIsDataAttached", inService && dataOn);
          }
          if (xpc_dictionary_get_value(msg, "kRegistrationIsInHomeCountry")) {
            xpc_dictionary_set_bool(reply, "kRegistrationIsInHomeCountry", s->present && !s->roaming);
          }
          if (xpc_dictionary_get_value(msg, "kRegistrationEmergencyCallBackMode")) {
            xpc_dictionary_set_bool(reply, "kRegistrationEmergencyCallBackMode", false);
          }
        } else if (strcmp(reqName, "kPacketGetProperty") == 0) {
          if (xpc_dictionary_get_value(msg, "kCellularDataEnabled")) {
            xpc_dictionary_set_bool(reply, "kCellularDataEnabled", dataOn);
          }
          if (xpc_dictionary_get_value(msg, "kCellularDataCapable")) {
            xpc_dictionary_set_bool(reply, "kCellularDataCapable", v.report.active_sim_count > 0);
          }
          if (xpc_dictionary_get_value(msg, "kAirplaneMode")) {
            xpc_dictionary_set_bool(reply, "kAirplaneMode", airplane);
          }
        } else if (strcmp(reqName, "kSubscriberGetSimState") == 0) {
          xpc_dictionary_set_string(reply, "kSubscriberGetSimState", sim_status_of(s).UTF8String);
        } else if (strcmp(reqName, "kRegistrationProviderName") == 0) {
          xpc_dictionary_set_string(reply, "kRegistrationProviderName", carrier_of(s).UTF8String);
        } else if (strcmp(reqName, "kGetDataStatus") == 0) {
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

    void* ct = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_NOW);
    load_ct_constants(ct);

    IdroidCellularService* service = [[IdroidCellularService alloc] init];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
      reader_loop(service);
    });

    start_raw_xpc_listener();

    // The SDK marks initWithMachServiceName: unavailable on iOS; daemons use it all the same.
    NSXPCListener* listener = ((NSXPCListener * (*)(id, SEL, NSString*))objc_msgSend)(
        [NSXPCListener alloc], NSSelectorFromString(@"initWithMachServiceName:"),
        kCellularServiceName);
    listener.delegate = service;
    [listener resume];
    [[NSRunLoop mainRunLoop] run];
  }
  return 0;
}
