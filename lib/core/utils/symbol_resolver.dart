/// Resolves user-entered A-share / ETF codes into market-prefixed symbols.
///
/// Tencent Finance expects symbols such as `sh518880`, `sz159338` or
/// `bj830799`. This resolver accepts plain 6-digit codes as well as inputs
/// that already carry an exchange prefix (case-insensitive).
class SymbolResolver {
  SymbolResolver._();

  static final RegExp _sixDigits = RegExp(r'^\d{6}$');
  static final RegExp _prefixed =
      RegExp(r'^(sh|sz|bj)(\d+)$', caseSensitive: false);

  /// Resolves [rawInput] to a lowercase market-prefixed symbol.
  ///
  /// Returns `null` when [rawInput] is not a recognizable A-share code.
  ///
  /// Mapping for plain 6-digit codes:
  /// - `6`, `5` -> `sh` (沪市主板 / 科创板 / 沪市基金ETF)
  /// - `0`, `3`, `1` -> `sz` (深市主板 / 创业板 / 深市基金ETF / LOF)
  /// - `8`, `4`, or first two digits `92` -> `bj` (北交所)
  /// - anything else -> `null`
  static String? resolveFullSymbol(String rawInput) {
    final input = rawInput.trim();
    if (input.isEmpty) {
      return null;
    }

    final prefixed = _prefixed.firstMatch(input);
    if (prefixed != null) {
      final prefix = prefixed.group(1)!.toLowerCase();
      final digits = prefixed.group(2)!;
      if (!_sixDigits.hasMatch(digits)) {
        return null;
      }
      return '$prefix$digits';
    }

    if (!_sixDigits.hasMatch(input)) {
      return null;
    }

    if (input.startsWith('92')) {
      return 'bj$input';
    }

    switch (input[0]) {
      case '6':
      case '5':
        return 'sh$input';
      case '0':
      case '3':
      case '1':
        return 'sz$input';
      case '8':
      case '4':
        return 'bj$input';
      default:
        return null;
    }
  }
}
