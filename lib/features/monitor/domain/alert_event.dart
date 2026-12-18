/// Categories of intraday alerts produced by the volatility evaluator.
enum AlertType {
  rapidSurge,
  rapidDrop,
  dailySurge,
  dailyDrop,
  takeProfit,
  stopLoss,
  etfPremiumHigh,
}

/// Urgency of an [AlertEvent], used by notification channels to choose sound
/// and visuals.
enum AlertSeverity { info, warning, critical }

/// A single alert emitted for a holding.
class AlertEvent {
  const AlertEvent({
    required this.type,
    required this.fullSymbol,
    required this.name,
    required this.message,
    required this.tier,
    required this.createdAt,
    this.severity = AlertSeverity.info,
  });

  /// Rule that produced this alert.
  final AlertType type;

  /// Market-prefixed symbol, e.g. `sh518880`.
  final String fullSymbol;

  /// Security display name, e.g. `黄金ETF华安`.
  final String name;

  /// Human-readable Chinese message shown in notifications and logs.
  final String message;

  /// Escalation tier within [type]; a higher tier means a larger move.
  /// Cost-based and ETF-premium alerts always use tier `0`.
  final int tier;

  /// When the alert was generated.
  final DateTime createdAt;

  /// Urgency hint for notification channels.
  final AlertSeverity severity;

  @override
  String toString() =>
      'AlertEvent(${type.name}, $fullSymbol, tier=$tier, '
      'severity=${severity.name})';
}
