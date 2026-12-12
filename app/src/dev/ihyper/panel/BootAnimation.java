// SPDX-License-Identifier: GPL-3.0-or-later

package dev.ihyper.panel;

import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;

/**
 * The splash animation behind the status text while the guest boots: iHyper's kinetic
 * prism monogram assembling cleanly at the display's native refresh rate.
 *
 * Allocation-free per frame so 120 Hz pacing stays free of GC jitter.
 */
final class BootAnimation {
    /** Seconds until the monogram finishes its entrance and settles into its breathing state. */
    static final float INTRO = 4.3f;
    /** Coordinate bounds in the emblem's units (PanelView matches the scaling & center). */
    static final float WIDTH = 232, TOP = -150, BOTTOM = 74;

    private static final float CENTER_Y = (TOP + BOTTOM) * 0.5f;  // -38

    private static final float[][] LEFT_PILLAR = {{-48, -42}, {-24, -30}, {-24, 48}, {-48, 36}};
    private static final float[][] LEFT_SPECULAR = {{-45, -37}, {-37, -33}, {-37, 41}, {-45, 37}};
    private static final float[][] RIGHT_PILLAR = {{24, -48}, {48, -36}, {48, 42}, {24, 30}};
    private static final float[][] RIGHT_SPECULAR = {{27, -43}, {35, -39}, {35, 35}, {27, 31}};
    private static final float[][] BRIDGE = {{-24, -4}, {24, -22}, {24, -4}, {-24, 14}};
    private static final float[][] BRIDGE_SHEEN = {{-20, -2}, {20, -17}, {20, -11}, {-20, 4}};
    private static final float[][] CORE_DIAMOND = {{0, -56}, {11, -43}, {0, -30}, {-11, -43}};
    private static final float[][] LOWER_FIN = {{0, 12}, {9, 24}, {0, 36}, {-9, 24}};

    private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint stroke = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path path = new Path();
    private final RectF oval = new RectF();

    BootAnimation() {
        fill.setStyle(Paint.Style.FILL);
        stroke.setStyle(Paint.Style.STROKE);
        stroke.setStrokeCap(Paint.Cap.ROUND);
    }

    private static float clamp(float x) {
        return x < 0f ? 0f : (x > 1f ? 1f : x);
    }

    private static float phase(float t, float start, float dur) {
        return clamp((t - start) / dur);
    }

    private static float easeOutCubic(float u) {
        float inv = 1f - u;
        return 1f - inv * inv * inv;
    }

    private static float easeOutBack(float u) {
        float t = u - 1f;
        return 1f + 2.2f * t * t * t + 1.2f * t * t;
    }

    private static int argbAlpha(int rgb, float a) {
        int alpha = Math.max(0, Math.min(255, Math.round(255f * a)));
        return (alpha << 24) | (rgb & 0x00FFFFFF);
    }

    private void drawPoly(Canvas c, float[][] pts, float ox, float oy, float unit, float sx, float sy, float dx, float dy) {
        path.rewind();
        for (int i = 0; i < pts.length; i++) {
            float x = ox + (pts[i][0] * sx + dx) * unit;
            float y = oy + (pts[i][1] * sy + dy) * unit;
            if (i == 0) path.moveTo(x, y);
            else path.lineTo(x, y);
        }
        path.close();
        c.drawPath(path, fill);
    }

    void draw(Canvas c, float cx, float cy, float unit, float t) {
        float oy = cy + CENTER_Y * unit;

        // 0.0 -> 0.9s: radial pulse wave expands cleanly from the focal origin.
        float wave = phase(t, 0.05f, 1.35f);
        if (wave > 0f && wave < 1f) {
            float r = (18f + 92f * easeOutCubic(wave)) * unit;
            stroke.setColor(argbAlpha(0x38BDF8, (1f - wave) * 0.45f));
            stroke.setStrokeWidth(Math.max(1f, 3.5f * (1f - wave * 0.5f) * unit));
            c.drawCircle(cx, oy - 43f * unit, r, stroke);
        }

        // Gentle post-entrance luminescence cycle.
        float breath = 0f;
        if (t > 2.8f) {
            breath = 0.5f + 0.5f * (float) Math.sin((t - 2.8f) * 2.2f);
        }

        // 0.25 -> 1.15s: focal diamond & lower prism fin materialize at center.
        float coreP = easeOutBack(phase(t, 0.2f, 0.85f));
        float coreAlpha = clamp(phase(t, 0.15f, 0.55f));
        if (coreAlpha > 0f) {
            float glowAlpha = (0.14f + 0.14f * breath) * coreAlpha;
            fill.setColor(argbAlpha(0x38BDF8, glowAlpha));
            c.drawCircle(cx, oy - 43f * unit, 22f * coreP * unit, fill);

            fill.setColor(argbAlpha(0xF8FAFC, coreAlpha));
            drawPoly(c, CORE_DIAMOND, cx, oy, unit, coreP, coreP, 0f, -43f * (1f - coreP));
        }

        float finP = easeOutCubic(phase(t, 0.85f, 0.75f));
        if (finP > 0f) {
            fill.setColor(argbAlpha(0x38BDF8, 0.75f * finP));
            drawPoly(c, LOWER_FIN, cx, oy, unit, finP, finP, 0f, 18f * (1f - finP));
        }

        // 0.65 -> 1.65s: left cyan & right indigo pillars slide inward into vertical lock.
        float pLeft = easeOutCubic(phase(t, 0.60f, 0.95f));
        if (pLeft > 0f) {
            float dx = -28f * (1f - pLeft);
            float dy = 14f * (1f - pLeft);
            fill.setColor(argbAlpha(0x38BDF8, pLeft));
            drawPoly(c, LEFT_PILLAR, cx, oy, unit, 1f, 0.75f + 0.25f * pLeft, dx, dy);
            fill.setColor(argbAlpha(0xFFFFFF, 0.28f * pLeft));
            drawPoly(c, LEFT_SPECULAR, cx, oy, unit, 1f, 0.75f + 0.25f * pLeft, dx, dy);
        }

        float pRight = easeOutCubic(phase(t, 0.72f, 0.95f));
        if (pRight > 0f) {
            float dx = 28f * (1f - pRight);
            float dy = -14f * (1f - pRight);
            fill.setColor(argbAlpha(0x6366F1, pRight));
            drawPoly(c, RIGHT_PILLAR, cx, oy, unit, 1f, 0.75f + 0.25f * pRight, dx, dy);
            fill.setColor(argbAlpha(0xFFFFFF, 0.22f * pRight));
            drawPoly(c, RIGHT_SPECULAR, cx, oy, unit, 1f, 0.75f + 0.25f * pRight, dx, dy);
        }

        // 1.35 -> 2.15s: frosted glass cross-bridge locks both pillars together.
        float br = easeOutCubic(phase(t, 1.35f, 0.80f));
        if (br > 0f) {
            fill.setColor(argbAlpha(0xE0F2FE, br));
            drawPoly(c, BRIDGE, cx, oy, unit, br, 1f, -24f * (1f - br), 8f * (1f - br));
            fill.setColor(argbAlpha(0xFFFFFF, 0.72f * br));
            drawPoly(c, BRIDGE_SHEEN, cx, oy, unit, br, 1f, -20f * (1f - br), 6f * (1f - br));
        }

        // 1.90 -> 3.05s: dual orbital speed arcs sweep around the monolith.
        float orb = easeOutCubic(phase(t, 1.90f, 1.15f));
        if (orb > 0f) {
            float r = 80.5f * unit;
            oval.set(cx - r, oy - r, cx + r, oy + r);
            stroke.setStrokeWidth(7.0f * unit);
            float sweep = 116f * orb;

            stroke.setColor(argbAlpha(0x38BDF8, (0.28f + 0.14f * breath) * orb));
            c.drawArc(oval, -148f, sweep, false, stroke);

            stroke.setColor(argbAlpha(0x818CF8, (0.28f + 0.14f * breath) * orb));
            c.drawArc(oval, 32f, sweep, false, stroke);
        }
    }
}
