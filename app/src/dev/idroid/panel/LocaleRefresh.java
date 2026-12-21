// SPDX-License-Identifier: GPL-3.0-or-later

package dev.idroid.panel;

import java.util.Locale;

/** Whether the resource locale changed in a way that needs the screen to be recreated. */
final class LocaleRefresh {
    private LocaleRefresh() { }

    static boolean needed(Locale have, Locale want) {
        return !have.getLanguage().equals(want.getLanguage())
                || !have.getScript().equals(want.getScript())
                || !have.getCountry().equals(want.getCountry())
                || !have.getVariant().equals(want.getVariant());
    }
}
