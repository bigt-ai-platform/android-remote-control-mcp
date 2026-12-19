@file:Suppress("FunctionNaming")

package com.danielealbano.androidremotecontrolmcp.ui.components

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import android.widget.Toast
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.Clipboard
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.danielealbano.androidremotecontrolmcp.R
import com.danielealbano.androidremotecontrolmcp.data.model.ServerConfig
import com.danielealbano.androidremotecontrolmcp.data.model.ServerStatus
import com.danielealbano.androidremotecontrolmcp.data.model.TunnelStatus
import com.danielealbano.androidremotecontrolmcp.mcp.pairing.PairingCode
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The Server-tab pairing section: one card with the "Pair with bigt.ai" option (unless [dismissed]) and the active
 * short [pairingCode], or no card when neither applies, with the dialog of the [flow] a tap started ([onRegister],
 * [onConfirm], [onClose]). Once the flow is [RegisterFlowState.Ready], bigt.ai's Mobile page opens and pairs the phone
 * automatically with the active [linkCode] (issued by [ensurePairingCode] when none is active).
 */
@Composable
fun RegisterWithSection(
    serverConfig: ServerConfig,
    tunnelStatus: TunnelStatus,
    serverStatus: ServerStatus,
    dismissed: Boolean,
    flow: RegisterFlowState?,
    linkCode: String?,
    ensurePairingCode: () -> String?,
    pairingCode: PairingCode?,
    onCopyPairingCode: (String) -> Unit,
    onRefreshPairingCode: () -> Unit,
    onDismiss: () -> Unit,
    onRegister: (RegisterTarget) -> Unit,
    onConfirm: () -> Unit,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val clipboard = LocalClipboard.current
    val registerState =
        if (dismissed) {
            null
        } else {
            RegisterLinks.cardState(serverConfig, tunnelStatus, serverStatus, oauthRequired = false)
        }
    if (registerState != null || pairingCode != null) {
        PairingCard(
            registerState = registerState,
            pairingCode = pairingCode,
            onRegister = onRegister,
            onDismissRegister = onDismiss,
            onCopyCode = onCopyPairingCode,
            onRefreshCode = onRefreshPairingCode,
        )
        Spacer(Modifier.height(16.dp))
    }
    RegisterFlowDialog(flow = flow, onConfirm = onConfirm, onClose = onClose)
    if (flow is RegisterFlowState.Ready) {
        LaunchedEffect(flow) {
            // Closed only once the page opened: an effect cancelled before (a configuration change) runs again, and
            // nothing suspends after the page opens, so it never opens twice
            val code = if (flow.target == RegisterTarget.DAI) ensurePairingCode() ?: linkCode else linkCode
            registerWith(
                context,
                clipboard,
                flow.target,
                flow.mcpUrl,
                pairingCode = code,
                deviceName = { phoneName(context) },
            ) {
                RegisterLinks.connectorName(serverConfig.deviceSlug, phoneName(context))
            }
            onClose()
        }
    }
}

/**
 * Sends the user to [target]'s add-connector form for [mcpUrl] ([RegisterLinks.link]); Claude's opens filled in, named
 * [connectorName], and bigt.ai's opens with the base URL, [deviceName] and [pairingCode] so the phone pairs
 * automatically. [mcpUrl] is copied first, ready to paste, and a message says so, and where to paste it in ChatGPT's
 * and Gemini's forms, which cannot be filled in. The link opens in the default browser, because the services' own apps
 * cannot add a connector; with no default browser set, Android picks the app. The system lookups, [connectorName] and
 * [deviceName] included, run off the main thread.
 */
internal suspend fun registerWith(
    context: Context,
    clipboard: Clipboard,
    target: RegisterTarget,
    mcpUrl: String,
    pairingCode: String? = null,
    deviceName: () -> String = { "" },
    connectorName: () -> String,
) {
    val (link, browser) =
        withContext(Dispatchers.IO) {
            val targetUrl =
                if (target == RegisterTarget.DAI) {
                    RegisterLinks.bigtAiPairUrl(mcpUrl, pairingCode, deviceName())
                } else {
                    RegisterLinks.link(target, mcpUrl, connectorName)
                }
            targetUrl to defaultBrowser(context)
        }
    val label = context.getString(R.string.register_clip_label)
    clipboard.setClipEntry(ClipEntry(ClipData.newPlainText(label, RegisterLinks.clipValue(target, mcpUrl))))
    val opened =
        try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(link)).addCategory(Intent.CATEGORY_BROWSABLE)
            browser?.let { intent.setPackage(it) }
            context.startActivity(intent)
            true
        } catch (e: ActivityNotFoundException) {
            Log.w(TAG, "No app opens the ${target.name} link: ${e.javaClass.simpleName}")
            false
        }
    Toast.makeText(context, RegisterLinks.messageAfterOpen(target, opened), Toast.LENGTH_LONG).show()
}

/** The phone's name ([RegisterLinks.phoneName]), read when Claude's button is tapped so a rename is never stale. */
internal fun phoneName(
    context: Context,
    manufacturer: String = Build.MANUFACTURER,
    model: String = Build.MODEL,
): String {
    val deviceName = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
    return RegisterLinks.phoneName(deviceName, manufacturer, model)
}

/**
 * The default browser's package, or null when none is set. A link with a scheme and no host is handled by browsers
 * only, not by the apps that claim a site's links.
 */
private fun defaultBrowser(context: Context): String? {
    val probe = Intent(Intent.ACTION_VIEW, Uri.parse("https://")).addCategory(Intent.CATEGORY_BROWSABLE)
    val packageManager = context.packageManager
    val browsers =
        packageManager
            .queryIntentActivities(probe, PackageManager.ResolveInfoFlags.of(0))
            .map { it.activityInfo.packageName }
    val default =
        packageManager
            .resolveActivity(probe, PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong()))
            ?.activityInfo
            ?.packageName
    return RegisterLinks.browserPackage(default, browsers)
}

private const val TAG = "MCP:RegisterWith"
