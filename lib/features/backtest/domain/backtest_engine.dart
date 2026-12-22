import 'dart:convert';
import 'dart:math' as math;

import '../../portfolio/domain/kline_bar.dart';
import 'backtest_strategy.dart';

/// One executed order produced by the engine.
class TradeRecord {
  const TradeRecord({
    required this.date,
    required this.isBuy,
    required this.price,
    required this.shares,
    required this.fee,
    this.pnl,
  });

  final DateTime date;
  final bool isBuy;
  final double price;
  final int shares;
  final double fee;

  /// Realized P&L for sells (including both sides' fees), `null` for buys.
  final double? pnl;

  Map<String, Object?> toJson() => <String, Object?>{
    'date': date.millisecondsSinceEpoch,
    'side': isBuy ? 'buy' : 'sell',
    'price': price,
    'shares': shares,
    'fee': fee,
    if (pnl != null) 'pnl': pnl,
  };

  static TradeRecord? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final date = dateFrom(raw['date']);
    final price = doubleOf(raw['price']);
    final shares = intOf(raw['shares']);
    if (date == null || price == null || shares == null) {
      return null;
    }
    final side = raw['side'] is String ? (raw['side'] as String) : '';
    return TradeRecord(
      date: date,
      isBuy: side != 'sell',
      price: price,
      shares: shares,
      fee: doubleOf(raw['fee']) ?? 0,
      pnl: doubleOf(raw['pnl']),
    );
  }
}

/// One point of a daily equity/benchmark curve.
class EquityPoint {
  const EquityPoint({required this.date, required this.value});

  final DateTime date;
  final double value;

  /// Compact `[dateMs, value]` pair (matching [fromJson]).
  List<Object?> toJson() => <Object?>[date.millisecondsSinceEpoch, value];

  static EquityPoint? fromJson(Object? raw) {
    if (raw is! List || raw.length < 2) {
      return null;
    }
    final date = dateFrom(raw[0]);
    final value = doubleOf(raw[1]);
    if (date == null || value == null) {
      return null;
    }
    return EquityPoint(date: date, value: value);
  }
}

/// Aggregated performance statistics, all percentages in "12.5 = 12.5%".
class BacktestMetrics {
  const BacktestMetrics({
    required this.totalReturnPct,
    required this.annualizedReturnPct,
    required this.maxDrawdownPct,
    required this.tradeCount,
    required this.winRatePct,
    required this.avgHoldDays,
    required this.finalEquity,
    required this.buyHoldReturnPct,
    required this.excessVsBuyHoldPct,
  });

  final double totalReturnPct;
  final double annualizedReturnPct;
  final double maxDrawdownPct;
  final int tradeCount;
  final double winRatePct;
  final double avgHoldDays;
  final double finalEquity;
  final double buyHoldReturnPct;
  final double excessVsBuyHoldPct;

  Map<String, Object?> toJson() => <String, Object?>{
    'totalReturnPct': totalReturnPct,
    'annualizedReturnPct': annualizedReturnPct,
    'maxDrawdownPct': maxDrawdownPct,
    'tradeCount': tradeCount,
    'winRatePct': winRatePct,
    'avgHoldDays': avgHoldDays,
    'finalEquity': finalEquity,
    'buyHoldReturnPct': buyHoldReturnPct,
    'excessVsBuyHoldPct': excessVsBuyHoldPct,
  };

  static BacktestMetrics fromJson(Object? raw) {
    final map = raw is Map ? raw : const <Object?, Object?>{};
    return BacktestMetrics(
      totalReturnPct: doubleOf(map['totalReturnPct']) ?? 0,
      annualizedReturnPct: doubleOf(map['annualizedReturnPct']) ?? 0,
      maxDrawdownPct: doubleOf(map['maxDrawdownPct']) ?? 0,
      tradeCount: intOf(map['tradeCount']) ?? 0,
      winRatePct: doubleOf(map['winRatePct']) ?? 0,
      avgHoldDays: doubleOf(map['avgHoldDays']) ?? 0,
      finalEquity: doubleOf(map['finalEquity']) ?? 0,
      buyHoldReturnPct: doubleOf(map['buyHoldReturnPct']) ?? 0,
      excessVsBuyHoldPct: doubleOf(map['excessVsBuyHoldPct']) ?? 0,
    );
  }
}

/// Result of one engine run, fully serializable for the history database.
class BacktestResult {
  const BacktestResult._({
    required this.success,
    this.error,
    this.strategy,
    this.equity = const <EquityPoint>[],
    this.buyHold = const <EquityPoint>[],
    this.trades = const <TradeRecord>[],
    this.metrics,
    this.initialCash = 100000,
  });

  factory BacktestResult.failed(String reason) =>
      BacktestResult._(success: false, error: reason);

  final bool success;
  final String? error;
  final BacktestStrategy? strategy;

  /// Daily strategy equity (cash + market value at close).
  final List<EquityPoint> equity;

  /// Daily buy-and-hold equity over the same window.
  final List<EquityPoint> buyHold;

  final List<TradeRecord> trades;
  final BacktestMetrics? metrics;
  final double initialCash;

  Map<String, Object?> toJson() => <String, Object?>{
    'success': success,
    if (error != null) 'error': error,
    if (strategy != null) 'strategy': strategy!.toJson(),
    'initialCash': initialCash,
    'equity': <Object?>[for (final p in equity) p.toJson()],
    'buyHold': <Object?>[for (final p in buyHold) p.toJson()],
    'trades': <Object?>[for (final t in trades) t.toJson()],
    if (metrics != null) 'metrics': metrics!.toJson(),
  };

  static BacktestResult fromJson(Object? raw) {
    if (raw is! Map) {
      return BacktestResult.failed('数据损坏');
    }
    final success = raw['success'] == true;
    final strategy = BacktestStrategy.parse(raw['strategy']);
    final equity = pointsOf(raw['equity']);
    final buyHold = pointsOf(raw['buyHold']);
    final trades = <TradeRecord>[];
    if (raw['trades'] is List) {
      for (final item in raw['trades'] as List) {
        final trade = TradeRecord.fromJson(item);
        if (trade != null) {
          trades.add(trade);
        }
      }
    }
    final metrics = raw['metrics'] is Map
        ? BacktestMetrics.fromJson(raw['metrics'])
        : null;
    return BacktestResult._(
      success: success,
      error: success ? null : (raw['error'] as String? ?? '回测失败'),
      strategy: strategy,
      equity: equity,
      buyHold: buyHold,
      trades: trades,
      metrics: metrics,
      initialCash: doubleOf(raw['initialCash']) ?? 100000,
    );
  }
}

/// A stored run: the engine result plus the benchmark (沪深300) curve captured
/// at the same time, so history entries can be re-rendered offline.
class BacktestRunData {
  const BacktestRunData({required this.result, required this.benchmark});

  final BacktestResult result;
  final List<EquityPoint> benchmark;

  static String encode(BacktestResult result, List<EquityPoint> benchmark) {
    return jsonEncode(<String, Object?>{
      'result': result.toJson(),
      'benchmark': <Object?>[for (final p in benchmark) p.toJson()],
    });
  }

  static BacktestRunData? decode(String json) {
    try {
      final decoded = jsonDecode(json);
      if (decoded is! Map) {
        return null;
      }
      final result = BacktestResult.fromJson(decoded['result']);
      return BacktestRunData(
        result: result,
        benchmark: pointsOf(decoded['benchmark']),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Daily-bar backtest engine: signals are evaluated on closes and filled at
/// the same close; each buy goes all-in and each sell liquidates completely.
///
/// Fees match A-share reality: commission 万2.5 (min ¥5) on both sides plus
/// stamp duty 万5 on sells. Never throws.
class BacktestEngine {
  const BacktestEngine._();

  static const double defaultCommissionRate = 0.00025;
  static const double defaultMinCommission = 5.0;
  static const double defaultStampTaxRate = 0.0005;

  static BacktestResult run({
    required List<KlineBar> bars,
    required BacktestStrategy strategy,
    double initialCash = 100000,
    double commissionRate = defaultCommissionRate,
    double minCommission = defaultMinCommission,
    double stampTaxRate = defaultStampTaxRate,
  }) {
    if (bars.length < 40) {
      return BacktestResult.failed('K 线数据不足(至少需要 40 根)');
    }
    final warmup = strategy.warmup;
    if (bars.length <= warmup + 2) {
      return BacktestResult.failed('K 线数据不足以回测该策略');
    }

    final closes = <double>[for (final bar in bars) bar.close];
    final highs = <double>[for (final bar in bars) bar.high];
    final lows = <double>[for (final bar in bars) bar.low];

    final mas = <int, List<double?>>{};
    List<double?> maOf(int period) => mas.putIfAbsent(period, () {
      final out = List<double?>.filled(closes.length, null);
      for (var i = period - 1; i < closes.length; i++) {
        out[i] = simpleMovingAverage(closes, period, i);
      }
      return out;
    });

    final rsis = <int, List<double?>>{};
    List<double?> rsiOf(int period) => rsis.putIfAbsent(period, () {
      return _rsiSeries(closes, period);
    });

    final macd = _MacdSeries.compute(closes);

    final equity = <EquityPoint>[
      EquityPoint(date: bars[warmup - 1].date, value: initialCash),
    ];
    final trades = <TradeRecord>[];
    var cash = initialCash;
    var shares = 0;
    var costPerShare = 0.0;
    final buyDates = <DateTime>[];
    final sellHoldDays = <double>[];

    for (var i = warmup; i < bars.length; i++) {
      final close = closes[i];
      if (shares == 0) {
        if (_allBuyHold(strategy, i, maOf, rsiOf, macd, highs, lows)) {
          var target = (cash / (close * (1 + commissionRate))).floor();
          target = target ~/ 100 * 100;
          while (target >= 100) {
            final amount = target * close;
            final fee = math.max(amount * commissionRate, minCommission);
            if (amount + fee <= cash + 1e-6) {
              break;
            }
            target -= 100;
          }
          if (target >= 100) {
            final amount = target * close;
            final fee = math.max(amount * commissionRate, minCommission);
            cash -= amount + fee;
            shares = target;
            costPerShare = (amount + fee) / target;
            buyDates.add(bars[i].date);
            trades.add(
              TradeRecord(
                date: bars[i].date,
                isBuy: true,
                price: close,
                shares: target,
                fee: fee,
              ),
            );
          }
        }
      } else {
        if (_allSellHold(strategy, i, maOf, rsiOf, macd, highs, lows)) {
          final amount = shares * close;
          final fee = math.max(amount * commissionRate, minCommission) +
              amount * stampTaxRate;
          final pnl = (close - costPerShare) * shares - fee;
          cash += amount - fee;
          trades.add(
            TradeRecord(
              date: bars[i].date,
              isBuy: false,
              price: close,
              shares: shares,
              fee: fee,
              pnl: pnl,
            ),
          );
          final buyDate = buyDates.isNotEmpty
              ? buyDates.removeAt(0)
              : bars[warmup].date;
          sellHoldDays.add(bars[i].date.difference(buyDate).inDays.toDouble());
          shares = 0;
          costPerShare = 0;
        }
      }
      equity.add(
        EquityPoint(date: bars[i].date, value: cash + shares * close),
      );
    }

    // Buy-and-hold baseline: all-in at the first simulated close, liquidated
    // at the last close (same fee model).
    final firstClose = closes[warmup];
    final bhCash = initialCash;
    var bhTarget = (bhCash / (firstClose * (1 + commissionRate))).floor();
    bhTarget = bhTarget ~/ 100 * 100;
    final bhAmount = bhTarget * firstClose;
    final bhFee = math.max(bhAmount * commissionRate, minCommission);
    final bhShares = bhAmount + bhFee <= bhCash ? bhTarget : 0;
    final buyHold = <EquityPoint>[];
    for (var i = warmup; i < bars.length; i++) {
      buyHold.add(
        EquityPoint(
          date: bars[i].date,
          value: bhCash - bhAmount - bhFee + bhShares * closes[i],
        ),
      );
    }
    final bhSellAmount = bhShares * closes.last;
    final bhSellFee = math.max(bhSellAmount * commissionRate, minCommission) +
        bhSellAmount * stampTaxRate;
    final bhFinal = bhShares == 0
        ? bhCash
        : bhCash - bhAmount - bhFee + bhSellAmount - bhSellFee;
    final buyHoldReturnPct = (bhFinal / initialCash - 1) * 100;

    final finalEquity = cash + shares * closes.last;
    final totalReturnPct = (finalEquity / initialCash - 1) * 100;
    final tradingDays = bars.length - warmup;
    final annualizedReturnPct = totalReturnPct > -100
        ? (math.pow(
                  1 + totalReturnPct / 100,
                  252 / math.max(1, tradingDays),
                ) -
                1)
                .toDouble() *
              100
        : -100.0;

    var peak = equity.first.value;
    var maxDrawdownPct = 0.0;
    for (final point in equity) {
      if (point.value > peak) {
        peak = point.value;
      }
      final drawdown = (point.value - peak) / peak * 100;
      if (drawdown < maxDrawdownPct) {
        maxDrawdownPct = drawdown;
      }
    }

    final sellTrades = <TradeRecord>[
      for (final trade in trades) if (!trade.isBuy) trade,
    ];
    final winCount = sellTrades
        .where((trade) => (trade.pnl ?? 0) > 0)
        .length;
    final winRatePct = sellTrades.isEmpty
        ? 0.0
        : winCount / sellTrades.length * 100;
    final avgHoldDays = sellHoldDays.isEmpty
        ? 0.0
        : sellHoldDays.reduce((a, b) => a + b) / sellHoldDays.length;

    return BacktestResult._(
      success: true,
      strategy: strategy,
      equity: equity,
      buyHold: buyHold,
      trades: trades,
      initialCash: initialCash,
      metrics: BacktestMetrics(
        totalReturnPct: totalReturnPct,
        annualizedReturnPct: annualizedReturnPct,
        maxDrawdownPct: maxDrawdownPct,
        tradeCount: trades.length,
        winRatePct: winRatePct,
        avgHoldDays: avgHoldDays,
        finalEquity: finalEquity,
        buyHoldReturnPct: buyHoldReturnPct,
        excessVsBuyHoldPct: totalReturnPct - buyHoldReturnPct,
      ),
    );
  }

  static bool _allBuyHold(
    BacktestStrategy strategy,
    int index,
    List<double?> Function(int) maOf,
    List<double?> Function(int) rsiOf,
    _MacdSeries macd,
    List<double> highs,
    List<double> lows,
  ) {
    if (strategy.buyRules.isEmpty) {
      return false;
    }
    for (final rule in strategy.buyRules) {
      if (!_holds(rule, index, maOf, rsiOf, macd, highs, lows)) {
        return false;
      }
    }
    return true;
  }

  static bool _allSellHold(
    BacktestStrategy strategy,
    int index,
    List<double?> Function(int) maOf,
    List<double?> Function(int) rsiOf,
    _MacdSeries macd,
    List<double> highs,
    List<double> lows,
  ) {
    if (strategy.sellRules.isEmpty) {
      return false;
    }
    for (final rule in strategy.sellRules) {
      if (!_holds(rule, index, maOf, rsiOf, macd, highs, lows)) {
        return false;
      }
    }
    return true;
  }

  static bool _holds(
    StrategyRule rule,
    int index,
    List<double?> Function(int) maOf,
    List<double?> Function(int) rsiOf,
    _MacdSeries macd,
    List<double> highs,
    List<double> lows,
  ) {
    switch (rule.kind) {
      case RuleKind.maCross:
        final fast = maOf(rule.fast!);
        final slow = maOf(rule.slow!);
        final fastNow = fast[index];
        final slowNow = slow[index];
        final fastPrev = index > 0 ? fast[index - 1] : null;
        final slowPrev = index > 0 ? slow[index - 1] : null;
        if (fastNow == null ||
            slowNow == null ||
            fastPrev == null ||
            slowPrev == null) {
          return false;
        }
        if (rule.isUp) {
          return fastPrev <= slowPrev && fastNow > slowNow;
        }
        return fastPrev >= slowPrev && fastNow < slowNow;
      case RuleKind.priceMa:
        final ma = maOf(rule.period!);
        final close = _closeAt(macd.closes, index);
        final value = ma[index];
        if (value == null || close == null) {
          return false;
        }
        return rule.isUp ? close > value : close < value;
      case RuleKind.rsi:
        final rsi = rsiOf(rule.period!);
        final value = rsi[index];
        if (value == null) {
          return false;
        }
        return rule.isUp ? value > rule.threshold! : value < rule.threshold!;
      case RuleKind.macd:
        final difNow = macd.dif[index];
        final deaNow = macd.dea[index];
        final difPrev = index > 0 ? macd.dif[index - 1] : null;
        final deaPrev = index > 0 ? macd.dea[index - 1] : null;
        if (difNow == null ||
            deaNow == null ||
            difPrev == null ||
            deaPrev == null) {
          return false;
        }
        if (rule.isUp) {
          return difPrev <= deaPrev && difNow > deaNow;
        }
        return difPrev >= deaPrev && difNow < deaNow;
      case RuleKind.breakout:
        final period = rule.period!;
        if (index - period < 0) {
          return false;
        }
        final close = _closeAt(macd.closes, index);
        if (close == null) {
          return false;
        }
        if (rule.isUp) {
          var maxHigh = double.negativeInfinity;
          for (var i = index - period; i < index; i++) {
            maxHigh = math.max(maxHigh, highs[i]);
          }
          return close > maxHigh;
        }
        var minLow = double.infinity;
        for (var i = index - period; i < index; i++) {
          minLow = math.min(minLow, lows[i]);
        }
        return close < minLow;
    }
  }

  /// Wilder-smoothed RSI series; `null` until the first computable index.
  static List<double?> _rsiSeries(List<double> closes, int period) {
    final out = List<double?>.filled(closes.length, null);
    if (closes.length <= period || period <= 0) {
      return out;
    }
    var gainSum = 0.0;
    var lossSum = 0.0;
    for (var i = 1; i <= period; i++) {
      final change = closes[i] - closes[i - 1];
      if (change >= 0) {
        gainSum += change;
      } else {
        lossSum -= change;
      }
    }
    var avgGain = gainSum / period;
    var avgLoss = lossSum / period;
    out[period] = _rsi(avgGain, avgLoss);
    for (var i = period + 1; i < closes.length; i++) {
      final change = closes[i] - closes[i - 1];
      final gain = change > 0 ? change : 0.0;
      final loss = change < 0 ? -change : 0.0;
      avgGain = (avgGain * (period - 1) + gain) / period;
      avgLoss = (avgLoss * (period - 1) + loss) / period;
      out[i] = _rsi(avgGain, avgLoss);
    }
    return out;
  }

  static double? _rsi(double avgGain, double avgLoss) {
    if (avgLoss <= 1e-12) {
      return avgGain <= 1e-12 ? 50.0 : 100.0;
    }
    final rs = avgGain / avgLoss;
    return 100 - 100 / (1 + rs);
  }

  static double? _closeAt(List<double> closes, int index) =>
      index >= 0 && index < closes.length ? closes[index] : null;
}

/// Decodes a list of `[dateMs, value]` pairs into [EquityPoint]s.
List<EquityPoint> pointsOf(Object? raw) {
  final points = <EquityPoint>[];
  if (raw is! List) {
    return points;
  }
  for (final item in raw) {
    final point = EquityPoint.fromJson(item);
    if (point != null) {
      points.add(point);
    }
  }
  return points;
}

DateTime? dateFrom(Object? raw) {
  int? ms;
  if (raw is num) {
    ms = raw.toInt();
  } else if (raw is String) {
    ms = int.tryParse(raw.trim());
  }
  if (ms == null || ms <= 0) {
    return null;
  }
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

double? doubleOf(Object? raw) {
  double? value;
  if (raw is num) {
    value = raw.toDouble();
  } else if (raw is String) {
    value = double.tryParse(raw.trim());
  }
  if (value == null || !value.isFinite) {
    return null;
  }
  return value;
}

int? intOf(Object? raw) => doubleOf(raw)?.round();

/// MACD indicator series (12/26/9): DIF, DEA and the closes used by other
/// rules.
class _MacdSeries {
  const _MacdSeries({required this.closes, required this.dif, required this.dea});

  final List<double> closes;
  final List<double?> dif;
  final List<double?> dea;

  static _MacdSeries compute(List<double> closes) {
    final ema12 = _emaSeries(closes, 12);
    final ema26 = _emaSeries(closes, 26);
    final dif = List<double?>.filled(closes.length, null);
    for (var i = 0; i < closes.length; i++) {
      final fast = ema12[i];
      final slow = ema26[i];
      if (fast != null && slow != null) {
        dif[i] = fast - slow;
      }
    }
    final dea = _emaOfNullable(dif, 9);
    return _MacdSeries(closes: closes, dif: dif, dea: dea);
  }

  static List<double?> _emaSeries(List<double> values, int period) {
    final out = List<double?>.filled(values.length, null);
    if (values.length < period || period <= 0) {
      return out;
    }
    var sum = 0.0;
    for (var i = 0; i < period; i++) {
      sum += values[i];
    }
    final alpha = 2 / (period + 1);
    out[period - 1] = sum / period;
    var ema = sum / period;
    for (var i = period; i < values.length; i++) {
      ema = values[i] * alpha + ema * (1 - alpha);
      out[i] = ema;
    }
    return out;
  }

  /// EMA over a series that starts with `null` warmup entries; the first
  /// non-null value seeds the average.
  static List<double?> _emaOfNullable(List<double?> values, int period) {
    final out = List<double?>.filled(values.length, null);
    final start = values.indexWhere((value) => value != null);
    if (start < 0) {
      return out;
    }
    var ema = values[start]!;
    out[start] = ema;
    final alpha = 2 / (period + 1);
    for (var i = start + 1; i < values.length; i++) {
      final value = values[i];
      if (value == null) {
        continue;
      }
      ema = value * alpha + ema * (1 - alpha);
      out[i] = ema;
    }
    return out;
  }
}
