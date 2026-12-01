# 参考小说插件：维基文库（idj1 `type: "novel"`）

这是 `docs/plugins/SPEC_ZH.md` §6.6 的**可运行参考实现**：一个最小的、完全不写站的公有领域小说源。

- 站点：`zh.wikisource.org`（MediaWiki 只读 API，无登录、无付费章节、无写入操作）
- 依赖能力：`http` 到 `zh.wikisource.org`，`media` 到 `upload.wikimedia.org`
- 导出：`home` · `category` · `search` · `suggestions` · `detail` · `chapters` · `content`
- 目录约定：书籍页下的子页面（`紅樓夢/第001回`…）即章节；没有子页面的书整页当「正文」一章
- 正文：`action=parse&prop=text` → `host.html.parse` → `div.mw-parser-output > p`，跳过「回目录／下一回」导航段

## 打包与安装

```
python3 scripts/pack-plugins.py          # → local-plugins/wikisource.idjplugin
```

然后在 App 的「插件」页安装该 `.idjplugin`（或把 `manifest.json` 的 HTTPS 地址加进订阅）。

> 本目录是**审阅副本**。仓库把 `PluginsSrc/` 与 `local-plugins/` 一起 `.gitignore`（第三方源不进仓库），
> 真正参与打包的是 `PluginsSrc/wikisource/`；两份内容保持一致，改动请两处同步。

## 契约自检

三端测试都会校验 `local-plugins/` 里每个 `.idjplugin` 的 manifest 与导出：

```
# iOS
IDJ_PYTHON=0 xcodebuild test -project STV.xcodeproj -scheme STV \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:STVTests/PluginTests/testNoBundledPluginsAndLocalPacksValidate

# Android（JDK 21）
cd android && ./gradlew :core:test --tests 'app.iduanju.core.plugin.PluginHostTest'
```

`type: "novel"` 的插件必须在 manifest 里声明 `detail` + `chapters` + `content`，否则安装期就会被拒。
