package com.hermesagent.hermes_android

import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/**
 * Embedded mini-chat popup rendered inside an Android 11+ Chat Bubble.
 *
 * Displays live messages for the pinned agent and relays new prompts back to
 * the primary Ares Flutter engine via [AgentBubblesPlugin].
 */
class BubbleChatActivity : Activity() {
    companion object {
        const val EXTRA_AGENT_NAME = "agent_name"
        const val EXTRA_AGENT_TITLE = "agent_title"
    }

    private lateinit var agentName: String
    private lateinit var agentTitle: String
    private lateinit var statusView: TextView
    private lateinit var messagesContainer: LinearLayout
    private lateinit var scrollView: ScrollView
    private lateinit var input: EditText
    private lateinit var sendButton: Button

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        agentName = intent?.getStringExtra(EXTRA_AGENT_NAME)?.takeIf { it.isNotBlank() } ?: "default"
        agentTitle = intent?.getStringExtra(EXTRA_AGENT_TITLE)?.takeIf { it.isNotBlank() } ?: agentName

        setContentView(buildUi())
        AgentBubblesPlugin.registerListener(agentName, ::renderState)
        AgentBubblesPlugin.dispatchOpen(agentName)
    }

    override fun onDestroy() {
        AgentBubblesPlugin.unregisterListener(agentName)
        super.onDestroy()
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics,
        ).toInt()

    private fun buildUi(): View {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#111318"))
        }

        // Header
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.parseColor("#191D26"))
            setPadding(dp(14), dp(10), dp(10), dp(10))
        }
        val titleColumn = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        val titleView = TextView(this).apply {
            text = agentTitle
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            paint.isFakeBoldText = true
        }
        statusView = TextView(this).apply {
            text = "Ares bubble"
            setTextColor(Color.parseColor("#9BA3B4"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
        }
        titleColumn.addView(titleView)
        titleColumn.addView(statusView)

        val openButton = Button(this).apply {
            text = "Open"
            isAllCaps = false
            setTextColor(Color.WHITE)
            setBackgroundColor(Color.TRANSPARENT)
            setOnClickListener {
                AgentBubblesPlugin.dispatchOpenMain(this@BubbleChatActivity, agentName)
            }
        }
        header.addView(titleColumn)
        header.addView(openButton)
        root.addView(header)

        // Messages
        scrollView = ScrollView(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                0,
                1f,
            )
            isFillViewport = true
        }
        messagesContainer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(12), dp(12), dp(12))
        }
        scrollView.addView(messagesContainer)
        root.addView(scrollView)

        // Composer
        val composerRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.parseColor("#191D26"))
            setPadding(dp(10), dp(8), dp(10), dp(8))
        }
        input = EditText(this).apply {
            hint = "Message $agentTitle…"
            setHintTextColor(Color.parseColor("#7D8596"))
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            imeOptions = EditorInfo.IME_ACTION_SEND
            maxLines = 3
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEND) {
                    sendCurrentText()
                    true
                } else {
                    false
                }
            }
        }
        sendButton = Button(this).apply {
            text = "Send"
            isAllCaps = false
            setTextColor(Color.WHITE)
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#3B82F6"))
                cornerRadius = dp(10).toFloat()
            }
            setOnClickListener { sendCurrentText() }
        }
        composerRow.addView(input)
        composerRow.addView(sendButton)
        root.addView(composerRow)

        renderState(
            AgentBubblesPlugin.getState(agentName) ?: BubbleAgentState(
                name = agentName,
                title = agentTitle,
                busy = false,
                error = null,
                messages = emptyList(),
            ),
        )
        return root
    }

    private fun sendCurrentText() {
        val text = input.text?.toString()?.trim().orEmpty()
        if (text.isEmpty()) return
        input.setText("")
        AgentBubblesPlugin.dispatchSend(agentName, text)
    }

    private fun renderState(state: BubbleAgentState) {
        statusView.text = when {
            state.error != null -> state.error
            state.busy -> "Working…"
            else -> "Ares bubble"
        }
        sendButton.isEnabled = !state.busy
        messagesContainer.removeAllViews()
        if (state.messages.isEmpty()) {
            val empty = TextView(this).apply {
                text = "Start a quick chat with ${state.title}"
                setTextColor(Color.parseColor("#8A93A5"))
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                gravity = Gravity.CENTER
                setPadding(dp(12), dp(24), dp(12), dp(24))
            }
            messagesContainer.addView(empty)
            return
        }
        for (msg in state.messages) {
            val isUser = msg.role == "user"
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = if (isUser) Gravity.END else Gravity.START
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply {
                    bottomMargin = dp(8)
                }
            }
            val bubble = TextView(this).apply {
                text = msg.text
                setTextColor(Color.WHITE)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                setPadding(dp(12), dp(8), dp(12), dp(8))
                background = GradientDrawable().apply {
                    setColor(
                        if (isUser) Color.parseColor("#3B82F6") else Color.parseColor("#232836"),
                    )
                    cornerRadius = dp(14).toFloat()
                }
            }
            row.addView(bubble)
            messagesContainer.addView(row)
        }
        scrollView.post { scrollView.fullScroll(View.FOCUS_DOWN) }
    }
}
