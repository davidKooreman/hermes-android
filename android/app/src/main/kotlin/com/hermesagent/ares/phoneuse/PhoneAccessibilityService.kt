package com.hermesagent.ares.phoneuse

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.util.Base64
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Ares phone-use AccessibilityService. The user must enable it explicitly in
 * Android Settings → Accessibility; Ares never enables it for them.
 *
 * Declared in the `:local_hermes` process (the one hosting embedded Hermes) so
 * the Python plugin reaches it in-process through [PhoneUseBridge]. It performs
 * nothing on its own: it only answers bridge calls, after [PhoneUseEngine]'s
 * policy has allowed them. It does not record events.
 */
class PhoneAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: PhoneAccessibilityService? = null
            private set

        private const val MAX_NODES = 1500
        private const val MAX_DEPTH = 64
    }

    private val nodeLock = Any()
    private var lastNodes: Map<String, AccessibilityNodeInfo> = emptyMap()
    private val shotExecutor = Executors.newSingleThreadExecutor { r -> Thread(r, "ares-phone-shot").apply { isDaemon = true } }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        PhoneUseBridge.attach(applicationContext)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit

    override fun onInterrupt() = Unit

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        instance = null
        synchronized(nodeLock) { lastNodes = emptyMap() }
        shotExecutor.shutdownNow()
        super.onDestroy()
    }

    // ------------------------------------------------------------------ reading

    private fun activeAppWindowRoot(): AccessibilityNodeInfo? {
        val ws = runCatching { windows }.getOrNull().orEmpty()
        val app = ws.firstOrNull { it.type == AccessibilityWindowInfo.TYPE_APPLICATION && it.isActive }
            ?: ws.firstOrNull { it.type == AccessibilityWindowInfo.TYPE_APPLICATION && it.isFocused }
        return app?.root ?: rootInActiveWindow
    }

    fun foregroundPackage(): String? = activeAppWindowRoot()?.packageName?.toString()

    fun packageAt(x: Int, y: Int): String? {
        val ws = runCatching { windows }.getOrNull().orEmpty().sortedByDescending { it.layer }
        val r = Rect()
        for (w in ws) {
            w.getBoundsInScreen(r)
            if (r.contains(x, y)) {
                val pkg = w.root?.packageName?.toString()
                if (pkg != null) return pkg
                // Window without a readable root (e.g. system decor): fall through.
            }
        }
        return foregroundPackage()
    }

    fun snapshot(): ScreenSnapshot? {
        val root = activeAppWindowRoot() ?: return null
        val out = ArrayList<UiNode>()
        val map = LinkedHashMap<String, AccessibilityNodeInfo>()
        fun walk(n: AccessibilityNodeInfo?, depth: Int) {
            if (n == null || out.size >= MAX_NODES || depth > MAX_DEPTH) return
            if (n.isVisibleToUser) {
                val id = "e${out.size + 1}"
                map[id] = n
                out += toUiNode(n, id)
            }
            for (i in 0 until n.childCount) walk(runCatching { n.getChild(i) }.getOrNull(), depth + 1)
        }
        walk(root, 0)
        synchronized(nodeLock) { lastNodes = map }
        val dm = resources.displayMetrics
        return ScreenSnapshot(root.packageName?.toString(), out, dm.widthPixels, dm.heightPixels)
    }

    private fun toUiNode(n: AccessibilityNodeInfo, id: String): UiNode {
        val r = Rect()
        n.getBoundsInScreen(r)
        val hint = if (Build.VERSION.SDK_INT >= 26) n.hintText?.toString() else null
        return UiNode(
            id = id,
            packageName = n.packageName?.toString(),
            className = n.className?.toString(),
            // Never copy a password node's text out of the framework object.
            text = if (n.isPassword) null else n.text?.toString(),
            contentDescription = n.contentDescription?.toString(),
            viewId = n.viewIdResourceName,
            hint = hint,
            bounds = Bounds(r.left, r.top, r.right, r.bottom),
            clickable = n.isClickable,
            longClickable = n.isLongClickable,
            editable = n.isEditable,
            scrollable = n.isScrollable,
            checkable = n.isCheckable,
            checked = n.isChecked,
            focused = n.isFocused,
            password = n.isPassword,
            enabled = n.isEnabled,
            selected = n.isSelected,
        )
    }

    private fun liveNode(id: String): AccessibilityNodeInfo? {
        val n = synchronized(nodeLock) { lastNodes[id] } ?: return null
        return if (runCatching { n.refresh() }.getOrDefault(false)) n else null
    }

    fun nodeById(id: String): UiNode? = liveNode(id)?.let { toUiNode(it, id) }

    fun focusedInput(): UiNode? {
        val f = runCatching { findFocus(AccessibilityNodeInfo.FOCUS_INPUT) }.getOrNull() ?: return null
        val id = "f0"
        synchronized(nodeLock) { lastNodes = lastNodes + (id to f) }
        return toUiNode(f, id)
    }

    // ------------------------------------------------------------------ acting

    fun click(id: String, longPress: Boolean): Boolean {
        val node = liveNode(id) ?: return false
        val action = if (longPress) AccessibilityNodeInfo.ACTION_LONG_CLICK else AccessibilityNodeInfo.ACTION_CLICK
        var cur: AccessibilityNodeInfo? = node
        var hops = 0
        while (cur != null && hops < 6) {
            if ((if (longPress) cur.isLongClickable else cur.isClickable) && cur.performAction(action)) return true
            cur = cur.parent
            hops++
        }
        val r = Rect()
        node.getBoundsInScreen(r)
        return !r.isEmpty && tapAt(r.centerX(), r.centerY(), longPress)
    }

    fun tapAt(x: Int, y: Int, longPress: Boolean): Boolean {
        val path = Path().apply { moveTo(x.toFloat(), y.toFloat()) }
        return gesture(path, if (longPress) 700L else 60L)
    }

    fun swipe(x1: Int, y1: Int, x2: Int, y2: Int, durationMs: Long): Boolean {
        val path = Path().apply {
            moveTo(x1.toFloat(), y1.toFloat())
            lineTo(x2.toFloat(), y2.toFloat())
        }
        return gesture(path, durationMs)
    }

    private fun gesture(path: Path, durationMs: Long): Boolean {
        val g = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0L, durationMs.coerceAtLeast(1L)))
            .build()
        val latch = CountDownLatch(1)
        val ok = AtomicBoolean(false)
        val dispatched = dispatchGesture(
            g,
            object : GestureResultCallback() {
                override fun onCompleted(gestureDescription: GestureDescription?) {
                    ok.set(true); latch.countDown()
                }

                override fun onCancelled(gestureDescription: GestureDescription?) {
                    latch.countDown()
                }
            },
            null,
        )
        if (!dispatched) return false
        latch.await(durationMs + 3000L, TimeUnit.MILLISECONDS)
        return ok.get()
    }

    fun setText(id: String?, text: String): Boolean {
        val node = (if (id != null) liveNode(id) else null)
            ?: runCatching { findFocus(AccessibilityNodeInfo.FOCUS_INPUT) }.getOrNull()
            ?: return false
        if (node.isPassword) return false // defence in depth; the engine already refused
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        }
        return node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    fun scroll(id: String?, direction: String): Boolean {
        val target = (if (id != null) liveNode(id) else null) ?: largestScrollable()
        if (target != null) {
            val specific = when (direction) {
                "down" -> AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_DOWN
                "up" -> AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_UP
                "left" -> AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_LEFT
                else -> AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_RIGHT
            }
            if (target.performAction(specific.id)) return true
            val generic = if (direction == "down" || direction == "right") {
                AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
            } else {
                AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
            }
            if (target.performAction(generic)) return true
        }
        // Fallback: a swipe across the middle of the screen (content moves opposite to the finger).
        val dm = resources.displayMetrics
        val cx = dm.widthPixels / 2
        val cy = dm.heightPixels / 2
        val dy = dm.heightPixels / 4
        val dx = dm.widthPixels / 4
        return when (direction) {
            "down" -> swipe(cx, cy + dy, cx, cy - dy, 350)
            "up" -> swipe(cx, cy - dy, cx, cy + dy, 350)
            "right" -> swipe(cx + dx, cy, cx - dx, cy, 350)
            else -> swipe(cx - dx, cy, cx + dx, cy, 350)
        }
    }

    private fun largestScrollable(): AccessibilityNodeInfo? {
        val root = activeAppWindowRoot() ?: return null
        var best: AccessibilityNodeInfo? = null
        var bestArea = 0L
        val r = Rect()
        var visited = 0
        fun walk(n: AccessibilityNodeInfo?, depth: Int) {
            if (n == null || visited > MAX_NODES || depth > MAX_DEPTH) return
            visited++
            if (n.isScrollable && n.isVisibleToUser) {
                n.getBoundsInScreen(r)
                val area = r.width().toLong() * r.height().toLong()
                if (area > bestArea) { bestArea = area; best = n }
            }
            for (i in 0 until n.childCount) walk(runCatching { n.getChild(i) }.getOrNull(), depth + 1)
        }
        walk(root, 0)
        return best
    }

    fun globalAction(action: String): Boolean = performGlobalAction(
        when (action) {
            "back" -> GLOBAL_ACTION_BACK
            "home" -> GLOBAL_ACTION_HOME
            "recents" -> GLOBAL_ACTION_RECENTS
            "notifications" -> GLOBAL_ACTION_NOTIFICATIONS
            "quick_settings" -> GLOBAL_ACTION_QUICK_SETTINGS
            else -> return false
        },
    )

    /** API 30+: capture, convert to software bitmap, downscale, JPEG-encode. */
    fun screenshot(maxDimension: Int): PhoneScreenshot {
        if (Build.VERSION.SDK_INT < 30) return PhoneScreenshot(false, error = "unsupported_android_version")
        val latch = CountDownLatch(1)
        val result = AtomicReference<PhoneScreenshot>(PhoneScreenshot(false, error = "screenshot_timeout"))
        takeScreenshot(
            Display.DEFAULT_DISPLAY,
            shotExecutor,
            object : TakeScreenshotCallback {
                override fun onSuccess(screenshot: ScreenshotResult0) {
                    try {
                        result.set(encode(screenshot, maxDimension))
                    } catch (t: Throwable) {
                        result.set(PhoneScreenshot(false, error = "screenshot_encode_failed"))
                    } finally {
                        runCatching { screenshot.hardwareBuffer.close() }
                        latch.countDown()
                    }
                }

                override fun onFailure(errorCode: Int) {
                    result.set(PhoneScreenshot(false, error = "screenshot_error_$errorCode"))
                    latch.countDown()
                }
            },
        )
        latch.await(6, TimeUnit.SECONDS)
        return result.get()
    }

    private fun encode(shot: ScreenshotResult0, maxDimension: Int): PhoneScreenshot {
        val hw = Bitmap.wrapHardwareBuffer(shot.hardwareBuffer, shot.colorSpace)
            ?: return PhoneScreenshot(false, error = "screenshot_wrap_failed")
        val soft = hw.copy(Bitmap.Config.ARGB_8888, false)
        hw.recycle()
        val w = soft.width
        val h = soft.height
        val scale = minOf(1.0, maxDimension.toDouble() / maxOf(w, h).toDouble())
        val outBmp = if (scale < 1.0) {
            Bitmap.createScaledBitmap(soft, (w * scale).toInt().coerceAtLeast(1), (h * scale).toInt().coerceAtLeast(1), true)
        } else {
            soft
        }
        val bytes = ByteArrayOutputStream()
        outBmp.compress(Bitmap.CompressFormat.JPEG, 70, bytes)
        val res = PhoneScreenshot(
            ok = true,
            mimeType = "image/jpeg",
            base64 = Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP),
            width = outBmp.width,
            height = outBmp.height,
        )
        if (outBmp !== soft) outBmp.recycle()
        soft.recycle()
        return res
    }
}

/** Alias: the framework's screenshot result class clashes with our [PhoneScreenshot]. */
private typealias ScreenshotResult0 = AccessibilityService.ScreenshotResult
