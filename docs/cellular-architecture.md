# Native Cellular & Dual-SIM Architecture (`CellularLink`, Read-Only)

## 1. Root Cause Why Native iOS Cellular UI Is Absent
Verified against `tiann/iDroid` `upstream/main`:
1. **`tools/fwprep/launchd.go`** disables `com.apple.CommCenter`, `com.apple.CommCenterMobileHelper`, and `com.apple.telephonyutilities.callservicesd`.
2. **`tools/fwprep/registry.go`** drops the `baseband` device-tree node so `launchd` does not stall waiting for a physical Apple baseband.

Without a `com.apple.commcenter.coretelephony.xpc` / `com.apple.commcenter.xpc` Mach service, `SpringBoard` and `ControlCenter` report no cellular service despite Android providing Internet access.

## 2. Implemented Architecture (iPhone-Only, Read-Only, Zero Sensitive IDs)
- **Android Host (`app/src/dev/idroid/panel/CellularLink.java`, `SettingsActivity.java`, `app/res/values/cellular.xml`):**
  - Strictly **opt-in and off by default**: exposed as a **Cellular status** toggle under Settings → Hardware and permissions (indexed in Settings search) on `Device.PHONE && PackageManager.FEATURE_TELEPHONY` only.
  - Requests `READ_PHONE_STATE` **only** when the user explicitly turns the toggle on — never automatically at application startup (so approximate-location pre-grants never affect the Phone prompt).
  - Turning the toggle off or revoking `READ_PHONE_STATE` immediately stops all listeners, clears cached slot state, and publishes an empty unavailable `'IDCL'` report to clear stale bars in iOS.
  - Tracks default data/voice subscription IDs independently of subscription membership, preserves existing slot readings when a subscription refreshes unchanged, and classifies `NETWORK_TYPE_NR` (`20`) as 5G starting at Android 10 (API 29).
  - Lifecycle tied directly to `Kernel.java` alongside `WifiLink` (start on boot/reattach; stop on shutdown, device switch, deletion, unexpected exit, and `MainActivity` setup redirect). Stale callbacks from stopped sessions are discarded via `sessionGen` and `!started`.
  - Event-driven via `SubscriptionManager.OnSubscriptionsChangedListener` (dispatched on the main `Looper` executor for API 30+), `TelephonyCallback` (API 31+, `SignalStrengthsListener` / `ServiceStateListener` / `DisplayInfoListener`), `PhoneStateListener` fallback (API 26–30, including `LISTEN_DATA_CONNECTION_STATE` and `getDataNetworkType()`/`getNetworkType()` mapping), `ConnectivityManager.NetworkCallback`, and `Intent.ACTION_AIRPLANE_MODE_CHANGED`.
  - Guards `SignalStrength.getCellSignalStrengths()` with `Build.VERSION.SDK_INT >= 29`.
  - **Privacy boundary:** never reads IMSI, ICCID, IMEI, MSISDN/phone number, cell ID, or LAC/TAC.
  - Multiplexed onto the existing `battery.sock` Unix socket via `BatteryLink.post(app, record)` (`'IDCL'`, filtered to `Device.PHONE` only).
- **`ikernel` (`kernel/cellular.{h,cpp}`, `kernel/hostlink.cpp`, `kernel/bsd_sysctl.cpp`):**
  - Fixed-size little-endian `'IDCL'` (`0x4c434449`) record: 4-byte magic + 184-byte `Report` (`SimSlot[2]`, 80 bytes each).
  - Strict bounds validation (`valid_report()`) before publishing into `shm::alloc` shared state with generation counter + `shm::wake_all`.
  - Exposes read-only `net.idroid.cellular` and blocking `net.idroid.cellular.wait` (`ENOENT` outside `identity::phone()`, `EPERM` when `euid != 0`).
  - `wait_for_change()` samples `wake` before checking `generation` in a finite `CLOCK_BOOTTIME` deadline loop (matching `kernel/sensors.cpp`) so concurrent updates cannot be missed.
- **Guest Daemon (`guest/cellular/idroid-cellular.m`, `tools/fwprep/launchd.go`):**
  - Read-only `CoreTelephony` XPC compatibility daemon serving `com.apple.commcenter.coretelephony.xpc` (NSXPC) and `com.apple.commcenter.xpc` (raw XPC).
  - Blocks in `net.idroid.cellular.wait` (0% idle CPU) and pushes live updates to both NSXPC clients (`CoreTelephonyClientDelegateProxyInterface`) and registered raw `kCTEventIndicatorSignalStrength` subscribers (removed on peer disconnect/error).
  - Unset default voice slot (`-1`) returns `nil` consistently across `CTXPCGetDefaultVoiceRequest` and `getUserDefaultVoiceSubscriptionContext`.
  - `make_signal_strength()` honors airplane mode (reporting `0` bars consistently with raw XPC); context-free raw XPC queries pick the default data slot if present, else the first present slot.
  - Unsupported CoreTelephony requests with explicit typed handlers (including `setAssertionForConnectionType:enable:completion:`, `v16@?0@8`) return `ENOTSUP` / `NO` / `nil`; unknown reply-bearing selectors invalidate the `NSXPCConnection` cleanly via `protocol_signature_for_selector()` (without guessing `NSError*` positions).
  - Private `CoreTelephony` interface names and raw indicator keys (`kCTEventIndicatorSignalStrength`, `kCTIndicatorsGradedSignalStrength`, `kCTIndicatorsSignalStrengthDisplayValue`, `kCTIndicatorsSignalStrengthMaxDisplayValue`, `kCTIndicatorsRawSignalStrength`) were observed on iOS 27.2.1 (`24B156`).
- **SpringBoard Adapter (`guest/cellular/CellularCompat.m`, `kernel/proc.cpp`):**
  - Loaded **only** into iPhone `SpringBoard.app` via `DYLD_INSERT_LIBRARIES`.
  - Derives `STTelephonyStateProvider.isDualSIMEnabled` from live `_slot1SubscriptionContext` / `_slot2SubscriptionContext`, syncs `_cachedDualSIMEnabled`, and clears `_cachedRadioModuleDead` / suppression flags so SpringBoard renders real bars instead of `SOS`.
  - Leaves Control Center layout, `CCUIStatusBar`, scrolling, clipping, and animations completely stock.

## 3. Scope & Remaining Limitations
- **Read-only only:** no voice calling, emergency calling, SMS, Personal Hotspot, satellite, or mobile-data/default-SIM write controls.
- **`Settings → Cellular` excluded:** `Preferences.app` and `MobileGestalt` are untouched; the subpage currently freezes `Preferences.app` on a separate experimental branch.
- **Consolidation:** Incorporates the opt-in Settings UX and `KNOWN-ISSUES.md` / `docs/building.md` updates from `#4457` (by `@barnabe-jouanard`), keeping a single cellular bridge (`'IDCL'` over `battery.sock`) and single CommCenter daemon with simultaneous Dual-SIM support.
