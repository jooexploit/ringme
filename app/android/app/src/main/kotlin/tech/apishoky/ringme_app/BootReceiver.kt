package tech.apishoky.ringme_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/** Restart the connection service after reboot / app update. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            if (!RingService.allowCalls(context)) {
                Log.i(RingService.TAG, "allowCalls=false, not starting from $action")
                return
            }
            try {
                RingService.start(context)
                Log.i(RingService.TAG, "service started from $action")
            } catch (e: Exception) {
                Log.e(RingService.TAG, "boot start failed", e)
            }
        }
    }
}
