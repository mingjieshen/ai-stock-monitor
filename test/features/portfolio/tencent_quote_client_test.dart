import 'package:flutter_test/flutter_test.dart';
import 'package:ai_stock_monitor/features/portfolio/data/tencent_quote_client.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';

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

  test('parses extended quote fields (volume, amount, turnover, PE, limits)', () {
    const rawLine =
        'v_sh518880="1~黄金ETF华安~518880~7.600~7.557~7.594~355312~192180~163094~7.599~1200~7.598~1202~7.597~6507~7.596~5944~7.595~6140~7.600~2110~7.601~5049~7.602~9401~7.603~8777~7.604~1856~~20261218094216~0.043~0.57~7.603~7.591~7.600/355312/269942946~355312~26994~0.32~~~7.603~7.591~0.16~853.64~853.64~0.00~8.313~6.801~1.48~-6200~7.597~~~~~~26994.2946~0.0000~0~   A~ETF~-18.29~1.70~~~~11.977~7.169~2.32~4.37~-14.18~11232040800~11232040800~-12.87~-19.58~11232040800~-0.04~7.6030~";';
    final quote = TencentQuoteClient.parseSingleQuoteLine(rawLine);
    expect(quote, isNotNull);
    expect(quote!.volume, 355312);
    expect(quote.amount, 26994);
    expect(quote.turnoverRate, 0.32);
    expect(quote.peTtm, isNull);
    expect(quote.amplitude, 0.16);
    expect(quote.marketCap, 853.64);
    expect(quote.limitUpPrice, 8.313);
    expect(quote.limitDownPrice, 6.801);
    expect(quote.volumeRatio, 1.48);
  });

  test('parses extended fields for an A-share stock line', () {
    // 贵州茅台-like line: fields 36-49 hold volume/amount/turnover/PE/amplitude
    // /market cap/limit prices/volume ratio.
    final fields = <String>[
      for (var i = 0; i < 78; i++) '',
    ];
    fields[1] = '贵州茅台';
    fields[2] = '600519';
    fields[3] = '1516.44';
    fields[4] = '1486.40';
    fields[5] = '1490.00';
    fields[30] = '20261218161453';
    fields[31] = '30.04';
    fields[32] = '2.02';
    fields[33] = '1522.00';
    fields[34] = '1486.60';
    fields[36] = '33470';
    fields[37] = '504443';
    fields[38] = '0.27';
    fields[39] = '23.07';
    fields[43] = '2.38';
    fields[45] = '18956.74';
    fields[47] = '1635.04';
    fields[48] = '1337.76';
    fields[49] = '1.01';
    fields[61] = 'GP-A';
    final line = 'v_sh600519="${fields.join('~')}";';
    final quote = TencentQuoteClient.parseSingleQuoteLine(line);
    expect(quote, isNotNull);
    expect(quote!.volume, 33470);
    expect(quote.amount, 504443);
    expect(quote.turnoverRate, 0.27);
    expect(quote.peTtm, 23.07);
    expect(quote.amplitude, 2.38);
    expect(quote.marketCap, 18956.74);
    expect(quote.limitUpPrice, 1635.04);
    expect(quote.limitDownPrice, 1337.76);
    expect(quote.volumeRatio, 1.01);
    expect(quote.iopvPremiumRate, isNull);
  });

  test('parseKlineBars reads qfqday rows and ignores trailing dividend map', () {
    final bars = TencentQuoteClient.parseKlineBars(<String, dynamic>{
      'data': <String, dynamic>{
        'sh600519': <String, dynamic>{
          'qfqday': <dynamic>[
            <dynamic>['2026-12-16', '1495.51', '1488.42', '1503.25', '1478.28', '28209.0'],
            <dynamic>[
              '2026-12-17',
              '1482.40',
              '1486.40',
              '1498.50',
              '1480.46',
              '23910.0',
            ],
            <dynamic>[
              '2026-12-18',
              '1490.00',
              '1516.44',
              '1522.00',
              '1486.60',
              '33470',
              <String, dynamic>{
                'nd': '2026',
                'fh_sh': '256',
                'djr': '2026-12-17',
                'cqr': '2026-12-18',
              },
            ],
            'not-a-row',
          ],
        },
      },
    }, 'sh600519');
    expect(bars, hasLength(3));
    expect(bars.first.date, DateTime(2026, 12, 16));
    expect(bars.first.open, 1495.51);
    expect(bars.first.close, 1488.42);
    expect(bars.last.date, DateTime(2026, 12, 18));
    expect(bars.last.close, 1516.44);
    expect(bars.last.volume, 33470);
    expect(bars.last.isUp(bars[1]), isTrue);
  });

  test('parseKlineBars falls back to day rows and returns empty on garbage', () {
    final bars = TencentQuoteClient.parseKlineBars(<String, dynamic>{
      'data': <String, dynamic>{
        'sh518880': <String, dynamic>{
          'day': <dynamic>[
            <dynamic>['2026-12-18', '7.594', '7.600', '7.603', '7.591', '355312'],
          ],
        },
      },
    }, 'sh518880');
    expect(bars, hasLength(1));
    expect(bars.single.close, 7.600);

    expect(
      TencentQuoteClient.parseKlineBars(<String, dynamic>{
        'data': <String, dynamic>{},
      }, 'sh518880'),
      isEmpty,
    );
    expect(
      TencentQuoteClient.parseKlineBars(<String, dynamic>{
        'data': <String, dynamic>{
          'sh518880': <String, dynamic>{
            'qfqday': <dynamic>[<dynamic>['bad-date', '1', '2', '3', '4', '5']],
          },
        },
      }, 'sh518880'),
      isEmpty,
    );
  });

  test('simpleMovingAverage computes rolling windows and handles edges', () {
    final closes = <double>[1, 2, 3, 4, 5, 6];
    expect(simpleMovingAverage(closes, 3, 2), 2.0);
    expect(simpleMovingAverage(closes, 3, 5), 5.0);
    expect(simpleMovingAverage(closes, 5, 3), isNull);
    expect(simpleMovingAverage(closes, 0, 2), isNull);
    expect(simpleMovingAverage(closes, 3, 6), isNull);
  });
}
