package app.iduanju

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat

/**
 * 「所有文件访问」(MANAGE_EXTERNAL_STORAGE) 授权助手。
 *
 * Android 11(API 30) 起这是特殊权限(AppOps)：不能弹窗申请，只能跳系统设置页由用户手动打开；
 * Android 6~10 回退到传统运行时权限。调用方必须在 ON_RESUME 重新读 [isGranted]，
 * 因为用户是从设置页返回的，不会有回调。
 */
object AllFilesAccess {

    const val PERMISSION = "android.permission.MANAGE_EXTERNAL_STORAGE"
    private const val LEGACY_REQUEST_CODE = 1024

    /** 本机是否属于「必须走特殊权限开关」的模式（Android 11+）。 */
    val isSpecialMode: Boolean get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R

    /** 当前是否已经具备任意路径读写能力。 */
    fun isGranted(ctx: Context): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.READ_EXTERNAL_STORAGE) ==
                PackageManager.PERMISSION_GRANTED
        }

    /** 发起授权：Android 11+ 跳设置页；Android 6~10 走弹窗。 */
    fun request(ctx: Context) {
        val activity = findActivity(ctx) ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            openAllFilesSettings(activity)
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(
                    Manifest.permission.READ_EXTERNAL_STORAGE,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE,
                ),
                LEGACY_REQUEST_CODE,
            )
        }
    }

    /**
     * 三级回退：本应用专属开关页 → 全部应用列表页 → 应用详情页。
     * 国产 ROM（MIUI / ColorOS / HarmonyOS）经常砍掉第一级，必须留后路。
     */
    private fun openAllFilesSettings(activity: Activity) {
        val pkg = activity.packageName
        val candidates = listOf(
            Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$pkg")),
            Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg")),
        )
        for (intent in candidates) {
            val ok = runCatching {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                activity.startActivity(intent)
            }.isSuccess
            if (ok) return
        }
    }

    /** 需要给用户一句话解释时用；不弹窗，只返回文案。 */
    fun rationale(): String =
        if (isSpecialMode) "需要「所有文件访问」才能直接读写 /sdcard 下的本地文件与缓存"
        else "需要存储权限才能读取本地文件"

    /** Compose 里传的是 LocalContext，不一定是 Activity，需要顺包装链往上找。 */
    private fun findActivity(ctx: Context): Activity? {
        var c: Context = ctx
        while (c is ContextWrapper) {
            if (c is Activity) return c
            c = c.baseContext
        }
        return null
    }
}
