// SPDX-License-Identifier: GPL-3.0-or-later

// Diagnostic build (ci/test-cellular-systemstatus only) for verifying live
// STStatusBarOverridesStatusDomainPublisher API on iOS 27.2.1.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <errno.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

enum {
  kFlagAirplaneMode = 1u << 1,
  kSimReady = 2,
  kTech2G = 1,
  kTech3G = 2,
  kTech4G = 3,
  kTech5G = 4,
  kServiceInService = 0,
  kStatusConnected = 5,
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

static FILE* g_log = NULL;

static void dlog(const char* fmt, ...) {
  if (!g_log) {
    g_log = fopen("/private/var/tmp/idroid-cellular.log", "a");
    if (!g_log) g_log = stderr;
  }
  va_list ap;
  va_start(ap, fmt);
  vfprintf(g_log, fmt, ap);
  va_end(ap);
  fputc('\n', g_log);
  fflush(g_log);
}

static void dump_methods(const char* className) {
  Class cls = NSClassFromString([NSString stringWithUTF8String:className]);
  if (!cls) {
    dlog("class %s: MISSING", className);
    return;
  }
  unsigned int n = 0;
  Method* ms = class_copyMethodList(cls, &n);
  dlog("class %s (super=%s, %u methods):", className,
       class_getName(class_getSuperclass(cls)), n);
  for (unsigned int i = 0; i < n; i++) {
    dlog("  - %s  [%s]", sel_getName(method_getName(ms[i])),
         method_getTypeEncoding(ms[i]));
  }
  free(ms);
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

static BOOL slot_in_service(const struct SimSlot* s, const struct Report* r) {
  return s->present && s->service_state == kServiceInService && !(r->flags & kFlagAirplaneMode);
}

static NSString* carrier_of(const struct SimSlot* s) {
  uint8_t n = s->carrier_len;
  if (n == 0 || n >= sizeof(s->carrier)) return @"";
  return [[NSString alloc] initWithBytes:s->carrier length:n encoding:NSUTF8StringEncoding] ?: @"";
}

static NSInteger entry_type_of(uint8_t tech) {
  switch (tech) {
    case kTech5G: return 11;
    case kTech4G: return 6;
    case kTech3G: return 3;
    case kTech2G: return 2;
    default: return 0;
  }
}

static void safe_kvc(id obj, id value, NSString* key) {
  if (!obj || !key) return;
  @try {
    [obj setValue:value forKey:key];
  } @catch (NSException* e) {
    dlog("KVC ERROR %s.%s = %s: %s", class_getName([obj class]), key.UTF8String,
         value ? [[value description] UTF8String] : "(nil)", e.reason.UTF8String);
  }
}

static void set_obj_prop(id obj, const char* setter, NSString* key, id value) {
  if (!obj) return;
  SEL sel = sel_registerName(setter);
  if ([obj respondsToSelector:sel]) {
    dlog("set_obj_prop %s -> %s", class_getName([obj class]), setter);
    ((void (*)(id, SEL, id))objc_msgSend)(obj, sel, value);
  } else {
    dlog("set_obj_prop %s fallback KVC %s", class_getName([obj class]), key.UTF8String);
    safe_kvc(obj, value, key);
  }
}

static id make_cellular_entry(const struct SimSlot* s, const struct Report* r) {
  if (!s || !s->present) return nil;
  Class cls = NSClassFromString(@"STStatusBarDataCellularEntry");
  if (!cls) return nil;
  id entry = [[cls alloc] init];
  if (!entry) return nil;
  BOOL inService = slot_in_service(s, r);
  int bars = inService ? (int)s->signal_level : 0;
  if (bars < 0) bars = 0;
  if (bars > 4) bars = 4;
  NSInteger netType = inService ? entry_type_of(s->network_tech) : 0;
  NSString* carrier = carrier_of(s);
  dlog("make_cellular_entry carrier='%s' bars=%d type=%ld status=%d",
       carrier.UTF8String, bars, (long)netType, kStatusConnected);
  safe_kvc(entry, @YES, @"enabled");
  safe_kvc(entry, @(kStatusConnected), @"status");
  safe_kvc(entry, @(bars), @"displayValue");
  safe_kvc(entry, carrier, @"string");
  safe_kvc(entry, @(netType), @"type");
  dlog("entry description: %s", [[entry description] UTF8String]);
  return entry;
}

static id make_status_bar_data(const struct Report* r) {
  Class cls = NSClassFromString(@"STMutableStatusBarData");
  if (!cls) cls = NSClassFromString(@"STStatusBarData");
  if (!cls) return nil;
  id data = [[cls alloc] init];
  if (!data) return nil;
  id primary = nil, secondary = nil;
  if (r->active_sim_count > 0) {
    int first = r->slots[0].present ? 0 : (r->slots[1].present ? 1 : -1);
    int second = (first == 0 && r->slots[1].present) ? 1 : -1;
    if (first >= 0) primary = make_cellular_entry(&r->slots[first], r);
    if (second >= 0) secondary = make_cellular_entry(&r->slots[second], r);
  }
  set_obj_prop(data, "setCellularEntry:", @"cellularEntry", primary);
  set_obj_prop(data, "setSecondaryCellularEntry:", @"secondaryCellularEntry", secondary);
  return data;
}

static void publish_report(id publisher, const struct Report* r) {
  dlog("publish_report active=%u flags=0x%x", r->active_sim_count, r->flags);
  if (!publisher) return;
  id barData = make_status_bar_data(r);
  if (!barData) {
    dlog("STStatusBarData unavailable");
    return;
  }
  SEL updSel = sel_registerName("updateDataWithBlock:");
  if ([publisher respondsToSelector:updSel]) {
    dlog("calling updateDataWithBlock:");
    struct Report copy = *r;
    ((void (*)(id, SEL, void (^)(id)))objc_msgSend)(publisher, updSel, ^(id mutableData) {
      dlog("inside updateDataWithBlock: mutableData=%s",
           mutableData ? class_getName([mutableData class]) : "(nil)");
      if (!mutableData) return;
      if ([mutableData respondsToSelector:sel_registerName("setCustomOverrides:")]) {
        set_obj_prop(mutableData, "setCustomOverrides:", @"customOverrides", barData);
      } else {
        dump_methods(class_getName([mutableData class]));
        id primary = nil, secondary = nil;
        if (copy.active_sim_count > 0) {
          int first = copy.slots[0].present ? 0 : (copy.slots[1].present ? 1 : -1);
          int second = (first == 0 && copy.slots[1].present) ? 1 : -1;
          if (first >= 0) primary = make_cellular_entry(&copy.slots[first], &copy);
          if (second >= 0) secondary = make_cellular_entry(&copy.slots[second], &copy);
        }
        set_obj_prop(mutableData, "setCellularEntry:", @"cellularEntry", primary);
        set_obj_prop(mutableData, "setSecondaryCellularEntry:", @"secondaryCellularEntry", secondary);
      }
      dlog("mutableData after: %s", [[mutableData description] UTF8String]);
    });
    return;
  }
  SEL setSel = sel_registerName("setData:");
  if ([publisher respondsToSelector:setSel]) {
    dlog("calling setData:");
    id payload = barData;
    Class domainCls = NSClassFromString(@"STStatusBarOverridesStatusDomainData");
    if (domainCls) {
      id domainData = [[domainCls alloc] init];
      if (domainData && [domainData respondsToSelector:sel_registerName("setCustomOverrides:")]) {
        set_obj_prop(domainData, "setCustomOverrides:", @"customOverrides", barData);
        payload = domainData;
      }
    }
    ((void (*)(id, SEL, id))objc_msgSend)(publisher, setSel, payload);
    return;
  }
  dlog("publisher has neither updateDataWithBlock: nor setData:");
}

int main(void) {
  @autoreleasepool {
    signal(SIGPIPE, SIG_IGN);
    dlog("=== idroid-cellular diagnostic start pid=%d ===", getpid());
    if (!dlopen("/System/Library/PrivateFrameworks/SystemStatus.framework/SystemStatus", RTLD_NOW)) {
      dlog("dlopen failed: %s", dlerror());
      return 1;
    }
    dump_methods("STStatusBarOverridesStatusDomainPublisher");
    dump_methods("STStatusDomainPublisher");
    dump_methods("STStatusBarOverridesStatusDomainData");
    dump_methods("STMutableStatusBarOverridesStatusDomainData");
    dump_methods("STMutableStatusBarData");
    dump_methods("STStatusBarDataCellularEntry");
    dump_methods("STStatusBarDataNetworkEntry");
    dump_methods("STStatusBarDataStringEntry");
    dump_methods("STStatusBarDataEntry");

    Class pubCls = NSClassFromString(@"STStatusBarOverridesStatusDomainPublisher");
    if (!pubCls) {
      dlog("STStatusBarOverridesStatusDomainPublisher not found");
      return 1;
    }
    id publisher = [[pubCls alloc] init];
    dlog("publisher=%s", publisher ? [[publisher description] UTF8String] : "(nil)");
    if (!publisher) return 1;

    uint32_t seen_gen = 0;
    struct Value v;
    BOOL initOk = read_cellular(&v);
    dlog("initial read_cellular ok=%d errno=%d gen=%u active=%u",
         initOk, errno, v.generation, v.report.active_sim_count);
    if (initOk && v.generation > 0) {
      seen_gen = v.generation;
      publish_report(publisher, &v.report);
    }

    for (;;) {
      if (!wait_cellular(seen_gen, 60000, &v)) {
        dlog("wait_cellular failed errno=%d", errno);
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
      dlog("update gen=%u active=%u flags=0x%x", seen_gen, v.report.active_sim_count, v.report.flags);
      @autoreleasepool {
        publish_report(publisher, &v.report);
      }
    }
  }
  return 0;
}
