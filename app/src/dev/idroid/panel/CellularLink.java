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
    private int sessionGen;
    private boolean airplaneMode;
    private boolean mobileDataEnabled;
    private boolean cellularActive;
    private boolean wifiActive;
    private int activeSimCount;
    private int defaultDataSlot = -1;
    private int defaultVoiceSlot = -1;
    private int lastDataSubId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
    private int lastVoiceSubId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
    private SubscriptionManager.OnSubscriptionsChangedListener subListener;
    private ConnectivityManager.NetworkCallback netCallback;
    private BroadcastReceiver receiver;
    static final String ENABLED = "cellular-enabled";
    static final int REQUEST = 42;
    private static final int NETWORK_TYPE_NR = 20;  // TelephonyManager.NETWORK_TYPE_NR (API 29+)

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

    static boolean supported(Context c) {
        return Device.current(c) == Device.PHONE
                && c.getPackageManager().hasSystemFeature(PackageManager.FEATURE_TELEPHONY);
    }

    static boolean enabled(Context c) {
        return supported(c)
                && c.getSharedPreferences("panel", Context.MODE_PRIVATE).getBoolean(ENABLED, false);
    }

    static synchronized void setEnabled(Context c, boolean on) {
        c.getSharedPreferences("panel", Context.MODE_PRIVATE).edit().putBoolean(ENABLED, on).apply();
        if (on) {
            start(c);
        } else {
            stop();
        }
    }

    static synchronized void start(Context c) {
        if (!enabled(c) || !hasReadPhoneState(c)) {
            stop();
            return;
        }
        if (instance == null) instance = new CellularLink(c.getApplicationContext());
        instance.begin();
    }

    static synchronized void stop() {
        if (instance != null) instance.shutdown();
    }

    /** Refreshes an already-active session after permission changes; stops and clears if revoked/disabled. */
    static void onPermissionChanged(Context c) {
        if (!enabled(c) || !hasReadPhoneState(c)) {
            stop();
            return;
        }
        CellularLink link;
        synchronized (CellularLink.class) {
            link = instance;
        }
        if (link == null) return;
        final int gen;
        synchronized (link.lock) {
            if (!link.started) return;
            gen = link.sessionGen;
        }
        link.executor.execute(() -> {
            synchronized (link.lock) {
                if (!link.started || link.sessionGen != gen) return;
            }
            link.refreshAirplaneMode();
            link.refreshMobileDataEnabled();
            link.registerSubscriptionsListener(gen);
            link.refreshSubscriptions(gen);
            link.publish();
        });
    }

    static boolean hasReadPhoneState(Context c) {
        return c.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                == PackageManager.PERMISSION_GRANTED;
    }

    private void shutdown() {
        BroadcastReceiver r;
        ConnectivityManager.NetworkCallback nc;
        SubscriptionManager.OnSubscriptionsChangedListener sl;
        synchronized (lock) {
            if (!started) return;
            started = false;
            sessionGen++;
            r = receiver;
            receiver = null;
            nc = netCallback;
            netCallback = null;
            sl = subListener;
            subListener = null;
            clearSlotsLocked();
            airplaneMode = false;
            mobileDataEnabled = false;
            cellularActive = false;
            wifiActive = false;
            lastDataSubId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
            lastVoiceSubId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
        }
        // Clear any stale bars inside the running guest before releasing listeners.
        publishEmpty();
        if (r != null) {
            try { app.unregisterReceiver(r); } catch (RuntimeException ignored) {}
        }
        if (nc != null) {
            ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
            if (cm != null) {
                try { cm.unregisterNetworkCallback(nc); } catch (RuntimeException ignored) {}
            }
        }
        if (sl != null) {
            SubscriptionManager sm = app.getSystemService(SubscriptionManager.class);
            if (sm != null) {
                try { sm.removeOnSubscriptionsChangedListener(sl); } catch (RuntimeException ignored) {}
            }
        }
        TelephonyManager tm = app.getSystemService(TelephonyManager.class);
        if (tm != null) {
            synchronized (lock) {
                clearCallbacksLocked(tm);
            }
        }
    }

    private void begin() {
        final int gen;
        synchronized (lock) {
            if (started) return;
            started = true;
            gen = ++sessionGen;
        }
        registerAirplaneReceiver();
        registerNetworkCallback();
        refreshAirplaneMode();
        refreshMobileDataEnabled();
        // Always construct/register OnSubscriptionsChangedListener and legacy
        // PhoneStateListener on the main Looper thread (Kernel.boot runs on a
        // plain background thread with no Looper).
        executor.execute(() -> {
            synchronized (lock) {
                if (!started || sessionGen != gen) return;
            }
            registerSubscriptionsListener(gen);
            refreshSubscriptions(gen);
            publish();
        });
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

    private void registerSubscriptionsListener(final int gen) {
        if (!hasReadPhoneState(app)) return;
        synchronized (lock) {
            if (!started || sessionGen != gen || subListener != null) return;
        }
        SubscriptionManager sm = app.getSystemService(SubscriptionManager.class);
        if (sm == null) return;
        try {
            SubscriptionManager.OnSubscriptionsChangedListener listener =
                    new SubscriptionManager.OnSubscriptionsChangedListener() {
                @Override
                public void onSubscriptionsChanged() {
                    synchronized (lock) {
                        if (!started || sessionGen != gen) return;
                    }
                    refreshMobileDataEnabled();
                    refreshSubscriptions(gen);
                    publish();
                }
            };
            if (Build.VERSION.SDK_INT >= 30) {
                sm.addOnSubscriptionsChangedListener(executor, listener);
            } else {
                sm.addOnSubscriptionsChangedListener(listener);
            }
            boolean retired;
            synchronized (lock) {
                retired = !started || sessionGen != gen;
                if (!retired) subListener = listener;
            }
            if (retired) {
                try { sm.removeOnSubscriptionsChangedListener(listener); } catch (RuntimeException ignored) {}
            }
        } catch (RuntimeException e) {
            Log.w(TAG, "cellular: subscription listener unavailable: " + e.getMessage());
        }
    }

    private void clearSlotsLocked() {
        activeSimCount = 0;
        defaultDataSlot = -1;
        defaultVoiceSlot = -1;
        for (SlotState s : slots) {
            s.subId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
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

    private void refreshSubscriptions(final int gen) {
        synchronized (lock) {
            if (!started || sessionGen != gen) return;
        }
        if (!hasReadPhoneState(app)) {
            synchronized (lock) {
                if (!started || sessionGen != gen) return;
                clearSlotsLocked();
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
            if (!started || sessionGen != gen) return;
            int[] prevSubIds = new int[MAX_SIMS];
            boolean[] prevPresent = new boolean[MAX_SIMS];
            for (int i = 0; i < MAX_SIMS; i++) {
                prevSubIds[i] = slots[i].subId;
                prevPresent[i] = slots[i].present;
            }
            boolean[] seen = new boolean[MAX_SIMS];
            boolean defaultsChanged = (dataSubId != lastDataSubId || voiceSubId != lastVoiceSubId);
            lastDataSubId = dataSubId;
            lastVoiceSubId = voiceSubId;
            activeSimCount = 0;
            defaultDataSlot = -1;
            defaultVoiceSlot = -1;
            boolean membershipChanged = false;
            if (active != null) {
                for (SubscriptionInfo info : active) {
                    int slotIdx = info.getSimSlotIndex();
                    if (slotIdx < 0 || slotIdx >= MAX_SIMS) {
                        if (activeSimCount < MAX_SIMS) slotIdx = activeSimCount;
                        else continue;
                    }
                    SlotState s = slots[slotIdx];
                    int subId = info.getSubscriptionId();
                    boolean sameSub = prevPresent[slotIdx] && prevSubIds[slotIdx] == subId;
                    if (!sameSub) {
                        membershipChanged = true;
                        s.signalLevel = 0;
                        s.networkTech = TECH_NONE;
                        s.serviceState = SERVICE_OUT_OF_SERVICE;
                        s.roaming = false;
                        s.dbm = 0;
                    }
                    s.subId = subId;
                    s.present = true;
                    s.simState = SIM_READY;
                    CharSequence name = info.getCarrierName();
                    if (name == null || name.length() == 0) name = info.getDisplayName();
                    s.carrier = sanitizeCarrier(name != null ? name.toString() : "");
                    s.isDataSim = (subId == dataSubId);
                    if (subId == dataSubId) defaultDataSlot = slotIdx;
                    if (subId == voiceSubId) defaultVoiceSlot = slotIdx;
                    seen[slotIdx] = true;
                    activeSimCount++;
                }
            }
            for (int i = 0; i < MAX_SIMS; i++) {
                if (!seen[i] && prevPresent[i]) {
                    membershipChanged = true;
                    SlotState s = slots[i];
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
            }
            if (membershipChanged || defaultsChanged) {
                clearCallbacksLocked(tm);
                for (int i = 0; i < MAX_SIMS; i++) {
                    if (!slots[i].present) continue;
                    TelephonyManager subTm = tm.createForSubscriptionId(slots[i].subId);
                    if (slots[i].networkTech == TECH_NONE) {
                        slots[i].networkTech = readLegacyNetworkTech(subTm);
                    }
                    registerTelephonyCallbackLocked(subTm, i, slots[i].subId, sessionGen);
                }
            }
        }
    }

    @SuppressWarnings("deprecation")
    private byte readLegacyNetworkTech(TelephonyManager subTm) {
        if (subTm == null || !hasReadPhoneState(app)) return TECH_NONE;
        int nt = TelephonyManager.NETWORK_TYPE_UNKNOWN;
        try {
            nt = subTm.getDataNetworkType();
            if (nt == TelephonyManager.NETWORK_TYPE_UNKNOWN) {
                nt = subTm.getNetworkType();
            }
        } catch (RuntimeException ignored) {
        }
        return mapNetworkTech(nt, 0);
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

    private void registerTelephonyCallbackLocked(TelephonyManager subTm, int slotIdx, int subId, int gen) {
        if (Build.VERSION.SDK_INT >= 31) {
            android.telephony.TelephonyCallback cb = new Api31Callback(slotIdx, gen);
            try {
                subTm.registerTelephonyCallback(executor, cb);
                callbacks.put(subId, cb);
            } catch (RuntimeException e) {
                Log.w(TAG, "cellular: TelephonyCallback refused for slot " + slotIdx + ": " + e.getMessage());
            }
        } else {
            try {
                PhoneStateListener listener = new LegacyListener(slotIdx, gen, subTm);
                subTm.listen(listener,
                        PhoneStateListener.LISTEN_SIGNAL_STRENGTHS
                                | PhoneStateListener.LISTEN_SERVICE_STATE
                                | PhoneStateListener.LISTEN_DATA_CONNECTION_STATE);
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
        private final int gen;

        Api31Callback(int slotIdx, int gen) {
            this.slotIdx = slotIdx;
            this.gen = gen;
        }

        @Override
        public void onSignalStrengthsChanged(SignalStrength signalStrength) {
            updateSignal(slotIdx, signalStrength, gen);
        }

        @Override
        public void onServiceStateChanged(ServiceState state) {
            updateServiceState(slotIdx, state, gen, null);
        }

        @Override
        public void onDisplayInfoChanged(TelephonyDisplayInfo info) {
            updateDisplayInfo(slotIdx, info, gen);
        }
    }

    @SuppressWarnings("deprecation")
    private final class LegacyListener extends PhoneStateListener {
        private final int slotIdx;
        private final int gen;
        private final TelephonyManager subTm;

        LegacyListener(int slotIdx, int gen, TelephonyManager subTm) {
            this.slotIdx = slotIdx;
            this.gen = gen;
            this.subTm = subTm;
        }

        @Override
        public void onSignalStrengthsChanged(SignalStrength signalStrength) {
            updateSignal(slotIdx, signalStrength, gen);
        }

        @Override
        public void onServiceStateChanged(ServiceState state) {
            updateServiceState(slotIdx, state, gen, subTm);
        }

        @Override
        public void onDataConnectionStateChanged(int state, int networkType) {
            byte tech = mapNetworkTech(networkType, 0);
            synchronized (lock) {
                if (!started || sessionGen != gen || slotIdx < 0 || slotIdx >= MAX_SIMS) return;
                slots[slotIdx].networkTech = tech;
            }
            publish();
        }
    }

    private void updateSignal(int slotIdx, SignalStrength ss, int gen) {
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
            if (!started || sessionGen != gen) return;
            slots[slotIdx].signalLevel = (byte) level;
            slots[slotIdx].dbm = dbm;
        }
        publish();
    }

    private void updateServiceState(int slotIdx, ServiceState state, int gen, TelephonyManager subTm) {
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
            if (!started || sessionGen != gen) return;
            slots[slotIdx].serviceState = svc;
            slots[slotIdx].roaming = state.getRoaming();
            if (Build.VERSION.SDK_INT < 31 && subTm != null) {
                slots[slotIdx].networkTech = readLegacyNetworkTech(subTm);
            }
        }
        publish();
    }

    private void updateDisplayInfo(int slotIdx, TelephonyDisplayInfo info, int gen) {
        if (info == null || slotIdx < 0 || slotIdx >= MAX_SIMS) return;
        byte tech = mapNetworkTech(info.getNetworkType(), info.getOverrideNetworkType());
        synchronized (lock) {
            if (!started || sessionGen != gen) return;
            slots[slotIdx].networkTech = tech;
        }
        publish();
    }

    static byte mapNetworkTech(int networkType, int overrideType) {
        if (networkType == NETWORK_TYPE_NR) return TECH_5G;
        if (Build.VERSION.SDK_INT >= 30) {
            if (overrideType == TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_NSA
                    || overrideType == TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_ADVANCED) {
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

    private void publishEmpty() {
        ByteBuffer buf = ByteBuffer.allocate(RECORD_BYTES).order(ByteOrder.LITTLE_ENDIAN);
        buf.putInt(MAGIC);
        buf.putInt(VERSION);
        buf.putInt(0);   // flags
        buf.putInt(0);   // activeSimCount
        buf.putInt(-1);  // defaultDataSlot
        buf.putInt(-1);  // defaultVoiceSlot
        BatteryLink.post(app, buf.array());
    }

    private void publish() {
        ByteBuffer buf = ByteBuffer.allocate(RECORD_BYTES).order(ByteOrder.LITTLE_ENDIAN);
        int flags = 0;
        if (hasReadPhoneState(app)) flags |= FLAG_PERMISSION_GRANTED;
        synchronized (lock) {
            if (!started) return;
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
}
