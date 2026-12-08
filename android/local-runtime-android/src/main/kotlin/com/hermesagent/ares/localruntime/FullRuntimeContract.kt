package com.hermesagent.ares.localruntime

/**
 * Wire contract between the native full runtime and Dart (`com.hermesagent.ares/local_runtime`).
 *
 * The embedded runtime is the full Hermes profile (cloud providers, every toolset, terminal);
 * only the on-device model is text-only and foreground-only. Dart's Local Hermes notices read
 * `basicChatTextOnly` (absent = legacy text-only), and `setBackgroundEnabled` answers
 * `{ok, enabled}` on top of the status map (docs/ng-mobile-full-ui.md).
 */
internal object FullRuntimeContract {
    const val PROFILE = "mobile-full"

    /** Profile flags shared by `getCapabilities` and `runtimeCapabilities`. */
    val profileFlags: Map<String, Any?> = mapOf(
        "profile" to PROFILE,
        "basicChatTextOnly" to false,
        "backgroundSupported" to true,
    )

    val bundledProviderSdks: List<String> = listOf(
        "openai", "anthropic", "mistralai", "boto3", "google-auth", "azure-identity",
    )

    val unavailableProviderSdks: Map<String, String> = emptyMap()

    fun backgroundEnabledReply(status: Map<String, Any?>, enabled: Boolean): Map<String, Any?> =
        status + mapOf("ok" to true, "enabled" to enabled)
}
