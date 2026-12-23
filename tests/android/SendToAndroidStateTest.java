// SPDX-License-Identifier: GPL-3.0-or-later

package dev.idroid.panel;

import java.io.File;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;

/** JVM regression tests for {@link SendToAndroidState#pruneSizes}. */
public final class SendToAndroidStateTest {
    private static void check(boolean cond, String msg) {
        if (!cond) throw new AssertionError(msg);
    }

    public static void main(String[] args) {
        File sendDir = new File("/tmp/storage/Send to Android");
        File dlDir = new File("/tmp/storage/Downloads");
        File keep = new File(sendDir, "keep.txt");
        File stale = new File(sendDir, "deleted.txt");
        File otherDir = new File(dlDir, "dl.bin");
        File nested = new File(new File(sendDir, "sub"), "nested.txt");

        Map<String, String> sizes = new HashMap<>();
        sizes.put(keep.getPath(), "10 100");
        sizes.put(stale.getPath(), "20 200");
        sizes.put(otherDir.getPath(), "30 300");
        sizes.put(nested.getPath(), "40 400");

        SendToAndroidState.pruneSizes(sizes, sendDir, Collections.singleton(keep.getPath()));
        check(sizes.containsKey(keep.getPath()), "existing file kept");
        check(!sizes.containsKey(stale.getPath()), "deleted file pruned");
        check(sizes.containsKey(otherDir.getPath()), "other directory untouched");
        check(sizes.containsKey(nested.getPath()), "nested directory untouched");
        System.out.println("SendToAndroidStateTest: 4/4 passed");
    }
}
