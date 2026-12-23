// SPDX-License-Identifier: GPL-3.0-or-later

package dev.idroid.panel;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;

/**
 * Pure Java cellular RAT mapping and carrier-name sanitization helpers shared
 * by CellularLink and JVM unit tests (no Android SDK dependency).
 */
final class CellularMapping {
    static final int MAX_CARRIER_BYTES = 64;

    static final byte TECH_NONE = 0, TECH_2G = 1, TECH_3G = 2, TECH_4G = 3, TECH_5G = 4;

    // Android TelephonyManager / TelephonyDisplayInfo constants (API 26–34).
    static final int NETWORK_TYPE_GPRS = 1, NETWORK_TYPE_EDGE = 2, NETWORK_TYPE_UMTS = 3;
    static final int NETWORK_TYPE_CDMA = 4, NETWORK_TYPE_EVDO_0 = 5, NETWORK_TYPE_EVDO_A = 6;
    static final int NETWORK_TYPE_1XRTT = 7, NETWORK_TYPE_HSDPA = 8, NETWORK_TYPE_HSUPA = 9;
    static final int NETWORK_TYPE_HSPA = 10, NETWORK_TYPE_EVDO_B = 12, NETWORK_TYPE_LTE = 13;
    static final int NETWORK_TYPE_EHRPD = 14, NETWORK_TYPE_HSPAP = 15, NETWORK_TYPE_IWLAN = 18;
    static final int NETWORK_TYPE_NR = 20;

    static final int OVERRIDE_LTE_CA = 1, OVERRIDE_LTE_ADV_PRO = 2;
    static final int OVERRIDE_NR_NSA = 3, OVERRIDE_NR_NSA_MMWAVE = 4, OVERRIDE_NR_ADVANCED = 5;

    private CellularMapping() { }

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
            case NETWORK_TYPE_LTE:
                return TECH_4G;
            case NETWORK_TYPE_UMTS:
            case NETWORK_TYPE_HSDPA:
            case NETWORK_TYPE_HSUPA:
            case NETWORK_TYPE_HSPA:
            case NETWORK_TYPE_HSPAP:
            case NETWORK_TYPE_EVDO_0:
            case NETWORK_TYPE_EVDO_A:
            case NETWORK_TYPE_EVDO_B:
            case NETWORK_TYPE_EHRPD:
                return TECH_3G;
            case NETWORK_TYPE_GPRS:
            case NETWORK_TYPE_EDGE:
            case NETWORK_TYPE_CDMA:
            case NETWORK_TYPE_1XRTT:
                return TECH_2G;
            default:
                return TECH_NONE;
        }
    }

    static byte resolveNetworkTech(int networkType, boolean hasDisplayInfo, int displayOverride, int sdkInt) {
        int effectiveOverride = (hasDisplayInfo && networkType == NETWORK_TYPE_LTE) ? displayOverride : 0;
        return mapNetworkTech(networkType, effectiveOverride, sdkInt);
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
}
