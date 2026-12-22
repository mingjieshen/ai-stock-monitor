import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/market/data/eastmoney_market_client.dart';

void main() {
  group('EastmoneyMarketClient.parsePool', () {
    test('parses a limit-up pool with consecutive-board counts', () {
      final pool = EastmoneyMarketClient.parsePool(
        <String, dynamic>{
          'data': <String, dynamic>{
            'tc': 50,
            'qdate': 20261218,
            'pool': <dynamic>[
              <String, dynamic>{
                'c': '002258',
                'n': '利尔化学',
                'p': 13520,
                'zdp': 10.008,
                'amount': 653137120,
                'ltsz': 10803573700.4,
                'hs': 6.11,
                'lbc': 3,
                'fbt': '102439',
                'fund': 1868464,
                'zbc': 4,
                'hybk': '农化制品',
              },
              <String, dynamic>{
                'c': '600719',
                'n': '大连热电',
                'p': 8200,
                'zdp': 10.06,
                'lbc': 1,
              },
              'garbage',
            ],
          },
        },
        '20261218',
      );
      expect(pool.date, '20261218');
      expect(pool.totalCount, 50);
      expect(pool.stocks, hasLength(2));
      expect(pool.stocks.first.name, '利尔化学');
      expect(pool.stocks.first.price, closeTo(13.52, 1e-9));
      expect(pool.stocks.first.consecutiveBoards, 3);
      expect(pool.stocks.first.industry, '农化制品');
      expect(pool.maxConsecutiveBoards, 3);
    });

    test('degrades on malformed payloads', () {
      final empty = EastmoneyMarketClient.parsePool(null, '20261218');
      expect(empty.totalCount, 0);
      expect(empty.stocks, isEmpty);
      expect(empty.maxConsecutiveBoards, 0);
      final noData = EastmoneyMarketClient.parsePool(
        <String, dynamic>{'data': <String, dynamic>{'tc': 12}},
        '20261218',
      );
      expect(noData.totalCount, 12);
      expect(noData.stocks, isEmpty);
    });
  });

  group('EastmoneyMarketClient.parseDragonTigerEntries', () {
    test('parses entries and strips the time part of TRADE_DATE', () {
      final entries = EastmoneyMarketClient.parseDragonTigerEntries(
        <String, dynamic>{
          'result': <String, dynamic>{
            'data': <dynamic>[
              <String, dynamic>{
                'SECURITY_CODE': '002482',
                'SECURITY_NAME_ABBR': '广田集团',
                'TRADE_DATE': '2026-12-18 00:00:00',
                'EXPLAIN': '2家机构卖出，成功率42.23%',
                'CLOSE_PRICE': 0.88,
                'CHANGE_RATE': -10.2041,
                'BILLBOARD_NET_AMT': -5275545.59,
                'BILLBOARD_BUY_AMT': 22712633.21,
                'BILLBOARD_SELL_AMT': 27988178.8,
                'ACCUM_AMOUNT': 190843838,
              },
            ],
          },
        },
      );
      expect(entries, hasLength(1));
      expect(entries.single.code, '002482');
      expect(entries.single.tradeDate, '2026-12-18');
      expect(entries.single.netAmount, -5275545.59);
      expect(entries.single.explain, contains('机构卖出'));
    });

    test('returns empty on garbage', () {
      expect(
        EastmoneyMarketClient.parseDragonTigerEntries('not json'),
        isEmpty,
      );
      expect(
        EastmoneyMarketClient.parseDragonTigerEntries(<String, dynamic>{}),
        isEmpty,
      );
    });
  });

  group('EastmoneyMarketClient.parseAdvanceDecline', () {
    test('parses up/down/flat counts per index', () {
      final list = EastmoneyMarketClient.parseAdvanceDecline(
        <String, dynamic>{
          'data': <String, dynamic>{
            'diff': <dynamic>[
              <String, dynamic>{'f12': '000001', 'f104': 726, 'f105': 1527, 'f106': 102},
              <String, dynamic>{'f12': '399001', 'f104': 881, 'f105': 1932, 'f106': 127},
            ],
          },
        },
      );
      expect(list, hasLength(2));
      expect(list.first.indexName, '上证');
      expect(list.first.upCount, 726);
      expect(list.last.indexName, '深证');
    });
  });

  group('EastmoneyMarketClient.parseResearchReports', () {
    test('parses report rows', () {
      final reports = EastmoneyMarketClient.parseResearchReports(
        <String, dynamic>{
          'hits': 10,
          'data': <dynamic>[
            <String, dynamic>{
              'title': '利润略超预期，盈利筑底企稳',
              'stockName': '贵州茅台',
              'stockCode': '600519',
              'orgSName': '中邮证券',
              'publishDate': '2026-11-19 00:00:00.000',
              'emRatingName': '买入',
              'researcher': '余汝意',
              'predictThisYearEps': '66.87',
              'predictThisYearPe': '21.57',
            },
          ],
        },
      );
      expect(reports, hasLength(1));
      expect(reports.single.stockCode, '600519');
      expect(reports.single.ratingName, '买入');
      expect(reports.single.thisYearEps, '66.87');
    });
  });

  group('EastmoneyMarketClient.parseStockMoneyFlowItem', () {
    test('parses Sina money flow item', () {
      final flow = EastmoneyMarketClient.parseStockMoneyFlowItem(
        <String, dynamic>{
          'opendate': '2026-12-18',
          'trade': '1520.9800',
          'changeratio': '0.0232643',
          'turnover': '24.9481',
          'netamount': '760850940.4500',
          'ratioamount': '0.161944',
          'r0_net': '809932328.1900',
          'r0_ratio': '0.17239027',
          'r0x_ratio': '82.3143',
          'cnt_r0x_ratio': '2',
        },
      );
      expect(flow, isNotNull);
      expect(flow!.date, '2026-12-18');
      expect(flow.mainNet, closeTo(809932328.19, 0.01));
      expect(flow.mainDegree, closeTo(82.31, 0.01));
      expect(flow.consecutiveInflowDays, 2);
      expect(flow.changeRatio, closeTo(0.0232643, 1e-9));
    });

    test('returns null when date missing', () {
      expect(
        EastmoneyMarketClient.parseStockMoneyFlowItem(
          <String, dynamic>{'opendate': ''},
        ),
        isNull,
      );
    });
  });

  group('EastmoneyMarketClient.parseSectorFlows', () {
    test('parses sector rows from clist payload', () {
      final flows = EastmoneyMarketClient.parseSectorFlows(<String, dynamic>{
        'data': <String, dynamic>{
          'diff': <dynamic>[
            <String, dynamic>{
              'f12': 'BK0427',
              'f14': '公用事业',
              'f2': 8482.18,
              'f3': 1.09,
              'f62': 1265089824.0,
              'f184': 3.91,
            },
            <String, dynamic>{
              'f12': 'BK0428',
              'f14': '电力',
              'f2': 17200.87,
              'f3': -1.10,
              'f62': -500000000.0,
              'f184': -4.04,
            },
            'garbage',
          ],
        },
      });
      expect(flows, hasLength(2));
      expect(flows.first.name, '公用事业');
      expect(flows.first.changePct, closeTo(1.09, 1e-9));
      expect(flows.first.mainNetInflow, 1265089824.0);
      expect(flows.last.changePct, closeTo(-1.10, 1e-9));
    });

    test('returns empty on garbage', () {
      expect(EastmoneyMarketClient.parseSectorFlows('nope'), isEmpty);
      expect(
        EastmoneyMarketClient.parseSectorFlows(<String, dynamic>{}),
        isEmpty,
      );
    });
  });

  group('EastmoneyMarketClient.extractReportText', () {
    test('strips tags/scripts and decodes entities', () {
      const html = '<html><head><script>var x=1;</script>'
          '<style>.a{}</style></head><body>'
          '<h1>标题</h1><p>核心观点:A&amp;B&nbsp;超预期。</p>'
          '</body></html>';
      final text = EastmoneyMarketClient.extractReportText(html);
      expect(text, isNotNull);
      expect(text, isNot(contains('var x')));
      expect(text, isNot(contains('<h1>')));
      expect(text, contains('标题'));
      expect(text, contains('A&B 超预期'));
    });

    test('returns null for empty result', () {
      expect(
        EastmoneyMarketClient.extractReportText('<html></html>'),
        isNull,
      );
    });

    test('keeps only the ctx-content body and drops page furniture', () {
      const html = '''
<html><head><script>var nav=1;</script></head><body>
<div class="titlebar"><a>首页</a><a>研报</a></div>
<div class="zw-content">
  <div class="left">
    <div class="c-infos"><a>www.eastmoney.com</a><span>中邮证券</span></div>
    <div id="ctx-content" class="ctx-content">
      <p>　　贵州茅台(600519)</p>
      <p>　　投资要点</p>
      <p>　　公司三季度业绩略超预期，盈利筑底企稳。</p>
    </div>
    <div class="content">
      <div id="zw_macsearch_table" class="t-box"></div>
      <div class="foot"><a href="/report/macresearch.jshtml">点击查看全部&gt;&gt;</a></div>
    </div>
  </div>
  <div class="ctx-grid"><a>相关推荐</a></div>
  <div class="report-recommend"><a>推荐阅读标题一</a></div>
</div>
</body></html>
''';
      final text = EastmoneyMarketClient.extractReportText(html);
      expect(text, isNotNull);
      // Report body kept.
      expect(text, contains('贵州茅台'));
      expect(text, contains('盈利筑底企稳'));
      // Page furniture dropped (including leaked container attributes).
      expect(text, isNot(contains('首页')));
      expect(text, isNot(contains('www.eastmoney.com')));
      expect(text, isNot(contains('点击查看全部')));
      expect(text, isNot(contains('推荐阅读标题一')));
      expect(text, isNot(contains('相关推荐')));
      expect(text, isNot(contains('class="ctx-content"')));
    });

    test('falls back to whole-page extraction without ctx-content', () {
      const html = '<body><p>没有正文容器的旧页面:结论仍然可以读。</p></body>';
      final text = EastmoneyMarketClient.extractReportText(html);
      expect(text, contains('结论仍然可以读'));
    });
  });
}
