package local.continuity

import android.Manifest
import android.app.StatusBarManager
import android.content.ComponentName
import android.content.ContentResolver
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.text.format.DateUtils
import android.text.format.Formatter
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private lateinit var model: PhoneModel
    private var openTransfers by mutableStateOf(false)
    private val askNotifications = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        model.transfers.refresh()
    }
    private val clipboardManager by lazy { getSystemService(android.content.ClipboardManager::class.java) }
    private val clipboardListener = android.content.ClipboardManager.OnPrimaryClipChangedListener {
        model.sendNewClipboardIfFocused()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        model = (application as ContinuityApplication).phone
        if (savedInstanceState == null) handleIntent(intent)
        setContent {
            GoogleSystemBars(model.darkTheme)
            MaterialTheme(colorScheme = googleColorScheme(model.darkTheme)) {
                Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    LaunchedEffect(model.paired) {
                        val prefs = getPreferences(MODE_PRIVATE)
                        if (model.paired && !prefs.getBoolean("askedForTransferAlerts", false)) {
                            prefs.edit().putBoolean("askedForTransferAlerts", true).apply()
                            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                                android.content.pm.PackageManager.PERMISSION_GRANTED) {
                                askNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
                            }
                        }
                    }
                    ContinuityScreen(model, openTransfers) { openTransfers = false }
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        clipboardManager.addPrimaryClipChangedListener(clipboardListener)
        model.ensureLinkService()
        model.updates.refreshPermission()
    }

    override fun onStop() {
        model.clipboardFocusChanged(false)
        clipboardManager.removePrimaryClipChangedListener(clipboardListener)
        super.onStop()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (::model.isInitialized) model.clipboardFocusChanged(hasFocus)
    }

    override fun onResume() {
        super.onResume()
        model.refreshNotificationAccess()
        model.transfers.refresh()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(intent: Intent) {
        if (intent.action == OPEN_TRANSFERS) {
            openTransfers = true
            return
        }
        if (intent.action != Intent.ACTION_SEND) return
        val uri = runCatching {
            val clip = intent.clipData
            if (clip != null && clip.itemCount != 1) return
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java) ?: clip?.getItemAt(0)?.uri
        }.getOrNull()
        if (uri?.scheme == ContentResolver.SCHEME_CONTENT && !uri.authority.isNullOrEmpty()) model.showSharedFile(uri)
    }
}

@Composable
private fun ContinuityScreen(model: PhoneModel, showTransfers: Boolean, consumed: () -> Unit) {
    var confirmForget by rememberSaveable { mutableStateOf(false) }
    var showAppearanceOptions by rememberSaveable { mutableStateOf(false) }
    var page by rememberSaveable { mutableStateOf(if (showTransfers) HomePage.Transfers else HomePage.Home) }
    LaunchedEffect(showTransfers) {
        if (showTransfers) {
            page = HomePage.Transfers
            showAppearanceOptions = false
            confirmForget = false
            consumed()
        }
    }
    val view = LocalView.current
    val context = LocalContext.current
    var dashboardToast by remember { mutableStateOf<Toast?>(null) }
    fun showDashboardMessage(message: String) {
        dashboardToast?.cancel()
        dashboardToast = Toast.makeText(context, message, Toast.LENGTH_SHORT).also { it.show() }
    }
    val transferring = model.sendingFile || model.receiveProgress != null
    DisposableEffect(view, transferring) {
        view.keepScreenOn = transferring
        onDispose { view.keepScreenOn = false }
    }
    val chooseFile = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> if (uri != null) model.sendFile(uri) }
    val openFilePicker = { chooseFile.launch(arrayOf("*/*")) }

    if (!model.paired) {
        PairingHome(model, openAppearance = { showAppearanceOptions = true })
    } else {
        val homeScroll = rememberScrollState()
        BackHandler(enabled = page != HomePage.Home) { page = HomePage.Home }
        AnimatedContent(
            targetState = page,
            modifier = Modifier.fillMaxSize().clipToBounds(),
            transitionSpec = {
                val direction = if (targetState == HomePage.Home) -1 else 1
                slideInHorizontally(tween(280)) { width -> direction * width } togetherWith
                    slideOutHorizontally(tween(280)) { width -> -direction * width }
            },
            label = "Home navigation"
        ) { destination ->
            when (destination) {
                HomePage.Device -> DeviceDetailsScreen(
                    model = model,
                    onBack = { page = HomePage.Home },
                    onReconnect = { model.reconnectUsingManualAddress() },
                    onForget = { page = HomePage.Home; confirmForget = true }
                )
                HomePage.Messages -> MessagesScreen(model, onBack = { page = HomePage.Home })
                HomePage.Transfers -> TransfersScreen(model, openFilePicker, onBack = { page = HomePage.Home })
                HomePage.Home -> ConnectedHome(
                    model = model,
                    scrollState = homeScroll,
                    chooseFile = openFilePicker,
                    openAppearanceOptions = { showAppearanceOptions = true },
                    openDeviceDetails = { page = HomePage.Device },
                    toggleClipboard = {
                        val enable = !model.clipboardRequested
                        model.setClipboardEnabled(enable)
                        val message = when {
                            enable && !model.clipboardRequested -> model.clipboardError ?: "Clipboard sharing couldn’t turn on"
                            enable -> "Clipboard sharing on"
                            else -> "Clipboard sharing off"
                        }
                        showDashboardMessage(message)
                    },
                    toggleNotifications = {
                        val enable = !model.notificationsRequested
                        model.setNotificationsEnabled(enable)
                        showDashboardMessage(when {
                            !enable -> "Notification mirroring off"
                            !model.notificationAccess -> "Allow notification access under Device"
                            else -> "Notification mirroring on"
                        })
                    },
                    openMessages = { page = HomePage.Messages },
                    openTransfers = { page = HomePage.Transfers }
                )
            }
        }
    }

    if (showAppearanceOptions) AppearanceOptionsDialog(
        darkTheme = model.darkTheme,
        onDarkThemeChange = model::setDarkThemeEnabled,
        onAddClipboardTile = {
            showAppearanceOptions = false
            context.getSystemService(StatusBarManager::class.java).requestAddTileService(
                ComponentName(context, ClipboardTileService::class.java),
                context.getString(R.string.clipboard_tile_label),
                Icon.createWithResource(context, R.drawable.ic_clipboard_tile),
                context.mainExecutor
            ) { result ->
                if (result == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ALREADY_ADDED) {
                    showDashboardMessage("Clipboard is already in Quick Settings")
                }
            }
        },
        onDismiss = { showAppearanceOptions = false }
    )
    if (confirmForget) AlertDialog(
        onDismissRequest = { confirmForget = false },
        shape = RoundedCornerShape(28.dp),
        containerColor = MaterialTheme.colorScheme.surface,
        title = { Text("Forget this Mac?", fontWeight = FontWeight.SemiBold) },
        text = { Text("You’ll need to pair again before sharing files or clipboard text.") },
        confirmButton = {
            TextButton(onClick = { confirmForget = false; model.forget() }) {
                Text("Forget Mac", color = MaterialTheme.colorScheme.error, fontWeight = FontWeight.SemiBold)
            }
        },
        dismissButton = { TextButton(onClick = { confirmForget = false }) { Text("Cancel") } }
    )
    model.pendingSmsDraft?.let { draft ->
        AlertDialog(
            onDismissRequest = model::dismissSmsDraft,
            shape = RoundedCornerShape(28.dp),
            containerColor = MaterialTheme.colorScheme.surface,
            title = { Text("Review SMS from your Mac", fontWeight = FontWeight.SemiBold) },
            text = { Text("To: ${draft.address}\n\n${draft.body}") },
            confirmButton = {
                TextButton(onClick = {
                    model.dismissSmsDraft()
                    runCatching { context.startActivity(draft.intent()) }
                        .onFailure { showDashboardMessage("Couldn’t open your SMS app") }
                }) { Text("Open Messages", fontWeight = FontWeight.SemiBold) }
            },
            dismissButton = { TextButton(onClick = model::dismissSmsDraft) { Text("Cancel") } }
        )
    }
    if (model.sharedFile != null) ShareFileDialog(model)
}

private enum class HomePage { Home, Device, Messages, Transfers }

@Composable
private fun ConnectedHome(
    model: PhoneModel,
    scrollState: ScrollState,
    chooseFile: () -> Unit,
    openAppearanceOptions: () -> Unit,
    openDeviceDetails: () -> Unit,
    toggleClipboard: () -> Unit,
    toggleNotifications: () -> Unit,
    openMessages: () -> Unit,
    openTransfers: () -> Unit
) {
    val macName = model.macName ?: "Your Mac"
    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(scrollState)
            .padding(horizontal = 18.dp, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp)
    ) {
        DashboardHeader(
            status = if (model.connected) "Connected" else "Reconnecting",
            connected = model.connected,
            openAppearance = openAppearanceOptions
        ) {
            DashboardConnection(macName, model.connected, model.status, openDeviceDetails)
            if (model.updates.confirmation != null) UpdateStatus(model.updates)
            DashboardControls(
                clipboardEnabled = model.clipboardRequested,
                toggleClipboard = toggleClipboard,
                notificationsEnabled = model.notificationsRequested,
                toggleNotifications = toggleNotifications
            )
            model.clipboardError?.let {
                Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
            }
            if (model.clipboardRequested) {
                Surface(
                    shape = RoundedCornerShape(18.dp),
                    color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.6f)
                ) {
                    Column(
                        Modifier.fillMaxWidth().padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Text(
                                "Clipboard actions",
                                style = MaterialTheme.typography.labelLarge,
                                fontWeight = FontWeight.SemiBold
                            )
                            FilledTonalButton(
                                onClick = model::sendClipboard,
                                enabled = model.connected && !model.sendingClipboard,
                                shape = CircleShape,
                                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp)
                            ) {
                                Text("Send to Mac", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                            }
                        }
                        model.clipboardSendStatus?.let {
                            Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f).padding(end = 8.dp)) {
                                Text("Auto-send to Mac", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                                Text(
                                    "Send new text copies when Continuity is open.",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            Switch(
                                checked = model.autoSendClipboard,
                                onCheckedChange = model::setAutoSendClipboardEnabled,
                                modifier = Modifier.semantics { contentDescription = "Auto-send clipboard to Mac" }
                            )
                        }
                    }
                }
            }
        }

        GoogleSectionLabel("Screen & Workspace")

        WirelessScreenCard(model.connected)

        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            DashboardPageLink("Messages", "Chat with your Mac", DashboardIcon.Message, openMessages)
            DashboardPageLink("Transfers", "Progress and history", DashboardIcon.Send, openTransfers)
            CompactTransferBar(model, openTransfers)
        }

        DashboardSendFile(
            enabled = model.connected && model.filesAvailable && !model.sendingFile,
            send = chooseFile
        )
    }
}

@Composable
private fun MessagesScreen(model: PhoneModel, onBack: () -> Unit) {
    val draftIsValid = Wire.Message("text", text = model.draft).valid()
    val messages = model.chatMessages
    val scroll = rememberLazyListState(initialFirstVisibleItemIndex = messages.lastIndex.coerceAtLeast(0))
    LaunchedEffect(messages.lastOrNull()?.id) {
        val lastMessage = messages.lastOrNull() ?: return@LaunchedEffect
        val lastVisible = scroll.layoutInfo.visibleItemsInfo.lastOrNull()?.index
        if (lastMessage.outgoing || lastVisible == null || lastVisible >= messages.lastIndex - 1) {
            scroll.scrollToItem(messages.lastIndex)
        }
    }
    Column(Modifier.fillMaxSize().imePadding()) {
        SectionHeader(
            title = "Messages",
            onBack = onBack,
            trailing = {
                GoogleStatusPill(
                    text = if (model.connected) "Online" else "Offline",
                    tone = if (model.connected) GoogleTone.Connected else GoogleTone.Neutral
                )
            }
        )
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 16.dp)) {
            val bubbleWidth = maxWidth * 0.82f
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                state = scroll,
                verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.Bottom),
                contentPadding = PaddingValues(vertical = 8.dp)
            ) {
                if (messages.isEmpty()) {
                    item {
                        Box(
                            Modifier.fillMaxWidth().padding(vertical = 24.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                "No messages yet",
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.bodyMedium
                            )
                        }
                    }
                }
                items(messages, key = { it.id }) { message -> ChatBubble(message, bubbleWidth) }
            }
        }
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(
                    value = model.draft,
                    onValueChange = { model.draft = it },
                    placeholder = { Text("Message to your Mac") },
                    modifier = Modifier.weight(1f).semantics { contentDescription = "Message to your Mac" },
                    shape = RoundedCornerShape(26.dp),
                    maxLines = 3,
                    isError = model.draft.isNotEmpty() && !draftIsValid,
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedContainerColor = MaterialTheme.colorScheme.surface,
                        unfocusedContainerColor = MaterialTheme.colorScheme.surface,
                        unfocusedBorderColor = MaterialTheme.colorScheme.outlineVariant
                    )
                )
                Button(
                    onClick = model::send,
                    enabled = model.connected && model.draft.isNotBlank() && draftIsValid,
                    modifier = Modifier.size(50.dp).semantics { contentDescription = "Send message" },
                    shape = CircleShape,
                    contentPadding = PaddingValues(0.dp)
                ) {
                    DashboardSymbol(
                        DashboardIcon.ArrowUp,
                        if (model.connected && model.draft.isNotBlank() && draftIsValid) {
                            MaterialTheme.colorScheme.onPrimary
                        } else {
                            MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.55f)
                        },
                        Modifier.size(20.dp)
                    )
                }
            }
            val status = when {
                model.draft.isNotEmpty() && !draftIsValid -> "Message is too long."
                !model.connected -> "Waiting for your Mac to reconnect."
                else -> null
            }
            if (status != null) {
                Text(
                    status,
                    modifier = Modifier.padding(start = 12.dp, top = 4.dp),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

@Composable
private fun ChatBubble(message: ChatMessage, maxWidth: Dp) {
    val alignment = if (message.outgoing) Alignment.End else Alignment.Start
    val colors = MaterialTheme.colorScheme
    val time = DateUtils.formatDateTime(
        LocalContext.current,
        message.time,
        DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_ABBREV_MONTH
    )
    val bubbleShape = if (message.outgoing) {
        RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp, bottomStart = 20.dp, bottomEnd = 6.dp)
    } else {
        RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp, bottomStart = 6.dp, bottomEnd = 20.dp)
    }
    Column(Modifier.fillMaxWidth(), horizontalAlignment = alignment) {
        Surface(
            modifier = Modifier.widthIn(max = maxWidth),
            shape = bubbleShape,
            color = if (message.outgoing) colors.primary else colors.surfaceVariant
        ) {
            Box(Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
                SelectionContainer {
                    Text(
                        message.text,
                        color = if (message.outgoing) colors.onPrimary else colors.onSurface,
                        style = MaterialTheme.typography.bodyMedium
                    )
                }
            }
        }
        Text(
            "${if (message.outgoing) "You" else "Mac"} · $time",
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 3.dp),
            style = MaterialTheme.typography.labelSmall,
            color = colors.onSurfaceVariant
        )
    }
}

@Composable
private fun SectionHeader(
    title: String,
    onBack: () -> Unit,
    trailing: @Composable () -> Unit = {}
) {
    val colors = MaterialTheme.colorScheme
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        IconButton(
            onClick = onBack,
            modifier = Modifier.size(44.dp).semantics { contentDescription = "Back" }
        ) {
            Box(
                Modifier.size(36.dp).background(colors.surfaceVariant, CircleShape),
                contentAlignment = Alignment.Center
            ) {
                DashboardSymbol(DashboardIcon.ArrowBack, colors.onSurface, Modifier.size(18.dp))
            }
        }
        Text(
            title,
            style = MaterialTheme.typography.titleLarge,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.weight(1f)
        )
        trailing()
    }
}

@Composable
private fun SendFilesButton(enabled: Boolean, onClick: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Button(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
        shape = CircleShape,
        colors = ButtonDefaults.buttonColors(
            containerColor = colors.primary,
            contentColor = colors.onPrimary,
            disabledContainerColor = colors.surfaceVariant,
            disabledContentColor = colors.onSurfaceVariant.copy(alpha = 0.55f)
        )
    ) {
        DashboardSymbol(
            DashboardIcon.Send,
            if (enabled) colors.onPrimary else colors.onSurfaceVariant.copy(alpha = 0.55f),
            Modifier.size(19.dp)
        )
        Spacer(Modifier.width(10.dp))
        Text("Send files", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
    }
}

@Composable
private fun CompactTransferBar(model: PhoneModel, openTransfers: () -> Unit) {
    val sending = model.sendProgress
    val progress = sending ?: model.receiveProgress
    val label = when {
        progress == null -> "No transfer in progress"
        progress.finishing -> "Finishing transfer…"
        sending != null -> "Sending file"
        else -> "Receiving file"
    }
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .clickable(onClick = openTransfers),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f)
    ) {
        Column(Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text(label, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (progress?.finishing == false) progress.fraction?.let {
                    Text("${(it * 100).toInt()}%", style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold)
                }
            }
            Spacer(Modifier.height(6.dp))
            TransferProgressBar(progress, label, height = 6.dp)
        }
    }
}

@Composable
private fun TransfersScreen(model: PhoneModel, chooseFile: () -> Unit, onBack: () -> Unit) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        SectionHeader("Transfers", onBack)
        Column(
            Modifier.padding(horizontal = 18.dp).padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            SendFilesButton(model.connected && model.filesAvailable && !model.sendingFile, chooseFile)
            if (!model.transfers.enabled) TransferAlertSettings(model.transfers)
            TransferDetails(model)
            UpdateStatus(model.updates)
            LatestActivity(model)
        }
    }
}

@Composable
private fun TransferDetails(model: PhoneModel) {
    val sending = model.sendProgress
    val receiving = model.receiveProgress
    if (sending != null) GoogleCard(prominent = true) {
        ActiveTransfer("Sending file", sending, model.fileStatus, model.canCancelFile, model::cancelFile)
    }
    if (receiving != null) GoogleCard(prominent = true) {
        ActiveTransfer("Receiving file", receiving, null, false, {})
    }
    if (sending == null && receiving == null) GoogleCard {
        InactiveTransfer(
            availability = when (model.fileLimit) {
                Wire.fileLimit -> "Ready for files of any size."
                Wire.legacyFileLimit -> "Update the Mac app to send files over 16 MiB."
                else -> "Waiting for your Mac to enable file transfer."
            },
            showUpdateWarning = model.connected && !model.filesAvailable,
            status = model.fileStatus
        )
    }
    if (sending == null && receiving != null) model.fileStatus?.let {
        Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
    }
    model.receiveFileError?.let {
        Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
    }
}

@Composable
private fun InactiveTransfer(availability: String, showUpdateWarning: Boolean, status: String?) {
    Text("No transfer in progress", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
    Spacer(Modifier.height(12.dp))
    TransferProgressBar(null, "No transfer in progress", height = 8.dp)
    Text(
        availability,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        style = MaterialTheme.typography.bodySmall,
        modifier = Modifier.padding(top = 10.dp)
    )
    if (showUpdateWarning) {
        Text(
            "Update the Mac app to send files.",
            color = MaterialTheme.colorScheme.error,
            style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.padding(top = 8.dp)
        )
    }
    status?.let {
        Text(
            it,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.padding(top = 8.dp)
        )
    }
}

@Composable
private fun ActiveTransfer(
    title: String,
    progress: PhoneConnection.Progress,
    status: String?,
    canCancel: Boolean,
    cancel: () -> Unit
) {
    val total = progress.total
    val context = LocalContext.current
    Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
    progress.name?.let {
        Text(it, modifier = Modifier.padding(top = 4.dp), maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
    Spacer(Modifier.height(6.dp))
    Text(
        if (total != null) {
            "${Formatter.formatShortFileSize(context, progress.bytes)} of ${Formatter.formatShortFileSize(context, total)}"
        } else {
            Formatter.formatShortFileSize(context, progress.bytes)
        },
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        style = MaterialTheme.typography.bodySmall
    )
    Spacer(Modifier.height(12.dp))
    TransferProgressBar(progress, title, height = 8.dp)
    if (!progress.finishing) {
        var now by remember { mutableStateOf(SystemClock.elapsedRealtime()) }
        LaunchedEffect(Unit) {
            while (true) {
                delay(1_000)
                now = SystemClock.elapsedRealtime()
            }
        }
        val waiting = progress.updatedAtMs > 0 && now - progress.updatedAtMs >= 2_500
        val rate = progress.bytesPerSecond?.takeIf { it > 0 && !waiting }
        val speed = rate?.let { "${Formatter.formatShortFileSize(context, it.toLong())}/s" }
            ?: if (waiting) "Waiting for data…" else "Measuring speed…"
        val time = progress.estimatedSeconds?.takeUnless { waiting }?.let { DateUtils.formatElapsedTime(it) }
        Text(
            if (time == null) speed else "$speed  ·  About $time remaining",
            modifier = Modifier.padding(top = 10.dp),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
    status?.let {
        Text(
            it,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.padding(top = 8.dp)
        )
    }
    if (canCancel) {
        FilledTonalButton(
            onClick = cancel,
            modifier = Modifier.padding(top = 10.dp),
            shape = CircleShape,
            colors = ButtonDefaults.filledTonalButtonColors(
                containerColor = MaterialTheme.colorScheme.errorContainer,
                contentColor = MaterialTheme.colorScheme.error
            )
        ) {
            Text("Cancel transfer", fontWeight = FontWeight.SemiBold)
        }
    }
}

@Composable
private fun TransferProgressBar(progress: PhoneConnection.Progress?, label: String, height: Dp) {
    val bar = Modifier.fillMaxWidth().height(height).clip(CircleShape).semantics { contentDescription = label }
    val colors = MaterialTheme.colorScheme
    val track = colors.surfaceVariant
    val fraction = progress?.fraction
    if (progress == null || (fraction != null && !progress.finishing)) {
        LinearProgressIndicator(
            progress = { fraction ?: 0f },
            modifier = bar,
            color = colors.primary,
            trackColor = track,
            strokeCap = StrokeCap.Round
        )
    } else {
        LinearProgressIndicator(
            modifier = bar,
            color = colors.primary,
            trackColor = track,
            strokeCap = StrokeCap.Round
        )
    }
}

@Composable
private fun LatestActivity(model: PhoneModel) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var openingFile by remember { mutableStateOf(false) }
    var now by remember { mutableStateOf(System.currentTimeMillis()) }
    LaunchedEffect(model.recentTransfers) {
        while (true) {
            now = System.currentTimeMillis()
            val next = model.recentTransfers.map { it.completedAt + DateUtils.HOUR_IN_MILLIS }
                .filter { it > now }.minOrNull()
            delay(minOf(DateUtils.MINUTE_IN_MILLIS, next?.minus(now) ?: DateUtils.MINUTE_IN_MILLIS))
        }
    }
    val (recent, older) = model.recentTransfers.partition { it.completedAt > now - DateUtils.HOUR_IN_MILLIS }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        GoogleSectionLabel("Recent transfers")
        if (model.recentTransfers.isEmpty()) {
            GoogleCard {
                Text("No completed transfers yet", fontWeight = FontWeight.SemiBold)
                Text(
                    "Files you send or receive will appear here.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.padding(top = 4.dp)
                )
            }
        }
        for ((title, transfers) in listOf("Last hour" to recent, "Older" to older)) {
            if (transfers.isEmpty()) continue
            GoogleCard {
                Text(title, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.padding(bottom = 8.dp))

                transfers.forEachIndexed { index, transfer ->
                    if (index > 0) HorizontalDivider(modifier = Modifier.padding(vertical = 10.dp), color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f))
                    RecentTransferRow(transfer, now, enabled = !openingFile) {
                        if (!openingFile) {
                            openingFile = true
                            scope.launch {
                                try {
                                    openTransferFile(context, transfer)?.let { message ->
                                        Toast.makeText(context, message, Toast.LENGTH_SHORT).show()
                                    }
                                } finally {
                                    openingFile = false
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun RecentTransferRow(transfer: TransferRecord, now: Long, enabled: Boolean, onOpen: () -> Unit) {
    val relativeTime = DateUtils.getRelativeTimeSpanString(
        transfer.completedAt, now, DateUtils.MINUTE_IN_MILLIS
    )
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .clickable(enabled = enabled, onClickLabel = "Open file", role = Role.Button, onClick = onOpen),
        verticalAlignment = Alignment.CenterVertically
    ) {
        GoogleIconBadge(
            icon = if (transfer.sent) DashboardIcon.ArrowUp else DashboardIcon.ArrowDown,
            tone = if (transfer.sent) GoogleTone.Primary else GoogleTone.Connected,
            size = 40.dp,
            iconSize = 18.dp
        )
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(transfer.name, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                "${if (transfer.sent) "Sent to your Mac" else "Received from your Mac"} · $relativeTime",
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodySmall
            )
        }
        Spacer(Modifier.width(8.dp))
        DashboardSymbol(DashboardIcon.Chevron, MaterialTheme.colorScheme.onSurfaceVariant, Modifier.size(18.dp))
    }
}

@Composable
private fun PairingHome(model: PhoneModel, openAppearance: () -> Unit) {
    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp)
    ) {
        DashboardHeader(model.status, connected = false, openAppearance = openAppearance) {
            Text(
                "Pair once over local Wi-Fi to share files, clipboard, notifications, SMS, photos, and screen mirroring.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }

        GoogleCard(cornerRadius = 26.dp) {
            Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    GoogleIconBadge(icon = DashboardIcon.QrCode, tone = GoogleTone.Primary, size = 44.dp, iconSize = 21.dp)
                    Column {
                        Text("Connect your Mac", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                        Text("Local network pairing", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                Text(
                    "Open Continuity on your Mac, create a pairing code, then scan or paste it below.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodyMedium
                )
                ScannerButton(model::pair)
                OutlinedTextField(
                    value = model.pairingCode,
                    onValueChange = { model.pairingCode = it },
                    modifier = Modifier.fillMaxWidth(),
                    label = { Text("Pairing code") },
                    visualTransformation = PasswordVisualTransformation(),
                    singleLine = true,
                    shape = RoundedCornerShape(16.dp)
                )
                Button(
                    onClick = { model.pair(model.pairingCode) },
                    enabled = model.pairingCode.isNotBlank(),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                    shape = CircleShape
                ) {
                    Text("Pair with code", fontWeight = FontWeight.SemiBold)
                }
                if (model.pairing) {
                    TextButton(onClick = model::forget) {
                        Text("Cancel pairing")
                    }
                }
            }
        }
    }
}

@Composable
private fun DeviceDetailsScreen(
    model: PhoneModel,
    onBack: () -> Unit,
    onReconnect: () -> Unit,
    onForget: () -> Unit
) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        SectionHeader("Device details", onBack)
        Column(
            modifier = Modifier.padding(horizontal = 18.dp).padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            GoogleCard(cornerRadius = 24.dp) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    MacDeviceArtwork(Modifier.size(width = 56.dp, height = 44.dp).clip(RoundedCornerShape(10.dp)))
                    Spacer(Modifier.width(14.dp))
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            model.macName ?: "Your Mac",
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.SemiBold
                        )
                        GoogleStatusPill(
                            text = if (model.connected) "Connected" else "Waiting to reconnect",
                            tone = if (model.connected) GoogleTone.Connected else GoogleTone.Warning
                        )
                    }
                }
            }

            GoogleSectionLabel("Features & Permissions", Modifier.padding(top = 6.dp))

            SelfUpdateCard(model.updates)
            TransferAlertSettings(model.transfers)
            NotificationMirrorCard(model)
            ContactsAccessCard()
            WirelessFilesAccessCard()
            WirelessPhotosAccessCard()
            SmsAccessCard()
            GoogleCard {
                val context = LocalContext.current
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    GoogleIconBadge(icon = DashboardIcon.Moon, tone = GoogleTone.Primary, size = 38.dp, iconSize = 18.dp)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text("Do Not Disturb", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        Text(
                            "Allow your paired Mac to control Do Not Disturb over Wi-Fi.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
                Spacer(Modifier.height(10.dp))
                FilledTonalButton(
                    onClick = { context.startActivity(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS)) },
                    shape = CircleShape
                ) {
                    Text("Open Do Not Disturb access", fontWeight = FontWeight.SemiBold)
                }
            }

            GoogleSectionLabel("Network & Trust", Modifier.padding(top = 6.dp))

            GoogleCard {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    GoogleIconBadge(icon = DashboardIcon.Wifi, tone = GoogleTone.Primary, size = 38.dp, iconSize = 18.dp)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text("Connection", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        Text(
                            if (model.connected) "Automatic discovery is active on this local network."
                            else "Continuity is looking for your Mac on this local network.",
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            style = MaterialTheme.typography.bodySmall
                        )
                    }
                }
                OutlinedTextField(
                    value = model.manualMacAddress,
                    onValueChange = { model.manualMacAddress = it },
                    modifier = Modifier.fillMaxWidth().padding(top = 14.dp),
                    label = { Text("Manual Mac address") },
                    placeholder = { Text("192.168.1.2/50000") },
                    supportingText = { Text("Use this only if automatic discovery cannot find your Mac.") },
                    singleLine = true,
                    shape = RoundedCornerShape(16.dp)
                )
                Button(
                    onClick = onReconnect,
                    modifier = Modifier.padding(top = 10.dp).heightIn(min = 46.dp),
                    shape = CircleShape
                ) {
                    Text("Reconnect", fontWeight = FontWeight.SemiBold)
                }
            }

            GoogleCard {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    GoogleIconBadge(icon = DashboardIcon.Shield, tone = GoogleTone.Connected, size = 38.dp, iconSize = 18.dp)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text("Privacy", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        Text(
                            "Only this paired Mac can connect to Continuity on your phone.",
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            style = MaterialTheme.typography.bodySmall
                        )
                    }
                }
            }

            FilledTonalButton(
                onClick = onForget,
                modifier = Modifier.fillMaxWidth().padding(top = 6.dp).heightIn(min = 48.dp),
                shape = CircleShape,
                colors = ButtonDefaults.filledTonalButtonColors(
                    containerColor = MaterialTheme.colorScheme.errorContainer,
                    contentColor = MaterialTheme.colorScheme.error
                )
            ) {
                Text("Forget this Mac", fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

@Composable
private fun SmsAccessCard() = GoogleCard {
    val context = LocalContext.current
    var granted by remember { mutableStateOf(hasSmsAccess(context)) }
    var denied by remember { mutableStateOf(false) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        granted = it
        denied = !it
    }
    var canSend by remember { mutableStateOf(canSendDirectSms(context)) }
    var sendDenied by remember { mutableStateOf(false) }
    val sendPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        setDirectSmsEnabled(context, it)
        canSend = it
        sendDenied = !it
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        GoogleIconBadge(icon = DashboardIcon.Sms, tone = GoogleTone.Primary, size = 38.dp, iconSize = 18.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("SMS on Mac", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(
                if (granted) "Your paired Mac can load recent SMS."
                else "Allow SMS access to view recent texts on your paired Mac.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
    Spacer(Modifier.height(10.dp))
    if (!granted) {
        FilledTonalButton(onClick = { permission.launch(Manifest.permission.READ_SMS) }, shape = CircleShape) {
            Text("Allow SMS access", fontWeight = FontWeight.SemiBold)
        }
    }
    if (denied) {
        Text(
            "SMS access is off. Check Continuity’s app permissions.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
    if (canSend) {
        Text(
            "Your paired Mac can send SMS using this phone’s default SMS SIM.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Spacer(Modifier.height(6.dp))
        OutlinedButton(onClick = { setDirectSmsEnabled(context, false); canSend = false }, shape = CircleShape) {
            Text("Turn off Mac SMS sending")
        }
    } else {
        FilledTonalButton(onClick = { sendPermission.launch(Manifest.permission.SEND_SMS) }, shape = CircleShape) {
            Text("Allow sending SMS from Mac", fontWeight = FontWeight.SemiBold)
        }
        if (sendDenied) {
            Text(
                "Mac sending is off. Check Continuity’s app permissions.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}

@Composable
private fun WirelessScreenCard(connected: Boolean) = GoogleCard {
    val context = LocalContext.current
    var linkId by remember { mutableStateOf<String?>(null) }
    var unavailable by remember { mutableStateOf(false) }
    var sharing by remember { mutableStateOf(MirrorLink.current.get()?.sharing == true) }
    var controlsReady by remember { mutableStateOf(MirrorAccessService.instance != null) }
    LaunchedEffect(connected) {
        while (true) {
            sharing = MirrorLink.current.get()?.sharing == true
            controlsReady = MirrorAccessService.instance != null
            delay(500)
        }
    }
    val consent = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val data = result.data
        if (result.resultCode == android.app.Activity.RESULT_OK && data != null && linkId == MirrorLink.current.get()?.id) {
            context.startForegroundService(
                Intent(context, ScreenMirrorService::class.java)
                    .putExtra("link", linkId)
                    .putExtra("grant", data)
            )
            sharing = true
        }
        linkId = null
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        GoogleIconBadge(
            icon = DashboardIcon.ScreenShare,
            tone = if (sharing) GoogleTone.Connected else GoogleTone.Primary,
            size = 40.dp,
            iconSize = 19.dp
        )
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Screen Share", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                if (sharing) {
                    GoogleStatusPill("Live", GoogleTone.Connected)
                }
            }
            Text(
                if (sharing) {
                    if (controlsReady) "Mirroring to your Mac with remote control enabled."
                    else "Mirroring to your Mac. Tap Screen controls to allow touch/keys from Mac."
                } else {
                    if (controlsReady) "Mirror and control your phone screen from your Mac over Wi-Fi."
                    else "Mirror over Wi-Fi. Enable Screen controls in Accessibility to control from Mac."
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
    Spacer(Modifier.height(12.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        if (sharing) {
            FilledTonalButton(
                shape = CircleShape,
                colors = ButtonDefaults.filledTonalButtonColors(
                    containerColor = MaterialTheme.colorScheme.errorContainer,
                    contentColor = MaterialTheme.colorScheme.error
                ),
                onClick = {
                    MirrorLink.current.get()?.stop()
                    sharing = false
                }
            ) {
                Text("Stop sharing", fontWeight = FontWeight.SemiBold)
            }
        } else {
            Button(
                enabled = connected,
                shape = CircleShape,
                onClick = {
                    val link = MirrorLink.current.get()
                    unavailable = link == null
                    if (link != null && !link.sharing) {
                        linkId = link.id
                        val manager = context.getSystemService(android.media.projection.MediaProjectionManager::class.java)
                        consent.launch(
                            manager.createScreenCaptureIntent(
                                android.media.projection.MediaProjectionConfig.createConfigForDefaultDisplay()
                            )
                        )
                    }
                }
            ) {
                Text("Share screen", fontWeight = FontWeight.SemiBold)
            }
        }
        if (controlsReady) {
            GoogleStatusPill("Controls ready", GoogleTone.Connected)
        } else {
            OutlinedButton(
                shape = CircleShape,
                onClick = { context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
            ) {
                Text("Enable controls")
            }
        }
    }
    if (unavailable) {
        Text(
            "Open the latest Continuity build on your Mac and reconnect.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 6.dp)
        )
    }
}

@Composable
private fun UpdateStatus(updates: SelfUpdate) {
    val context = LocalContext.current
    updates.status?.let { Text(it, style = MaterialTheme.typography.bodyMedium) }
    updates.confirmation?.let { confirmation ->
        FilledTonalButton(onClick = {
            runCatching { context.startActivity(confirmation) }.onFailure {
                Toast.makeText(context, "Open the update in Transfers to continue.", Toast.LENGTH_LONG).show()
            }
        }) { Text("Review update") }
    }
}

@Composable
private fun SelfUpdateCard(updates: SelfUpdate) = GoogleCard {
    val context = LocalContext.current
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        updates.configure(true)
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("Automatic updates", style = MaterialTheme.typography.titleMedium,
            fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
        Switch(checked = updates.enabled && updates.allowed, onCheckedChange = { enable ->
            if (enable && !updates.allowed) {
                runCatching {
                    permission.launch(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:" + context.packageName)))
                }.onFailure {
                    Toast.makeText(context, "Open Install unknown apps in Android Settings.", Toast.LENGTH_LONG).show()
                }
            } else updates.configure(enable)
        })
    }
    Text("Install newer Continuity builds sent by your paired Mac with the same signing key. Other APKs stay manual.",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    UpdateStatus(updates)
}

@Composable
private fun WirelessFilesAccessCard() = GoogleCard {
    val context = LocalContext.current
    var enabled by remember { mutableStateOf(filesEnabled(context)) }
    val settings = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        enabled = android.os.Environment.isExternalStorageManager()
        enableFiles(context, enabled)
    }
    Text("Wireless Files", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
    Text(
        "Your paired Mac can browse and copy shared files without asking again, even while the phone is locked. " +
            "Android requires All files access. Continuity only reads files on request.",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(vertical = 8.dp)
    )
    FilledTonalButton(onClick = {
        if (enabled || android.os.Environment.isExternalStorageManager()) {
            enabled = !enabled
            enableFiles(context, enabled)
        } else {
            settings.launch(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                Uri.parse("package:" + context.packageName)))
        }
    }) {
        Text(if (enabled) "Turn off wireless files" else "Allow wireless files")
    }
}

@Composable
private fun WirelessPhotosAccessCard() = GoogleCard {
    val context = LocalContext.current
    var allowed by remember { mutableStateOf(canBrowsePhotos(context)) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        allowed = canBrowsePhotos(context)
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        GoogleIconBadge(icon = DashboardIcon.PhotoLibrary, tone = GoogleTone.Primary, size = 38.dp, iconSize = 18.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("Wireless Photos", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(
                "Let your paired Mac browse the photos and videos you allow. Originals are sent only when you ask to save them.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
    Spacer(Modifier.height(10.dp))
    FilledTonalButton(
        shape = CircleShape,
        onClick = {
            permission.launch(
                arrayOf(
                    Manifest.permission.READ_MEDIA_IMAGES,
                    Manifest.permission.READ_MEDIA_VIDEO,
                    Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED
                )
            )
        }
    ) {
        Text(if (allowed) "Manage photo access" else "Allow photo access", fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun ContactsAccessCard() = GoogleCard {
    val context = LocalContext.current
    var granted by remember { mutableStateOf(canReadPhoneContacts(context)) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        granted = it
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        GoogleIconBadge(icon = DashboardIcon.Contacts, tone = GoogleTone.Primary, size = 38.dp, iconSize = 18.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("Contacts", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(
                "Keep a local copy of contact names, numbers, and emails on your paired Mac.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
    if (!granted) {
        Spacer(Modifier.height(10.dp))
        FilledTonalButton(
            shape = CircleShape,
            onClick = { permission.launch(Manifest.permission.READ_CONTACTS) }
        ) {
            Text("Allow Contacts access", fontWeight = FontWeight.SemiBold)
        }
    }
}

@Composable
private fun TransferAlertSettings(alerts: TransferNotifications) = GoogleCard {
    val context = LocalContext.current
    Text("Transfer notifications", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
    Text(
        if (alerts.enabled) "Progress and completed transfers appear in your notification shade."
        else "Allow notifications to see file progress and know when transfers finish.",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(vertical = 8.dp)
    )
    FilledTonalButton(onClick = {
        context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
    }) {
        Text(if (alerts.enabled) "Manage notifications" else "Enable notifications")
    }
}

@Composable
private fun NotificationMirrorCard(model: PhoneModel) = GoogleCard {
    val context = LocalContext.current
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        GoogleIconBadge(icon = DashboardIcon.Bell, tone = GoogleTone.Primary, size = 38.dp, iconSize = 18.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("Mirror notifications", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(
                "Show new phone alerts in Continuity on your paired Mac.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        Switch(
            checked = model.notificationsRequested,
            onCheckedChange = model::setNotificationsEnabled,
            modifier = Modifier.semantics { contentDescription = "Mirror notifications" }
        )
    }
    if (model.notificationsRequested) {
        val label = "Show notification content when phone is locked"
        Row(
            modifier = Modifier.padding(top = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Column(Modifier.weight(1f)) {
                Text(label, style = MaterialTheme.typography.titleSmall)
                Text(
                    "Private messages may appear on your paired Mac. Secret notifications stay hidden.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Switch(
                checked = model.showLockedPreviews,
                onCheckedChange = model::updateLockedPreviews,
                modifier = Modifier.semantics { contentDescription = label }
            )
        }
    }
    if (model.notificationsRequested && !model.notificationAccess) {
        Spacer(Modifier.height(10.dp))
        FilledTonalButton(
            shape = CircleShape,
            onClick = { context.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) }
        ) {
            Text("Open notification access settings", fontWeight = FontWeight.SemiBold)
        }
    } else if (model.notificationsRequested && !model.canMirrorNotifications) {
        Text(
            when {
                !model.connected -> "Waiting for your Mac to reconnect."
                !model.notificationsSupported -> "Update Continuity on your Mac to see notifications."
                else -> "Waiting for Android notification access to start."
            },
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 8.dp)
        )
    }
}

@Composable
private fun AppearanceOptionsDialog(
    darkTheme: Boolean,
    onDarkThemeChange: (Boolean) -> Unit,
    onAddClipboardTile: () -> Unit,
    onDismiss: () -> Unit
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        shape = RoundedCornerShape(28.dp),
        containerColor = MaterialTheme.colorScheme.surface,
        title = { Text("Appearance", fontWeight = FontWeight.SemiBold) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("Dark mode", fontWeight = FontWeight.SemiBold)
                        Text(
                            "Use the dark Google Material theme",
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            style = MaterialTheme.typography.bodySmall
                        )
                    }
                    Switch(checked = darkTheme, onCheckedChange = onDarkThemeChange)
                }
                FilledTonalButton(onClick = onAddClipboardTile, shape = CircleShape) {
                    Text("Add Clipboard to Quick Settings", fontWeight = FontWeight.SemiBold)
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text("Done", fontWeight = FontWeight.SemiBold)
            }
        }
    )
}

@Composable
private fun ShareFileDialog(model: PhoneModel) {
    val ready = model.filesAvailable && !model.sendingFile
    AlertDialog(
        onDismissRequest = model::dismissSharedFile,
        shape = RoundedCornerShape(28.dp),
        containerColor = MaterialTheme.colorScheme.surface,
        title = { Text("Send shared file to your Mac?", fontWeight = FontWeight.SemiBold) },
        text = {
            Text(
                when {
                    model.sendingFile -> "Wait for the current transfer to finish."
                    !model.connected -> "Waiting for your Mac to connect."
                    !model.filesAvailable -> "Update Continuity on the Mac to send files."
                    else -> "Your Mac will save the file in Downloads / Continuity."
                }
            )
        },
        confirmButton = {
            TextButton(onClick = model::sendSharedFile, enabled = ready) {
                Text("Send to Mac", fontWeight = FontWeight.SemiBold)
            }
        },
        dismissButton = {
            TextButton(onClick = model::dismissSharedFile) {
                Text("Cancel")
            }
        }
    )
}

@Composable
internal fun MacDeviceArtwork(modifier: Modifier = Modifier.size(width = 54.dp, height = 42.dp)) {
    Image(
        painter = painterResource(R.drawable.mac_device_artwork),
        contentDescription = null,
        modifier = modifier.clipToBounds().scale(1.6f),
        contentScale = ContentScale.Crop
    )
}
