package local.continuity

import android.Manifest
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.text.format.DateUtils
import android.text.format.Formatter
import android.app.Activity
import android.view.View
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
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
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
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

private val ContinuityBlue = Color(0xFF2D7FF9)
private val ContinuityViolet = Color(0xFF2D7FF9)
private val ContinuityInk = Color(0xFF202329)
private val ContinuityMuted = Color(0xFF637080)
private val ContinuityCanvas = Color(0xFFF4F6F8)
private val DarkCanvas = Color(0xFF101317)
private val DarkCard = Color(0xFF1D242D)
private val ContinuitySuccess = Color(0xFF60D79A)
private val ContinuityDanger = Color(0xFFF05D64)
private val HeaderGradient = Brush.horizontalGradient(listOf(Color(0xFF161B23), Color(0xFF1C2C41)))

class MainActivity : ComponentActivity() {
    private lateinit var model: PhoneModel

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        model = (application as ContinuityApplication).phone
        if (savedInstanceState == null) handleShare(intent)
        setContent {
            ContinuitySystemBars(model.darkTheme)
            MaterialTheme(colorScheme = continuityColors(model.darkTheme)) {
                Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) { ContinuityScreen(model) }
            }
        }
    }

    override fun onStart() { super.onStart(); model.ensureClipboardService() }
    override fun onResume() { super.onResume(); model.refreshNotificationAccess() }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); handleShare(intent) }

    private fun handleShare(intent: Intent) {
        if (intent.action != Intent.ACTION_SEND) return
        val uri = runCatching {
            val clip = intent.clipData
            if (clip != null && clip.itemCount != 1) return
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java) ?: clip?.getItemAt(0)?.uri
        }.getOrNull()
        if (uri?.scheme == ContentResolver.SCHEME_CONTENT && !uri.authority.isNullOrEmpty()) model.showSharedFile(uri)
    }
}

private fun continuityColors(dark: Boolean) = if (dark) darkColorScheme(
    primary = Color(0xFF9EC5FF), onPrimary = Color(0xFF102A52), secondary = Color(0xFFB9D7FF),
    background = DarkCanvas, onBackground = Color(0xFFF7F8FA), surface = DarkCard,
    onSurface = Color(0xFFF7F8FA), surfaceVariant = Color(0xFF2A333E), onSurfaceVariant = Color(0xFFC0CAD8),
    error = Color(0xFFFFB4AB)
) else lightColorScheme(
    primary = ContinuityViolet, onPrimary = Color.White, secondary = Color(0xFF175BBE),
    background = ContinuityCanvas, onBackground = ContinuityInk, surface = Color.White,
    onSurface = ContinuityInk, surfaceVariant = Color(0xFFEFF2F6), onSurfaceVariant = ContinuityMuted,
    error = ContinuityDanger
)

@Composable
private fun ContinuitySystemBars(dark: Boolean) {
    val view = LocalView.current
    SideEffect {
        val window = (view.context as Activity).window
        val color = if (dark) android.graphics.Color.rgb(16, 19, 23) else android.graphics.Color.rgb(244, 246, 248)
        window.statusBarColor = color
        window.navigationBarColor = color
        window.decorView.systemUiVisibility = if (dark) 0 else View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
    }
}

@Composable
private fun ContinuityScreen(model: PhoneModel) {
    var confirmForget by rememberSaveable { mutableStateOf(false) }
    var showAppearanceOptions by rememberSaveable { mutableStateOf(false) }
    var page by rememberSaveable { mutableStateOf(HomePage.Home) }
    val view = LocalView.current
    val transferring = model.sendingFile || model.receiveProgress != null
    DisposableEffect(view, transferring) {
        view.keepScreenOn = transferring
        onDispose { view.keepScreenOn = false }
    }
    val chooseFile = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> if (uri != null) model.sendFile(uri) }
    val openFilePicker = { chooseFile.launch(arrayOf("*/*")) }

    if (!model.paired) {
        PairingHome(model)
    } else {
        val homeScroll = rememberScrollState()
        BackHandler(enabled = page != HomePage.Home) { page = HomePage.Home }
        AnimatedContent(
            targetState = page,
            modifier = Modifier.fillMaxSize().clipToBounds(),
            transitionSpec = {
                val direction = if (targetState == HomePage.Home) -1 else 1
                slideInHorizontally(tween(300)) { width -> direction * width } togetherWith
                    slideOutHorizontally(tween(300)) { width -> -direction * width }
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
                    openMessages = { page = HomePage.Messages },
                    openTransfers = { page = HomePage.Transfers }
                )
            }
        }
    }

    if (showAppearanceOptions) AppearanceOptionsDialog(
        darkTheme = model.darkTheme,
        onDarkThemeChange = model::setDarkThemeEnabled,
        onDismiss = { showAppearanceOptions = false }
    )
    if (confirmForget) AlertDialog(
        onDismissRequest = { confirmForget = false }, title = { Text("Forget this Mac?") },
        text = { Text("You’ll need to pair again before sharing files or clipboard text.") },
        confirmButton = { TextButton(onClick = { confirmForget = false; model.forget() }) { Text("Forget Mac", color = ContinuityDanger) } },
        dismissButton = { TextButton(onClick = { confirmForget = false }) { Text("Cancel") } }
    )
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
    openMessages: () -> Unit,
    openTransfers: () -> Unit
) {
    Column(Modifier.fillMaxSize().verticalScroll(scrollState), verticalArrangement = Arrangement.spacedBy(26.dp)) {
        HomeHero(model.status, model.connected, openAppearanceOptions)
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            DeviceCard(model.macName ?: "Your Mac", model.connected, openDeviceDetails)
            ClipboardCard(model)
            TransfersEntry(model, chooseFile, openTransfers)
            CompactTransferBar(model, openTransfers)
            MessagesCard(openMessages)
        }
    }
}

@Composable
private fun MessagesCard(onClick: () -> Unit) = ContinuityCard(
    modifier = Modifier.clickable(onClick = onClick)
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        DeviceBadge("✉")
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text("Messages", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            Text("Send and receive text", color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodySmall)
        }
        Text("›", color = MaterialTheme.colorScheme.onSurfaceVariant, fontSize = 30.sp, fontWeight = FontWeight.Light)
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
        SectionHeader("Messages", onBack)
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 16.dp)) {
            val bubbleWidth = maxWidth * 0.82f
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                state = scroll,
                verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.Bottom)
            ) {
                if (messages.isEmpty()) {
                    item {
                        Text("No messages yet", color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(bottom = 8.dp))
                    }
                }
                items(messages, key = { it.id }) { message -> ChatBubble(message, bubbleWidth) }
            }
        }
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(
                    value = model.draft,
                    onValueChange = { model.draft = it },
                    placeholder = { Text("Message to your Mac") },
                    modifier = Modifier.weight(1f).semantics { contentDescription = "Message to your Mac" },
                    shape = RoundedCornerShape(24.dp),
                    maxLines = 3,
                    isError = model.draft.isNotEmpty() && !draftIsValid
                )
                Button(
                    onClick = model::send,
                    enabled = model.connected && model.draft.isNotBlank() && draftIsValid,
                    modifier = Modifier.size(48.dp).semantics { contentDescription = "Send message" },
                    shape = CircleShape,
                    contentPadding = PaddingValues(0.dp)
                ) {
                    Text("↑", fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
                }
            }
            val status = when {
                model.draft.isNotEmpty() && !draftIsValid -> "Message is too long."
                !model.connected -> "Waiting for your Mac to reconnect."
                else -> null
            }
            if (status != null) {
                Text(status, modifier = Modifier.padding(start = 8.dp, top = 4.dp),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun ChatBubble(message: ChatMessage, maxWidth: Dp) {
    val alignment = if (message.outgoing) Alignment.End else Alignment.Start
    val colors = MaterialTheme.colorScheme
    val time = DateUtils.formatDateTime(LocalContext.current, message.time,
        DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_ABBREV_MONTH)
    Column(Modifier.fillMaxWidth(), horizontalAlignment = alignment) {
        Column(
            Modifier.widthIn(max = maxWidth)
                .background(if (message.outgoing) colors.primary else colors.surface, RoundedCornerShape(16.dp))
                .padding(horizontal = 12.dp, vertical = 8.dp)
        ) {
            SelectionContainer {
                Text(message.text, color = if (message.outgoing) colors.onPrimary else colors.onSurface)
            }
        }
        Text("${if (message.outgoing) "You" else "Mac"} · $time",
            modifier = Modifier.padding(horizontal = 4.dp, vertical = 3.dp),
            style = MaterialTheme.typography.labelSmall, color = colors.onSurfaceVariant)
    }
}

@Composable
private fun SectionHeader(title: String, onBack: () -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        TextButton(onClick = onBack) { Text("‹  Back", fontSize = 16.sp) }
        Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
    }
}

@Composable
private fun HomeHero(status: String, connected: Boolean = false, openAppearance: (() -> Unit)? = null) {
    val shape = RoundedCornerShape(22.dp)
    Box(
        Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(top = 10.dp)
            .clip(shape).background(HeaderGradient)
    ) {
        Canvas(Modifier.matchParentSize()) {
            val center = Offset(size.width * 0.84f, size.height * 0.55f)
            val radius = size.width * 0.48f
            drawCircle(
                Brush.radialGradient(
                    listOf(ContinuityBlue.copy(alpha = 0.26f), Color.Transparent), center, radius
                ),
                radius = radius,
                center = center
            )
        }
        Row(
            modifier = Modifier.fillMaxWidth().heightIn(min = 136.dp).padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(Modifier.weight(1f).padding(vertical = 16.dp)) {
                Text("Continuity", color = Color.White, fontFamily = FontFamily.Cursive,
                    fontSize = 38.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(5.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (connected) {
                        Box(Modifier.size(7.dp).background(ContinuitySuccess, CircleShape))
                        Spacer(Modifier.width(7.dp))
                    }
                    Text(status, color = Color(0xFFD4DFEF), style = MaterialTheme.typography.bodyMedium)
                }
            }
            Spacer(Modifier.width(12.dp))
            HeaderDevices(Modifier.size(width = 96.dp, height = 70.dp))
        }
        if (openAppearance != null) {
            TextButton(
                onClick = openAppearance,
                modifier = Modifier.align(Alignment.TopEnd).padding(end = 8.dp)
                    .semantics { contentDescription = "Appearance" },
                colors = ButtonDefaults.textButtonColors(contentColor = Color.White)
            ) { Text("•••", fontSize = 18.sp, letterSpacing = 2.sp) }
        }
    }
}

@Composable
private fun HeaderDevices(modifier: Modifier = Modifier) {
    Canvas(modifier) {
        fun point(x: Float, y: Float) = Offset(size.width * x, size.height * y)
        val outline = Color(0xFF9EC5FF)
        val stroke = 1.5.dp.toPx()
        val corner = CornerRadius(5.dp.toPx())

        drawRoundRect(outline.copy(alpha = 0.65f), point(0.09f, 0.24f),
            Size(size.width * 0.55f, size.height * 0.45f), corner, style = Stroke(stroke))
        drawLine(outline.copy(alpha = 0.65f), point(0.04f, 0.76f), point(0.68f, 0.76f),
            strokeWidth = stroke, cap = StrokeCap.Round)
        drawRoundRect(Color(0xFF1F3855), point(0.61f, 0.46f),
            Size(size.width * 0.24f, size.height * 0.47f), corner)
        drawRoundRect(outline, point(0.61f, 0.46f),
            Size(size.width * 0.24f, size.height * 0.47f), corner, style = Stroke(stroke))
        drawLine(outline, point(0.69f, 0.84f), point(0.77f, 0.84f),
            strokeWidth = stroke, cap = StrokeCap.Round)
        drawCircle(outline, radius = 2.dp.toPx(), center = point(0.75f, 0.23f))
        drawCircle(outline.copy(alpha = 0.45f), radius = 1.5.dp.toPx(), center = point(0.87f, 0.31f))
    }
}

@Composable
private fun DeviceCard(name: String, connected: Boolean, onClick: () -> Unit) = ContinuityCard(
    modifier = Modifier.clickable(onClick = onClick)
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        MacDeviceArtwork()
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(name, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold,
                maxLines = 2, overflow = TextOverflow.Ellipsis)
            Spacer(Modifier.height(2.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(8.dp).clip(CircleShape).background(if (connected) ContinuitySuccess else MaterialTheme.colorScheme.onSurfaceVariant))
                Spacer(Modifier.width(7.dp))
                Text(if (connected) "Connected" else "Waiting to reconnect", color = if (connected) ContinuitySuccess else MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Text("›", color = MaterialTheme.colorScheme.onSurfaceVariant, fontSize = 30.sp, fontWeight = FontWeight.Light)
    }
}

@Composable
private fun ClipboardCard(model: PhoneModel) = ContinuityCard {
    Row(verticalAlignment = Alignment.CenterVertically) {
        DeviceBadge("▣")
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text("Clipboard sharing", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            Text(if (model.clipboardRequested) "Copied Mac text is ready to paste here" else "Keep copied text on your Mac", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
        }
        Switch(
            checked = model.clipboardRequested,
            onCheckedChange = model::setClipboardEnabled,
            colors = SwitchDefaults.colors(checkedThumbColor = Color.White, checkedTrackColor = ContinuityBlue),
            modifier = Modifier.semantics { contentDescription = "Clipboard sharing" }
        )
    }
    model.clipboardError?.let { Text(it, color = ContinuityDanger, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 10.dp)) }
}

@Composable
private fun SendFilesButton(enabled: Boolean, onClick: () -> Unit) {
    Button(
        onClick = onClick, enabled = enabled, modifier = Modifier.heightIn(min = 48.dp), shape = RoundedCornerShape(14.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = ContinuityViolet,
            contentColor = Color.White,
            disabledContainerColor = ContinuityViolet.copy(alpha = 0.35f),
            disabledContentColor = Color.White.copy(alpha = 0.55f)
        )
    ) {
        Text("⌁", fontSize = 22.sp); Spacer(Modifier.width(8.dp)); Text("Send files", fontWeight = FontWeight.Bold, fontSize = 16.sp)
    }
}

@Composable
private fun TransfersEntry(model: PhoneModel, chooseFile: () -> Unit, openTransfers: () -> Unit) =
    ContinuityCard(modifier = Modifier.clickable(onClick = openTransfers)) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f)) {
            Text("Transfers ›", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            Text("Progress and history", style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        SendFilesButton(model.connected && model.filesAvailable && !model.sendingFile, chooseFile)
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
    Column(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable(onClick = openTransfers)
            .padding(horizontal = 12.dp, vertical = 6.dp)
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(label, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (progress?.finishing == false) progress.fraction?.let {
                Text("${(it * 100).toInt()}%", style = MaterialTheme.typography.bodySmall)
            }
        }
        Spacer(Modifier.height(5.dp))
        TransferProgressBar(progress, label, height = 5.dp)
    }
}

@Composable
private fun TransfersScreen(model: PhoneModel, chooseFile: () -> Unit, onBack: () -> Unit) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        SectionHeader("Transfers", onBack)
        Column(
            Modifier.padding(horizontal = 20.dp).padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            SendFilesButton(model.connected && model.filesAvailable && !model.sendingFile, chooseFile)
            TransferDetails(model)
            LatestActivity(model)
        }
    }
}

@Composable
private fun TransferDetails(model: PhoneModel) {
    val sending = model.sendProgress
    val receiving = model.receiveProgress
    if (sending != null) ContinuityCard(prominent = true) {
        ActiveTransfer("Sending file", sending, model.fileStatus, model.canCancelFile, model::cancelFile)
    }
    if (receiving != null) ContinuityCard(prominent = true) {
        ActiveTransfer("Receiving file", receiving, null, false, {})
    }
    if (sending == null && receiving == null) ContinuityCard {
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
        Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    model.receiveFileError?.let { Text(it, color = ContinuityDanger) }
}

@Composable
private fun InactiveTransfer(availability: String, showUpdateWarning: Boolean, status: String?) {
    Text("No transfer in progress", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
    Spacer(Modifier.height(12.dp))
    TransferProgressBar(null, "No transfer in progress", height = 9.dp)
    Text(availability, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 9.dp))
    if (showUpdateWarning) Text("Update the Mac app to send files.", color = ContinuityDanger, modifier = Modifier.padding(top = 8.dp))
    status?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 8.dp)) }
}

@Composable
private fun ActiveTransfer(title: String, progress: PhoneConnection.Progress, status: String?, canCancel: Boolean, cancel: () -> Unit) {
    val total = progress.total
    val context = LocalContext.current
    Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
    progress.name?.let { Text(it, modifier = Modifier.padding(top = 4.dp), maxLines = 2, overflow = TextOverflow.Ellipsis) }
    Spacer(Modifier.height(6.dp))
    Text(if (total != null) "${Formatter.formatShortFileSize(context, progress.bytes)} of ${Formatter.formatShortFileSize(context, total)}" else Formatter.formatShortFileSize(context, progress.bytes), color = MaterialTheme.colorScheme.onSurfaceVariant)
    Spacer(Modifier.height(12.dp))
    TransferProgressBar(progress, title, height = 9.dp)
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
            modifier = Modifier.padding(top = 9.dp),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
    status?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 9.dp)) }
    if (canCancel) TextButton(onClick = cancel, modifier = Modifier.padding(top = 6.dp)) { Text("Cancel transfer", color = ContinuityDanger) }
}

@Composable
private fun TransferProgressBar(progress: PhoneConnection.Progress?, label: String, height: Dp) {
    val bar = Modifier.fillMaxWidth().height(height).clip(CircleShape).semantics { contentDescription = label }
    val track = MaterialTheme.colorScheme.surfaceVariant
    val fraction = progress?.fraction
    if (progress == null || (fraction != null && !progress.finishing)) {
        LinearProgressIndicator(
            progress = { fraction ?: 0f },
            modifier = bar,
            color = ContinuityViolet,
            trackColor = track
        )
    } else {
        LinearProgressIndicator(modifier = bar, color = ContinuityViolet, trackColor = track)
    }
}

@Composable
private fun LatestActivity(model: PhoneModel) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Recent transfers", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        ContinuityCard {
            if (model.recentTransfers.isEmpty()) {
                Text("No completed transfers yet", fontWeight = FontWeight.SemiBold)
                Text("Files you send or receive will appear here.", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 3.dp))
            } else {
                model.recentTransfers.forEachIndexed { index, transfer ->
                    if (index > 0) HorizontalDivider(modifier = Modifier.padding(vertical = 10.dp))
                    RecentTransferRow(transfer)
                }
            }
        }
    }
}

@Composable
private fun RecentTransferRow(transfer: TransferRecord) {
    val relativeTime = DateUtils.getRelativeTimeSpanString(
        transfer.completedAt, System.currentTimeMillis(), DateUtils.MINUTE_IN_MILLIS
    )
    Row(verticalAlignment = Alignment.CenterVertically) {
        DeviceBadge(if (transfer.sent) "↑" else "↓")
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(transfer.name, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                "${if (transfer.sent) "Sent to your Mac" else "Received from your Mac"} · $relativeTime",
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodySmall
            )
        }
    }
}

@Composable
private fun PairingHome(model: PhoneModel) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        HomeHero(model.status)
        Column(Modifier.padding(22.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text("Connect your Mac", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
            Text("Open Continuity on your Mac, create a pairing code, then scan or paste it here.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            ScannerButton(model::pair)
            OutlinedTextField(
                value = model.pairingCode, onValueChange = { model.pairingCode = it }, modifier = Modifier.fillMaxWidth(),
                label = { Text("Pairing code") }, visualTransformation = PasswordVisualTransformation(), singleLine = true, shape = RoundedCornerShape(16.dp)
            )
            Button(
                onClick = { model.pair(model.pairingCode) }, enabled = model.pairingCode.isNotBlank(), modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                shape = RoundedCornerShape(15.dp), colors = ButtonDefaults.buttonColors(containerColor = ContinuityViolet)
            ) { Text("Pair with code", fontWeight = FontWeight.Bold) }
            if (model.pairing) TextButton(onClick = model::forget) { Text("Cancel pairing") }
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
            modifier = Modifier.padding(horizontal = 20.dp).padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            ContinuityCard {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    MacDeviceArtwork()
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(model.macName ?: "Your Mac", style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.Bold)
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.size(8.dp).clip(CircleShape).background(if (model.connected) ContinuitySuccess else MaterialTheme.colorScheme.onSurfaceVariant))
                            Spacer(Modifier.width(7.dp))
                            Text(if (model.connected) "Connected" else "Waiting to reconnect", color = if (model.connected) ContinuitySuccess else MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            NotificationMirrorCard(model)
            ContactsAccessCard()
            ContinuityCard {
                val context = LocalContext.current
                Text("Do Not Disturb", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                Text("Allow your paired Mac to control Do Not Disturb over Wi-Fi.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton(onClick = { context.startActivity(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS)) }) {
                    Text("Open Do Not Disturb access")
                }
            }
            ContinuityCard {
                Text("Connection", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                Text(
                    if (model.connected) "Automatic discovery is active on this local network." else "Continuity is looking for your Mac on this local network.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.padding(top = 5.dp)
                )
                OutlinedTextField(
                    value = model.manualMacAddress,
                    onValueChange = { model.manualMacAddress = it },
                    modifier = Modifier.fillMaxWidth().padding(top = 14.dp),
                    label = { Text("Manual Mac address") },
                    placeholder = { Text("192.168.1.2/50000") },
                    supportingText = { Text("Use this only if automatic discovery cannot find your Mac.") },
                    singleLine = true,
                    shape = RoundedCornerShape(14.dp)
                )
                Button(
                    onClick = onReconnect,
                    modifier = Modifier.padding(top = 10.dp).heightIn(min = 48.dp),
                    shape = RoundedCornerShape(14.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = ContinuityViolet)
                ) { Text("Reconnect", fontWeight = FontWeight.Bold) }
            }
            ContinuityCard {
                Text("Privacy", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                Text(
                    "Only this paired Mac can connect to Continuity on your phone.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.padding(top = 5.dp)
                )
            }
            TextButton(onClick = onForget) { Text("Forget this Mac", color = ContinuityDanger) }
        }
    }
}

@Composable
private fun ContactsAccessCard() = ContinuityCard {
    val context = LocalContext.current
    var granted by remember { mutableStateOf(canReadPhoneContacts(context)) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        granted = it
    }
    Text("Contacts", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
    Text("Keep a local copy of contact names, numbers, and emails on your paired Mac.",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    if (!granted) {
        TextButton(onClick = { permission.launch(Manifest.permission.READ_CONTACTS) }) {
            Text("Allow Contacts access")
        }
    }
}

@Composable
private fun NotificationMirrorCard(model: PhoneModel) = ContinuityCard {
    val context = LocalContext.current
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 8.dp)) {
            Text("Mirror notifications", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            Text("Show new phone alerts in Continuity on your paired Mac.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(
            checked = model.notificationsRequested,
            onCheckedChange = model::setNotificationsEnabled,
            modifier = Modifier.semantics { contentDescription = "Mirror notifications" }
        )
    }
    if (model.notificationsRequested && !model.notificationAccess) {
        TextButton(onClick = { context.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) }) {
            Text("Open notification access settings")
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
            modifier = Modifier.padding(top = 5.dp)
        )
    }
}

@Composable
private fun AppearanceOptionsDialog(
    darkTheme: Boolean,
    onDarkThemeChange: (Boolean) -> Unit,
    onDismiss: () -> Unit
) {
    AlertDialog(
        onDismissRequest = onDismiss, title = { Text("Appearance") },
        text = {
            Column {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("Dark mode", fontWeight = FontWeight.SemiBold)
                        Text("Use the midnight Continuity theme", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                    }
                    Switch(checked = darkTheme, onCheckedChange = onDarkThemeChange)
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Done") } }
    )
}

@Composable
private fun ShareFileDialog(model: PhoneModel) {
    val ready = model.filesAvailable && !model.sendingFile
    AlertDialog(
        onDismissRequest = model::dismissSharedFile, title = { Text("Send shared file to your Mac?") },
        text = { Text(when {
            model.sendingFile -> "Wait for the current transfer to finish."
            !model.connected -> "Waiting for your Mac to connect."
            !model.filesAvailable -> "Update Continuity on the Mac to send files."
            else -> "Your Mac will save the file in Downloads / Continuity."
        }) },
        confirmButton = { TextButton(onClick = model::sendSharedFile, enabled = ready) { Text("Send to Mac") } },
        dismissButton = { TextButton(onClick = model::dismissSharedFile) { Text("Cancel") } }
    )
}

@Composable
private fun ContinuityCard(
    prominent: Boolean = false,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit
) {
    Card(
        modifier = modifier.fillMaxWidth(), shape = RoundedCornerShape(18.dp), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        elevation = CardDefaults.cardElevation(defaultElevation = if (prominent) 3.dp else 1.dp),
        border = if (prominent) BorderStroke(1.dp, ContinuityViolet.copy(alpha = 0.25f)) else null
    ) { Column(Modifier.padding(horizontal = 16.dp, vertical = 14.dp), content = content) }
}

@Composable
private fun MacDeviceArtwork() {
    Image(
        painter = painterResource(R.drawable.mac_device_artwork),
        contentDescription = null,
        modifier = Modifier.size(width = 54.dp, height = 42.dp).clipToBounds().scale(1.6f),
        contentScale = ContentScale.Crop
    )
}

@Composable
private fun DeviceBadge(symbol: String) {
    Box(Modifier.width(54.dp), contentAlignment = Alignment.Center) {
        Box(Modifier.size(46.dp).background(MaterialTheme.colorScheme.surfaceVariant, CircleShape), contentAlignment = Alignment.Center) {
            Text(symbol, color = ContinuityViolet, fontSize = 23.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}
