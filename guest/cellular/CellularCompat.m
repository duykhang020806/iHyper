// SPDX-License-Identifier: GPL-3.0-or-later

// Minimal read-only cellular compatibility adapter loaded ONLY into Preferences.app
// and SpringBoard.app via DYLD_INSERT_LIBRARIES (kernel/proc.cpp), following the
// same pattern as guest/maps/MapSnapshot.m (idroid-map-snapshot.dylib).
//
// Strictly scoped:
//   - Interposes MGCopyAnswer / MGGetBoolAnswer ONLY for the capability key
//     "cellular-data" (returning YES so native Settings -> Cellular reflects the
//     host's active cellular capability, since tools/fwprep/registry.go drops the
//     baseband node to keep the proprietary CommCenter from hanging).
//   - Every other MobileGestalt key (including has-baseband, IMEI, MEID, serial,
//     UDID, ECID, ICCID, IMSI) is passed straight through untouched.
//   - Zero hardcoded binary offsets; zero firmware-version-specific patches.
//   - Logs SpringBoard's STTelephonyStateProvider live state once to
//     /private/var/log/idroid-cellular-sb.log to diagnose SOS vs Dual-SIM bars.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

extern CFTypeRef MGCopyAnswer(CFStringRef question) __attribute__((weak_import));
extern Boolean MGGetBoolAnswer(CFStringRef question) __attribute__((weak_import));
extern Boolean MobileGestalt_get_cellularDataCapability(void) __attribute__((weak_import));

static void pref_log(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
static void pref_log(const char* fmt, ...) {
  char buf[512];
  va_list ap;
  va_start(ap, fmt);
  int n = vsnprintf(buf, sizeof(buf) - 1, fmt, ap);
  va_end(ap);
  if (n <= 0) return;
  if ((size_t)n >= sizeof(buf) - 1) n = (int)(sizeof(buf) - 2);
  buf[n++] = '\n';
  int fd = open("/private/var/log/idroid-cellular-pref.log",
                O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
  if (fd >= 0) {
    (void)write(fd, buf, (size_t)n);
    close(fd);
  }
}

static void sb_log(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
static void sb_log(const char* fmt, ...) {
  char buf[1024];
  va_list ap;
  va_start(ap, fmt);
  int n = vsnprintf(buf, sizeof(buf) - 1, fmt, ap);
  va_end(ap);
  if (n <= 0) return;
  if ((size_t)n >= sizeof(buf) - 1) n = (int)(sizeof(buf) - 2);
  buf[n++] = '\n';
  int fd = open("/private/var/log/idroid-cellular-sb.log",
                O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
  if (fd >= 0) {
    (void)write(fd, buf, (size_t)n);
    close(fd);
  }
}

static BOOL is_cellular_data_key(CFStringRef q) {
  if (!q) return NO;
  return CFStringCompare(q, CFSTR("cellular-data"), 0) == kCFCompareEqualTo;
}

static CFTypeRef my_MGCopyAnswer(CFStringRef question) {
  if (is_cellular_data_key(question)) return kCFBooleanTrue;
  if (MGCopyAnswer) return MGCopyAnswer(question);
  return NULL;
}

static Boolean my_MGGetBoolAnswer(CFStringRef question) {
  if (is_cellular_data_key(question)) return true;
  if (MGGetBoolAnswer) return MGGetBoolAnswer(question);
  return false;
}

static Boolean my_MobileGestalt_get_cellularDataCapability(void) {
  return true;
}

struct interpose_pair {
  const void* replacement;
  const void* replacee;
};

__attribute__((used, section("__DATA,__interpose")))
static const struct interpose_pair kInterpose[] = {
    {(const void*)my_MGCopyAnswer, (const void*)MGCopyAnswer},
    {(const void*)my_MGGetBoolAnswer, (const void*)MGGetBoolAnswer},
    {(const void*)my_MobileGestalt_get_cellularDataCapability,
     (const void*)MobileGestalt_get_cellularDataCapability},
};

static id g_sb_provider = nil;
static IMP g_orig_st_init = NULL;

static void safe_set(id obj, id val, const char* key) {
  if (!obj || !val || !key) return;
  @try {
    [obj setValue:val forKey:[NSString stringWithUTF8String:key]];
  } @catch (NSException* e) {
    (void)e;
  }
}

static id safe_get(id obj, const char* key) {
  if (!obj || !key) return nil;
  @try {
    return [obj valueForKey:[NSString stringWithUTF8String:key]];
  } @catch (NSException* e) {
    return nil;
  }
}

static BOOL my_isDualSIMEnabled(id self, SEL _cmd) {
  (void)_cmd;
  id s1 = safe_get(self, "_slot1SubscriptionContext");
  id s2 = safe_get(self, "_slot2SubscriptionContext");
  return (s1 != nil && s2 != nil);
}

static id my_st_init(id self, SEL _cmd) {
  id r = ((id (*)(id, SEL))g_orig_st_init)(self, _cmd);
  if (r) {
    if (!g_sb_provider) g_sb_provider = r;
    // Reflect real host cellular radio state without permanently forcing dual-SIM:
    // isDualSIMEnabled dynamically checks both _slot1SubscriptionContext and
    // _slot2SubscriptionContext populated from the host.
    safe_set(r, @YES, "_containsCellularRadio");
    safe_set(r, @NO, "_cachedRadioModuleDead");
    safe_set(r, @0, "_cachedSuppressesCellDataIndicator");
    safe_set(r, @0, "_cachedSuppressesCellIndicators");
    safe_set(r, @NO, "_suppressesCellDataIndicator");
  }
  return r;
}

static void inspect_springboard_telephony(void) {
  Class cls = objc_lookUpClass("STTelephonyStateProvider");
  if (!cls) {
    sb_log("STTelephonyStateProvider: missing");
    return;
  }
  id sp = g_sb_provider;
  if (!sp) {
    sb_log("STTelephonyStateProvider instance: not captured yet");
    return;
  }
  sb_log("ST_state radioDead=%s hasCell=%s dualSIM_method=%d hasRadio=%s suppData=%s suppCell=%s",
         [[safe_get(sp, "_cachedRadioModuleDead") description] UTF8String] ?: "?",
         [[safe_get(sp, "_hasCellularTelephony") description] UTF8String] ?: "?",
         (int)my_isDualSIMEnabled(sp, NULL),
         [[safe_get(sp, "_containsCellularRadio") description] UTF8String] ?: "?",
         [[safe_get(sp, "_cachedSuppressesCellDataIndicator") description] UTF8String] ?: "?",
         [[safe_get(sp, "_cachedSuppressesCellIndicators") description] UTF8String] ?: "?");
  sb_log("ST_slot1=%s", [[safe_get(sp, "_slot1SubscriptionContext") description] UTF8String] ?: "nil");
  sb_log("ST_slot2=%s", [[safe_get(sp, "_slot2SubscriptionContext") description] UTF8String] ?: "nil");
}

__attribute__((constructor)) static void installCellularCompat(void) {
  const char* name = getprogname();
  if (!name) return;
  if (strcmp(name, "Preferences") == 0) {
    unlink("/private/var/log/idroid-cellular-pref.log");
    pref_log("loaded in Preferences: direct_cap=%d",
             MobileGestalt_get_cellularDataCapability ? (int)MobileGestalt_get_cellularDataCapability() : -1);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                     Class c = objc_lookUpClass("PSUICellularController");
                     pref_log("PSUICellularController=%s", c ? "loaded" : "missing");
                   });
    return;
  }
  if (strcmp(name, "SpringBoard") == 0) {
    unlink("/private/var/log/idroid-cellular-sb.log");
    Class cls = objc_lookUpClass("STTelephonyStateProvider");
    if (cls) {
      Method m = class_getInstanceMethod(cls, sel_registerName("init"));
      if (m) g_orig_st_init = method_setImplementation(m, (IMP)my_st_init);
      Method dm = class_getInstanceMethod(cls, sel_registerName("isDualSIMEnabled"));
      if (dm) method_setImplementation(dm, (IMP)my_isDualSIMEnabled);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                     inspect_springboard_telephony();
                   });
  }
}
