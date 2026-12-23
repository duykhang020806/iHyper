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
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.telephony.PhoneStateListener;
import android.telephony.ServiceState;
import android.telephony.SignalStrength;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;
import android.telephony.TelephonyCallback;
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
 * Opt-in, read-only Dual-SIM cellular state bridge from Android to ikernel
 * (kernel/cellular.h) over the existing multiplexed battery link ('IDCL').
 * Event-driven only; never reads IMSI, ICCID, IMEI, MSISDN, or cell IDs.
 */
final class CellularLink {
    private static final String TAG = "iDroid";
    static final String ENABLED = "cellular-enabled";
    static final int REQUEST = 42;
    static final int MAGIC = 0x4c434449;  // 'IDCL'
    static final int VERSION = 1;
    static final int MAX_SIMS = 2;
    static final int MAX_CARRIER_BYTES = 64;
    static final int RECORD_BYTES = 4 + 24 + MAX_SIMS * 80;  // 188 bytes

    // Report::flags bits (matching kernel/cellular.h).
    static final int FLAG_PERMISSION_GRANTED = 1;
    static final int FLAG_AIRPLANE_MODE = 1 << 1;
    static final int FLAG_MOBILE_DATA_ENABLED = 1 << 2;
    static final int FLAG_CELLULAR_ACTIVE = 1 << 3;
    static final int FLAG_WIFI_ACTIVE = 1 << 4;

    static final byte SIM_UNKNOWN = 0, SIM_ABSENT = 1, SIM_READY = 2;
    static final byte TECH_NONE = 0, TECH_2G = 1, TECH_3G = 2, TECH_4G = 3, TECH_5G = 4;
    static final byte SERVICE_IN_SERVICE = 0, SERVICE_OUT_OF_SERVICE = 1;
    static final byte SERVICE_EMERGENCY_ONLY = 2, SERVICE_POWER_OFF = 3;

    // Android network/override constants (kept literal so mapping is testable across API levels).
    static final int NETWORK_TYPE_EHRPD = 14, NETWORK_TYPE_IWLAN = 18, NETWORK_TYPE_NR = 20;
    static final int OVERRIDE_LTE_CA = 1, OVERRIDE_LTE_ADV_PRO = 2;
    static final int OVERRIDE_NR_NSA = 3, OVERRIDE_NR_NSA_MMWAVE = 4, OVERRIDE_NR_ADVANCED = 5;

    private static CellularLink instance;

    private static final class SlotState {
        int subId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
        boolean present, roaming, isDataSim;
        byte simState = SIM_ABSENT, signalLevel, networkTech = TECH_NONE;
        byte serviceState = SERVICE_OUT_OF_SERVICE;
        int dbm;
        String carrier = "";

        void reset(byte state) {
            subId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
            present = roaming = isDataSim = false;
            simState = state;
            signalLevel = 0;
            networkTech = TECH_NONE;
            serviceState = SERVICE_OUT_OF_SERVICE;
            dbm = 0;
            carrier = "";
        }
    }

    private final Context app;
    private final Object lock = new Object();
    private final SlotState[] slots = {new SlotState(), new SlotState()};
    private final Map<Integer, Object> callbacks = new HashMap<>();
    private final Executor executor;
    private boolean started, airplaneMode, mobileDataEnabled, cellularActive, wifiActive;
    private int sessionGen, activeSimCount;
    private int defaultDataSlot = -1, defaultVoiceSlot = -1;
    private int lastDataSubId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
    private int lastVoiceSubId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
    private SubscriptionManager.OnSubscriptionsChangedListener subListener;
    private ConnectivityManager.NetworkCallback netCallback;
    private BroadcastReceiver receiver;

    private CellularLink(Context c) {
        app = c;
        executor = Build.VERSION.SDK_INT >= 28 ? c.getMainExecutor() : new Handler(Looper.getMainLooper())::post;
    }

    static boolean supported(Context c) {
        return Device.current(c) == Device.PHONE
                && c.getPackageManager().hasSystemFeature(PackageManager.FEATURE_TELEPHONY);
    }

    static boolean enabled(Context c) {
        return supported(c)
                && c.getSharedPreferences("panel", Context.MODE_PRIVATE).getBoolean(ENABLED, false);
    }

    static boolean hasReadPhoneState(Context c) {
        return c.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                == PackageManager.PERMISSION_GRANTED;
    }

    static synchronized void setEnabled(Context c, boolean on) {
        c.getSharedPreferences("panel", Context.MODE_PRIVATE).edit().putBoolean(ENABLED, on).apply();
        if (on) start(c); else stop();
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

    /** Refreshes an active session after permission changes; stops and clears if revoked/disabled. */
    static void onPermissionChanged(Context c) {
        if (!enabled(c) || !hasReadPhoneState(c)) {
            stop();
            return;
        }
        CellularLink link;
        synchronized (CellularLink.class) { link = instance; }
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
            link.refreshFlags();
            link.registerSubscriptionsListener(gen);
            link.refreshSubscriptions(gen);
            link.publish();
        });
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
        refreshFlags();
        // Construct/register telephony listeners on the main Looper (Kernel.boot has no Looper).
        executor.execute(() -> {
            synchronized (lock) {
                if (!started || sessionGen != gen) return;
            }
            registerSubscriptionsListener(gen);
            refreshSubscriptions(gen);
            publish();
        });
    }

    private void shutdown() {
        BroadcastReceiver r;
        ConnectivityManager.NetworkCallback nc;
        SubscriptionManager.OnSubscriptionsChangedListener sl;
        synchronized (lock) {
            if (!started) return;
            started = false;
            sessionGen++;
            r = receiver; receiver = null;
            nc = netCallback; netCallback = null;
            sl = subListener; subListener = null;
            clearSlotsLocked(SIM_UNKNOWN);
            airplaneMode = mobileDataEnabled = cellularActive = wifiActive = false;
            lastDataSubId = lastVoiceSubId = SubscriptionManager.INVALID_SUBSCRIPTION_ID;
        }
        publishEmpty();
        if (r != null) try { app.unregisterReceiver(r); } catch (RuntimeException ignored) {}
        if (nc != null) {
            ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
            if (cm != null) try { cm.unregisterNetworkCallback(nc); } catch (RuntimeException ignored) {}
        }
        if (sl != null) {
            SubscriptionManager sm = app.getSystemService(SubscriptionManager.class);
            if (sm != null) try { sm.removeOnSubscriptionsChangedListener(sl); } catch (RuntimeException ignored) {}
        }
        TelephonyManager tm = app.getSystemService(TelephonyManager.class);
        if (tm != null) synchronized (lock) { clearCallbacksLocked(tm); }
    }

    private void registerAirplaneReceiver() {
        receiver = new BroadcastReceiver() {
            @Override public void onReceive(Context context, Intent intent) {
                refreshFlags();
                publish();
            }
        };
        IntentFilter filter = new IntentFilter(Intent.ACTION_AIRPLANE_MODE_CHANGED);
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED);
        else app.registerReceiver(receiver, filter);
    }

    private void refreshFlags() {
        boolean airplane = Settings.Global.getInt(app.getContentResolver(), Settings.Global.AIRPLANE_MODE_ON, 0) != 0;
        boolean dataOn;
        try {
            TelephonyManager tm = app.getSystemService(TelephonyManager.class);
            if (tm != null && hasReadPhoneState(app)) {
                int dataSub = SubscriptionManager.getDefaultDataSubscriptionId();
                TelephonyManager dataTm = dataSub != SubscriptionManager.INVALID_SUBSCRIPTION_ID
                        ? tm.createForSubscriptionId(dataSub) : tm;
                dataOn = dataTm.isDataEnabled();
            } else {
                dataOn = Settings.Global.getInt(app.getContentResolver(), "mobile_data", 0) != 0;
            }
        } catch (RuntimeException e) {
            dataOn = Settings.Global.getInt(app.getContentResolver(), "mobile_data", 0) != 0;
        }
        synchronized (lock) {
            airplaneMode = airplane;
            mobileDataEnabled = dataOn;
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
            @Override public void onAvailable(Network n) { refreshActiveTransports(cm); }
            @Override public void onLost(Network n) { refreshActiveTransports(cm); }
            @Override public void onCapabilitiesChanged(Network n, NetworkCapabilities c) { refreshActiveTransports(cm); }
        };
        try {
            cm.registerNetworkCallback(req, netCallback);
            refreshActiveTransports(cm);
        } catch (RuntimeException e) {
            Log.w(TAG, "cellular: network callback unavailable: " + e.getMessage());
        }
    }

    private void refreshActiveTransports(ConnectivityManager cm) {
        boolean cell = false, wifi = false;
        try {
            Network active = cm.getActiveNetwork();
            NetworkCapabilities caps = active != null ? cm.getNetworkCapabilities(active) : null;
            if (caps != null) {
                cell = caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR);
                wifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI);
            }
        } catch (RuntimeException ignored) {}
        synchronized (lock) {
            cellularActive = cell;
            wifiActive = wifi;
        }
        refreshFlags();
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
                @Override public void onSubscriptionsChanged() {
                    synchronized (lock) { if (!started || sessionGen != gen) return; }
                    refreshFlags();
                    refreshSubscriptions(gen);
                    publish();
                }
            };
            if (Build.VERSION.SDK_INT >= 30) sm.addOnSubscriptionsChangedListener(executor, listener);
            else sm.addOnSubscriptionsChangedListener(listener);
            boolean retired;
            synchronized (lock) {
                retired = !started || sessionGen != gen;
                if (!retired) subListener = listener;
            }
            if (retired) try { sm.removeOnSubscriptionsChangedListener(listener); } catch (RuntimeException ignored) {}
        } catch (RuntimeException e) {
            Log.w(TAG, "cellular: subscription listener unavailable: " + e.getMessage());
        }
    }

    private void clearSlotsLocked(byte state) {
        activeSimCount = 0;
        defaultDataSlot = defaultVoiceSlot = -1;
        for (SlotState s : slots) s.reset(state);
    }

    private void refreshSubscriptions(final int gen) {
        synchronized (lock) { if (!started || sessionGen != gen) return; }
        if (!hasReadPhoneState(app)) {
            synchronized (lock) { if (started && sessionGen == gen) clearSlotsLocked(SIM_UNKNOWN); }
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
            int[] prevSubIds = {slots[0].subId, slots[1].subId};
            boolean[] prevPresent = {slots[0].present, slots[1].present};
            boolean[] seen = new boolean[MAX_SIMS];
            boolean defaultsChanged = dataSubId != lastDataSubId || voiceSubId != lastVoiceSubId;
            lastDataSubId = dataSubId;
            lastVoiceSubId = voiceSubId;
            activeSimCount = 0;
            defaultDataSlot = defaultVoiceSlot = -1;
            boolean changed = false;
            if (active != null) {
                for (SubscriptionInfo info : active) {
                    int idx = info.getSimSlotIndex();
                    if (idx < 0 || idx >= MAX_SIMS) {
                        if (activeSimCount < MAX_SIMS) idx = activeSimCount;
                        else continue;
                    }
                    SlotState s = slots[idx];
                    int subId = info.getSubscriptionId();
                    if (!(prevPresent[idx] && prevSubIds[idx] == subId)) {
                        changed = true;
                        s.reset(SIM_READY);
                    }
                    s.subId = subId;
                    s.present = true;
                    s.simState = SIM_READY;
                    CharSequence name = info.getCarrierName();
                    if (name == null || name.length() == 0) name = info.getDisplayName();
                    s.carrier = sanitizeCarrier(name != null ? name.toString() : "");
                    s.isDataSim = (subId == dataSubId);
                    if (subId == dataSubId) defaultDataSlot = idx;
                    if (subId == voiceSubId) defaultVoiceSlot = idx;
                    seen[idx] = true;
                    activeSimCount++;
                }
            }
            for (int i = 0; i < MAX_SIMS; i++) {
                if (!seen[i] && prevPresent[i]) {
                    changed = true;
                    slots[i].reset(SIM_ABSENT);
                }
            }
            if (changed || defaultsChanged) {
                clearCallbacksLocked(tm);
                for (int i = 0; i < MAX_SIMS; i++) {
                    if (!slots[i].present) continue;
                    TelephonyManager subTm = tm.createForSubscriptionId(slots[i].subId);
                    if (slots[i].networkTech == TECH_NONE) slots[i].networkTech = readLegacyNetworkTech(subTm);
                    registerTelephonyCallbackLocked(subTm, i, slots[i].subId, sessionGen);
                }
            }
        }
    }

    @SuppressWarnings("deprecation")
    private byte readLegacyNetworkTech(TelephonyManager subTm) {
        if (subTm == null || !hasReadPhoneState(app)) return TECH_NONE;
        try {
            int nt = subTm.getDataNetworkType();
            if (nt == TelephonyManager.NETWORK_TYPE_UNKNOWN) nt = subTm.getNetworkType();
            return mapNetworkTech(nt, 0, Build.VERSION.SDK_INT);
        } catch (RuntimeException ignored) {
            return TECH_NONE;
        }
    }

    private void clearCallbacksLocked(TelephonyManager tm) {
        for (Map.Entry<Integer, Object> e : callbacks.entrySet()) {
            try {
                TelephonyManager subTm = tm.createForSubscriptionId(e.getKey());
                if (Build.VERSION.SDK_INT >= 31 && e.getValue() instanceof TelephonyCallback) {
                    subTm.unregisterTelephonyCallback((TelephonyCallback) e.getValue());
                } else if (e.getValue() instanceof PhoneStateListener) {
                    subTm.listen((PhoneStateListener) e.getValue(), PhoneStateListener.LISTEN_NONE);
                }
            } catch (RuntimeException ignored) {}
        }
        callbacks.clear();
    }

    private void registerTelephonyCallbackLocked(TelephonyManager subTm, int idx, int subId, int gen) {
        try {
            if (Build.VERSION.SDK_INT >= 31) {
                TelephonyCallback cb = new Api31Callback(idx, gen);
                subTm.registerTelephonyCallback(executor, cb);
                callbacks.put(subId, cb);
            } else {
                PhoneStateListener l = new LegacyListener(idx, gen, subTm);
                subTm.listen(l, PhoneStateListener.LISTEN_SIGNAL_STRENGTHS
                        | PhoneStateListener.LISTEN_SERVICE_STATE
                        | PhoneStateListener.LISTEN_DATA_CONNECTION_STATE);
                callbacks.put(subId, l);
            }
        } catch (RuntimeException e) {
            Log.w(TAG, "cellular: listener refused for slot " + idx + ": " + e.getMessage());
        }
    }

    private final class Api31Callback extends TelephonyCallback implements
            TelephonyCallback.SignalStrengthsListener,
            TelephonyCallback.ServiceStateListener,
            TelephonyCallback.DisplayInfoListener {
        private final int slotIdx, gen;
        Api31Callback(int slotIdx, int gen) { this.slotIdx = slotIdx; this.gen = gen; }
        @Override public void onSignalStrengthsChanged(SignalStrength s) { updateSignal(slotIdx, s, gen); }
        @Override public void onServiceStateChanged(ServiceState s) { updateServiceState(slotIdx, s, gen, null); }
        @Override public void onDisplayInfoChanged(TelephonyDisplayInfo i) {
            if (i == null || slotIdx < 0 || slotIdx >= MAX_SIMS) return;
            updateTech(slotIdx, mapNetworkTech(i.getNetworkType(), i.getOverrideNetworkType(), Build.VERSION.SDK_INT), gen);
        }
    }

    @SuppressWarnings("deprecation")
    private final class LegacyListener extends PhoneStateListener {
        private final int slotIdx, gen;
        private final TelephonyManager subTm;
        LegacyListener(int slotIdx, int gen, TelephonyManager subTm) {
            this.slotIdx = slotIdx; this.gen = gen; this.subTm = subTm;
        }
        @Override public void onSignalStrengthsChanged(SignalStrength s) { updateSignal(slotIdx, s, gen); }
        @Override public void onServiceStateChanged(ServiceState s) { updateServiceState(slotIdx, s, gen, subTm); }
        @Override public void onDataConnectionStateChanged(int state, int networkType) {
            updateTech(slotIdx, mapNetworkTech(networkType, 0, Build.VERSION.SDK_INT), gen);
        }
    }

    private void updateTech(int idx, byte tech, int gen) {
        if (idx < 0 || idx >= MAX_SIMS) return;
        synchronized (lock) {
            if (!started || sessionGen != gen) return;
            slots[idx].networkTech = tech;
        }
        publish();
    }

    private void updateSignal(int idx, SignalStrength ss, int gen) {
        if (ss == null || idx < 0 || idx >= MAX_SIMS) return;
        int level = Math.max(0, Math.min(4, ss.getLevel()));
        int dbm = 0;
        if (Build.VERSION.SDK_INT >= 29) {
            try {
                if (!ss.getCellSignalStrengths().isEmpty()) {
                    int raw = ss.getCellSignalStrengths().get(0).getDbm();
                    if (raw >= -140 && raw <= -30) dbm = raw;
                }
            } catch (RuntimeException ignored) {}
        }
        synchronized (lock) {
            if (!started || sessionGen != gen) return;
            slots[idx].signalLevel = (byte) level;
            slots[idx].dbm = dbm;
        }
        publish();
    }

    private void updateServiceState(int idx, ServiceState state, int gen, TelephonyManager subTm) {
        if (state == null || idx < 0 || idx >= MAX_SIMS) return;
        byte svc;
        switch (state.getState()) {
            case ServiceState.STATE_IN_SERVICE: svc = SERVICE_IN_SERVICE; break;
            case ServiceState.STATE_EMERGENCY_ONLY: svc = SERVICE_EMERGENCY_ONLY; break;
            case ServiceState.STATE_POWER_OFF: svc = SERVICE_POWER_OFF; break;
            default: svc = SERVICE_OUT_OF_SERVICE; break;
        }
        synchronized (lock) {
            if (!started || sessionGen != gen) return;
            slots[idx].serviceState = svc;
            slots[idx].roaming = state.getRoaming();
            if (Build.VERSION.SDK_INT < 31 && subTm != null) {
                slots[idx].networkTech = readLegacyNetworkTech(subTm);
            }
        }
        publish();
    }

    static byte mapNetworkTech(int networkType, int overrideType, int sdkInt) {
        if (networkType == NETWORK_TYPE_NR) return TECH_5G;
        if (networkType == NETWORK_TYPE_IWLAN) return TECH_NONE;
        if (sdkInt >= 30) {
            if (overrideType == OVERRIDE_NR_NSA || overrideType == OVERRIDE_NR_NSA_MMWAVE
                    || overrideType == OVERRIDE_NR_ADVANCED) {
                return TECH_5G;
            }
            if (overrideType == OVERRIDE_LTE_CA || overrideType == OVERRIDE_LTE_ADV_PRO) {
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
            case NETWORK_TYPE_EHRPD:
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

    static String sanitizeCarrier(String raw) {
        if (raw == null) return "";
        String trimmed = raw.trim();
        byte[] utf8 = trimmed.getBytes(StandardCharsets.UTF_8);
        if (utf8.length < MAX_CARRIER_BYTES) return trimmed;
        int end = MAX_CARRIER_BYTES - 1;
        while (end > 0 && (utf8[end] & 0xC0) == 0x80) end--;
        return new String(Arrays.copyOf(utf8, end), StandardCharsets.UTF_8);
    }

    private static ByteBuffer reportHeader(int flags, int count, int dataSlot, int voiceSlot) {
        return ByteBuffer.allocate(RECORD_BYTES).order(ByteOrder.LITTLE_ENDIAN)
                .putInt(MAGIC).putInt(VERSION).putInt(flags)
                .putInt(count).putInt(dataSlot).putInt(voiceSlot).putInt(0);
    }

    private void publishEmpty() {
        BatteryLink.post(app, reportHeader(0, 0, -1, -1).array());
    }

    private void publish() {
        int flags = hasReadPhoneState(app) ? FLAG_PERMISSION_GRANTED : 0;
        ByteBuffer buf;
        synchronized (lock) {
            if (!started) return;
            if (airplaneMode) flags |= FLAG_AIRPLANE_MODE;
            if (mobileDataEnabled) flags |= FLAG_MOBILE_DATA_ENABLED;
            if (cellularActive) flags |= FLAG_CELLULAR_ACTIVE;
            if (wifiActive) flags |= FLAG_WIFI_ACTIVE;
            buf = reportHeader(flags, activeSimCount, defaultDataSlot, defaultVoiceSlot);
            for (SlotState s : slots) {
                byte[] carrier = s.carrier.getBytes(StandardCharsets.UTF_8);
                int len = Math.min(carrier.length, MAX_CARRIER_BYTES - 1);
                buf.put((byte) (s.present ? 1 : 0)).put(s.simState).put(s.signalLevel)
                        .put(s.networkTech).put(s.serviceState).put((byte) (s.roaming ? 1 : 0))
                        .put((byte) (s.isDataSim ? 1 : 0)).put((byte) 0).putInt(s.dbm)
                        .put((byte) len).put((byte) 0).put((byte) 0).put((byte) 0);
                byte[] padded = new byte[MAX_CARRIER_BYTES];
                System.arraycopy(carrier, 0, padded, 0, len);
                buf.put(padded);
            }
        }
        BatteryLink.post(app, buf.array());
    }
}
