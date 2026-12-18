import 'package:flutter_test/flutter_test.dart';
import 'package:ai_stock_monitor/core/utils/symbol_resolver.dart';

void main() {
  test('resolves 6-digit A-share and ETF codes to market-prefixed symbols', () {
    expect(SymbolResolver.resolveFullSymbol('518880'), 'sh518880'); // 沪市ETF
    expect(SymbolResolver.resolveFullSymbol('688561'), 'sh688561'); // 科创板
    expect(SymbolResolver.resolveFullSymbol('159338'), 'sz159338'); // 深市ETF
    expect(SymbolResolver.resolveFullSymbol('300454'), 'sz300454'); // 创业板
    expect(SymbolResolver.resolveFullSymbol('002439'), 'sz002439'); // 深市主板
    expect(SymbolResolver.resolveFullSymbol('SH512890'), 'sh512890');
    expect(SymbolResolver.resolveFullSymbol('abc'), isNull);
    expect(SymbolResolver.resolveFullSymbol('999999'), isNull);
  });
}
