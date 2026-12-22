import 'dart:math' as math;

import '../../../core/utils/symbol_resolver.dart';
import '../../ai_advisor/data/openai_compatible_client.dart';
import '../../portfolio/domain/kline_bar.dart';
import '../../portfolio/domain/quote.dart';
import 'sim_engine.dart';

/// Pure decision parsing, validation and execution logic for the AI-managed
/// paper-trading account (AI 自主模拟盘).
///
/// The LLM only *proposes* actions; this class is the deterministic broker.
/// It enforces A-share rules (100-share board lots, T+1), the same fee model
/// as [SimEngine] and risk limits (max positions, max single-stock weight,
/// no ST / limit-up buys, no limit-down sells) so a hallucinating model can
/// never overspend, short, or over-concentrate the virtual account.
class AiSimEngine {
  const AiSimEngine._();

  /// Virtual starting capital: ¥100,000.
  static const double initialCash = 100000.0;

  /// Maximum number of different stocks held at the same time.
  static const int maxPositions = 5;

  /// Maximum weight of a single stock relative to total assets after a buy.
  static const double maxSinglePositionWeight = 0.4;

  /// Maximum number of executed actions per AI cycle.
  static const int maxActionsPerCycle = 3;

  /// A-share board lot: buys must be multiples of 100 shares.
  static const int lotSize = 100;

  /// Minimum gap between two accepted AI decisions (guards a manual
  /// "run now" racing the background polling cycle).
  static const Duration minDecisionGap = Duration(seconds: 45);

  static final RegExp _dottedSymbol = RegExp(
    r'^(\d{6})\.(SH|SS|SZ|BJ)$',
  );
  static final RegExp _prefixedDottedSymbol = RegExp(
    r'^(SH|SZ|BJ)\.?(\d{6})$',
  );
  static final RegExp _intPattern = RegExp(r'-?\d+');

  // -------------------------------------------------------------------------
  // Decision parsing
  // -------------------------------------------------------------------------

  /// Tolerantly parses the LLM output into an [AiSimDecision].
  ///
  /// Handles `<think>` blocks, ```json fences, prose around the JSON and
  /// common field aliases (`actions` / `trades` / `orders`). Returns `null`
  /// when no JSON object can be decoded; never throws.
  static AiSimDecision? parseDecision(String content) {
    final map = OpenAiCompatibleClient.extractJsonObject(content);
    if (map == null) {
      return null;
    }
    final analysis = _truncate(
      _asString(
        map['analysis'] ??
            map['summary'] ??
            map['comment'] ??
            map['marketView'] ??
            map['market_view'],
      ),
      300,
    );
    final rawActions =
        map['actions'] ?? map['trades'] ?? map['orders'] ?? map['operations'];
    final actions = <AiSimAction>[];
    if (rawActions is List) {
      for (final item in rawActions) {
        if (item is! Map) {
          continue;
        }
        final side = _parseSide(
          _asString(
            item['side'] ??
                item['action'] ??
                item['direction'] ??
                item['type'] ??
                item['operation'],
          ),
        );
        if (side == null) {
          continue; // hold / 观望 / unknown
        }
        final fullSymbol = normalizeSymbol(
          item['symbol'] ??
              item['code'] ??
              item['fullSymbol'] ??
              item['full_symbol'],
        );
        if (fullSymbol == null) {
          continue;
        }
        final reason = _truncate(
          _asString(
            item['reason'] ?? item['rationale'] ?? item['note'] ?? item['comment'],
          ),
          200,
        );
        final rawQuantity =
            item['quantity'] ?? item['qty'] ?? item['shares'] ?? item['volume'];
        final sellAll = !side && _looksLikeSellAll(rawQuantity);
        final quantity = _parseInt(rawQuantity);
        if (side && (quantity == null || quantity <= 0)) {
          // A buy needs a positive share count; otherwise skip it.
          continue;
        }
        actions.add(
          AiSimAction(
            isBuy: side,
            fullSymbol: fullSymbol,
            quantity: quantity,
            sellAll: sellAll || (!side && quantity == null),
            reason: reason,
          ),
        );
      }
    }
    return AiSimDecision(analysis: analysis, actions: actions);
  }

  /// Normalizes an LLM-produced symbol (`600036`, `sh600036`, `600036.SH`,
  /// `SH.600036`, ...) into a lowercase market-prefixed symbol.
  static String? normalizeSymbol(Object? raw) {
    if (raw == null) {
      return null;
    }
    final text = raw.toString().trim().toUpperCase();
    if (text.isEmpty) {
      return null;
    }
    final dotted = _dottedSymbol.firstMatch(text);
    if (dotted != null) {
      return SymbolResolver.resolveFullSymbol(dotted.group(1)!);
    }
    final prefixed = _prefixedDottedSymbol.firstMatch(text);
    if (prefixed != null) {
      return SymbolResolver.resolveFullSymbol(
        '${prefixed.group(1)!.toLowerCase()}${prefixed.group(2)!}',
      );
    }
    return SymbolResolver.resolveFullSymbol(text);
  }

  static bool? _parseSide(String raw) {
    final text = raw.trim().toLowerCase();
    if (text.isEmpty) {
      return null;
    }
    if (text.contains('买') ||
        text.contains('加仓') ||
        text.contains('建仓') ||
        text == 'buy' ||
        text.startsWith('buy') ||
        text == 'add') {
      return true;
    }
    if (text.contains('卖') ||
        text.contains('减仓') ||
        text.contains('清仓') ||
        text.contains('止盈') ||
        text.contains('止损') ||
        text == 'sell' ||
        text.startsWith('sell') ||
        text == 'close' ||
        text == 'reduce') {
      return false;
    }
    return null;
  }

  static bool _looksLikeSellAll(Object? raw) {
    if (raw is! String) {
      return false;
    }
    final text = raw.trim();
    if (text.isEmpty || RegExp(r'\d').hasMatch(text)) {
      return false;
    }
    return text.toLowerCase().contains('all') ||
        text.contains('全部') ||
        text.contains('清仓') ||
        text.contains('全卖');
  }

  static int? _parseInt(Object? raw) {
    if (raw is num) {
      return raw.isFinite ? raw.toInt() : null;
    }
    if (raw is String) {
      final match = _intPattern.firstMatch(raw.trim());
      if (match != null) {
        return int.tryParse(match.group(0)!);
      }
    }
    return null;
  }

  static String _asString(Object? raw) {
    if (raw is String) {
      return raw.trim();
    }
    if (raw is num || raw is bool) {
      return raw.toString();
    }
    return '';
  }

  static String _truncate(String value, int maxLength) {
    if (value.length <= maxLength) {
      return value;
    }
    return '${value.substring(0, maxLength)}…';
  }

  // -------------------------------------------------------------------------
  // Daily context
  // -------------------------------------------------------------------------

  /// Builds a compact daily-bars summary (5-day / 20-day change and MA20)
  /// from chronological daily bars, or `null` when the bars are unusable.
  static AiSimDailyStat? dailyStatFromBars(List<KlineBar> bars) {
    if (bars.isEmpty) {
      return null;
    }
    final closes = <double>[
      for (final bar in bars)
        if (bar.close.isFinite && bar.close > 0) bar.close,
    ];
    if (closes.isEmpty) {
      return null;
    }
    final last = closes.last;
    double? chg5d;
    if (closes.length >= 6) {
      final base = closes[closes.length - 6];
      if (base > 0) {
        chg5d = (last / base - 1) * 100;
      }
    }
    double? chg20d;
    if (closes.length >= 21) {
      final base = closes[closes.length - 21];
      if (base > 0) {
        chg20d = (last / base - 1) * 100;
      }
    } else if (closes.length >= 2 && closes.first > 0) {
      chg20d = (last / closes.first - 1) * 100;
    }
    final window = closes.length > 20
        ? closes.sublist(closes.length - 20)
        : closes;
    final ma20 = window.reduce((a, b) => a + b) / window.length;
    return AiSimDailyStat(chg5dPct: chg5d, chg20dPct: chg20d, ma20: ma20);
  }

  // -------------------------------------------------------------------------
  // Execution
  // -------------------------------------------------------------------------

  /// Total account value: cash + market value of [positions].
  ///
  /// Falls back to the position's average cost when no live quote is
  /// available so the number never silently collapses.
  static double computeTotalAsset({
    required double cash,
    required List<SimPosition> positions,
    required Map<String, StockQuote> quotes,
  }) {
    var total = cash;
    for (final position in positions) {
      final quote = quotes[position.fullSymbol];
      final price = (quote != null &&
              quote.currentPrice.isFinite &&
              quote.currentPrice > 0)
          ? quote.currentPrice
          : position.avgCost;
      if (price.isFinite && price > 0) {
        total += price * position.quantity;
      }
    }
    return total;
  }

  /// Applies [decision]'s actions to the virtual account deterministically.
  ///
  /// Pure: no I/O. The caller persists [AiSimExecutionResult.steps] in order
  /// and [AiSimExecutionResult.positionsAfter] / [cashAfter].
  static AiSimExecutionResult executeDecision({
    required double cash,
    required List<SimPosition> positions,
    required Map<String, StockQuote> quotes,
    required AiSimDecision decision,
    required DateTime now,
  }) {
    final today = SimEngine.formatDate(now);
    final working = SimEngine.refreshSellable(positions, today).toList();
    var currentCash = cash;
    final steps = <AiSimExecutionStep>[];
    final skipped = <String>[];
    var executed = 0;

    for (final action in decision.actions) {
      if (executed >= maxActionsPerCycle) {
        skipped.add('超过单轮最大操作数 $maxActionsPerCycle');
        break;
      }
      final quote = quotes[action.fullSymbol];
      if (quote == null ||
          !quote.currentPrice.isFinite ||
          quote.currentPrice <= 0) {
        skipped.add('${action.fullSymbol} 暂无有效行情');
        continue;
      }
      if (quote.volume != null && quote.volume! <= 0) {
        skipped.add('${quote.name} 无成交（可能停牌）');
        continue;
      }
      final price = quote.currentPrice;
      final existingIndex = working.indexWhere(
        (position) => position.fullSymbol == action.fullSymbol,
      );
      final existing = existingIndex >= 0 ? working[existingIndex] : null;

      if (action.isBuy) {
        if (_isStName(quote.name)) {
          skipped.add('${quote.name} 为 ST/退市风险股，禁止买入');
          continue;
        }
        if (existing == null && working.length >= maxPositions) {
          skipped.add('持仓数量已达上限 $maxPositions 只');
          continue;
        }
        if (_isLimitUp(quote)) {
          skipped.add('${quote.name} 涨停，无法买入');
          continue;
        }
        var quantity = ((action.quantity ?? 0) ~/ lotSize) * lotSize;
        if (quantity < lotSize) {
          skipped.add('买入数量不足 100 股');
          continue;
        }

        // Risk cap: single stock weight after the buy ≤ 40% of total assets.
        final totalAssetNow = computeTotalAsset(
          cash: currentCash,
          positions: working,
          quotes: quotes,
        );
        final existingValue = existing == null
            ? 0.0
            : existing.quantity * price;
        final maxPositionValue = totalAssetNow * maxSinglePositionWeight;
        final maxByWeight =
            ((maxPositionValue - existingValue) / price / lotSize).floor() *
                lotSize;
        if (maxByWeight < lotSize) {
          skipped.add('${quote.name} 单只仓位已达 40% 上限');
          continue;
        }
        if (quantity > maxByWeight) {
          quantity = maxByWeight;
        }

        // Cash cap: shrink in board lots until the order (incl. fee) fits.
        var result = SimEngine.tryBuy(
          cash: currentCash,
          price: price,
          quantity: quantity,
        );
        while (!result.isValid && quantity > lotSize) {
          quantity -= lotSize;
          result = SimEngine.tryBuy(
            cash: currentCash,
            price: price,
            quantity: quantity,
          );
        }
        if (!result.isValid) {
          skipped.add('${quote.name} 可用资金不足');
          continue;
        }

        final base = existing ??
            SimPosition(
              fullSymbol: action.fullSymbol,
              name: quote.name,
              quantity: 0,
              sellableQty: 0,
              avgCost: 0,
              lastBuyDate: today,
            );
        final newPosition = base.afterBuy(
          addedQty: quantity,
          amount: result.amount,
          fee: result.fee,
          today: today,
        );
        currentCash = result.cashAfter;
        if (existingIndex >= 0) {
          working[existingIndex] = newPosition;
        } else {
          working.add(newPosition);
        }
        steps.add(
          AiSimExecutionStep(
            isBuy: true,
            cashAfter: currentCash,
            position: newPosition,
            trade: AiSimTrade(
              fullSymbol: action.fullSymbol,
              name: quote.name,
              isBuy: true,
              price: price,
              quantity: quantity,
              amount: result.amount,
              fee: result.fee,
              reason: action.reason,
              tradedAt: now,
            ),
          ),
        );
        executed++;
      } else {
        if (existing == null) {
          skipped.add('未持有 ${action.fullSymbol}');
          continue;
        }
        if (existing.sellableQty <= 0) {
          skipped.add('${existing.name} 可卖数量为 0（T+1 当日买入不可卖）');
          continue;
        }
        if (_isLimitDown(quote)) {
          skipped.add('${existing.name} 跌停，无法卖出');
          continue;
        }
        var quantity = action.sellAll || action.quantity == null
            ? existing.sellableQty
            : math.min(action.quantity!, existing.sellableQty);
        if (quantity <= 0) {
          skipped.add('${existing.name} 卖出数量无效');
          continue;
        }
        if (quantity < existing.sellableQty && quantity % lotSize != 0) {
          // A-share sells must also be board lots, except closing an odd lot
          // entirely (which only happens when selling the full position).
          quantity = (quantity ~/ lotSize) * lotSize;
        }
        if (quantity <= 0) {
          skipped.add('${existing.name} 卖出数量不足 100 股');
          continue;
        }
        final result = SimEngine.trySell(
          price: price,
          quantity: quantity,
          sellableQty: existing.sellableQty,
        );
        if (!result.isValid) {
          skipped.add('${existing.name} ${result.failure ?? '卖出失败'}');
          continue;
        }
        final remaining = existing.afterSell(quantity);
        currentCash = currentCash + result.amount - result.fee;
        if (remaining == null) {
          working.removeAt(existingIndex);
        } else {
          working[existingIndex] = remaining;
        }
        steps.add(
          AiSimExecutionStep(
            isBuy: false,
            cashAfter: currentCash,
            position: remaining,
            trade: AiSimTrade(
              fullSymbol: existing.fullSymbol,
              name: existing.name,
              isBuy: false,
              price: price,
              quantity: quantity,
              amount: result.amount,
              fee: result.fee,
              reason: action.reason,
              tradedAt: now,
            ),
          ),
        );
        executed++;
      }
    }

    final totalAssetAfter = computeTotalAsset(
      cash: currentCash,
      positions: working,
      quotes: quotes,
    );
    return AiSimExecutionResult(
      steps: steps,
      skipped: skipped,
      cashAfter: currentCash,
      positionsAfter: working,
      totalAssetAfter: totalAssetAfter,
    );
  }

  static bool _isStName(String name) {
    final upper = name.toUpperCase();
    return upper.contains('ST') || name.contains('退');
  }

  static bool _isLimitUp(StockQuote quote) {
    final limitUp = quote.limitUpPrice;
    return limitUp != null &&
        limitUp > 0 &&
        quote.currentPrice >= limitUp - 0.001;
  }

  static bool _isLimitDown(StockQuote quote) {
    final limitDown = quote.limitDownPrice;
    return limitDown != null &&
        limitDown > 0 &&
        quote.currentPrice <= limitDown + 0.001;
  }
}

/// A parsed AI decision: a short market view plus the proposed actions.
class AiSimDecision {
  const AiSimDecision({required this.analysis, required this.actions});

  /// Short Chinese market view / plan from the model (may be empty).
  final String analysis;

  /// Proposed actions in the order the model emitted them.
  final List<AiSimAction> actions;
}

/// One proposed buy or sell action.
class AiSimAction {
  const AiSimAction({
    required this.isBuy,
    required this.fullSymbol,
    this.quantity,
    this.sellAll = false,
    this.reason = '',
  });

  final bool isBuy;

  /// Normalized market-prefixed symbol, e.g. `sh600036`.
  final String fullSymbol;

  /// Requested share count (may be `null` for a "sell everything" action).
  final int? quantity;

  /// Whether the model asked to sell the whole sellable position.
  final bool sellAll;

  /// Short reason shown in the trade log.
  final String reason;
}

/// Compact daily-bars context for one candidate stock.
class AiSimDailyStat {
  const AiSimDailyStat({
    this.chg5dPct,
    this.chg20dPct,
    required this.ma20,
  });

  final double? chg5dPct;
  final double? chg20dPct;
  final double ma20;
}

/// AI paper-trading account (singleton row in `ai_sim_account`).
class AiSimAccount {
  const AiSimAccount({
    required this.initialCash,
    required this.cash,
    required this.createdAt,
    this.lastDecisionAt,
    this.lastSummary,
    this.lastModel,
    this.lastError,
  });

  final double initialCash;
  final double cash;
  final DateTime createdAt;

  /// Time of the latest successful AI decision.
  final DateTime? lastDecisionAt;

  /// Latest AI market view / plan text.
  final String? lastSummary;

  /// Model name used for the latest decision.
  final String? lastModel;

  /// Latest failure description (cleared after the next successful decision).
  final String? lastError;
}

/// One executed AI paper trade.
class AiSimTrade {
  const AiSimTrade({
    this.id,
    required this.fullSymbol,
    required this.name,
    required this.isBuy,
    required this.price,
    required this.quantity,
    required this.amount,
    required this.fee,
    this.reason = '',
    required this.tradedAt,
  });

  final int? id;
  final String fullSymbol;
  final String name;
  final bool isBuy;
  final double price;
  final int quantity;
  final double amount;
  final double fee;

  /// AI's stated reason for the trade.
  final String reason;
  final DateTime tradedAt;
}

/// One point on the AI account's equity / P&L curve.
class AiSimEquityPoint {
  const AiSimEquityPoint({
    required this.recordedAt,
    required this.totalAsset,
    required this.cash,
    required this.positionValue,
  });

  final DateTime recordedAt;
  final double totalAsset;
  final double cash;
  final double positionValue;
}

/// One executable step produced by [AiSimEngine.executeDecision].
class AiSimExecutionStep {
  const AiSimExecutionStep({
    required this.isBuy,
    required this.trade,
    required this.cashAfter,
    required this.position,
  });

  final bool isBuy;
  final AiSimTrade trade;
  final double cashAfter;

  /// Position after the trade; `null` when a sell closed it entirely.
  final SimPosition? position;
}

/// Result of applying an AI decision to the virtual account.
class AiSimExecutionResult {
  const AiSimExecutionResult({
    required this.steps,
    required this.skipped,
    required this.cashAfter,
    required this.positionsAfter,
    required this.totalAssetAfter,
  });

  /// Executed trades in order; persist them sequentially.
  final List<AiSimExecutionStep> steps;

  /// Human-readable reasons for actions that were rejected or clamped.
  final List<String> skipped;

  final double cashAfter;
  final List<SimPosition> positionsAfter;
  final double totalAssetAfter;
}
