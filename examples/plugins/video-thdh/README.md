# 探花视频 · idj1 插件（会员拦截页 → CDN 直连）

`id = com.iduanju.video.thdh` · `type = "video"` · `adult = true`

## 它解决的场景

站点的 `/index.php/vod/play/...` 被替换成「您没有权限访问」的拦截页，但视频文件本身放在公开 CDN 上：

```
详情页主贴封面:  https://<cdn>/<yyyyMMdd>/<hash>/1.jpg
同目录播放列表:  https://<cdn>/<yyyyMMdd>/<hash>/index.m3u8
```

插件不解锁会员、不登录、不伪造会话，只做两件事：

1. `detail()` 读详情页，拿到主贴封面和播放页链接；
2. `play()` 把主封面路径的目录拼上 `index.m3u8`（附几个常见子码率路径），把候选流地址交给 App 播放器。

主封面只在 `.module-info-poster` 容器里取，绝不回退到相关推荐帖的封面——否则会播成另一部片。

## 已实测

| 项 | 结果 |
| :--- | :--- |
| 首页 | 60 条 |
| 分类 `t34/t35/t36` | 各 50 条，`/page/N.html` 可翻页 |
| 搜索「日本」 | 24 条 |
| 详情 | 标题/封面/线路正常 |
| 播放 | 返回 4 条候选流；`<cdn>/index.m3u8` 实测 200，子播放列表 200，分片 200 |

## 已知限制

- 主封面目录 + `index.m3u8` 不是官方契约，站点换模板/换 CDN 布局可能失效；`play()` 会同时给出 4 个候选路径，可手动切换线路。
- 封面/播放域名是随机 CDN（如 `aoskkaxxz.com`、`xnstuwhdws.com`），不在 `permissions.http` 里也能播（播放地址由 App 直接拉流，不走插件 HTTP 白名单）。
