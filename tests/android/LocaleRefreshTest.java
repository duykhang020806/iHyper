// SPDX-License-Identifier: GPL-3.0-or-later

package dev.idroid.panel;

import java.util.Locale;

public class LocaleRefreshTest {
    private static void check(String have, String want, boolean expected) {
        boolean actual = LocaleRefresh.needed(Locale.forLanguageTag(have), Locale.forLanguageTag(want));
        if (actual != expected) throw new AssertionError(have + " -> " + want + ": " + actual);
    }

    public static void main(String[] args) {
        check("zh-Hans-CN", "zh-Hans-CN", false);
        check("zh-Hans-CN", "zh-Hant-CN", true);
        check("en-US", "en-GB", true);
        check("en-US", "de-DE", true);
        check("sl-rozaj", "sl", true);
        System.out.println("LocaleRefreshTest passed");
    }
}
