package app.iduanju.ui.components

import android.graphics.Canvas as AndroidCanvas
import android.graphics.Color as AndroidColor
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.RenderEffect
import android.graphics.RenderNode
import android.graphics.RuntimeShader
import android.graphics.Shader
import android.os.Build
import androidx.annotation.ColorInt
import androidx.annotation.RequiresApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import app.iduanju.ui.theme.IdjThemeColors
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Self-contained Jetpack Compose Liquid Glass engine for Android 13+ (API 33+).
 *
 * Uses local padded [RenderNode] recordings, 1/4-resolution downsampled blur atlases,
 * 1/8-resolution ambient glow, adaptive control-vs-panel optics, and specialized AGSL
 * [RuntimeShader]s for real-time edge refraction, rim specular highlights, and selection lenses.
 * Automatically degrades to a clean translucent/frosted surface on API <= 32 or when
 * [GlassStylePref.style] != [GlassStyle.LIQUID].
 */

/** CompositionLocal providing the root screen's [GlassBackdropState] to floating dock/rail overlays. */
val LocalGlassBackdrop = compositionLocalOf<GlassBackdropState?> { null }

/** One glass shape in local backdrop coordinates. */
data class GlassShape(val bounds: Rect, val radius: Float)

/** A selection mark drawn out of a glass surface. */
data class GlassMark(val bounds: RectF, val radius: Float, val alpha: Float)

/** The padded source rectangle a glass node records: union of [shapes] expanded by [padPx]. */
internal fun glassSource(shapes: List<GlassShape>, padPx: Int): Rect {
    val source = Rect(shapes.first().bounds)
    for (i in 1 until shapes.size) source.union(shapes[i].bounds)
    source.inset(-padPx, -padPx)
    return source
}

/**
 * Optical constants for control (<= 64 dp) vs panel (>= 160 dp) adaptive glass rendering.
 */
internal object GlassOptics {
    /** Downsample factor for fill, panel, and edge blur cells (1/4 resolution). */
    const val CELL = 4
    /** Keep compact controls clear and give larger panels a broader fill blur. */
    const val CONTROL_FILL_SIGMA_DP = 6.8f
    const val FILL_SIGMA_DP = 16f
    /** Center blur for full panels and edge share factor. */
    const val PANEL_SIGMA_DP = 6.8f
    const val PANEL_EDGE_SHARE = 0.706f
    /** Panel ambient glow width share and 1/8-resolution downsample factor. */
    const val GLOW_SIDE_SHARE = 0.35f
    const val GLOW_CELL = 8
    /** Minimum panel factor before ambient glow is allocated. */
    const val GLOW_FROM = 0.1f
    /** Selection mark blur sigma in dp. */
    const val MARK_SIGMA_DP = 2f
    /** Outermost 1 dp outward edge refraction blur sigma in dp. */
    const val EDGE_SIGMA_DP = 5f
    /** Blending reach between neighboring shapes in dp. */
    const val BLEND_DP = 8f

    /** Variance in px already introduced by downsampling by [scale] and bilinear readback. */
    private fun spent(scale: Int): Float = (scale * scale - 1) / 12f + scale * scale / 6f

    /** Panel factor in [0, 1]: 0 at <= 64 dp (control), 1 at >= 160 dp (panel). */
    fun panel(sideDp: Float): Float = ((sideDp - 64f) / 96f).coerceIn(0f, 1f)

    /** Local source padding around a shape whose smaller side is [sideDp]. */
    fun pad(sideDp: Float): Float = max(16f, 0.35f * sideDp)

    /** Narrow and wide panel blur sigmas in dp, or null for controls. */
    fun blurs(panel: Float, density: Float): Pair<Float, Float>? {
        if (panel <= 0f) return null
        val narrow = max(PANEL_SIGMA_DP * PANEL_EDGE_SHARE * panel, sqrt(spent(CELL)) / density)
        val wide = PANEL_SIGMA_DP * panel
        return narrow to (if (wide > narrow + 0.05f) wide else 0f)
    }

    /** Blur sigma to apply inside a copy kept at 1/[scale] resolution. */
    fun cellSigma(sigmaPx: Float, scale: Int = CELL): Float =
        sqrt(max(sigmaPx * sigmaPx - spent(scale), 0f)) / scale

    /** Platform blur radius for a Gaussian [sigmaPx]. */
    fun blurRadius(sigmaPx: Float): Float = ((sigmaPx - 0.5f) / 0.57735f).coerceAtLeast(0f)
}

/**
 * Shared backdrop recording host connecting a [Modifier.glassBackdropSource] subtree
 * with one or more sibling/overlay [Modifier.liquidGlass] or [Modifier.glassSelectionLens] consumers.
 */
@Stable
class GlassBackdropState internal constructor(
    internal val defaultBackground: Color = Color.Unspecified,
) {
    internal val sourceHolder: Any? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) BackdropSourceHolder() else null

    internal var sourceOriginInWindow: Offset = Offset.Zero
        private set
    internal var sourceSize: IntSize by mutableStateOf(IntSize.Zero)
        private set
    internal var hasRecorded: Boolean by mutableStateOf(false)
        private set
    /** True while [glassBackdropSource] is actively recording into [sourceHolder]; prevents cyclic RenderNode draws. */
    internal var isRecording: Boolean = false
    /** Last opaque page background color recorded into [sourceHolder], used to fill padded margins. */
    @ColorInt internal var lastBackgroundArgb: Int =
        if (defaultBackground != Color.Unspecified) defaultBackground.toArgb() else AndroidColor.TRANSPARENT

    private var consumerCount: Int by mutableIntStateOf(0)

    /** Draw-only invalidation counter coalesced via main Looper so consumers in separate RenderNodeLayers redraw cleanly without draw-phase snapshot writes. */
    internal var drawTick: Int by mutableIntStateOf(0)
        private set
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var invalidationPosted = false
    private val invalidateRunnable = Runnable {
        invalidationPosted = false
        if (consumerCount > 0) {
            drawTick = (drawTick + 1) and 0x3FFFFFFF
        }
    }

    val hasActiveConsumers: Boolean get() = consumerCount > 0

    val isReady: Boolean
        get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            hasRecorded && sourceSize.width > 0 && sourceSize.height > 0

    internal fun attachConsumer() {
        consumerCount++
    }

    internal fun detachConsumer() {
        consumerCount = (consumerCount - 1).coerceAtLeast(0)
    }

    internal fun updateSourceCoordinates(coords: LayoutCoordinates) {
        if (!coords.isAttached) return
        sourceOriginInWindow = coords.positionInWindow()
        if (sourceSize != coords.size) sourceSize = coords.size
    }

    internal fun markRecorded(width: Int, height: Int) {
        val ready = width > 0 && height > 0
        if (hasRecorded != ready) hasRecorded = ready
        if (ready && consumerCount > 0 && !invalidationPosted) {
            invalidationPosted = true
            mainHandler.post(invalidateRunnable)
        }
    }

    internal fun dispose() {
        mainHandler.removeCallbacks(invalidateRunnable)
        invalidationPosted = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (sourceHolder as? BackdropSourceHolder)?.dispose()
        }
        hasRecorded = false
    }
}

@RequiresApi(Build.VERSION_CODES.S)
internal class BackdropSourceHolder {
    val node: RenderNode = RenderNode("idj-glass-backdrop")
    fun dispose() {
        node.discardDisplayList()
    }
}

/** Remembers a stable [GlassBackdropState] for a local or root backdrop host. */
@Composable
fun rememberGlassBackdrop(
    backgroundColor: Color = Color.Unspecified,
): GlassBackdropState {
    val state = remember { GlassBackdropState(backgroundColor) }
    SideEffect {
        if (backgroundColor != Color.Unspecified) {
            state.lastBackgroundArgb = backgroundColor.toArgb()
        }
    }
    DisposableEffect(state) {
        onDispose { state.dispose() }
    }
    return state
}

/**
 * Records this composable subtree into [state] so sibling or overlay [Modifier.liquidGlass]
 * surfaces can sample and blur/refract it in real time on API 31+ (AGSL on API 33+, hardware blur on API 31-32 / FROSTED).
 *
 * When API < 31, hardware acceleration is unavailable, or no consumer is attached,
 * this modifier adds zero offscreen recording overhead.
 */
fun Modifier.glassBackdropSource(
    state: GlassBackdropState,
    backgroundColor: Color = Color.Unspecified,
): Modifier = this
    .onGloballyPositioned { coords -> state.updateSourceCoordinates(coords) }
    .drawWithContent {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            state.hasActiveConsumers &&
            !state.isRecording &&
            size.width >= 1f && size.height >= 1f
        ) {
            val holder = state.sourceHolder as? BackdropSourceHolder
            val nativeCanvas = drawContext.canvas.nativeCanvas
            if (holder != null && nativeCanvas.isHardwareAccelerated) {
                val w = ceil(size.width).toInt().coerceAtLeast(1)
                val h = ceil(size.height).toInt().coerceAtLeast(1)
                val node = holder.node
                node.setPosition(0, 0, w, h)
                val bg = if (backgroundColor != Color.Unspecified) backgroundColor else state.defaultBackground
                if (bg != Color.Unspecified) {
                    state.lastBackgroundArgb = bg.toArgb()
                }
                state.isRecording = true
                val rec = node.beginRecording(w, h)
                try {
                    if (bg != Color.Unspecified) {
                        rec.drawColor(bg.toArgb())
                    }
                    val prevCanvas = drawContext.canvas
                    val prevSize = drawContext.size
                    drawContext.canvas = Canvas(rec)
                    drawContext.size = size
                    try {
                        drawContent()
                    } finally {
                        drawContext.canvas = prevCanvas
                        drawContext.size = prevSize
                    }
                } finally {
                    node.endRecording()
                    state.isRecording = false
                }
                state.markRecorded(w, h)
                nativeCanvas.drawRenderNode(node)
                return@drawWithContent
            }
        }
        drawContent()
    }

// ---------------------------------------------------------------------------
// API 33+ AGSL Liquid Glass Pipeline: GlassLayers, GlassSheet, GlassSelection, GlassLens
// ---------------------------------------------------------------------------

/**
 * Packs a half-resolution local source slice and its 1/4-res / 1/8-res blurred copies
 * into a single node's coordinate space so every cell stays tiny and cool.
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
internal class GlassLayers(private val density: Float) {
    private val half = RenderNode("idj-glass-half").apply { setUseCompositingLayer(true, null) }
    private val fill = RenderNode("idj-glass-fill")
    private val low = RenderNode("idj-glass-low")
    private val high = RenderNode("idj-glass-high")
    private val glow = RenderNode("idj-glass-glow")
    private val edge = RenderNode("idj-glass-edge")

    private val blurRadii = FloatArray(5) { Float.NaN }
    private val copyRecordedW = IntArray(5)
    private val copyRecordedH = IntArray(5)

    fun dispose() {
        half.discardDisplayList()
        fill.discardDisplayList()
        low.discardDisplayList()
        high.discardDisplayList()
        glow.discardDisplayList()
        edge.discardDisplayList()
    }

    val halfCell = FloatArray(4)
    val fillCell = FloatArray(4)
    val lowCell = FloatArray(4)
    val highCell = FloatArray(4)
    val glowCell = FloatArray(4)
    val edgeCell = FloatArray(4)

    var nodeWidth = 0
        private set
    var nodeHeight = 0
        private set
    private var anchorX = 0
    private var anchorY = 0
    var lowSigma = 0f
        private set
    var highSigma = 0f
        private set

    fun layout(width: Int, height: Int, panel: Float, sideDp: Float): Int {
        val alignedWidth = ((width + GlassOptics.GLOW_CELL - 1) / GlassOptics.GLOW_CELL) * GlassOptics.GLOW_CELL
        val alignedHeight = ((height + GlassOptics.GLOW_CELL - 1) / GlassOptics.GLOW_CELL) * GlassOptics.GLOW_CELL
        val halfWidth = (alignedWidth / 2).coerceAtLeast(1)
        val halfHeight = (alignedHeight / 2).coerceAtLeast(1)
        val cellWidth = (alignedWidth / GlassOptics.CELL).coerceAtLeast(1)
        val cellHeight = (alignedHeight / GlassOptics.CELL).coerceAtLeast(1)

        half.setPosition(0, 0, halfWidth, halfHeight)
        halfCell[0] = 0f; halfCell[1] = 0f
        halfCell[2] = halfWidth.toFloat(); halfCell[3] = halfHeight.toFloat()

        val rightCol = halfWidth + GAP
        val fillSigma = GlassOptics.CONTROL_FILL_SIGMA_DP + (GlassOptics.FILL_SIGMA_DP - GlassOptics.CONTROL_FILL_SIGMA_DP) * panel
        place(fill, 0, fillCell, rightCol, 0, cellWidth, cellHeight, fillSigma, GlassOptics.CELL)
        val edgeTop = cellHeight + GAP
        place(edge, 4, edgeCell, rightCol, edgeTop, cellWidth, cellHeight, GlassOptics.EDGE_SIGMA_DP, GlassOptics.CELL)

        var cellsMaxRight = rightCol + cellWidth
        var cellsMaxBottom = max(halfHeight, edgeTop + cellHeight)

        val blurs = GlassOptics.blurs(panel, density)
        lowSigma = blurs?.first ?: 0f
        highSigma = blurs?.second ?: 0f
        val row1Top = max(halfHeight, edgeTop + cellHeight) + GAP
        if (blurs == null) {
            lowCell.fill(0f)
        } else {
            place(low, 1, lowCell, 0, row1Top, cellWidth, cellHeight, blurs.first, GlassOptics.CELL)
            cellsMaxRight = max(cellsMaxRight, cellWidth)
            cellsMaxBottom = max(cellsMaxBottom, row1Top + cellHeight)
        }
        if (highSigma <= 0f) {
            highCell.fill(0f)
        } else {
            val highLeft = cellWidth + GAP
            place(high, 2, highCell, highLeft, row1Top, cellWidth, cellHeight, highSigma, GlassOptics.CELL)
            cellsMaxRight = max(cellsMaxRight, highLeft + cellWidth)
            cellsMaxBottom = max(cellsMaxBottom, row1Top + cellHeight)
        }
        if (panel < GlassOptics.GLOW_FROM) {
            glowCell.fill(0f)
        } else {
            val glowLeft = (cellWidth + GAP) * 2
            val glowWidth = (alignedWidth / GlassOptics.GLOW_CELL).coerceAtLeast(1)
            val glowHeight = (alignedHeight / GlassOptics.GLOW_CELL).coerceAtLeast(1)
            place(glow, 3, glowCell, glowLeft, row1Top, glowWidth, glowHeight, GlassOptics.GLOW_SIDE_SHARE * sideDp, GlassOptics.GLOW_CELL)
            cellsMaxRight = max(cellsMaxRight, glowLeft + glowWidth)
            cellsMaxBottom = max(cellsMaxBottom, row1Top + glowHeight)
        }

        anchorX = max(width - 1, cellsMaxRight + 1)
        anchorY = max(height - 1, cellsMaxBottom + 1)
        nodeWidth = max(max(width, cellsMaxRight), anchorX + 1)
        nodeHeight = max(max(height, cellsMaxBottom), anchorY + 1)
        return nodeHeight
    }

    private fun place(
        node: RenderNode,
        slot: Int,
        cell: FloatArray,
        left: Int,
        top: Int,
        width: Int,
        height: Int,
        sigmaDp: Float,
        scale: Int,
    ) {
        node.setPosition(left, top, left + width, top + height)
        cell[0] = left.toFloat(); cell[1] = top.toFloat()
        cell[2] = width.toFloat(); cell[3] = height.toFloat()
        val radius = GlassOptics.blurRadius(GlassOptics.cellSigma(sigmaDp * density, scale))
        val effective = if (radius > 0.05f) radius else 0f
        if (blurRadii[slot] != effective) {
            blurRadii[slot] = effective
            node.setRenderEffect(
                if (effective > 0f) RenderEffect.createBlurEffect(effective, effective, Shader.TileMode.CLAMP) else null
            )
        }
    }

    fun record(recording: AndroidCanvas, reRecordHalf: Boolean = true, draw: (AndroidCanvas) -> Unit) {
        val halfUpdated = reRecordHalf || !half.hasDisplayList()
        if (halfUpdated) {
            val canvas = half.beginRecording()
            try {
                canvas.scale(0.5f, 0.5f)
                draw(canvas)
            } finally {
                half.endRecording()
            }
        }
        val halfW = halfCell[2]
        val halfH = halfCell[3]
        if (halfW > 0f && halfH > 0f) {
            recording.save()
            recording.scale(1f / halfW, 1f / halfH)
            recording.drawRenderNode(half)
            recording.restore()
        }
        recording.drawRenderNode(half)
        copy(fill, 0, fillCell, GlassOptics.CELL, halfUpdated, recording)
        copy(low, 1, lowCell, GlassOptics.CELL, halfUpdated, recording)
        copy(high, 2, highCell, GlassOptics.CELL, halfUpdated, recording)
        copy(glow, 3, glowCell, GlassOptics.GLOW_CELL, halfUpdated, recording)
        copy(edge, 4, edgeCell, GlassOptics.CELL, halfUpdated, recording)
        if (halfW > 0f && halfH > 0f) {
            recording.save()
            recording.translate(anchorX.toFloat(), anchorY.toFloat())
            recording.scale(1f / halfW, 1f / halfH)
            recording.drawRenderNode(half)
            recording.restore()
        }
    }

    private fun copy(
        node: RenderNode,
        slot: Int,
        cell: FloatArray,
        scale: Int,
        force: Boolean,
        recording: AndroidCanvas,
    ) {
        val w = cell[2].toInt()
        val h = cell[3].toInt()
        if (w <= 0 || h <= 0) return
        if (force || !node.hasDisplayList() || copyRecordedW[slot] != w || copyRecordedH[slot] != h) {
            val canvas = node.beginRecording()
            try {
                canvas.scale(2f / scale, 2f / scale)
                canvas.drawRenderNode(half)
            } finally {
                node.endRecording()
            }
            copyRecordedW[slot] = w
            copyRecordedH[slot] = h
        }
        recording.drawRenderNode(node)
    }

    private companion object {
        const val GAP = 4
    }
}

/**
 * AGSL Liquid Glass sheet shader controller for a single shape or blended pair of shapes.
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
internal class GlassSheet(
    private val density: Float,
    private var night: Boolean,
    private var shadow: Boolean = true,
) {
    private val shaders = arrayOfNulls<RuntimeShader>(48)

    private var hasB = false
    private var blendPx = 0f
    private var aL = 0f; private var aT = 0f; private var aR = 0f; private var aB = 0f; private var aRad = 0f; private var aSide = 0f
    private var bL = 0f; private var bT = 0f; private var bR = 0f; private var bB = 0f; private var bRad = 0f; private var bSide = 0f
    private var srcW = 0; private var srcH = 0
    private var hasLayers = false
    private var hasPanel = false
    private var hasHigh = false
    private var hasGlow = false
    private var hasEdge = false
    private val halfCell = FloatArray(4)
    private val fillCell = FloatArray(4)
    private val lowCell = FloatArray(4)
    private val highCell = FloatArray(4)
    private val glowCell = FloatArray(4)
    private val edgeCell = FloatArray(4)
    private var lowSigma = 0f
    private var highSigma = 0f
    @ColorInt private var tintColor = AndroidColor.TRANSPARENT
    private var pressVeil = 0f
    private var pressAmount = 0f
    private var touchX = 0f
    private var touchY = 0f
    private var glowRadius = GLOW_RADIUS_DP * density
    private var glowAmount = GLOW_AMOUNT
    private var pressDim = 0f
    private var arcAmount = 0f
    private val lineWidth = LINE_WIDTH_DP * density

    fun setNight(isNight: Boolean) {
        night = isNight
    }

    fun setShadow(enabled: Boolean) {
        shadow = enabled
    }

    fun setTint(@ColorInt color: Int) {
        tintColor = color
    }

    fun setShapes(first: GlassShape, second: GlassShape?, originX: Int, originY: Int, blendPx: Float) {
        aL = (first.bounds.left - originX).toFloat()
        aT = (first.bounds.top - originY).toFloat()
        aR = (first.bounds.right - originX).toFloat()
        aB = (first.bounds.bottom - originY).toFloat()
        aRad = first.radius
        aSide = min(first.bounds.width(), first.bounds.height()) / density
        hasB = second != null
        this.blendPx = if (second == null) 0f else blendPx
        val b = second ?: first
        bL = (b.bounds.left - originX).toFloat()
        bT = (b.bounds.top - originY).toFloat()
        bR = (b.bounds.right - originX).toFloat()
        bB = (b.bounds.bottom - originY).toFloat()
        bRad = b.radius
        bSide = min(b.bounds.width(), b.bounds.height()) / density
    }

    fun setLayers(width: Int, height: Int, layers: GlassLayers?) {
        srcW = width
        srcH = height
        hasLayers = layers != null
        if (layers != null) {
            layers.halfCell.copyInto(halfCell)
            layers.fillCell.copyInto(fillCell)
            layers.lowCell.copyInto(lowCell)
            layers.highCell.copyInto(highCell)
            layers.glowCell.copyInto(glowCell)
            layers.edgeCell.copyInto(edgeCell)
            lowSigma = layers.lowSigma
            highSigma = layers.highSigma
            hasPanel = lowCell[2] > 0f || glowCell[2] > 0f
            hasHigh = highCell[2] > 0f
            hasGlow = glowCell[2] > 0f
            hasEdge = edgeCell[2] > 0f
        } else {
            halfCell.fill(0f); fillCell.fill(0f); lowCell.fill(0f)
            highCell.fill(0f); glowCell.fill(0f); edgeCell.fill(0f)
            lowSigma = 0f; highSigma = 0f
            hasPanel = false; hasHigh = false; hasGlow = false; hasEdge = false
        }
    }

    fun setPress(amount: Float, x: Float, y: Float) {
        pressAmount = amount
        touchX = x
        touchY = y
    }

    private fun shadowReachDp(panelT: Float): Float {
        if (!shadow) return 0f
        val sig = 4f + 20f * panelT
        return (1.9f + 0.9f * panelT) * sig
    }

    fun effect(): RenderEffect {
        val pressed = pressAmount > 0f
        val panelVariant = hasPanel || aSide > 64f || (hasB && bSide > 64f)
        val dualMode = if (!hasB) 0 else if (blendPx > 0f) 2 else 1
        val key = (if (night) 24 else 0) + dualMode * 8 + (if (panelVariant) 4 else 0) +
            (if (hasLayers) 2 else 0) + (if (pressed) 1 else 0)
        val shader = shaders[key] ?: RuntimeShader(
            shaderSource(night, dualMode, panelVariant, hasLayers, pressed)
        ).also { shaders[key] = it }
        pushUniforms(shader, dualMode, panelVariant, hasLayers, pressed)
        return RenderEffect.createRuntimeShaderEffect(shader, "content")
    }

    private fun pushUniforms(
        shader: RuntimeShader,
        dualMode: Int,
        panel: Boolean,
        layered: Boolean,
        pressed: Boolean,
    ) {
        val invD = 1f / density
        val maxSrcX = max(0.5f, srcW - 0.5f)
        val maxSrcY = max(0.5f, srcH - 0.5f)
        shader.setFloatUniform("coordScale", 1f)
        shader.setFloatUniform("density", density)
        shader.setFloatUniform("invDensity", invD)
        shader.setFloatUniform("outsideLimit", max(1f, 0.85f * density))
        shader.setFloatUniform("dropShift", 8f * density)
        shader.setFloatUniform("sourceLimit", srcW.toFloat(), srcH.toFloat())
        shader.setFloatUniform("maxSource", maxSrcX, maxSrcY)
        shader.setColorUniform("tint", tintColor)

        val aCx = (aL + aR) * 0.5f
        val aCy = (aT + aB) * 0.5f
        val aHx = (aR - aL) * 0.5f
        val aHy = (aB - aT) * 0.5f
        val aRClamped = max(aRad, 0.001f)
        shader.setFloatUniform("centerA", aCx, aCy)
        shader.setFloatUniform("innerA", aHx - aRad, aHy - aRad)
        shader.setFloatUniform("radA", aRad, 1f / aRClamped, -0.43f * aRClamped)
        shader.setFloatUniform(
            "roomA",
            ((aHx - aRad) / (0.45f * aRClamped)).coerceIn(0f, 1f),
            ((aHy - aRad) / (0.45f * aRClamped)).coerceIn(0f, 1f),
        )
        shader.setFloatUniform("sideA", aSide)
        val tA = ((aSide - 64f) / 96f).coerceIn(0f, 1f)
        val sigA = 4f + 20f * tA
        val shScaleA = if (shadow) 0.3f * (0.04f + (if (night) 0.56f else 0.36f) * tA) else 0f
        shader.setFloatUniform("shadowA", shScaleA, 1f / sigA, shadowReachDp(tA))

        if (dualMode > 0) {
            val bCx = (bL + bR) * 0.5f
            val bCy = (bT + bB) * 0.5f
            val bHx = (bR - bL) * 0.5f
            val bHy = (bB - bT) * 0.5f
            val bRClamped = max(bRad, 0.001f)
            shader.setFloatUniform("centerB", bCx, bCy)
            shader.setFloatUniform("innerB", bHx - bRad, bHy - bRad)
            shader.setFloatUniform("radB", bRad, 1f / bRClamped, -0.43f * bRClamped)
            shader.setFloatUniform(
                "roomB",
                ((bHx - bRad) / (0.45f * bRClamped)).coerceIn(0f, 1f),
                ((bHy - bRad) / (0.45f * bRClamped)).coerceIn(0f, 1f),
            )
            shader.setFloatUniform("sideB", bSide)
            if (dualMode == 2) {
                shader.setFloatUniform("blend", blendPx)
                shader.setFloatUniform("invBlend", 1f / max(blendPx, 0.0001f))
            }
            val tB = ((bSide - 64f) / 96f).coerceIn(0f, 1f)
            val sigB = 4f + 20f * tB
            val shScaleB = if (shadow) 0.3f * (0.04f + (if (night) 0.56f else 0.36f) * tB) else 0f
            shader.setFloatUniform("shadowB", shScaleB, 1f / sigB, shadowReachDp(tB))
        }

        if (layered) {
            val halfMaxX = max(0.5f, halfCell[2] - 0.5f)
            val halfMaxY = max(0.5f, halfCell[3] - 0.5f)
            shader.setFloatUniform("halfClamp", min(maxSrcX * 0.5f, halfMaxX), min(maxSrcY * 0.5f, halfMaxY))
            shader.setFloatUniform("fillOrigin", fillCell[0], fillCell[1])
            shader.setFloatUniform("fillMax", max(0.5f, fillCell[2] - 0.5f), max(0.5f, fillCell[3] - 0.5f))
            shader.setFloatUniform("hasEdge", if (hasEdge) 1f else 0f)
            shader.setFloatUniform("edgeOrigin", edgeCell[0], edgeCell[1])
            shader.setFloatUniform("edgeMax", max(0.5f, edgeCell[2] - 0.5f), max(0.5f, edgeCell[3] - 0.5f))
            if (panel) {
                shader.setFloatUniform("hasLow", if (lowCell[2] > 0f) 1f else 0f)
                shader.setFloatUniform("lowOrigin", lowCell[0], lowCell[1])
                shader.setFloatUniform("lowMax", max(0.5f, lowCell[2] - 0.5f), max(0.5f, lowCell[3] - 0.5f))
                shader.setFloatUniform("hasHigh", if (hasHigh) 1f else 0f)
                shader.setFloatUniform("highOrigin", highCell[0], highCell[1])
                shader.setFloatUniform("highMax", max(0.5f, highCell[2] - 0.5f), max(0.5f, highCell[3] - 0.5f))
                shader.setFloatUniform("hasGlow", if (hasGlow) 1f else 0f)
                shader.setFloatUniform("glowOrigin", glowCell[0], glowCell[1])
                shader.setFloatUniform("glowMax", max(0.5f, glowCell[2] - 0.5f), max(0.5f, glowCell[3] - 0.5f))
                val v1 = lowSigma * lowSigma
                val v2 = highSigma * highSigma
                shader.setFloatUniform("panelV", v1, 1f / max(v1, 0.0001f), 1f / max(v2 - v1, 0.0001f))
            }
        }

        if (pressed) {
            shader.setFloatUniform("press", pressAmount)
            shader.setFloatUniform("pressVeil", pressVeil)
            shader.setFloatUniform("touch", touchX, touchY)
            shader.setFloatUniform("invGlow", 1f / max(glowRadius, 0.001f))
            shader.setFloatUniform("glowAmount", glowAmount)
            shader.setFloatUniform("pressDim", pressDim)
            shader.setFloatUniform("arcAmount", arcAmount)
            shader.setFloatUniform("lineWidth", lineWidth)
        }
    }

    private companion object {
        const val LINE_WIDTH_DP = 0.7f
        const val GLOW_RADIUS_DP = 56f
        const val GLOW_AMOUNT = 0.22f

        private val cachedSources = ConcurrentHashMap<Int, String>()

        private fun shaderSource(night: Boolean, dualMode: Int, panel: Boolean, layered: Boolean, pressed: Boolean): String {
            val key = dualMode * 16 + (if (night) 8 else 0) + (if (panel) 4 else 0) + (if (layered) 2 else 0) + (if (pressed) 1 else 0)
            return cachedSources.computeIfAbsent(key) { buildShader(night, dualMode, panel, layered, pressed) }
        }

        private const val SHARED_MATH = """
            float roundedFast(float2 p, float2 center, float2 inner, float radius) {
                float2 q = abs(p - center) - inner;
                return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
            }

            float2 roundedGradQ(float2 rel, float2 q) {
                float2 s = float2(rel.x < 0.0 ? -1.0 : 1.0, rel.y < 0.0 ? -1.0 : 1.0);
                if (q.x > 0.0 && q.y > 0.0) {
                    float len = length(q);
                    return len > 0.0001 ? s * (q / len) : float2(0.0, -1.0);
                }
                float diff = q.x - q.y;
                if (abs(diff) < 1.0) {
                    float w = clamp(0.5 + 0.5 * diff, 0.0, 1.0);
                    float2 g = float2(s.x * w, s.y * (1.0 - w));
                    float gl = length(g);
                    return gl > 0.0001 ? g / gl : float2(0.0, -1.0);
                }
                return diff > 0.0 ? float2(s.x, 0.0) : float2(0.0, s.y);
            }

            float ease(float along) {
                float turn = cos(clamp((along - 0.1) * 0.94339623, -0.5, 0.5) * 3.14159265);
                return 0.017 * turn * turn;
            }

            float easedQ(float2 q, float3 rad, float2 room) {
                if (room.x <= 0.0 && room.y <= 0.0) return 0.0;
                if (q.x <= rad.z && q.y <= rad.z) return 0.0;
                float ex = 0.0;
                if (room.x > 0.0 && q.y > 0.0 && q.x > rad.z) {
                    float alongX = q.x > 0.0 ? atan(q.x, q.y) : q.x * rad.y;
                    if (alongX < 0.63) ex = room.x * ease(alongX);
                }
                float ey = 0.0;
                if (room.y > 0.0 && q.x > 0.0 && q.y > rad.z) {
                    float alongY = q.y > 0.0 ? atan(q.y, q.x) : q.y * rad.y;
                    if (alongY < 0.63) ey = room.y * ease(alongY);
                }
                return rad.x * (ex + ey);
            }

            float tailPos(float z) {
                float az = z * 0.70710678;
                float d = 1.0 + az * (0.278393 + az * (0.230389 + az * (0.000972 + az * 0.078108)));
                float d2 = d * d;
                return 0.5 / (d2 * d2);
            }

            float oneMinusBelow(float x) {
                return x >= 0.0 ? tailPos(x) : 1.0 - tailPos(-x);
            }

            float innerShadowAmt(float x) {
                float u = x * x * 0.01;
                return 0.01865 / (1.0 + u * (1.787441 + u * (2.266635 + u * (1.059242 + u * 0.660798))));
            }

            float pow43(float u) {
                float s = sqrt(u);
                return u * (0.122202 + s * (1.220128 + s * (-0.478813 + s * 0.136637)));
            }

            float3 vibrant(float3 c) {
                return float3(
                    dot(c, float3(1.1202, -0.1894, -0.0190)),
                    dot(c, float3(-0.0563, 0.9871, -0.0191)),
                    dot(c, float3(-0.0563, -0.1893, 1.1574))
                ) + 0.1471;
            }
        """

        private fun buildShader(night: Boolean, dualMode: Int, panel: Boolean, layered: Boolean, pressed: Boolean): String {
            val dual = dualMode > 0
            val blended = dualMode == 2
            val dualUniforms = if (dual) """
                uniform float2 centerB;
                uniform float2 innerB;
                uniform float3 radB;
                uniform float2 roomB;
                uniform float sideB;
                ${if (blended) "uniform float blend;\nuniform float invBlend;" else ""}
                uniform float3 shadowB;
            """ else ""
            val layerUniforms = if (layered) """
                uniform float2 halfClamp;
                uniform float2 fillOrigin;
                uniform float2 fillMax;
                uniform float hasEdge;
                uniform float2 edgeOrigin;
                uniform float2 edgeMax;
            """ else ""
            val panelUniforms = if (layered && panel) """
                uniform float hasLow;
                uniform float2 lowOrigin;
                uniform float2 lowMax;
                uniform float hasHigh;
                uniform float2 highOrigin;
                uniform float2 highMax;
                uniform float hasGlow;
                uniform float2 glowOrigin;
                uniform float2 glowMax;
                uniform float3 panelV;
            """ else ""
            val pressUniforms = if (pressed) """
                uniform float press;
                uniform float pressVeil;
                uniform float2 touch;
                uniform float invGlow;
                uniform float glowAmount;
                uniform float pressDim;
                uniform float arcAmount;
                uniform float lineWidth;
            """ else ""

            val sharpFn = if (layered) """
                float3 sharp(float2 q) {
                    return content.eval(clamp(q * 0.5, float2(0.5), halfClamp)).rgb;
                }
                float3 sampleCell(float2 q, float2 origin, float2 cellMax, float invScale) {
                    return content.eval(origin + clamp(q * invScale, float2(0.5), cellMax)).rgb;
                }
            """ else """
                float3 sharp(float2 q) {
                    return content.eval(clamp(q, float2(0.5), maxSource)).rgb;
                }
            """

            val faceFn = when {
                !panel && !night -> """
                    float3 face(float3 c) {
                        float luma = dot(c, LUMA);
                        float3 chroma = c - luma;
                        float grey = 0.42 + luma * (0.60 - 0.04 * luma);
                        float gain = 1.04 + 0.06 * luma;
                        return clamp(grey + chroma * gain, 0.0, 1.0);
                    }
                """
                !panel && night -> """
                    float3 face(float3 c) {
                        float luma = dot(c, LUMA);
                        float3 chroma = c - luma;
                        float grey = 0.04 + luma * (0.94 - 0.12 * luma);
                        float gain = 1.18 - 0.06 * luma;
                        return clamp(grey + chroma * gain, 0.0, 1.0);
                    }
                """
                panel && !night -> """
                    float3 face(float3 c, float t, float t2) {
                        float luma = dot(c, LUMA);
                        float3 chroma = c - luma;
                        float grey = 0.44 + 0.04 * t + luma * (0.58 - 0.04 * luma);
                        float gain = 1.04 + 0.06 * luma;
                        float3 control = (0.42 + luma * (0.60 - 0.04 * luma)) + chroma * (1.04 + 0.06 * luma);
                        return clamp(mix(control, grey + chroma * gain, t), 0.0, 1.0);
                    }
                """
                else -> """
                    float3 face(float3 c, float t, float t2) {
                        float luma = dot(c, LUMA);
                        float3 chroma = c - luma;
                        float ease = 0.18 + 0.10 * t2;
                        float grey = 0.06 + luma * (0.92 - ease * luma);
                        float gain = 1.14 - 0.06 * luma;
                        float3 control = (0.04 + luma * (0.94 - 0.12 * luma)) + chroma * (1.18 - 0.06 * luma);
                        return clamp(mix(control, grey + chroma * gain, t), 0.0, 1.0);
                    }
                """
            }

            val outerShadowBody = if (dual) """
                float shade = 0.0;
                if (shadowA.x > 0.0) {
                    float dropA = roundedFast(p - float2(0.0, dropShift), centerA, innerA, radA.x) * invDensity;
                    if (dropA < shadowA.z) shade = shadowA.x * oneMinusBelow(dropA * shadowA.y);
                }
                if (shadowB.x > 0.0) {
                    float dropB = roundedFast(p - float2(0.0, dropShift), centerB, innerB, radB.x) * invDensity;
                    if (dropB < shadowB.z) {
                        float shadeB = shadowB.x * oneMinusBelow(dropB * shadowB.y);
                        shade = 1.0 - (1.0 - shade) * (1.0 - shadeB);
                    }
                }
                return shade;
            """ else """
                if (shadowA.x <= 0.0) return 0.0;
                float dropA = roundedFast(p - float2(0.0, dropShift), centerA, innerA, radA.x) * invDensity;
                return dropA < shadowA.z ? shadowA.x * oneMinusBelow(dropA * shadowA.y) : 0.0;
            """

            val rawSdfBlock = when (dualMode) {
                0 -> """
                    float2 relA = p - centerA;
                    float2 qA = abs(relA) - innerA;
                    float aRaw = length(max(qA, float2(0.0))) + min(max(qA.x, qA.y), 0.0) - radA.x;
                    float dRaw = aRaw;
                """
                1 -> """
                    float2 relA = p - centerA;
                    float2 qA = abs(relA) - innerA;
                    float aRaw = length(max(qA, float2(0.0))) + min(max(qA.x, qA.y), 0.0) - radA.x;
                    float2 relB = p - centerB;
                    float2 qB = abs(relB) - innerB;
                    float bRaw = length(max(qB, float2(0.0))) + min(max(qB.x, qB.y), 0.0) - radB.x;
                    float dRaw = min(aRaw, bRaw);
                """
                else -> """
                    float2 relA = p - centerA;
                    float2 qA = abs(relA) - innerA;
                    float aRaw = length(max(qA, float2(0.0))) + min(max(qA.x, qA.y), 0.0) - radA.x;
                    float2 relB = p - centerB;
                    float2 qB = abs(relB) - innerB;
                    float bRaw = length(max(qB, float2(0.0))) + min(max(qB.x, qB.y), 0.0) - radB.x;
                    float hRaw = max(blend - abs(aRaw - bRaw), 0.0) * invBlend;
                    float dRaw = min(aRaw, bRaw) - hRaw * hRaw * blend * 0.25;
                """
            }

            val exactSdfBlock = when (dualMode) {
                0 -> """
                    float d = aRaw + easedQ(qA, radA, roomA);
                    float m = sideA;
                """
                1 -> """
                    float d;
                    float m;
                    if (aRaw + 0.02 * radA.x < bRaw) {
                        d = aRaw + easedQ(qA, radA, roomA);
                        m = sideA;
                    } else if (bRaw + 0.02 * radB.x < aRaw) {
                        d = bRaw + easedQ(qB, radB, roomB);
                        m = sideB;
                    } else {
                        float a = aRaw + easedQ(qA, radA, roomA);
                        float b = bRaw + easedQ(qB, radB, roomB);
                        d = min(a, b);
                        m = a <= b ? sideA : sideB;
                    }
                """
                else -> """
                    float a = aRaw + easedQ(qA, radA, roomA);
                    float b = bRaw + easedQ(qB, radB, roomB);
                    float h = max(blend - abs(a - b), 0.0) * invBlend;
                    float d = min(a, b) - h * h * blend * 0.25;
                    float mine = clamp(0.5 + 0.5 * (b - a) * invBlend, 0.0, 1.0);
                    float m = mix(sideB, sideA, mine);
                """
            }

            val normalCall = when (dualMode) {
                0 -> "n = roundedGradQ(relA, qA);"
                1 -> "n = aRaw <= bRaw ? roundedGradQ(relA, qA) : roundedGradQ(relB, qB);"
                else -> """
                    float diff = aRaw - bRaw;
                    if (abs(diff) >= blend) {
                        n = aRaw <= bRaw ? roundedGradQ(relA, qA) : roundedGradQ(relB, qB);
                    } else {
                        float w = 0.5 + 0.5 * diff * invBlend;
                        float2 g = mix(roundedGradQ(relA, qA), roundedGradQ(relB, qB), w);
                        float gl = length(g);
                        n = gl > 0.0001 ? g / gl : float2(0.0, -1.0);
                    }
                """
            }

            val droppedExpr = when (dualMode) {
                0 -> "float dropped = roundedFast(p - float2(0.0, dropShift), centerA, innerA, radA.x) * invDensity;"
                1 -> """
                    float2 pd = p - float2(0.0, dropShift);
                    float droppedPx;
                    if (aRaw + 2.0 * dropShift < bRaw) {
                        droppedPx = roundedFast(pd, centerA, innerA, radA.x);
                    } else if (bRaw + 2.0 * dropShift < aRaw) {
                        droppedPx = roundedFast(pd, centerB, innerB, radB.x);
                    } else {
                        droppedPx = min(roundedFast(pd, centerA, innerA, radA.x), roundedFast(pd, centerB, innerB, radB.x));
                    }
                    float dropped = droppedPx * invDensity;
                """
                else -> """
                    float2 pd = p - float2(0.0, dropShift);
                    float droppedPx;
                    if (aRaw + 2.0 * dropShift + blend < bRaw) {
                        droppedPx = roundedFast(pd, centerA, innerA, radA.x);
                    } else if (bRaw + 2.0 * dropShift + blend < aRaw) {
                        droppedPx = roundedFast(pd, centerB, innerB, radB.x);
                    } else {
                        float da = roundedFast(pd, centerA, innerA, radA.x);
                        float db = roundedFast(pd, centerB, innerB, radB.x);
                        float hd = max(blend - abs(da - db), 0.0) * invBlend;
                        droppedPx = min(da, db) - hd * hd * blend * 0.25;
                    }
                    float dropped = droppedPx * invDensity;
                """
            }

            val aroundWideExpr = if (layered) "sampleCell(p, fillOrigin, fillMax, 0.25)" else "page"
            val aroundNightLine = if (night) """
                float line = clamp((75.0 - turn) * 0.01818182, 0.0, 1.0) * clamp(1.12 + 1.344 * min(deep, 0.0), 0.0, 1.0);
                float3 ring = 0.65 * wide * clamp(1.0 - 1.15 * (dot(wide, LUMA) - 0.55), 0.0, 1.0);
            """ else """
                float line = (0.35 + 0.65 * clamp((75.0 - turn) * 0.01818182, 0.0, 1.0)) * clamp(1.12 + 1.344 * min(deep, 0.0), 0.0, 1.0);
                float3 ring = 0.65 * wide;
            """

            // Keep the refracted sample dominant at the rim and soften the center behind labels.
            val controlBlur = "mix(0.32, 0.64, smoothstep(1.0, 9.5, deep))"
            val sampleBaseBlock = if (layered && panel) """
                float t = clamp((m - 64.0) * 0.01041667, 0.0, 1.0);
                float t2 = clamp((m - 64.0) * 0.025, 0.0, 1.0);
                float3 c;
                if (hasLow > 0.5 && t > 0.0) {
                    float o0 = 0.68 * t;
                    float o1 = 0.48 * t;
                    float mid = m * 0.5;
                    float opacity = o0 + (o1 - o0) * clamp((mid - deep) / max(mid - 1.0, 0.001), 0.0, 1.0);
                    float v = 100.0 * opacity * opacity;
                    float wLow = clamp(v * panelV.y, 0.0, 1.0);
                    float wHigh = hasHigh > 0.5 ? clamp((v - panelV.x) * panelV.z, 0.0, 1.0) : 0.0;
                    if (wHigh >= 1.0) {
                        c = sampleCell(q, highOrigin, highMax, 0.25);
                    } else {
                        if (wLow >= 1.0) {
                            c = sampleCell(q, lowOrigin, lowMax, 0.25);
                        } else if (wLow <= 0.0) {
                            c = sharp(q);
                        } else {
                            c = mix(sharp(q), sampleCell(q, lowOrigin, lowMax, 0.25), wLow);
                        }
                        if (wHigh > 0.0) c = mix(c, sampleCell(q, highOrigin, highMax, 0.25), wHigh);
                    }
                } else {
                    c = sharp(q);
                }
                float3 wide = sampleCell(mix(q, p, t), fillOrigin, fillMax, 0.25);
                c = mix(c, wide, mix($controlBlur, 0.5, t));
                c = mix(c, ${if (night) "min(c, wide)" else "max(c, wide)"}, 0.9 * t);
                if (hasEdge > 0.5 && deep < EDGE_DEPTH) {
                    float line = EDGE_SHARE * clamp(1.0 - deep, 0.0, 1.0);
                    if (line > 0.0) c = mix(c, sampleCell(p + n * (max(16.0, 0.25 * m) * EDGE_REACH * density), edgeOrigin, edgeMax, 0.25), line);
                }
                float3 color = face(c, t, t2);
                if (hasGlow > 0.5 && t > 0.0) {
                    color = mix(color, face(sampleCell(p, glowOrigin, glowMax, 0.125), t, t2), 0.1 * t * t);
                }
            """ else if (layered) """
                float3 c = sharp(q);
                float3 soft = sampleCell(q, fillOrigin, fillMax, 0.25);
                c = mix(c, soft, $controlBlur);
                if (hasEdge > 0.5 && deep < EDGE_DEPTH) {
                    float line = EDGE_SHARE * clamp(1.0 - deep, 0.0, 1.0);
                    if (line > 0.0) c = mix(c, sampleCell(p + n * (max(16.0, 0.25 * m) * EDGE_REACH * density), edgeOrigin, edgeMax, 0.25), line);
                }
                float3 color = face(c);
            """ else """
                float3 c = sharp(q);
                float3 color = ${if (panel) "face(c, clamp((m - 64.0) * 0.01041667, 0.0, 1.0), clamp((m - 64.0) * 0.025, 0.0, 1.0))" else "face(c)"};
            """

            val pressVeilLine = if (pressed) "color = mix(color, float3(1.0), pressVeil * press);" else ""
            val pressBlock = if (pressed) """
                float inside = -d;
                float away = length(p - touch) * invGlow;
                float light = exp(-away * away);
                color *= 1.0 - pressDim * press * (1.0 - light) * (1.0 - smoothstep(0.0, lineWidth * RIM_SHADE, inside));
                color = mix(color, float3(1.0), glowAmount * press * light);
                float arc = away * 0.52631579;
                color = mix(color, float3(1.0), arcAmount * press * exp(-arc * arc)
                    * (1.0 - smoothstep(lineWidth * 1.5, lineWidth * 5.0, inside)));
            """ else ""

            return """
                uniform shader content;
                uniform float coordScale;
                uniform float2 centerA;
                uniform float2 innerA;
                uniform float3 radA;
                uniform float2 roomA;
                uniform float sideA;
                uniform float3 shadowA;
                uniform float density;
                uniform float invDensity;
                uniform float outsideLimit;
                uniform float dropShift;
                uniform float2 sourceLimit;
                uniform float2 maxSource;
                layout(color) uniform half4 tint;
                $dualUniforms
                $layerUniforms
                $panelUniforms
                $pressUniforms

                const float3 LUMA = float3(0.2126, 0.7152, 0.0722);
                const float RIM_SHADE = 10.0;
                const float EDGE_SHARE = 0.6;
                const float EDGE_DEPTH = 1.0;
                const float EDGE_REACH = 0.875;

                $SHARED_MATH

                float outerShadow(float2 p) {
                    $outerShadowBody
                }

                $sharpFn
                $faceFn

                half4 main(float2 fragCoord) {
                    float2 p = fragCoord * coordScale;
                    if (p.x >= sourceLimit.x || p.y >= sourceLimit.y) return half4(0.0);
                    p = min(p, maxSource);
                    $rawSdfBlock
                    if (dRaw > outsideLimit) {
                        return half4(0.0, 0.0, 0.0, half(outerShadow(p)));
                    }

                    $exactSdfBlock
                    float deep = -d * invDensity;
                    float height = min(m * 0.25, 20.0) * density;
                    float2 n = float2(0.0, -1.0);
                    float cover = 1.0;
                    if (-d < height || deep < 8.7 || d > -1.5) {
                        $normalCall
                        if (d > -1.5) {
                            cover = clamp(0.5 - d / (abs(n.x) + abs(n.y)), 0.0, 1.0);
                        }
                    }

                    half4 around = half4(0.0);
                    if (cover < 1.0) {
                        float shade = outerShadow(p);
                        float3 keep = float3(1.0 - shade);
                        float3 page = float3(0.0);
                        if (deep > -0.85) {
                            page = sharp(p);
                            float3 wide = $aroundWideExpr;
                            float ny = abs(n.y);
                            float turn = 90.0 - sqrt(max(1.0 - ny, 0.0)) * (89.99613 + ny * (-12.15326 + ny * (4.25484 - ny * 1.07311)));
                            $aroundNightLine
                            keep *= 1.0 - line * (1.0 - ring);
                        }
                        float alpha = 1.0 - min(keep.r, min(keep.g, keep.b));
                        around = half4(half3(page * (keep - 1.0 + alpha)), half(alpha));
                    }
                    if (cover <= 0.0) return around;

                    float2 q = p;
                    if (-d < height) {
                        float amount = min(m * 0.5, 48.0) * density;
                        float u = 1.0 - clamp(-d / height, 0.0, 1.0);
                        // Dampen vertical refraction to prevent horizontal text beneath top/bottom rims from smearing into vertical streaks.
                        float2 refractN = float2(n.x, n.y * 0.42);
                        q = p - refractN * (amount * (1.0 - sqrt(max(1.0 - u * u, 0.0))));
                    }

                    $sampleBaseBlock
                    color = mix(color, float3(tint.rgb), float(tint.a));
                    $pressVeilLine
                    if (deep < 21.0) {
                        $droppedExpr
                        if (abs(dropped) < 13.0) {
                            color *= 1.0 - innerShadowAmt(dropped);
                        }
                    }
                    if (deep < 8.7) {
                        float facing = abs(n.y);
                        if (facing > 0.1736) {
                            float off = sqrt(max(1.0 - facing, 0.0)) * (89.99613 + facing * (-12.15326 + facing * (4.25484 - facing * 1.07311)));
                            float edge = 0.0;
                            if (off < 58.0) {
                                float far = 1.0 - deep * 0.11494253;
                                edge = 0.374 * pow43(1.0 - off * 0.01724138) * far * far;
                            }
                            if (deep < 1.24 && off < 80.0) {
                                edge += 1.45 * pow43(1.0 - off * 0.0125) * clamp(1.0 - deep * 0.8064516, 0.0, 1.0);
                            }
                            if (edge > 0.0) color = clamp(color + edge * (vibrant(color) - color), 0.0, 1.0);
                            float control = 1.0 - clamp((m - 64.0) * 0.01041667, 0.0, 1.0);
                            float specular = 0.52 * control * smoothstep(0.32, 1.0, facing) * (1.0 - smoothstep(0.0, 1.8, deep));
                            color = mix(color, float3(1.0), specular);
                        }
                        float rimSheen = 0.18 * (1.0 - smoothstep(0.0, 1.1, deep));
                        color = mix(color, float3(1.0), rimSheen);
                    }
                    $pressBlock
                    return around * half(1.0 - cover) + half4(half3(color * cover), half(cover));
                }
            """.trimIndent()
        }
    }
}

/**
 * Selection mark renderer: blurs the underlying glass within the selection's bounds
 * and applies an optical day/night color matrix through an eased rounded-rect mask.
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
internal class GlassSelection(private val density: Float, private val night: Boolean) {
    private var node = RenderNode("idj-glass-selection")
    private val mask = RuntimeShader(MASK)
    private val toned: RenderEffect
    private val placedBounds = RectF()
    private var placedRadius = Float.NaN
    private var placedLeft = 0
    private var placedTop = 0
    private var placedGlass: RenderNode? = null

    init {
        val radius = GlassOptics.blurRadius(GlassOptics.MARK_SIGMA_DP * density)
        toned = RenderEffect.createColorFilterEffect(
            ColorMatrixColorFilter(if (night) NIGHT else DAY),
            RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP),
        )
    }

    fun draw(canvas: AndroidCanvas, mark: GlassMark, glass: RenderNode, left: Int, top: Int) {
        if (mark.alpha <= 0f || mark.bounds.isEmpty) return
        val x = floor(mark.bounds.left).toInt()
        val y = floor(mark.bounds.top).toInt()
        val glassSwapped = placedGlass != null && glass !== placedGlass
        if (glassSwapped) node = RenderNode("idj-glass-selection")
        node.alpha = mark.alpha.coerceIn(0f, 1f)
        val geometryChanged = glassSwapped || mark.bounds != placedBounds || mark.radius != placedRadius ||
            left != placedLeft || top != placedTop || glass !== placedGlass || !node.hasDisplayList()
        if (geometryChanged) {
            val l = mark.bounds.left - x
            val t = mark.bounds.top - y
            val r = mark.bounds.right - x
            val b = mark.bounds.bottom - y
            val hx = (r - l) * 0.5f
            val hy = (b - t) * 0.5f
            val rad = mark.radius
            val rClamped = max(rad, 0.001f)
            node.setPosition(0, 0, ceil(mark.bounds.right).toInt() - x, ceil(mark.bounds.bottom).toInt() - y)
            mask.setFloatUniform("center", (l + r) * 0.5f, (t + b) * 0.5f)
            mask.setFloatUniform("inner", hx - rad, hy - rad)
            mask.setFloatUniform("rad", rad, 1f / rClamped, -0.43f * rClamped)
            mask.setFloatUniform(
                "room",
                ((hx - rad) / (0.45f * rClamped)).coerceIn(0f, 1f),
                ((hy - rad) / (0.45f * rClamped)).coerceIn(0f, 1f),
            )
            node.setRenderEffect(RenderEffect.createChainEffect(RenderEffect.createRuntimeShaderEffect(mask, "content"), toned))
            val recording = node.beginRecording()
            try {
                recording.translate((left - x).toFloat(), (top - y).toFloat())
                recording.drawRenderNode(glass)
            } finally {
                node.endRecording()
            }
            placedBounds.set(mark.bounds)
            placedRadius = mark.radius
            placedLeft = left
            placedTop = top
            placedGlass = glass
        }
        canvas.save()
        canvas.translate(x.toFloat(), y.toFloat())
        canvas.drawRenderNode(node)
        canvas.restore()
    }

    private companion object {
        val DAY = ColorMatrix(
            floatArrayOf(
                1.1851f, -0.0502f, -0.0050f, 0f, -0.2f * 255f,
                -0.0149f, 1.1499f, -0.0051f, 0f, -0.2f * 255f,
                -0.0149f, -0.0500f, 1.1949f, 0f, -0.2f * 255f,
                0f, 0f, 0f, 1f, 0f,
            )
        )
        val NIGHT = ColorMatrix(
            floatArrayOf(
                1.1298f, -0.2361f, -0.0237f, 0f, -0.07f * 255f,
                -0.0701f, 0.9640f, -0.0238f, 0f, -0.07f * 255f,
                -0.0702f, -0.2360f, 1.1762f, 0f, -0.07f * 255f,
                0f, 0f, 0f, 1f, 0f,
            )
        )
        val MASK = """
            uniform shader content;
            uniform float2 center;
            uniform float2 inner;
            uniform float3 rad;
            uniform float2 room;

            float ease(float along) {
                float turn = cos(clamp((along - 0.1) * 0.94339623, -0.5, 0.5) * 3.14159265);
                return 0.017 * turn * turn;
            }

            half4 main(float2 p) {
                float2 q = abs(p - center) - inner;
                float d = length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - rad.x;
                if (d >= 0.5) return half4(0.0);
                if (d <= -0.5 - 0.02 * rad.x) return content.eval(p);
                float e = 0.0;
                if ((room.x > 0.0 || room.y > 0.0) && (q.x > rad.z || q.y > rad.z)) {
                    float ex = 0.0;
                    if (room.x > 0.0 && q.y > 0.0 && q.x > rad.z) {
                        float alongX = q.x > 0.0 ? atan(q.x, q.y) : q.x * rad.y;
                        if (alongX < 0.63) ex = room.x * ease(alongX);
                    }
                    float ey = 0.0;
                    if (room.y > 0.0 && q.x > 0.0 && q.y > rad.z) {
                        float alongY = q.y > 0.0 ? atan(q.y, q.x) : q.y * rad.y;
                        if (alongY < 0.63) ey = room.y * ease(alongY);
                    }
                    e = rad.x * (ex + ey);
                }
                return content.eval(p) * half(clamp(0.5 - d - e, 0.0, 1.0));
            }
        """.trimIndent()
    }
}

/**
 * Clear refractive selection lens shader for active tab/segment pills.
 * Bends what lies under its rim with subtle dispersion and specular edge lighting.
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
internal class GlassLens(
    private val density: Float,
    private var dark: Boolean,
) {
    private val shader = RuntimeShader(LENS_SHADER)
    private var strength = 1f
    @ColorInt private var tintColor = AndroidColor.TRANSPARENT
    private var aL = 0f; private var aT = 0f; private var aR = 0f; private var aB = 0f; private var aRad = 0f
    private var band = 1f
    private var depth = 0f
    private var highlight = 1f
    private val lineWidth = 0.7f * density

    fun setDark(isDark: Boolean) {
        dark = isDark
    }

    fun setTint(@ColorInt color: Int) {
        tintColor = color
    }

    fun setStrength(share: Float) {
        strength = share.coerceIn(0f, 1f)
    }

    fun setShape(shape: GlassShape, originX: Int, originY: Int) {
        aL = (shape.bounds.left - originX).toFloat()
        aT = (shape.bounds.top - originY).toFloat()
        aR = (shape.bounds.right - originX).toFloat()
        aB = (shape.bounds.bottom - originY).toFloat()
        aRad = shape.radius
        val thickness = shape.bounds.height().toFloat().coerceAtLeast(1f)
        band = max(min(thickness * 0.24f, 13f * density), 0.0001f)
        depth = min(thickness * 0.26f, 15f * density)
        highlight = min(thickness * 0.22f, 3.6f * density)
    }

    fun effect(): RenderEffect {
        val aHx = (aR - aL) * 0.5f
        val aHy = (aB - aT) * 0.5f
        shader.setFloatUniform("centerA", (aL + aR) * 0.5f, (aT + aB) * 0.5f)
        shader.setFloatUniform("innerA", aHx - aRad, aHy - aRad)
        shader.setFloatUniform("radiusA", aRad)
        shader.setFloatUniform("invBand", 1f / band)
        shader.setFloatUniform("depth", depth * strength)
        shader.setFloatUniform("dispersion", 0.075f)
        shader.setFloatUniform("cyan", 0.14f * strength)
        shader.setColorUniform("tint", tintColor)
        val rimAlpha = (if (dark) 0.34f else 0.72f) * strength
        shader.setFloatUniform("rim", 1f, 1f, 1f, rimAlpha)
        val lineVal = if (dark) 1f else 0f
        val lineAlpha = (if (dark) 0.14f else 0.10f) * strength
        shader.setFloatUniform("line", lineVal, lineVal, lineVal, lineAlpha)
        shader.setFloatUniform("lineWidth", lineWidth)
        shader.setFloatUniform("invHighlightPos", 1f / max(highlight * 0.75f, 0.0001f))
        shader.setFloatUniform("invHighlightNeg", 1f / max(highlight, 0.0001f))
        shader.setFloatUniform("shadow", 0.024f * strength)
        shader.setFloatUniform("shadowReach", 20f * density)
        shader.setFloatUniform("shadowDrop", 6f * density)
        return RenderEffect.createRuntimeShaderEffect(shader, "content")
    }

    private companion object {
        const val LENS_SHADER = """
            uniform shader content;
            uniform float2 centerA;
            uniform float2 innerA;
            uniform float radiusA;
            uniform float invBand;
            uniform float depth;
            uniform float dispersion;
            uniform float cyan;
            layout(color) uniform half4 tint;
            uniform float4 rim;
            uniform float4 line;
            uniform float lineWidth;
            uniform float invHighlightPos;
            uniform float invHighlightNeg;
            uniform float shadow;
            uniform float shadowReach;
            uniform float shadowDrop;

            float roundedFast(float2 p, float2 center, float2 inner, float radius) {
                float2 q = abs(p - center) - inner;
                return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
            }

            float2 roundedGradQ(float2 rel, float2 q) {
                float2 s = float2(rel.x < 0.0 ? -1.0 : 1.0, rel.y < 0.0 ? -1.0 : 1.0);
                if (q.x > 0.0 && q.y > 0.0) {
                    float len = length(q);
                    return len > 0.0001 ? s * (q / len) : float2(0.0, -1.0);
                }
                float diff = q.x - q.y;
                return diff > 0.0 ? float2(s.x, 0.0) : float2(0.0, s.y);
            }

            half4 main(float2 p) {
                float2 relA = p - centerA;
                float2 qA = abs(relA) - innerA;
                float d = length(max(qA, float2(0.0))) + min(max(qA.x, qA.y), 0.0) - radiusA;
                if (d >= 0.5) {
                    if (shadow <= 0.0) return half4(0.0);
                    float ds = roundedFast(p - float2(0.0, shadowDrop), centerA, innerA, radiusA);
                    if (ds >= shadowReach) return half4(0.0);
                    float a = shadow * (1.0 - smoothstep(0.0, shadowReach, max(ds, 0.0)));
                    return half4(0.0, 0.0, 0.0, half(a));
                }

                float cover = clamp(0.5 - d, 0.0, 1.0);
                float inner = max(-d, 0.0);
                float t = clamp(1.0 - inner * invBand, 0.0, 1.0);
                float2 outward = roundedGradQ(relA, qA);
                float shift = depth * t * t;
                float2 way = outward * shift;

                float3 color = float3(
                    content.eval(p - way * (1.0 + dispersion)).r,
                    content.eval(p - way).g,
                    content.eval(p - way * (1.0 - dispersion)).b
                );
                color.g = clamp(color.g + cyan * 0.18 * t, 0.0, 1.0);
                color.b = clamp(color.b + cyan * 0.30 * t, 0.0, 1.0);
                color = mix(color, float3(tint.rgb), float(tint.a));

                float up = abs(outward.y);
                float side = abs(outward.x);
                float lineEnd = lineWidth * 1.4;
                float crescent = lineWidth * (0.4 + 0.5 * up * up);
                float past = max(inner - lineEnd, 0.0);
                float thin = (1.0 - smoothstep(0.0, crescent, past)) * smoothstep(0.05, 0.4, up);
                float tail = 0.8 * exp(-past * (outward.y > 0.0 ? invHighlightPos : invHighlightNeg)) * smoothstep(0.45, 0.95, up);
                float lit = max(thin, tail);
                color = mix(color, rim.rgb, clamp(rim.a * lit, 0.0, 1.0));
                color = mix(color, line.rgb, line.a * (0.33 + 0.67 * smoothstep(0.5, 0.95, side))
                    * (1.0 - smoothstep(lineWidth * 0.7, lineEnd, inner)));

                return half4(half3(color * cover), half(cover));
            }
        """
    }
}

/** Per-consumer API 33+ rendering state held across frames to avoid allocations. */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private class LiquidGlassSurfaceRenderer(density: Float, dark: Boolean, shadow: Boolean) {
    private val layers = GlassLayers(density)
    private val sheet = GlassSheet(density, dark, shadow)
    private val outNode = RenderNode("idj-liquid-glass-surface")
    private val shapeBounds = Rect()
    private val srcRect = Rect()

    private var cachedW = -1
    private var cachedH = -1
    private var cachedRadius = Float.NaN
    private var cachedDark = !dark
    private var cachedShadow = !shadow
    private var cachedTint = 0
    private var hasEffect = false

    fun draw(
        canvas: AndroidCanvas,
        sourceNode: RenderNode,
        relLeft: Float,
        relTop: Float,
        widthPx: Float,
        heightPx: Float,
        cornerRadiusPx: Float,
        density: Float,
        dark: Boolean,
        shadow: Boolean,
        @ColorInt tintColor: Int,
        @ColorInt pageBgArgb: Int,
    ) {
        val w = ceil(widthPx).toInt().coerceAtLeast(1)
        val h = ceil(heightPx).toInt().coerceAtLeast(1)
        val sideDp = min(widthPx, heightPx) / density
        val panel = GlassOptics.panel(sideDp)
        val padPx = ceil(GlassOptics.pad(sideDp) * density).toInt()
        val clampedRadius = cornerRadiusPx.coerceIn(0f, min(w, h) * 0.5f)

        val boundsLeft = floor(relLeft).toInt()
        val boundsTop = floor(relTop).toInt()
        shapeBounds.set(boundsLeft, boundsTop, boundsLeft + w, boundsTop + h)
        srcRect.set(shapeBounds)
        srcRect.inset(-padPx, -padPx)
        val srcW = srcRect.width().coerceAtLeast(1)
        val srcH = srcRect.height().coerceAtLeast(1)

        val effectDirty = !hasEffect || w != cachedW || h != cachedH ||
            clampedRadius != cachedRadius || dark != cachedDark ||
            shadow != cachedShadow || tintColor != cachedTint
        if (effectDirty) {
            layers.layout(srcW, srcH, panel, sideDp)
            sheet.setNight(dark)
            sheet.setShadow(shadow)
            sheet.setTint(tintColor)
            sheet.setShapes(GlassShape(shapeBounds, clampedRadius), null, srcRect.left, srcRect.top, 0f)
            sheet.setLayers(srcW, srcH, layers)
            outNode.setPosition(0, 0, layers.nodeWidth, layers.nodeHeight)
            outNode.setRenderEffect(sheet.effect())
            cachedW = w; cachedH = h; cachedRadius = clampedRadius
            cachedDark = dark; cachedShadow = shadow; cachedTint = tintColor
            hasEffect = true
        }

        val rec = outNode.beginRecording(layers.nodeWidth, layers.nodeHeight)
        try {
            layers.record(rec, reRecordHalf = true) { halfCanvas ->
                // Fill the full aligned padded region with opaque page bg so boundary padding never leaks dark alpha.
                halfCanvas.drawColor(pageBgArgb)
                halfCanvas.translate(-srcRect.left.toFloat(), -srcRect.top.toFloat())
                halfCanvas.drawRenderNode(sourceNode)
            }
        } finally {
            outNode.endRecording()
        }

        val dx = srcRect.left - relLeft
        val dy = srcRect.top - relTop
        canvas.save()
        try {
            canvas.translate(dx, dy)
            canvas.clipRect(0, 0, srcW, srcH)
            canvas.drawRenderNode(outNode)
        } finally {
            canvas.restore()
        }
    }
    fun dispose() {
        layers.dispose()
        outNode.discardDisplayList()
    }
}

/** Per-consumer API 31+ hardware frosted blur renderer for FROSTED style and API 31-32 LIQUID fallback. */
@RequiresApi(Build.VERSION_CODES.S)
private class FrostedBlurRenderer(density: Float) {
    private val blurNode = RenderNode("idj-frosted-blur")
    private val blurRadiusPx = (18f * density).coerceAtLeast(1f)
    private var cachedW = -1
    private var cachedH = -1

    fun draw(
        canvas: AndroidCanvas,
        sourceNode: RenderNode,
        relLeft: Float,
        relTop: Float,
        widthPx: Float,
        heightPx: Float,
        @ColorInt pageBgArgb: Int,
    ) {
        val w = ceil(widthPx).toInt().coerceAtLeast(1)
        val h = ceil(heightPx).toInt().coerceAtLeast(1)
        val pad = ceil(blurRadiusPx * 1.5f).toInt()
        val srcW = w + pad * 2
        val srcH = h + pad * 2
        if (srcW != cachedW || srcH != cachedH) {
            blurNode.setPosition(0, 0, srcW, srcH)
            blurNode.setRenderEffect(
                RenderEffect.createBlurEffect(blurRadiusPx, blurRadiusPx, Shader.TileMode.CLAMP)
            )
            cachedW = srcW
            cachedH = srcH
        }
        val rec = blurNode.beginRecording(srcW, srcH)
        try {
            rec.drawColor(pageBgArgb)
            rec.translate(-(relLeft - pad), -(relTop - pad))
            rec.drawRenderNode(sourceNode)
        } finally {
            blurNode.endRecording()
        }
        canvas.save()
        try {
            canvas.translate(-pad.toFloat(), -pad.toFloat())
            canvas.drawRenderNode(blurNode)
        } finally {
            canvas.restore()
        }
    }

    fun dispose() {
        blurNode.discardDisplayList()
    }
}

/** Per-consumer API 33+ clear selection lens renderer. */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private class GlassLensRenderer(density: Float, dark: Boolean) {
    private val lens = GlassLens(density, dark)
    private val outNode = RenderNode("idj-glass-lens")
    private val shapeBounds = Rect()
    private val srcRect = Rect()

    private var cachedW = -1
    private var cachedH = -1
    private var cachedRadius = Float.NaN
    private var cachedDark = !dark
    private var cachedStrength = Float.NaN
    private var cachedTint = 0
    private var hasEffect = false

    fun draw(
        canvas: AndroidCanvas,
        sourceNode: RenderNode,
        relLeft: Float,
        relTop: Float,
        widthPx: Float,
        heightPx: Float,
        cornerRadiusPx: Float,
        density: Float,
        dark: Boolean,
        strength: Float,
        @ColorInt tintColor: Int,
        @ColorInt pageBgArgb: Int,
    ) {
        val w = ceil(widthPx).toInt().coerceAtLeast(1)
        val h = ceil(heightPx).toInt().coerceAtLeast(1)
        val padPx = ceil(20f * density).toInt()
        val clampedRadius = cornerRadiusPx.coerceIn(0f, min(w, h) * 0.5f)
        val boundsLeft = floor(relLeft).toInt()
        val boundsTop = floor(relTop).toInt()
        shapeBounds.set(boundsLeft, boundsTop, boundsLeft + w, boundsTop + h)
        srcRect.set(shapeBounds)
        srcRect.inset(-padPx, -padPx)
        val srcW = srcRect.width().coerceAtLeast(1)
        val srcH = srcRect.height().coerceAtLeast(1)

        val effectDirty = !hasEffect || w != cachedW || h != cachedH ||
            clampedRadius != cachedRadius || dark != cachedDark ||
            strength != cachedStrength || tintColor != cachedTint
        if (effectDirty) {
            lens.setDark(dark)
            lens.setStrength(strength)
            lens.setTint(tintColor)
            lens.setShape(GlassShape(shapeBounds, clampedRadius), srcRect.left, srcRect.top)
            outNode.setPosition(0, 0, srcW, srcH)
            outNode.setRenderEffect(lens.effect())
            cachedW = w; cachedH = h; cachedRadius = clampedRadius
            cachedDark = dark; cachedStrength = strength; cachedTint = tintColor
            hasEffect = true
        }

        val rec = outNode.beginRecording(srcW, srcH)
        try {
            rec.drawColor(pageBgArgb)
            rec.translate(-srcRect.left.toFloat(), -srcRect.top.toFloat())
            rec.drawRenderNode(sourceNode)
        } finally {
            outNode.endRecording()
        }

        val dx = srcRect.left - relLeft
        val dy = srcRect.top - relTop
        canvas.save()
        try {
            canvas.translate(dx, dy)
            canvas.drawRenderNode(outNode)
        } finally {
            canvas.restore()
        }
    }

    fun dispose() {
        outNode.discardDisplayList()
    }
}

// ---------------------------------------------------------------------------
// Public Compose Modifiers
// ---------------------------------------------------------------------------

/**
 * Renders an AGSL Liquid Glass surface sampling [backdrop] on API 33+ when
 * [GlassStylePref.style] == [GlassStyle.LIQUID]. Automatically falls back to a clean
 * translucent or frosted surface on API <= 32, when [backdrop] is null, or in frosted mode.
 */
fun Modifier.liquidGlass(
    backdrop: GlassBackdropState?,
    shape: CornerBasedShape = RoundedCornerShape(percent = 50),
    dark: Boolean? = null,
    tint: Color = Color.Transparent,
    activeOverlay: Color = Color.Transparent,
    shadow: Boolean = true,
    shadowRadius: Dp = 18.dp,
    strength: Float? = null,
    veil: Float = 0f,
    fallbackBase: Color = Color.Unspecified,
    fallbackAlpha: Float = 0.90f,
): Modifier = composed {
    val c = IdjThemeColors
    val isDark = dark ?: c.dark
    val effectiveStrength = (strength ?: GlassStylePref.strength).coerceIn(0f, 1f)
    val isLiquid = GlassStylePref.style == GlassStyle.LIQUID
    val density = LocalDensity.current.density
    val baseColor = when {
        fallbackBase != Color.Unspecified -> fallbackBase
        isDark == c.dark -> c.surface
        else -> Color(0xFF15171C)
    }

    val useAgsl = isLiquid && backdrop != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU

    if (useAgsl && backdrop != null) {
        val renderer = remember(density) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                LiquidGlassSurfaceRenderer(density, isDark, shadow)
            } else {
                null
            }
        }
        DisposableEffect(backdrop, renderer) {
            backdrop.attachConsumer()
            onDispose {
                backdrop.detachConsumer()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    renderer?.dispose()
                }
            }
        }
        val posHolder = remember { floatArrayOf(0f, 0f) }
        var posTick by remember { mutableIntStateOf(0) }
        val clipPath = remember { android.graphics.Path() }
        val clipRect = remember { RectF() }

        // Blend optional tint + strength veil so labels over imagery remain legible.
        val veilTintAlpha = ((if (isDark) 0.44f else 0.40f) * (1f - effectiveStrength)).coerceAtLeast(veil * 0.72f)
        val veilTint = (if (isDark) Color.Black else Color.White).copy(alpha = veilTintAlpha.coerceIn(0f, 0.82f))
        val combinedTint = compositeOverlay(veilTint, compositeOverlay(tint, activeOverlay))

        // Clean fallback colors if backdrop has not recorded its first frame yet.
        val fallbackFill = baseColor.copy(alpha = (if (isDark) 0.62f else 0.74f).coerceAtLeast(veil))
        val rimBrush = Brush.verticalGradient(
            listOf(
                Color.White.copy(alpha = if (isDark) 0.14f else 0.46f),
                Color.White.copy(alpha = if (isDark) 0.03f else 0.12f),
            )
        )

        this
            .onGloballyPositioned { coords ->
                if (coords.isAttached) {
                    val p = coords.positionInWindow()
                    if (posHolder[0] != p.x || posHolder[1] != p.y) {
                        posHolder[0] = p.x
                        posHolder[1] = p.y
                        posTick = (posTick + 1) and 0x3FFFFFFF
                    }
                }
            }
            .drawWithContent {
                @Suppress("UNUSED_VARIABLE")
                val tick = backdrop.drawTick + posTick
                val holder = backdrop.sourceHolder as? BackdropSourceHolder
                val nativeCanvas = drawContext.canvas.nativeCanvas
                val cornerPx = shape.topStart.toPx(size, this)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    renderer != null &&
                    holder != null &&
                    backdrop.isReady &&
                    !backdrop.isRecording &&
                    nativeCanvas.isHardwareAccelerated &&
                    size.width >= 1f && size.height >= 1f
                ) {
                    val relLeft = posHolder[0] - backdrop.sourceOriginInWindow.x
                    val relTop = posHolder[1] - backdrop.sourceOriginInWindow.y
                    val pageBgArgb = if (AndroidColor.alpha(backdrop.lastBackgroundArgb) == 255) {
                        backdrop.lastBackgroundArgb
                    } else {
                        c.bg.toArgb() or (0xFF shl 24)
                    }
                    renderer.draw(
                        canvas = nativeCanvas,
                        sourceNode = holder.node,
                        relLeft = relLeft,
                        relTop = relTop,
                        widthPx = size.width,
                        heightPx = size.height,
                        cornerRadiusPx = cornerPx,
                        density = density,
                        dark = isDark,
                        shadow = shadow,
                        tintColor = combinedTint.toArgb(),
                        pageBgArgb = pageBgArgb,
                    )
                    clipPath.rewind()
                    clipRect.set(0f, 0f, size.width, size.height)
                    clipPath.addRoundRect(clipRect, cornerPx, cornerPx, android.graphics.Path.Direction.CW)
                    nativeCanvas.save()
                    try {
                        nativeCanvas.clipPath(clipPath)
                        drawContent()
                    } finally {
                        nativeCanvas.restore()
                    }
                } else {
                    drawRoundRect(
                        color = fallbackFill,
                        cornerRadius = androidx.compose.ui.geometry.CornerRadius(cornerPx, cornerPx),
                    )
                    if (activeOverlay.alpha > 0f) {
                        drawRoundRect(
                            color = activeOverlay,
                            cornerRadius = androidx.compose.ui.geometry.CornerRadius(cornerPx, cornerPx),
                        )
                    }
                    drawContent()
                }
            }
            .then(if (!backdrop.isReady) Modifier.border(0.6.dp, rimBrush, shape) else Modifier)
    } else {
        // API 31+ hardware frosted blur when backdrop is available (covers FROSTED on API 31+ and LIQUID on API 31-32);
        // translucent fallback when backdrop is null or API < 31.
        val useHardwareFrost = backdrop != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
        val frostRenderer = if (useHardwareFrost) {
            remember(density) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) FrostedBlurRenderer(density) else null
            }
        } else {
            null
        }
        if (useHardwareFrost && backdrop != null) {
            DisposableEffect(backdrop, frostRenderer) {
                backdrop.attachConsumer()
                onDispose {
                    backdrop.detachConsumer()
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        frostRenderer?.dispose()
                    }
                }
            }
        }
        val frostPos = remember { floatArrayOf(0f, 0f) }
        var frostPosTick by remember { mutableIntStateOf(0) }
        val shadowColor = Color.Black.copy(alpha = if (isDark) 0.22f else 0.10f)
        val frostBlurTint = if (isDark) Color(0xFF1C1E24).copy(alpha = 0.62f) else Color.White.copy(alpha = 0.68f)
        val frostOpaqueFallback = if (isDark) Color(0xFF1C1E24).copy(alpha = 0.90f) else Color.White.copy(alpha = 0.94f)
        val frostBorder = if (isDark) Color.White.copy(alpha = 0.10f) else Color.Black.copy(alpha = 0.07f)
        val rimTop = Color.White.copy(alpha = if (isDark) 0.12f else 0.45f)
        val rimBottom = Color.White.copy(alpha = if (isDark) 0.03f else 0.12f)
        val sheer = if (isDark) (0.76f + (0.42f - 0.76f) * effectiveStrength) else (0.84f + (0.56f - 0.84f) * effectiveStrength)
        val liquidAlpha = (sheer * fallbackAlpha / 0.90f).coerceIn(maxOf(0.28f, veil.coerceAtMost(0.90f)), 0.90f)

        this
            .then(
                if (useHardwareFrost) {
                    Modifier.onGloballyPositioned { coords ->
                        if (coords.isAttached) {
                            val p = coords.positionInWindow()
                            if (frostPos[0] != p.x || frostPos[1] != p.y) {
                                frostPos[0] = p.x
                                frostPos[1] = p.y
                                frostPosTick = (frostPosTick + 1) and 0x3FFFFFFF
                            }
                        }
                    }
                } else {
                    Modifier
                }
            )
            .then(
                if (shadow && shadowRadius > 0.dp) {
                    Modifier.shadow(
                        if (!isLiquid) shadowRadius else shadowRadius * 0.5f,
                        shape,
                        ambientColor = shadowColor,
                        spotColor = shadowColor,
                    )
                } else {
                    Modifier
                }
            )
            .clip(shape)
            .then(
                if (useHardwareFrost && backdrop != null && frostRenderer != null) {
                    Modifier.drawWithContent {
                        @Suppress("UNUSED_VARIABLE")
                        val tick = backdrop.drawTick + frostPosTick
                        val holder = backdrop.sourceHolder as? BackdropSourceHolder
                        val nativeCanvas = drawContext.canvas.nativeCanvas
                        var drewBlur = false
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                            holder != null &&
                            backdrop.isReady &&
                            !backdrop.isRecording &&
                            nativeCanvas.isHardwareAccelerated &&
                            size.width >= 1f && size.height >= 1f
                        ) {
                            val relLeft = frostPos[0] - backdrop.sourceOriginInWindow.x
                            val relTop = frostPos[1] - backdrop.sourceOriginInWindow.y
                            val pageBgArgb = if (AndroidColor.alpha(backdrop.lastBackgroundArgb) == 255) {
                                backdrop.lastBackgroundArgb
                            } else {
                                c.bg.toArgb() or (0xFF shl 24)
                            }
                            frostRenderer.draw(
                                canvas = nativeCanvas,
                                sourceNode = holder.node,
                                relLeft = relLeft,
                                relTop = relTop,
                                widthPx = size.width,
                                heightPx = size.height,
                                pageBgArgb = pageBgArgb,
                            )
                            drewBlur = true
                        }
                        val fill = when {
                            drewBlur && !isLiquid -> frostBlurTint
                            drewBlur -> baseColor.copy(alpha = (liquidAlpha * 0.72f).coerceIn(0.32f, 0.72f))
                            !isLiquid -> frostOpaqueFallback
                            else -> baseColor.copy(alpha = liquidAlpha)
                        }
                        drawRect(fill)
                        drawContent()
                    }
                } else if (!isLiquid) {
                    Modifier.background(frostOpaqueFallback)
                } else {
                    Modifier
                        .background(baseColor.copy(alpha = liquidAlpha))
                        .background(
                            Brush.verticalGradient(
                                0f to Color.White.copy(alpha = if (isDark) 0.06f else 0.20f),
                                0.35f to Color.Transparent,
                            )
                        )
                }
            )
            .then(if (tint.alpha > 0f) Modifier.background(tint) else Modifier)
            .then(if (activeOverlay.alpha > 0f) Modifier.background(activeOverlay) else Modifier)
            .then(
                if (!isLiquid) {
                    Modifier.border(0.7.dp, frostBorder, shape)
                } else {
                    Modifier.border(0.6.dp, Brush.verticalGradient(listOf(rimTop, rimBottom)), shape)
                }
            )
    }
}

/**
 * Clear refractive selection lens for active pills/tabs on API 33+, falling back to
 * a specular translucent pill on API <= 32 or non-LIQUID styles.
 */
fun Modifier.glassSelectionLens(
    backdrop: GlassBackdropState? = null,
    shape: CornerBasedShape = RoundedCornerShape(percent = 50),
    dark: Boolean? = null,
    tint: Color = Color.Transparent,
    lensStrength: Float = 1f,
    offsetXPx: () -> Float = { 0f },
    offsetYPx: () -> Float = { 0f },
): Modifier = composed {
    val c = IdjThemeColors
    val isDark = dark ?: c.dark
    val isLiquid = GlassStylePref.style == GlassStyle.LIQUID
    val density = LocalDensity.current.density
    val useLens = isLiquid && backdrop != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU

    if (useLens && backdrop != null) {
        val renderer = remember(density) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                GlassLensRenderer(density, isDark)
            } else {
                null
            }
        }
        DisposableEffect(backdrop, renderer) {
            backdrop.attachConsumer()
            onDispose {
                backdrop.detachConsumer()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    renderer?.dispose()
                }
            }
        }
        val posHolder = remember { floatArrayOf(0f, 0f) }
        var posTick by remember { mutableIntStateOf(0) }
        val fallbackTint = if (tint.alpha > 0f) tint else Color.White.copy(alpha = if (isDark) 0.14f else 0.42f)

        this
            .onGloballyPositioned { coords ->
                if (coords.isAttached) {
                    val p = coords.positionInWindow()
                    if (posHolder[0] != p.x || posHolder[1] != p.y) {
                        posHolder[0] = p.x
                        posHolder[1] = p.y
                        posTick = (posTick + 1) and 0x3FFFFFFF
                    }
                }
            }
            .drawWithContent {
                @Suppress("UNUSED_VARIABLE")
                val tick = backdrop.drawTick + posTick
                val holder = backdrop.sourceHolder as? BackdropSourceHolder
                val nativeCanvas = drawContext.canvas.nativeCanvas
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    renderer != null &&
                    holder != null &&
                    backdrop.isReady &&
                    !backdrop.isRecording &&
                    nativeCanvas.isHardwareAccelerated &&
                    size.width >= 1f && size.height >= 1f
                ) {
                    val cornerPx = shape.topStart.toPx(size, this)
                    val relLeft = posHolder[0] + offsetXPx() - backdrop.sourceOriginInWindow.x
                    val relTop = posHolder[1] + offsetYPx() - backdrop.sourceOriginInWindow.y
                    val pageBgArgb = if (AndroidColor.alpha(backdrop.lastBackgroundArgb) == 255) {
                        backdrop.lastBackgroundArgb
                    } else {
                        c.bg.toArgb() or (0xFF shl 24)
                    }
                    renderer.draw(
                        canvas = nativeCanvas,
                        sourceNode = holder.node,
                        relLeft = relLeft,
                        relTop = relTop,
                        widthPx = size.width,
                        heightPx = size.height,
                        cornerRadiusPx = cornerPx,
                        density = density,
                        dark = isDark,
                        strength = lensStrength,
                        tintColor = tint.toArgb(),
                        pageBgArgb = pageBgArgb,
                    )
                    drawContent()
                } else {
                    val cornerPx = shape.topStart.toPx(size, this)
                    drawRoundRect(
                        color = fallbackTint,
                        cornerRadius = androidx.compose.ui.geometry.CornerRadius(cornerPx, cornerPx),
                    )
                    drawContent()
                }
            }
    } else {
        this.glassPill(shape = shape, selected = true, dark = isDark, neutralSelected = tint.alpha == 0f)
    }
}

/** Alpha-composites [over] on top of [under] in sRGB space. */
private fun compositeOverlay(under: Color, over: Color): Color {
    if (over.alpha <= 0f) return under
    if (under.alpha <= 0f) return over
    val outA = over.alpha + under.alpha * (1f - over.alpha)
    if (outA <= 0f) return Color.Transparent
    val inv = 1f / outA
    return Color(
        red = (over.red * over.alpha + under.red * under.alpha * (1f - over.alpha)) * inv,
        green = (over.green * over.alpha + under.green * under.alpha * (1f - over.alpha)) * inv,
        blue = (over.blue * over.alpha + under.blue * under.alpha * (1f - over.alpha)) * inv,
        alpha = outA.coerceIn(0f, 1f),
    )
}
