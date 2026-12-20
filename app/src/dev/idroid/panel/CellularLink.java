// SPDX-License-Identifier: GPL-3.0-or-later

package dev.idroid.panel;

import android.Manifest;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.os.Build;
import android.provider.Settings;
import android.telephony.PhoneStateListener;
import android.telephony.ServiceState;
import android.telephony.SignalStrength;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;
import android.telephony.TelephonyDisplayInfo;
import android.telephony.TelephonyManager;
import android.util.Log;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Executor;

/**
 * Read-only Dual-SIM cellular state bridge from Android Host to ikernel (kernel/cellular.h)
 * over the existing multiplexed battery link (BatteryLink.post, magic 'IDCL').
 *
 * Event-driven only (zero polling):
 *   - SubscriptionManager.OnSubscriptionsChangedListener (0, 1, or 2 active SIMs)
 *   - TelephonyCallback (API 31+) or PhoneStateListener (API 26-30) per active subscription
 *   - ConnectivityManager.NetworkCallback (cellular vs Wi-Fi active transport)
 *   - BroadcastReceiver for Intent.ACTION_AIRPLANE_MODE_CHANGED
 *
 * Privacy boundary: never reads IMSI, ICCID, IMEI, MSISDN/phone number, cell ID, or LAC/TAC.
 */
final class CellularLink {
    private static final String TAG = "iDroid";
    static final int MAGIC = 0x4c434449;  // 'IDCL'
    static final int VERSION = 1;
    static final int MAX_SIMS = 2;
    static final int MAX_CARRIER_BYTES = 64;
    static final int SLOT_BYTES = 80;
    static final int RECORD_BYTES = 4 + 24 + MAX_SIMS * SLOT_BYTES;  // 188 bytes

    // Report::flags bits (matching kernel/cellular.h).
    static final int FLAG_PERMISSION_GRANTED = 1;
    static final int FLAG_AIRPLANE_MODE = 1 << 1;
    static final int FLAG_MOBILE_DATA_ENABLED = 1 << 2;
    static final int FLAG_CELLULAR_ACTIVE = 1 << 3;
    static final int FLAG_WIFI_ACTIVE = 1 << 4;

    // SimSlot::sim_state values.
    static final byte SIM_UNKNOWN = 0;
    static final byte SIM_ABSENT = 1;
    static final byte SIM_READY = 2;
    static final byte SIM_LOCKED = 3;
    static final byte SIM_ERROR = 4;

    // SimSlot::network_tech values.
    static final byte TECH_NONE = 0;
    static final byte TECH_2G = 1;
    static final byte TECH_3G = 2;
    static final byte TECH_4G = 3;
    static final byte TECH_5G = 4;

    // SimSlot::service_state values.
    static final byte SERVICE_IN_SERVICE = 0;
    static final byte SERVICE_OUT_OF_SERVICE = 1;
    static final byte SERVICE_EMERGENCY_ONLY = 2;
    static final byte SERVICE_POWER_OFF = 3;

    private static CellularLink instance;

    private static final class SlotState {
        int subId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
        boolean present;
        byte simState = SIM_ABSENT;
        byte signalLevel;
        byte networkTech = TECH_NONE;
        byte serviceState = SERVICE_OUT_OF_SERVICE;
        boolean roaming;
        boolean isDataSim;
        int dbm;
        String carrier = "";
    }

    private final Context app;
    private final Object lock = new Object();
    private final SlotState[] slots = {new SlotState(), new SlotState()};
    private final Map<Integer, Object> callbacks = new HashMap<>();
    private final Executor executor;
    private boolean started;
    private boolean airplaneMode;
    private boolean mobileDataEnabled;
    private boolean cellularActive;
    private boolean wifiActive;
    private int activeSimCount;
    private int defaultDataSlot = -1;
    private int defaultVoiceSlot = -1;
    private SubscriptionManager.OnSubscriptionsChangedListener subListener;
    private ConnectivityManager.NetworkCallback netCallback;
    private BroadcastReceiver receiver;
    private static final String ASKED = "cellular-phone-state-asked";
    static final int REQUEST = 42;

    private CellularLink(Context c) {
        app = c;
        if (Build.VERSION.SDK_INT >= 28) {
            executor = c.getMainExecutor();
        } else {
            final android.os.Handler mainHandler =
                    new android.os.Handler(android.os.Looper.getMainLooper());
            executor = mainHandler::post;
        }
    }

    private static boolean supported(Context c) {
        return Device.current(c) == Device.PHONE
                && c.getPackageManager().hasSystemFeature(PackageManager.FEATURE_TELEPHONY);
    }

    static synchronized void start(Context c) {
        if (!supported(c)) return;
        if (instance == null) instance = new CellularLink(c.getApplicationContext());
        instance.begin();
    }

    /** Asks once for optional READ_PHONE_STATE on telephony-capable iPhones; denial is remembered cleanly. */
    static void ask(android.app.Activity a) {
        if (!supported(a)) return;
        if (hasReadPhoneState(a)) return;
        android.content.SharedPreferences prefs = a.getSharedPreferences("panel", Context.MODE_PRIVATE);
        if (prefs.getBoolean(ASKED, false)) return;
        prefs.edit().putBoolean(ASKED, true).apply();
        a.requestPermissions(new String[] {Manifest.permission.READ_PHONE_STATE}, REQUEST);
    }

    /** Refreshes an already-active session after permission changes; never restarts a stopped guest. */
    static void onPermissionChanged(Context c) {
        if (!supported(c)) return;
        CellularLink link;
        synchronized (CellularLink.class) {
            link = instance;
        }
        if (link == null) return;
        synchronized (link.lock) {
            if (!link.started) return;
        }
        link.executor.execute(() -> {
            synchronized (link.lock) {
                if (!link.started) return;
            }
            link.refreshAirplaneMode();
            link.refreshMobileDataEnabled();
            link.registerSubscriptionsListener();
            link.refreshSubscriptions();
            link.publish();
        });
    }

    static boolean hasReadPhoneState(Context c) {
        return c.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                == PackageManager.PERMISSION_GRANTED;
    }

    private void begin() {
        synchronized (lock) {
            if (started) return;
            started = true;
        }
        registerAirplaneReceiver();
        registerNetworkCallback();
        refreshAirplaneMode();
        refreshMobileDataEnabled();
        registerSubscriptionsListener();
        refreshSubscriptions();
        publish();
    }

    private void registerAirplaneReceiver() {
        receiver = new BroadcastReceiver() {
            @Override
            public void onReceive(Context context, Intent intent) {
                refreshAirplaneMode();
                publish();
            }
        };
        IntentFilter filter = new IntentFilter(Intent.ACTION_AIRPLANE_MODE_CHANGED);
        if (Build.VERSION.SDK_INT >= 33) {
            app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED);
        } else {
            app.registerReceiver(receiver, filter);
        }
    }

    private void refreshAirplaneMode() {
        boolean on = Settings.Global.getInt(app.getContentResolver(),
                Settings.Global.AIRPLANE_MODE_ON, 0) != 0;
        synchronized (lock) {
            airplaneMode = on;
        }
    }

    private void refreshMobileDataEnabled() {
        boolean on = false;
        try {
            TelephonyManager tm = app.getSystemService(TelephonyManager.class);
            if (tm != null && hasReadPhoneState(app)) {
                int dataSub = SubscriptionManager.getDefaultDataSubscriptionId();
                TelephonyManager dataTm = dataSub != SubscriptionManager.INVALID_SUBSCRIPTION_ID
                        ? tm.createForSubscriptionId(dataSub) : tm;
                on = dataTm.isDataEnabled();
            } else {
                on = Settings.Global.getInt(app.getContentResolver(), "mobile_data", 0) != 0;
            }
        } catch (RuntimeException e) {
            on = Settings.Global.getInt(app.getContentResolver(), "mobile_data", 0) != 0;
        }
        synchronized (lock) {
            mobileDataEnabled = on;
        }
    }

    private void registerNetworkCallback() {
        ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
        if (cm == null) return;
        NetworkRequest req = new NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .build();
        netCallback = new ConnectivityManager.NetworkCallback() {
            @Override
            public void onAvailable(Network network) {
                refreshActiveTransports(cm);
            }

            @Override
            public void onLost(Network network) {
                refreshActiveTransports(cm);
            }

            @Override
            public void onCapabilitiesChanged(Network network, NetworkCapabilities caps) {
                refreshActiveTransports(cm);
            }
        };
        try {
            cm.registerNetworkCallback(req, netCallback);
            refreshActiveTransports(cm);
        } catch (RuntimeException e) {
            Log.w(TAG, "cellular: network callback unavailable: " + e.getMessage());
        }
    }

    private void refreshActiveTransports(ConnectivityManager cm) {
        boolean cell = false;
        boolean wifi = false;
        try {
            Network active = cm.getActiveNetwork();
            if (active != null) {
                NetworkCapabilities caps = cm.getNetworkCapabilities(active);
                if (caps != null) {
                    cell = caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR);
                    wifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI);
                }
            }
        } catch (RuntimeException ignored) {
        }
        synchronized (lock) {
            cellularActive = cell;
            wifiActive = wifi;
        }
        refreshMobileDataEnabled();
        publish();
    }

    private void registerSubscriptionsListener() {
        if (!hasReadPhoneState(app)) return;
        synchronized (lock) {
            if (subListener != null) return;
        }
        SubscriptionManager sm = app.getSystemService(SubscriptionManager.class);
        if (sm == null) return;
        SubscriptionManager.OnSubscriptionsChangedListener listener =
                new SubscriptionManager.OnSubscriptionsChangedListener() {
            @Override
            public void onSubscriptionsChanged() {
                refreshMobileDataEnabled();
                refreshSubscriptions();
                publish();
            }
        };
        try {
            if (Build.VERSION.SDK_INT >= 30) {
                sm.addOnSubscriptionsChangedListener(executor, listener);
            } else {
                sm.addOnSubscriptionsChangedListener(listener);
            }
            synchronized (lock) {
                subListener = listener;
            }
        } catch (RuntimeException e) {
            Log.w(TAG, "cellular: subscription listener unavailable: " + e.getMessage());
        }
    }

    private void refreshSubscriptions() {
        if (!hasReadPhoneState(app)) {
            synchronized (lock) {
                activeSimCount = 0;
                defaultDataSlot = -1;
                defaultVoiceSlot = -1;
                for (SlotState s : slots) {
                    s.present = false;
                    s.simState = SIM_UNKNOWN;
                    s.signalLevel = 0;
                    s.networkTech = TECH_NONE;
                    s.serviceState = SERVICE_OUT_OF_SERVICE;
                    s.roaming = false;
                    s.isDataSim = false;
                    s.dbm = 0;
                    s.carrier = "";
                }
            }
            return;
        }
        SubscriptionManager sm = app.getSystemService(SubscriptionManager.class);
        TelephonyManager tm = app.getSystemService(TelephonyManager.class);
        if (sm == null || tm == null) return;
        List<SubscriptionInfo> active;
        try {
            active = sm.getActiveSubscriptionInfoList();
        } catch (RuntimeException e) {
            Log.w(TAG, "cellular: cannot list subscriptions: " + e.getMessage());
            return;
        }
        int dataSubId = SubscriptionManager.getDefaultDataSubscriptionId();
        int voiceSubId = SubscriptionManager.getDefaultVoiceSubscriptionId();

        synchronized (lock) {
            clearCallbacksLocked(tm);
            for (SlotState s : slots) {
                s.subId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
                s.present = false;
                s.simState = SIM_ABSENT;
                s.signalLevel = 0;
                s.networkTech = TECH_NONE;
                s.serviceState = SERVICE_OUT_OF_SERVICE;
                s.roaming = false;
                s.isDataSim = false;
                s.dbm = 0;
                s.carrier = "";
            }
            activeSimCount = 0;
            defaultDataSlot = -1;
            defaultVoiceSlot = -1;
            if (active == null) return;
            for (SubscriptionInfo info : active) {
                int slotIdx = info.getSimSlotIndex();
                if (slotIdx < 0 || slotIdx >= MAX_SIMS) {
                    if (activeSimCount < MAX_SIMS) slotIdx = activeSimCount;
                    else continue;
                }
                SlotState s = slots[slotIdx];
                s.subId = info.getSubscriptionId();
                s.present = true;
                s.simState = SIM_READY;
                CharSequence name = info.getCarrierName();
                if (name == null || name.length() == 0) name = info.getDisplayName();
                s.carrier = sanitizeCarrier(name != null ? name.toString() : "");
                s.isDataSim = (s.subId == dataSubId);
                if (s.subId == dataSubId) defaultDataSlot = slotIdx;
                if (s.subId == voiceSubId) defaultVoiceSlot = slotIdx;
                activeSimCount++;

                TelephonyManager subTm = tm.createForSubscriptionId(s.subId);
                registerTelephonyCallbackLocked(subTm, slotIdx, s.subId);
            }
        }
    }

    private void clearCallbacksLocked(TelephonyManager tm) {
        if (callbacks.isEmpty()) return;
        for (Map.Entry<Integer, Object> entry : callbacks.entrySet()) {
            try {
                TelephonyManager subTm = tm.createForSubscriptionId(entry.getKey());
                if (Build.VERSION.SDK_INT >= 31 && entry.getValue() instanceof android.telephony.TelephonyCallback) {
                    subTm.unregisterTelephonyCallback((android.telephony.TelephonyCallback) entry.getValue());
                } else if (entry.getValue() instanceof PhoneStateListener) {
                    subTm.listen((PhoneStateListener) entry.getValue(), PhoneStateListener.LISTEN_NONE);
                }
            } catch (RuntimeException ignored) {
            }
        }
        callbacks.clear();
    }

    private void registerTelephonyCallbackLocked(TelephonyManager subTm, int slotIdx, int subId) {
        if (Build.VERSION.SDK_INT >= 31) {
            android.telephony.TelephonyCallback cb = new Api31Callback(slotIdx);
            try {
                subTm.registerTelephonyCallback(executor, cb);
                callbacks.put(subId, cb);
            } catch (RuntimeException e) {
                Log.w(TAG, "cellular: TelephonyCallback refused for slot " + slotIdx + ": " + e.getMessage());
            }
        } else {
            try {
                PhoneStateListener listener = new LegacyListener(slotIdx);
                subTm.listen(listener,
                        PhoneStateListener.LISTEN_SIGNAL_STRENGTHS
                                | PhoneStateListener.LISTEN_SERVICE_STATE);
                callbacks.put(subId, listener);
            } catch (RuntimeException e) {
                Log.w(TAG, "cellular: PhoneStateListener refused for slot " + slotIdx + ": " + e.getMessage());
            }
        }
    }

    private final class Api31Callback extends android.telephony.TelephonyCallback
            implements android.telephony.TelephonyCallback.SignalStrengthsListener,
            android.telephony.TelephonyCallback.ServiceStateListener,
            android.telephony.TelephonyCallback.DisplayInfoListener {
        private final int slotIdx;

        Api31Callback(int slotIdx) {
            this.slotIdx = slotIdx;
        }

        @Override
        public void onSignalStrengthsChanged(SignalStrength signalStrength) {
            updateSignal(slotIdx, signalStrength);
        }

        @Override
        public void onServiceStateChanged(ServiceState state) {
            updateServiceState(slotIdx, state);
        }

        @Override
        public void onDisplayInfoChanged(TelephonyDisplayInfo info) {
            updateDisplayInfo(slotIdx, info);
        }
    }

    @SuppressWarnings("deprecation")
    private final class LegacyListener extends PhoneStateListener {
        private final int slotIdx;

        LegacyListener(int slotIdx) {
            this.slotIdx = slotIdx;
        }

        @Override
        public void onSignalStrengthsChanged(SignalStrength signalStrength) {
            updateSignal(slotIdx, signalStrength);
        }

        @Override
        public void onServiceStateChanged(ServiceState state) {
            updateServiceState(slotIdx, state);
        }
    }

    private void updateSignal(int slotIdx, SignalStrength ss) {
        if (ss == null || slotIdx < 0 || slotIdx >= MAX_SIMS) return;
        int level = Math.max(0, Math.min(4, ss.getLevel()));
        int dbm = 0;
        if (Build.VERSION.SDK_INT >= 29) {
            try {
                if (!ss.getCellSignalStrengths().isEmpty()) {
                    int raw = ss.getCellSignalStrengths().get(0).getDbm();
                    if (raw >= -140 && raw <= -30) dbm = raw;
                }
            } catch (RuntimeException ignored) {
            }
        }
        synchronized (lock) {
            slots[slotIdx].signalLevel = (byte) level;
            slots[slotIdx].dbm = dbm;
        }
        publish();
    }

    private void updateServiceState(int slotIdx, ServiceState state) {
        if (state == null || slotIdx < 0 || slotIdx >= MAX_SIMS) return;
        byte svc;
        switch (state.getState()) {
            case ServiceState.STATE_IN_SERVICE:
                svc = SERVICE_IN_SERVICE;
                break;
            case ServiceState.STATE_EMERGENCY_ONLY:
                svc = SERVICE_EMERGENCY_ONLY;
                break;
            case ServiceState.STATE_POWER_OFF:
                svc = SERVICE_POWER_OFF;
                break;
            default:
                svc = SERVICE_OUT_OF_SERVICE;
                break;
        }
        synchronized (lock) {
            slots[slotIdx].serviceState = svc;
            slots[slotIdx].roaming = state.getRoaming();
        }
        publish();
    }

    private void updateDisplayInfo(int slotIdx, TelephonyDisplayInfo info) {
        if (info == null || slotIdx < 0 || slotIdx >= MAX_SIMS) return;
        byte tech = mapNetworkTech(info.getNetworkType(), info.getOverrideNetworkType());
        synchronized (lock) {
            slots[slotIdx].networkTech = tech;
        }
        publish();
    }

    static byte mapNetworkTech(int networkType, int overrideType) {
        if (Build.VERSION.SDK_INT >= 30) {
            if (overrideType == TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_NSA
                    || overrideType == TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_ADVANCED
                    || networkType == TelephonyManager.NETWORK_TYPE_NR) {
                return TECH_5G;
            }
            if (overrideType == TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_CA
                    || overrideType == TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_ADVANCED_PRO) {
                return TECH_4G;
            }
        }
        switch (networkType) {
            case TelephonyManager.NETWORK_TYPE_LTE:
                return TECH_4G;
            case TelephonyManager.NETWORK_TYPE_UMTS:
            case TelephonyManager.NETWORK_TYPE_HSDPA:
            case TelephonyManager.NETWORK_TYPE_HSUPA:
            case TelephonyManager.NETWORK_TYPE_HSPA:
            case TelephonyManager.NETWORK_TYPE_HSPAP:
            case TelephonyManager.NETWORK_TYPE_EVDO_0:
            case TelephonyManager.NETWORK_TYPE_EVDO_A:
            case TelephonyManager.NETWORK_TYPE_EVDO_B:
                return TECH_3G;
            case TelephonyManager.NETWORK_TYPE_GPRS:
            case TelephonyManager.NETWORK_TYPE_EDGE:
            case TelephonyManager.NETWORK_TYPE_CDMA:
            case TelephonyManager.NETWORK_TYPE_1xRTT:
                return TECH_2G;
            default:
                return TECH_NONE;
        }
    }

    private static String sanitizeCarrier(String raw) {
        if (raw == null) return "";
        String trimmed = raw.trim();
        byte[] utf8 = trimmed.getBytes(StandardCharsets.UTF_8);
        if (utf8.length < MAX_CARRIER_BYTES) return trimmed;
        int end = MAX_CARRIER_BYTES - 1;
        while (end > 0 && (utf8[end] & 0xC0) == 0x80) end--;
        return new String(Arrays.copyOf(utf8, end), StandardCharsets.UTF_8);
    }

    private void publish() {
        ByteBuffer buf = ByteBuffer.allocate(RECORD_BYTES).order(ByteOrder.LITTLE_ENDIAN);
        int flags = 0;
        if (hasReadPhoneState(app)) flags |= FLAG_PERMISSION_GRANTED;
        synchronized (lock) {
            if (airplaneMode) flags |= FLAG_AIRPLANE_MODE;
            if (mobileDataEnabled) flags |= FLAG_MOBILE_DATA_ENABLED;
            if (cellularActive) flags |= FLAG_CELLULAR_ACTIVE;
            if (wifiActive) flags |= FLAG_WIFI_ACTIVE;
            buf.putInt(MAGIC);
            buf.putInt(VERSION);
            buf.putInt(flags);
            buf.putInt(activeSimCount);
            buf.putInt(defaultDataSlot);
            buf.putInt(defaultVoiceSlot);
            buf.putInt(0);  // reserved
            for (int i = 0; i < MAX_SIMS; i++) {
                SlotState s = slots[i];
                byte[] carrierBytes = s.carrier.getBytes(StandardCharsets.UTF_8);
                int len = Math.min(carrierBytes.length, MAX_CARRIER_BYTES - 1);
                buf.put((byte) (s.present ? 1 : 0));
                buf.put(s.simState);
                buf.put(s.signalLevel);
                buf.put(s.networkTech);
                buf.put(s.serviceState);
                buf.put((byte) (s.roaming ? 1 : 0));
                buf.put((byte) (s.isDataSim ? 1 : 0));
                buf.put((byte) 0);  // reserved
                buf.putInt(s.dbm);
                buf.put((byte) len);
                buf.put((byte) 0);
                buf.put((byte) 0);
                buf.put((byte) 0);
                byte[] padded = new byte[MAX_CARRIER_BYTES];
                System.arraycopy(carrierBytes, 0, padded, 0, len);
                buf.put(padded);
            }
        }
        BatteryLink.post(app, buf.array());
    }

    /**
     * One-shot, zero-listener read-only snapshot from Android Host APIs.
     * Does not start the guest, register callbacks, duplicate listeners, or post to BatteryLink.
     */
    private static CellularLink snapshot(Context c) {
        Context appCtx = c.getApplicationContext();
        CellularLink snap = new CellularLink(appCtx);
        snap.refreshAirplaneMode();
        snap.refreshMobileDataEnabled();
        ConnectivityManager cm = appCtx.getSystemService(ConnectivityManager.class);
        if (cm != null) {
            boolean cell = false;
            boolean wifi = false;
            try {
                Network active = cm.getActiveNetwork();
                if (active != null) {
                    NetworkCapabilities caps = cm.getNetworkCapabilities(active);
                    if (caps != null) {
                        cell = caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR);
                        wifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI);
                    }
                }
            } catch (RuntimeException ignored) {
            }
            snap.cellularActive = cell;
            snap.wifiActive = wifi;
        }
        if (!hasReadPhoneState(appCtx)) return snap;
        try {
            SubscriptionManager sm = appCtx.getSystemService(SubscriptionManager.class);
            TelephonyManager tm = appCtx.getSystemService(TelephonyManager.class);
            if (sm == null || tm == null) return snap;
            List<SubscriptionInfo> list = sm.getActiveSubscriptionInfoList();
            if (list == null || list.isEmpty()) return snap;
            int defaultDataSub = SubscriptionManager.getDefaultDataSubscriptionId();
            int defaultVoiceSub = SubscriptionManager.getDefaultVoiceSubscriptionId();
            int count = Math.min(list.size(), MAX_SIMS);
            snap.activeSimCount = count;
            for (int i = 0; i < count; i++) {
                SubscriptionInfo info = list.get(i);
                SlotState s = snap.slots[i];
                s.subId = info.getSubscriptionId();
                s.present = true;
                s.carrier = sanitizeCarrier(info.getCarrierName() != null
                        ? info.getCarrierName().toString()
                        : (info.getDisplayName() != null ? info.getDisplayName().toString() : ""));
                s.roaming = info.getDataRoaming() == SubscriptionManager.DATA_ROAMING_ENABLE;
                s.isDataSim = (s.subId == defaultDataSub);
                if (s.isDataSim) snap.defaultDataSlot = i;
                if (s.subId == defaultVoiceSub) snap.defaultVoiceSlot = i;
                TelephonyManager subTm = tm.createForSubscriptionId(s.subId);
                int simSt = subTm.getSimState();
                s.simState = simSt == TelephonyManager.SIM_STATE_READY ? SIM_READY
                        : (simSt == TelephonyManager.SIM_STATE_PIN_REQUIRED
                        || simSt == TelephonyManager.SIM_STATE_PUK_REQUIRED
                        || simSt == TelephonyManager.SIM_STATE_NETWORK_LOCKED) ? SIM_LOCKED
                        : (simSt == TelephonyManager.SIM_STATE_ABSENT) ? SIM_ABSENT : SIM_UNKNOWN;
                ServiceState ss = subTm.getServiceState();
                if (ss != null) {
                    int st = ss.getState();
                    s.serviceState = st == ServiceState.STATE_IN_SERVICE ? SERVICE_IN_SERVICE
                            : st == ServiceState.STATE_EMERGENCY_ONLY ? SERVICE_EMERGENCY_ONLY
                            : st == ServiceState.STATE_POWER_OFF ? SERVICE_POWER_OFF
                            : SERVICE_OUT_OF_SERVICE;
                    if (ss.getRoaming()) s.roaming = true;
                }
                if (Build.VERSION.SDK_INT >= 29) {
                    SignalStrength sig = subTm.getSignalStrength();
                    if (sig != null) {
                        int lvl = sig.getLevel();
                        s.signalLevel = (byte) Math.max(0, Math.min(4, lvl));
                    }
                }
                try {
                    s.networkTech = mapNetworkTech(subTm.getDataNetworkType(), 0);
                } catch (RuntimeException ignored) {
                }
            }
        } catch (RuntimeException ignored) {
        }
        return snap;
    }

    /** Short one-line summary for iDroid Settings (read-only host state). */
    static String summary(Context c) {
        if (!hasReadPhoneState(c)) return "Permission required (READ_PHONE_STATE)";
        CellularLink l = instance;
        if (l == null) l = snapshot(c);
        synchronized (l.lock) {
            if (l.airplaneMode) return "Airplane mode on";
            if (l.activeSimCount <= 0) return "No active SIM";
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < MAX_SIMS; i++) {
                SlotState s = l.slots[i];
                if (!s.present) continue;
                if (sb.length() > 0) sb.append(" · ");
                sb.append(s.carrier.isEmpty() ? ("SIM " + (i + 1)) : s.carrier);
                sb.append(" ").append(techLabel(s.networkTech));
            }
            return sb.length() > 0 ? sb.toString() : (l.activeSimCount + " SIM(s)");
        }
    }

    /** Detailed read-only Dual-SIM status text (never includes IMSI/ICCID/IMEI/phone number). */
    static String detailText(Context c) {
        boolean perm = hasReadPhoneState(c);
        CellularLink live = instance;
        CellularLink l = live != null ? live : snapshot(c);
        StringBuilder sb = new StringBuilder();
        sb.append("Read-only host cellular status (no calling, SMS, or mobile-data controls).\n\n");
        sb.append("READ_PHONE_STATE: ").append(perm ? "Granted" : "Denied").append('\n');
        sb.append("Bridge: ").append(live != null ? "Running (guest connected)" : "Idle (live host snapshot)").append('\n');
        synchronized (l.lock) {
            sb.append("Active SIMs: ").append(l.activeSimCount).append('\n');
            sb.append("Airplane mode: ").append(l.airplaneMode ? "On" : "Off").append('\n');
            sb.append("Mobile data setting: ").append(l.mobileDataEnabled ? "On" : "Off").append('\n');
            sb.append("Active transport: ").append(
                    l.cellularActive ? "Cellular" : (l.wifiActive ? "Wi-Fi" : "None")).append('\n');
            for (int i = 0; i < MAX_SIMS; i++) {
                SlotState s = l.slots[i];
                sb.append('\n').append("SIM ").append(i + 1);
                if (!s.present) {
                    sb.append(": Absent\n");
                    continue;
                }
                sb.append(": ").append(s.carrier.isEmpty() ? "Unknown carrier" : s.carrier);
                if (s.isDataSim || l.defaultDataSlot == i) sb.append(" (Data)");
                sb.append('\n');
                sb.append("  State: ").append(simStateLabel(s.simState))
                  .append(" / ").append(serviceStateLabel(s.serviceState)).append('\n');
                sb.append("  Signal: ").append(s.signalLevel).append("/4 bars");
                if (s.dbm != 0) sb.append(" (").append(s.dbm).append(" dBm)");
                sb.append('\n');
                sb.append("  Network: ").append(techLabel(s.networkTech));
                if (s.roaming) sb.append(" (Roaming)");
                sb.append('\n');
            }
        }
        sb.append("\nNote: Native iOS Settings -> Cellular is currently hidden by MobileGestalt ");
        sb.append("(cellular-data = 0); Control Center cellular indicator mirrors host state.");
        return sb.toString();
    }

    private static String techLabel(byte tech) {
        switch (tech) {
            case TECH_5G: return "5G";
            case TECH_4G: return "LTE";
            case TECH_3G: return "3G";
            case TECH_2G: return "2G";
            default: return "No data";
        }
    }

    private static String simStateLabel(byte st) {
        switch (st) {
            case SIM_READY: return "Ready";
            case SIM_LOCKED: return "Locked";
            case SIM_ABSENT: return "Absent";
            case SIM_ERROR: return "Error";
            default: return "Unknown";
        }
    }

    private static String serviceStateLabel(byte st) {
        switch (st) {
            case SERVICE_IN_SERVICE: return "In service";
            case SERVICE_EMERGENCY_ONLY: return "Emergency only";
            case SERVICE_POWER_OFF: return "Radio off";
            default: return "Out of service";
        }
    }
}
