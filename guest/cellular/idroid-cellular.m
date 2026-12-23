// SPDX-License-Identifier: GPL-3.0-or-later

// Read-only Dual-SIM cellular status daemon for iOS guests.
// Consumes 'IDCL' state via sysctl("net.idroid.cellular.wait") at 0% idle CPU
// and publishes native STStatusBarDataCellularEntry entries through
// STStatusBarOverridesStatusDomainPublisher (SystemStatus.framework).
// Privacy: no IMSI, ICCID, IMEI, MSISDN, or cell IDs exist in this protocol.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <errno.h>
#include <objc/message.h>
#include <signal.h>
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

// STStatusBarDataCellularEntry network types:
//   11 = "5G+" and 6 = "LTE" verified on Pixel 6 (iOS 27.2.1).
//   2G/3G values require device confirmation.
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
  @try { [obj setValue:value forKey:key]; } @catch (NSException* e) { (void)e; }
}

static void set_obj_prop(id obj, const char* setter, NSString* key, id value) {
  if (!obj) return;
  SEL sel = sel_registerName(setter);
  if ([obj respondsToSelector:sel]) {
    ((void (*)(id, SEL, id))objc_msgSend)(obj, sel, value);
  } else {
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
  safe_kvc(entry, @YES, @"enabled");
  safe_kvc(entry, @(kStatusConnected), @"status");
  safe_kvc(entry, @(bars), @"displayValue");
  safe_kvc(entry, carrier_of(s), @"string");
  safe_kvc(entry, @(netType), @"type");
  return entry;
}

static id make_status_bar_data(const struct Report* r) {
  Class cls = NSClassFromString(@"STMutableStatusBarData");
  if (!cls) cls = NSClassFromString(@"STStatusBarData");
  if (!cls) return nil;
  id data = [[cls alloc] init];
  if (!data) return nil;
  // Order active SIMs so a lone SIM in slot 1 uses the primary entry.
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
  if (!publisher) return;
  id barData = make_status_bar_data(r);
  if (!barData) {
    fprintf(stderr, "idroid-cellular: STStatusBarData unavailable\n");
    return;
  }
  SEL updSel = sel_registerName("updateDataWithBlock:");
  if ([publisher respondsToSelector:updSel]) {
    struct Report copy = *r;
    ((void (*)(id, SEL, void (^)(id)))objc_msgSend)(publisher, updSel, ^(id mutableData) {
      if (!mutableData) return;
      if ([mutableData respondsToSelector:sel_registerName("setCustomOverrides:")]) {
        set_obj_prop(mutableData, "setCustomOverrides:", @"customOverrides", barData);
      } else {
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
    });
    return;
  }
  SEL setSel = sel_registerName("setData:");
  if ([publisher respondsToSelector:setSel]) {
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
  fprintf(stderr, "idroid-cellular: publisher has neither updateDataWithBlock: nor setData:\n");
}

int main(void) {
  @autoreleasepool {
    signal(SIGPIPE, SIG_IGN);
    if (!dlopen("/System/Library/PrivateFrameworks/SystemStatus.framework/SystemStatus", RTLD_NOW)) {
      fprintf(stderr, "idroid-cellular: cannot load SystemStatus.framework: %s\n", dlerror());
      return 1;
    }
    Class pubCls = NSClassFromString(@"STStatusBarOverridesStatusDomainPublisher");
    if (!pubCls) {
      fprintf(stderr, "idroid-cellular: STStatusBarOverridesStatusDomainPublisher not found\n");
      return 1;
    }
    id publisher = [[pubCls alloc] init];
    if (!publisher) {
      fprintf(stderr, "idroid-cellular: failed to allocate publisher\n");
      return 1;
    }

    uint32_t seen_gen = 0;
    struct Value v;
    if (read_cellular(&v) && v.generation > 0) {
      seen_gen = v.generation;
      publish_report(publisher, &v.report);
    }

    for (;;) {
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
      @autoreleasepool {
        publish_report(publisher, &v.report);
      }
    }
  }
  return 0;
}
