package app.iduanju.ui.tv.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.staticCompositionLocalOf
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.iduanju.ui.theme.IdjThemeColors
import app.iduanju.ui.tv.focus.LocalTvFocusScope
import app.iduanju.ui.tv.focus.LocalTvRegistry
import app.iduanju.ui.tv.focus.TvFocusRegistry
import app.iduanju.ui.tv.focus.TvFocusScope
import app.iduanju.ui.tv.focus.tvFocus
import app.iduanju.ui.tv.theme.TvDimens

/** 当前弹层宿主，弹层内容用它在选项被选中后关闭自己。 */
val LocalTvOverlayHost = staticCompositionLocalOf<TvOverlayHost> { error("TvOverlayHost 未提供") }

private val Scrim = Color.Black.copy(alpha = 0.32f)
private val SheetBackground = Color(0xEB141418)
private val SideSheetWidth = 304.dp
private val CenterSheetWidth = 368.dp

/** 渲染最上层弹层：右侧抽屉或居中面板；打开后焦点只在弹层内移动。 */
@Composable
fun TvOverlayLayer(host: TvOverlayHost) {
    val layer = host.top ?: return
    val registry = LocalTvRegistry.current
    LaunchedEffect(layer) {
        registry.activeScope = layer.scope
        val target = waitForFocusable(registry, layer.scope, layer.spec.autofocusKey)
        if (target != null) registry.requestFocus(target)
    }
    Box(Modifier.fillMaxSize().background(Scrim)) {
        CompositionLocalProvider(LocalTvFocusScope provides layer.scope) {
            when (layer.spec.variant) {
                TvOverlayVariant.Side -> TvSideSheet(layer.spec, Modifier.align(Alignment.CenterEnd))
                TvOverlayVariant.Center -> TvCenterSheet(layer.spec, Modifier.align(Alignment.Center))
            }
        }
    }
}

private const val FOCUS_WAIT_MS = 1_000L

private suspend fun waitForFocusable(registry: TvFocusRegistry, scope: TvFocusScope, autofocus: String?): String? {
    autofocus?.let { key ->
        val hit = kotlinx.coroutines.withTimeoutOrNull(FOCUS_WAIT_MS) {
            androidx.compose.runtime.snapshotFlow { registry.nodesVersion; registry.find(key)?.takeIf { it.scope === scope && it.isAttached }?.key }
                .filterNotNull().first()
        }
        if (hit != null) return hit
    }
    return kotlinx.coroutines.withTimeoutOrNull(FOCUS_WAIT_MS) {
        androidx.compose.runtime.snapshotFlow { registry.nodesVersion; registry.liveNodes().firstOrNull()?.key }.filterNotNull().first()
    }
}

@Composable
private fun TvSheetHeader(title: String, subtitle: String?) {
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Text(title, color = IdjThemeColors.text, fontSize = TvDimens.textTitle, fontWeight = FontWeight.Bold)
        subtitle?.let { Text(it, color = IdjThemeColors.secondary, fontSize = TvDimens.textMeta) }
    }
}

@Composable
private fun TvSideSheet(spec: TvOverlaySpec, modifier: Modifier) {
    val sheetShape = RoundedCornerShape(topStart = TvDimens.sheetRadius, bottomStart = TvDimens.sheetRadius)
    Column(
        modifier.fillMaxHeight().width(SideSheetWidth).verticalScroll(rememberScrollState())
            .background(SheetBackground, sheetShape).border(1.dp, IdjThemeColors.glassBorder, sheetShape)
            .padding(horizontal = TvDimens.spaceXl, vertical = TvDimens.safeY),
        verticalArrangement = Arrangement.spacedBy(TvDimens.spaceLg),
    ) {
        TvSheetHeader(spec.title, spec.subtitle)
        spec.content()
    }
}

@Composable
private fun TvCenterSheet(spec: TvOverlaySpec, modifier: Modifier) {
    Column(
        modifier.width(CenterSheetWidth).background(SheetBackground, RoundedCornerShape(TvDimens.sheetRadius))
            .border(1.dp, IdjThemeColors.glassBorder, RoundedCornerShape(TvDimens.sheetRadius))
            .padding(TvDimens.spaceXl),
        verticalArrangement = Arrangement.spacedBy(TvDimens.spaceLg),
    ) {
        TvSheetHeader(spec.title, spec.subtitle)
        spec.content()
    }
}

/** 选项菜单：勾选列 + 名称 + 说明；选中项带勾并首先聚焦。 */
@Composable
fun TvMenuList(title: String, options: List<TvMenuOption>) {
    val host = LocalTvOverlayHost.current
    Column(verticalArrangement = Arrangement.spacedBy(TvDimens.spaceXs)) {
        options.forEach { option ->
            val onClick = { host.closeTop(); option.onSelect() }
            val focus = tvFocus(key = "menu:${option.key}", onClick = onClick, shape = RoundedCornerShape(11.dp))
            val bg = if (focus.focused) IdjThemeColors.text else if (option.isSelected) Color.White.copy(alpha = 0.07f) else Color.Transparent
            val label = if (focus.focused) IdjThemeColors.bg else IdjThemeColors.text
            val detail = if (focus.focused) IdjThemeColors.elevated else IdjThemeColors.secondary
            Row(
                focus.modifier.fillMaxWidth().background(bg, RoundedCornerShape(11.dp)).padding(horizontal = TvDimens.spaceLg, vertical = TvDimens.spaceMd),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceSm),
            ) {
                Text(if (option.isSelected) "✓" else " ", color = IdjThemeColors.accent, fontSize = TvDimens.textBody, fontWeight = FontWeight.ExtraBold)
                Text(option.label, color = label, fontSize = TvDimens.textBody, modifier = Modifier.weight(1f))
                option.detail?.let { Text(it, color = detail, fontSize = TvDimens.textMeta) }
            }
        }
    }
}

/** 确认弹窗正文：说明 + 右下角「取消 / 确认」；「取消」首先聚焦。 */
@Composable
fun TvConfirmBody(message: String, confirmLabel: String, onConfirm: () -> Unit) {
    val host = LocalTvOverlayHost.current
    Column(verticalArrangement = Arrangement.spacedBy(TvDimens.spaceLg)) {
        Text(message, color = IdjThemeColors.secondary, fontSize = TvDimens.textBody)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd, Alignment.End)) {
            TvButton(key = "confirm:cancel", text = "取消", onClick = { host.closeTop() })
            TvButton(key = "confirm:ok", text = confirmLabel, onClick = { host.closeTop(); onConfirm() }, tone = TvButtonTone.Danger)
        }
    }
}
