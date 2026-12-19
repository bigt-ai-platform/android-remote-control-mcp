@file:Suppress("FunctionNaming")

package com.danielealbano.androidremotecontrolmcp.ui.screens.settings

import android.content.ClipData
import android.widget.Toast
import androidx.annotation.StringRes
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.AdminPanelSettings
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.CellTower
import androidx.compose.material.icons.filled.Cloud
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Shield
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.danielealbano.androidremotecontrolmcp.R
import com.danielealbano.androidremotecontrolmcp.data.model.BindingAddress
import com.danielealbano.androidremotecontrolmcp.data.model.ServerStatus
import com.danielealbano.androidremotecontrolmcp.data.model.TunnelProviderType
import com.danielealbano.androidremotecontrolmcp.ui.components.BatteryOptimizationCard
import com.danielealbano.androidremotecontrolmcp.ui.components.CalloutCard
import com.danielealbano.androidremotecontrolmcp.ui.components.PrivacyModeCard
import com.danielealbano.androidremotecontrolmcp.ui.components.RegisterWithSection
import com.danielealbano.androidremotecontrolmcp.ui.components.TopBarTitle
import com.danielealbano.androidremotecontrolmcp.ui.navigation.SettingsRoute
import com.danielealbano.androidremotecontrolmcp.ui.viewmodels.ArcTunnelViewModel
import com.danielealbano.androidremotecontrolmcp.ui.viewmodels.MainViewModel
import com.danielealbano.androidremotecontrolmcp.ui.viewmodels.PairingViewModel
import com.danielealbano.androidremotecontrolmcp.ui.viewmodels.PrivacyViewModel
import com.danielealbano.androidremotecontrolmcp.ui.viewmodels.RegisterViewModel
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsIndexScreen(
    onNavigate: (String) -> Unit,
    modifier: Modifier = Modifier,
    viewModel: MainViewModel = hiltViewModel(),
    privacyViewModel: PrivacyViewModel = hiltViewModel(),
    arcTunnelViewModel: ArcTunnelViewModel = hiltViewModel(),
    pairingViewModel: PairingViewModel = hiltViewModel(),
    registerViewModel: RegisterViewModel = hiltViewModel(),
) {
    Column(modifier = modifier.fillMaxSize()) {
        TopAppBar(
            title = { TopBarTitle(stringResource(R.string.tab_settings)) },
            windowInsets = WindowInsets(0),
        )
        Column(
            modifier =
                Modifier
                    .weight(1f)
                    .verticalScroll(rememberScrollState()),
        ) {
            NetworkAccessSection(
                viewModel = viewModel,
                arcTunnelViewModel = arcTunnelViewModel,
                onNavigate = onNavigate,
            )
            PairingSection(
                viewModel = viewModel,
                pairingViewModel = pairingViewModel,
                registerViewModel = registerViewModel,
            )
            BatteryAndPrivacySection(
                viewModel = viewModel,
                privacyViewModel = privacyViewModel,
                onNavigate = onNavigate,
            )
            SettingsEntriesColumn(onNavigate = onNavigate)
        }
    }
}

@Composable
private fun NetworkAccessSection(
    viewModel: MainViewModel,
    arcTunnelViewModel: ArcTunnelViewModel,
    onNavigate: (String) -> Unit,
) {
    val serverConfig by viewModel.serverConfig.collectAsStateWithLifecycle()
    val serverStatus by viewModel.serverStatus.collectAsStateWithLifecycle()
    if (serverConfig.bindingAddress != BindingAddress.LOCALHOST || serverConfig.tunnelEnabled) return
    Column(
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        NetworkAccessSuggestionCard(
            enabled = serverStatus is ServerStatus.Stopped,
            onEnableFreeTunnel = {
                arcTunnelViewModel.enableFreeTunnel()
                onNavigate(SettingsRoute.Tunnel.route)
            },
            onEnableWifi = {
                viewModel.updateBindingAddress(BindingAddress.NETWORK)
                onNavigate(SettingsRoute.General.route)
            },
            onOtherTunnels = {
                viewModel.updateTunnelProvider(TunnelProviderType.CLOUDFLARE)
                onNavigate(SettingsRoute.Tunnel.route)
            },
        )
    }
}

@Composable
private fun PairingSection(
    viewModel: MainViewModel,
    pairingViewModel: PairingViewModel,
    registerViewModel: RegisterViewModel,
) {
    val context = LocalContext.current
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    val serverConfig by viewModel.serverConfig.collectAsStateWithLifecycle()
    val serverStatus by viewModel.serverStatus.collectAsStateWithLifecycle()
    val tunnelStatus by viewModel.tunnelStatus.collectAsStateWithLifecycle()
    val pairingCode by pairingViewModel.pairingCode.collectAsStateWithLifecycle()
    val registerCardDismissed by viewModel.registerCardDismissed.collectAsStateWithLifecycle()
    val registerFlow by registerViewModel.flow.collectAsStateWithLifecycle()
    val copiedToClipboardMessage = stringResource(R.string.copied_to_clipboard)
    if (registerCardDismissed && pairingCode == null) return
    val pairingAllowed =
        (serverConfig.bearerTokenEnabled || serverConfig.oauthEnabled) &&
            serverStatus is ServerStatus.Running
    Column(
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        RegisterWithSection(
            serverConfig = serverConfig,
            tunnelStatus = tunnelStatus,
            serverStatus = serverStatus,
            dismissed = registerCardDismissed,
            flow = registerFlow,
            linkCode = pairingCode?.code,
            ensurePairingCode = pairingViewModel::ensureCode,
            pairingCode = pairingCode?.takeIf { pairingAllowed },
            onCopyPairingCode = { value ->
                scope.launch {
                    clipboard.setClipEntry(ClipEntry(ClipData.newPlainText("Pairing code", value)))
                    Toast.makeText(context, copiedToClipboardMessage, Toast.LENGTH_SHORT).show()
                }
            },
            onRefreshPairingCode = { pairingViewModel.refresh() },
            onDismiss = viewModel::dismissRegisterCard,
            onRegister = registerViewModel::register,
            onConfirm = registerViewModel::confirm,
            onClose = registerViewModel::close,
        )
    }
}

@Composable
private fun BatteryAndPrivacySection(
    viewModel: MainViewModel,
    privacyViewModel: PrivacyViewModel,
    onNavigate: (String) -> Unit,
) {
    val isBatteryOptimizationIgnored by viewModel.isBatteryOptimizationIgnored.collectAsStateWithLifecycle()
    val privacyConfig by privacyViewModel.privacyConfig.collectAsStateWithLifecycle()
    val privacyCardDismissed by privacyViewModel.privacyCardDismissed.collectAsStateWithLifecycle()
    val showBatteryCard = !isBatteryOptimizationIgnored
    val showPrivacyCard = !privacyConfig.enabled && !privacyCardDismissed
    if (!showBatteryCard && !showPrivacyCard) return
    Column(
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        if (showBatteryCard) {
            BatteryOptimizationCard(
                onRequestExemption = { viewModel.requestBatteryOptimizationExemption() },
            )
        }
        if (showPrivacyCard) {
            PrivacyModeCard(
                onSetupClick = { onNavigate(SettingsRoute.Privacy.route) },
                onDismissClick = { privacyViewModel.dismissPrivacyCard() },
            )
        }
    }
}

@Composable
private fun NetworkAccessSuggestionCard(
    enabled: Boolean,
    onEnableFreeTunnel: () -> Unit,
    onEnableWifi: () -> Unit,
    onOtherTunnels: () -> Unit,
) {
    CalloutCard(
        icon = Icons.Default.Info,
        title = stringResource(R.string.server_network_access_suggestion_title),
    ) {
        TextButton(onClick = onEnableFreeTunnel, enabled = enabled) {
            Text(stringResource(R.string.server_network_access_suggestion_arc_tunnel))
        }
        TextButton(onClick = onEnableWifi, enabled = enabled) {
            Text(stringResource(R.string.server_network_access_suggestion_wifi))
        }
        TextButton(onClick = onOtherTunnels, enabled = enabled) {
            Text(stringResource(R.string.server_network_access_suggestion_other_tunnels))
        }
    }
}

private class SettingsIndexEntry(
    val icon: ImageVector,
    @StringRes val titleRes: Int,
    @StringRes val subtitleRes: Int,
    val route: String,
)

private val SETTINGS_INDEX_ENTRIES =
    listOf(
        SettingsIndexEntry(
            icon = Icons.Default.Tune,
            titleRes = R.string.settings_general_title,
            subtitleRes = R.string.settings_general_subtitle,
            route = SettingsRoute.General.route,
        ),
        SettingsIndexEntry(
            icon = Icons.Default.Language,
            titleRes = R.string.settings_language_title,
            subtitleRes = R.string.settings_language_subtitle,
            route = SettingsRoute.Language.route,
        ),
        SettingsIndexEntry(
            icon = Icons.Default.Key,
            titleRes = R.string.settings_access_title,
            subtitleRes = R.string.settings_access_subtitle,
            route = SettingsRoute.Access.route,
        ),
        SettingsIndexEntry(
            icon = Icons.Default.Lock,
            titleRes = R.string.settings_security_title,
            subtitleRes = R.string.settings_security_subtitle,
            route = SettingsRoute.Security.route,
        ),
        SettingsIndexEntry(
            icon = Icons.Default.Shield,
            titleRes = R.string.settings_privacy_title,
            subtitleRes = R.string.settings_privacy_subtitle,
            route = SettingsRoute.Privacy.route,
        ),
        SettingsIndexEntry(
            icon = Icons.Default.Cloud,
            titleRes = R.string.settings_tunnel_title,
            subtitleRes = R.string.settings_tunnel_subtitle,
            route = SettingsRoute.Tunnel.route,
        ),
        SettingsIndexEntry(
            icon = Icons.Default.Build,
            titleRes = R.string.settings_mcp_tools_title,
            subtitleRes = R.string.settings_mcp_tools_subtitle,
            route = SettingsRoute.McpTools.route,
        ),
        SettingsIndexEntry(
            icon = Icons.Default.Terminal,
            titleRes = R.string.settings_shell_title,
            subtitleRes = R.string.settings_shell_subtitle,
            route = SettingsRoute.Shell.route,
        ),
        SettingsIndexEntry(
            icon = Icons.Default.AdminPanelSettings,
            titleRes = R.string.settings_permissions_title,
            subtitleRes = R.string.settings_permissions_subtitle,
            route = SettingsRoute.Permissions.route,
        ),
        SettingsIndexEntry(
            icon = Icons.Default.Folder,
            titleRes = R.string.settings_storage_title,
            subtitleRes = R.string.settings_storage_subtitle,
            route = SettingsRoute.Storage.route,
        ),
        SettingsIndexEntry(
            icon = Icons.Default.CellTower,
            titleRes = R.string.event_channel_name,
            subtitleRes = R.string.event_channel_subtitle,
            route = SettingsRoute.ChannelSettings.route,
        ),
    )

@Composable
private fun SettingsEntriesColumn(
    onNavigate: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(modifier = modifier) {
        SETTINGS_INDEX_ENTRIES.forEach { entry ->
            SettingsEntry(
                icon = entry.icon,
                title = stringResource(entry.titleRes),
                subtitle = stringResource(entry.subtitleRes),
                onClick = { onNavigate(entry.route) },
            )
        }
    }
}

@Composable
private fun SettingsEntry(
    icon: ImageVector,
    title: String,
    subtitle: String,
    onClick: () -> Unit,
) {
    ListItem(
        headlineContent = { Text(title) },
        supportingContent = { Text(subtitle) },
        leadingContent = { Icon(icon, contentDescription = null) },
        trailingContent = {
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null)
        },
        modifier = Modifier.clickable(onClickLabel = stringResource(R.string.a11y_action_open), onClick = onClick),
    )
}
