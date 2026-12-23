// SPDX-License-Identifier: GPL-3.0-or-later

package dev.idroid.panel;

import java.io.File;
import java.util.Collections;
import java.util.HashSet;
import java.util.Iterator;
import java.util.Map;
import java.util.Set;

/** Pure-Java state transitions and download-mark pruning for {@link SendToAndroid}. */
final class SendToAndroidState {
    private SendToAndroidState() {}

    static boolean shouldUnwatch(boolean hasWatch, File lastStorage, File nextStorage) {
        if (!hasWatch) return false;
        return nextStorage == null || !nextStorage.equals(lastStorage);
    }

    static long downloadMark(long since, long newest, long waiting) {
        return waiting == Long.MAX_VALUE ? newest : Math.max(since, Math.min(newest, waiting - 1));
    }

    static Set<String> pruneDone(long mark, Set<String> currentDone) {
        if (currentDone == null || currentDone.isEmpty()) return Collections.emptySet();
        Set<String> kept = new HashSet<>();
        for (String k : currentDone) {
            int nl = k.lastIndexOf('\n');
            if (nl < 0) continue;
            String[] parts = k.substring(nl + 1).split(" ");
            if (parts.length == 2) {
                try {
                    if (Long.parseLong(parts[1]) > mark) kept.add(k);
                } catch (NumberFormatException ignored) {
                }
            }
        }
        return kept;
    }

    static boolean downloadsChanged(long since, long mark, Set<String> storedDone, Set<String> kept) {
        Set<String> prev = storedDone != null ? storedDone : Collections.emptySet();
        return mark != since || !kept.equals(prev);
    }

    /** Removes tracked size entries belonging directly to dir that are no longer in present. */
    static void pruneSizes(Map<String, String> sizes, File dir, Set<String> present) {
        if (sizes == null || sizes.isEmpty() || dir == null) return;
        String prefix = dir.getPath() + File.separator;
        Iterator<String> it = sizes.keySet().iterator();
        while (it.hasNext()) {
            String path = it.next();
            if (!path.startsWith(prefix)) continue;
            if (path.indexOf(File.separatorChar, prefix.length()) >= 0) continue;
            if (present == null || !present.contains(path)) it.remove();
        }
    }
}
