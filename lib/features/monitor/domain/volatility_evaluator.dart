import '../../portfolio/domain/holding.dart';
import '../../portfolio/domain/quote.dart';
import 'alert_event.dart';
import 'monitor_config.dart';

/// Evaluates the four volatility / risk rules for a single holding and
/// suppresses duplicate alerts through a tiered cooldown table.
///
/// Rules are evaluated in this order:
/// 1. Rapid surge/drop between the previous snapshot and the current quote
///    (skipped when no previous snapshot is supplied).
/// 2. Intraday cumulative move from `currentQuote.changePercent`.
/// 3. Cost-based take-profit / stop-loss.
/// 4. ETF IOPV premium warning.
///
/// Cooldown state is kept on the evaluator instance in a `Map<String, int>`
/// keyed by `tradingDate|fullSymbol|alertType`, where the value is the
/// highest tier already emitted for that key. An alert is emitted only when
/// its tier is strictly greater than the recorded tier, or when the key has
/// never fired. Within one [evaluate] call the state is updated immediately,
/// so a `type` + `tier` pair is emitted at most once per call as well. The
/// same symbol, alert type and tier therefore fires at most once per trading
/// day, while deeper moves (higher tier) or a different alert type can still
/// fire again.
class VolatilityEvaluator {
  VolatilityEvaluator({
    DateTime Function()? now,
    Map<String, int> initialHighestTiers = const <String, int>{},
  })  : _now = now ?? DateTime.now,
        _highestTierByKey = Map<String, int>.of(initialHighestTiers);

  /// IOPV premium rate (percentage) at or above which [AlertType.etfPremiumHigh]
  /// fires.
  static const double etfPremiumThresholdPct = 0.8;

  /// Width of one escalation tier in percentage points.
  static const double tierStepPct = 2.0;

  /// Absorbs binary floating-point noise at exact threshold boundaries
  /// (for example `(11.2 - 10) / 10 * 100` evaluating to `11.999999999999993`).
  static const double _epsilon = 1e-9;

  final DateTime Function() _now;

  /// Highest tier emitted for each `tradingDate|fullSymbol|alertType` key.
  final Map<String, int> _highestTierByKey;

  /// Returns the escalation tier for a percentage move [pct]: one tier per
  /// full [tierStepPct] of magnitude (e.g. 3.2% => tier 1, 5.2% => tier 2).
  static int tierFor(double pct) => (pct.abs() + _epsilon) ~/ tierStepPct;

  /// Copy of the cooldown table, for persistence across service restarts.
  Map<String, int> get highestTierByKeySnapshot =>
      Map<String, int>.of(_highestTierByKey);

  /// Merges persisted cooldown entries into this instance so alerts that
  /// already fired today are not re-emitted after a restart.
  void restoreHighestTierByKey(Map<String, int> tiers) {
    tiers.forEach((key, tier) {
      final existing = _highestTierByKey[key];
      if (existing == null || tier > existing) {
        _highestTierByKey[key] = tier;
      }
    });
  }

  /// Evaluates [currentQuote] against [holding] and returns the alerts that
  /// pass the cooldown filter, in rule order.
  ///
  /// [previousSnapshotQuote] is the quote captured on the previous poll; pass
  /// `null` on the first poll to skip the rapid-move rule. [tradingDate]
  /// scopes the cooldown table (for example `2026-12-18`).
  List<AlertEvent> evaluate({
    required Holding holding,
    required StockQuote currentQuote,
    StockQuote? previousSnapshotQuote,
    required MonitorConfig config,
    required String tradingDate,
  }) {
    final alerts = <AlertEvent>[];

    final fullSymbol = holding.fullSymbol.isNotEmpty
        ? holding.fullSymbol
        : currentQuote.fullSymbol;
    final displayName = holding.name.isNotEmpty
        ? holding.name
        : currentQuote.name;
    final code = holding.code.isNotEmpty ? holding.code : currentQuote.code;

    final price = currentQuote.currentPrice;
    final prevClose = currentQuote.prevClose;
    final priceValid = price.isFinite && price > 0;
    final priceAndPrevCloseValid =
        priceValid && prevClose.isFinite && prevClose > 0;
    final priceText = '现价 ${price.toStringAsFixed(3)}';

    void emit(
      AlertType type,
      int tier,
      String message,
      AlertSeverity severity,
    ) {
      final key = '$tradingDate|$fullSymbol|${type.name}';
      final highestTier = _highestTierByKey[key];
      if (highestTier != null && tier <= highestTier) {
        return;
      }
      _highestTierByKey[key] = tier;
      alerts.add(
        AlertEvent(
          type: type,
          fullSymbol: fullSymbol,
          name: displayName,
          message: message,
          tier: tier,
          createdAt: _now(),
          severity: severity,
        ),
      );
    }

    // 1. Rapid move between two consecutive snapshots.
    final previousPrice = previousSnapshotQuote?.currentPrice;
    if (priceAndPrevCloseValid &&
        previousPrice != null &&
        previousPrice.isFinite &&
        previousPrice > 0) {
      final pct = (price - previousPrice) / previousPrice * 100;
      if (pct.isFinite) {
        if (pct >= config.rapidMoveThresholdPct - _epsilon) {
          final tier = tierFor(pct);
          emit(
            AlertType.rapidSurge,
            tier,
            '$displayName($code) ${config.intervalMinutes}分钟内'
            '急涨 +${pct.toStringAsFixed(2)}%，$priceText',
            _severityFor(AlertType.rapidSurge, tier),
          );
        } else if (pct <= -config.rapidMoveThresholdPct + _epsilon) {
          final tier = tierFor(pct);
          emit(
            AlertType.rapidDrop,
            tier,
            '$displayName($code) ${config.intervalMinutes}分钟内'
            '急跌 ${pct.toStringAsFixed(2)}%，$priceText',
            _severityFor(AlertType.rapidDrop, tier),
          );
        }
      }
    }

    // 2. Intraday cumulative move.
    final changePct = currentQuote.changePercent;
    if (priceAndPrevCloseValid &&
        changePct.isFinite &&
        changePct != 0 &&
        changePct.abs() >= config.dailyMoveThresholdPct - _epsilon) {
      final tier = tierFor(changePct);
      if (changePct > 0) {
        emit(
          AlertType.dailySurge,
          tier,
          '$displayName($code) 今日累计上涨 '
          '+${changePct.toStringAsFixed(2)}%，$priceText',
          _severityFor(AlertType.dailySurge, tier),
        );
      } else {
        emit(
          AlertType.dailyDrop,
          tier,
          '$displayName($code) 今日累计下跌 '
          '${changePct.toStringAsFixed(2)}%，$priceText',
          _severityFor(AlertType.dailyDrop, tier),
        );
      }
    }

    // 3. Cost-based take-profit / stop-loss.
    final cost = holding.costPrice;
    if (cost != null && cost.isFinite && cost > 0 && priceValid) {
      final pnlPct = (price - cost) / cost * 100;
      if (pnlPct.isFinite) {
        if (pnlPct >= config.takeProfitPct - _epsilon) {
          emit(
            AlertType.takeProfit,
            0,
            '$displayName($code) 持仓达到止盈线，收益率 '
            '+${pnlPct.toStringAsFixed(2)}%，$priceText',
            _severityFor(AlertType.takeProfit, 0),
          );
        } else if (pnlPct <= config.stopLossPct + _epsilon) {
          emit(
            AlertType.stopLoss,
            0,
            '$displayName($code) 持仓触及止损线，收益率 '
            '${pnlPct.toStringAsFixed(2)}%，$priceText',
            _severityFor(AlertType.stopLoss, 0),
          );
        }
      }
    }

    // 4. ETF IOPV premium warning.
    final premiumRate = currentQuote.iopvPremiumRate;
    if (premiumRate != null &&
        premiumRate.isFinite &&
        premiumRate >= etfPremiumThresholdPct - _epsilon) {
      final priceSuffix = priceValid ? '，$priceText' : '';
      emit(
        AlertType.etfPremiumHigh,
        0,
        '$displayName($code) ETF 溢价率 '
        '${premiumRate.toStringAsFixed(2)}%，溢价偏高注意风险$priceSuffix',
        _severityFor(AlertType.etfPremiumHigh, 0),
      );
    }

    return alerts;
  }

  static AlertSeverity _severityFor(AlertType type, int tier) {
    switch (type) {
      case AlertType.takeProfit:
        return AlertSeverity.info;
      case AlertType.stopLoss:
      case AlertType.rapidDrop:
        return AlertSeverity.critical;
      case AlertType.rapidSurge:
      case AlertType.dailySurge:
      case AlertType.etfPremiumHigh:
        return AlertSeverity.warning;
      case AlertType.dailyDrop:
        return tier >= 2 ? AlertSeverity.critical : AlertSeverity.warning;
    }
  }
}
