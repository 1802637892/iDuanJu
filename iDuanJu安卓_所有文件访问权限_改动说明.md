# iDuanJu（Android 端）加「所有文件访问 / 文件所有权」权限 —— 完整改动包

仓库：https://github.com/1802637892/iDuanJu （分支 main，Android 工程在 `android/`）
说明：这是一个**纯原生 Kotlin + Compose** 工程（不是 Flutter）。已核对 `android/app/build.gradle.kts`：
`namespace = "app.iduanju"`、`compileSdk = 35`、`targetSdk = 35`、`minSdk = 21`。

改动共 3 处（1 个文件覆盖 + 1 个文件新增 + 1 个文件打补丁），全部可直接复制。

> 为什么光加权限没用：`MANAGE_EXTERNAL_STORAGE` 属于 **AppOps 特殊权限**，Android 11+ 不允许
> 弹窗申请，manifest 声明后系统里也**不会出现开关**，必须用代码跳到系统设置页让用户手动打开。

---

## 1. 覆盖：`android/app/src/main/AndroidManifest.xml`

成品文件见同目录 `AndroidManifest.xml`，直接整份替换。新增的关键 5 行（写在 `<manifest>` 根节点下、
`<application>` **外面**，位置错了无效）：

```xml
<uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE"
    tools:ignore="ScopedStorage" />
<uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE"
    android:maxSdkVersion="32" />
<uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE"
    android:maxSdkVersion="29" />
```

- `MANAGE_EXTERNAL_STORAGE`：Android 11+ 的「所有文件访问」，就是你要的文件所有权。
- `READ/WRITE` 带 `maxSdkVersion`：只在 Android 6~10 生效，用于回退分支；加了上限，
  高版本不会被系统额外收走一项权限，审核时也更干净。

---

## 2. 新增：`android/app/src/main/java/app/iduanju/AllFilesAccess.kt`

（放在根包 `app.iduanju`，与 `MainActivity.kt`、`IdjApp.kt` 同级；写法对齐仓库里已有的
`app.iduanju.tvbox.LanNetworkBinding` 权限助手风格。）

```kotlin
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
```

---

## 3. 打补丁：`android/app/src/main/java/app/iduanju/ui/profile/ProfileScreen.kt`

在「我的 → 数据备份与迁移」里加一个开关入口（默认关，用户主动点开才跳系统设置，
这样不影响现有 SAF 导入流程，也更容易过商店审核）。

### 3.1 文件头 import 区追加（第 40 行附近那批 `import app.iduanju.*` 后面）

```kotlin
import app.iduanju.AllFilesAccess
```

### 3.2 状态声明：插在 `var backupBusy by remember { mutableStateOf(false) }`（约 72 行）**之后**

```kotlin
    // 所有文件访问：从系统设置页返回没有回调，必须在 ON_RESUME 重新读取
    var allFilesGranted by remember { mutableStateOf(AllFilesAccess.isGranted(ctx)) }
    val allFilesLifecycleOwner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    DisposableEffect(allFilesLifecycleOwner, ctx) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME)
                allFilesGranted = AllFilesAccess.isGranted(ctx)
        }
        allFilesLifecycleOwner.lifecycle.addObserver(observer)
        onDispose { allFilesLifecycleOwner.lifecycle.removeObserver(observer) }
    }
```

### 3.3 UI 行：插在 `backupGroupBlock` 内「从备份文件恢复」那段的 `}` 之后、
`GroupItem` 的收尾 `}` 之前（约 224 行，`val manageGroupBlock` 之前）

```kotlin
            RowDivider()
            SwitchRow(
                title = "所有文件访问权限",
                icon = ProfileIcons.download,
                sub = "开启后可直接读写 /sdcard 任意路径：TVBox 本地配置与 ./ 引用、file:// 片源、" +
                      "外部目录缓存清理。Android 11+ 需到系统设置手动打开",
                on = allFilesGranted,
                onChange = { AllFilesAccess.request(ctx) },
            )
```

`SwitchRow` / `RowDivider` / `ProfileIcons` 都是 `app.iduanju.ui.profile` 包内现成组件
（定义见 `SettingsKit.kt`），`ctx` 在本 Composable 第 64 行已有，无需再造。

---

## 4. 可选：在真正需要绝对路径的地方自动引导

仓库里现在**所有导入都走 SAF**（`ActivityResultContracts.OpenDocument()`：
`tvbox/TVBoxConfigScreen.kt:127`、`novel/NovelScreen.kt:479`、
`music/MusicSecondaryScreens.kt:737/827`、`ui/profile/ProfileScreen.kt:75/91`）——
这些路径**不需要**任何存储权限。真正会失败的是按绝对路径读文件的地方：
`com/github/catvod/utils/Path.java`（TVBox JS 里 `file://`、`/sdcard/...` 判断）、
`ui/player/EpisodeCache.kt:102/137`（`uri.startsWith("/")` 的本地路径）、
`ui/player/PlayerSeekPreview.kt:179`（`file://` 取 `.path`）。

若希望这些场景在缺权限时主动跳设置，可在调用点前加一行守卫，例如：

```kotlin
if (!AllFilesAccess.isGranted(ctx)) {
    AllFilesAccess.request(ctx)
    return   // 用户从设置页回来后重试即可
}
```

注意别放在 App 启动路径上强弹，Android 会显得像索取敏感权限，体验也差；
放在用户明确点击「本地文件/绝对路径播放」这类动作里最合适。

---

## 5. 编译与验证

1. Android Studio 打开 `android/` 目录 → Sync → Build APK（`assembleRelease` 或 `assembleDebug`）。
   不需要动 `build.gradle.kts`：compileSdk 35 已包含所需 API 与 `Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION`。
2. 装机后确认权限已声明：

```bash
adb shell dumpsys package app.iduanju | grep -A15 "runtime permissions"
adb shell appops get app.iduanju MANAGE_EXTERNAL_STORAGE
```

3. 系统里确认开关（三种入口，ROM 不同叫法不同）：
   - 设置 → 应用 → 特殊应用权限 → **所有文件访问** → i短剧
   - 设置 → 搜索「所有文件访问」
   - 或直接在 App「我的 → 数据备份与迁移 → 所有文件访问权限」点进去
4. 不想手点验证可用命令强制给（等价于打开开关）：

```bash
adb shell cmd appops set app.iduanju MANAGE_EXTERNAL_STORAGE allow
```

5. 功能验证：TVBox 配置里写 `file:///storage/emulated/0/tv/xxx.json` 或 spider 绝对路径，
   改前会静默读不到、改后能读到。

---

## 6. 必须知道的坑

- **上架**：带 `MANAGE_EXTERNAL_STORAGE` 的包，Google Play 基本不给过（除非文件管理类主业且有书面理由）；
  国内各厂商商店也会问用途。本项目走 GitHub Releases / 侧载分发，不受影响。若要上架，
  就用第 4 节的 SAF 方案，别开这个权限。
- **Android 10 兼容**：targetSdk 35 下 `android:requestLegacyExternalStorage="true"` 只在 Android 10 生效，
  可让 10 免开关直接读写；但会影响 MediaStore 行为（`HongguoLoginScreen.kt:432`、
  `PluginLoginDialog.kt:304` 有截图存相册逻辑），非必要不建议加。
- **国产 ROM**：MIUI / ColorOS 可能还要单独打开「读取/写入外部存储」的独立开关，
  系统页跳转失败会回退到「应用详情页」（第 2 节代码已做三级回退）。
- **lint**：若 `lintVitalRelease` 因这条权限报错，按它提示的 id 在 `<uses-permission>` 上加
  `tools:ignore="对应的id"`（仓库已有 `app/lint-baseline.xml`，也可把新告警收进 baseline）。
- **TV 端**：`TvActivity` 走同一份 manifest，不需要重复声明；电视上如需读 U 盘，
  建议继续用 SAF/`UsbManager`，别在 TV 上强推这个权限（TV 设置页往往没有该入口）。
