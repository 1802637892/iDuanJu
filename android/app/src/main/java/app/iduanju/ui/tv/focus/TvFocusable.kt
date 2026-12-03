package app.iduanju.ui.tv.focus

import androidx.compose.foundation.border
import androidx.compose.foundation.focusable
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.unit.dp
import app.iduanju.ui.tv.TvKey
import app.iduanju.ui.tv.theme.TvDimens

/** tvFocus 的结果：要挂到节点上的 Modifier 与焦点状态（组件据此切换配色）。 */
@Stable
class TvFocusState internal constructor(
    val modifier: Modifier,
    val isFocused: State<Boolean>,
    internal val requester: FocusRequester,
) {
    val focused: Boolean get() = isFocused.value
}

/**
 * 可聚焦元素的统一入口：testTag 即焦点 key（与原型 data-focus 一致），
 * 聚焦时放大 1.08 倍并加 accent 焦点环；OK 键由根节点分派到 [onClick]。
 * @param nav 显式方向目标（原型 data-nav-*），值为目标 key 或 [TvFocusEngine.NONE]
 */
@Composable
fun tvFocus(
    key: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    shape: Shape = RoundedCornerShape(50),
    zone: String? = null,
    nav: Map<TvKey.Direction, String> = emptyMap(),
    enabled: Boolean = true,
    onFocused: (() -> Unit)? = null,
): TvFocusState {
    val registry = LocalTvRegistry.current
    val scope = LocalTvFocusScope.current
    val catchAll = LocalTvCatchAll.current
    val clipId = LocalTvClipId.current
    val requester = remember(key) { FocusRequester() }
    val node = remember(key) { TvFocusNode(key, zone, nav, requester, scope, catchAll) }
    val latestOnClick by rememberUpdatedState(onClick)
    val latestOnFocused by rememberUpdatedState(onFocused)
    var isFocused by remember(key) { mutableStateOf(false) }
    DisposableEffect(key, scope, catchAll, nav) {
        node.scope = scope
        node.catchAll = catchAll
        node.nav = nav
        node.onClick = { latestOnClick() }
        registry.register(node)
        onDispose { registry.unregister(key, node) }
    }
    val scale = if (isFocused) TvDimens.FOCUS_SCALE else 1f
    val ring = if (isFocused) Modifier.border(TvDimens.focusRing, app.iduanju.ui.theme.IdjThemeColors.accent, shape) else Modifier
    val focusModifier = modifier
        .testTag(key)
        .onGloballyPositioned { coords ->
            node.bounds = coords.boundsInRoot()
            node.clipId = clipId
        }
        .graphicsLayer { scaleX = scale; scaleY = scale }
        .then(ring)
        .focusRequester(requester)
        .onFocusChanged { state ->
            if (state.isFocused) {
                isFocused = true
                registry.noteFocused(key)
                latestOnFocused?.invoke()
            } else if (isFocused) {
                isFocused = false
                registry.noteFocusLost(key, node)
            }
        }
        .focusable(enabled = enabled)
        .semantics(mergeDescendants = true) { onClick { latestOnClick(); true } }
    return TvFocusState(focusModifier, rememberUpdatedState(isFocused), requester)
}
