// SPDX-License-Identifier: GPL-3.0-or-later

// Read-only Dual-SIM cellular compatibility daemon for iOS guest.
//
// The Android app reads SubscriptionManager / TelephonyManager / TelephonyCallback
// (app/src/dev/idroid/panel/CellularLink.java) and sends a validated 188-byte 'IDCL'
// record to ikernel over battery.sock (kernel/cellular.h). This daemon blocks in
// ikernel on sysctl("net.idroid.cellular.wait") at 0% idle CPU and exposes a strictly
// read-only NSXPCListener on com.apple.commcenter.coretelephony.xpc backed by that
// real host state.
//
// Privacy & security boundary:
//   - No fake overlays, no fabricated SIM credentials, no baseband hardware spoofing.
//   - No IMSI, ICCID, IMEI, MSISDN/phone number, or cell location IDs exist anywhere
//     in the wire protocol or in this daemon.
//   - Write/control selectors return an explicit unsupported error.
//   - Unknown selectors are logged (for iOS 27.2.1 protocol compatibility diagnostics)
//     and never crash or hang the client.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>
#include <xpc/xpc.h>

extern xpc_connection_t idroid_mach_listener(const char*, dispatch_queue_t, uint64_t)
    __asm__("_xpc_connection_create_mach_service");
extern pid_t idroid_xpc_get_pid(xpc_connection_t) __asm__("_xpc_connection_get_pid");

static NSString* const kCellularServiceName = @"com.apple.commcenter.coretelephony.xpc";
static const char kRawXpcServiceName[] = "com.apple.commcenter.xpc";
static const char kLogPath[] = "/private/var/log/idroid-cellular.log";
static pthread_mutex_t g_log_mu = PTHREAD_MUTEX_INITIALIZER;
static size_t g_log_bytes = 0;
static const size_t kMaxLogBytes = 128 * 1024;

static void cell_log(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
static void cell_log(const char* fmt, ...) {
  char buf[512];
  va_list ap;
  va_start(ap, fmt);
  int n = vsnprintf(buf, sizeof(buf) - 1, fmt, ap);
  va_end(ap);
  if (n <= 0) return;
  if ((size_t)n >= sizeof(buf) - 1) n = (int)(sizeof(buf) - 2);
  buf[n++] = '\n';
  buf[n] = '\0';

  pthread_mutex_lock(&g_log_mu);
  if (g_log_bytes < kMaxLogBytes) {
    int fd = open(kLogPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
    if (fd >= 0) {
      (void)write(fd, buf, (size_t)n);
      close(fd);
      g_log_bytes += (size_t)n;
    }
  }
  pthread_mutex_unlock(&g_log_mu);
  NSLog(@"%s", buf);
}
static const uint32_t kFlagPermissionGranted = 1u << 0;
static const uint32_t kFlagAirplaneMode = 1u << 1;
static const uint32_t kFlagMobileDataEnabled = 1u << 2;
static const uint32_t kFlagCellularActive = 1u << 3;
static const uint32_t kFlagWifiActive = 1u << 4;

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

static NSString* ct_const(void* ct, const char* sym, NSString* fallback) {
  if (ct) {
    CFStringRef* p = (CFStringRef*)dlsym(ct, sym);
    if (p && *p) {
      NSString* s = (__bridge NSString*)(*p);
      cell_log("ct_const %s = '%s'", sym, s.UTF8String);
      return s;
    }
  }
  cell_log("ct_const %s: fallback '%s'", sym, fallback.UTF8String);
  return fallback;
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
    cell_log("kvc fail %s.%s: %s", NSStringFromClass([obj class]).UTF8String,
             key.UTF8String, e.name.UTF8String);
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
  if (dataCtx) {
    safe_kvc(obj, dataCtx, @"dataPreferred");
  }
  if (voiceCtx) {
    safe_kvc(obj, voiceCtx, @"voicePreferred");
  }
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

static void log_class_layout(const char* name) {
  Class cls = NSClassFromString([NSString stringWithUTF8String:name]);
  if (!cls) {
    cell_log("cls %s: missing", name);
    return;
  }
  NSMutableString* info = [NSMutableString stringWithFormat:@"cls %s:", name];
  unsigned int pcount = 0;
  objc_property_t* props = class_copyPropertyList(cls, &pcount);
  for (unsigned int i = 0; i < pcount && i < 16; i++) {
    [info appendFormat:@" %s", property_getName(props[i])];
  }
  free(props);
  unsigned int icount = 0;
  Ivar* ivars = class_copyIvarList(cls, &icount);
  for (unsigned int i = 0; i < icount && i < 16; i++) {
    [info appendFormat:@" {%s}", ivar_getName(ivars[i])];
  }
  free(ivars);
  unsigned int mcount = 0;
  Method* methods = class_copyMethodList(cls, &mcount);
  for (unsigned int i = 0; i < mcount; i++) {
    NSString* sel = NSStringFromSelector(method_getName(methods[i]));
    if ([sel hasPrefix:@"initWith"]) {
      [info appendFormat:@" [%s]", sel.UTF8String];
    }
  }
  free(methods);
  cell_log("%s", info.UTF8String);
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

static void log_mg_capabilities(void) {
  void* mg = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY);
  if (!mg) {
    cell_log("MG: dlopen failed");
    return;
  }
  typedef CFTypeRef (*mg_copy_fn)(CFStringRef);
  mg_copy_fn copy_answer = (mg_copy_fn)dlsym(mg, "MGCopyAnswer");
  if (!copy_answer) {
    cell_log("MG: MGCopyAnswer missing");
    return;
  }
  // Only query static capability keys (never query "sim" which asks CommCenter itself).
  static const char* const kKeys[] = {
      "cellular-data", "telephony", "dual-sim", "has-baseband",
  };
  for (size_t i = 0; i < sizeof(kKeys) / sizeof(kKeys[0]); i++) {
    CFStringRef k = CFStringCreateWithCString(NULL, kKeys[i], kCFStringEncodingUTF8);
    CFTypeRef v = copy_answer(k);
    CFRelease(k);
    if (!v) {
      cell_log("MG %s = nil", kKeys[i]);
    } else {
      NSString* desc = [(__bridge id)v description];
      cell_log("MG %s = %s", kKeys[i], desc.UTF8String);
      CFRelease(v);
    }
  }
}

static void log_matching_ct_classes(void) {
  unsigned int count = 0;
  Class* classes = objc_copyClassList(&count);
  if (!classes) return;
  for (unsigned int i = 0; i < count; i++) {
    const char* name = class_getName(classes[i]);
    if (!name) continue;
    if (strncmp(name, "CTXPC", 5) == 0 &&
        (strstr(name, "SimStatus") || strstr(name, "SIMStatus") || strstr(name, "ShortLabel") ||
         strstr(name, "StringResp") || strstr(name, "Response"))) {
      if (strstr(name, "Sim") || strstr(name, "SIM") || strstr(name, "Label") ||
          strstr(name, "String") || strstr(name, "Operator") || strstr(name, "Signal") ||
          strstr(name, "Registration") || strstr(name, "Rat")) {
        cell_log("ct_cls: %s", name);
      }
    }
  }
  free(classes);
}

static void log_request_methods(const char* name) {
  Class cls = NSClassFromString([NSString stringWithUTF8String:name]);
  if (!cls) return;
  NSMutableString* info = [NSMutableString stringWithFormat:@"req_cls %s:", name];
  unsigned int mcount = 0;
  Method* methods = class_copyMethodList(cls, &mcount);
  for (unsigned int i = 0; i < mcount && i < 16; i++) {
    [info appendFormat:@" %s", NSStringFromSelector(method_getName(methods[i])).UTF8String];
  }
  free(methods);
  cell_log("%s", info.UTF8String);
}

static Protocol* find_delegate_protocol(void) {
  static const char* const kCandidates[] = {
      "CoreTelephonyClientDelegateProxyInterface",
      "CTXPCServiceClientInterface",
      "CoreTelephonyClientDelegate",
  };
  for (size_t i = 0; i < sizeof(kCandidates) / sizeof(kCandidates[0]); i++) {
    Protocol* p = NSProtocolFromString([NSString stringWithUTF8String:kCandidates[i]]);
    if (p) {
      cell_log("delegate_proto: %s", kCandidates[i]);
      return p;
    }
  }
  unsigned int count = 0;
  Protocol* __unsafe_unretained* list = objc_copyProtocolList(&count);
  Protocol* found = nil;
  for (unsigned int i = 0; i < count; i++) {
    const char* name = protocol_getName(list[i]);
    if (name && strstr(name, "CoreTelephony") && strstr(name, "Delegate")) {
      unsigned int mcount = 0;
      struct objc_method_description* reqs =
          protocol_copyMethodDescriptionList(list[i], YES, YES, &mcount);
      free(reqs);
      unsigned int ocount = 0;
      struct objc_method_description* opts =
          protocol_copyMethodDescriptionList(list[i], NO, YES, &ocount);
      free(opts);
      cell_log("delegate_proto candidate: %s (req=%u opt=%u)", name, mcount, ocount);
      if (!found && (mcount + ocount) > 5) found = list[i];
    }
  }
  free(list);
  return found;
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

- (void)broadcastStateChange {
  dispatch_async(_queue, ^{
    for (NSXPCConnection* conn in [self->_clients copy]) {
      NSSet<NSString*>* sels = [self->_clientSels objectForKey:conn];
      if (sels && sels.count > 0) {
        [self pushStateToConnection:conn selectors:sels];
      }
    }
  });
}

- (void)logRuntimeInterfaces {
  static NSString* const kNames[] = {
      @"CTXPCServiceInterface",
      @"CTXPCServiceBaseInterface",
      @"CTXPCServiceRegistrationInterface",
      @"CTXPCServiceDataInterface",
      @"CTXPCServiceSubscriberInterface",
      @"CTXPCServiceCarrierBundleInterface",
      @"CTXPCServiceCapabilitiesInterface",
  };
  for (size_t i = 0; i < sizeof(kNames) / sizeof(kNames[0]); i++) {
    Protocol* p = NSProtocolFromString(kNames[i]);
    if (!p) {
      cell_log("protocol %s: missing", kNames[i].UTF8String);
      continue;
    }
    unsigned int reqCount = 0;
    struct objc_method_description* reqs = protocol_copyMethodDescriptionList(p, YES, YES, &reqCount);
    free(reqs);
    cell_log("protocol %s: present (%u required methods)", kNames[i].UTF8String, reqCount);
  }
}

- (BOOL)listener:(NSXPCListener*)listener shouldAcceptNewConnection:(NSXPCConnection*)conn {
  (void)listener;
  cell_log("coretelephony.xpc client connected (pid=%d)", conn.processIdentifier);

  Protocol* ifaceProto = NSProtocolFromString(@"CTXPCServiceInterface");
  if (ifaceProto) {
    conn.exportedInterface = [NSXPCInterface interfaceWithProtocol:ifaceProto];
  } else {
    NSLog(@"idroid-cellular: warning: CTXPCServiceInterface protocol not found");
  }
  if (_delegateProto) {
    conn.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:_delegateProto];
  }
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
      cell_log("coretelephony.xpc client disconnected (pid=%d)", strongConn.processIdentifier);
    });
  };
  dispatch_async(_queue, ^{
    [self->_clients addObject:conn];
  });
  [conn resume];
  return YES;
}

// --- Read-only CoreTelephony handlers ---

- (void)getSubscriptionInfo:(void (^)(id info, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil]);
    return;
  }
  cell_log("getSubscriptionInfo (active=%u)", v.report.active_sim_count);
  if (completion) completion(make_subscription_info(&v.report), nil);
}

- (void)getActiveContexts:(void (^)(id contexts, NSError* error))completion {
  struct Value v;
  if (!snapshot_state(&v)) {
    if (completion) completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil]);
    return;
  }
  cell_log("getActiveContexts (active=%u)", v.report.active_sim_count);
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
    if (completion) completion(@"kCTSIMSupportSIMStatusNotReady", nil);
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

- (void)pushStateToConnection:(NSXPCConnection*)conn selectors:(NSSet<NSString*>*)sels {
  if (!conn || !_delegateProto) return;
  struct Value v;
  if (!snapshot_state(&v)) return;
  id proxy = [conn remoteObjectProxyWithErrorHandler:^(NSError* err) {
    cell_log("push error pid=%d: %s", conn.processIdentifier,
             err ? err.localizedDescription.UTF8String : "?");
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
    if (i == 0 && conn.processIdentifier < 100) {
      id info = make_signal_strength(slot);
      id ds = make_display_status(slot, &v.report);
      id dataSt = make_data_status(&v.report, slot);
      cell_log("sample pid=%d slot0 sim=%s ctx=%s sig=%s ds=%s data=%s",
               conn.processIdentifier,
               sim_status_of(slot).UTF8String,
               [[ctx description] UTF8String] ?: "?",
               [[info description] UTF8String] ?: "?",
               [[ds description] UTF8String] ?: "?",
               [[dataSt description] UTF8String] ?: "?");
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
    if (conn.processIdentifier < 100 && conn.processIdentifier > 0 && i == 1) {
      cell_log("sample pid=%d slot1 sim=%s ctx=%s",
               conn.processIdentifier,
               sim_status_of(slot).UTF8String,
               [[ctx description] UTF8String] ?: "?");
    }
  }
  cell_log("pushed initial state to pid=%d (%lu sels)", conn.processIdentifier,
           (unsigned long)sels.count);
}

- (void)registerForNotifications:(id)req completion:(void (^)(NSError* error))completion {
  NSMutableSet<NSString*>* selSet = [NSMutableSet set];
  if ([req isKindOfClass:[NSArray class]]) {
    NSMutableString* names = [NSMutableString string];
    for (id item in (NSArray*)req) {
      NSString* str = [item description] ?: @"?";
      [selSet addObject:str];
      if (names.length) [names appendString:@","];
      [names appendString:str];
    }
    cell_log("registerForNotifications: [%s]", names.UTF8String);
  } else {
    cell_log("registerForNotifications: %s", req ? NSStringFromClass([req class]).UTF8String : "nil");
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
  cell_log("sendRequest: %s (slot=%ld)", clsName.UTF8String, (long)idx);

  if (!have) {
    if (completion) completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil]);
    return;
  }
  const struct SimSlot* s = &v.report.slots[idx];
  BOOL airplane = (v.report.flags & kFlagAirplaneMode) != 0;
  BOOL inService = s->present && s->service_state == kServiceInService && !airplane;

  if ([clsName isEqualToString:@"CTXPCGetSignalStrengthInfoRequest"]) {
    id inner = make_signal_strength(s);
    id resp = make_response(@"CTXPCGetSignalStrengthInfoResponse", @"initWithSignalStrengthInfo:", inner);
    if (completion) completion(resp, resp ? nil : unsupported_error(_cmd));
    return;
  }
  if ([clsName isEqualToString:@"CTXPCGetOperatorNameRequest"]) {
    NSString* carrier = carrier_of(s);
    id resp = make_response(@"CTXPCGetOperatorNameResponse", @"initWithOperatorName:", carrier);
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
    NSString* rat = rat_of(s->network_tech);
    id resp = make_response(@"CTXPCGetRadioAccessTechnologyResponse", @"initWithRAT:", rat);
    if (completion) completion(resp, resp ? nil : unsupported_error(_cmd));
    return;
  }
  if ([clsName isEqualToString:@"CTXPCGetDefaultVoiceRequest"]) {
    int vs = (v.report.default_voice_slot == 1) ? 1 : 0;
    id ctx = make_context(vs, &v.report.slots[vs], &v.report);
    id resp = make_response(@"CTXPCGetDefaultVoiceResponse", @"initWithContext:", ctx);
    if (completion) completion(resp, resp ? nil : unsupported_error(_cmd));
    return;
  }
  if ([clsName isEqualToString:@"CTXPCSimStatusRequest"]) {
    NSString* st = sim_status_of(s);
    id resp = make_response(@"CTXPCSimCommonResultResponse", @"initWithResult:", st);
    cell_log("simStatus resp slot=%ld -> %s", (long)idx, resp ? [[resp description] UTF8String] : "nil");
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

- (void)dataUsageForLastPeriods:(NSUInteger)periods completion:(void (^)(id usage, NSError* error))completion {
  (void)periods;
  if (completion) completion(nil, unsupported_error(_cmd));
}

- (void)checkCellularDiagnosticsStatus:(void (^)(id status, NSError* error))completion {
  if (completion) completion(nil, nil);
}

- (void)checkBasebandConfigUpdateInfo:(void (^)(id info, NSError* error))completion {
  if (completion) completion(nil, nil);
}

- (void)setAssertionForConnectionType:(id)type
                               enable:(id)enable
                           completion:(void (^)(NSError* error))completion {
  (void)type;
  (void)enable;
  if (completion) completion(nil);
}

- (void)getDualSimCapability:(void (^)(NSInteger cap, NSError* error))completion {
  cell_log("enter getDualSimCapability");
  struct Value v;
  NSInteger cap = 0;
  if (snapshot_state(&v)) {
    cap = (v.report.active_sim_count >= 2) ? 2 : (v.report.active_sim_count == 1 ? 1 : 0);
  }
  if (completion) completion(cap, nil);
}

- (void)context:(id)ctx getCapability:(id)cap completion:(void (^)(BOOL capable, id info, NSError* error))completion {
  (void)ctx;
  cell_log("getCapability: %s", cap ? [[cap description] UTF8String] : "nil");
  if (completion) completion(NO, nil, nil);
}

- (void)context:(id)ctx canSetCapability:(id)cap completion:(void (^)(BOOL allowed, NSError* error))completion {
  (void)ctx;
  (void)cap;
  if (completion) completion(NO, nil);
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

- (void)getDataSettings:(void (^)(id settings, NSError* error))completion {
  if (completion) completion(nil, unsupported_error(_cmd));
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

// Log any unrecognized CTXPCService* selector instead of crashing, so we can see
// the exact iOS 27.2.1 call graph in syslog.
- (NSMethodSignature*)methodSignatureForSelector:(SEL)sel {
  NSMethodSignature* sig = [super methodSignatureForSelector:sel];
  if (sig) return sig;
  NSString* name = NSStringFromSelector(sel);
  NSUInteger colons = 0;
  for (NSUInteger i = 0; i < name.length; i++) {
    if ([name characterAtIndex:i] == ':') colons++;
  }
  NSMutableString* types = [NSMutableString stringWithString:@"v@:"];
  for (NSUInteger i = 0; i < colons; i++) [types appendString:@"@"];
  return [NSMethodSignature signatureWithObjCTypes:types.UTF8String];
}

- (void)forwardInvocation:(NSInvocation*)inv {
  cell_log("unhandled coretelephony selector: %s", NSStringFromSelector(inv.selector).UTF8String);
  (void)unsupported_error(inv.selector);
}

@end

static void reader_loop(IdroidCellularService* service) {
  uint32_t seen_gen = 0;
  BOOL logged_first = NO;
  for (;;) {
    struct Value v;
    BOOL ok = wait_cellular(seen_gen, 60000, &v);
    if (!ok) {
      if (errno == ENOTSUP) {
        ok = read_cellular(&v);
        if (!ok) {
          sleep(2);
          continue;
        }
        sleep(1);
      } else {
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
    if (!logged_first) {
      logged_first = YES;
      cell_log("first report gen=%u active=%u flags=0x%x data=%d voice=%d",
               v.generation, v.report.active_sim_count, v.report.flags,
               v.report.default_data_slot, v.report.default_voice_slot);
      for (int i = 0; i < 2; i++) {
        if (!v.report.slots[i].present) continue;
        cell_log("slot%d carrier='%s' state=%u bars=%u tech=%u dbm=%d roam=%u",
                 i, carrier_of(&v.report.slots[i]).UTF8String, v.report.slots[i].sim_state,
                 v.report.slots[i].signal_level, v.report.slots[i].network_tech,
                 v.report.slots[i].dbm, v.report.slots[i].roaming);
      }
    }
  }
}

static void start_raw_xpc_listener(void) {
  dispatch_queue_t q = dispatch_queue_create("dev.idroid.cellular.rawxpc", DISPATCH_QUEUE_SERIAL);
  xpc_connection_t listener = idroid_mach_listener(kRawXpcServiceName, q, XPC_CONNECTION_MACH_SERVICE_LISTENER);
  if (!listener) {
    cell_log("commcenter.xpc: listener creation failed");
    return;
  }
  xpc_connection_set_event_handler(listener, ^(xpc_object_t event) {
    if (xpc_get_type(event) != XPC_TYPE_CONNECTION) return;
    xpc_connection_t peer = (xpc_connection_t)event;
    pid_t pid = idroid_xpc_get_pid(peer);
    cell_log("commcenter.xpc client connected (pid=%d)", (int)pid);
    xpc_connection_set_target_queue(peer, q);
    xpc_connection_set_event_handler(peer, ^(xpc_object_t msg) {
      if (xpc_get_type(msg) != XPC_TYPE_DICTIONARY) return;
      NSMutableString* keys = [NSMutableString string];
      xpc_dictionary_apply(msg, ^bool(const char* key, xpc_object_t val) {
        if (keys.length) [keys appendString:@","];
        xpc_type_t t = xpc_get_type(val);
        if (t == XPC_TYPE_STRING) {
          [keys appendFormat:@"%s=%s", key, xpc_string_get_string_ptr(val)];
        } else if (t == XPC_TYPE_INT64) {
          [keys appendFormat:@"%s=%lld", key, (long long)xpc_int64_get_value(val)];
        } else if (t == XPC_TYPE_UINT64) {
          [keys appendFormat:@"%s=%llu", key, (unsigned long long)xpc_uint64_get_value(val)];
        } else {
          [keys appendFormat:@"%s", key];
        }
        return true;
      });
      cell_log("commcenter.xpc req pid=%d keys=[%s]", (int)pid, keys.UTF8String);
      xpc_object_t reply = xpc_dictionary_create_reply(msg);
      if (reply) {
        struct Value v;
        BOOL have = snapshot_state(&v);
        const char* reqName = xpc_dictionary_get_string(msg, "kRequest");
        if (have && reqName) {
          const struct SimSlot* s = &v.report.slots[(v.report.default_data_slot == 1) ? 1 : 0];
          BOOL airplane = (v.report.flags & kFlagAirplaneMode) != 0;
          BOOL inService = s->present && s->service_state == kServiceInService && !airplane;
          BOOL dataOn = (v.report.flags & kFlagMobileDataEnabled) != 0;
          if (strcmp(reqName, "kRegisterNotification") == 0) {
            // Send an immediate real state notification for the subscribed event when possible.
            const char* evName = xpc_dictionary_get_string(msg, "kEvent");
            if (evName && strcmp(evName, "kCTEventIndicatorSignalStrength") == 0) {
              xpc_object_t ev = xpc_dictionary_create(NULL, NULL, 0);
              xpc_dictionary_set_string(ev, "kEvent", "kCTEventIndicatorSignalStrength");
              xpc_object_t info = xpc_dictionary_create(NULL, NULL, 0);
              int bars = inService ? (int)s->signal_level : 0;
              xpc_dictionary_set_int64(info, "kCTIndicatorsGradedSignalStrength", bars);
              xpc_dictionary_set_int64(info, "kCTIndicatorsSignalStrengthDisplayValue", bars);
              xpc_dictionary_set_int64(info, "kCTIndicatorsSignalStrengthMaxDisplayValue", 4);
              xpc_dictionary_set_int64(info, "kCTIndicatorsRawSignalStrength", s->dbm);
              xpc_dictionary_set_value(ev, "kCTEventInfo", info);
              xpc_connection_send_message(peer, ev);
            }
          } else if (strcmp(reqName, "kRegistrationGetProperty") == 0) {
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
      }
    });
    xpc_connection_resume(peer);
  });
  xpc_connection_resume(listener);
  cell_log("listening on %s (raw xpc)", kRawXpcServiceName);
}

int main(void) {
  @autoreleasepool {
    signal(SIGPIPE, SIG_IGN);
    unlink(kLogPath);
    cell_log("starting read-only compatibility service (%s + %s)",
             kCellularServiceName.UTF8String, kRawXpcServiceName);

    struct Value initial;
    if (read_cellular(&initial) && initial.generation > 0) {
      pthread_mutex_lock(&g_state_mu);
      g_state = initial;
      g_has_state = YES;
      pthread_mutex_unlock(&g_state_mu);
      cell_log("loaded initial gen=%u active=%u flags=0x%x",
               initial.generation, initial.report.active_sim_count, initial.report.flags);
    } else {
      cell_log("no initial net.idroid.cellular report yet (errno=%d)", errno);
    }

    void* ct = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_NOW);
    cell_log("dlopen CoreTelephony: %s", ct ? "ok" : (dlerror() ?: "failed"));
    load_ct_constants(ct);

    IdroidCellularService* service = [[IdroidCellularService alloc] init];
    [service logRuntimeInterfaces];
    log_class_layout("CTSignalStrengthInfo");
    log_class_layout("CTXPCGetSignalStrengthInfoResponse");
    log_class_layout("CTXPCGetOperatorNameResponse");
    log_class_layout("CTXPCGetRegistrationStatusResponse");
    log_class_layout("CTXPCSimStatusResponse");
    log_class_layout("CTXPCGetRadioAccessTechnologyResponse");
    log_class_layout("CTXPCShortLabelResponse");
    log_class_layout("CTXPCGetDefaultVoiceResponse");
    log_class_layout("CTXPCServiceSubscriptionContext");
    log_class_layout("CTXPCServiceSubscriptionInfo");
    log_class_layout("CTXPCSimCommonResultResponse");
    log_class_layout("CTRegistrationDisplayStatus");
    log_class_layout("CTDataStatus");
    log_class_layout("CTXPCContexts");
    log_matching_ct_classes();
    log_request_methods("CTXPCSimStatusRequest");
    log_request_methods("CTXPCShortLabelRequest");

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
    cell_log("listening on %s (nsxpc)", kCellularServiceName.UTF8String);

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
      log_mg_capabilities();
    });
    [[NSRunLoop mainRunLoop] run];
  }
  return 0;
}
