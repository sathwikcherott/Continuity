package local.continuity

import android.content.ComponentName
import android.content.Context
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.widget.Toast

class ClipboardTileService : TileService() {
    private val phone get() = (application as ContinuityApplication).phone

    override fun onTileAdded() {
        super.onTileAdded()
        updateTile()
    }

    override fun onStartListening() {
        super.onStartListening()
        updateTile()
    }

    override fun onClick() {
        super.onClick()
        if (isLocked) {
            unlockAndRun(::toggleClipboard)
        } else {
            toggleClipboard()
        }
    }

    private fun toggleClipboard() {
        if (!phone.paired) return
        val enabling = !phone.clipboardRequested
        phone.setClipboardEnabled(enabling)
        updateTile()
        if (enabling && !phone.clipboardRequested) {
            Toast.makeText(this, "Open Continuity to turn on clipboard sharing", Toast.LENGTH_SHORT).show()
        }
    }

    private fun updateTile() {
        val tile = qsTile ?: return
        tile.state = when {
            !phone.paired -> Tile.STATE_UNAVAILABLE
            phone.clipboardRequested -> Tile.STATE_ACTIVE
            else -> Tile.STATE_INACTIVE
        }
        tile.subtitle = when (tile.state) {
            Tile.STATE_ACTIVE -> "On"
            Tile.STATE_INACTIVE -> "Off"
            else -> "Pair a Mac"
        }
        tile.updateTile()
    }

    internal companion object {
        fun refresh(context: Context) {
            requestListeningState(context, ComponentName(context, ClipboardTileService::class.java))
        }
    }
}
