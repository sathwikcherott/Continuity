package local.continuity

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions

@Composable
internal fun ScannerButton(onScan: (String) -> Unit) {
    val launcher = rememberLauncherForActivityResult(ScanContract()) { result ->
        result.contents?.let(onScan)
    }
    FilledTonalButton(
        onClick = {
            launcher.launch(ScanOptions().apply {
                setCaptureActivity(PortraitCaptureActivity::class.java)
                setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                setPrompt("Scan the pairing code on your Mac")
                setBeepEnabled(false)
                setBarcodeImageEnabled(false)
            })
        },
        modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp),
        shape = CircleShape
    ) {
        DashboardSymbol(
            DashboardIcon.QrCode,
            MaterialTheme.colorScheme.onPrimaryContainer,
            Modifier.size(19.dp)
        )
        Spacer(Modifier.width(8.dp))
        Text("Scan Mac QR code", fontWeight = FontWeight.SemiBold)
    }
}
