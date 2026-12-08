package com.hermesagent.ares.phoneuse

data class PolicyDecision(val allowed: Boolean, val code: String, val message: String) {
    companion object {
        val ALLOW = PolicyDecision(true, "ok", "")
        fun refuse(code: String, message: String) = PolicyDecision(false, code, message)
    }
}

/**
 * What a tool call would act on: the package owning the target window/node and
 * whether the target is a password field. The engine resolves these from the
 * device before asking the policy.
 */
data class TargetContext(val targetPackage: String? = null, val targetIsPassword: Boolean = false)

/**
 * Authoritative, process-local phone-use policy. It runs inside the Kotlin
 * bridge for every call, independently of the Hermes approval gate, so a
 * model or plugin bug in Python can never bypass it.
 *
 * Order: master toggle → category toggle → Ares self-protection → protected
 * system apps (permission controller / package installer, so the agent cannot
 * grant itself permissions) → password fields.
 */
object PhonePolicy {
    /** Every Ares build (store, F-Droid, localdebug) and its private processes. */
    private const val ARES_PREFIX = "com.hermesagent."

    val PROTECTED_PACKAGES: Set<String> = setOf(
        "com.android.permissioncontroller",
        "com.google.android.permissioncontroller",
        "com.android.packageinstaller",
        "com.google.android.packageinstaller",
    )

    /** Tools whose target is a screen window/node or app, so the target package matters. */
    private val TARGETED_TOOLS = setOf(
        PhoneTool.SCREEN_READ, PhoneTool.SCREENSHOT, PhoneTool.TAP, PhoneTool.TYPE,
        PhoneTool.SWIPE, PhoneTool.SCROLL, PhoneTool.NAVIGATE, PhoneTool.OPEN_APP,
    )

    /** Tools that must never interact with a password field. */
    private val PASSWORD_SENSITIVE = setOf(PhoneTool.TAP, PhoneTool.TYPE)

    fun isSelfPackage(pkg: String?, ownPackage: String): Boolean {
        if (pkg.isNullOrBlank()) return false
        val base = pkg.substringBefore(':')
        return base == ownPackage || base.startsWith(ARES_PREFIX)
    }

    fun isProtectedPackage(pkg: String?): Boolean = pkg != null && pkg.substringBefore(':') in PROTECTED_PACKAGES

    fun decide(
        tool: PhoneTool,
        settings: PhoneUseSettings,
        ownPackage: String,
        target: TargetContext = TargetContext(),
    ): PolicyDecision {
        val category = tool.category ?: return PolicyDecision.ALLOW // status only
        if (!settings.masterEnabled) {
            return PolicyDecision.refuse(
                "phone_use_disabled",
                "Phone use is turned off. The user can enable it in Ares → Settings → Phone use.",
            )
        }
        if (category !in settings.enabled) {
            return PolicyDecision.refuse(
                "category_disabled",
                "The '${category.key}' phone-use category is turned off in Ares → Settings → Phone use.",
            )
        }
        if (tool in TARGETED_TOOLS) {
            if (isSelfPackage(target.targetPackage, ownPackage)) {
                return PolicyDecision.refuse(
                    "self_app_blocked",
                    "Phone use never reads or acts inside Ares itself (including its approval prompts). " +
                        "Open another app first.",
                )
            }
            if (isProtectedPackage(target.targetPackage)) {
                return PolicyDecision.refuse(
                    "protected_app_blocked",
                    "Phone use cannot operate the system permission controller or package installer.",
                )
            }
        }
        if (tool in PASSWORD_SENSITIVE && target.targetIsPassword) {
            return PolicyDecision.refuse(
                "password_field_blocked",
                "That is a password field. Phone use never reads or types secrets; ask the user to enter it.",
            )
        }
        return PolicyDecision.ALLOW
    }
}
