# Native Cellular & Dual-SIM Architecture (`CellularLink`, Phase 1)

## 1. Root Cause Why Native iOS Cellular UI Is Absent Today
Verified against `tiann/iDroid` `upstream/main` (`225b97ce`):
1. **`tools/fwprep/launchd.go:175-177`** explicitly disables:
   - `com.apple.CommCenter`
   - `com.apple.CommCenterMobileHelper`
   - `com.apple.telephonyutilities.callservicesd`
2. **`tools/fwprep/registry.go:526-529`** drops the `baseband` device-tree node so `launchd` treats the guest as a Wi-Fi-only device instead of stalling waiting for a physical Apple baseband.

Because `CommCenter` is disabled and there is no `com.apple.commcenter.coretelephony.xpc` Mach service, `SpringBoard`, `Preferences`, and `ControlCenter` all see a non-cellular device (no signal bars, no **Cellular / Mobile Data** row in Settings, no cellular tile state).

## 2. Phase 1 Implemented Bridge (Read-Only, Event-Driven, Zero Sensitive IDs)
Following `BatteryLink` / `LocationLink` conventions:
- **Android Host (`app/src/dev/idroid/panel/CellularLink.java`):**
  - Event-driven via `SubscriptionManager.OnSubscriptionsChangedListener`, `TelephonyCallback` (API 31+, `SignalStrengthsListener` / `ServiceStateListener` / `DisplayInfoListener` for **4G/LTE/5G**), `PhoneStateListener` fallback (API 26–30), `ConnectivityManager.NetworkCallback` (cellular vs Wi-Fi active transport), and `Intent.ACTION_AIRPLANE_MODE_CHANGED`.
  - **Zero polling**, **zero privileged APIs**.
  - **Privacy boundary:** never reads IMSI, ICCID, IMEI, MSISDN/phone number, cell ID, or LAC/TAC.
  - Optional `READ_PHONE_STATE` permission (`app/AndroidManifest.xml`, `hardware.telephony required="false"`). Gracefully reports `permission_granted=0` and transport/airplane flags if denied.
  - Multiplexed onto the existing `battery.sock` Unix socket via `BatteryLink.post(app, record)` (`SO_PEERCRED` UID checked, automatic reconnect, zero extra listener thread).
- **`ikernel` (`kernel/cellular.h`, `kernel/cellular.cpp`, `kernel/hostlink.cpp`, `kernel/main.cpp`):**
  - Fixed-size little-endian `'IDCL'` (`0x4c434449`) record: 4-byte magic + **184-byte `Report`** (`SimSlot[2]`, 80 bytes each).
  - Strict bounds validation (`valid_report()`) before storing into `shm::alloc` shared state with generation counter + `shm::wake_all` (0% idle CPU).

## 3. Remaining Blockers (Honest Scope — Not Faked)
1. **Native iOS Guest UI (SpringBoard bars, Settings → Cellular, Control Center tile):**
   - Requires implementing a minimal `com.apple.commcenter.coretelephony.xpc` Mach service compatible with iOS 27's private `CoreTelephony` XPC protocol plus matching `MobileGestalt` (`cellular-telephony`) capabilities so `SpringBoard` / `STTelephonyStateProvider` / `Preferences` consume `kernel/cellular` state natively — **without** pretending an Apple baseband exists and **without** drawing a fake status bar overlay.
2. **Phase 2 Cellular Controls (Mobile Data toggle / Default Data SIM switching):**
   - On standard non-root Android, `TelephonyManager.setDataEnabled()` and switching default data subscriptions require privileged `MODIFY_PHONE_STATE` / carrier / system permissions. Standard apps cannot toggle mobile data or switch active data SIM directly.
