package app.iduanju.data

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.iduanju.core.huangguo.HuangguoClient
import app.iduanju.core.util.ContentFilter

/**
 * 用户可配置的内容过滤词表（1:1 with iOS `ContentFilterStore`）。
 *
 * 插件、采集站、TVBox、黄果、漫画的结果都由 [ContentFilter] 统一过滤，词表本身随本机保存：
 * 首次启动用 [ContentFilter.defaultCjk] / [ContentFilter.defaultLatin] / [HuangguoClient.defaultNonConsent] 作为种子，
 * 之后以用户在「我的 → 内容过滤词表」里保存的为准（清空即关闭该组过滤）。改动即时生效，不需要重启。
 */
class ContentFilterStore(ctx: Context) {
    private val sp = ctx.getSharedPreferences("idj", Context.MODE_PRIVATE)

    var cjk by mutableStateOf(read(KEY_CJK) ?: ContentFilter.defaultCjk)
        private set
    var latin by mutableStateOf(read(KEY_LATIN) ?: ContentFilter.defaultLatin)
        private set
    var nonConsent by mutableStateOf(read(KEY_NON_CONSENT) ?: HuangguoClient.defaultNonConsent)
        private set

    /** 词表与出厂默认一致（设置页显示「默认」徽标、禁用「恢复默认」）。 */
    val isDefault: Boolean
        get() = cjk == ContentFilter.defaultCjk && latin == ContentFilter.defaultLatin && nonConsent == HuangguoClient.defaultNonConsent

    /** 未成年人两组都清空 = 当前不过滤任何结果。 */
    val minorsFilterOff: Boolean get() = cjk.isEmpty() && latin.isEmpty()

    /** 把已保存的词表推入 core 的过滤器；启动时与每次保存后调用。 */
    fun apply() {
        ContentFilter.update(cjk, latin)
        HuangguoClient.nonConsent = nonConsent
    }

    fun save(cjk: List<String>, latin: List<String>, nonConsent: List<String>) {
        val c = ContentFilter.normalize(cjk)
        val l = ContentFilter.normalize(latin)
        val n = ContentFilter.normalize(nonConsent)
        this.cjk = c
        this.latin = l
        this.nonConsent = n
        sp.edit()
            .putString(KEY_CJK, ContentFilter.encode(c))
            .putString(KEY_LATIN, ContentFilter.encode(l))
            .putString(KEY_NON_CONSENT, ContentFilter.encode(n))
            .apply()
        apply()
    }

    fun resetToDefaults() = save(ContentFilter.defaultCjk, ContentFilter.defaultLatin, HuangguoClient.defaultNonConsent)

    private fun read(key: String): List<String>? = sp.getString(key, null)?.let { ContentFilter.parse(it) }

    private companion object {
        const val KEY_CJK = "stv.contentFilter.cjk"
        const val KEY_LATIN = "stv.contentFilter.latin"
        const val KEY_NON_CONSENT = "stv.contentFilter.nonConsent"
    }
}
