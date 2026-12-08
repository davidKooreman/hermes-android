package com.hermesagent.ares.phoneuse

import org.json.JSONArray
import org.json.JSONObject

/**
 * Turns an accessibility snapshot into a compact, model-friendly JSON summary:
 * current app, visible text, and actionable elements with ids/bounds/centres.
 *
 * Safety: password-node text is never emitted, and nodes belonging to Ares
 * itself (e.g. a floating approval prompt) are dropped entirely.
 */
object ScreenSummary {
    const val PASSWORD_PLACEHOLDER = "[password field: contents hidden]"

    fun summarize(snapshot: ScreenSnapshot, ownPackage: String, maxElements: Int = 120, maxText: Int = 160): JSONObject {
        val elements = JSONArray()
        val visibleText = JSONArray()
        var truncated = false
        var interesting = 0
        for (node in snapshot.nodes) {
            if (PhonePolicy.isSelfPackage(node.packageName, ownPackage)) continue
            val actions = actionsOf(node)
            val label = labelOf(node, maxText)
            if (actions.length() == 0 && label == null) continue
            interesting++
            if (elements.length() >= maxElements) {
                truncated = true
                continue
            }
            val el = JSONObject().put("id", node.id)
            if (label != null) el.put("text", label)
            if (node.password) {
                el.put("password", true)
            } else {
                node.contentDescription?.takeIf { it.isNotBlank() && it != node.text && node.text?.isNotBlank() == true }
                    ?.let { el.put("desc", clip(it, maxText)) }
                node.hint?.takeIf { it.isNotBlank() && node.editable }?.let { el.put("hint", clip(it, maxText)) }
            }
            node.className?.substringAfterLast('.')?.takeIf { it.isNotBlank() }?.let { el.put("class", it) }
            node.viewId?.substringAfterLast('/')?.takeIf { it.isNotBlank() }?.let { el.put("view_id", it) }
            if (!node.bounds.isEmpty) {
                el.put("bounds", node.bounds.toJson())
                el.put("center", JSONArray().put(node.bounds.centerX).put(node.bounds.centerY))
            }
            if (actions.length() > 0) el.put("actions", actions)
            if (node.checkable) el.put("checked", node.checked)
            if (node.focused) el.put("focused", true)
            if (node.selected) el.put("selected", true)
            if (!node.enabled) el.put("enabled", false)
            elements.put(el)
            if (label != null && !node.password) visibleText.put(label)
        }
        return JSONObject()
            .put("package", snapshot.foregroundPackage ?: JSONObject.NULL)
            .put("screen", JSONArray().put(snapshot.screenWidth).put(snapshot.screenHeight))
            .put("elements", elements)
            .put("visible_text", visibleText)
            .put("element_count", interesting)
            .put("truncated", truncated)
    }

    private fun actionsOf(node: UiNode): JSONArray {
        val out = JSONArray()
        if (node.clickable || node.checkable) out.put("click")
        if (node.longClickable) out.put("long_click")
        if (node.editable) out.put("type")
        if (node.scrollable) out.put("scroll")
        return out
    }

    private fun labelOf(node: UiNode, maxText: Int): String? {
        if (node.password) return PASSWORD_PLACEHOLDER
        val raw = node.text?.takeIf { it.isNotBlank() } ?: node.contentDescription?.takeIf { it.isNotBlank() }
        return raw?.let { clip(it, maxText) }
    }

    private fun clip(s: String, max: Int): String {
        val oneLine = s.replace(Regex("\\s+"), " ").trim()
        return if (oneLine.length <= max) oneLine else oneLine.take(max) + "…"
    }
}
