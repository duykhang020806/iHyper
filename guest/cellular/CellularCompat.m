// SPDX-License-Identifier: GPL-3.0-or-later

// Minimal read-only cellular status-bar adapter loaded ONLY into
// SpringBoard.app via DYLD_INSERT_LIBRARIES (kernel/proc.cpp), following the
// same pattern as guest/maps/MapSnapshot.m (idroid-map-snapshot.dylib).
//
// Strictly scoped:
//   - Does NOT touch Preferences.app or MobileGestalt ("cellular-data",
//     "has-baseband", IMEI, MEID, serial, UDID, IMSI, ICCID are all untouched).
//     The incomplete Settings -> Cellular entry remains disabled in this PR.
//   - Derives STTelephonyStateProvider.isDualSIMEnabled dynamically from the
//     real _slot1SubscriptionContext and _slot2SubscriptionContext populated by
//     idroid-cellular from Android's CellularLink state, and keeps
//     _cachedDualSIMEnabled synchronized.
//   - Clears _cachedRadioModuleDead / indicator suppression flags so SpringBoard
//     displays real single/dual-SIM signal bars and carrier names instead of SOS.
//   - Leaves Control Center status bar layout, scrolling, clipping, and
//     animations completely stock.
#import <Foundation/Foundation.h>
#include <objc/runtime.h>
#include <string.h>

static IMP g_orig_st_init = NULL;

static id safe_get(id obj, const char* key) {
  if (!obj || !key) return nil;
  @try {
    return [obj valueForKey:[NSString stringWithUTF8String:key]];
  } @catch (NSException* e) {
    return nil;
  }
}

static void safe_set(id obj, id val, const char* key) {
  if (!obj || !val || !key) return;
  @try {
    [obj setValue:val forKey:[NSString stringWithUTF8String:key]];
  } @catch (NSException* e) {
    (void)e;
  }
}

static void write_bool_ivar(id obj, const char* ivar_name, BOOL value) {
  if (!obj || !ivar_name) return;
  Ivar iv = class_getInstanceVariable(object_getClass(obj), ivar_name);
  if (!iv) return;
  const char* enc = ivar_getTypeEncoding(iv);
  if (!enc || (enc[0] != 'B' && enc[0] != 'c')) return;
  ptrdiff_t off = ivar_getOffset(iv);
  *((BOOL*)((char*)(__bridge void*)obj + off)) = value ? 1 : 0;
}

static BOOL sync_dual_sim_state(id self) {
  id s1 = safe_get(self, "_slot1SubscriptionContext");
  id s2 = safe_get(self, "_slot2SubscriptionContext");
  BOOL dual = (s1 != nil && s2 != nil);
  write_bool_ivar(self, "_cachedDualSIMEnabled", dual);
  return dual;
}

static BOOL my_isDualSIMEnabled(id self, SEL _cmd) {
  (void)_cmd;
  return sync_dual_sim_state(self);
}

static id my_st_init(id self, SEL _cmd) {
  id r = ((id (*)(id, SEL))g_orig_st_init)(self, _cmd);
  if (r) {
    safe_set(r, @YES, "_containsCellularRadio");
    safe_set(r, @NO, "_cachedRadioModuleDead");
    safe_set(r, @0, "_cachedSuppressesCellDataIndicator");
    safe_set(r, @0, "_cachedSuppressesCellIndicators");
    safe_set(r, @NO, "_suppressesCellDataIndicator");
    sync_dual_sim_state(r);
  }
  return r;
}

__attribute__((constructor)) static void installCellularCompat(void) {
  const char* name = getprogname();
  if (!name || strcmp(name, "SpringBoard") != 0) return;

  Class cls = objc_lookUpClass("STTelephonyStateProvider");
  if (!cls) return;
  Method m = class_getInstanceMethod(cls, sel_registerName("init"));
  if (m) g_orig_st_init = method_setImplementation(m, (IMP)my_st_init);
  Method dm = class_getInstanceMethod(cls, sel_registerName("isDualSIMEnabled"));
  if (dm) method_setImplementation(dm, (IMP)my_isDualSIMEnabled);
}
