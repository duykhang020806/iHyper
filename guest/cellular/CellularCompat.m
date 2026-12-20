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
//   - Control Center layout: NEVER hides CCUIStatusBar. While Control Center is
//     open on iOS 27.2.1, falls back to the native single-line header
//     (default data SIM, signal bars, Wi-Fi, battery) to avoid the two-line
//     expanded header mismatch, while preserving native stacked Dual-SIM
//     indicators on the Home Screen, Lock Screen, and inside apps.
//   - Native layout invalidation only (no hardcoded coordinates, no fixed pixel
//     offsets, no cosmetic overlays, no polling).
#import <Foundation/Foundation.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <string.h>

static IMP g_orig_st_init = NULL;
static IMP g_orig_ccui_layout = NULL;
static int g_last_dual_sim_state = -1; // -1 = uninitialized, 0 = single/none, 1 = dual
static int g_cc_is_open = 0;           // 1 while Control Center expanded header is active
static __weak id g_st_provider = nil;
static BOOL g_cc_hooks_installed = NO;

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

static BOOL is_inside_cc_header(id view) {
  if (!view) return NO;
  Class pocketCls = objc_lookUpClass("CCUIHeaderPocketView");
  if (!pocketCls) return NO;

  BOOL hasPocket = NO;
  SEL selSuperview = sel_registerName("superview");
  id cur = view;
  for (int i = 0; cur && i < 16; ++i) {
    if (is_subclass_of(object_getClass(cur), pocketCls)) {
      hasPocket = YES;
      break;
    }
    if (![cur respondsToSelector:selSuperview]) break;
    cur = ((id (*)(id, SEL))objc_msgSend)(cur, selSuperview);
  }
  if (!hasPocket) return NO;

  SEL selWindow = sel_registerName("window");
  if (![view respondsToSelector:selWindow]) return NO;
  id win = ((id (*)(id, SEL))objc_msgSend)(view, selWindow);
  if (!win) return NO;
  const char* winName = class_getName(object_getClass(win));
  if (!winName) return NO;
  return (strstr(winName, "ControlCenter") != NULL ||
          strstr(winName, "CCUI") != NULL);
}

static BOOL is_control_center_visible(void) {
  Class ccCls = objc_lookUpClass("SBControlCenterController");
  if (!ccCls) return NO;
  SEL selShared = sel_registerName("sharedInstanceIfExists");
  if (![ccCls respondsToSelector:selShared]) return NO;
  id cc = ((id (*)(id, SEL))objc_msgSend)(ccCls, selShared);
  if (!cc) return NO;
  static const char* kSels[] = {"isPresentedOrTransitioning", "isPresented",
                                "isVisible", "isPresenting"};
  for (size_t i = 0; i < sizeof(kSels) / sizeof(kSels[0]); ++i) {
    SEL s = sel_registerName(kSels[i]);
    if ([cc respondsToSelector:s] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(cc, s)) {
      return YES;
    }
  }
  return NO;
}

static BOOL is_cc_status_bar_expanded_leading(id view) {
  if (!view) return NO;
  SEL selLeading = sel_registerName("leadingState");
  if (![view respondsToSelector:selLeading]) return NO;
  long state = ((long (*)(id, SEL))objc_msgSend)(view, selLeading);
  return state != 0;
}

static BOOL sync_dual_sim_state(id self) {
  id s1 = safe_get(self, "_slot1SubscriptionContext");
  id s2 = safe_get(self, "_slot2SubscriptionContext");
  BOOL realDual = (s1 != nil && s2 != nil);
  BOOL ccOpen = __atomic_load_n(&g_cc_is_open, __ATOMIC_ACQUIRE) != 0;
  BOOL effectiveDual = realDual && !ccOpen;

  BOOL found = NO;
  BOOL cached = read_bool_ivar(self, "_cachedDualSIMEnabled", &found);
  if (found && cached != effectiveDual) {
    write_bool_ivar(self, "_cachedDualSIMEnabled", effectiveDual);
  }
  return effectiveDual;
}

static void invalidate_cc_layout_recursive(id view, Class pocketCls,
                                           Class statusCls, Class scrollCls) {
  if (!view) return;
  Class cls = object_getClass(view);
  SEL selInvalidate = sel_registerName("invalidateIntrinsicContentSize");
  SEL selSetNeeds = sel_registerName("setNeedsLayout");
  SEL selSuperview = sel_registerName("superview");
  SEL selSubviews = sel_registerName("subviews");

  if ((statusCls && is_subclass_of(cls, statusCls)) ||
      (pocketCls && is_subclass_of(cls, pocketCls))) {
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

static void ensure_cc_status_bar_hooks(void);

static void schedule_cc_layout_update(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    ensure_cc_status_bar_hooks();
    if (g_st_provider) {
      sync_dual_sim_state(g_st_provider);
    }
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

static void my_ccui_layout(id self, SEL _cmd) {
  if (is_inside_cc_header(self)) {
    int nowOpen =
        (is_control_center_visible() || is_cc_status_bar_expanded_leading(self))
            ? 1
            : 0;
    int prev = __atomic_exchange_n(&g_cc_is_open, nowOpen, __ATOMIC_ACQ_REL);
    if (prev != nowOpen && g_st_provider) {
      sync_dual_sim_state(g_st_provider);
      SEL selInvalidate = sel_registerName("invalidateIntrinsicContentSize");
      if ([self respondsToSelector:selInvalidate])
        ((void (*)(id, SEL))objc_msgSend)(self, selInvalidate);
    }
  }
  if (g_orig_ccui_layout) {
    ((void (*)(id, SEL))g_orig_ccui_layout)(self, _cmd);
  }
}

static void install_class_override(Class cls, SEL sel, IMP newImp,
                                   IMP* origOut) {
  if (!cls || !sel || !newImp || !origOut) return;
  Method m = class_getInstanceMethod(cls, sel);
  if (!m) return;
  IMP prev = method_getImplementation(m);
  const char* types = method_getTypeEncoding(m);
  if (class_addMethod(cls, sel, newImp, types)) {
    *origOut = prev;
  } else {
    *origOut = method_setImplementation(m, newImp);
  }
}

static void ensure_cc_status_bar_hooks(void) {
  if (__atomic_load_n(&g_cc_hooks_installed, __ATOMIC_ACQUIRE)) return;
  Class ccStatusCls = objc_lookUpClass("CCUIStatusBar");
  if (!ccStatusCls) return;
  if (__atomic_exchange_n(&g_cc_hooks_installed, YES, __ATOMIC_ACQ_REL)) return;
  install_class_override(ccStatusCls, sel_registerName("layoutSubviews"),
                         (IMP)my_ccui_layout, &g_orig_ccui_layout);
}

static BOOL my_isDualSIMEnabled(id self, SEL _cmd) {
  (void)_cmd;
  g_st_provider = self;
  id s1 = safe_get(self, "_slot1SubscriptionContext");
  id s2 = safe_get(self, "_slot2SubscriptionContext");
  BOOL realDual = (s1 != nil && s2 != nil);
  int state = realDual ? 1 : 0;
  int prev = __atomic_exchange_n(&g_last_dual_sim_state, state, __ATOMIC_ACQ_REL);
  if (prev != state) {
    schedule_cc_layout_update();
  }
  return sync_dual_sim_state(self);
}

static id my_st_init(id self, SEL _cmd) {
  id r = ((id (*)(id, SEL))g_orig_st_init)(self, _cmd);
  if (r) {
    g_st_provider = r;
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
  if (cls) {
    Method m = class_getInstanceMethod(cls, sel_registerName("init"));
    if (m) g_orig_st_init = method_setImplementation(m, (IMP)my_st_init);
    Method dm = class_getInstanceMethod(cls, sel_registerName("isDualSIMEnabled"));
    if (dm) method_setImplementation(dm, (IMP)my_isDualSIMEnabled);
  }

  ensure_cc_status_bar_hooks();
}
