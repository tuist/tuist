package dev.tuist.guild

import android.app.Activity
import android.app.AlertDialog
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.Editable
import android.text.InputFilter
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.InputType
import android.text.TextWatcher
import android.text.style.ForegroundColorSpan
import android.text.style.TtsSpan
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import org.json.JSONArray
import org.json.JSONObject

class MainActivity : Activity() {
    private lateinit var host: AppHost
    private lateinit var content: LinearLayout
    private val handler = Handler(Looper.getMainLooper())
    private var view = JSONObject()
    // The legacy preview browser is local; shared destinations belong to the core.
    private var previewsSelected = false
    private val screen: String
        get() = if (previewsSelected) "previews" else view.optJSONObject("navigation")?.optString("tab", "threads") ?: "threads"
    private val threadId: String?
        get() = view.optJSONObject("navigation")?.string("thread_id")?.takeIf { it.isNotBlank() }
    /** The lounge or direct conversation open in the selected Lounges or DMs tab. */
    private val roomId: String?
        get() = when (screen) { "lounges" -> "lounge_id"; "dms" -> "dm_id"; else -> null }
            ?.let { view.optJSONObject("navigation")?.string(it) }?.takeIf { it.isNotBlank() }
    private var intentConsumed = false
    // Adding another profile shows the login screen over the signed-in workspace.
    private var addingProfile = false
    private var ticket = 0L
    private var busy = false
    private var backCallback: android.window.OnBackInvokedCallback? = null
    private var browserPending: Boolean
        get() = AppCore.browserPending
        set(value) { AppCore.browserPending = value }
    private var project: String? = null
    private var track: String? = null
    private var search = ""
    private var page = 0
    private var hasNext = false
    private var previews = mutableListOf<JSONObject>()
    private var projects = emptyList<JSONObject>()
    private var tracks: JSONObject? = null
    private var detail: JSONObject? = null
    private var debounce: Runnable? = null
    private var threads = emptyList<JSONObject>()
    private var conversation: JSONObject? = null
    private var outgoing: JSONObject? = null
    private var reply = ""
    private var follow: Runnable? = null
    private var lounges: JSONObject? = null
    private var room: JSONObject? = null
    private var poll: Runnable? = null
    private var readSent = 0L
    /** Messages before the open lounge's latest page, oldest first, and where the next earlier page starts. */
    private var older = emptyList<JSONObject>()
    private var olderBefore: Any? = null
    /** The last rendered scroll view and the Lounges or DMs screen it showed, and how the next render places it. */
    private var lastScroll: ScrollView? = null
    private var scrolledPlace: String? = null
    private var scrollToLatest = false
    private var keepBottomOffset = false
    /** What the open conversation's latest content was at the last render, and whether it changed while the reader was away from the end. */
    private var latestMark: String? = null
    private var unseenActivity = false
    private var presence: Runnable? = null
    /** The inbox's live socket while the threads list shows, and the profile and generation it follows. */
    private var inboxLive: Live? = null
    private var inboxLiveKey: String? = null
    /** The person's AI subscriptions while Profile shows, kept live by their own socket. */
    private var subscriptions: List<JSONObject>? = null
    /** Subscription types not connected yet that can be added. */
    private var availableSubscriptions: List<String> = emptyList()
    private var subscriptionsUnavailable = false
    /** Model routing as `model_routing` shapes it, or null until loaded or when not offered. */
    private var modelRouting: JSONObject? = null
    /** The GitHub login Tuist checks repository access with, or null when none is connected. */
    private var githubLogin: String? = null
    private var subscriptionsLive: Live? = null
    private var subscriptionsLiveKey: String? = null
    /** MCP servers while Profile shows: the person's own and, keyed by handle, the selected organization's. */
    private var mcpServers: List<JSONObject>? = null
    private var organizationMcpServers: Pair<String, List<JSONObject>?>? = null
    private val promptDialogs = mutableMapOf<AlertDialog, () -> Boolean>()
    /** The pending ChatGPT sign-in's next poll. */
    private var chatGPTPoll: Runnable? = null
    private var visible = false
    private var update: JSONObject? = null
    private val searchInputId = View.generateViewId()
    private val replyInputId = View.generateViewId()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        host = AppHost(applicationContext)
        previewsSelected = savedInstanceState?.getBoolean("previews_selected") ?: false
        intentConsumed = savedInstanceState?.getBoolean("intent_consumed") ?: false
        addingProfile = savedInstanceState?.getBoolean("adding_profile") ?: false
        // Loads profiles and migrates local stores before any screen reads them.
        call("boot") {
            render()
            if (intentConsumed || !consumeIntent(intent)) {
                if (AppCore.pendingAuthorization != null) launchPendingSignIn()
                else load()
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean("previews_selected", previewsSelected)
        outState.putBoolean("intent_consumed", intentConsumed)
        outState.putBoolean("adding_profile", addingProfile)
        super.onSaveInstanceState(outState)
    }

    // Coming back from the browser or another app is when a new build may have landed.
    override fun onResume() {
        super.onResume()
        visible = true
        getSystemService(android.net.ConnectivityManager::class.java).registerDefaultNetworkCallback(homeNetwork)
        if (screen == "home") { loadHome(); loadPlugins() }
        if (openPlugin != null) loadPlugin()
        checkForUpdate()
        // Send what was written offline, such as threads started on a plane.
        if (active() != null) AppCore.submit("flush_outbox", JSONObject(), host) { }
        if (room != null) { markRead(); schedulePoll() }
        schedulePresence(0)
        // Changes made while away show when the socket joins.
        syncLive()
    }

    // Lounges are only polled, and the person only shows online, while someone can see them.
    override fun onPause() {
        visible = false
        AppCore.submit("cancel_prefetch", JSONObject().put("if_generation", view.optLong("generation", -1))
            .put("if_revision", view.optJSONObject("navigation")?.optLong("revision", -1)), host) { }
        home = null
        homeTicket++
        homeLoading = false
        getSystemService(android.net.ConnectivityManager::class.java).unregisterNetworkCallback(homeNetwork)
        homePoll?.let(handler::removeCallbacks)
        handler.removeCallbacks(pluginsPoll)
        handler.removeCallbacks(pluginPoll)
        if (screen == "home") render()
        poll?.let(handler::removeCallbacks)
        presence?.let(handler::removeCallbacks)
        syncLive()
        // Recreation resumes right away and keeps the connection.
        if (!isChangingConfigurations) AppCore.submit("presence_disconnect", JSONObject(), host) { }
        super.onPause()
    }

    /**
     * Keeps the person joined to their organization's presence about every 5 s. The core
     * owns the connection and marks people online in lounges answers; when who is online
     * changes, the open Lounges or DMs list is fetched again for its dots.
     */
    private fun schedulePresence(delay: Long) {
        presence?.let(handler::removeCallbacks)
        if (!visible) return
        presence = Runnable {
            if (!visible || isDestroyed) return@Runnable
            if (active() == null) { schedulePresence(5000); return@Runnable }
            AppCore.submit("presence", JSONObject(), host) { result ->
                val ids = result.optJSONObject("data")?.optJSONArray("online")?.objects()?.map { it.optLong("id") }?.toSet()
                runOnUiThread {
                    if (!visible || isDestroyed) return@runOnUiThread
                    if (ids != null && ids != online) {
                        val changed = online != null
                        online = ids
                        if (changed) { roomStale = true; refreshLounges() }
                    }
                    schedulePresence(5000)
                }
            }
        }
        handler.postDelayed(presence!!, delay)
    }

    /** Who the last presence answer said is online; null before the first. The open lounge's dots wait for its next poll. */
    private var online: Set<Long>? = null
    private var roomStale = false

    /** Fetches the Lounges or DMs list beside screen requests, like the lounge poll, so it never cancels them. */
    private fun refreshLounges() {
        if (screen != "lounges" && screen != "dms" || roomId != null || lounges == null || busy) return
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        val revision = view.optJSONObject("navigation")?.optLong("revision")
        AppCore.submit("lounges", JSONObject(), host) { result ->
            runOnUiThread {
                if (isDestroyed || busy || roomId != null || generation != view.optLong("generation", -1) ||
                    profile != view.optString("active_profile_id") ||
                    revision != view.optJSONObject("navigation")?.optLong("revision")) return@runOnUiThread
                lounges = result.optJSONObject("data") ?: return@runOnUiThread
                render()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        intentConsumed = false
        consumeIntent(intent)
    }

    override fun onDestroy() {
        ticket++
        promptDialogs.keys.toList().forEach { it.dismiss() }
        if (android.os.Build.VERSION.SDK_INT >= 33) {
            backCallback?.let { onBackInvokedDispatcher.unregisterOnBackInvokedCallback(it) }
            backCallback = null
        }
        inboxLive?.stop()
        inboxLive = null
        subscriptionsLive?.stop()
        subscriptionsLive = null
        handler.removeCallbacksAndMessages(null)
        if (browserPending && isFinishing && !isChangingConfigurations) {
            AppCore.submit("cancel_sign_in", JSONObject(), host) { }
        }
        super.onDestroy()
    }

    private fun consumeIntent(intent: Intent): Boolean {
        val uri = intent.data
        val navigation = intent.getStringExtra("navigate")
        // Remove both sources before submitting anything. Saved state also protects
        // recreation after process death, when Android may restore the launch Intent.
        intent.data = null
        intent.removeExtra("navigate")
        intentConsumed = true
        if (uri?.scheme == "luft" && uri.host == "mcp-callback" && uri.path.isNullOrEmpty()) {
            call("complete_mcp_server", JSONObject().put("url", uri.toString()), onFailure = {
                toast(R.string.mcp_sign_in_failed); render()
            }) {
                refreshMcpServers()
            }
            return true
        }
        if (uri?.scheme == "luft" && uri.host == "oauth-callback" && uri.path.isNullOrEmpty()) {
            browserPending = false
            call("finish_sign_in", JSONObject().put("url", uri.toString())) {
                reset(); addingProfile = false; previewsSelected = false; render(); load()
            }
            return true
        }
        val url = navigation ?: uri?.toString() ?: return false
        navigate("navigate", JSONObject().put("url", url))
        return true
    }

    private fun navigate(operation: String, args: JSONObject = JSONObject()) {
        call(operation, args) {
            home = null; homeTicket++; homeLoading = false
            homePoll?.let(handler::removeCallbacks)
            previewsSelected = false
            render(); load()
            if (view.optJSONObject("navigation")?.optBoolean("connect_github") == true && !browserPending) confirmConnectGitHub()
        }
    }

    private fun call(operation: String, args: JSONObject = JSONObject(), onFailure: (() -> Unit)? = null,
                     done: (Any?) -> Unit = { render() }) {
        // A URL is only a proposed destination. Keep the current data request
        // (including chained tracks/previews loads) alive until it is accepted.
        val navigationRequest = operation == "navigate" || operation == "select_tab" || operation == "navigation_back"
        val requestTicket = if (navigationRequest) ticket else ++ticket
        val generation = view.optLong("generation", -1)
        if (!navigationRequest) busy = true
        AppCore.submit(operation, args, host) { result ->
            runOnUiThread {
                if (isDestroyed || (!navigationRequest && requestTicket != ticket)) return@runOnUiThread
                if (!navigationRequest) busy = false
                val next = result.optJSONObject("view")
                if (next != null && (next.optLong("generation", -1) < generation ||
                    next.optLong("generation", -1) < view.optLong("generation", -1))) return@runOnUiThread
                if (next != null) {
                    val oldNavigation = view.optJSONObject("navigation")
                    val nextNavigation = next.optJSONObject("navigation")
                    if (next.optLong("generation", -1) == view.optLong("generation", -1) &&
                        nextNavigation != null && oldNavigation != null &&
                        nextNavigation.optLong("revision") < oldNavigation.optLong("revision")) return@runOnUiThread
                    if (view.has("generation") && (next.optLong("generation", -1) != view.optLong("generation", -1) ||
                        next.optString("active_profile_id") != view.optString("active_profile_id"))) reset()
                    if (nextNavigation?.optLong("revision") != oldNavigation?.optLong("revision")) {
                        follow?.let(handler::removeCallbacks)
                        poll?.let(handler::removeCallbacks)
                        conversation = null; room = null; readSent = 0; reply = ""; outgoing = null
                        older = emptyList(); olderBefore = null
                        closePlugin()
                    }
                    view = next
                }
                if (!result.isNull("error") && result.optString("error").isNotBlank()) {
                    if (operation == "begin_sign_in") browserPending = false
                    if (onFailure != null) { onFailure(); return@runOnUiThread }
                    // Backend and OAuth error text can contain credentials; expose only localized copy.
                    toast(R.string.request_failed)
                    render()
                    return@runOnUiThread
                }
                if (navigationRequest) {
                    ticket++
                    busy = false
                    debounce?.let(handler::removeCallbacks)
                }
                done(result.opt("data"))
            }
        }
    }

    private fun active(): JSONObject? = view.optJSONArray("profiles").objects()
        .firstOrNull { it.optString("id") == view.optString("active_profile_id") }

    private fun reset() {
        debounce?.let(handler::removeCallbacks)
        follow?.let(handler::removeCallbacks)
        poll?.let(handler::removeCallbacks)
        previewsSelected = false
        project = null; track = null; search = ""; page = 0
        projects = emptyList(); previews.clear(); tracks = null; detail = null
        threads = emptyList(); threadsSignInRequired = false; threadsAvailable = true; conversation = null; reply = ""; outgoing = null
        home = null; homeTicket++; homeLoading = false; homePoll?.let(handler::removeCallbacks)
        lounges = null; room = null; readSent = 0; older = emptyList(); olderBefore = null
        subscriptions = null; subscriptionsUnavailable = false; modelRouting = null; githubLogin = null
        mcpServers = null; organizationMcpServers = null
        closePlugin()
    }

    /** Loads the current screen's data. */
    private fun load() {
        if (active() == null) return
        checkForUpdate()
        when (screen) {
            "home" -> { loadHome(); loadPlugins() }
            "previews" -> loadProjects()
            "threads" -> threadId?.let { fetchThread(it) } ?: loadThreads()
            "lounges", "dms" -> roomId?.let { fetchLounge(it) } ?: loadLounges()
        }
    }

    @Deprecated("Activity predates OnBackPressedDispatcher")
    override fun onBackPressed() {
        if (addingProfile && active() != null) cancelAddingProfile()
        else if ((screen == "threads" && threadId != null) || roomId != null) closeConversation()
        else if (showsPlugin) leavePlugin()
        else @Suppress("DEPRECATION") super.onBackPressed()
    }

    private fun render() {
        promptDialogs.toMap().forEach { (dialog, valid) -> if (!valid()) dialog.dismiss() }
        syncBack()
        val login = active() == null || addingProfile
        // Dark status bar icons, except over the login screen's dark artwork.
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = if (if (login) night else dark) 0 else View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
        if (login) { setContentView(loginScreen(night)); syncLive(); return }
        // Rendering rebuilds the screen; keep typing in the search or reply field going.
        val focusedInput = (currentFocus as? EditText)?.takeIf { it.id == searchInputId || it.id == replyInputId }
        val selection = focusedInput?.selectionStart ?: -1
        // Lounges and DMs re-render as messages and presence arrive; keep the reader where they were.
        // The threads list reloads as threads change, so it keeps its place too, and so does an
        // open thread while the agent answers.
        val place = if (screen == "lounges" || screen == "dms") "$screen/${roomId.orEmpty()}"
            else if (screen == "threads") "threads/${threadId.orEmpty()}"
            else if (showsPlugin) "plugin/${openPlugin?.string("id")}/$pluginCollection/$pluginRecord" else null
        val previous = lastScroll?.takeIf { place != null && place == scrolledPlace }
        val previousY = previous?.scrollY ?: 0
        val previousBottom = (previous?.getChildAt(0)?.height ?: 0) - previousY
        val atLatest = previous == null || previousBottom - previous.height <= dp(16)
        // An open thread, lounge or DM: what its newest content is, to notice activity while the reader is away from the end.
        val chat = room != null || (screen == "threads" && threadId != null && conversation != null)
        val mark = if (!chat) null else room?.let { "room/${it.optLong("last_position")}" } ?: conversation?.let { thread ->
            val messages = thread.optJSONArray("messages").objects()
            "thread/${messages.size}/${messages.lastOrNull()?.string("content")?.length}/${thread.optBoolean("working")}"
        }
        unseenActivity = chat && previous != null && (unseenActivity || (!atLatest && mark != latestMark))
        latestMark = mark
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val pad = (16 * resources.displayMetrics.density).toInt()
            setPadding(pad, pad, pad, pad)
            setOnApplyWindowInsetsListener { v, insets ->
                v.setPadding(pad + insets.systemWindowInsetLeft, pad + insets.systemWindowInsetTop,
                    pad + insets.systemWindowInsetRight, pad + insets.systemWindowInsetBottom)
                insets
            }
        }
        root.setBackgroundColor(noora("surface-background-primary"))
        content = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val scroll = ScrollView(this).apply { addView(content) }
        val scrollArea = FrameLayout(this).apply { addView(scroll, FrameLayout.LayoutParams(-1, -1)) }
        root.addView(scrollArea, LinearLayout.LayoutParams(-1, 0, 1f))
        if (screen != "home") text(getString(tabLabel(screen) ?: R.string.previews), 28f)
        if (busy) text(getString(R.string.loading))
        when (screen) {
            "home" -> if (showsPlugin) pluginScreen() else { homeScreen(); pluginRows() }
            "profile" -> profileScreen()
            "threads" -> threadsScreen()
            "lounges" -> loungesScreen(direct = false)
            "dms" -> loungesScreen(direct = true)
            else -> previewScreen()
        }
        // A conversation takes the whole screen, as on iOS; Back returns to the inbox.
        if (!(screen == "threads" && threadId != null) && roomId == null && !showsPlugin) root.addView(tabBar())
        setContentView(root)
        // Threads, lounges and DMs read like a chat: the newest messages are at the bottom. Follow them
        // only when the reader was already there or just sent one; earlier messages load above the reader.
        val shown = content
        when {
            chat && (scrollToLatest || (atLatest && !keepBottomOffset)) -> scroll.post { scroll.scrollTo(0, shown.height) }
            keepBottomOffset -> scroll.post { scroll.scrollTo(0, shown.height - previousBottom) }
            previous != null -> scroll.post { scroll.scrollTo(0, previousY) }
        }
        scrollToLatest = false; keepBottomOffset = false
        if (chat) scrollArea.addView(jumpToLatest(scroll), FrameLayout.LayoutParams(dp(48), dp(48),
            Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply { bottomMargin = dp(8) })
        syncLive()
        lastScroll = scroll
        scrolledPlace = place
        if (selection >= 0) findViewById<EditText>(focusedInput!!.id)?.let {
            it.requestFocus()
            it.setSelection(selection.coerceIn(0, it.text.length))
        }
    }

    private fun tabLabel(tab: String): Int? = when (tab) {
        "home" -> R.string.home
        "threads" -> R.string.threads
        "lounges" -> R.string.lounges
        "dms" -> R.string.dms
        "previews" -> R.string.previews
        "profile" -> R.string.profile
        else -> null
    }

    /** One row of tabs: the core's destinations, with the local preview browser before Profile. */
    private fun tabBar(): View = android.widget.HorizontalScrollView(this).apply {
        isHorizontalScrollBarEnabled = false
        addView(LinearLayout(context).apply {
            (listOf("home") + AppCore.destinations.filter { it != "profile" && it != "home" } + "previews" + "profile").forEach { tab ->
                val label = tabLabel(tab) ?: return@forEach
                val first = childCount == 0
                addView(styled(Button(context), primary = tab == screen).apply {
                    setText(label)
                    textSize = 13f
                    minWidth = dp(80); minimumWidth = dp(80)
                    setPadding(dp(8), paddingTop, dp(8), paddingBottom)
                    setOnClickListener { selectTab(tab) }
                    if (tab == "profile") setOnLongClickListener { if (!busy && !browserPending) chooseProfile(); true }
                    if (tab == screen) post { requestRectangleOnScreen(android.graphics.Rect(0, 0, width, height)) }
                }, LinearLayout.LayoutParams(-2, -2).apply { if (!first) leftMargin = dp(4) })
            }
        })
    }

    private fun selectTab(tab: String) {
        when (tab) {
            "previews" -> if (!busy && !browserPending) {
                follow?.let(handler::removeCallbacks)
                poll?.let(handler::removeCallbacks)
                previewsSelected = true; render(); if (projects.isEmpty()) loadProjects()
            }
            "profile" -> if (screen == "profile" && !browserPending) { if (!busy) chooseProfile() }
                else navigate("select_tab", JSONObject().put("tab", "profile"))
            else -> if (!browserPending) navigate("select_tab", JSONObject().put("tab", tab))
        }
    }

    private val night: Boolean
        get() = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES

    private val settings get() = getSharedPreferences("luft_settings", MODE_PRIVATE)

    /** The theme chosen in Profile; it stays on this device. */
    private var themeId: String
        get() = settings.getString("theme", null) ?: AppCore.defaultTheme
        set(value) { settings.edit().putString("theme", value).apply() }

    /** The theme's own appearance, or the system's. */
    private val dark: Boolean get() = AppCore.themeAppearance(themeId) ?: night

    /** A Noora token in the chosen theme for the current appearance. */
    private fun noora(name: String) = AppCore.color(themeId, name, dark)

    private fun text(value: String, size: Float = 16f) {
        content.addView(TextView(this).apply {
            text = value; textSize = size; setPadding(0, 8, 0, 8)
            setTextColor(noora("surface-label-primary"))
        })
    }

    private fun button(label: Int, primary: Boolean = false, navigation: Boolean = false, action: () -> Unit) = button(getString(label), primary, navigation, action)
    private fun button(label: CharSequence, primary: Boolean = false, navigation: Boolean = false, action: () -> Unit) {
        content.addView(styled(Button(this).apply {
            text = label
            setOnClickListener { if (navigation || !busy) action() }
        }, primary), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
    }

    /** Noora's primary or secondary button. */
    private fun styled(button: Button, primary: Boolean = false): Button = button.apply {
        isAllCaps = false
        stateListAnimator = null
        setTextColor(noora(if (primary) "button-primary-label" else "button-secondary-label"))
        background = GradientDrawable().apply {
            cornerRadius = dp(8).toFloat()
            setColor(noora(if (primary) "button-primary-background" else "button-secondary-background"))
            if (!primary) setStroke(dp(1), noora("surface-border-primary"))
        }
    }

    /**
     * A round button over a conversation's bottom edge, shown while its end is out of view, that
     * scrolls there. A dot in Noora's accent, and its spoken label, mark activity that arrived meanwhile.
     */
    private fun jumpToLatest(scroll: ScrollView): View {
        val dot = View(this).apply {
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(noora("button-primary-background")) }
            elevation = dp(4).toFloat()
        }
        val jump = android.widget.ImageButton(this).apply {
            setImageDrawable(getDrawable(R.drawable.jump_arrow_downward)!!.mutate().apply { setTint(noora("button-secondary-label")) })
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(noora("button-secondary-background"))
                setStroke(dp(1), noora("surface-border-primary"))
            }
            elevation = dp(3).toFloat()
            setOnClickListener { scroll.smoothScrollTo(0, scroll.getChildAt(0).height) }
        }
        val button = FrameLayout(this).apply {
            visibility = View.GONE
            addView(jump, FrameLayout.LayoutParams(-1, -1))
            addView(dot, FrameLayout.LayoutParams(dp(10), dp(10), Gravity.TOP or Gravity.END).apply { topMargin = dp(4); marginEnd = dp(4) })
        }
        fun sync() {
            if (lastScroll !== scroll) return
            val atEnd = scroll.getChildAt(0).height - scroll.scrollY - scroll.height <= dp(16)
            if (atEnd) unseenActivity = false
            button.visibility = if (atEnd) View.GONE else View.VISIBLE
            dot.visibility = if (unseenActivity) View.VISIBLE else View.GONE
            jump.contentDescription = getString(if (unseenActivity) R.string.jump_to_latest_new else R.string.jump_to_latest)
        }
        // After render restores the reader's place, which is also posted.
        scroll.post {
            sync()
            scroll.setOnScrollChangeListener { _, _, _, _, _ -> sync() }
            scroll.getChildAt(0).addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> sync() }
        }
        return button
    }

    private fun syncBack() {
        if (android.os.Build.VERSION.SDK_INT < 33) return
        val handlesBack = (addingProfile && active() != null) ||
            (screen == "threads" && threadId != null) || roomId != null || showsPlugin
        if (handlesBack && backCallback == null) {
            val callback = android.window.OnBackInvokedCallback { onBackPressed() }
            backCallback = callback
            onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, callback)
        } else if (!handlesBack) {
            backCallback?.let { onBackInvokedDispatcher.unregisterOnBackInvokedCallback(it) }
            backCallback = null
        }
    }

    private fun profileScreen() {
        active()?.let { profile ->
            text("@${profile.optString("handle")}", 22f)
            text(profile.optString("email"))
            text(profile.optString("server"))
            if (profile.optBoolean("rejected")) text(getString(R.string.sign_in_required))
            else {
                githubLogin?.let { login ->
                    text(getString(R.string.github_connected_as, login))
                    button(R.string.disconnect_github) { confirmDisconnectGitHub(login) }
                }
                if (!browserPending) button(if (githubLogin == null) R.string.connect_github else R.string.connect_another_github) { confirmConnectGitHub() }
                subscriptionsSection()
                modelRoutingSection()
                mcpServersSection(null, mcpServers)
                organizationMcpServers?.let { (handle, list) -> mcpServersSection(handle, list) }
                selectedOrganization()?.let { handle ->
                    button(getString(R.string.prompt_library_organization, handle)) { promptLibrary() }
                }
            }
        } ?: text(getString(R.string.sign_in_required))
        if (!browserPending) button(R.string.switch_account) { chooseProfile() }
        button(getString(R.string.theme_value, AppCore.themes.firstOrNull { it.first == themeId }?.second.orEmpty())) {
            chooseTheme()
        }
        if (browserPending) button(R.string.cancel_sign_in) {
            browserPending = false
            call("cancel_sign_in")
        } else button(R.string.add_profile) { signIn() }
        button(R.string.terms) { open("https://tuist.dev/terms") }
        button(R.string.privacy) { open("https://tuist.dev/privacy") }
        button(R.string.help) { open("mailto:contact@tuist.dev") }
        @Suppress("DEPRECATION")
        val version = packageManager.getPackageInfo(packageName, 0).versionName ?: ""
        text(getString(R.string.version, version))
        update?.let { updateRow(it) }
        if (active() != null && !browserPending) {
            button(R.string.sign_out) { call("sign_out") { reset(); render() } }
            button(R.string.delete_account) {
                confirm(R.string.delete_account, R.string.delete_account_message) {
                    call("delete_account") { reset(); render() }
                }
            }
        }
    }

    /** Refreshes memberships, then offers every saved profile's accounts and organizations. */
    private fun chooseProfile() {
        // A failed refresh still lists the memberships saved earlier.
        call("organizations", onFailure = { showAccounts() }) { showAccounts() }
    }

    private fun showAccounts() {
        render()
        val accounts = view.optJSONArray("accounts").objects().filterNot { it.optBoolean("rejected") }
        val rows = accounts.map {
            val owner = if (it.optBoolean("personal")) "" else "@${it.optString("handle")} · "
            "${if (it.optBoolean("selected")) "✓ " else ""}${it.optString("name")} · $owner${it.optString("server")}"
        } + getString(R.string.add_profile) + getString(R.string.sign_out)
        AlertDialog.Builder(this).setTitle(R.string.switch_account)
            .setItems(rows.toTypedArray()) { _, i ->
                when (i) {
                    accounts.size -> signIn()
                    accounts.size + 1 -> call("sign_out") { reset(); render() }
                    else -> call("select_organization", JSONObject().put("id", accounts[i].getString("profile_id"))
                        .put("name", accounts[i].getString("name"))) { reset(); render(); load() }
                }
            }.setNegativeButton(R.string.cancel, null).show()
    }

    /** Noora follows the system appearance; Omarchy's themes have their own. */
    private fun chooseTheme() {
        val themes = AppCore.themes
        AlertDialog.Builder(this).setTitle(R.string.theme)
            .setSingleChoiceItems(themes.map { it.second }.toTypedArray(), themes.indexOfFirst { it.first == themeId }) { dialog, i ->
                themeId = themes[i].first
                dialog.dismiss()
                render()
            }.setNegativeButton(R.string.cancel, null).show()
    }

    private fun signIn() {
        addingProfile = true
        render()
    }

    private fun cancelAddingProfile() {
        if (browserPending) {
            browserPending = false
            call("cancel_sign_in")
        }
        addingProfile = false
        render()
    }

    private fun selfHostedSignIn() {
        val input = EditText(this).apply {
            hint = "https://example.com"
            inputType = android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_VARIATION_URI
            setSingleLine(true)
            // Like the shipping app, prefill the last self-hosted server the user signed in to.
            view.optJSONArray("profiles").objects().map { it.optString("server") }
                .lastOrNull { !it.startsWith("https://luft.work") }?.let(::setText)
        }
        AlertDialog.Builder(this).setTitle(R.string.self_hosted).setMessage(R.string.self_hosted_message).setView(input)
            .setPositiveButton(R.string.sign_in) { _, _ ->
                val server = input.text.toString().trim()
                val uri = Uri.parse(server)
                if (uri.scheme != "https" || uri.host.isNullOrBlank() || uri.userInfo != null) {
                    toast(R.string.https_required); return@setPositiveButton
                }
                launchSignIn(server, "tuist")
            }.setNegativeButton(R.string.cancel, null).show()
    }

    /** The shipping app's `LoginScreen`, rebuilt with platform views. Social providers use Tuist-hosted. */
    private fun loginScreen(dark: Boolean): View {
        val labelPrimary = if (dark) 0xFFFDFDFD.toInt() else 0xFF171A1C.toInt()
        val labelTertiary = if (dark) 0xFF696C72.toInt() else 0xFF9DA6AF.toInt()
        val root = FrameLayout(this)
        root.addView(ImageView(this).apply {
            setImageResource(R.drawable.launch_background)
            scaleType = ImageView.ScaleType.CENTER_CROP
        }, FrameLayout.LayoutParams(-1, -1))
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
        }
        // Scrolls when landscape or large font sizes leave too little height.
        val scroll = ScrollView(this).apply { isFillViewport = true }
        scroll.addView(column, FrameLayout.LayoutParams(-1, -1))
        root.addView(scroll, FrameLayout.LayoutParams(-1, -1))
        if (active() != null) column.addView(TextView(this).apply {
            setText(R.string.cancel)
            setTextColor(labelPrimary)
            textSize = 16f
            setPadding(dp(16), dp(12), dp(16), dp(12))
            setOnClickListener { cancelAddingProfile() }
        }, LinearLayout.LayoutParams(-2, -2).apply { gravity = Gravity.START })
        column.addView(View(this), LinearLayout.LayoutParams(1, 0, 1f))
        column.addView(ImageView(this).apply {
            setImageResource(R.drawable.app_icon)
            contentDescription = getString(R.string.app_name)
        }, LinearLayout.LayoutParams(dp(80), dp(80)).apply { topMargin = dp(32); bottomMargin = dp(32) })
        column.addView(TextView(this).apply {
            setText(R.string.login_title)
            textSize = 28f
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setTextColor(labelPrimary)
        }, LinearLayout.LayoutParams(-2, -2).apply { bottomMargin = dp(12) })
        column.addView(TextView(this).apply {
            setText(if (browserPending) R.string.continue_in_browser else R.string.login_subtitle)
            textSize = 14f
            gravity = Gravity.CENTER
            setTextColor(labelPrimary)
        }, LinearLayout.LayoutParams(-2, -2).apply { leftMargin = dp(24); rightMargin = dp(24); bottomMargin = dp(32) })
        column.addView(View(this), LinearLayout.LayoutParams(1, 0, 1f))
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val radius = dp(32).toFloat()
            background = GradientDrawable().apply {
                cornerRadii = floatArrayOf(radius, radius, radius, radius, 0f, 0f, 0f, 0f)
                setColor(if (dark) 0xCC16181C.toInt() else 0x99FFFFFF.toInt())
                setStroke(dp(2), if (dark) 0xFF1F2126.toInt() else Color.WHITE)
            }
        }
        column.addView(card, LinearLayout.LayoutParams(-1, -2))
        if (browserPending) {
            // Stays on the login screen so another provider can be chosen; the top Cancel leaves it.
            card.addView(socialButton(getString(R.string.cancel_sign_in), null, false, dark) {
                browserPending = false
                call("cancel_sign_in")
            })
        } else {
            card.addView(socialButton(getString(R.string.sign_in_tuist), R.drawable.tuist_logo, true, dark) {
                launchSignIn("https://luft.work", "tuist")
            })
            card.addView(socialButton(getString(R.string.sign_in_apple), R.drawable.apple_logo, false, dark) {
                launchSignIn("https://luft.work", "apple")
            })
            card.addView(socialButton(getString(R.string.sign_in_google), R.drawable.google_logo, false, dark) {
                launchSignIn("https://luft.work", "google")
            })
            card.addView(socialButton(getString(R.string.sign_in_github), R.drawable.github_logo, false, dark) {
                launchSignIn("https://luft.work", "github")
            })
            card.addView(LinearLayout(this).apply {
                gravity = Gravity.CENTER_VERTICAL
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                val line = { View(this@MainActivity).apply { setBackgroundColor(labelTertiary and 0x4DFFFFFF) } }
                addView(line(), LinearLayout.LayoutParams(0, dp(1), 1f))
                addView(TextView(this@MainActivity).apply {
                    setText(R.string.or)
                    textSize = 13f
                    setTextColor(labelTertiary)
                    setPadding(dp(8), 0, dp(8), 0)
                })
                addView(line(), LinearLayout.LayoutParams(0, dp(1), 1f))
            }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
            card.addView(socialButton(getString(R.string.self_hosted_server), R.drawable.server_icon, false, dark) {
                selfHostedSignIn()
            })
        }
        root.setOnApplyWindowInsetsListener { _, insets ->
            column.setPadding(insets.systemWindowInsetLeft, insets.systemWindowInsetTop, insets.systemWindowInsetRight, 0)
            card.setPadding(dp(24), dp(20), dp(24), dp(32) + insets.systemWindowInsetBottom)
            insets
        }
        return root
    }

    private fun socialButton(label: String, icon: Int?, primary: Boolean, dark: Boolean, action: () -> Unit): View {
        val text = if (primary || dark) 0xFFFDFDFD.toInt() else 0xFF171A1C.toInt()
        return LinearLayout(this).apply {
            gravity = Gravity.CENTER
            isClickable = true
            isFocusable = true
            contentDescription = label
            setPadding(0, dp(12), 0, dp(12))
            elevation = dp(1).toFloat()
            background = GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM, when {
                primary -> intArrayOf(0xFF854DFF.toInt(), if (dark) 0xFF5F00E5.toInt() else 0xFF6F2CFF.toInt())
                dark -> intArrayOf(0xFF1F2126.toInt(), 0xFF1F2126.toInt())
                else -> intArrayOf(0xFFFDFDFD.toInt(), 0xFFF7F7F8.toInt())
            }).apply {
                cornerRadius = dp(8).toFloat()
                setStroke(dp(1), if (primary) 0xE55F00E5.toInt() else 0x14000000)
            }
            icon?.let {
                addView(ImageView(this@MainActivity).apply {
                    setImageResource(it)
                    if (it == R.drawable.server_icon) setColorFilter(text)
                }, LinearLayout.LayoutParams(dp(20), dp(20)).apply { rightMargin = dp(2) })
            }
            addView(TextView(this@MainActivity).apply {
                this.text = label
                textSize = 16f
                typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                setTextColor(text)
                setPadding(dp(4), 0, dp(4), 0)
            })
            setOnClickListener { if (!busy) action() }
            layoutParams = LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) }
        }
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()

    /** With [profileId], connects [provider] to that saved profile's account; the core refuses any other account. */
    private fun launchSignIn(server: String, provider: String, profileId: String? = null) {
        val browser = CustomTabsClient.getPackageName(this, null)
        if (browser == null || !CustomTabsClient.isEphemeralBrowsingSupported(this, browser)) {
            toast(R.string.ephemeral_required); return
        }
        browserPending = true
        val args = JSONObject().put("server", server).put("provider", provider)
        profileId?.let { args.put("profile_id", it) }
        call("begin_sign_in", args) { launchPendingSignIn() }
    }

    /** Connect GitHub for the active profile, confirmed first so no link starts a sign-in by itself. */
    private fun confirmConnectGitHub() {
        val profile = active() ?: return
        AlertDialog.Builder(this).setTitle(R.string.connect_github).setMessage(R.string.connect_github_message)
            .setPositiveButton(R.string.connect_github) { _, _ ->
                if (!browserPending && profile.optString("id") == view.optString("active_profile_id")) {
                    launchSignIn(profile.getString("server"), "github", profile.getString("id"))
                }
            }
            .setNegativeButton(R.string.cancel, null)
            .setOnDismissListener {
                if (view.optJSONObject("navigation")?.optBoolean("connect_github") == true) navigate("navigate", JSONObject().put("url", "/profile"))
            }
            .show()
    }

    private fun confirmDisconnectGitHub(login: String) {
        val profile = active()?.optString("id") ?: return
        AlertDialog.Builder(this).setTitle(getString(R.string.disconnect_github_title, login))
            .setMessage(R.string.disconnect_github_message)
            .setPositiveButton(R.string.disconnect_github) { _, _ ->
                // The dialog can outlive a profile switch: only disconnect the one it named.
                if (profile == view.optString("active_profile_id")) {
                    call("disconnect_github") { githubLogin = null; render() }
                }
            }
            .setNegativeButton(R.string.cancel, null)
            .show()
    }

    private fun launchPendingSignIn() {
        val payload = AppCore.takePendingAuthorization() ?: return
        val uri = payload.optString("url").let(Uri::parse)
        if (uri.scheme != "https" || uri.host.isNullOrBlank() || uri.userInfo != null || payload.optString("callback_scheme") != "luft") {
            browserPending = false
            call("cancel_sign_in"); toast(R.string.request_failed)
            return
        }
        val browser = CustomTabsClient.getPackageName(this, null)
        if (browser == null || !CustomTabsClient.isEphemeralBrowsingSupported(this, browser)) {
            browserPending = false
            call("cancel_sign_in"); toast(R.string.ephemeral_required)
            return
        }
        try {
            CustomTabsIntent.Builder().setEphemeralBrowsingEnabled(true).build().apply {
                intent.setPackage(browser)
            }.launchUrl(this, uri)
            render()
        } catch (_: Exception) {
            browserPending = false
            call("cancel_sign_in"); toast(R.string.browser_unavailable)
        }
    }

    private fun loadProjects() {
        if (active() == null) return
        call("projects") { data ->
            projects = (data as? JSONObject)?.optJSONArray("projects").objects()
            render()
        }
    }

    /** Sessions from before Luft's first-party client must sign in again; they see why instead of an empty list. */
    private var threadsSignInRequired = false
    /** False while the server answers that threads are off for this account. */
    private var threadsAvailable = true

    private fun loadThreads() {
        if (active() == null) return
        val generation = view.optLong("generation", -1)
        fun refresh() {
            call("threads", JSONObject().put("if_generation", generation)) { data ->
                showThreads(data as? JSONObject)
                if (threadsAvailable && !threadsSignInRequired) prefetchThreads(generation)
            }
        }
        call("cached_threads", onFailure = { refresh() }) { data ->
            val cached = data as? JSONObject
            if (cached?.optJSONObject("freshness")?.optString("state") != "never_loaded") showThreads(cached)
            refresh()
        }
    }

    /** Rust chooses a bounded warm set; never tie speculative I/O to the busy UI ticket. */
    private fun prefetchThreads(generation: Long) {
        if (!visible) return
        AppCore.submit("prefetch_threads", JSONObject().put("if_generation", generation)
            .put("if_revision", view.optJSONObject("navigation")?.optLong("revision", -1)), host) { }
    }

    private fun showThreads(data: JSONObject?) {
        threads = data?.optJSONArray("threads").objects().filter { it.optString("section") != "archived" }
        threadsSignInRequired = data?.optString("reason") == "sign_in_required"
        threadsAvailable = data?.optBoolean("available", true) ?: true
        render()
    }

    /**
     * Follows the inbox while its list shows and the app is in front, where threads are on
     * and the session can use them, and the AI subscriptions while Profile shows; another
     * profile or account follows its own.
     */
    private fun syncLive() {
        // Profile follows the person's AI subscriptions; a rejected session can't read them.
        val subscriptionsKey = if (visible && !isDestroyed && !addingProfile && screen == "profile" &&
            active()?.optBoolean("rejected") == false
        ) "${view.optString("active_profile_id")}/${view.optLong("generation", -1)}" else null
        if (subscriptionsKey != subscriptionsLiveKey) {
            subscriptionsLive?.stop()
            subscriptionsLiveKey = subscriptionsKey
            subscriptionsLive = subscriptionsKey?.let {
                Live(host, Live.AI_SUBSCRIPTIONS) { runOnUiThread(::refreshSubscriptions) }
            }
        }
        val key = if (visible && !isDestroyed && active() != null && !addingProfile && screen == "threads" &&
            threadId == null && threadsAvailable && !threadsSignInRequired
        ) "${view.optString("active_profile_id")}/${view.optLong("generation", -1)}" else null
        if (key == inboxLiveKey) return
        inboxLive?.stop()
        inboxLiveKey = key
        inboxLive = key?.let { Live(host, Live.INBOX) { runOnUiThread(::refreshThreads) } }
    }

    /**
     * Reloads the AI subscriptions beside screen requests, as the socket asks when it joins
     * and whenever one connects or disconnects, here or anywhere else.
     */
    private fun refreshSubscriptions() {
        if (isDestroyed || screen != "profile") return
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        refreshMcpServers()
        AppCore.submit("github_connection", JSONObject(), host) { result ->
            runOnUiThread {
                if (isDestroyed || screen != "profile" ||
                    generation != view.optLong("generation", -1) || profile != view.optString("active_profile_id")
                ) return@runOnUiThread
                result.optJSONObject("data")?.let {
                    githubLogin = if (it.optBoolean("connected")) it.optString("login") else null
                }
                if (!busy) render()
            }
        }
        AppCore.submit("ai_subscriptions", JSONObject(), host) { result ->
            runOnUiThread {
                if (isDestroyed || screen != "profile" ||
                    generation != view.optLong("generation", -1) || profile != view.optString("active_profile_id")
                ) return@runOnUiThread
                val data = result.optJSONObject("data")
                if (data != null) {
                    takeSubscriptions(data)
                    subscriptionsUnavailable = false
                } else if (subscriptions == null) subscriptionsUnavailable = true
                if (!busy) render()
            }
        }
        refreshModelRouting()
    }

    /** Reloads model routing, which picks from the subscriptions and hides while none can run it. */
    private fun refreshModelRouting() {
        if (isDestroyed || screen != "profile") return
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        AppCore.submit("model_routing", JSONObject(), host) { result ->
            runOnUiThread {
                if (isDestroyed || screen != "profile" ||
                    generation != view.optLong("generation", -1) || profile != view.optString("active_profile_id")
                ) return@runOnUiThread
                result.optJSONObject("data")?.let { modelRouting = it }
                if (!busy) render()
            }
        }
    }

    /** Takes the list a connect or disconnect answered with. */
    private fun showSubscriptions(data: Any?) {
        (data as? JSONObject)?.let { takeSubscriptions(it) }
        render()
    }

    private fun takeSubscriptions(data: JSONObject) {
        subscriptions = data.optJSONArray("subscriptions").objects()
        availableSubscriptions = data.optJSONArray("available").objects().map { it.optString("provider") }
    }

    /** Profile's AI subscriptions, which threads run on. */
    private fun subscriptionsSection() {
        text(getString(R.string.ai_subscriptions), 20f)
        val list = subscriptions
        when {
            // The connected subscriptions, each with the session it is, then the types to add.
            list != null -> {
                list.forEach { item ->
                    val type = subscriptionName(item.optString("provider"))
                    val name = item.optString("name").takeIf { !item.isNull("name") && it.isNotEmpty() }
                    val session = item.optString("account").takeIf { !item.isNull("account") && it.isNotEmpty() }
                        ?: getString(if (item.optString("provider") == "claude") R.string.subscription_token else R.string.subscription_connected)
                    // The name the person gave it, or its type; then which session it is.
                    val label = if (name == null) "$type · $session" else "$name · $type · $session"
                    button(label) { subscriptionActions(item, name ?: type) }
                }
                val available = availableSubscriptions
                if (available.isNotEmpty()) button(R.string.add_subscription) {
                    AlertDialog.Builder(this).setTitle(R.string.add_subscription)
                        .setItems(available.map { subscriptionName(it) }.toTypedArray()) { _, index ->
                            if (available[index] == "claude") connectClaude() else connectChatGPT()
                        }
                        .setNegativeButton(R.string.cancel, null).show()
                }
            }
            subscriptionsUnavailable -> text(getString(R.string.ai_subscriptions_unavailable))
            else -> text(getString(R.string.loading))
        }
        text(getString(R.string.ai_subscriptions_footer), 13f)
    }

    /**
     * Which subscription, model and effort each route runs on; hidden until loaded and while no
     * ChatGPT subscription is connected for routes to pick from.
     */
    private fun modelRoutingSection() {
        val routing = modelRouting?.takeIf { it.optBoolean("available") } ?: return
        text(getString(R.string.model_routing), 20f)
        routing.optJSONArray("routes").objects().forEach { route ->
            val warning = route.optString("warning").takeIf { !route.isNull("warning") }
            button("${route.optString("title")} · ${warning?.let { getString(R.string.subscription_disconnected) } ?: route.optString("summary")}") {
                routeActions(route)
            }
        }
        text(getString(R.string.model_routing_footer), 13f)
    }

    /** Picks what one route runs on: its subscription, model or reasoning effort. */
    private fun routeActions(route: JSONObject) {
        val fields = listOf(
            Triple(R.string.route_subscription, "subscription_id", "subscriptions"),
            Triple(R.string.route_model, "model", "models"),
            Triple(R.string.route_effort, "effort", "efforts"),
        )
        val builder = AlertDialog.Builder(this).setTitle(route.optString("title"))
        route.optString("warning").takeIf { !route.isNull("warning") }?.let { builder.setMessage(it) }
        builder.setItems(fields.map { (label, key, list) ->
            val selected = route.optJSONArray(list).objects().firstOrNull {
                if (route.isNull(key)) it.isNull("id") else it.optString("id") == route.optString(key)
            }?.let(::choiceLabel).orEmpty()
            "${getString(label)}: $selected"
        }.toTypedArray()) { _, index ->
            val (label, key, list) = fields[index]
            val choices = route.optJSONArray(list).objects()
            val checked = choices.indexOfFirst {
                if (route.isNull(key)) it.isNull("id") else it.optString("id") == route.optString(key)
            }
            AlertDialog.Builder(this).setTitle(label)
                .setSingleChoiceItems(choices.map(::choiceLabel).toTypedArray(), checked) { dialog, picked ->
                    dialog.dismiss()
                    val id = choices[picked].let { if (it.isNull("id")) JSONObject.NULL else it.optString("id") }
                    call("set_model_route", JSONObject().put("route", route.optString("route")).put(key, id)) { data ->
                        (data as? JSONObject)?.let { modelRouting = it }
                        render()
                    }
                }
                .setNegativeButton(R.string.cancel, null).show()
        }.setNegativeButton(R.string.cancel, null).show()
    }

    /** A routing choice, with a subscription's account after its name. */
    private fun choiceLabel(choice: JSONObject): String =
        choice.optString("label") + (choice.optString("detail").takeIf { !choice.isNull("detail") && it.isNotEmpty() }?.let { " · $it" } ?: "")

    /** The selected organization's handle in the active profile, or null for the personal account. */
    private fun selectedOrganization(): String? = view.optJSONArray("accounts").objects().firstOrNull {
        it.optString("profile_id") == view.optString("active_profile_id") &&
            it.optBoolean("selected") && !it.optBoolean("personal")
    }?.optString("handle")?.ifBlank { null }

    /** Dialogs and completions belong to one organization, session and navigation revision. */
    private fun promptContext(requireOrganization: Boolean = true): () -> Boolean {
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        val revision = view.optJSONObject("navigation")?.optLong("revision")
        val organization = selectedOrganization()
        val tab = screen
        val thread = threadId
        return {
            !isDestroyed && !isFinishing && !addingProfile && (!requireOrganization || organization != null) &&
                generation == view.optLong("generation", -1) && profile == view.optString("active_profile_id") &&
                revision == view.optJSONObject("navigation")?.optLong("revision") &&
                organization == selectedOrganization() && tab == screen && thread == threadId
        }
    }

    private fun promptDialog(dialog: AlertDialog, valid: () -> Boolean) {
        promptDialogs[dialog] = valid
        dialog.setOnDismissListener { promptDialogs.remove(dialog) }
        dialog.show()
    }

    /** Library calls never use local persistence or bypass the core's session guard. */
    private fun promptRequest(operation: String, args: JSONObject, valid: () -> Boolean, done: (JSONObject?) -> Unit) {
        if (!valid()) return
        args.put("account_handle", selectedOrganization()).put("if_generation", view.optLong("generation", -1))
        AppCore.submit(operation, args, host) { result ->
            runOnUiThread {
                if (!valid()) return@runOnUiThread
                val next = result.optJSONObject("view")
                if (next != null && (next.optLong("generation", -1) != view.optLong("generation", -1) ||
                        next.optString("active_profile_id") != view.optString("active_profile_id"))) return@runOnUiThread
                val failed = result.optString("error").let { it.isNotBlank() && it != "null" }
                // DELETE succeeds with a null data payload (HTTP 204).
                done(if (failed) null else result.optJSONObject("data") ?: if (operation != "prompts") JSONObject() else null)
            }
        }
    }

    /** The same member-readable library is used by Profile and the two thread draft pickers. */
    private fun promptLibrary(draft: (() -> String)? = null, apply: ((String) -> Unit)? = null,
                              ownerValid: () -> Boolean = { true }) {
        val context = promptContext()
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(8), dp(16), dp(8))
        }
        val dialog = AlertDialog.Builder(this).setTitle(R.string.prompt_library)
            .setView(ScrollView(this).apply { addView(column) }).setNegativeButton(R.string.cancel, null).create()
        val valid = { context() && ownerValid() && dialog.isShowing }
        var picking = false
        fun row(label: String, action: () -> Unit) {
            column.addView(styled(Button(this)).apply { text = label; setOnClickListener { if (valid() && !picking) action() } })
        }
        fun loadLibrary() {
            column.removeAllViews()
            column.addView(TextView(this).apply { setText(R.string.loading) })
            promptRequest("prompts", JSONObject(), valid) { data ->
                column.removeAllViews()
                if (data == null) {
                    column.addView(TextView(this).apply { setText(R.string.prompt_load_failed) })
                    row(getString(R.string.prompt_retry)) { loadLibrary() }
                } else {
                    val editable = data.optBoolean("can_edit")
                    column.addView(TextView(this).apply { setText(R.string.prompt_library_footer) })
                    val prompts = data.optJSONArray("prompts").objects()
                    if (prompts.isEmpty()) column.addView(TextView(this).apply { setText(R.string.prompt_empty) })
                    prompts.forEach { prompt ->
                        row(getString(R.string.prompt_row, prompt.optString("name"), prompt.optString("title"))) {
                            if (draft == null || apply == null) {
                                promptEditor(prompt, editable, valid) { loadLibrary() }
                            } else {
                                val original = draft()
                                picking = true
                                AppCore.submit("prompt_draft", JSONObject().put("name", prompt.optString("name"))
                                    .put("content", original), host) { result ->
                                    runOnUiThread {
                                        if (!valid()) return@runOnUiThread
                                        picking = false
                                        val text = result.optJSONObject("data")?.optString("content")
                                        if (text == null) toast(R.string.request_failed)
                                        else if (draft() == original) { apply(text); dialog.dismiss() }
                                    }
                                }
                            }
                        }
                    }
                    if (draft == null && editable) row(getString(R.string.prompt_new)) {
                        promptEditor(null, true, valid) { loadLibrary() }
                    }
                }
            }
        }
        promptDialog(dialog) { context() && ownerValid() }
        loadLibrary()
    }

    private fun promptEditor(prompt: JSONObject?, editable: Boolean, ownerValid: () -> Boolean, saved: () -> Unit) {
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(8), dp(16), dp(8))
        }
        fun field(label: Int, value: String, multiline: Boolean = false): EditText = EditText(this).apply {
            hint = getString(label)
            contentDescription = getString(label)
            inputType = InputType.TYPE_CLASS_TEXT or if (multiline) InputType.TYPE_TEXT_FLAG_MULTI_LINE else 0
            setSingleLine(!multiline)
            if (multiline) { minLines = 5; gravity = Gravity.TOP or Gravity.START }
            setText(value)
            if (!editable) { keyListener = null; setTextIsSelectable(true) }
            column.addView(this)
        }
        val name = field(R.string.prompt_name, prompt?.optString("name").orEmpty())
        // Names identify an existing prompt; editing never creates an accidental duplicate.
        name.isEnabled = editable && prompt == null
        val title = field(R.string.prompt_title, prompt?.optString("title").orEmpty())
        val body = field(R.string.prompt_body, prompt?.optString("body").orEmpty(), true)
        val error = TextView(this).apply { visibility = View.GONE; column.addView(this) }
        val reset = prompt?.optBoolean("standard") == true
        val destructive = if (reset) R.string.prompt_reset else R.string.prompt_delete
        val builder = AlertDialog.Builder(this).setTitle(if (prompt == null) R.string.prompt_new else R.string.prompt_library)
            .setView(ScrollView(this).apply { addView(column) }).setNegativeButton(R.string.cancel, null)
        if (editable) {
            builder.setPositiveButton(R.string.prompt_save, null)
            if (prompt != null) builder.setNeutralButton(destructive, null)
        }
        val dialog = builder.create()
        val valid = { ownerValid() && dialog.isShowing }
        var saving = false
        fun mutate(operation: String) {
            if (!valid() || saving) return
            saving = true
            dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.isEnabled = false
            dialog.getButton(AlertDialog.BUTTON_NEUTRAL)?.isEnabled = false
            error.visibility = View.GONE
            val args = JSONObject().put("name", name.text.toString()).put("title", title.text.toString())
                .put("body", body.text.toString())
            promptRequest(operation, args, valid) { data ->
                saving = false
                dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.isEnabled = true
                dialog.getButton(AlertDialog.BUTTON_NEUTRAL)?.isEnabled = true
                if (data != null) { dialog.dismiss(); saved() }
                else { error.setText(R.string.prompt_save_failed); error.visibility = View.VISIBLE }
            }
        }
        promptDialog(dialog, ownerValid)
        if (editable) {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener { mutate("save_prompt") }
            dialog.getButton(AlertDialog.BUTTON_NEUTRAL)?.setOnClickListener {
                if (valid() && !saving) {
                    val confirmation = AlertDialog.Builder(this).setTitle(destructive)
                        .setMessage(if (reset) R.string.prompt_reset_confirmation else R.string.prompt_delete_confirmation)
                        .setNegativeButton(R.string.cancel, null)
                        .setPositiveButton(destructive) { _, _ -> if (valid()) mutate("delete_prompt") }.create()
                    promptDialog(confirmation, valid)
                }
            }
        }
    }

    /** Reloads the MCP server lists Profile shows, for the profile and generation that asked. */
    private fun refreshMcpServers() {
        if (isDestroyed || screen != "profile") return
        val generation = view.optLong("generation", -1)
        val organization = selectedOrganization()
        if (organization != organizationMcpServers?.first) {
            organizationMcpServers = organization?.let { it to null }
        }
        for (handle in listOf(null, organization).distinct()) {
            val args = JSONObject().apply { handle?.let { put("account_handle", it) } }
            AppCore.submit("mcp_servers", args, host) { result ->
                runOnUiThread {
                    if (isDestroyed || screen != "profile" || generation != view.optLong("generation", -1)) {
                        return@runOnUiThread
                    }
                    val list = result.optJSONObject("data")?.optJSONArray("servers")?.objects() ?: emptyList()
                    if (handle == null) mcpServers = list
                    else if (organizationMcpServers?.first == handle) organizationMcpServers = handle to list
                    if (!busy) render()
                }
            }
        }
    }

    /** MCP servers whose tools threads use: the person's own, or an organization's when `handle` is set. */
    private fun mcpServersSection(handle: String?, list: List<JSONObject>?) {
        text(if (handle == null) getString(R.string.mcp_servers) else getString(R.string.organization_mcp_servers, handle), 20f)
        val args = { JSONObject().apply { handle?.let { put("account_handle", it) } } }
        when (list) {
            null -> text(getString(R.string.loading))
            else -> list.forEach { server ->
                val state = getString(
                    if (server.optBoolean("connected")) R.string.subscription_connected else R.string.subscription_not_connected
                )
                button("${server.optString("name")} · $state") {
                    AlertDialog.Builder(this).setTitle(server.optString("name"))
                        .setMessage(server.optString("url"))
                        .apply {
                            if (server.optString("auth_method") != "none") {
                                setPositiveButton(R.string.mcp_sign_in) { _, _ ->
                                    authorizeMcpServer(args().put("id", server.optString("id")))
                                }
                            }
                        }
                        .setNeutralButton(R.string.mcp_remove) { _, _ ->
                            call("remove_mcp_server", args().put("id", server.optString("id"))) { refreshMcpServers() }
                        }
                        .setNegativeButton(R.string.cancel, null).show()
                }
            }
        }
        button(R.string.add_mcp_server) { addMcpServer(args()) }
        text(getString(if (handle == null) R.string.mcp_servers_footer else R.string.organization_mcp_servers_footer), 13f)
    }

    private fun addMcpServer(args: JSONObject) {
        val url = EditText(this).apply {
            hint = getString(R.string.mcp_server_url_hint)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
        }
        val name = EditText(this).apply { hint = getString(R.string.mcp_server_name_hint) }
        val fields = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), 0, dp(20), 0)
            addView(url); addView(name)
        }
        AlertDialog.Builder(this).setTitle(R.string.add_mcp_server)
            .setView(fields)
            .setPositiveButton(R.string.add) { _, _ ->
                if (url.text.isBlank()) return@setPositiveButton
                call("add_mcp_server", args.put("url", url.text.toString()).put("name", name.text.toString())) { data ->
                    refreshMcpServers()
                    val server = (data as? JSONObject)?.optJSONObject("server")
                    val id = server?.optString("id").orEmpty()
                    if (id.isNotBlank() && server?.optString("auth_method") != "none") {
                        authorizeMcpServer(JSONObject(args.toString()).put("id", id))
                    }
                }
            }.setNegativeButton(R.string.cancel, null).show()
    }

    /** Opens the server's sign-in in a browser tab; `luft://mcp-callback` comes back through [consumeIntent]. */
    private fun authorizeMcpServer(args: JSONObject) {
        call("authorize_mcp_server", args) { data ->
            render()
            val uri = (data as? JSONObject)?.optString("url")?.let(Uri::parse) ?: return@call
            if (uri.scheme != "https" || uri.host.isNullOrBlank()) { toast(R.string.request_failed); return@call }
            try {
                CustomTabsIntent.Builder().build().launchUrl(this, uri)
            } catch (_: Exception) {
                toast(R.string.browser_unavailable)
            }
        }
    }

    private fun subscriptionName(provider: String): String = when (provider) {
        "claude" -> "Claude"
        "chatgpt" -> "ChatGPT"
        else -> provider
    }

    /** Rename or disconnect one subscription. */
    private fun subscriptionActions(item: JSONObject, title: String) {
        val id = item.optString("id")
        AlertDialog.Builder(this).setTitle(title)
            .setItems(arrayOf(getString(R.string.rename_subscription), getString(R.string.disconnect))) { _, index ->
                if (index == 0) renameSubscription(item, id) else confirmDisconnect(id, title)
            }
            .setNegativeButton(R.string.cancel, null).show()
    }

    private fun renameSubscription(item: JSONObject, id: String) {
        val input = EditText(this).apply {
            setText(if (item.isNull("name")) "" else item.optString("name"))
            hint = subscriptionName(item.optString("provider"))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_WORDS
            filters = arrayOf(InputFilter.LengthFilter(60))
        }
        AlertDialog.Builder(this).setTitle(R.string.rename_subscription)
            .setMessage(R.string.rename_subscription_help)
            .setView(input)
            .setPositiveButton(R.string.save) { _, _ ->
                call("rename_ai_subscription", JSONObject().put("id", id).put("name", input.text.toString())) {
                    showSubscriptions(it)
                }
            }.setNegativeButton(R.string.cancel, null).show()
    }

    private fun confirmDisconnect(id: String, name: String) {
        AlertDialog.Builder(this).setTitle(getString(R.string.disconnect_subscription, name))
            .setPositiveButton(R.string.disconnect) { _, _ ->
                call("disconnect_ai_subscription", JSONObject().put("id", id)) {
                    showSubscriptions(it)
                    // Disconnecting the last ChatGPT subscription hides routing.
                    refreshModelRouting()
                }
            }.setNegativeButton(R.string.cancel, null).show()
    }

    /** Saves the token `claude setup-token` prints. */
    private fun connectClaude() {
        val input = EditText(this).apply {
            hint = getString(R.string.claude_token_hint)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        }
        AlertDialog.Builder(this).setTitle(R.string.connect_claude)
            .setMessage(R.string.claude_token_help)
            .setView(input)
            .setPositiveButton(R.string.connect) { _, _ ->
                val token = input.text.toString()
                if (token.isBlank()) return@setPositiveButton
                call("connect_claude", JSONObject().put("token", token), onFailure = {
                    toast(R.string.claude_token_refused); render()
                }) { showSubscriptions(it) }
            }.setNegativeButton(R.string.cancel, null).show()
    }

    /** Starts an OpenAI device sign-in, shows its code, and polls until it connects. */
    private fun connectChatGPT() {
        call("start_chatgpt_login", onFailure = { toast(R.string.chatgpt_login_failed); render() }) { data ->
            render()
            val login = data as? JSONObject ?: return@call
            val id = login.optString("login_id").ifBlank { return@call }
            val code = login.optString("user_code")
            val url = login.optString("verification_url")
            val interval = login.optLong("interval", 5).coerceAtLeast(1) * 1000
            val dialog = AlertDialog.Builder(this).setTitle(R.string.connect_chatgpt)
                .setMessage(getString(R.string.chatgpt_login_help, code))
                .setPositiveButton(R.string.open_openai, null)
                .setNeutralButton(R.string.copy_code, null)
                .setNegativeButton(R.string.cancel, null)
                .create()
            dialog.setOnShowListener {
                // Opening OpenAI or copying the code keeps the dialog, which closes once connected.
                dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener { open(url) }
                dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener {
                    getSystemService(ClipboardManager::class.java)
                        .setPrimaryClip(ClipData.newPlainText(getString(R.string.connect_chatgpt), code))
                    Toast.makeText(this, R.string.code_copied, Toast.LENGTH_SHORT).show()
                }
            }
            var finished = false
            dialog.setOnDismissListener {
                chatGPTPoll?.let(handler::removeCallbacks)
                chatGPTPoll = null
                if (!finished) AppCore.submit("cancel_chatgpt_login", JSONObject().put("login_id", id), host) { }
            }
            val poll = object : Runnable {
                override fun run() {
                    AppCore.submit("poll_chatgpt_login", JSONObject().put("login_id", id), host) { result ->
                        runOnUiThread {
                            if (chatGPTPoll !== this || isDestroyed) return@runOnUiThread
                            when (result.optJSONObject("data")?.optString("status")) {
                                "connected" -> { finished = true; dialog.dismiss(); refreshSubscriptions() }
                                "failed" -> { finished = true; dialog.dismiss(); toast(R.string.chatgpt_login_ended) }
                                // Pending, or offline for a moment: ask again.
                                else -> handler.postDelayed(this, interval)
                            }
                        }
                    }
                }
            }
            chatGPTPoll?.let(handler::removeCallbacks)
            chatGPTPoll = poll
            dialog.show()
            handler.postDelayed(poll, interval)
        }
    }

    /** Reloads the threads list beside screen requests, like the lounge poll, so it never cancels them. */
    private fun refreshThreads() {
        if (isDestroyed || busy || screen != "threads" || threadId != null) return
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        AppCore.submit("threads", JSONObject(), host) { result ->
            runOnUiThread {
                if (isDestroyed || busy || screen != "threads" || threadId != null ||
                    generation != view.optLong("generation", -1) || profile != view.optString("active_profile_id")
                ) return@runOnUiThread
                showThreads(result.optJSONObject("data") ?: return@runOnUiThread)
            }
        }
    }

    private var home: JSONObject? = null
    private var homePoll: Runnable? = null
    private var homeFailed = false
    private var homeLoading = false
    private var homeTicket = 0
    private val homeNetwork = object : android.net.ConnectivityManager.NetworkCallback() {
        override fun onLost(network: android.net.Network) {
            runOnUiThread {
                // Keep the last briefing, marked stale, while offline.
                home?.put("stale", true); homeFailed = true; homeLoading = false; homeTicket++
                if (visible && screen == "home") render()
            }
        }
        override fun onAvailable(network: android.net.Network) {
            runOnUiThread { if (visible && screen == "home") loadHome() }
        }
    }

    private fun loadHome(refresh: Boolean = false) {
        if (active() == null || screen != "home" || !visible || homeLoading) return
        val request = ++homeTicket
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        homeLoading = true
        if (home == null) {
            // The last briefing renders at once; the network answer replaces it.
            AppCore.submit("cached", JSONObject().put("operation", "home").put("args", JSONObject()).put("if_generation", generation), host) { cached ->
                runOnUiThread {
                    if (isDestroyed || request != homeTicket || home != null || !cached.isNull("error")) return@runOnUiThread
                    home = cached.optJSONObject("data") ?: return@runOnUiThread
                    if (visible && screen == "home") render()
                }
            }
        }
        render()
        AppCore.submit(if (refresh) "refresh_home" else "home", JSONObject().put("if_generation", generation), host) { result ->
            runOnUiThread {
                if (isDestroyed || !visible || screen != "home" || request != homeTicket ||
                    generation != view.optLong("generation", -1) || profile != view.optString("active_profile_id")) return@runOnUiThread
                homeLoading = false
                // On failure the core already answers with the last briefing when it has one.
                homeFailed = !result.isNull("error")
                if (!homeFailed) home = result.optJSONObject("data")
                render()
                var remaining = home?.optInt("refresh_after_seconds", 60) ?: 60
                homePoll?.let(handler::removeCallbacks)
                val poll = object : Runnable {
                    override fun run() {
                        if (isDestroyed || !visible || screen != "home" || request != homeTicket || generation != view.optLong("generation", -1)) return
                        val connectivity = getSystemService(android.net.ConnectivityManager::class.java)
                        val connected = connectivity.getNetworkCapabilities(connectivity.activeNetwork)?.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
                        if (!connected && !homeFailed) {
                            home?.put("stale", true)
                            homeFailed = true
                            render()
                        }
                        if (--remaining <= 0) loadHome() else handler.postDelayed(this, 1000)
                    }
                }
                homePoll = poll
                handler.postDelayed(poll, 1000)
            }
        }
    }

    private var plugins: List<JSONObject> = emptyList()
    /** The session [plugins] belong to, so another organization never shows them. */
    private var pluginsGeneration = -1L
    private val pluginsPoll = Runnable { loadPlugins() }

    /** Keeps the organization's plugins current while Home shows; the core answers with the last list offline. */
    private fun loadPlugins() {
        handler.removeCallbacks(pluginsPoll)
        if (isDestroyed || active() == null || screen != "home" || !visible) return
        val generation = view.optLong("generation", -1)
        val args = JSONObject().put("operation", "plugins").put("args", JSONObject()).put("if_generation", generation)
        fun show(result: JSONObject): JSONObject? {
            if (isDestroyed || generation != view.optLong("generation", -1)) return null
            val data = result.optJSONObject("data") ?: return null
            val next = data.optJSONArray("plugins").objects()
            if (pluginsGeneration != generation || next.toString() != plugins.toString()) {
                plugins = next; pluginsGeneration = generation
                // Follows a rename of the open plugin, and closes it once it is deleted.
                openPlugin?.let { open ->
                    val found = next.firstOrNull { it.string("id") == open.string("id") }
                    if (found == null) closePlugin() else openPlugin = found
                }
                if (visible && screen == "home") render()
            }
            return data
        }
        val read = {
            AppCore.submit("read", args, host) { result ->
                runOnUiThread {
                    val data = show(result)
                    if (visible && screen == "home") {
                        handler.removeCallbacks(pluginsPoll)
                        handler.postDelayed(pluginsPoll, (data?.optLong("refresh_after_seconds", 15) ?: 15) * 1000)
                    }
                }
            }
        }
        if (pluginsGeneration == generation) read()
        else AppCore.submit("cached", args, host) { cached -> runOnUiThread { show(cached); read() } }
    }

    private fun pluginRows() {
        if (plugins.isEmpty() || pluginsGeneration != view.optLong("generation", -1)) return
        content.addView(briefingText(getString(R.string.plugins), 20f, heading = true),
            LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(32) })
        plugins.forEach { plugin ->
            content.addView(briefingText(plugin.string("name"), 16f).apply {
                gravity = Gravity.CENTER_VERTICAL
                minHeight = dp(48)
                compoundDrawablePadding = dp(16)
                val icon = getDrawable(pluginIcon(plugin.string("icon")))!!.mutate()
                icon.setTint(noora("surface-label-secondary"))
                setCompoundDrawablesRelativeWithIntrinsicBounds(icon, null, null, null)
                pressable(this) {
                    openPlugin = plugin
                    render(); loadPlugin()
                }
            }, LinearLayout.LayoutParams(-1, -2))
        }
    }

    /** A ripple-backed row that reads as a button. */
    private fun pressable(row: View, action: () -> Unit) {
        val ripple = android.util.TypedValue()
        theme.resolveAttribute(android.R.attr.selectableItemBackground, ripple, true)
        row.setBackgroundResource(ripple.resourceId)
        row.accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: android.view.accessibility.AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.className = Button::class.java.name
            }
        }
        row.isFocusable = true
        row.setOnClickListener { action() }
    }

    /** The plugin showing instead of Home, and the page of it the core last answered with. */
    private var openPlugin: JSONObject? = null
    private var pluginPage: JSONObject? = null
    private var pluginCollection: String? = null
    private var pluginRecord: String? = null
    private var pluginSearch = ""
    private var pluginFailed: String? = null
    private var pluginRunning = false
    /** What [pluginPage] answers. Its rows aren't shown for another question. */
    private var pluginShown: List<String?>? = null
    /** The session the plugin was opened in, so that nothing it does reaches another account. */
    private var pluginGeneration = -1L
    /** Drops the answers to older questions, such as an earlier search. */
    private var pluginTicket = 0L
    private val pluginPoll = Runnable { loadPlugin() }
    private val showsPlugin get() = screen == "home" && openPlugin != null

    private fun closePlugin() {
        handler.removeCallbacks(pluginPoll)
        pluginTicket++
        openPlugin = null; pluginPage = null; pluginCollection = null; pluginRecord = null
        pluginSearch = ""; pluginFailed = null; pluginRunning = false; pluginShown = null; pluginGeneration = -1L
    }

    /** Back: from a record to its list, then to Home. */
    private fun leavePlugin() {
        if (pluginRecord != null) showPlugin(pluginCollection, null)
        else { closePlugin(); render(); load() }
    }

    private fun showPlugin(collection: String?, record: String?) {
        pluginCollection = collection; pluginRecord = record; pluginFailed = null
        // Until the answer arrives the old page would show another list's rows.
        pluginPage?.let { page ->
            pluginPage = JSONObject(page.toString()).put("record", JSONObject.NULL)
                .also { if (page.string("collection") != collection) it.put("rows", JSONArray()).put("actions", JSONArray()) }
        }
        render(); loadPlugin()
    }

    /** Reads the open plugin's page, and again every 15 seconds while it shows. */
    private fun loadPlugin() {
        handler.removeCallbacks(pluginPoll)
        val plugin = openPlugin ?: return
        if (isDestroyed || !visible || !showsPlugin) return
        if (pluginGeneration < 0) pluginGeneration = view.optLong("generation", -1)
        val generation = pluginGeneration
        val ticket = ++pluginTicket
        val asked = listOf(pluginCollection, pluginRecord, pluginSearch)
        val args = JSONObject().put("id", plugin.string("id")).put("if_generation", generation)
            .put("collection", pluginCollection).put("record", pluginRecord).put("search", pluginSearch)
        AppCore.submit("plugin_page", args, host) { result ->
            runOnUiThread {
                if (isDestroyed || ticket != pluginTicket || generation != view.optLong("generation", -1)) return@runOnUiThread
                val data = result.optJSONObject("data")
                val failed = pluginError(result)
                val before = pluginPage?.toString()
                val failedBefore = pluginFailed
                if (failed == null) {
                    pluginPage = data
                    pluginShown = asked
                    pluginFailed = null
                    if (data?.optJSONObject("record") == null) pluginRecord = null
                }
                // What was read stays, unless it answers another question.
                else if (asked != pluginShown) {
                    pluginFailed = failed
                    pluginPage?.put("rows", JSONArray())?.put("total", 0)
                }
                if (before != pluginPage?.toString() || failedBefore != pluginFailed) render()
                if (visible && showsPlugin) handler.postDelayed(pluginPoll, 15_000)
            }
        }
    }

    /** Why the core or the plugin refused, or null when it didn't. */
    private fun pluginError(result: JSONObject): String? {
        val data = result.optJSONObject("data")
            ?: return result.string("error").ifBlank { getString(R.string.request_failed) }
        return data.string("error").ifBlank { null }
    }

    /** The open plugin's records, one record, or why there is nothing to show. */
    private fun pluginScreen() {
        val plugin = openPlugin ?: return
        button(R.string.back, navigation = true) { leavePlugin() }
        content.addView(briefingText(plugin.string("name"), 28f, heading = true))
        pluginFailed?.let {
            content.addView(briefingText(it, 16f).apply {
                setTextColor(noora("surface-label-destructive"))
                accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            })
        }
        val page = pluginPage
        if (page == null) {
            if (pluginFailed == null) text(getString(R.string.loading))
            else button(R.string.prompt_retry, navigation = true) { pluginFailed = null; render(); loadPlugin() }
            return
        }
        if (page.optBoolean("empty")) { text(getString(R.string.plugin_empty)); return }
        val record = page.optJSONObject("record")
        if (pluginRecord != null) {
            if (record == null) {
                if (pluginFailed == null) text(getString(R.string.loading))
                else button(R.string.prompt_retry, navigation = true) { pluginFailed = null; render(); loadPlugin() }
                return
            }
            content.addView(briefingText(record.string("title"), 20f, heading = true))
            record.optJSONArray("values").objects().forEach { value ->
                content.addView(LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    isFocusable = true
                    addView(briefingText(value.string("title"), 14f, quiet = true).apply { setPadding(0, dp(8), 0, 0) })
                    addView(briefingText(if (value.has("flag")) getString(if (value.optBoolean("flag")) R.string.yes else R.string.no)
                        else value.string("text"), 16f).apply { setPadding(0, 0, 0, dp(4)) })
                })
            }
            pluginActions(record, pluginRecord)
            return
        }
        val collections = page.optJSONArray("collections").objects()
        if (collections.size > 1) content.addView(android.widget.HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            addView(LinearLayout(this@MainActivity).apply {
                collections.forEach { item ->
                    val selected = item.string("id") == page.string("collection")
                    addView(styled(Button(this@MainActivity).apply {
                        text = item.string("title")
                        isSelected = selected
                        setOnClickListener { showPlugin(item.string("id"), null) }
                    }, selected), LinearLayout.LayoutParams(-2, -2).apply { marginEnd = dp(8) })
                }
            })
        })
        pluginActions(page, null)
        content.addView(EditText(this).apply {
            id = searchInputId
            hint = getString(R.string.plugin_search)
            contentDescription = hint
            setText(pluginSearch)
            setSingleLine(true)
            setTextColor(noora("surface-label-primary")); setHintTextColor(noora("surface-label-secondary"))
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    pluginSearch = s.toString()
                    handler.removeCallbacks(pluginPoll)
                    handler.postDelayed(pluginPoll, 250)
                }
                override fun afterTextChanged(s: Editable?) {}
            })
        })
        val rows = page.optJSONArray("rows").objects()
        if (rows.isEmpty() && pluginFailed != null)
            button(R.string.prompt_retry, navigation = true) { pluginFailed = null; render(); loadPlugin() }
        else if (rows.isEmpty()) text(getString(if (pluginSearch.isBlank()) R.string.plugin_no_records else R.string.plugin_no_matches))
        rows.forEach { row ->
            content.addView(LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = dp(56)
                setPadding(0, dp(4), 0, dp(4))
                addView(briefingText(row.string("title"), 16f).apply { setPadding(0, 0, 0, 0) })
                if (row.string("detail").isNotBlank())
                    addView(briefingText(row.string("detail"), 14f, quiet = true).apply { setPadding(0, 0, 0, 0) })
                pressable(this) { showPlugin(page.string("collection"), row.string("id")) }
            }, LinearLayout.LayoutParams(-1, -2))
        }
        val total = page.optInt("total")
        if (total > rows.size && rows.isNotEmpty())
            content.addView(briefingText(getString(R.string.plugin_more_records, rows.size, total), 14f, quiet = true))
    }

    private fun pluginActions(owner: JSONObject, record: String?) = owner.optJSONArray("actions").objects().forEach { action ->
        button(action.string("title"), navigation = true) {
            if (pluginRunning) return@button
            if (action.optJSONArray("fields").objects().isNotEmpty()) pluginForm(action, record)
            else if (action.optBoolean("destructive")) promptDialog(AlertDialog.Builder(this).setTitle(action.string("title"))
                .setMessage(pluginQuestion(owner, record)).setNegativeButton(R.string.cancel, null)
                .setPositiveButton(action.string("title")) { _, _ -> runPlugin(action, JSONObject(), record) }.create(), pluginContext())
            else runPlugin(action, JSONObject(), record)
        }
    }

    /** What a destructive action is about to happen to. */
    private fun pluginQuestion(owner: JSONObject, record: String?): String {
        val name = openPlugin?.string("name").orEmpty()
        return if (record == null) getString(R.string.plugin_confirm, name)
        else getString(R.string.plugin_confirm_record, owner.string("title"), name)
    }

    /** Whether the plugin and session a dialog was opened for are still the ones showing. */
    private fun pluginContext(): () -> Boolean {
        val generation = view.optLong("generation", -1)
        val id = openPlugin?.string("id")
        return { !isDestroyed && generation == view.optLong("generation", -1) && showsPlugin && id == openPlugin?.string("id") }
    }

    /** Runs an action. [done] gets why it failed, or null; without it the page shows that. */
    private fun runPlugin(action: JSONObject, values: JSONObject, record: String?, done: ((String?) -> Unit)? = null) {
        val valid = pluginContext()
        if (pluginRunning || !valid()) return
        pluginRunning = true
        val args = JSONObject().put("id", openPlugin?.string("id")).put("if_generation", pluginGeneration)
            .put("action", action).put("values", values).put("record", record)
        AppCore.submit("plugin_form", args, host) { result ->
            runOnUiThread {
                if (!valid()) return@runOnUiThread
                pluginRunning = false
                val failed = pluginError(result)
                if (done != null) done(failed) else { pluginFailed = failed; render() }
                if (failed == null) { pluginFailed = null; loadPlugin() }
            }
        }
    }

    /** An action's form. It stays open, with what the person typed, until the action has run. */
    private fun pluginForm(action: JSONObject, record: String?) {
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(8), dp(24), dp(8))
        }
        val error = TextView(this).apply {
            visibility = View.GONE
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            column.addView(this)
        }
        if (action.optBoolean("destructive")) column.addView(TextView(this).apply { setText(R.string.plugin_no_undo) })
        val controls = action.optJSONArray("fields").objects().map { field ->
            val label = if (field.optBoolean("required")) field.string("title") else getString(R.string.plugin_optional, field.string("title"))
            fun titled(control: View) {
                val title = TextView(this).apply { text = label; setPadding(0, dp(12), 0, 0) }
                if (control.id == View.NO_ID) control.id = View.generateViewId()
                title.labelFor = control.id
                column.addView(title); column.addView(control)
            }
            val read: () -> Any = when (val type = field.string("type")) {
                "boolean" -> android.widget.CheckBox(this).run {
                    text = field.string("title"); isChecked = field.optBoolean("value"); minHeight = dp(48)
                    column.addView(this); { isChecked }
                }
                "enum", "reference" -> android.widget.Spinner(this).run {
                    // The first choice is none, also for a required field that has no value yet.
                    val options = listOf("" to getString(R.string.plugin_none)) +
                        field.optJSONArray("options").objects().map { it.string("id") to it.string("title") }
                    adapter = android.widget.ArrayAdapter(this@MainActivity, android.R.layout.simple_spinner_item, options.map { it.second })
                        .apply { setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }
                    setSelection(options.indexOfFirst { it.first == field.string("value") }.coerceAtLeast(0))
                    minimumHeight = dp(48)
                    titled(this); { options[selectedItemPosition.coerceAtLeast(0)].first }
                }
                "date" -> Button(this).run {
                    var day = field.string("value")
                    fun show() { text = day.ifBlank { getString(R.string.plugin_none) } }
                    show()
                    setOnClickListener {
                        val shown = day.split("-").mapNotNull { it.toIntOrNull() }.takeIf { it.size == 3 }
                        val now = java.util.Calendar.getInstance()
                        android.app.DatePickerDialog(this@MainActivity, { _, year, month, date ->
                            day = String.format(java.util.Locale.ROOT, "%04d-%02d-%02d", year, month + 1, date); show()
                        }, shown?.get(0) ?: now.get(java.util.Calendar.YEAR), shown?.get(1)?.minus(1) ?: now.get(java.util.Calendar.MONTH),
                            shown?.get(2) ?: now.get(java.util.Calendar.DAY_OF_MONTH)).apply {
                            if (!field.optBoolean("required"))
                                setButton(AlertDialog.BUTTON_NEUTRAL, getString(R.string.plugin_none)) { _, _ -> day = ""; show() }
                        }.show()
                    }
                    titled(this); { day }
                }
                else -> EditText(this).run {
                    inputType = when (type) {
                        "integer" -> InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_SIGNED
                        "number" -> InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_SIGNED or InputType.TYPE_NUMBER_FLAG_DECIMAL
                        "text" -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_MULTI_LINE
                        else -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
                    }
                    if (type == "text") { minLines = 3; gravity = Gravity.TOP or Gravity.START }
                    setText(field.string("value"))
                    titled(this); { text.toString() }
                }
            }
            field to read
        }
        val dialog = AlertDialog.Builder(this).setTitle(action.string("title"))
            .setView(ScrollView(this).apply { addView(column) })
            .setNegativeButton(R.string.cancel, null).setPositiveButton(action.string("title"), null).create()
        val valid = pluginContext()
        promptDialog(dialog, valid)
        val submit = dialog.getButton(AlertDialog.BUTTON_POSITIVE)
        fun fail(message: String) { error.text = message; error.visibility = View.VISIBLE; (column.parent as? ScrollView)?.scrollTo(0, 0) }
        submit.setOnClickListener {
            if (!valid() || pluginRunning) return@setOnClickListener
            val values = JSONObject()
            controls.forEach { (field, read) -> values.put(field.string("name"), read()) }
            controls.firstOrNull { (field, read) -> field.optBoolean("required") && read().toString().isBlank() }?.let { (field, _) ->
                fail(getString(R.string.plugin_required, field.string("title")))
                return@setOnClickListener
            }
            // Leaving now wouldn't stop the action, only hide what became of it.
            val cancel = dialog.getButton(AlertDialog.BUTTON_NEGATIVE)
            submit.isEnabled = false; cancel.isEnabled = false
            dialog.setCancelable(false)
            error.visibility = View.GONE
            runPlugin(action, values, record) { failed ->
                submit.isEnabled = true; cancel.isEnabled = true
                dialog.setCancelable(true)
                if (failed == null) dialog.dismiss() else fail(failed)
            }
        }
    }

    /** The core only passes on icons from its own list. */
    private fun pluginIcon(name: String) = when (name) {
        "chart" -> R.drawable.plugin_chart
        "calendar" -> R.drawable.plugin_calendar
        "chat" -> R.drawable.plugin_chat
        "check" -> R.drawable.plugin_check
        "document" -> R.drawable.plugin_document
        "folder" -> R.drawable.plugin_folder
        "globe" -> R.drawable.plugin_globe
        "heart" -> R.drawable.plugin_heart
        "lightbulb" -> R.drawable.plugin_lightbulb
        "money" -> R.drawable.plugin_money
        "people" -> R.drawable.plugin_people
        "star" -> R.drawable.plugin_star
        "support" -> R.drawable.plugin_support
        "tag" -> R.drawable.plugin_tag
        "wrench" -> R.drawable.plugin_wrench
        else -> R.drawable.plugin_puzzle
    }

    private fun homeScreen() {
        content.addView(LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(briefingText(getString(R.string.home_briefing), 32f, heading = true),
                LinearLayout.LayoutParams(0, -2, 1f))
            addView(Button(this@MainActivity).apply {
                text = getString(R.string.refresh)
                textSize = 14f
                isAllCaps = false
                minWidth = dp(48); minimumWidth = dp(48)
                minHeight = dp(48); minimumHeight = dp(48)
                setTextColor(noora("surface-label-secondary"))
                val ripple = android.util.TypedValue()
                theme.resolveAttribute(android.R.attr.selectableItemBackground, ripple, true)
                setBackgroundResource(ripple.resourceId)
                setOnClickListener { if (!busy) loadHome(refresh = true) }
            }, LinearLayout.LayoutParams(-2, -2))
        })
        val data = home
        if (data == null) {
            text(getString(if (homeLoading) R.string.home_loading else if (homeFailed) R.string.home_failure else R.string.home_preparing))
            return
        }
        if (data.optString("reason") == "sign_in_required") {
            text(getString(R.string.home_sign_in))
            active()?.let { profile -> button(R.string.sign_in_again) { launchSignIn(profile.getString("server"), "tuist") } }
            return
        }
        val reason = data.optString("reason")
        val chatgpt = reason == "chatgpt_not_connected" || reason == "chatgpt_reconnect"
        val snapshot = data.optJSONObject("snapshot")
        if (data.optString("status") == "unavailable" || snapshot == null && reason.isNotEmpty()) {
            text(getString(when (reason) {
                "chatgpt_not_connected" -> R.string.home_chatgpt_not_connected
                "chatgpt_reconnect" -> R.string.home_chatgpt_reconnect
                else -> R.string.home_unavailable
            }))
            if (chatgpt) button(R.string.home_open_profile) { navigate("navigate", JSONObject().put("url", "/profile")) }
            return
        }
        val stale = data.optBoolean("stale") ||
            data.optLong("expires_at_seconds", Long.MAX_VALUE) <= System.currentTimeMillis() / 1000
        val note = when {
            reason == "chatgpt_not_connected" -> R.string.home_stale_chatgpt_not_connected
            reason == "chatgpt_reconnect" -> R.string.home_stale_chatgpt_reconnect
            reason == "generation_failed" -> R.string.home_stale_failed
            data.optString("status") == "refreshing" -> R.string.home_refreshing
            stale -> R.string.home_stale
            else -> null
        }
        note?.let { content.addView(briefingText(getString(it), 14f, quiet = true)) }
        if (snapshot == null) { text(getString(R.string.home_preparing)); return }
        val generated = runCatching {
            java.time.OffsetDateTime.parse(snapshot.optString("generated_at"))
                .atZoneSameInstant(java.time.ZoneId.systemDefault())
                .format(java.time.format.DateTimeFormatter.ofLocalizedDateTime(java.time.format.FormatStyle.MEDIUM, java.time.format.FormatStyle.SHORT))
        }.getOrDefault(snapshot.optString("generated_at"))
        content.addView(briefingText(getString(R.string.home_generated, generated), 14f, quiet = true))
        val briefing = snapshot.optJSONObject("briefing")
        briefing?.string("opener")?.takeIf { it.isNotEmpty() }?.let {
            content.addView(briefingText(it, 20f))
        }
        val lead = briefing?.optJSONObject("lead")
        val asks = briefing?.optJSONArray("asks").objects()
        val updates = briefing?.optJSONArray("updates").objects()
        if (lead == null && asks.isEmpty() && updates.isEmpty()) text(getString(R.string.home_empty))
        lead?.let { row ->
            content.addView(LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                addView(View(this@MainActivity).apply {
                    setBackgroundColor(noora("button-primary-background"))
                    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                }, LinearLayout.LayoutParams(dp(3), -1).apply { marginEnd = dp(16) })
                addView(LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.VERTICAL
                    val leadLabel = when (row.optString("lead_kind")) {
                        "decision" -> R.string.home_review_decision
                        "blocker" -> R.string.home_unblock
                        else -> null
                    }
                    leadLabel?.let { addView(briefingText(getString(it), 14f, quiet = true)) }
                    addView(briefingText(row.string("title"), 28f, heading = true))
                    addView(briefingText(row.string("summary"), 18f))
                    addView(briefingText(briefingReason(row), 14f, quiet = true))
                    addView(styled(Button(this@MainActivity).apply {
                        text = getString(R.string.home_open_thread)
                        textSize = 16f
                        minHeight = dp(48)
                        setPadding(dp(20), dp(8), dp(20), dp(8))
                        setOnClickListener { openThread(row.getString("thread_id")) }
                    }, primary = true), LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(12) })
                }, LinearLayout.LayoutParams(0, -2, 1f))
            }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(28); bottomMargin = dp(8) })
        }
        if (asks.isNotEmpty()) {
            content.addView(briefingText(getString(R.string.home_also_needs_you), 20f, heading = true),
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(28) })
            asks.forEach { briefingRow(it, quiet = false) }
        }
        if (updates.isNotEmpty()) {
            content.addView(briefingText(getString(R.string.home_worth_knowing), 20f, quiet = true, heading = true),
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(32) })
            updates.forEach { briefingRow(it, quiet = true) }
        }
    }

    private fun briefingText(value: String, size: Float, quiet: Boolean = false, heading: Boolean = false) = TextView(this).apply {
        text = value
        textSize = size
        setTextColor(noora(if (quiet) "surface-label-secondary" else "surface-label-primary"))
        setPadding(0, dp(4), 0, dp(4))
        if (heading) {
            typeface = Typeface.DEFAULT_BOLD
            if (android.os.Build.VERSION.SDK_INT >= 28) isAccessibilityHeading = true
        }
    }

    private fun briefingReason(row: JSONObject) = getString(when (row.optString("reason")) {
        "mention" -> R.string.home_mention
        "participation" -> R.string.home_participation
        else -> R.string.home_carry_forward
    })

    /** Native, ripple-backed list targets; only the lead has a separate call to action. */
    private fun briefingRow(row: JSONObject, quiet: Boolean) {
        content.addView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            minimumHeight = dp(48)
            setPadding(dp(12), dp(12), dp(12), dp(12))
            val ripple = android.util.TypedValue()
            theme.resolveAttribute(android.R.attr.selectableItemBackground, ripple, true)
            setBackgroundResource(ripple.resourceId)
            addView(briefingText(row.string("title"), if (quiet) 16f else 18f, quiet = quiet).apply {
                typeface = Typeface.DEFAULT_BOLD
            })
            addView(briefingText(row.string("summary"), 16f, quiet = quiet))
            addView(briefingText(briefingReason(row), 14f, quiet = true))
            for (index in 0 until childCount) getChildAt(index).importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            contentDescription = listOf(row.string("title"), row.string("summary"), briefingReason(row),
                getString(R.string.home_open_thread)).filter { it.isNotBlank() }.joinToString(". ")
            accessibilityDelegate = object : View.AccessibilityDelegate() {
                override fun onInitializeAccessibilityNodeInfo(host: View, info: android.view.accessibility.AccessibilityNodeInfo) {
                    super.onInitializeAccessibilityNodeInfo(host, info)
                    info.className = Button::class.java.name
                }
            }
            isFocusable = true
            setOnClickListener { openThread(row.getString("thread_id")) }
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
    }

    /** The inbox, or one conversation. Conversations run on the server; there is nothing to pick. */
    private fun threadsScreen() {
        if (active() == null) return
        if (outgoing?.optString("operation") == "start_thread") {
            outgoingReceipt()
            return
        }
        if (threadId != null && conversation == null) {
            button(R.string.back, navigation = true) { closeConversation() }
            if (!busy) button(R.string.refresh) { load() }
            return
        }
        conversation?.let { conversationScreen(it); return }
        button(R.string.start_conversation, primary = true) { startConversation() }
        button(R.string.refresh) { loadThreads() }
        if (threadsSignInRequired) {
            text(getString(R.string.threads_sign_in_required))
            active()?.let { profile ->
                if (!browserPending) button(R.string.sign_in_again, primary = true) { launchSignIn(profile.getString("server"), "tuist") }
            }
        } else if (threads.isEmpty() && !busy) text(getString(R.string.no_threads))
        threads.forEach { item ->
            button(listOf(item.string("title").ifBlank { item.string("goal") }, threadState(item.string("state")))
                .filter { it.isNotBlank() }.joinToString(" · "), navigation = true) { openThread(item.getString("id")) }
        }
    }

    /**
     * Asks the core whether tuist.dev has a newer internal preview than this APK. It
     * runs beside screen requests rather than through [call], so it never cancels them,
     * and a failed check only delays the banner.
     */
    private fun checkForUpdate() {
        if (active() == null) return
        val apk = applicationInfo.sourceDir
        Thread {
            // The APK's SHA-256 is the binary ID its preview records.
            val binaryId = try {
                val digest = java.security.MessageDigest.getInstance("SHA-256")
                java.io.File(apk).inputStream().use { input ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) { val count = input.read(buffer); if (count < 0) break; digest.update(buffer, 0, count) }
                }
                digest.digest().joinToString("") { "%02x".format(it) }
            } catch (_: Exception) { return@Thread }
            AppCore.submit("preview_update", JSONObject().put("platform", "android").put("binary_id", binaryId), host) { result ->
                val data = result.optJSONObject("data")
                val next = data?.optJSONObject("update")
                runOnUiThread {
                    if (isDestroyed || result.has("error")) return@runOnUiThread
                    update = next
                    if (!busy && screen == "profile") render()
                    // The core suggests each newer build once per launch; Profile keeps the Update row.
                    if (visible && next != null && data?.optBoolean("suggest") == true) suggestUpdate(next.string("install_url"))
                }
            }
        }.start()
    }

    /** Asks to update now, which keeps the person on the latest preview. */
    private fun suggestUpdate(url: String) {
        AlertDialog.Builder(this).setTitle(R.string.update_available).setMessage(R.string.update_suggestion)
            .setPositiveButton(R.string.update) { _, _ -> open(url) }
            .setNegativeButton(R.string.later, null)
            .show()
    }

    /** Profile's row under App version: Android downloads the APK and asks to install it. */
    private fun updateRow(item: JSONObject) {
        val url = item.string("install_url")
        content.addView(LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(12), dp(12), dp(12))
            background = GradientDrawable().apply {
                cornerRadius = dp(12).toFloat()
                setColor(noora("surface-background-secondary"))
                setStroke(dp(1), noora("surface-border-primary"))
            }
            addView(LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                addView(TextView(context).apply {
                    setText(R.string.update_available); textSize = 16f
                    typeface = Typeface.DEFAULT_BOLD
                    setTextColor(noora("surface-label-primary"))
                })
                item.string("commit").takeIf { it.isNotBlank() }?.let { commit ->
                    addView(TextView(context).apply {
                        text = getString(R.string.update_build, commit); textSize = 13f
                        typeface = Typeface.MONOSPACE
                        setTextColor(noora("surface-label-secondary"))
                    })
                }
            }, LinearLayout.LayoutParams(0, -2, 1f))
            addView(styled(Button(context), primary = true).apply {
                setText(R.string.update)
                setOnClickListener { open(url) }
            })
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8); bottomMargin = dp(8) })
    }

    private fun threadState(state: String): String = when (state) {
        "queued" -> getString(R.string.thread_queued)
        "running" -> getString(R.string.thread_running)
        "completed" -> getString(R.string.thread_completed)
        "failed" -> getString(R.string.thread_failed)
        "outcome_unknown" -> getString(R.string.thread_outcome_unknown)
        else -> ""
    }

    private fun startConversation() {
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        val revision = view.optJSONObject("navigation")?.optLong("revision")
        val valid = promptContext(requireOrganization = false)
        val input = EditText(this).apply {
            hint = getString(R.string.conversation_prompt)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            minLines = 3
            gravity = Gravity.TOP or Gravity.START
        }
        val dialog = AlertDialog.Builder(this).setTitle(R.string.new_conversation)
            .setView(input)
            .setPositiveButton(R.string.start) { _, _ ->
                if (busy || generation != view.optLong("generation", -1) ||
                    revision != view.optJSONObject("navigation")?.optLong("revision") ||
                    profile != view.optString("active_profile_id") || screen != "threads" || threadId != null) return@setPositiveButton
                val text = input.text.toString()
                if (text.isBlank()) return@setPositiveButton
                sendMessage("start_thread", JSONObject().put("content", text))
            }.setNegativeButton(R.string.cancel, null)
            .apply { if (selectedOrganization() != null) setNeutralButton(R.string.prompt_pick, null) }
            .create()
        promptDialog(dialog, valid)
        dialog.getButton(AlertDialog.BUTTON_NEUTRAL)?.setOnClickListener {
            if (valid()) promptLibrary({ input.text.toString() }, { text ->
                input.setText(text)
                input.setSelection(text.length)
            }, { valid() && dialog.isShowing })
        }
    }

    private fun openThread(id: String) {
        navigate("navigate", JSONObject().put("url", "/threads/$id"))
    }

    private fun fetchThread(id: String) {
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        val revision = view.optJSONObject("navigation")?.optLong("revision")
        fun present(data: Any?) {
            if (screen == "threads" && threadId == id && generation == view.optLong("generation", -1) &&
                profile == view.optString("active_profile_id") && revision == view.optJSONObject("navigation")?.optLong("revision")) {
                show(data as? JSONObject)
            }
        }
        fun refresh() { call("thread", JSONObject().put("id", id).put("if_generation", generation)) { present(it) } }
        if (conversation?.optString("id") == id) { refresh(); return }
        call("cached_thread", JSONObject().put("id", id), onFailure = { refresh() }) { data ->
            val cached = data as? JSONObject
            if (cached?.optJSONObject("freshness")?.optString("state") != "never_loaded") present(cached)
            refresh()
        }
    }

    /** Shows a conversation and keeps it current while the server is answering. */
    private fun show(thread: JSONObject?) {
        follow?.let(handler::removeCallbacks)
        if (screen != "threads" || thread == null || thread.optString("id") != threadId) return
        conversation = thread
        render()
        if (!thread.optBoolean("working")) return
        val id = thread.optString("id")
        val generation = view.optLong("generation", -1)
        val revision = view.optJSONObject("navigation")?.optLong("revision")
        follow = Runnable {
            if (isDestroyed || screen != "threads" || threadId != id ||
                generation != view.optLong("generation", -1) ||
                revision != view.optJSONObject("navigation")?.optLong("revision")) return@Runnable
            if (busy) handler.postDelayed(follow!!, 2000) else fetchThread(id)
        }
        handler.postDelayed(follow!!, 2000)
    }

    private fun closeConversation() {
        navigate("navigation_back")
    }

    /** Show a receipt before networking, keeping its arguments separate from the next draft. */
    private fun sendMessage(operation: String, args: JSONObject = JSONObject(), retry: Boolean = false) {
        if (busy || (!retry && outgoing != null)) return
        val pending = if (retry) outgoing ?: return else try {
            JSONObject(AppCore.compose(JSONObject().put("submission", args).toString())).put("operation", operation)
        } catch (_: Exception) { toast(R.string.request_failed); return }
        outgoing = pending
        pending.put("failed", false)
        if (!retry) reply = ""
        scrollToLatest = true
        window.decorView.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
        call(operation, pending.getJSONObject("args"), onFailure = {
            if (outgoing === pending) {
                pending.put("failed", true)
                if (android.os.Build.VERSION.SDK_INT >= 30) window.decorView.performHapticFeedback(HapticFeedbackConstants.REJECT)
                render()
            }
        }) { data ->
            if (outgoing !== pending) return@call
            outgoing = null
            when (operation) {
                "start_thread" -> (data as? JSONObject)?.string("id")?.let { openThread(it) }
                "send_message" -> show(data as? JSONObject)
                "send_lounge_message" -> showRoom(data as? JSONObject)
            }
        }
        render()
    }

    private fun outgoingReceipt() {
        val pending = outgoing ?: return
        val message = pending.getJSONObject("message")
        text(message.string("content"))
        if (pending.optBoolean("failed")) {
            text(getString(R.string.message_not_sent))
            button(R.string.retry_send) { sendMessage(pending.getString("operation"), retry = true) }
        } else text(getString(R.string.sending_message))
    }

    private fun conversationScreen(thread: JSONObject) {
        button(R.string.back, navigation = true) { closeConversation() }
        text(thread.string("title").ifBlank { thread.string("goal") }, 22f)
        thread.optJSONArray("messages").objects().forEach { message ->
            val body = message.string("content")
            when (message.optString("role")) {
                "user" -> content.addView(TextView(this).apply {
                    text = body
                    textSize = 16f
                    setTextIsSelectable(true)
                    gravity = Gravity.END
                    setPadding(dp(12), dp(8), dp(12), dp(8))
                    setTextColor(noora("surface-label-primary"))
                    background = GradientDrawable().apply {
                        cornerRadius = dp(12).toFloat()
                        setColor(noora("button-neutral-background-hover"))
                        setStroke(dp(1), noora("surface-border-primary"))
                    }
                    layoutParams = LinearLayout.LayoutParams(-2, -2).apply {
                        gravity = Gravity.END; leftMargin = dp(48); topMargin = dp(8); bottomMargin = dp(8)
                    }
                })
                "assistant" -> content.addView(TextView(this).apply {
                    text = body; textSize = 16f; setTextIsSelectable(true); setPadding(0, dp(8), dp(24), dp(8))
                    setTextColor(noora("surface-label-primary"))
                })
                else -> content.addView(TextView(this).apply {
                    text = body; textSize = 12f; setPadding(0, dp(4), 0, dp(4))
                    setTextColor(noora("surface-label-secondary"))
                })
            }
        }
        outgoingReceipt()
        if (thread.optBoolean("reauthorization_required")) {
            text(getString(R.string.reauthorization_required))
            if (thread.optBoolean("can_reauthorize")) {
                button(getString(R.string.reauthorize_thread)) {
                    call("reauthorize_thread", JSONObject().put("id", thread.optString("id")).put("consent", true)) { data ->
                        conversation = data as? JSONObject
                        render()
                    }
                }
            }
            return
        }
        if (thread.optBoolean("working")) { text(getString(R.string.thinking)); return }
        val suggestions = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = if (reply.isEmpty()) View.VISIBLE else View.GONE
        }
        val composer = EditText(this).apply {
            setTextColor(noora("surface-label-primary"))
            setHintTextColor(noora("surface-label-tertiary"))
            hint = getString(R.string.reply)
            setText(reply)
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    reply = s.toString()
                    suggestions.visibility = if (reply.isEmpty()) View.VISIBLE else View.GONE
                }
                override fun afterTextChanged(s: Editable?) {}
            })
        }
        thread.optJSONArray("suggestions")?.let { values ->
            for (index in 0 until values.length()) {
                val suggestion = values.getString(index)
                suggestions.addView(styled(Button(this).apply {
                    text = suggestion
                    val icon = when (thread.optJSONObject("suggestion_icons")?.optString(suggestion)) {
                        "investigate" -> R.drawable.suggestion_search
                        "test" -> R.drawable.suggestion_check_circle
                        "explain" -> R.drawable.suggestion_chat_bubble_outline
                        "retry" -> R.drawable.suggestion_refresh
                        else -> null
                    }
                    if (icon != null) {
                        val drawable = getDrawable(icon)!!.mutate().apply {
                            setTint(noora("button-secondary-label"))
                            setBounds(0, 0, dp(18), dp(18))
                        }
                        setCompoundDrawablesRelative(drawable, null, null, null)
                        compoundDrawablePadding = dp(8)
                    }
                    setOnClickListener {
                        if (!busy && reply.isEmpty()) {
                            composer.setText(suggestion)
                            composer.setSelection(suggestion.length)
                            composer.requestFocus()
                        }
                    }
                }), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
            }
        }
        content.addView(suggestions)
        content.addView(composer)
        val pendingDecision = thread.optJSONArray("messages").objects().any {
            it.optJSONObject("decision")?.optString("status") == "pending"
        }
        if (selectedOrganization() != null && !pendingDecision) button(R.string.prompt_pick) {
            promptLibrary({ reply }, { text ->
                reply = text
                render()
            }, {
                conversation?.optBoolean("working") != true &&
                    conversation?.optJSONArray("messages").objects().none {
                        it.optJSONObject("decision")?.optString("status") == "pending"
                    }
            })
        }
        button(R.string.send, primary = true) {
            if (reply.isBlank() || outgoing != null) return@button
            sendMessage("send_message", JSONObject().put("id", thread.optString("id")).put("content", reply))
        }
    }

    private fun loadLounges() {
        if (active() == null) return
        call("lounges") { data ->
            lounges = data as? JSONObject
            render()
        }
    }

    /** Lounges or DMs: an organization's conversations between people, with no agent. */
    private fun loungesScreen(direct: Boolean) {
        if (active() == null) return
        if (roomId != null && room == null) {
            button(R.string.back) { closeConversation() }
            if (!busy) button(R.string.refresh) { load() }
            return
        }
        room?.let { roomScreen(it); return }
        val data = lounges
        if (data != null && !data.optBoolean("available")) {
            when (data.string("reason")) {
                "personal" -> text(getString(if (direct) R.string.dms_personal else R.string.lounges_personal))
                "sign_in_required" -> {
                    text(getString(R.string.lounges_sign_in_required))
                    active()?.let { profile ->
                        if (!browserPending) button(R.string.sign_in_again, primary = true) { launchSignIn(profile.getString("server"), "tuist") }
                    }
                }
                else -> {
                    text(getString(R.string.lounges_disabled))
                    button(R.string.refresh) { loadLounges() }
                }
            }
            return
        }
        if (direct) button(R.string.new_message, primary = true) { startDirect() }
        else button(R.string.new_lounge, primary = true) { createLounge() }
        button(R.string.refresh) { loadLounges() }
        val rows = data?.optJSONArray(if (direct) "directs" else "lounges").objects()
        if (data != null && rows.isEmpty() && !busy) text(getString(if (direct) R.string.no_dms else R.string.no_lounges))
        rows.forEach { item ->
            val unread = item.optInt("unread")
            val online = item.optJSONArray("members").objects().any { it.optBoolean("online") }
            val heading = SpannableStringBuilder(onlineMark(item.string("title"), online))
            if (unread > 0) heading.append(" · ").append(getString(R.string.unread, unread))
            val latest = item.optJSONObject("last_message")?.let { message ->
                val body = message.string("body").lineSequence().firstOrNull { it.isNotBlank() }?.take(100) ?: ""
                val author = message.optJSONObject("author")?.string("handle").orEmpty()
                if (author.isBlank()) body else getString(R.string.message_preview, author, body)
            } ?: item.string("topic")
            button(if (latest.isBlank()) heading else heading.append("\n").append(latest)) {
                openRoom(direct, item.getString("id"))
            }
        }
    }

    /** Captures the screen a dialog opened on, so its answer is dropped once the person has moved on. */
    private fun unchanged(): () -> Boolean {
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        val revision = view.optJSONObject("navigation")?.optLong("revision")
        val tab = screen
        return {
            !busy && generation == view.optLong("generation", -1) && profile == view.optString("active_profile_id") &&
                revision == view.optJSONObject("navigation")?.optLong("revision") && screen == tab && roomId == null
        }
    }

    private fun createLounge() {
        val unchanged = unchanged()
        val name = EditText(this).apply { hint = getString(R.string.lounge_name); setSingleLine(true) }
        val topic = EditText(this).apply { hint = getString(R.string.lounge_topic); setSingleLine(true) }
        val form = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(8), dp(20), 0)
            addView(name); addView(topic)
        }
        AlertDialog.Builder(this).setTitle(R.string.new_lounge).setView(form)
            .setPositiveButton(R.string.create) { _, _ ->
                val value = name.text.toString().trim()
                if (value.isBlank() || !unchanged()) return@setPositiveButton
                call("create_lounge", JSONObject().put("name", value).put("topic", topic.text.toString().trim()), onFailure = {
                    toast(R.string.create_lounge_failed); render()
                }) { data ->
                    val id = (data as? JSONObject)?.string("id")
                    if (!id.isNullOrBlank()) openRoom(false, id) else { render(); load() }
                }
            }.setNegativeButton(R.string.cancel, null).show()
    }

    /** Picks people from the organization, then opens the conversation with them. */
    private fun startDirect() {
        val unchanged = unchanged()
        call("lounge_people") { data ->
            render()
            val people = (data as? JSONObject)?.optJSONArray("people").objects()
            if (people.isEmpty()) { toast(R.string.no_people); return@call }
            val chosen = BooleanArray(people.size)
            AlertDialog.Builder(this).setTitle(R.string.new_message)
                .setMultiChoiceItems(people.map { onlineMark("@${it.string("handle")}", it.optBoolean("online")) }.toTypedArray(), chosen) { _, i, checked -> chosen[i] = checked }
                .setPositiveButton(R.string.start) { _, _ ->
                    val ids = people.filterIndexed { i, _ -> chosen[i] }.map { it.optLong("id") }
                    if (ids.isEmpty() || !unchanged()) return@setPositiveButton
                    if (ids.size > 7) { toast(R.string.too_many_people); return@setPositiveButton }
                    call("start_direct", JSONObject().put("user_ids", JSONArray(ids)), onFailure = {
                        toast(R.string.start_direct_failed); render()
                    }) { result ->
                        val id = (result as? JSONObject)?.string("id")
                        if (!id.isNullOrBlank()) openRoom(true, id) else { render(); load() }
                    }
                }.setNegativeButton(R.string.cancel, null).show()
        }
    }

    private fun openRoom(direct: Boolean, id: String) {
        navigate("navigate", JSONObject().put("url", if (direct) "/dms/$id" else "/lounges/$id"))
    }

    /** Whether a lounge answer still belongs to the conversation on screen. */
    private fun showing(id: String, generation: Long, profile: String, revision: Long?): Boolean =
        !isDestroyed && roomId == id && generation == view.optLong("generation", -1) &&
            profile == view.optString("active_profile_id") && revision == view.optJSONObject("navigation")?.optLong("revision")

    private fun fetchLounge(id: String) {
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        val revision = view.optJSONObject("navigation")?.optLong("revision")
        call("lounge", JSONObject().put("id", id)) { data ->
            if (showing(id, generation, profile, revision)) showRoom(data as? JSONObject)
        }
    }

    /** Shows a lounge's latest page, marks what it shows as read while it is visible, and keeps polling it. */
    private fun showRoom(lounge: JSONObject?) {
        val id = roomId ?: return
        if (lounge == null || lounge.optString("id") != id) return
        // Messages that left the latest page stay below the earlier ones already loaded.
        if (older.isNotEmpty()) room?.let { previous ->
            val kept = (lounge.optJSONArray("messages").objects() + older).map { it.optString("id") }.toSet()
            older = older + previous.optJSONArray("messages").objects().filter { it.optString("id") !in kept }
        }
        room = lounge
        render()
        markRead()
        schedulePoll()
    }

    /** Moves the read position to the open lounge's latest message, only while someone can see it. */
    private fun markRead() {
        val id = roomId ?: return
        val lounge = room?.takeIf { it.optString("id") == id } ?: return
        if (!visible) return
        val position = lounge.optLong("last_position")
        if (position > lounge.optLong("read_position") && position > readSent) {
            readSent = position
            AppCore.submit("read_lounge", JSONObject().put("id", id).put("position", position), host) { }
        }
    }

    /** The page before the earliest message shown, or null when there is none. */
    private fun earlierBefore(): Any? = olderBefore
        ?: room?.takeIf { older.isEmpty() && it.optBoolean("has_more") }?.opt("next_before")?.takeIf { it != JSONObject.NULL }

    private fun loadEarlier() {
        val id = roomId ?: return
        val before = earlierBefore() ?: return
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        val revision = view.optJSONObject("navigation")?.optLong("revision")
        call("lounge", JSONObject().put("id", id).put("before", before)) { data ->
            if (!showing(id, generation, profile, revision)) return@call
            val page = data as? JSONObject
            if (page != null && page.optString("id") == id) {
                val known = (older + room?.optJSONArray("messages").objects()).map { it.optString("id") }.toSet()
                older = page.optJSONArray("messages").objects().filter { it.optString("id") !in known } + older
                olderBefore = page.opt("next_before")?.takeIf { page.optBoolean("has_more") && it != JSONObject.NULL }
                keepBottomOffset = true
            }
            render()
        }
    }

    /**
     * Fetches the open lounge every few seconds while it is visible. Like the update
     * check, it runs beside screen requests rather than through [call], so it never
     * cancels them or blocks the reply button, and it re-renders only for new messages.
     */
    private fun schedulePoll() {
        poll?.let(handler::removeCallbacks)
        val id = roomId ?: return
        if (!visible) return
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        val revision = view.optJSONObject("navigation")?.optLong("revision")
        poll = Runnable {
            if (!showing(id, generation, profile, revision)) return@Runnable
            AppCore.submit("lounge", JSONObject().put("id", id), host) { result ->
                runOnUiThread {
                    if (!visible || !showing(id, generation, profile, revision)) return@runOnUiThread
                    val lounge = result.optJSONObject("data")?.takeIf { it.optString("id") == id }
                    when {
                        lounge == null -> schedulePoll()
                        roomStale || lounge.optLong("last_position") > (room?.optLong("last_position") ?: -1) -> {
                            roomStale = false; showRoom(lounge)
                        }
                        else -> schedulePoll()
                    }
                }
            }
        }
        handler.postDelayed(poll!!, 3000)
    }

    private fun roomScreen(lounge: JSONObject) {
        button(R.string.back) { closeConversation() }
        text(lounge.string("title"), 22f)
        lounge.string("topic").takeIf { it.isNotBlank() }?.let { topic ->
            content.addView(TextView(this).apply {
                text = topic; textSize = 14f; setPadding(0, 0, 0, dp(8))
                setTextColor(noora("surface-label-secondary"))
            })
        }
        if (lounge.optString("kind") == "direct") {
            val members = lounge.optJSONArray("members").objects()
            if (members.isNotEmpty()) content.addView(TextView(this).apply {
                text = members.fold(SpannableStringBuilder()) { line, member ->
                    if (line.isNotEmpty()) line.append(", ")
                    line.append(onlineMark(getString(R.string.handle, member.string("handle")), member.optBoolean("online")))
                }
                textSize = 14f; setPadding(0, 0, 0, dp(8))
                setTextColor(noora("surface-label-secondary"))
            })
        }
        val latest = lounge.optJSONArray("messages").objects()
        val ids = latest.map { it.optString("id") }.toSet()
        val messages = older.filter { it.optString("id") !in ids } + latest
        if (earlierBefore() != null) button(R.string.load_earlier) { loadEarlier() }
        else if (messages.isEmpty()) text(getString(R.string.no_lounge_messages))
        messages.forEach { message ->
            content.addView(TextView(this).apply {
                val author = message.optJSONObject("author")
                text = onlineMark(getString(R.string.handle, author?.string("handle").orEmpty()),
                    !message.optBoolean("mine") && author?.optBoolean("online") == true)
                textSize = 13f; typeface = Typeface.DEFAULT_BOLD; setPadding(0, dp(8), 0, 0)
                setTextColor(noora(if (message.optBoolean("mine")) "surface-label-primary" else "surface-label-secondary"))
            })
            content.addView(TextView(this).apply {
                text = message.string("body"); textSize = 16f; setTextIsSelectable(true); setPadding(0, dp(2), 0, dp(4))
                setTextColor(noora("surface-label-primary"))
            })
        }
        outgoingReceipt()
        content.addView(EditText(this).apply {
            id = replyInputId
            setTextColor(noora("surface-label-primary"))
            setHintTextColor(noora("surface-label-tertiary"))
            hint = getString(R.string.reply)
            setText(reply)
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) { reply = s.toString() }
                override fun afterTextChanged(s: Editable?) {}
            })
        })
        button(R.string.send, primary = true) {
            if (reply.isBlank() || outgoing != null) return@button
            val id = lounge.optString("id")
            sendMessage("send_lounge_message", JSONObject().put("id", id).put("content", reply))
        }
    }

    /** A green dot after someone who has Luft open in this organization, read aloud as Online. */
    private fun onlineMark(label: CharSequence, online: Boolean): CharSequence {
        if (!online) return label
        val text = SpannableStringBuilder(label).append(" ")
        val start = text.length
        text.append("●")
        text.setSpan(ForegroundColorSpan(0xFF34C759.toInt()), start, text.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        text.setSpan(TtsSpan.TextBuilder(getString(R.string.online)).build(), start, text.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        return text
    }

    private fun projectName(item: JSONObject): String = item.optString("full_name").ifBlank {
        item.optString("full_handle").ifBlank { item.optString("name") }
    }

    private fun previewScreen() {
        if (active() == null) return
        if (project == null) {
            button(R.string.refresh) { loadProjects() }
            if (projects.isEmpty()) text(getString(R.string.no_projects))
            projects.forEach { item ->
                button(projectName(item)) {
                    project = projectName(item); track = null; search = ""; detail = null
                    previews.clear(); page = 0; hasNext = false; tracks = null
                    loadTracks()
                }
            }
            return
        }
        button(R.string.projects) {
            project = null; detail = null; render()
        }
        text(project!!, 22f)
        detail?.let { showDetail(it); return }
        tracks?.let { available ->
            val row = LinearLayout(this)
            row.addView(Button(this).apply {
                text = getString(R.string.all_tracks, available.optInt("total_count"))
                isSelected = track == null
                setOnClickListener { if (!busy) { track = null; loadPreviews(true) } }
            })
            available.optJSONArray("tracks").objects().forEach { item ->
                row.addView(Button(this).apply {
                    val name = item.optString("name")
                    text = getString(R.string.track_count, name, item.optInt("count"))
                    isSelected = track.equals(name, ignoreCase = true)
                    setOnClickListener { if (!busy) { track = name; loadPreviews(true) } }
                })
            }
            content.addView(HorizontalScrollView(this).apply { addView(row) })
        }
        content.addView(EditText(this).apply {
            id = searchInputId
            hint = getString(R.string.search)
            setSingleLine(true)
            setText(search)
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    search = s.toString()
                    ticket++
                    busy = true
                    debounce?.let(handler::removeCallbacks)
                    debounce = Runnable { if (!isDestroyed && screen == "previews" && project != null) loadPreviews(true) }
                    handler.postDelayed(debounce!!, 350)
                }
                override fun afterTextChanged(s: Editable?) {}
            })
        })
        button(R.string.refresh) { loadPreviews(true) }
        if (previews.isEmpty()) text(getString(if (search.isNotBlank() || track != null) R.string.no_filtered_previews else R.string.no_previews))
        previews.forEach { item ->
            val notes = item.string("release_notes").lineSequence().firstOrNull { it.isNotBlank() }?.take(100) ?: ""
            button(listOf(item.string("display_name").ifBlank { getString(R.string.unnamed_app) },
                item.string("version"), item.string("git_commit_sha").take(7), item.string("track"), notes)
                .filter { it.isNotBlank() }.joinToString(" · ")) {
                call("preview", projectArgs().put("id", item.getString("id"))) { data ->
                    detail = data as? JSONObject; render()
                }
            }
        }
        if (hasNext) button(R.string.load_more) { loadPreviews(false) }
    }

    private fun projectArgs() = JSONObject().put("project", project)

    private fun loadTracks() {
        call("tracks", projectArgs(), onFailure = {
            // Older servers have no tracks endpoint; do not invent partial choices or totals.
            tracks = null
            loadPreviews(true)
        }) { data ->
            tracks = (data as? JSONObject)?.takeIf { it.has("total_count") && it.has("tracks") }
            loadPreviews(true)
        }
    }

    private fun loadPreviews(reset: Boolean) {
        debounce?.let(handler::removeCallbacks)
        val nextPage = if (reset) 1 else page + 1
        if (reset) { previews.clear(); hasNext = false; page = 0 }
        call("previews", projectArgs().put("track", track ?: JSONObject.NULL)
            .put("search", search.ifBlank { null } ?: JSONObject.NULL).put("page", nextPage).put("page_size", 20)) { data ->
            val result = data as? JSONObject ?: JSONObject()
            val rows = result.optJSONArray("previews").objects()
            val metadata = result.optJSONObject("pagination_metadata")
            val more = metadata?.optBoolean("has_next_page") ?: false
            val oldIds = if (reset) emptySet() else previews.map { it.optString("id") }.toSet()
            val wrongPage = metadata?.takeIf { it.has("current_page") }?.optInt("current_page")?.let { it != nextPage } ?: false
            val wrongTrack = track != null && rows.any { !it.string("track").equals(track, ignoreCase = true) }
            if (wrongPage || wrongTrack || (more && (rows.isEmpty() || rows.all { it.optString("id") in oldIds }))) {
                hasNext = false; toast(R.string.pagination_failed); render(); return@call
            }
            if (reset) previews.clear()
            previews.addAll(rows.filter { it.optString("id") !in oldIds })
            page = nextPage; hasNext = more; render()
        }
    }

    private fun showDetail(item: JSONObject) {
        button(R.string.back) { detail = null; render() }
        text(item.string("display_name").ifBlank { getString(R.string.unnamed_app) }, 22f)
        val fields = listOf(R.string.preview_version to "version", R.string.bundle_id to "bundle_identifier",
            R.string.branch to "git_branch", R.string.commit to "git_commit_sha", R.string.track to "track",
            R.string.created_at to "inserted_at")
        fields.forEach { (label, key) -> item.string(key).takeIf { it.isNotBlank() }?.let { text(getString(R.string.metadata, getString(label), it)) } }
        item.optJSONArray("supported_platforms")?.let { platforms ->
            text(getString(R.string.metadata, getString(R.string.platforms), (0 until platforms.length()).joinToString(", ") { platforms.optString(it) }))
        }
        item.optJSONObject("created_by")?.string("handle")?.let { text(getString(R.string.metadata, getString(R.string.created_by), it)) }
        if (item.string("release_notes").isNotBlank()) { text(getString(R.string.release_notes), 20f); text(item.string("release_notes")) }
        val platforms = item.optJSONArray("supported_platforms")
        val android = platforms != null && (0 until platforms.length()).any { platforms.optString(it) == "android" }
        val apk = item.optJSONArray("builds").objects().firstOrNull { it.optString("type") == "apk" }
        if (android && apk != null) {
            val url = apk.string("url")
            val uri = Uri.parse(url)
            if (uri.scheme == "https" && !uri.host.isNullOrBlank() && uri.userInfo == null) {
                button(R.string.install) { confirm(R.string.install, R.string.install_message) { open(url) } }
            }
        } else text(getString(R.string.install_unavailable))
        button(R.string.delete_preview) {
            confirm(R.string.delete_preview, R.string.delete_preview_message) {
                call("delete_preview", projectArgs().put("id", item.getString("id"))) { detail = null; loadPreviews(true) }
            }
        }
    }

    private fun confirm(title: Int, message: Int, action: () -> Unit) {
        val generation = view.optLong("generation", -1)
        val profile = view.optString("active_profile_id")
        AlertDialog.Builder(this).setTitle(title).setMessage(message)
            .setPositiveButton(R.string.confirm) { _, _ ->
                if (!busy && generation == view.optLong("generation", -1) && profile == view.optString("active_profile_id")) action()
                else toast(R.string.request_failed)
            }
            .setNegativeButton(R.string.cancel, null).show()
    }

    private fun open(url: String) {
        try { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE)) }
        catch (_: Exception) { toast(R.string.browser_unavailable) }
    }

    private fun toast(id: Int) { Toast.makeText(this, id, Toast.LENGTH_LONG).show() }
}

private fun JSONArray?.objects(): List<JSONObject> = if (this == null) emptyList()
    else (0 until length()).mapNotNull { optJSONObject(it) }

private fun JSONObject.string(key: String): String = if (isNull(key)) "" else optString(key)
