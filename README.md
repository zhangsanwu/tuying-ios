# 途影轨迹

一款以记录为主的中文 iPhone 应用。使用 SwiftUI、Core Location 和 MapKit，最低支持 iOS 17。轨迹保存在设备本地，无需登录。地图底图由系统提供，离线时可能无法加载。

## 开始记录

1. 在「记录」页点击「开始记录」，允许使用期间访问位置，开启精确位置。等待定位稳定后再锁屏。
2. 查看用时、里程、时速和海拔。在有近期有效位置时可添加精彩标记。定位频率由系统决定，采样目标约为每秒一次。
3. 暂停会停止定位并冻结用时。继续后新建一段，不累计两段之间的距离。结束时先暂停，再点「结束」并确认。
4. 在「行程」中点地图看路线概览，点分享图标导出或删除。轨迹不足两个有效点或没有实际位移时不能用于途影。
5. 「同步」页提供手动文件传输。「设置」可选择自驾或步行、高精度或约十米定位，下次记录或继续时生效。

位置授权和后台记录遵循 [Apple 后台定位说明](https://developer.apple.com/documentation/corelocation/cllocationmanager/allowsbackgroundlocationupdates)。应用只在用户主动操作且处于前台时启动。系统可能中断更新。强制关闭、崩溃或重启后不会自动在后台重新开始。重开应用会恢复到最后写入事件并暂停，期间缺失的位置和时间不会补造。暂停、恢复、删除或导出请在安全停车后操作。

## GPX 与途影

- 轨迹写成 [GPX 1.1](https://www.topografix.com/GPX/1/1/)，包含经纬度、UTC 时间和有效海拔，标记写为 waypoints。无效速度或海拔显示为「—」。断点超过 30 秒或主动暂停会切段。
- 导出时选择「存储到文件」，通过自己的设备或文件服务传给浏览器，在途影的「智能剪辑 → 路线 → 实拍轨迹」导入。不要把实际行程提交到仓库、公开 issue 或构建日志。
- 每个文件小于 16 MiB。超长单段按时间二分，文件间共享边界点。完整导出保留各段，途影现有导入器会把不同段的轨迹点依次连接，暂停期间移动过建议用「按有效行驶段导出」并分别导入。无有效位移的分段会跳过。浏览器一次只选择一个文件。
- 现有导入器会压缩到最多 240 个展示点，按成片进度显示。尚未按原片拍摄时间匹配，也不会自动把 GPX 标记转换为剪辑点。
- 位置记录不自动上传，轨迹目录排除系统备份。卸载、切换签名或重新安装前请先备份 GPX。分享文件含准确时间与位置，当前未隐藏起终点。

## 构建和测试

在 macOS 上打开 `Tuying.xcodeproj`，选择共享方案 `Tuying`。核心逻辑也可在项目根目录使用 `swift test` 独立测试。没有第三方应用依赖。

在 GitHub 仓库的 Actions 页面选择 **Tuying iPhone → Run workflow → main**。仅支持手动触发，普通 push 不会构建。工作流依据 [GitHub 的 Xcode 27 镜像清单](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) 指定 Xcode 27.2。镜像如有调整，请检查 DEVELOPER_DIR。

工作流会检查工程、在 macOS 运行 Swift 包测试、分别编译模拟器和 iPhone 真机目标，最后打包未签名的 arm64 应用。不会运行真机测试，也不会自动签名。构建不需要 Apple ID、证书、服务端配置或轨迹文件。

## 在 Windows 和 iPhone 上试装

1. 打开成功的工作流运行，在 Artifacts 下下载 **Tuying-unsigned-iphone**。解压外层 ZIP 后得到 `Tuying-unsigned.ipa` 和 `SHA256.txt`。用 PowerShell 执行 `Get-FileHash .\Tuying-unsigned.ipa -Algorithm SHA256` 核对摘要。保留 IPA 本身，不要再解包。
2. **未签名 IPA 不能直接安装**。可以尝试 [AltStore Classic 的 Windows 官方流程](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)，按官方说明准备 iTunes、iCloud 和 AltServer。用数据线连接自己的 iPhone，信任这台电脑，在 AltServer 中选择自己的设备并安装 AltStore。按系统提示处理开发者模式和开发者信任。
3. 将 IPA 保存到 iPhone 的「文件」。在 AltStore Classic 的 My Apps 中用加号选择该 IPA，由本地工具重新签名安装。按需保持 AltServer 在线，电脑与手机处于可互通的网络。Apple 账户信息仅由本人在可信签名工具中输入，切勿交给其他人、仓库、Actions 或在线签名站点。
4. [AltStore 的免费签名说明](https://faq.altstore.io/altstore-classic/your-altstore) 提示通常需要在 7 天到期前刷新。具体兼容性和限制以设备、系统、账号和工具版本为准。iOS 27.2.1 兼容性仍需实测。若无法安装，可用 Mac 上的 Xcode、自己的开发团队与唯一 Bundle ID 签名运行。

## 真机验收清单

- 测试拒绝定位、精确位置关闭、重新授权、初次允许后启动。未点击开始时应无位置记录。
- 安全条件下测试前台 5 分钟、锁屏 20 分钟、无网络和隧道后恢复。核对 GPX 的 UTC 时间间隔、漂移和里程，记录耗电及设备温度。
- 暂停后移动，继续再保存，确认行程不连接两段。模拟中途退出，重开时应为暂停，已写入的数据仍在。
- 将 GPX 导入途影，核对轨迹、方向与时长，再测试长行程分段。确认删除后重开不会恢复已删除的行程。

后续计划包括时间回放、实时活动、设备配对与家庭网络同步、拍摄时差校正。
