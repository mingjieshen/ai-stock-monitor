import 'dart:math' as math;

/// Kinds of technical rules the backtest engine can evaluate.
enum RuleKind { maCross, priceMa, rsi, macd, breakout }

/// Direction qualifier of a rule.
///
/// [RuleDirection.golden]/[RuleDirection.dead] apply to cross rules
/// (`maCross`, `macd`), [RuleDirection.above]/[RuleDirection.below] to
/// price-vs-MA and RSI rules, [RuleDirection.up]/[RuleDirection.down] to
/// breakout rules.
enum RuleDirection { golden, dead, above, below, up, down }

/// A single technical condition. Buy rules are ANDed together (all must hold
/// at the same close); sell rules are ANDed together as well.
class StrategyRule {
  const StrategyRule({
    required this.kind,
    this.fast,
    this.slow,
    this.period,
    this.threshold,
    this.direction,
  });

  final RuleKind kind;

  /// Fast MA period (`maCross`).
  final int? fast;

  /// Slow MA period (`maCross`).
  final int? slow;

  /// Lookback period (`priceMa`, `rsi`, `breakout`).
  final int? period;

  /// Threshold value (`rsi`).
  final double? threshold;

  /// Direction qualifier; rules without one are ignored by the parser.
  final RuleDirection? direction;

  /// Whether the rule fires on upward movement (golden cross / above /
  /// breakout up).
  bool get isUp =>
      direction == RuleDirection.golden ||
      direction == RuleDirection.above ||
      direction == RuleDirection.up;

  /// Whether the rule fires on downward movement (dead cross / below /
  /// breakdown).
  bool get isDown =>
      direction == RuleDirection.dead ||
      direction == RuleDirection.below ||
      direction == RuleDirection.down;

  /// Number of bars needed before this rule can produce a signal.
  int get warmup {
    switch (kind) {
      case RuleKind.maCross:
        return (slow ?? 20) + 1;
      case RuleKind.priceMa:
        return (period ?? 20) + 1;
      case RuleKind.rsi:
        return (period ?? 14) + 2;
      case RuleKind.macd:
        return 40;
      case RuleKind.breakout:
        return (period ?? 20) + 1;
    }
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'type': _kindNames[kind],
    if (fast != null) 'fast': fast,
    if (slow != null) 'slow': slow,
    if (period != null) 'period': period,
    if (threshold != null) 'threshold': threshold,
    if (direction != null) 'direction': _directionNames[direction],
  };

  /// Tolerantly parses one rule object produced by the AI translator or
  /// [toJson]. Returns `null` when the rule is unrecognizable.
  static StrategyRule? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = raw;
    final type = _textOf(map['type']).trim().toLowerCase();
    final kind = _kindOf(type);
    if (kind == null) {
      return null;
    }
    final direction = _directionOf(_textOf(map['direction']));
    final fast = _intInRange(map['fast'], 1, 250);
    final slow = _intInRange(map['slow'], 1, 250);
    final period = _intInRange(map['period'], 1, 250);
    final threshold = _doubleInRange(map['threshold'], 0, 100);

    switch (kind) {
      case RuleKind.maCross:
        if (fast == null || slow == null || fast >= slow || direction == null) {
          return null;
        }
        return StrategyRule(
          kind: kind,
          fast: fast,
          slow: slow,
          direction: direction,
        );
      case RuleKind.priceMa:
        if (period == null || direction == null) {
          return null;
        }
        return StrategyRule(kind: kind, period: period, direction: direction);
      case RuleKind.rsi:
        if (period == null || threshold == null || direction == null) {
          return null;
        }
        return StrategyRule(
          kind: kind,
          period: period,
          threshold: threshold,
          direction: direction,
        );
      case RuleKind.macd:
        if (direction == null) {
          return null;
        }
        return StrategyRule(kind: kind, direction: direction);
      case RuleKind.breakout:
        if (period == null || direction == null) {
          return null;
        }
        return StrategyRule(kind: kind, period: period, direction: direction);
    }
  }

  /// Human-readable Chinese description, e.g. `5日均线上穿20日均线`.
  String describe() {
    switch (kind) {
      case RuleKind.maCross:
        final cross = direction == RuleDirection.dead ? '下穿' : '上穿';
        return '${fast ?? 0}日均线$cross${slow ?? 0}日均线';
      case RuleKind.priceMa:
        final side = direction == RuleDirection.below ? '低于' : '高于';
        return '收盘价$side${period ?? 0}日均线';
      case RuleKind.rsi:
        final side = direction == RuleDirection.above ? '高于' : '低于';
        return 'RSI(${period ?? 0})$side${_formatNum(threshold ?? 0)}';
      case RuleKind.macd:
        return direction == RuleDirection.dead ? 'MACD死叉' : 'MACD金叉';
      case RuleKind.breakout:
        if (direction == RuleDirection.down) {
          return '收盘价跌破${period ?? 0}日低点';
        }
        return '收盘价创${period ?? 0}日新高';
    }
  }

  static const Map<RuleKind, String> _kindNames = <RuleKind, String>{
    RuleKind.maCross: 'ma_cross',
    RuleKind.priceMa: 'price_ma',
    RuleKind.rsi: 'rsi',
    RuleKind.macd: 'macd',
    RuleKind.breakout: 'breakout',
  };

  static const Map<RuleDirection, String> _directionNames =
      <RuleDirection, String>{
        RuleDirection.golden: 'golden',
        RuleDirection.dead: 'dead',
        RuleDirection.above: 'above',
        RuleDirection.below: 'below',
        RuleDirection.up: 'up',
        RuleDirection.down: 'down',
      };

  static RuleKind? _kindOf(String type) {
    switch (type) {
      case 'ma_cross':
      case 'ma_cross_over':
      case 'macross':
      case 'ma_cross_under':
        return RuleKind.maCross;
      case 'price_ma':
      case 'price_vs_ma':
      case 'ma':
        return RuleKind.priceMa;
      case 'rsi':
        return RuleKind.rsi;
      case 'macd':
      case 'macd_cross':
        return RuleKind.macd;
      case 'breakout':
      case 'break':
      case 'new_high':
        return RuleKind.breakout;
      default:
        return null;
    }
  }

  static RuleDirection? _directionOf(String raw) {
    final value = raw.trim().toLowerCase();
    switch (value) {
      case 'golden':
      case 'gold':
      case 'cross_up':
      case 'up_cross':
      case '金叉':
        return RuleDirection.golden;
      case 'dead':
      case 'death':
      case 'cross_down':
      case 'down_cross':
      case '死叉':
        return RuleDirection.dead;
      case 'above':
      case 'over':
      case 'up':
        return RuleDirection.up;
      case 'below':
      case 'under':
      case 'down':
        return RuleDirection.down;
      default:
        return null;
    }
  }

  static int? _intInRange(Object? raw, int min, int max) {
    final value = _toDouble(raw);
    if (value == null) {
      return null;
    }
    final rounded = value.round();
    return rounded.clamp(min, max);
  }

  static double? _doubleInRange(Object? raw, double min, double max) {
    final value = _toDouble(raw);
    if (value == null) {
      return null;
    }
    return value.clamp(min, max).toDouble();
  }

  static double? _toDouble(Object? raw) {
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

  static String _textOf(Object? raw) {
    if (raw is String) {
      return raw.trim();
    }
    if (raw is num || raw is bool) {
      return raw.toString();
    }
    return '';
  }

  static String _formatNum(double value) {
    final rounded = value.roundToDouble();
    if ((value - rounded).abs() < 1e-9) {
      return rounded.toInt().toString();
    }
    return value.toStringAsFixed(1);
  }
}

/// A complete strategy: ANDed [buyRules] and ANDed [sellRules].
class BacktestStrategy {
  const BacktestStrategy({required this.buyRules, required this.sellRules});

  final List<StrategyRule> buyRules;
  final List<StrategyRule> sellRules;

  /// Number of leading bars that must be skipped so every indicator has
  /// enough history.
  int get warmup {
    var max = 0;
    for (final rule in <StrategyRule>[...buyRules, ...sellRules]) {
      max = math.max(max, rule.warmup);
    }
    return max + 1;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'buy': <Object?>[for (final rule in buyRules) rule.toJson()],
    'sell': <Object?>[for (final rule in sellRules) rule.toJson()],
  };

  /// Tolerantly parses `{"buy": [...], "sell": [...]}`. Returns `null` when
  /// no side yields a single valid rule.
  static BacktestStrategy? parse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final buyRules = _parseRules(raw['buy']);
    final sellRules = _parseRules(raw['sell']);
    if (buyRules.isEmpty && sellRules.isEmpty) {
      return null;
    }
    return BacktestStrategy(buyRules: buyRules, sellRules: sellRules);
  }

  static List<StrategyRule> _parseRules(Object? raw) {
    if (raw is! List) {
      return const <StrategyRule>[];
    }
    final rules = <StrategyRule>[];
    for (final item in raw) {
      final rule = StrategyRule.fromJson(item);
      if (rule != null) {
        rules.add(rule);
      }
    }
    return rules;
  }

  /// Human-readable description, e.g. `买入:5日均线上穿20日均线;卖出:…`.
  String describe() {
    final buffer = StringBuffer();
    if (buyRules.isNotEmpty) {
      buffer.write('买入:');
      buffer.write(buyRules.map((rule) => rule.describe()).join('且'));
    } else {
      buffer.write('无买入规则(仅在卖出条件满足时交易)');
    }
    if (sellRules.isNotEmpty) {
      buffer.write(';卖出:');
      buffer.write(sellRules.map((rule) => rule.describe()).join('且'));
    } else {
      buffer.write(';无卖出规则(持有到期)');
    }
    return buffer.toString();
  }

  /// Built-in strategies usable without an AI translation step.
  static const List<BacktestStrategy> presets = <BacktestStrategy>[
    BacktestStrategy(
      buyRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.maCross,
          fast: 5,
          slow: 20,
          direction: RuleDirection.golden,
        ),
      ],
      sellRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.maCross,
          fast: 5,
          slow: 20,
          direction: RuleDirection.dead,
        ),
      ],
    ),
    BacktestStrategy(
      buyRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.rsi,
          period: 14,
          threshold: 30,
          direction: RuleDirection.below,
        ),
      ],
      sellRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.rsi,
          period: 14,
          threshold: 70,
          direction: RuleDirection.above,
        ),
      ],
    ),
    BacktestStrategy(
      buyRules: <StrategyRule>[
        StrategyRule(kind: RuleKind.macd, direction: RuleDirection.golden),
      ],
      sellRules: <StrategyRule>[
        StrategyRule(kind: RuleKind.macd, direction: RuleDirection.dead),
      ],
    ),
    BacktestStrategy(
      buyRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.breakout,
          period: 20,
          direction: RuleDirection.up,
        ),
      ],
      sellRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.breakout,
          period: 20,
          direction: RuleDirection.down,
        ),
      ],
    ),
  ];

  /// Short Chinese descriptions of [presets], in the same order.
  static const List<String> presetDescriptions = <String>[
    '5日均线上穿20日均线买入,下穿卖出',
    'RSI(14)低于30买入,高于70卖出',
    'MACD金叉买入,死叉卖出',
    '收盘价创20日新高买入,跌破20日低点卖出',
  ];

  /// Returns the preset whose [presetDescriptions] entry equals [text], or
  /// `null`. Used to run presets without an AI translation step.
  static BacktestStrategy? presetByDescription(String text) {
    final trimmed = text.trim().replaceAll(RegExp(r'\s+'), '');
    for (var i = 0; i < presets.length; i++) {
      if (presetDescriptions[i].replaceAll(RegExp(r'\s+'), '') == trimmed) {
        return presets[i];
      }
    }
    return null;
  }
}
