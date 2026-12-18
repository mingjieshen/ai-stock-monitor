> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>

**Goal:** 构建一款基于 Flutter 的纯本地（方案 A）手机端股市盯盘预警与多大模型每日持仓诊断 App。

**Architecture:** 采用 Feature-first + Riverpod 响应式分层架构。底层由本地 SQLite (`sqflite`) 与加密密钥库 (`flutter_secure_storage`) 提供无服务器持久化；数据层直连腾讯财经（行情/K线）与东方财富（7×24快讯）接口；后台层通过 `flutter_foreground_task` 在 A 股交易时段按设定周期（默认 15 分钟）轮询行情并经过波动规则引擎（含阶梯防重冷却）触发 `flutter_local_notifications` 原生弹窗；AI 诊断层通过统一 OpenAI 兼容客户端支持 DeepSeek / 通义千问 / Kimi 等多模型自由切换并输出结构化风险评估报告。

**Tech Stack:** Flutter 3.24+, Dart 3.5+, `flutter_riverpod`, `sqflite`, `shared_preferences`, `flutter_secure_storage`, `dio`, `fast_gbk`, `flutter_foreground_task`, `flutter_local_notifications`.

**Spec:** <!-- 这是一个链接，标题为：2026-12-18-flutter-stock-monitor-design.md -->
[2026-12-18-flutter-stock-monitor-design.md](file:///Users/C5368969/.gemini/antigravity/brain/80b23fa2-0fde-4aa0-8359-fc53cbcec92d/2026-12-18-flutter-stock-monitor-design.md)

## Global Constraints
+ **独立工程路径：** `/Users/C5368969/RGM/stock_monitor_app`（独立于当前 Java 仓库，避免污染工作区 Git 状态）。
+ **零后端依赖：** 严禁硬编码任何第三方中转服务器或写死 API Key；所有大模型 API Key 必须通过 `flutter_secure_storage` 存取。
+ **中文编码兼容：** 腾讯实时行情接口 (`qt.gtimg.cn`) 返回 `GBK` 编码字节流，必须使用 `ResponseType.bytes` 配合 `fast_gbk` 解码，严禁直接按 UTF-8 解析导致中文证券名乱码。
+ **防打扰冷却铁律：** 同一交易日内，同一标的的同一波动档位只允许弹窗一次；只有当波动升级到更高档位（例如日内跌幅从 `-3%` 扩大至 `-5%`）或跨越不同预警类型时才允许再次触发通知。
+ **A 股交易时间窗口：** 仅在周一至周五 `09:15-11:30` 及 `13:00-15:00` 执行定时行情监测轮询（用户手动点击“立即刷新”除外）。

## Review Focus
1. **纯 6 位数字编码自动补全市场前缀：** 用户输入 `518880`、`159338`、`300454`、`688561` 或已带前缀的 `sh518880` 时，必须准确映射为 `sh518880`、`sz159338`、`sz300454`、`sh688561`；输入无效代码（如 `999999` 或空字符串）时返回明确错误而非崩溃（由 Task 2 测试覆盖）。
2. **停牌或开盘集合竞价前价格为 **`0.00`** 的除零保护：** 当接口返回的当前价 `currentPrice == 0` 或昨收价 `prevClose == 0` 时，涨跌幅与波动率计算不得产生 `NaN` 或 `Infinity`，且不得误触发暴跌 `-100%` 预警（由 Task 2 与 Task 4 测试覆盖）。
3. **同档位预警重复轰炸防护：** 某标的日内跌幅达 `-3.2%` 触发日内大幅波动预警后，15 分钟后复查仍为 `-3.1%` 时必须被冷却器拦截；若继续跌至 `-5.1%`（跨入下一阶梯）则允许再次弹窗（由 Task 4 测试覆盖）。
4. **午间休市与夜间/周末自动休眠：** 在周三 `12:15`（午休）或周六 `10:00` 触发后台 Timer 检查时，`TradingHoursChecker` 必须返回 `false` 并跳过网络请求（由 Task 4 测试覆盖）。
5. **大模型返回非标准 Markdown 包裹 JSON 时的容错解析：** 当 DeepSeek / Qwen 返回带有 ```` ```json ... ``` ```` 代码块或思考过程 `<think>...</think>` 的响应时，解析器必须剥离外壳并正确提取风险等级与操作建议，解析失败时回退展示原始 Markdown 正文（由 Task 6 测试覆盖）。

---

## 目录与文件结构设计 (File Structure)
```latex
/Users/C5368969/RGM/stock_monitor_app/
├── pubspec.yaml
├── lib/
│   ├── main.dart
│   ├── core/
│   │   ├── constants/
│   │   │   └── llm_presets.dart          # DeepSeek/Qwen/Kimi/OpenAI 默认配置
│   │   ├── database/
│   │   │   └── app_database.dart         # SQLite 建表与迁移管理
│   │   └── utils/
│   │       ├── symbol_resolver.dart      # 6位股票/ETF编码转 sh/sz/bj 前缀
│   │       └── trading_hours_checker.dart # A股交易时段判定工具
│   ├── features/
│   │   ├── portfolio/
│   │   │   ├── domain/
│   │   │   │   ├── holding.dart          # 持仓实体 (代码、名称、数量、成本价)
│   │   │   │   └── quote.dart            # 实时行情与K线摘要模型
│   │   │   ├── data/
│   │   │   │   ├── tencent_quote_client.dart # 腾讯实时行情(GBK)与30日K线客户端
│   │   │   │   └── portfolio_repository.dart # 持仓 SQLite CRUD
│   │   │   └── presentation/
│   │   │       ├── portfolio_screen.dart     # Tab 1: 持仓看板与盯盘状态栏
│   │   │       └── add_holding_dialog.dart   # 输入编码 -> 识别行情 -> 二次确认弹窗
│   │   ├── monitor/
│   │   │   ├── domain/
│   │   │   │   ├── monitor_config.dart       # 监控间隔、各档波动阈值模型
│   │   │   │   ├── alert_event.dart          # 预警事件与等级模型
│   │   │   │   └── volatility_evaluator.dart # 15分钟急涨急跌/日内/止盈止损/冷却判定引擎
│   │   │   ├── services/
│   │   │   │   ├── notification_service.dart # flutter_local_notifications 封装
│   │   │   │   └── background_monitor_service.dart # flutter_foreground_task 后台常驻服务
│   │   │   └── presentation/
│   │   │       └── alert_history_sheet.dart  # 历史异动弹窗记录抽屉
│   │   └── ai_advisor/
│   │       ├── domain/
│   │       │   ├── llm_provider_config.dart  # 多模型配置模型
│   │       │   └── diagnosis_report.dart     # AI 持仓诊断报告与风险等级模型
│   │       ├── data/
│   │       │   ├── market_news_client.dart   # 东财快讯与个股公告抓取客户端
│   │       │   ├── llm_Settings_repository.dart # SecureStorage API Key 与模型切换持久化
│   │       │   └── openai_compatible_client.dart # 多模型通用请求与 Prompt 组装解析
│   │       └── presentation/
│   │           ├── ai_diagnosis_screen.dart  # Tab 2: 每日 AI 诊断与风险等级页面
│   │           └── settings_screen.dart      # Tab 3: 监控参数与大模型 Key 切换设置页
└── test/
    ├── core/
    │   ├── symbol_resolver_test.dart
    │   └── trading_hours_checker_test.dart
    └── features/
        ├── portfolio/
        │   └── tencent_quote_client_test.dart
        ├── monitor/
        │   └── volatility_evaluator_test.dart
        └── ai_advisor/
            └── openai_compatible_client_test.dart
```

---

### Task 1: 初始化 Flutter 工程与基础工具层（编码前缀识别与交易时段判断）
**Files:**

+ Create: `/Users/C5368969/RGM/stock_monitor_app/pubspec.yaml`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/core/utils/symbol_resolver.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/core/utils/trading_hours_checker.dart`
+ Test: `/Users/C5368969/RGM/stock_monitor_app/test/core/symbol_resolver_test.dart`
+ Test: `/Users/C5368969/RGM/stock_monitor_app/test/core/trading_hours_checker_test.dart`

**Interfaces:**

+ Produces:
    - `String? SymbolResolver.resolveFullSymbol(String rawInput)` — 将用户输入如 `"518880"`、`"159338"`、`"300454"`、`"688561"`、`"sh518880"` 转换为标准腾讯接口代码（`"sh518880"`、`"sz159338"` 等），格式非法返回 `null`。
    - `bool TradingHoursChecker.isTradingTime(DateTime now)` — 判断给定本地时间是否处于周一至周五 `09:15-11:30` 或 `13:00-15:00`。
- [ ] **Step 1: 创建 Flutter 项目并配置 **`pubspec.yaml`** 依赖**

Run:

```bash
flutter create --org com.personal.stockmonitor /Users/C5368969/RGM/stock_monitor_app
```

在 `pubspec.yaml` 中添加核心依赖：`flutter_riverpod`, `dio`, `fast_gbk`, `sqflite`, `path`, `shared_preferences`, `flutter_secure_storage`, `flutter_foreground_task`, `flutter_local_notifications`, `intl`，并在 `dev_dependencies` 添加 `sqflite_common_ffi`。

- [ ] **Step 2: 编写编码识别与交易时段判定的失败测试**

在 `test/core/symbol_resolver_test.dart` 和 `test/core/trading_hours_checker_test.dart` 中编写测试：

```dart
void main() {
  test('resolves 6-digit A-share and ETF codes to market-prefixed symbols', () {
    expect(SymbolResolver.resolveFullSymbol('518880'), 'sh518880'); // 沪市ETF
    expect(SymbolResolver.resolveFullSymbol('688561'), 'sh688561'); // 科创板
    expect(SymbolResolver.resolveFullSymbol('159338'), 'sz159338'); // 深市ETF
    expect(SymbolResolver.resolveFullSymbol('300454'), 'sz300454'); // 创业板
    expect(SymbolResolver.resolveFullSymbol('002439'), 'sz002439'); // 深市主板
    expect(SymbolResolver.resolveFullSymbol('SH512890'), 'sh512890');
    expect(SymbolResolver.resolveFullSymbol('abc'), isNull);
    expect(SymbolResolver.resolveFullSymbol('999999'), isNull);
  });

  test('identifies A-share trading sessions accurately', () {
    expect(TradingHoursChecker.isTradingTime(DateTime(2026, 12, 18, 10, 0)), isTrue);  // 周五早盘
    expect(TradingHoursChecker.isTradingTime(DateTime(2026, 12, 18, 12, 15)), isFalse); // 周五午休
    expect(TradingHoursChecker.isTradingTime(DateTime(2026, 12, 18, 14, 30)), isTrue);  // 周五尾盘
    expect(TradingHoursChecker.isTradingTime(DateTime(2026, 12, 19, 10, 0)), isFalse); // 周六休市
  });
}
```

- [ ] **Step 3: 运行测试确认失败**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/core/`  
Expected: FAIL (Target of URI doesn't exist)

- [ ] **Step 4: 实现 **`SymbolResolver`** 与 **`TradingHoursChecker`

在 `lib/core/utils/symbol_resolver.dart` 实现前缀映射规则：

+ 沪市 (`sh`)：首位为 `6`（沪主板/科创板）、`5`（沪市基金/ETF，如 `51`/`56`/`58`）。
+ 深市 (`sz`)：首位为 `0`（深主板）、`3`（创业板）、`1`（深市基金/ETF/LOF，如 `15`/`16`）。
+ 北交所 (`bj`)：首位为 `8`、`4` 或 `92`。  
在 `lib/core/utils/trading_hours_checker.dart` 实现工作日 `9:15~11:30`（`555 <= minutes <= 690`）与 `13:00~15:00`（`780 <= minutes <= 900`）判断。
- [ ] **Step 5: 运行测试确认通过并提交**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/core/`  
Expected: All tests passed!  
Commit: `git init && git add . && git commit -m "feat: init flutter project with symbol resolver and trading hours checker"`

---

### Task 2: 腾讯实时行情（GBK 解码）与 30 日 K 线数据客户端
**Files:**

+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/portfolio/domain/quote.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/portfolio/data/tencent_quote_client.dart`
+ Test: `/Users/C5368969/RGM/stock_monitor_app/test/features/portfolio/tencent_quote_client_test.dart`

**Interfaces:**

+ Consumes: `SymbolResolver.resolveFullSymbol(String rawInput)`
+ Produces:
    - `class StockQuote`: `{ String fullSymbol, String code, String name, double currentPrice, double prevClose, double openPrice, double highPrice, double lowPrice, double changePercent, double? iopvPremiumRate, DateTime updatedAt }`
    - `class KlineSummary`: `{ double high30d, double low30d, double ma20, List<double> recentCloses }`
    - `Future<StockQuote?> TencentQuoteClient.fetchQuote(String rawOrFullSymbol)`
    - `Future<Map<String, StockQuote>> TencentQuoteClient.fetchBatchQuotes(List<String> symbols)`
    - `Future<KlineSummary?> TencentQuoteClient.fetch30DayKlineSummary(String fullSymbol)`
- [ ] **Step 1: 编写腾讯行情报文解析与停牌 **`0.00`** 边界测试**

在 `test/features/portfolio/tencent_quote_client_test.dart` 编写单元测试（使用真实 `qt.gtimg.cn` 返回格式样本）：

```dart
void main() {
  test('parses Tencent GBK quote line for ETF with IOPV premium rate', () {
    const rawLine = 'v_sh518880="1~黄金ETF华安~518880~7.600~7.557~7.594~355312~192180~163094~7.599~1200~7.598~1202~7.597~6507~7.596~5944~7.595~6140~7.600~2110~7.601~5049~7.602~9401~7.603~8777~7.604~1856~~20261218094216~0.043~0.57~7.603~7.591~7.600/355312/269942946~355312~26994~0.32~~~7.603~7.591~0.16~853.64~853.64~0.00~8.313~6.801~1.48~-6200~7.597~~~~~~26994.2946~0.0000~0~   A~ETF~-18.29~1.70~~~~11.977~7.169~2.32~4.37~-14.18~11232040800~11232040800~-12.87~-19.58~11232040800~-0.04~7.6030~";';
    final quote = TencentQuoteClient.parseSingleQuoteLine(rawLine);
    expect(quote, isNotNull);
    expect(quote!.fullSymbol, 'sh518880');
    expect(quote.name, '黄金ETF华安');
    expect(quote.currentPrice, 7.600);
    expect(quote.prevClose, 7.557);
    expect(quote.changePercent, 0.57);
    expect(quote.iopvPremiumRate, -0.04);
  });

  test('handles pre-market 0.00 currentPrice by falling back to prevClose without NaN', () {
    const rawLine = 'v_sz300454="51~深信服~300454~0.00~143.95~0.00~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~~20261218090000~0.00~0.00~0.00~0.00~";';
    final quote = TencentQuoteClient.parseSingleQuoteLine(rawLine);
    expect(quote!.currentPrice, 143.95);
    expect(quote.changePercent, 0.0);
  });
}
```

- [ ] **Step 2: 运行测试确认失败**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/features/portfolio/tencent_quote_client_test.dart`  
Expected: FAIL

- [ ] **Step 3: 实现 **`StockQuote`**、**`KlineSummary`** 与 **`TencentQuoteClient`

在 `lib/features/portfolio/data/tencent_quote_client.dart` 中：

+ 使用 `dio.get<List<int>>('https://qt.gtimg.cn/q=${symbols.join(",")}', options: Options(responseType: ResponseType.bytes))` 获取字节流，再用 `gbk.decode(bytes)` 转为字符串。
+ 按 `~` 分割字段：`fields[1]` 为名称，`fields[2]` 为 6 位编码，`fields[3]` 为现价（若 `<= 0` 且 `fields[4]` 昨收 `> 0`，则取昨收价作为展示现价，涨跌幅置 `0.0`），`fields[32]` 为涨跌幅百分比；若为 ETF 且 `fields.length > 77`，解析 `fields[77]` 为 IOPV 折溢价率。
+ 实现 `fetch30DayKlineSummary` 请求 `https://web.ifzq.gtimg.cn/appstock/app/fqkline/get?param=$fullSymbol,day,,,30,qfq`，计算近 30 日最高价、最低价及 20 日均线 `ma20`。
- [ ] **Step 4: 运行测试确认通过并提交**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/features/portfolio/tencent_quote_client_test.dart`  
Expected: PASS  
Commit: `git add . && git commit -m "feat: add Tencent GBK quote and 30d kline client"`

---

### Task 3: 持仓数据库持久化与“输入识别 + 二次确认”交互界面
**Files:**

+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/core/database/app_database.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/portfolio/domain/holding.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/portfolio/data/portfolio_repository.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/portfolio/presentation/add_holding_dialog.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/portfolio/presentation/portfolio_screen.dart`
+ Test: `/Users/C5368969/RGM/stock_monitor_app/test/features/portfolio/portfolio_repository_test.dart`

**Interfaces:**

+ Consumes: `StockQuote`, `TencentQuoteClient`
+ Produces:
    - `class Holding`: `{ String fullSymbol, String code, String name, int shares, double? costPrice, DateTime createdAt }`
    - `Future<List<Holding>> PortfolioRepository.getAllHoldings()`
    - `Future<void> PortfolioRepository.upsertHolding(Holding holding)`
    - `Future<void> PortfolioRepository.deleteHolding(String fullSymbol)`
- [ ] **Step 1: 编写 **`PortfolioRepository`** SQLite 增删改查与市值盈亏计算测试**

使用 `sqflite_common_ffi` 编写内存数据库测试：验证插入 `Holding(fullSymbol: 'sh518880', code: '518880', name: '黄金ETF华安', shares: 800, costPrice: 7.55)` 后可读取、更新持股数并计算当日盈亏 `(currentPrice - prevClose) * shares` 与累计盈亏率 `(currentPrice - costPrice) / costPrice * 100`。

- [ ] **Step 2: 运行测试确认失败**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/features/portfolio/portfolio_repository_test.dart`  
Expected: FAIL

- [ ] **Step 3: 实现 **`AppDatabase`**、**`PortfolioRepository`** 及持仓录入二次确认弹窗**
+ 在 `app_database.dart` 创建 `holdings` 表、`alert_logs` 表、`ai_reports` 表。
+ 在 `add_holding_dialog.dart` 实现两步走交互：
    1. **输入态：** 用户输入股票编码 + 持股数量 + 选填成本价，点击“识别股票”。
    2. **确认态：** 调用 `TencentQuoteClient.fetchQuote` 展示识别出的【股票名称、市场代码、当前现价、涨跌幅、预估持仓市值】，用户点击“确认添加”后写入 `PortfolioRepository`。
+ 在 `portfolio_screen.dart` 展示总持仓市值、今日总盈亏、累计总盈亏卡片及持仓列表（支持左滑删除与点击修改）。
- [ ] **Step 4: 运行测试确认通过并提交**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/features/portfolio/portfolio_repository_test.dart`  
Expected: PASS  
Commit: `git add . && git commit -m "feat: implement portfolio SQLite repository and two-step holding confirmation UI"`

---

### Task 4: 波动判定规则引擎与防轰炸冷却机制
**Files:**

+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/monitor/domain/monitor_config.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/monitor/domain/alert_event.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/monitor/domain/volatility_evaluator.dart`
+ Test: `/Users/C5368969/RGM/stock_monitor_app/test/features/monitor/volatility_evaluator_test.dart`

**Interfaces:**

+ Consumes: `Holding`, `StockQuote`
+ Produces:
    - `class MonitorConfig`: `{ int intervalMinutes = 15, bool onlyTradingHours = true, double rapidMoveThresholdPct = 1.5, double dailyMoveThresholdPct = 3.0, double takeProfitPct = 12.0, double stopLossPct = -8.0 }`
    - `enum AlertType { rapidSurge, rapidDrop, dailySurge, dailyDrop, takeProfit, stopLoss, etfPremiumHigh }`
    - `List<AlertEvent> VolatilityEvaluator.evaluate({ required Holding holding, required StockQuote currentQuote, StockQuote? previousSnapshotQuote, required MonitorConfig config, required String tradingDate })`
- [ ] **Step 1: 编写波动检测与同档位去重冷却单元测试**

在 `test/features/monitor/volatility_evaluator_test.dart` 编写测试：

```dart
void main() {
  test('triggers rapidDrop when 15-min price drops >= 1.5% compared to previous snapshot', () {
    final evaluator = VolatilityEvaluator();
    final holding = Holding(fullSymbol: 'sh515400', code: '515400', name: '大数据ETF', shares: 4000, costPrice: 0.74, createdAt: DateTime.now());
    final prev = StockQuote(fullSymbol: 'sh515400', code: '515400', name: '大数据ETF', currentPrice: 0.750, prevClose: 0.745, openPrice: 0.745, highPrice: 0.752, lowPrice: 0.745, changePercent: 0.67, updatedAt: DateTime.now());
    final curr = StockQuote(fullSymbol: 'sh515400', code: '515400', name: '大数据ETF', currentPrice: 0.735, prevClose: 0.745, openPrice: 0.745, highPrice: 0.752, lowPrice: 0.735, changePercent: -1.34, updatedAt: DateTime.now());

    final alerts = evaluator.evaluate(holding: holding, currentQuote: curr, previousSnapshotQuote: prev, config: const MonitorConfig(), tradingDate: '2026-12-18');
    expect(alerts.map((a) => a.type), contains(AlertType.rapidDrop)); // (0.735 - 0.750)/0.750 = -2.0%
  });

  test('suppresses duplicate dailyDrop alert at same tier but fires again when drop deepens by another 2%', () {
    final evaluator = VolatilityEvaluator();
    final holding = Holding(fullSymbol: 'sz300454', code: '300454', name: '深信服', shares: 100, createdAt: DateTime.now());
    final quote1 = StockQuote(fullSymbol: 'sz300454', code: '300454', name: '深信服', currentPrice: 139.34, prevClose: 143.95, openPrice: 143.95, highPrice: 143.95, lowPrice: 139.34, changePercent: -3.20, updatedAt: DateTime.now());
    final quote2 = StockQuote(fullSymbol: 'sz300454', code: '300454', name: '深信服', currentPrice: 139.48, prevClose: 143.95, openPrice: 143.95, highPrice: 143.95, lowPrice: 139.34, changePercent: -3.10, updatedAt: DateTime.now());
    final quote3 = StockQuote(fullSymbol: 'sz300454', code: '300454', name: '深信服', currentPrice: 136.46, prevClose: 143.95, openPrice: 143.95, highPrice: 143.95, lowPrice: 136.46, changePercent: -5.20, updatedAt: DateTime.now());

    expect(evaluator.evaluate(holding: holding, currentQuote: quote1, config: const MonitorConfig(), tradingDate: '2026-12-18'), isNotEmpty);
    expect(evaluator.evaluate(holding: holding, currentQuote: quote2, config: const MonitorConfig(), tradingDate: '2026-12-18'), isEmpty); // 同档冷却拦截
    expect(evaluator.evaluate(holding: holding, currentQuote: quote3, config: const MonitorConfig(), tradingDate: '2026-12-18'), isNotEmpty); // 升级至 -5% 档位重新触发
  });
}
```

- [ ] **Step 2: 运行测试确认失败**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/features/monitor/volatility_evaluator_test.dart`  
Expected: FAIL

- [ ] **Step 3: 实现 **`VolatilityEvaluator`

实现 4 类判定与阶梯去重状态表 `_firedTiersByDateAndSymbol`：

1. **周期急涨急跌：** 对比 `previousSnapshotQuote.currentPrice` 与 `currentQuote.currentPrice`，变化率绝对值 `>= config.rapidMoveThresholdPct`。
2. **日内累计波动：** `currentQuote.changePercent.abs() >= config.dailyMoveThresholdPct`，按每 `2%` 划分阶梯档位（如 `3%~5%` 为 Tier 1，`5%~7%` 为 Tier 2）。
3. **成本止盈止损：** 若 `holding.costPrice != null && holding.costPrice! > 0`，计算总盈亏率达到 `takeProfitPct` 或跌破 `stopLossPct`。
4. **ETF 溢价预警：** 若 `currentQuote.iopvPremiumRate != null && currentQuote.iopvPremiumRate! >= 0.8`。
- [ ] **Step 4: 运行测试确认通过并提交**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/features/monitor/volatility_evaluator_test.dart`  
Expected: PASS  
Commit: `git add . && git commit -m "feat: add volatility evaluator with tiered cooldown deduplication"`

---

### Task 5: 后台常驻服务与原生系统通知弹窗集成
**Files:**

+ Modify: `/Users/C5368969/RGM/stock_monitor_app/android/app/src/main/AndroidManifest.xml`
+ Modify: `/Users/C5368969/RGM/stock_monitor_app/ios/Runner/Info.plist`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/monitor/services/notification_service.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/monitor/services/background_monitor_service.dart`

**Interfaces:**

+ Consumes: `TradingHoursChecker`, `PortfolioRepository`, `TencentQuoteClient`, `VolatilityEvaluator`
+ Produces:
    - `Future<void> NotificationService.init()`
    - `Future<void> NotificationService.showStockAlert(AlertEvent event)`
    - `Future<void> BackgroundMonitorService.startOrUpdateService(MonitorConfig config)`
    - `Future<void> BackgroundMonitorService.stopService()`
- [ ] **Step 1: 配置 Android 与 iOS 后台服务及通知权限**

在 `AndroidManifest.xml` 声明 `FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_DATA_SYNC`、`POST_NOTIFICATIONS`、`WAKE_LOCK` 权限及 `com.pravera.flutter_foreground_task.service.ForegroundService`；在 `Info.plist` 声明 `UIBackgroundModes` (`fetch`, `processing`) 与通知权限描述。

- [ ] **Step 2: 实现 **`NotificationService`** 与 **`BackgroundMonitorService`
+ 在 `notification_service.dart` 配置 Android 高优先级通知渠道 (`Importance.max`, `Priority.high`) 及 iOS 前台弹窗 (`DarwinNotificationDetails(presentAlert: true, presentSound: true)`)。
+ 在 `background_monitor_service.dart` 实现 `TaskHandler`：
    - 按 `config.intervalMinutes * 60 * 1000` 毫秒配置 `ForegroundTaskEventAction.repeat`。
    - 每次触发时，先检查 `if (config.onlyTradingHours && !TradingHoursChecker.isTradingTime(DateTime.now()))`：若非交易时间，仅更新常驻状态栏文案为 `"休市中，等待下一交易时段"` 并跳过网络请求。
    - 若处于交易时段，批量拉取所有持仓行情，调用 `VolatilityEvaluator.evaluate`，对产生的每条 `AlertEvent` 调用 `NotificationService.showStockAlert` 并写入 SQLite `alert_logs` 表，同时更新上一次快照价格。
- [ ] **Step 3: 静态分析与编译校验**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter analyze`  
Expected: No issues found!  
Commit: `git add . && git commit -m "feat: integrate foreground task background monitor and local notifications"`

---

### Task 6: 多大模型 BYOK 切换与每日实时消息 + K 线 AI 持仓诊断引擎
**Files:**

+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/core/constants/llm_presets.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/ai_advisor/domain/llm_provider_config.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/ai_advisor/domain/diagnosis_report.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/ai_advisor/data/market_news_client.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/ai_advisor/data/llm_settings_repository.dart`
+ Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/ai_advisor/data/openai_compatible_client.dart`
+ Test: `/Users/C5368969/RGM/stock_monitor_app/test/features/ai_advisor/openai_compatible_client_test.dart`

**Interfaces:**

+ Consumes: `Holding`, `StockQuote`, `KlineSummary`
+ Produces:
    - `enum LlmProviderId { deepseek, qwen, kimi, openai, custom }`
    - `class DiagnosisReport`: `{ String riskLevel, int riskScore, String portfolioSummary, List<String> newsImpacts, List<HoldingAdvice> holdingAdvices, DateTime generatedAt, String modelUsed }`
    - `Future<DiagnosisReport> OpenAiCompatibleClient.runDailyDiagnosis({ required LlmProviderConfig provider, required String apiKey, required List<Holding> holdings, required Map<String, StockQuote> quotes, required Map<String, KlineSummary> klines, required List<String> latestNews })`
- [ ] **Step 1: 编写大模型响应解析测试（含 **`<think>`** 标签与 Markdown JSON 代码块剥离）**

在 `test/features/ai_advisor/openai_compatible_client_test.dart` 编写测试：

```dart
void main() {
  test('extracts structured DiagnosisReport from DeepSeek response with <think> and markdown fences', () {
    const rawContent = '''
<think>用户持有黄金ETF和大数据ETF，今日欧洲网络攻击发酵...</think>
```json
{
  "riskLevel": "中等偏低",
  "riskScore": 38,
  "portfolioSummary": "攻守兼备，黄金对冲了科技波动",
  "newsImpacts": ["欧洲网络攻击事件提升黄金与网络安全板块关注度"],
  "holdingAdvices": [
    {"symbol": "sh518880", "name": "黄金ETF华安", "action": "继续持有", "reason": "处于7.60元支撑平台上方"}
  ]
}
```

''';  
    final report = OpenAiCompatibleClient.parseDiagnosisContent(rawContent, modelUsed: 'deepseek-reasoner');  
    expect(report.riskLevel, '中等偏低');  
    expect(report.riskScore, 38);  
    expect(report.holdingAdvices.first.action, '继续持有');  
  });  
}

```plain

- [ ] **Step 2: 运行测试确认失败**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/features/ai_advisor/openai_compatible_client_test.dart`
Expected: FAIL

- [ ] **Step 3: 实现预设模型库、财经快讯抓取与通用大模型诊断客户端**

- 在 `llm_presets.dart` 内置预设：
  - **DeepSeek**：`https://api.deepseek.com/v1`，可选模型 `deepseek-chat` / `deepseek-reasoner`
  - **通义千问 (Qwen)**：`https://dashscope.aliyuncs.com/compatible-mode/v1`，可选模型 `qwen-plus` / `qwen-max`
  - **Kimi (Moonshot)**：`https://api.moonshot.cn/v1`，可选模型 `moonshot-v1-8k`
  - **OpenAI / 自定义**：支持用户任意填写 `baseUrl` 与 `modelName`
- 在 `market_news_client.dart` 抓取东方财富 7×24 全球财经快讯与持仓关联个股资讯摘要。
- 在 `openai_compatible_client.dart` 组装包含【持仓数量+成本盈亏】+【30日高低点与20日均线位置】+【今日实时快讯】的诊断 Prompt，解析 JSON 输出（若带 `<think>` 或 ```` ```json ```` 自动剥离，解析异常时优雅降级保留全文）。

- [ ] **Step 4: 运行测试确认通过并提交**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/features/ai_advisor/openai_compatible_client_test.dart`
Expected: PASS
Commit: `git add . && git commit -m "feat: add multi-LLM BYOK client and daily portfolio risk diagnosis engine"`

---

### Task 7: AI 诊断页面、设置页面（切换模型/Key/监控间隔）与主导航整合

**Files:**
- Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/ai_advisor/presentation/ai_diagnosis_screen.dart`
- Create: `/Users/C5368969/RGM/stock_monitor_app/lib/features/ai_advisor/presentation/settings_screen.dart`
- Modify: `/Users/C5368969/RGM/stock_monitor_app/lib/main.dart`
- Test: `/Users/C5368969/RGM/stock_monitor_app/test/widget_test.dart`

**Interfaces:**
- Consumes: All repositories, services, and screens from Tasks 1–6.
- Produces: Complete 3-Tab Flutter Application (`持仓盯盘` / `AI 诊断` / `设置`).

- [ ] **Step 1: 编写主界面 3-Tab 导航与模型切换 Widget 测试**

在 `test/widget_test.dart` 编写 Widget 测试：验证底部导航栏包含 `持仓盯盘`、`AI诊断`、`设置` 三个入口，点击切换到 `设置` 页可见监控间隔选择（`5分钟` / `15分钟` / `30分钟`）与大模型切换下拉框（`DeepSeek` / `通义千问` / `Kimi` / `自定义`）。

- [ ] **Step 2: 运行测试确认失败**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test test/widget_test.dart`
Expected: FAIL

- [ ] **Step 3: 实现 `AiDiagnosisScreen`、`SettingsScreen` 与 `main.dart` 整合**

- `AiDiagnosisScreen`：顶部显示当前激活模型与“立即生成今日诊断”按钮；中部以红/黄/绿徽章展示风险等级与 0-100 风险仪表盘；下部展示今日关联快讯解读与每只持仓的“持有/加仓/止盈/减仓”卡片。
- `SettingsScreen`：
  - 监控设置区：轮询间隔切换（5/15/30/60分钟）、仅交易时段运行开关、15分钟急涨急跌阈值滑块、日内波动阈值滑块、止盈止损线设置。
  - 大模型 BYOK 配置区：一键切换模型厂商、输入/隐藏 API Key（存入 `FlutterSecureStorage`）、自定义模型名与“测试连通性”按钮。
- `main.dart`：初始化 `ProviderScope`、`NotificationService` 与 `WithForegroundTask` 根组件。

- [ ] **Step 4: 运行全量测试与静态检查并提交**

Run: `cd /Users/C5368969/RGM/stock_monitor_app && flutter test && flutter analyze`
Expected: All tests passed, 0 analyzer errors.
Commit: `git add . && git commit -m "feat: complete AI diagnosis screen, BYOK model switcher settings, and 3-tab shell"`
```

