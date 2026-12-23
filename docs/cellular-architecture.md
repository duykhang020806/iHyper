# Native Cellular & Dual-SIM Architecture (`CellularLink`, Read-Only)

## 1. Root Cause Why Native iOS Cellular UI Is Absent
Verified against `tiann/iDroid` `upstream/main`:
1. **`tools/fwprep/launchd.go`** disables `com.apple.CommCenter`, `com.apple.CommCenterMobileHelper`, and `com.apple.telephonyutilities.callservicesd`.
2. **`tools/fwprep/registry.go`** drops the `baseband` device-tree node so `launchd` does not stall waiting for a physical Apple baseband.

Without cellular state published to SpringBoard, iPhone guests show no cellular signal bars or carrier names despite Android providing Internet access.

## 2. Implemented Architecture (iPhone-Only, Read-Only, Zero Sensitive IDs)
- **Android Host (`app/src/dev/idroid/panel/CellularLink.java`, `CellularMapping.java`, `SettingsActivity.java`, `app/res/values/cellular.xml`):**
  - Strictly **opt-in and off by default**: exposed as a **Cellular status** toggle under Settings → Hardware and permissions (indexed in Settings search) on `Device.PHONE && PackageManager.FEATURE_TELEPHONY` only.
  - Requests `READ_PHONE_STATE` **only** when the user explicitly turns the toggle on — never automatically at application startup.
  - When permanently denied, offers a dialog opening Android's app settings page (`Settings.ACTION_APPLICATION_DETAILS_SETTINGS`).
  - Turning the toggle off or revoking `READ_PHONE_STATE` immediately stops all listeners, clears cached slot state, deletes `StatusBarOverrides.archive` (when turning off), and publishes an empty unavailable `'IDCL'` report to clear stale bars.
  - If `READ_PHONE_STATE` is revoked and later granted again in Android Settings while the toggle preference remains on, `onPermissionChanged()` restarts monitoring.
  - Uses `Context.RECEIVER_EXPORTED` on API 33+ for default data/voice subscription broadcasts (which originate from the phone process, not the system UID).
  - Preserves Android 11 (API 30) 5G display overrides across legacy `onDataConnectionStateChanged` and `updateServiceState` callbacks via per-slot `hasDisplayInfo` + `displayOverride`.
  - Serializes `publish()` and `shutdown()` clear under the same lock so a retired session cannot overwrite the cleared state.
  - Event-driven via `SubscriptionManager.OnSubscriptionsChangedListener` (dispatched on the main `Looper` executor for API 30+), `TelephonyCallback` (API 31+), `PhoneStateListener` fallback (API 26–30), `ConnectivityManager.NetworkCallback`, and protected system broadcasts.
  - **Privacy boundary:** never reads IMSI, ICCID, IMEI, MSISDN/phone number, cell ID, or LAC/TAC.
  - Multiplexed onto the existing `battery.sock` Unix socket via `BatteryLink.post(app, record)` (`'IDCL'`, filtered to `Device.PHONE` only).
- **`ikernel` (`kernel/cellular.{h,cpp}`, `kernel/hostlink.cpp`, `kernel/bsd_sysctl.cpp`):**
  - Fixed-size little-endian `'IDCL'` (`0x4c434449`) record: 4-byte magic + 184-byte `Report` (`SimSlot[2]`, 80 bytes each).
  - Strict bounds validation (`valid_report()`) before publishing into `shm::alloc` shared state with generation counter + `shm::wake_all`.
  - Exposes read-only `net.idroid.cellular` and blocking `net.idroid.cellular.wait` (`ENOENT` outside `identity::phone()`, `EPERM` when `euid != 0`).
- **Guest Daemon (`guest/cellular/idroid-cellular.m`, `tools/fwprep/launchd.go`, `app/src/dev/idroid/panel/GuestFiles.java`):**
  - Installed **only** on `Device.PHONE` when the Cellular setting is enabled; removed when disabled so stock upstream iOS behavior is completely unchanged (no SOS, Searching, or dots).
  - Deletes `/var/mobile/Library/SpringBoard/StatusBarOverrides.archive` before every iOS startup and when disabling the setting so stale overrides cannot persist across restarts.
  - Uses iOS's native `STStatusBarOverridesStatusDomainPublisher` (`SystemStatus.framework`) with entitlement `com.apple.systemstatus.publisher.domains` = `["status-bar-overrides"]`.
  - Populates `cellularEntry` and `secondaryCellularEntry` with `STStatusBarDataCellularEntry` (`status = 5`, signal bars in `displayValue`, carrier name in `string`, network technology in `type`: `11` for `5G+` and `6` for `LTE` verified on Pixel 6; 2G/3G values pending device verification).
  - Blocks in `net.idroid.cellular.wait` (0% idle CPU) and publishes live updates without replacing CommCenter, patching CoreTelephony, modifying `MobileGestalt`, injecting into `SpringBoard`, or touching `kernel/proc.cpp`.

## 3. Scope & Remaining Limitations
- **Read-only only:** no voice calling, emergency calling, SMS, Personal Hotspot, satellite, or mobile-data/default-SIM write controls.
- **Control Center Cellular button:** stays grey, matching upstream `main` (accepted by the maintainer).
- **`Settings → Cellular`:** excluded; `Preferences.app` and `MobileGestalt` are untouched.
- **Live publishing validation:** archive-based rendering was verified on Pixel 6 by `@tiann`; live publishing from `idroid-cellular` via `STStatusBarOverridesStatusDomainPublisher` must be verified on a physical device.
