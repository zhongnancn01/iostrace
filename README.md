# PingTrace：iOS 上的 ICMP Ping 与 Traceroute 二合一工具

SwiftUI 原生应用，目标系统 **iOS 27**，采用 **Liquid Glass** 设计语言。

## 功能一览

### 核心需求
| 需求 | 实现 |
|---|---|
| Liquid Glass 设计 | `glassEffect`、`GlassEffectContainer`、`.glass` / `.glassProminent` 按钮、可收起的 TabBar，配合流动的 Mesh 渐变和网格背景 |
| ICMP Ping | 非特权 `SOCK_DGRAM + IPPROTO_ICMP/ICMPV6` 套接字，无需越狱；支持次数、持续 Ping、间隔、超时、负载大小、TTL |
| ICMP Traceroute | 逐步递增 TTL / Hop Limit，解析 Time Exceeded、Echo Reply、Destination Unreachable；**并行多跳探测**，速度比经典逐跳快数倍 |
| IPv4 / IPv6 双栈 | 自动 / 仅 IPv4 / 仅 IPv6；自动模式下按系统 RFC 6724 排序，或在网络支持 IPv6 时优先 AAAA |
| 自定义 DNS | 系统解析、**自定义 UDP DNS 服务器**（支持 IPv4、IPv6 与自定义端口）、**DoH（RFC 8484）**，内置阿里、腾讯、114、Cloudflare、Google、Quad9 预设 |
| ipinfo 归属地 | `ipinfo.io/{ip}/json`，Token 存钥匙串；带缓存和并发请求合并；私有地址自动识别跳过 |
| 可视化地图 | Apple MapKit；大圆（geodesic）路径，节点依次点亮，渐变光束沿路径推进，可重播，支持全屏、标准/混合/卫星样式 |

### 额外增强
- **实时统计**：发送、接收、丢包率、最小、平均、最大、抖动、标准差
- **图表**：Ping 实时延迟曲线（含超时标记、平均线）、Traceroute 逐跳延迟柱状图（含最小最大区间）
- **逐跳详情**：PTR 反向解析（自定义 DNS 时也走自定义服务器）、ASN、运营商、城市、时区、坐标，ECMP 多路径显示
- **节点详情页**：一键 Ping 或追踪该节点、复制 IP
- **出口定位**：自动查询本机公网出口 IP，作为地图轨迹起点
- **DNS 透明化**：显示解析服务器、耗时、全部 A/AAAA/CNAME 记录，点选任一地址可直接改测
- **历史记录**（SwiftData）：自动保存，支持搜索、筛选、收藏、滑动删除、再次运行
- **导出分享**：traceroute 风格文本报告、完整 JSON、**GeoJSON 轨迹**（可导入 geojson.io / QGIS）
- **快捷指令**：「Ping 主机」直接返回延迟结果，「路由追踪」打开 App 执行
- **URL Scheme**：`pingtrace://ping/1.1.1.1`、`pingtrace://trace/apple.com`
- **网络状态**：Wi‑Fi / 蜂窝 / 有线、IPv4 / IPv6 可用性、低数据模式提示
- 触感反馈、深浅色切换、快捷目标与最近记录、输入时自动从 URL 中提取主机

## 运行方法

1. 用 **Xcode 26 或更高版本**（需带 iOS 27 SDK）打开 `PingTrace.xcodeproj`
2. 在 *Signing & Capabilities* 中选择你的开发团队，并把 Bundle ID `com.example.PingTrace` 改成你自己的
3. 选择真机运行。模拟器可以运行，但 ICMP 行为取决于 Mac 主机网络，建议用真机测试
4. （可选）在「设置 → IP 归属地」填入 ipinfo Token（在 https://ipinfo.io/signup 免费注册），避免匿名额度限速

> 工程使用 Xcode 16+ 的「文件夹同步组」，在 `PingTrace/` 下新增文件会自动加入编译。
> 如果工程文件打不开，可安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 后执行 `xcodegen generate`，用仓库里的 `project.yml` 重新生成。

## 目录结构

```
PingTrace/
├── App/            应用入口、导航路由、快捷指令
├── Core/           ICMP 套接字、报文编解码、Ping 引擎、Traceroute 引擎、IP 地址类型
├── DNS/            DNS 报文编解码、系统 / UDP / DoH 解析器
├── Services/       设置（含钥匙串）、ipinfo、网络监控、目标解析、报告导出
├── Models/         数据模型、SwiftData 历史记录
├── ViewModels/     Ping / Traceroute 状态管理
└── Views/          界面（组件、Ping、追踪、地图、历史、设置）
```

## 技术说明

- **为什么不用 SOCK_RAW**：iOS 沙盒禁止原始套接字。Darwin 的 `SOCK_DGRAM` ICMP 套接字允许普通 App 收发 Echo，并能收到与本套接字相关的 Time Exceeded 和 Unreachable 报文，因此可以实现完整的 ICMP traceroute。
- **IPv4**：发送时自行计算校验和；接收的数据带 IPv4 头，需要按 IHL 跳过（同时可以读到回包 TTL）。
- **IPv6**：校验和由内核根据伪首部计算；设置 `ICMP6_FILTER` 放行全部类型；接收数据不含 IPv6 头。
- **报文匹配**：先按 identifier + sequence 匹配，负载中另带 32 位会话标记。即使内核改写了 identifier 也能匹配，并能区分同时运行的多个会话。
- **并发模型**：收发在独立 `Thread` 上阻塞执行（poll 分片等待，可随时取消），通过 `AsyncThrowingStream` 推送到 `@MainActor` 的 ViewModel；`getaddrinfo`、`getnameinfo`、UDP DNS 等阻塞调用放到 GCD 全局队列，不占用 Swift 并发线程池。

## 已知限制

- 部分运营商或路由器会对 ICMP 限速或直接丢弃，中间跳出现 `*` 属正常现象；可在设置中减小「并行跳数」。
- ipinfo 的坐标对骨干网 IP 多为城市级或国家级精度，地图会把 30 km 以内的连续跳合并显示。
- 本工程在无 Xcode 的环境中编写，尚未实际编译。首次构建如有少量 API 差异导致的报错，按 Xcode 提示修复即可，或把报错信息发给我。
