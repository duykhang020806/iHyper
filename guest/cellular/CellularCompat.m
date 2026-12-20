// SPDX-License-Identifier: GPL-3.0-or-later

// Minimal read-only cellular status-bar compatibility adapter loaded ONLY into
// SpringBoard.app via DYLD_INSERT_LIBRARIES (kernel/proc.cpp), following the
// same pattern as guest/maps/MapSnapshot.m (idroid-map-snapshot.dylib).
//
// Strictly scoped:
//   - Does NOT touch Preferences.app or MobileGestalt ("cellular-data",
//     "has-baseband", IMEI, MEID, serial, UDID, IMSI, ICCID are all untouched).
//     The incomplete Settings -> Cellular entry remains disabled in this PR.
//   - Derives STTelephonyStateProvider.isDualSIMEnabled dynamically from the
//     real _slot1SubscriptionContext and _slot2SubscriptionContext populated by
//     idroid-cellular from Android's CellularLink state.
//   - Keeps _cachedDualSIMEnabled synchronized with the live slot count and
//     invalidates Control Center header/status-bar layout on main thread when
//     the single/dual-SIM state transitions (0 <-> 1 <-> 2 SIMs), using native
//     UIKit invalidation (no hardcoded coordinates or pixel offsets).
//   - Clears _cachedRadioModuleDead / indicator suppression flags so SpringBoard
//     displays real single/dual-SIM signal bars and carrier names instead of SOS.
#import <Foundation/Foundation.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <string.h>

static IMP g_orig_st_init = NULL;
static int g_last_dual_sim_state = -1; // -1 = uninitialized, 0 = single/none, 1 = dual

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

static BOOL read_bool_ivar(id obj, const char* ivar_name, BOOL* found) {
  if (found) *found = NO;
  if (!obj || !ivar_name) return NO;
  Ivar iv = class_getInstanceVariable(object_getClass(obj), ivar_name);
  if (!iv) return NO;
  const char* enc = ivar_getTypeEncoding(iv);
  if (!enc || (enc[0] != 'B' && enc[0] != 'c')) return NO;
  if (found) *found = YES;
  ptrdiff_t off = ivar_getOffset(iv);
  return *((BOOL*)((char*)(__bridge void*)obj + off)) != 0;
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

static BOOL is_subclass_of(Class cls, Class target) {
  if (!cls || !target) return NO;
  for (Class c = cls; c; c = class_getSuperclass(c)) {
    if (c == target) return YES;
  }
  return NO;
}

static void invalidate_cc_layout_recursive(id view, Class pocketCls,
                                           Class statusCls, Class scrollCls) {
  if (!view) return;
  Class cls = object_getClass(view);
  SEL selInvalidate = sel_registerName("invalidateIntrinsicContentSize");
  SEL selSetNeeds = sel_registerName("setNeedsLayout");
  SEL selSuperview = sel_registerName("superview");
  SEL selSubviews = sel_registerName("subviews");

  if ((pocketCls && is_subclass_of(cls, pocketCls)) ||
      (statusCls && is_subclass_of(cls, statusCls))) {
    if ([view respondsToSelector:selInvalidate])
      ((void (*)(id, SEL))objc_msgSend)(view, selInvalidate);
    if ([view respondsToSelector:selSetNeeds])
      ((void (*)(id, SEL))objc_msgSend)(view, selSetNeeds);
    if ([view respondsToSelector:selSuperview]) {
      id parent = ((id (*)(id, SEL))objc_msgSend)(view, selSuperview);
      if (parent && [parent respondsToSelector:selSetNeeds])
        ((void (*)(id, SEL))objc_msgSend)(parent, selSetNeeds);
    }
  } else if (scrollCls && is_subclass_of(cls, scrollCls)) {
    if ([view respondsToSelector:selSetNeeds])
      ((void (*)(id, SEL))objc_msgSend)(view, selSetNeeds);
  }

  if (![view respondsToSelector:selSubviews]) return;
  NSArray* subs = ((id (*)(id, SEL))objc_msgSend)(view, selSubviews);
  if (![subs isKindOfClass:[NSArray class]]) return;
  for (id sub in subs) {
    invalidate_cc_layout_recursive(sub, pocketCls, statusCls, scrollCls);
  }
}

static void schedule_cc_layout_invalidation(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    Class appCls = objc_lookUpClass("UIApplication");
    if (!appCls) return;
    SEL selShared = sel_registerName("sharedApplication");
    if (![appCls respondsToSelector:selShared]) return;
    id app = ((id (*)(id, SEL))objc_msgSend)(appCls, selShared);
    if (!app) return;

    Class pocketCls = objc_lookUpClass("CCUIHeaderPocketView");
    Class statusCls = objc_lookUpClass("CCUIStatusBar");
    Class scrollCls = objc_lookUpClass("UIScrollView");
    if (!pocketCls && !statusCls) return;

    SEL selScenes = sel_registerName("connectedScenes");
    SEL selWindows = sel_registerName("windows");
    if ([app respondsToSelector:selScenes]) {
      NSSet* scenes = ((id (*)(id, SEL))objc_msgSend)(app, selScenes);
      for (id scene in scenes) {
        if (![scene respondsToSelector:selWindows]) continue;
        NSArray* wins = ((id (*)(id, SEL))objc_msgSend)(scene, selWindows);
        for (id win in wins) {
          invalidate_cc_layout_recursive(win, pocketCls, statusCls, scrollCls);
        }
      }
    }
  });
}

static BOOL sync_dual_sim_state(id self) {
  id s1 = safe_get(self, "_slot1SubscriptionContext");
  id s2 = safe_get(self, "_slot2SubscriptionContext");
  BOOL dual = (s1 != nil && s2 != nil);

  BOOL found = NO;
  BOOL cached = read_bool_ivar(self, "_cachedDualSIMEnabled", &found);
  if (found && cached != dual) {
    write_bool_ivar(self, "_cachedDualSIMEnabled", dual);
  }

  int state = dual ? 1 : 0;
  int prev = __atomic_exchange_n(&g_last_dual_sim_state, state, __ATOMIC_ACQ_REL);
  if (prev != state) {
    schedule_cc_layout_invalidation();
  }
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
