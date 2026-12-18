import 'package:flutter_test/flutter_test.dart';
import 'package:ai_stock_monitor/features/portfolio/data/tencent_quote_client.dart';

void main() {
  test('parses Tencent GBK quote line for ETF with IOPV premium rate', () {
    const rawLine =
        'v_sh518880="1~黄金ETF华安~518880~7.600~7.557~7.594~355312~192180~163094~7.599~1200~7.598~1202~7.597~6507~7.596~5944~7.595~6140~7.600~2110~7.601~5049~7.602~9401~7.603~8777~7.604~1856~~20261218094216~0.043~0.57~7.603~7.591~7.600/355312/269942946~355312~26994~0.32~~~7.603~7.591~0.16~853.64~853.64~0.00~8.313~6.801~1.48~-6200~7.597~~~~~~26994.2946~0.0000~0~   A~ETF~-18.29~1.70~~~~11.977~7.169~2.32~4.37~-14.18~11232040800~11232040800~-12.87~-19.58~11232040800~-0.04~7.6030~";';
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
    const rawLine =
        'v_sz300454="51~深信服~300454~0.00~143.95~0.00~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~~20261218090000~0.00~0.00~0.00~0.00~";';
    final quote = TencentQuoteClient.parseSingleQuoteLine(rawLine);
    expect(quote!.currentPrice, 143.95);
    expect(quote.changePercent, 0.0);
  });

  test('leaves iopvPremiumRate null for non-ETF quotes', () {
    const etfLine =
        'v_sh518880="1~黄金ETF华安~518880~7.600~7.557~7.594~355312~192180~163094~7.599~1200~7.598~1202~7.597~6507~7.596~5944~7.595~6140~7.600~2110~7.601~5049~7.602~9401~7.603~8777~7.604~1856~~20261218094216~0.043~0.57~7.603~7.591~7.600/355312/269942946~355312~26994~0.32~~~7.603~7.591~0.16~853.64~853.64~0.00~8.313~6.801~1.48~-6200~7.597~~~~~~26994.2946~0.0000~0~   A~ETF~-18.29~1.70~~~~11.977~7.169~2.32~4.37~-14.18~11232040800~11232040800~-12.87~-19.58~11232040800~-0.04~7.6030~";';
    final nonEtfLine = etfLine.replaceFirst('~ETF~', '~GP-A~');
    final quote = TencentQuoteClient.parseSingleQuoteLine(nonEtfLine);
    expect(quote, isNotNull);
    expect(quote!.fullSymbol, 'sh518880');
    expect(quote.iopvPremiumRate, isNull);
  });

  test('returns null for malformed or empty quote lines', () {
    expect(TencentQuoteClient.parseSingleQuoteLine(''), isNull);
    expect(TencentQuoteClient.parseSingleQuoteLine('garbage'), isNull);
    expect(TencentQuoteClient.parseSingleQuoteLine('v_sh518880="";'), isNull);
    expect(
      TencentQuoteClient.parseSingleQuoteLine('v_xx123456="1~bad";'),
      isNull,
    );
  });

  test(
    'parses K-line JSON and computes 30d high/low, ma20 and recent closes',
    () {
      final rows = <List<String>>[];
      for (var i = 0; i < 25; i++) {
        final close = 10.0 + i * 0.1;
        rows.add(<String>[
          '2026-11-${(i + 1).toString().padLeft(2, '0')}',
          '10.00',
          close.toStringAsFixed(2),
          (close + 0.5).toStringAsFixed(2),
          (close - 0.5).toStringAsFixed(2),
          '1000',
        ]);
      }
      final json = <String, dynamic>{
        'code': 0,
        'data': <String, dynamic>{
          'sh518880': <String, dynamic>{'qfqday': rows},
        },
      };

      final summary = TencentQuoteClient.parseKlineJson(json, 'sh518880');
      expect(summary, isNotNull);
      expect(summary!.high30d, closeTo(12.9, 1e-9));
      expect(summary.low30d, closeTo(9.5, 1e-9));
      expect(summary.recentCloses, hasLength(25));
      expect(summary.recentCloses.first, closeTo(10.0, 1e-9));
      expect(summary.recentCloses.last, closeTo(12.4, 1e-9));
      expect(summary.ma20, closeTo(11.45, 1e-9));
    },
  );

  test('falls back to day rows and averages fewer than 20 closes', () {
    final json = <String, dynamic>{
      'data': <String, dynamic>{
        'sz159338': <String, dynamic>{
          'day': <dynamic>[
            <dynamic>['2026-12-16', '1.000', '1.000', '1.100', '0.900', '10'],
            <dynamic>['2026-12-17', '1.000', '2.000', '2.200', '0.950', '10'],
            <dynamic>['2026-12-18', '1.000', '3.000', '3.300', '2.900', '10'],
          ],
        },
      },
    };

    final summary = TencentQuoteClient.parseKlineJson(json, 'sz159338');
    expect(summary, isNotNull);
    expect(summary!.high30d, closeTo(3.3, 1e-9));
    expect(summary.low30d, closeTo(0.9, 1e-9));
    expect(summary.ma20, closeTo(2.0, 1e-9));
    expect(summary.recentCloses, <double>[1.0, 2.0, 3.0]);
  });

  test(
    'returns null for missing or malformed K-line JSON without throwing',
    () {
      expect(
        TencentQuoteClient.parseKlineJson(<String, dynamic>{}, 'sh518880'),
        isNull,
      );
      expect(
        TencentQuoteClient.parseKlineJson(<String, dynamic>{
          'data': <String, dynamic>{},
        }, 'sh518880'),
        isNull,
      );
      expect(
        TencentQuoteClient.parseKlineJson(<String, dynamic>{
          'data': <String, dynamic>{
            'sh518880': <String, dynamic>{'qfqday': <dynamic>[]},
          },
        }, 'sh518880'),
        isNull,
      );
      expect(
        TencentQuoteClient.parseKlineJson(<String, dynamic>{
          'data': <String, dynamic>{
            'sh518880': <String, dynamic>{
              'qfqday': <dynamic>[
                <dynamic>['2026-12-18', '1.0', 'bad', '1.2', '0.9', '10'],
                'not-a-row',
              ],
            },
          },
        }, 'sh518880'),
        isNull,
      );
    },
  );
}
