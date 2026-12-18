## 1. 目标与背景 (Intent & Why)
为个人投资者打造一款运行在手机端（Android / iOS）的**纯本地、无后端服务器**的持仓盯盘与 AI 风险诊断独立 App。

+ 用户无需购买云服务器，所有持仓数据与大模型 API Key 均保存在手机本地。
+ 解决日常上班无法时刻盯盘的痛点：在 A 股交易时段按固定间隔（如 15 分钟）后台轮询行情，出现急涨急跌或触及止盈止损线时立刻弹出系统通知；每日结合实时财经快讯与近 30 日 K 线走势，通过可切换的大模型（DeepSeek / Qwen / Kimi / OpenAI 兼容接口）生成持仓合理性评估与风险等级报告。

## 2. 范围界定 (Goals, Non-Goals, Anti-Goals)
+ **Goals（核心目标）：**
    1. 股票/ETF 编码输入、实时行情自动识别（支持沪 `sh`、深 `sz`、北 `bj` 及场内 ETF）与二次弹窗确认录入（含持股数量、选填成本价）。
    2. 可配置监测周期（5 / 15 / 30 / 60 分钟），具备 A 股交易时段感知（工作日 `09:15-11:30`、`13:00-15:00`），非交易时段自动休眠。
    3. 后台常驻运行（Android 前台常驻通知栏服务 + WorkManager；iOS BGAppRefreshTask），检测到“周期内急涨急跌”、“日内大幅波动”、“累计止盈止损触发”或“ETF 折溢价异常”时触发系统通知弹窗，并具备防轰炸冷却去重机制。
    4. 多大模型 BYOK（自带 Key）切换管理，每日聚合持仓关联快讯 + 30 日前复权日 K 线高低点，生成结构化的持仓合理性分析、风险等级（低/中/高 + 0~100 风险分）与操作建议。
+ **Non-Goals（不做事项）：**
    - 不对接券商实盘交易接口，不涉及资金划转。
    - 不做复杂的分时图/K线画线工具。
    - 不设云端账号体系，不上传用户持仓或 API Key 到任何第三方后端。
+ **Anti-Goals（必须避免的失败情形）：**
    - 避免同一档位异动每 15 分钟重复弹窗骚扰用户。
    - 避免腾讯财经接口返回的 `GBK` 编码中文名称在 Flutter 中显示为乱码。
    - 避免非交易时间（夜间/周末）后台高频轮询耗尽手机电量。

## 3. 架构方案对比与选型 (Approaches)
+ **方案 A（已选定）：Flutter 纯本地 App + 前台常驻服务 (**`flutter_foreground_task`** + **`flutter_local_notifications`**)**
    - 优势：零服务器成本、隐私绝对安全、跨平台一套代码编译 Android APK 与 iOS App。
    - 权衡：Android 端通过常驻状态栏通知可实现稳定的 15 分钟准时唤醒；iOS 端受限于苹果系统沙盒，锁屏后台刷新间隔由系统调度，亮屏或前台时实时精准。
+ **方案 B（备选未选）：手机 App + 轻量云端定时任务 + 推送服务**
    - 虽能解决 iOS 锁屏定时精准度问题，但需额外部署云端任务与推送通道，增加维护成本。
+ **方案 C（备选未选）：移动端 PWA + 第三方 Webhook 推送**
    - 缺少独立原生 App 的系统级常驻体验。

## 4. 核心技术栈与数据源规范 (Technical Specifications)
+ **框架与语言：** Flutter 3.24+ / Dart 3.5+
+ **状态管理与持久化：**
    - 状态管理：`flutter_riverpod` (`^2.6.1`)
    - 本地数据库：`sqflite` (`^2.4.1`) 存储持仓列表 (`holdings`)、历史价格快照 (`price_snapshots`)、预警记录 (`alert_logs`)、AI 诊断报告 (`ai_reports`)
    - 偏好设置：`shared_preferences` (`^2.3.3`) 存储监控频率、阈值开关、当前激活的大模型提供商
    - 密钥安全存储：`flutter_secure_storage` (`^9.2.2`) 硬件级加密存储各厂商 API Key
+ **网络与编码解析：**
    - `dio` (`^5.7.0`) + `charset_converter` / `fast_gbk`（用于解码 `qt.gtimg.cn` 返回的 GBK 字节流）
+ **后台任务与通知：**
    - `flutter_foreground_task` (`^8.13.0`)：管理交易时段后台定时器与常驻通知栏
    - `flutter_local_notifications` (`^18.0.1`)：弹出高优先级系统预警通知与声音震动
+ **数据源接口：**
    1. **实时行情与编码识别：** `https://qt.gtimg.cn/q={market}{code}`（自动根据首位数字推导前缀：`6`/`5` -> `sh`，`0`/`3`/`1` -> `sz`，`8`/`4` -> `bj`）
    2. **30 日前复权 K 线接口：** `https://web.ifzq.gtimg.cn/appstock/app/fqkline/get?param={market}{code},day,,,30,qfq`
    3. **实时财经快讯与个股新闻接口：** 东方财富 7×24 快讯及个股资讯公开 JSON 接口
    4. **大模型接口：** 统一基于 OpenAI 兼容 `/v1/chat/completions` 协议，预设 DeepSeek (`https://api.deepseek.com/v1`)、通义千问 (`https://dashscope.aliyuncs.com/compatible-mode/v1`)、Kimi (`https://api.moonshot.cn/v1`)、OpenAI 及自定义 Base URL。

