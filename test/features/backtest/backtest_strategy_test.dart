import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/backtest/domain/backtest_strategy.dart';

void main() {
  test('parses a valid ma_cross + rsi strategy', () {
    final strategy = BacktestStrategy.parse(<String, Object?>{
      'buy': <Object?>[
        <String, Object?>{
          'type': 'ma_cross',
          'fast': 5,
          'slow': 20,
          'direction': 'golden',
        },
      ],
      'sell': <Object?>[
        <String, Object?>{
          'type': 'rsi',
          'period': 14,
          'threshold': 70,
          'direction': 'above',
        },
      ],
    });
    expect(strategy, isNotNull);
    expect(strategy!.buyRules.single.kind, RuleKind.maCross);
    expect(strategy.buyRules.single.fast, 5);
    expect(strategy.sellRules.single.kind, RuleKind.rsi);
    expect(strategy.sellRules.single.threshold, 70);
    expect(strategy.sellRules.single.isUp, isTrue);
  });

  test('filters invalid rules and returns null when nothing survives', () {
    final strategy = BacktestStrategy.parse(<String, Object?>{
      'buy': <Object?>[
        <String, Object?>{'type': 'ma_cross', 'fast': 20, 'slow': 5},
        <String, Object?>{'type': 'quantum_flip', 'direction': 'up'},
        <String, Object?>{'type': 'rsi'},
      ],
    });
    expect(strategy, isNull);
  });

  test('clamps numeric parameters', () {
    final strategy = BacktestStrategy.parse(<String, Object?>{
      'buy': <Object?>[
        <String, Object?>{
          'type': 'rsi',
          'period': 9999,
          'threshold': 500,
          'direction': 'below',
        },
      ],
    });
    expect(strategy, isNotNull);
    expect(strategy!.buyRules.single.period, 250);
    expect(strategy.buyRules.single.threshold, 100);
  });

  test('describe produces Chinese rule text', () {
    const rule = StrategyRule(
      kind: RuleKind.maCross,
      fast: 5,
      slow: 20,
      direction: RuleDirection.golden,
    );
    expect(rule.describe(), '5日均线上穿20日均线');
    expect(
      const StrategyRule(
        kind: RuleKind.rsi,
        period: 14,
        threshold: 30,
        direction: RuleDirection.below,
      ).describe(),
      'RSI(14)低于30',
    );
    expect(
      const StrategyRule(
        kind: RuleKind.macd,
        direction: RuleDirection.dead,
      ).describe(),
      'MACD死叉',
    );
    expect(
      const StrategyRule(
        kind: RuleKind.breakout,
        period: 20,
        direction: RuleDirection.up,
      ).describe(),
      '收盘价创20日新高',
    );
  });

  test('warmup covers the slowest indicator plus one bar', () {
    const strategy = BacktestStrategy(
      buyRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.maCross,
          fast: 5,
          slow: 60,
          direction: RuleDirection.golden,
        ),
      ],
      sellRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.macd,
          direction: RuleDirection.dead,
        ),
      ],
    );
    // maCross(slow 60) needs 61 bars, macd 40 → warmup = max + 1 = 62.
    expect(strategy.warmup, 62);
  });

  test('presets are self-consistent and matched by description', () {
    expect(BacktestStrategy.presets.length, 4);
    expect(
      BacktestStrategy.presetDescriptions.length,
      BacktestStrategy.presets.length,
    );
    for (var i = 0; i < BacktestStrategy.presets.length; i++) {
      final preset = BacktestStrategy.presets[i];
      expect(preset.buyRules, isNotEmpty);
      final matched = BacktestStrategy.presetByDescription(
        BacktestStrategy.presetDescriptions[i],
      );
      expect(matched, isNotNull);
      expect(matched!.describe(), preset.describe());
    }
    expect(BacktestStrategy.presetByDescription('随便写的一个策略'), isNull);
  });

  test('toJson round-trips through parse', () {
    const strategy = BacktestStrategy(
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
    );
    final parsed = BacktestStrategy.parse(strategy.toJson());
    expect(parsed, isNotNull);
    expect(parsed!.describe(), strategy.describe());
  });
}
