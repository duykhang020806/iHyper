// SPDX-License-Identifier: GPL-3.0-or-later

package dev.idroid.panel;

import java.nio.charset.StandardCharsets;

/**
 * JVM regression tests exercising the production CellularMapping helpers.
 */
public final class CellularMappingTest {
    private static void check(boolean cond, String msg) {
        if (!cond) throw new AssertionError(msg);
    }

    private static String repeat(String s, int count) {
        StringBuilder sb = new StringBuilder(s.length() * count);
        for (int i = 0; i < count; i++) sb.append(s);
        return sb.toString();
    }

    public static void main(String[] args) {
        // Android 10 (API 29) standalone NR must classify as 5G.
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_NR, 0, 29) == CellularMapping.TECH_5G, "API 29 NR -> 5G");
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_NR, 0, 34) == CellularMapping.TECH_5G, "API 34 NR -> 5G");
        // Android 11 (API 30) NR overrides including deprecated mmWave alias (4).
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_LTE, CellularMapping.OVERRIDE_NR_NSA, 30) == CellularMapping.TECH_5G, "API 30 NR_NSA -> 5G");
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_LTE, CellularMapping.OVERRIDE_NR_NSA_MMWAVE, 30) == CellularMapping.TECH_5G, "API 30 NR_NSA_MMWAVE -> 5G");
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_LTE, CellularMapping.OVERRIDE_NR_ADVANCED, 31) == CellularMapping.TECH_5G, "API 31 NR_ADV -> 5G");
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_LTE, CellularMapping.OVERRIDE_LTE_CA, 30) == CellularMapping.TECH_4G, "API 30 LTE_CA -> 4G");
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_LTE, CellularMapping.OVERRIDE_LTE_ADV_PRO, 30) == CellularMapping.TECH_4G, "API 30 LTE_ADV_PRO -> 4G");
        // Override ignored below API 30.
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_LTE, CellularMapping.OVERRIDE_NR_NSA, 29) == CellularMapping.TECH_4G, "API 29 ignores override");
        // IWLAN must not advertise cellular LTE/4G.
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_IWLAN, CellularMapping.OVERRIDE_LTE_CA, 33) == CellularMapping.TECH_NONE, "IWLAN -> NONE");
        // Legacy technologies.
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_EHRPD, 0, 28) == CellularMapping.TECH_3G, "EHRPD -> 3G");
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_HSPAP, 0, 26) == CellularMapping.TECH_3G, "HSPAP -> 3G");
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_UMTS, 0, 26) == CellularMapping.TECH_3G, "UMTS -> 3G");
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_EDGE, 0, 26) == CellularMapping.TECH_2G, "EDGE -> 2G");
        check(CellularMapping.mapNetworkTech(CellularMapping.NETWORK_TYPE_GPRS, 0, 26) == CellularMapping.TECH_2G, "GPRS -> 2G");
        // Android 11 (API 30) legacy callback ordering preserves display override on LTE only.
        check(CellularMapping.resolveNetworkTech(CellularMapping.NETWORK_TYPE_LTE, true, CellularMapping.OVERRIDE_NR_NSA, 30) == CellularMapping.TECH_5G, "API 30 LTE callback keeps NR_NSA override");
        check(CellularMapping.resolveNetworkTech(CellularMapping.NETWORK_TYPE_LTE, true, CellularMapping.OVERRIDE_NR_ADVANCED, 30) == CellularMapping.TECH_5G, "API 30 LTE callback keeps NR_ADVANCED override");
        check(CellularMapping.resolveNetworkTech(CellularMapping.NETWORK_TYPE_LTE, false, CellularMapping.OVERRIDE_NR_NSA, 30) == CellularMapping.TECH_4G, "API 30 without hasDisplayInfo uses LTE");
        check(CellularMapping.resolveNetworkTech(CellularMapping.NETWORK_TYPE_UMTS, true, CellularMapping.OVERRIDE_NR_NSA, 30) == CellularMapping.TECH_3G, "API 30 UMTS ignores stale LTE override");
        check(CellularMapping.resolveNetworkTech(CellularMapping.NETWORK_TYPE_IWLAN, true, CellularMapping.OVERRIDE_NR_NSA, 30) == CellularMapping.TECH_NONE, "API 30 IWLAN ignores stale LTE override");
        // Carrier sanitization + UTF-8 multibyte truncation boundary safety.
        check(CellularMapping.sanitizeCarrier(null).isEmpty(), "null carrier -> empty");
        check("Viettel".equals(CellularMapping.sanitizeCarrier("  Viettel  ")), "trimmed carrier");
        String viet = repeat("MạngDiĐộngViệtNam", 5);
        byte[] out = CellularMapping.sanitizeCarrier(viet).getBytes(StandardCharsets.UTF_8);
        check(out.length < CellularMapping.MAX_CARRIER_BYTES, "UTF-8 carrier truncated below 64 bytes");
        check(!CellularMapping.sanitizeCarrier(viet).contains("\uFFFD"), "no broken UTF-8 replacement char");
        System.out.println("CellularMappingTest: 23/23 passed");
    }
}
