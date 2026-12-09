package local.continuity

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Toast

internal class CopyToMacActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent.type == "text/plain" &&
            (intent.action == Intent.ACTION_PROCESS_TEXT || intent.action == Intent.ACTION_SEND)) {
            val text = runCatching {
                val extra = if (intent.action == Intent.ACTION_PROCESS_TEXT) {
                    Intent.EXTRA_PROCESS_TEXT
                } else {
                    Intent.EXTRA_TEXT
                }
                intent.getCharSequenceExtra(extra)?.toString()
            }.getOrNull()
            val context = applicationContext
            val phone = (application as ContinuityApplication).phone
            phone.copySelectedTextToMac(text) { message ->
                Toast.makeText(context, message, Toast.LENGTH_SHORT).show()
            }
        }
        // A canceled result leaves the original selection intact.
        finish()
    }
}
