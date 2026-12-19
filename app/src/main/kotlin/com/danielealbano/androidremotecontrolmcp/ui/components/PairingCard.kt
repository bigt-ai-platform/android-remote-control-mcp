@file:Suppress("FunctionNaming", "LongMethod")

package com.danielealbano.androidremotecontrolmcp.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.danielealbano.androidremotecontrolmcp.R
import com.danielealbano.androidremotecontrolmcp.mcp.pairing.PairingCode
import java.text.DateFormat
import java.util.Date

/**
 * One card for both ways to pair a client: bigt.ai (when [registerState] is non-null) and the
 * active short code (when [pairingCode] is non-null). The two sections are separated by a divider
 * so the Settings screen keeps them together without losing either flow's actions.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PairingCard(
    registerState: RegisterCardState?,
    pairingCode: PairingCode?,
    onRegister: (RegisterTarget) -> Unit,
    onDismissRegister: () -> Unit,
    onCopyCode: (String) -> Unit,
    onRefreshCode: () -> Unit,
    modifier: Modifier = Modifier,
) {
    if (registerState == null && pairingCode == null) return
    ElevatedCard(modifier = modifier.fillMaxWidth()) {
        Column(modifier = Modifier.padding(16.dp)) {
            if (registerState != null) {
                PairingSectionHeader(
                    icon = Icons.Default.Link,
                    title = stringResource(R.string.register_dai_card_title),
                )
                val body =
                    registerState.hintsRes
                        .map { stringResource(it) }
                        .joinToString("\n")
                        .ifEmpty { null }
                if (body != null) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = body,
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Spacer(Modifier.height(4.dp))
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                ) {
                    if (registerState is RegisterCardState.TunnelEnabled) {
                        val target = RegisterTarget.DAI
                        val label = stringResource(target.labelRes)
                        val description = stringResource(target.descriptionRes, label)
                        TextButton(
                            onClick = { onRegister(target) },
                            modifier = Modifier.semantics { contentDescription = description },
                        ) {
                            Text(text = label)
                        }
                    }
                    TextButton(onClick = onDismissRegister) {
                        Text(text = stringResource(R.string.register_card_dismiss))
                    }
                }
            }
            if (registerState != null && pairingCode != null) {
                HorizontalDivider(modifier = Modifier.padding(vertical = 12.dp))
            }
            if (pairingCode != null) {
                PairingSectionHeader(
                    icon = Icons.Default.Key,
                    title = stringResource(R.string.pairing_code_title),
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    text = stringResource(R.string.pairing_code_desc),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(12.dp))
                Text(
                    text = pairingCode.code,
                    style = MaterialTheme.typography.headlineSmall,
                    fontFamily = FontFamily.Monospace,
                    letterSpacing = 4.sp,
                )
                Spacer(Modifier.height(4.dp))
                val timeFormat = remember { DateFormat.getTimeInstance(DateFormat.SHORT) }
                val expiresAt = timeFormat.format(Date(pairingCode.expiresAtMs))
                Text(
                    text = stringResource(R.string.pairing_code_expires, expiresAt),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(8.dp))
                Row(modifier = Modifier.align(Alignment.End)) {
                    TextButton(onClick = { onCopyCode(pairingCode.code) }) {
                        Icon(imageVector = Icons.Default.ContentCopy, contentDescription = null)
                        Text(
                            text = stringResource(R.string.pairing_code_copy),
                            modifier = Modifier.padding(start = 4.dp),
                        )
                    }
                    TextButton(onClick = onRefreshCode) {
                        Icon(imageVector = Icons.Default.Refresh, contentDescription = null)
                        Text(
                            text = stringResource(R.string.pairing_code_refresh),
                            modifier = Modifier.padding(start = 4.dp),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun PairingSectionHeader(
    icon: ImageVector,
    title: String,
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.width(12.dp))
        Text(
            text = title,
            style = MaterialTheme.typography.titleMedium,
            color = MaterialTheme.colorScheme.onSurface,
        )
    }
}
