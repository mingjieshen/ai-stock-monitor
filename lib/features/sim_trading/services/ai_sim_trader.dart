import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/utils/trading_hours_checker.dart';
import '../../ai_advisor/data/llm_settings_repository.dart';
import '../../ai_advisor/data/openai_compatible_client.dart';
import '../../portfolio/data/tencent_quote_client.dart';
import '../../portfolio/domain/kline_bar.dart';
import '../../portfolio/domain/quote.dart';
import '../data/ai_sim_repository.dart';
import '../data/ai_sim_settings_repository.dart';
import '../domain/ai_sim_engine.dart';
import '../domain/ai_sim_universe.dart';
import '../domain/sim_engine.dart';

/// Outcome category of one [AiSimTrader.runCycle] call.
enum AiSimCycleStatus {
  /// The feature switch in Settings is off.
  skippedDisabled,

  /// Outside A-share trading sessions — the AI is not asked to trade.
  skippedOutsideTradingHours,

  /// Enabled, but no usable LLM provider / API key is configured.
  skippedNoLlm,

  /// A successful decision happened less than [AiSimEngine.minDecisionGap]
  /// ago (guards a manual run racing the background polling cycle).
  skippedTooSoon,

  /// Another cycle is already running.
  skippedBusy,

  /// The LLM answered and its actions were applied (possibly none).
  executed,

  /// Quote fetch, LLM request or response parsing failed.
  failed,
}

/// Result of one AI paper-trading cycle.
class AiSimCycleResult {
  const AiSimCycleResult({
    required this.status,
    this.message = '',
    this.decision,
    this.execution,
  });

  final AiSimCycleStatus status;

  /// Short Chinese message suitable for a SnackBar / debug log.
  final String message;

  final AiSimDecision? decision;
  final AiSimExecutionResult? execution;

  bool get isFailure => status == AiSimCycleStatus.failed;
}

/// Runs one "let the AI manage the paper account" cycle.
///
/// Shared by the background polling service (every monitor cycle during
/// trading hours) and the "立即决策" button on the AI paper-trading screen.
/// All rules are enforced locally by [AiSimEngine]; the LLM only proposes.
class AiSimTrader {
  AiSimTrader({
    required this.repository,
    required this.quoteClient,
    required this.llmSettings,
    required this.settingsRepository,
    OpenAiCompatibleClient? llmClient,
    DateTime Function()? now,
  }) : _llmClient = llmClient ?? OpenAiCompatibleClient(),
       _now = now ?? DateTime.now;

  final AiSimRepository repository;
  final TencentQuoteClient quoteClient;
  final LlmSettingsRepository llmSettings;
  final AiSimSettingsRepository settingsRepository;
  final OpenAiCompatibleClient _llmClient;
  final DateTime Function() _now;

  /// Upper bound for the batch quote request of one cycle.
  static const Duration quoteTimeout = Duration(seconds: 12);

  /// Upper bound for each daily K-line request (candidate context).
  static const Duration klineTimeout = Duration(seconds: 8);

  static const String systemPrompt =
      '你是一位纪律严明的 A 股短线交易员，正在管理一个本金 10 万元的虚拟模拟盘。'
      '目标是在控制回撤的前提下稳健积累收益：不追高、不满仓单押一只、判断错了及时止损。'
      '只能依据用户提供的真实行情数据做决策，不要编造数据或价格。'
      '请严格按要求只输出一个 JSON 对象，不要输出 JSON 以外的任何内容。';

  bool _inFlight = false;
  String? _dailyStatsDate;
  Map<String, AiSimDailyStat>? _dailyStats;

  /// Whether a cycle is currently running in this instance.
  bool get isRunning => _inFlight;

  // -------------------------------------------------------------------------
  // Cycle
  // -------------------------------------------------------------------------

  /// Runs one full cycle: check switch + trading hours + LLM config, gather
  /// quotes, ask the LLM, enforce [AiSimEngine] rules, persist trades and
  /// append an equity point. Never throws.
  Future<AiSimCycleResult> runCycle({DateTime? at}) async {
    if (_inFlight) {
      return const AiSimCycleResult(
        status: AiSimCycleStatus.skippedBusy,
        message: 'AI 决策进行中，请稍候',
      );
    }
    _inFlight = true;
    try {
      final enabled = await settingsRepository.isEnabled();
      if (!enabled) {
        return const AiSimCycleResult(
          status: AiSimCycleStatus.skippedDisabled,
          message: 'AI 自主模拟盘未开启',
        );
      }

      final now = at ?? _now();
      if (!TradingHoursChecker.isTradingTime(now)) {
        return const AiSimCycleResult(
          status: AiSimCycleStatus.skippedOutsideTradingHours,
          message: '当前非交易时段，AI 模拟盘只在交易时段决策',
        );
      }

      final provider = await llmSettings.getActiveProviderConfig();
      final apiKey = await llmSettings.getApiKey(provider.id);
      if (apiKey == null ||
          apiKey.trim().isEmpty ||
          provider.baseUrl.trim().isEmpty) {
        return const AiSimCycleResult(
          status: AiSimCycleStatus.skippedNoLlm,
          message: '尚未配置大模型 API Key，请到「设置 → 大模型配置」填写',
        );
      }

      final initialAccount = await repository.getOrCreateAccount(now: now);
      final lastDecision = initialAccount.lastDecisionAt;
      if (lastDecision != null &&
          !now.isBefore(lastDecision) &&
          now.difference(lastDecision) < AiSimEngine.minDecisionGap) {
        return const AiSimCycleResult(
          status: AiSimCycleStatus.skippedTooSoon,
          message: '刚刚已决策，请稍后再试',
        );
      }

      // T+1 rollover: yesterday's buys become sellable today.
      final today = SimEngine.formatDate(now);
      final storedPositions = await repository.getPositions();
      final positions = SimEngine.refreshSellable(storedPositions, today);
      for (var i = 0; i < positions.length; i++) {
        if (positions[i].sellableQty != storedPositions[i].sellableQty) {
          await repository.upsertPosition(positions[i]);
        }
      }

      final symbols = <String>{
        for (final candidate in aiSimCandidatePool) candidate.fullSymbol,
        for (final position in positions) position.fullSymbol,
        for (final index in aiSimIndexPool) index.fullSymbol,
      };
      final quotes = await _fetchQuotes(symbols);
      if (quotes.isEmpty) {
        await repository.setLastError('行情获取失败，本轮跳过');
        return const AiSimCycleResult(
          status: AiSimCycleStatus.failed,
          message: '行情获取失败，本轮跳过',
        );
      }
      final dailyStats = await _loadDailyStats(today);
      final indexQuotes = <String, StockQuote>{
        for (final index in aiSimIndexPool)
          if (quotes[index.fullSymbol] != null)
            index.fullSymbol: quotes[index.fullSymbol]!,
      };

      final prompt = buildPrompt(
        now: now,
        account: initialAccount,
        positions: positions,
        quotes: quotes,
        dailyStats: dailyStats,
        indexQuotes: indexQuotes,
      );
      final completion = await _llmClient.chatCompletion(
        provider: provider,
        apiKey: apiKey.trim(),
        systemPrompt: systemPrompt,
        userPrompt: prompt,
        temperature: 0.3,
      );
      final content = completion.content;
      if (completion.errorDescription != null ||
          content == null ||
          content.trim().isEmpty) {
        final reason = completion.errorDescription ?? 'AI 返回内容为空';
        await repository.setLastError('AI 请求失败：$reason');
        return AiSimCycleResult(
          status: AiSimCycleStatus.failed,
          message: 'AI 请求失败：$reason',
        );
      }

      final decision = AiSimEngine.parseDecision(content);
      if (decision == null) {
        await repository.setLastError('AI 返回内容无法解析为 JSON 交易指令');
        return const AiSimCycleResult(
          status: AiSimCycleStatus.failed,
          message: 'AI 返回内容无法解析为 JSON 交易指令',
        );
      }

      // Fetch quotes for any symbols the model named outside the pool.
      final missing = <String>{
        for (final action in decision.actions)
          if (!quotes.containsKey(action.fullSymbol)) action.fullSymbol,
      };
      if (missing.isNotEmpty) {
        quotes.addAll(await _fetchQuotes(missing));
      }

      // Re-read fresh state right before executing (the LLM call took time).
      final freshAccount = await repository.getOrCreateAccount(now: now);
      final freshPositions = SimEngine.refreshSellable(
        await repository.getPositions(),
        today,
      );
      final execution = AiSimEngine.executeDecision(
        cash: freshAccount.cash,
        positions: freshPositions,
        quotes: quotes,
        decision: decision,
        now: now,
      );
      for (final step in execution.steps) {
        if (step.isBuy) {
          await repository.executeBuy(
            newCash: step.cashAfter,
            position: step.position!,
            trade: step.trade,
          );
        } else {
          await repository.executeSell(
            newCash: step.cashAfter,
            position: step.position,
            trade: step.trade,
          );
        }
      }
      await repository.addEquityPoint(
        AiSimEquityPoint(
          recordedAt: now,
          totalAsset: execution.totalAssetAfter,
          cash: execution.cashAfter,
          positionValue: execution.totalAssetAfter - execution.cashAfter,
        ),
      );
      await repository.markDecision(
        decisionAt: now,
        summary: decision.analysis,
        model: provider.modelName,
      );
      return AiSimCycleResult(
        status: AiSimCycleStatus.executed,
        message: summarizeExecution(execution),
        decision: decision,
        execution: execution,
      );
    } catch (error, stackTrace) {
      debugPrint('AiSimTrader.runCycle failed: $error\n$stackTrace');
      try {
        await repository.setLastError('本轮决策异常：${error.runtimeType}');
      } catch (_) {
        // Ignore storage failures while reporting an error.
      }
      return AiSimCycleResult(
        status: AiSimCycleStatus.failed,
        message: '本轮决策异常：${error.runtimeType}',
      );
    } finally {
      _inFlight = false;
    }
  }

  /// Human-readable one-line summary of the executed actions.
  static String summarizeExecution(AiSimExecutionResult execution) {
    if (execution.steps.isEmpty) {
      return 'AI 本轮选择观望，没有交易';
    }
    final parts = <String>[
      for (final step in execution.steps)
        '${step.isBuy ? '买入' : '卖出'} ${step.trade.name} ${step.trade.quantity} 股',
    ];
    return 'AI 已执行：${parts.join('；')}';
  }

  Future<Map<String, StockQuote>> _fetchQuotes(
    Iterable<String> symbols,
  ) async {
    final list = symbols.toSet().toList();
    if (list.isEmpty) {
      return <String, StockQuote>{};
    }
    try {
      final result = await quoteClient
          .fetchBatchQuotes(list)
          .timeout(
            quoteTimeout,
            onTimeout: () => const <String, StockQuote>{},
          );
      return Map<String, StockQuote>.of(result);
    } catch (_) {
      return <String, StockQuote>{};
    }
  }

  /// Fetches (once per trading day) the daily-bars context for the candidate
  /// pool: 5-day / 20-day change and MA20.
  Future<Map<String, AiSimDailyStat>> _loadDailyStats(String date) async {
    final cached = _dailyStats;
    if (_dailyStatsDate == date && cached != null) {
      return cached;
    }
    final entries = await Future.wait<MapEntry<String, AiSimDailyStat?>>(
      aiSimCandidatePool.map((candidate) async {
        try {
          final bars = await quoteClient
              .fetchDailyKline(candidate.fullSymbol, count: 25)
              .timeout(
                klineTimeout,
                onTimeout: () => const <KlineBar>[],
              );
          return MapEntry<String, AiSimDailyStat?>(
            candidate.fullSymbol,
            AiSimEngine.dailyStatFromBars(bars),
          );
        } catch (_) {
          return MapEntry<String, AiSimDailyStat?>(
            candidate.fullSymbol,
            null,
          );
        }
      }),
    );
    final stats = <String, AiSimDailyStat>{
      for (final entry in entries)
        if (entry.value != null) entry.key: entry.value!,
    };
    // Cache only when most candidates answered; otherwise retry next cycle.
    if (stats.length * 2 >= aiSimCandidatePool.length) {
      _dailyStatsDate = date;
      _dailyStats = stats;
    }
    return stats;
  }

  // -------------------------------------------------------------------------
  // Prompt
  // -------------------------------------------------------------------------

  /// Builds the Chinese user prompt for one decision cycle. Pure and
  /// deterministic for easy testing.
  static String buildPrompt({
    required DateTime now,
    required AiSimAccount account,
    required List<SimPosition> positions,
    required Map<String, StockQuote> quotes,
    required Map<String, AiSimDailyStat> dailyStats,
    required Map<String, StockQuote> indexQuotes,
  }) {
    final buffer = StringBuffer();
    final totalAsset = AiSimEngine.computeTotalAsset(
      cash: account.cash,
      positions: positions,
      quotes: quotes,
    );
    final positionValue = totalAsset - account.cash;
    final totalReturnPct = account.initialCash > 0
        ? (totalAsset / account.initialCash - 1) * 100
        : 0.0;

    buffer.writeln('【当前时间】${_formatDateTime(now)}（${_weekdayName(now)}，A股交易时段）');
    buffer.writeln();

    buffer.writeln('【市场指数】');
    if (indexQuotes.isEmpty) {
      buffer.writeln('（指数行情暂缺）');
    } else {
      final parts = <String>[
        for (final index in aiSimIndexPool)
          if (indexQuotes[index.fullSymbol] != null)
            '${_quoteName(indexQuotes[index.fullSymbol]!, index.name)} '
                '${_fmtPrice(indexQuotes[index.fullSymbol]!.currentPrice)}'
                '（${_signedPct(indexQuotes[index.fullSymbol]!.changePercent)}）',
      ];
      buffer.writeln(parts.isEmpty ? '（指数行情暂缺）' : parts.join('；'));
    }
    buffer.writeln();

    buffer.writeln('【AI 模拟盘账户】');
    buffer.writeln(
      '初始资金 ${account.initialCash.toStringAsFixed(2)} 元｜'
      '可用现金 ${account.cash.toStringAsFixed(2)} 元｜'
      '持仓市值 ${positionValue.toStringAsFixed(2)} 元｜'
      '总资产 ${totalAsset.toStringAsFixed(2)} 元｜'
      '总收益率 ${_signedPct(totalReturnPct)}',
    );
    buffer.writeln(
      '风控约束（系统强制执行）：最多持有 ${AiSimEngine.maxPositions} 只；'
      '单只股票市值（买入后）不超过总资产的 '
      '${(AiSimEngine.maxSinglePositionWeight * 100).round()}%；'
      '买入数量为 100 股整数倍；T+1（当日买入不可卖）；'
      '佣金万2.5（最低5元）、卖出另收印花税万5。',
    );
    buffer.writeln();

    buffer.writeln('【当前持仓】');
    if (positions.isEmpty) {
      buffer.writeln('当前空仓。');
    } else {
      for (var i = 0; i < positions.length; i++) {
        final position = positions[i];
        final quote = quotes[position.fullSymbol];
        final hasQuote = quote != null &&
            quote.currentPrice.isFinite &&
            quote.currentPrice > 0;
        final price = hasQuote ? quote.currentPrice : position.avgCost;
        final pnlPct = position.avgCost > 0
            ? (price / position.avgCost - 1) * 100
            : 0.0;
        final changeText = hasQuote
            ? '（今日 ${_signedPct(quote.changePercent)}）'
            : '（暂无行情）';
        buffer.writeln(
          '${i + 1}. ${position.name}(${position.fullSymbol}) 持有 '
          '${position.quantity} 股（可卖 ${position.sellableQty} 股），'
          '成本 ${position.avgCost.toStringAsFixed(2)} 元，'
          '现价 ${price.toStringAsFixed(2)} 元$changeText，'
          '浮动盈亏 ${_signedPct(pnlPct)}',
        );
      }
    }
    buffer.writeln();

    buffer.writeln('【候选股票池】（可从中选择，也可选择其他真实有效的 A 股代码）');
    var candidateCount = 0;
    for (final candidate in aiSimCandidatePool) {
      final quote = quotes[candidate.fullSymbol];
      if (quote == null ||
          !quote.currentPrice.isFinite ||
          quote.currentPrice <= 0) {
        continue;
      }
      candidateCount++;
      final parts = <String>[
        '现价 ${_fmtPrice(quote.currentPrice)} 元',
        '今日 ${_signedPct(quote.changePercent)}',
      ];
      if (quote.turnoverRate != null && quote.turnoverRate!.isFinite) {
        parts.add('换手 ${quote.turnoverRate!.toStringAsFixed(2)}%');
      }
      if (quote.volumeRatio != null && quote.volumeRatio!.isFinite) {
        parts.add('量比 ${quote.volumeRatio!.toStringAsFixed(2)}');
      }
      final stat = dailyStats[candidate.fullSymbol];
      if (stat != null) {
        if (stat.chg5dPct != null) {
          parts.add('5日 ${_signedPct(stat.chg5dPct!)}');
        }
        if (stat.chg20dPct != null) {
          parts.add('20日 ${_signedPct(stat.chg20dPct!)}');
        }
        if (stat.ma20.isFinite && stat.ma20 > 0) {
          final deviation = (quote.currentPrice / stat.ma20 - 1) * 100;
          parts.add('相对MA20 ${_signedPct(deviation)}');
        }
      }
      buffer.writeln(
        '- ${quote.fullSymbol} ${_quoteName(quote, candidate.name)}：'
        '${parts.join('，')}',
      );
    }
    if (candidateCount == 0) {
      buffer.writeln('（行情暂缺）');
    }
    buffer.writeln();

    buffer.writeln('【输出要求】');
    buffer.writeln(
      '现在是交易时段，请判断是否需要调仓。只输出一个 JSON 对象'
      '（可以放在 ```json 代码块中），代码块之外不要输出任何内容：',
    );
    buffer.writeln('{');
    buffer.writeln('  "analysis": "不超过60字的盘面判断与操作思路",');
    buffer.writeln('  "actions": [');
    buffer.writeln(
      '    {"side": "buy", "symbol": "sh600036", "quantity": 100, '
      '"reason": "不超过30字的理由"}',
    );
    buffer.writeln('  ]');
    buffer.writeln('}');
    buffer.writeln('规则：');
    buffer.writeln('- 不需要操作时 actions 写 []；');
    buffer.writeln(
      '- 每次最多 ${AiSimEngine.maxActionsPerCycle} 条操作；side 只能是 buy 或 sell；',
    );
    buffer.writeln(
      '- 买入 quantity 必须是 100 的整数倍；卖出 quantity 不超过该持仓的'
      '「可卖」数量（清仓就填全部可卖数量）；',
    );
    buffer.writeln('- 不要对同一只股票重复操作；不要输出 JSON 以外的内容。');
    return buffer.toString();
  }

  static String _quoteName(StockQuote quote, String fallback) {
    final name = quote.name.trim();
    return name.isEmpty ? fallback : name;
  }

  static String _fmtPrice(double value) => value.toStringAsFixed(2);

  static String _signedPct(double value) {
    final safe = value.isFinite ? value : 0.0;
    return '${safe >= 0 ? '+' : ''}${safe.toStringAsFixed(2)}%';
  }

  static String _formatDateTime(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '${date.year}-$month-$day $hour:$minute';
  }

  static String _weekdayName(DateTime date) {
    const names = <String>['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final index = date.weekday - 1;
    return (index >= 0 && index < names.length) ? names[index] : '';
  }
}
