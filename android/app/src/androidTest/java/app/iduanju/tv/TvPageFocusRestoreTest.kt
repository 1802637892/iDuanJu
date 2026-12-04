package app.iduanju.tv

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.iduanju.ui.tv.focus.LocalTvCatchAll
import app.iduanju.ui.tv.focus.LocalTvRegistry
import app.iduanju.ui.tv.focus.RAIL_CATCH_ALL
import app.iduanju.ui.tv.focus.TvFocusEngine
import app.iduanju.ui.tv.focus.TvFocusRegistry
import app.iduanju.ui.tv.focus.TvPage
import app.iduanju.ui.tv.focus.tvFocus
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class TvPageFocusRestoreTest {
    @get:Rule val ui = createComposeRule()

    @Test
    fun returningToRailCancelsPendingContentRestore() {
        val registry = TvFocusRegistry()
        val isContentReady = mutableStateOf(false)
        ui.setContent {
            CompositionLocalProvider(LocalTvRegistry provides registry) {
                TvPage(PAGE_KEY, initialFocus = { CONTENT_KEY }) {
                    Column {
                        CompositionLocalProvider(LocalTvCatchAll provides RAIL_CATCH_ALL) {
                            Box(tvFocus(RAIL_KEY, {}, Modifier.size(NodeSize)).modifier)
                        }
                        if (isContentReady.value) {
                            Box(tvFocus(CONTENT_KEY, {}, Modifier.size(NodeSize)).modifier)
                        }
                    }
                }
            }
        }
        ui.runOnIdle { registry.returnFocusToRail(RAIL_KEY) }
        ui.onNodeWithTag(RAIL_KEY).assertIsFocused()
        ui.runOnIdle { isContentReady.value = true }
        ui.onNodeWithTag(CONTENT_KEY).assertExists()
        ui.onNodeWithTag(RAIL_KEY).assertIsFocused()
        ui.runOnIdle { TvFocusEngine.focusContent(registry) }
        ui.onNodeWithTag(CONTENT_KEY).assertIsFocused()
    }

    private companion object {
        const val PAGE_KEY = "page"
        const val RAIL_KEY = "rail:test"
        const val CONTENT_KEY = "content:test"
        val NodeSize = 48.dp
    }
}
