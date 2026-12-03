package app.iduanju.tv

import androidx.compose.ui.input.key.Key
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.test.ext.junit.rules.ActivityScenarioRule
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.iduanju.IdjApp
import app.iduanju.ui.UiEvidence
import app.iduanju.ui.tv.TvActivity
import app.iduanju.tv.support.assertSingleFocus
import app.iduanju.tv.support.focusedTag
import app.iduanju.tv.support.hasTag
import app.iduanju.tv.support.press
import app.iduanju.tv.support.pressUntil
import app.iduanju.tv.support.textOf
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** 原型 keyboard-flow.test.mjs 的最小观看秒数与续播容差。 */
private const val MIN_WATCH_SECONDS = 4
private const val RESUME_TOLERANCE_MS = 1_500L
private const val PLAYBACK_TIMEOUT_MS = 15_000L
private const val STEPS_TO_THE_RIGHT = 2
private val CARD_KEY = Regex("""discover:rank:[^:]+""")
private val EPISODE_KEY = Regex("""detail:ep:(\d+)""")
private typealias TvRule = AndroidComposeTestRule<ActivityScenarioRule<TvActivity>, TvActivity>

/** 主路径中跨步骤共享的状态。 */
private class Path(val ui: TvRule) {
    var cardKey = ""
    var episode = 0
    var savedMs = 0L
    val showId get() = cardKey.substringAfterLast(':')
}

/**
 * 电视端主路径（对应原型 tests/keyboard-flow.test.mjs，按同一顺序逐步断言）：
 * 找剧 → 选集 → 播放 → 返回 → 续看 → 逐级返回 → 首页继续观看。只用方向键、OK、返回。
 */
@RunWith(AndroidJUnit4::class)
class TvMainPathTest {
    @get:Rule val ui = createAndroidComposeRule<TvActivity>()

    private val library get() = IdjApp.instance.library

    @Before fun cleanLibrary() { library.clearHistory() }

    @After fun releasePlayer() { library.clearHistory() }

    private fun <T> step(name: String, block: () -> T): T {
        try {
            return block()
        } catch (e: AssertionError) {
            throw AssertionError("步骤「$name」失败：${e.message}（当前焦点 ${ui.focusedTag()}）", e)
        }
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    fun mainPath() {
        val p = Path(ui)
        step("从首页经侧栏进入找剧") { enterDiscover(p.ui) }
        step("找剧中选一部剧进入详情") { openDetail(p) }
        step("在详情页选集并开始播放") { pickEpisodeAndPlay(p) }
        step("返回详情时焦点回到刚才那一集，进度已记录") { backAndCheckProgress(p) }
        step("续看：从主按钮继续，定位到上次的位置") { resume(p) }
        step("逐级返回：播放器 → 详情主按钮 → 找剧原卡片 → 侧栏") { backStepByStep(p) }
        step("首页「继续观看」出现刚看的剧") { homeContinueWatching(p) }
    }

    private fun enterDiscover(ui: TvRule) {
        ui.pressUntil(Key.DirectionLeft, "进入侧栏") { it.startsWith("rail:") }
        ui.pressUntil(Key.DirectionDown, "侧栏「找剧」") { it == "rail:discover" }
        ui.press(Key.DirectionCenter)
        assertTrue("Enter 后焦点应进入找剧内容区，实际 ${ui.focusedTag()}", ui.focusedTag()?.startsWith("discover:") == true)
        ui.assertSingleFocus("找剧")
    }

    private fun openDetail(p: Path) {
        p.cardKey = p.ui.pressUntil(Key.DirectionDown, "找剧里的剧集卡片") { CARD_KEY.matches(it) }
        p.ui.press(Key.DirectionCenter)
        assertEquals("详情页初始焦点应在主按钮", "detail:play", p.ui.focusedTag())
        assertTrue("主按钮应为「开始播放」，实际 ${p.ui.textOf("detail:play")}", p.ui.textOf("detail:play")?.contains("开始播放") == true)
    }

    private fun pickEpisodeAndPlay(p: Path) {
        p.ui.pressUntil(Key.DirectionDown, "选集网格") { EPISODE_KEY.matches(it) }
        repeat(STEPS_TO_THE_RIGHT) { p.ui.press(Key.DirectionRight) }
        val key = p.ui.focusedTag().orEmpty()
        p.episode = EPISODE_KEY.find(key)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        assertTrue("右移两格后应选中靠后的集数，实际 $key", p.episode > 1)
        p.ui.press(Key.DirectionCenter)
        p.ui.waitUntil(PLAYBACK_TIMEOUT_MS) { UiEvidence.playerPositionMs > MIN_WATCH_SECONDS * 1_000L }
        assertEquals("播放器初始焦点在播放 / 暂停", "player:toggle", p.ui.focusedTag())
    }

    private fun backAndCheckProgress(p: Path) {
        p.ui.pressUntil(Key.Back, "退出播放器") { it.startsWith("detail:") }
        assertEquals("应恢复到进入播放器前的选集格", "detail:ep:${p.episode}", p.ui.focusedTag())
        val progress = library.progress(p.showId)
        assertNotNull("进度应已记录", progress)
        assertEquals("进度记录：$progress", p.episode, progress?.episodeNumber)
        assertTrue("进度应超过 3 秒，实际 ${progress?.seconds}", (progress?.seconds ?: 0.0) > MIN_WATCH_SECONDS - 1.0)
        p.savedMs = ((progress?.seconds ?: 0.0) * 1_000L).toLong()
        assertTrue("主按钮应显示继续第 ${p.episode} 集，实际 ${p.ui.textOf("detail:play")}", p.ui.textOf("detail:play")?.contains("继续第 ${p.episode} 集") == true)
        p.ui.assertSingleFocus("详情")
    }

    private fun resume(p: Path) {
        p.ui.pressUntil(Key.DirectionUp, "主按钮") { it == "detail:play" }
        p.ui.press(Key.DirectionCenter)
        // 电视端在首帧后提示「已从 mm:ss 继续播放第 N 集」；提示只停留 2.6 秒，先等它再核对位置
        val notice = androidx.compose.ui.test.hasText("继续播放", substring = true)
        p.ui.waitUntil(PLAYBACK_TIMEOUT_MS) { p.ui.onAllNodes(notice).fetchSemanticsNodes().isNotEmpty() }
        p.ui.waitUntil(PLAYBACK_TIMEOUT_MS) { UiEvidence.playerPositionMs >= p.savedMs - RESUME_TOLERANCE_MS }
    }

    private fun homeContinueWatching(p: Path) {
        p.ui.pressUntil(Key.DirectionUp, "侧栏「首页」") { it == "rail:home" }
        p.ui.press(Key.DirectionCenter)
        p.ui.waitUntil(PLAYBACK_TIMEOUT_MS) { p.ui.hasTag("home:continue:${p.showId}") }
        assertTrue("继续观看货架应包含刚看的剧", p.ui.hasTag("home:continue:${p.showId}"))
    }

    private fun backStepByStep(p: Path) {
        p.ui.pressUntil(Key.Back, "退回详情") { it.startsWith("detail:") }
        assertEquals("detail:play", p.ui.focusedTag())
        p.ui.press(Key.Back)
        assertEquals("应回到找剧里进入详情前的那张卡", p.cardKey, p.ui.focusedTag())
        p.ui.press(Key.Back)
        assertEquals("一级页再按返回应回到侧栏当前 Tab", "rail:discover", p.ui.focusedTag())
    }
}
