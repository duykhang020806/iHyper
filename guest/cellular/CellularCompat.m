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
//   - Control Center scroll-edge clipping: NEVER hides CCUIStatusBar. Keeps
//     carrier names, signal bars, Wi-Fi, and battery visible on both the Home
//     Screen and Control Center, and applies a native dynamic CAGradientLayer
//     scroll-edge fade mask below CCUIStatusBar's live frame on the Control
//     Center scrolling content container (the highest ancestor of each CC
//     UIScrollView that does not contain CCUIHeaderPocketView).
//     Derived strictly from live view geometry (no hardcoded coordinates, no
//     fake overlays, no polling).
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <string.h>

static IMP g_orig_st_init = NULL;
static IMP g_orig_ccui_layout = NULL;
static int g_last_dual_sim_state = -1; // -1 = uninitialized, 0 = single/none, 1 = dual
static BOOL g_cc_hooks_installed = NO;
static __weak id g_last_masked_view = nil;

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

static id find_header_pocket_ancestor(id view) {
  if (!view) return nil;
  Class pocketCls = objc_lookUpClass("CCUIHeaderPocketView");
  if (!pocketCls) return nil;
  SEL selSuperview = sel_registerName("superview");
  id cur = view;
  for (int i = 0; cur && i < 16; ++i) {
    if (is_subclass_of(object_getClass(cur), pocketCls)) {
      return cur;
    }
    if (![cur respondsToSelector:selSuperview]) break;
    cur = ((id (*)(id, SEL))objc_msgSend)(cur, selSuperview);
  }
  return nil;
}

static BOOL is_cc_window(id win) {
  if (!win) return NO;
  const char* winName = class_getName(object_getClass(win));
  if (!winName) return NO;
  return (strstr(winName, "ControlCenter") != NULL ||
          strstr(winName, "CCUI") != NULL);
}

static BOOL is_descendant(id view, id ancestor) {
  if (!view || !ancestor) return NO;
  SEL selDesc = sel_registerName("isDescendantOfView:");
  if (![view respondsToSelector:selDesc]) return NO;
  return ((BOOL (*)(id, SEL, id))objc_msgSend)(view, selDesc, ancestor);
}

static CGRect view_bounds(id view) {
  if (!view) return CGRectZero;
  SEL selBounds = sel_registerName("bounds");
  if (![view respondsToSelector:selBounds]) return CGRectZero;
  return ((CGRect (*)(id, SEL))objc_msgSend)(view, selBounds);
}

static CGRect convert_rect_to_view(id fromView, CGRect rect, id toView) {
  if (!fromView || !toView) return CGRectZero;
  SEL selConv = sel_registerName("convertRect:toView:");
  if (![fromView respondsToSelector:selConv]) return CGRectZero;
  return ((CGRect (*)(id, SEL, CGRect, id))objc_msgSend)(fromView, selConv, rect,
                                                         toView);
}

static void clear_layer_mask(id view) {
  if (!view) return;
  SEL selLayer = sel_registerName("layer");
  if (![view respondsToSelector:selLayer]) return;
  id layer = ((id (*)(id, SEL))objc_msgSend)(view, selLayer);
  if (!layer) return;
  SEL selSetMask = sel_registerName("setMask:");
  if ([layer respondsToSelector:selSetMask]) {
    ((void (*)(id, SEL, id))objc_msgSend)(layer, selSetMask, nil);
  }
}

static void apply_scroll_edge_fade_mask(id targetView, id statusBarView) {
  if (!targetView || !statusBarView) return;
  CGRect tBounds = view_bounds(targetView);
  if (tBounds.size.height <= 1.0 || tBounds.size.width <= 1.0) return;

  CGRect sbInTarget =
      convert_rect_to_view(statusBarView, view_bounds(statusBarView), targetView);
  CGFloat clipTop = CGRectGetMaxY(sbInTarget);

  // Only clip when the header sits inside the upper portion of the container.
  // Otherwise leave the container unmasked (e.g. Home Screen or transitions).
  if (clipTop <= 0.0 || clipTop >= tBounds.size.height * 0.35) {
    clear_layer_mask(targetView);
    if (g_last_masked_view == targetView) g_last_masked_view = nil;
    return;
  }

  SEL selLayer = sel_registerName("layer");
  if (![targetView respondsToSelector:selLayer]) return;
  id layer = ((id (*)(id, SEL))objc_msgSend)(targetView, selLayer);
  if (!layer) return;

  Class gradCls = objc_lookUpClass("CAGradientLayer");
  Class colorCls = objc_lookUpClass("UIColor");
  if (!gradCls || !colorCls) return;

  SEL selMask = sel_registerName("mask");
  id mask = [layer respondsToSelector:selMask]
                ? ((id (*)(id, SEL))objc_msgSend)(layer, selMask)
                : nil;
  if (!mask || !is_subclass_of(object_getClass(mask), gradCls)) {
    SEL selNew = sel_registerName("layer");
    mask = ((id (*)(id, SEL))objc_msgSend)(gradCls, selNew);
    if (!mask) return;
    id clearColor =
        ((id (*)(id, SEL))objc_msgSend)(colorCls, sel_registerName("clearColor"));
    id blackColor =
        ((id (*)(id, SEL))objc_msgSend)(colorCls, sel_registerName("blackColor"));
    SEL selCG = sel_registerName("CGColor");
    id clearCG = (__bridge id)((CGColorRef (*)(id, SEL))objc_msgSend)(
        clearColor, selCG);
    id blackCG = (__bridge id)((CGColorRef (*)(id, SEL))objc_msgSend)(
        blackColor, selCG);
    if (!clearCG || !blackCG) return;
    NSArray* colors = @[ clearCG, clearCG, blackCG, blackCG ];
    ((void (*)(id, SEL, id))objc_msgSend)(mask, sel_registerName("setColors:"),
                                          colors);
    ((void (*)(id, SEL, CGPoint))objc_msgSend)(
        mask, sel_registerName("setStartPoint:"), CGPointMake(0.5, 0.0));
    ((void (*)(id, SEL, CGPoint))objc_msgSend)(
        mask, sel_registerName("setEndPoint:"), CGPointMake(0.5, 1.0));
    ((void (*)(id, SEL, id))objc_msgSend)(layer, sel_registerName("setMask:"),
                                          mask);
  }

  CGFloat h = tBounds.size.height;
  CGFloat fadeBand = (h * 0.015 > 10.0) ? (h * 0.015) : 10.0;
  CGFloat startLoc = clipTop / h;
  CGFloat endLoc = (clipTop + fadeBand) / h;
  if (startLoc < 0.0) startLoc = 0.0;
  if (endLoc > 1.0) endLoc = 1.0;
  if (endLoc <= startLoc) endLoc = startLoc + 0.001;

  ((void (*)(id, SEL, CGRect))objc_msgSend)(mask, sel_registerName("setFrame:"),
                                            tBounds);
  NSArray* locs = @[ @0.0, @(startLoc), @(endLoc), @1.0 ];
  ((void (*)(id, SEL, id))objc_msgSend)(mask, sel_registerName("setLocations:"),
                                        locs);
  g_last_masked_view = targetView;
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

static id find_scroll_content_root_for_header(id pocketView, id statusBarView) {
  if (!pocketView || !statusBarView) return nil;
  SEL selWindow = sel_registerName("window");
  if (![pocketView respondsToSelector:selWindow]) return nil;
  id win = ((id (*)(id, SEL))objc_msgSend)(pocketView, selWindow);
  if (!is_cc_window(win)) return nil;

  Class scrollCls = objc_lookUpClass("UIScrollView");
  if (!scrollCls) return nil;

  // Walk upward from CCUIHeaderPocketView to the shared overlay root that
  // contains both the header pocket and the CC scrolling content container.
  SEL selSuperview = sel_registerName("superview");
  SEL selSubviews = sel_registerName("subviews");
  id overlay = ((id (*)(id, SEL))objc_msgSend)(pocketView, selSuperview);
  if (!overlay || ![overlay respondsToSelector:selSubviews]) return nil;

  for (int depth = 0; overlay && depth < 10; ++depth) {
    CGRect oBounds = view_bounds(overlay);
    NSArray* subs = ((id (*)(id, SEL))objc_msgSend)(overlay, selSubviews);
    if ([subs isKindOfClass:[NSArray class]]) {
      for (id sub in subs) {
        if (sub == pocketView || is_descendant(pocketView, sub)) continue;
        CGRect sBounds = view_bounds(sub);
        // Must be a full-width/full-height CC content container (not a small
        // button/rail or a tiny decorative view).
        if (oBounds.size.width > 1.0 &&
            sBounds.size.width < oBounds.size.width * 0.5)
          continue;
        if (oBounds.size.height > 1.0 &&
            sBounds.size.height < oBounds.size.height * 0.5)
          continue;
        // BFS for a UIScrollView inside this sibling subtree.
        NSMutableArray* queue = [NSMutableArray arrayWithObject:sub];
        BOOL hasScroll = NO;
        for (NSUInteger qi = 0; qi < queue.count && qi < 2048; ++qi) {
          id cur = queue[qi];
          if (is_subclass_of(object_getClass(cur), scrollCls)) {
            CGRect scBounds = view_bounds(cur);
            if (oBounds.size.width <= 1.0 ||
                scBounds.size.width >= oBounds.size.width * 0.5) {
              hasScroll = YES;
              break;
            }
          }
          if ([cur respondsToSelector:selSubviews]) {
            NSArray* children =
                ((id (*)(id, SEL))objc_msgSend)(cur, selSubviews);
            if ([children isKindOfClass:[NSArray class]]) {
              [queue addObjectsFromArray:children];
            }
          }
        }
        if (hasScroll) return sub;
      }
    }
    if (![overlay respondsToSelector:selSuperview]) break;
    overlay = ((id (*)(id, SEL))objc_msgSend)(overlay, selSuperview);
  }
  return nil;
}

static void update_cc_scroll_edge_mask(id statusBarView) {
  id pocket = find_header_pocket_ancestor(statusBarView);
  if (!pocket) return;

  BOOL isExpanded = is_control_center_visible();
  if (!isExpanded) {
    SEL selLeading = sel_registerName("leadingState");
    if ([statusBarView respondsToSelector:selLeading]) {
      long state = ((long (*)(id, SEL))objc_msgSend)(statusBarView, selLeading);
      isExpanded = (state != 0);
    }
  }

  if (!isExpanded) {
    if (g_last_masked_view) {
      clear_layer_mask(g_last_masked_view);
      g_last_masked_view = nil;
    }
    return;
  }

  id contentRoot = find_scroll_content_root_for_header(pocket, statusBarView);
  if (contentRoot) {
    if (g_last_masked_view && g_last_masked_view != contentRoot) {
      clear_layer_mask(g_last_masked_view);
    }
    apply_scroll_edge_fade_mask(contentRoot, statusBarView);
  }
}

static void my_ccui_layout(id self, SEL _cmd) {
  if (g_orig_ccui_layout) {
    ((void (*)(id, SEL))g_orig_ccui_layout)(self, _cmd);
  }
  update_cc_scroll_edge_mask(self);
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

static void invalidate_cc_layout_recursive(id view, Class pocketCls,
                                           Class statusCls, Class scrollCls) {
  if (!view) return;
  Class cls = object_getClass(view);
  SEL selInvalidate = sel_registerName("invalidateIntrinsicContentSize");
  SEL selSetNeeds = sel_registerName("setNeedsLayout");
  SEL selSuperview = sel_registerName("superview");
  SEL selSubviews = sel_registerName("subviews");

  if (statusCls && is_subclass_of(cls, statusCls)) {
    if ([view respondsToSelector:selInvalidate])
      ((void (*)(id, SEL))objc_msgSend)(view, selInvalidate);
    if ([view respondsToSelector:selSetNeeds])
      ((void (*)(id, SEL))objc_msgSend)(view, selSetNeeds);
    if ([view respondsToSelector:selSuperview]) {
      id parent = ((id (*)(id, SEL))objc_msgSend)(view, selSuperview);
      if (parent && [parent respondsToSelector:selSetNeeds])
        ((void (*)(id, SEL))objc_msgSend)(parent, selSetNeeds);
    }
    update_cc_scroll_edge_mask(view);
  } else if (pocketCls && is_subclass_of(cls, pocketCls)) {
    if ([view respondsToSelector:selInvalidate])
      ((void (*)(id, SEL))objc_msgSend)(view, selInvalidate);
    if ([view respondsToSelector:selSetNeeds])
      ((void (*)(id, SEL))objc_msgSend)(view, selSetNeeds);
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

static void schedule_cc_layout_update(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    ensure_cc_status_bar_hooks();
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
    schedule_cc_layout_update();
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
  if (cls) {
    Method m = class_getInstanceMethod(cls, sel_registerName("init"));
    if (m) g_orig_st_init = method_setImplementation(m, (IMP)my_st_init);
    Method dm = class_getInstanceMethod(cls, sel_registerName("isDualSIMEnabled"));
    if (dm) method_setImplementation(dm, (IMP)my_isDualSIMEnabled);
  }

  ensure_cc_status_bar_hooks();
}
