import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/utils/symbol_resolver.dart';
import '../data/portfolio_repository.dart';
import '../data/tencent_quote_client.dart';
import '../domain/holding.dart';
import '../domain/quote.dart';

/// Two-step dialog for adding or editing a holding:
///
/// 1. Input step: enter symbol, shares and optional cost price, then look up
///    the stock with [TencentQuoteClient.fetchQuote].
/// 2. Confirm step: review name, market code, current price, change percent
///    and estimated market value before persisting via [PortfolioRepository].
///
/// [show] resolves to `true` when a holding was saved.
class AddHoldingDialog extends StatefulWidget {
  const AddHoldingDialog({
    super.key,
    required this.repository,
    required this.quoteClient,
    this.existing,
  });

  final PortfolioRepository repository;
  final TencentQuoteClient quoteClient;

  /// When provided, the dialog opens in edit mode with fields prefilled and
  /// saves through an upsert.
  final Holding? existing;

  static Future<bool> show(
    BuildContext context, {
    required PortfolioRepository repository,
    required TencentQuoteClient quoteClient,
    Holding? existing,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AddHoldingDialog(
        repository: repository,
        quoteClient: quoteClient,
        existing: existing,
      ),
    );
    return result ?? false;
  }

  @override
  State<AddHoldingDialog> createState() => _AddHoldingDialogState();
}

enum _DialogStep { input, confirm }

class _AddHoldingDialogState extends State<AddHoldingDialog> {
  static final NumberFormat _moneyFormat = NumberFormat('#,##0.00');

  late final TextEditingController _symbolController;
  late final TextEditingController _sharesController;
  late final TextEditingController _costController;

  _DialogStep _step = _DialogStep.input;
  bool _isRecognizing = false;
  bool _isSaving = false;
  String? _errorText;
  StockQuote? _quote;
  int _shares = 0;
  double? _costPrice;

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _symbolController = TextEditingController(text: existing?.fullSymbol ?? '');
    _sharesController = TextEditingController(
      text: existing == null ? '' : '${existing.shares}',
    );
    _costController = TextEditingController(
      text: _formatEditablePrice(existing?.costPrice),
    );
  }

  @override
  void dispose() {
    _symbolController.dispose();
    _sharesController.dispose();
    _costController.dispose();
    super.dispose();
  }

  static String _formatEditablePrice(double? value) {
    if (value == null || !value.isFinite) {
      return '';
    }
    return value.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  static Color _changeColor(double value) {
    if (value > 0) {
      return const Color(0xFFD32F2F);
    }
    if (value < 0) {
      return const Color(0xFF2E7D32);
    }
    return Colors.grey.shade700;
  }

  Future<void> _handleRecognize() async {
    if (_isRecognizing) {
      return;
    }
    FocusScope.of(context).unfocus();

    final fullSymbol = SymbolResolver.resolveFullSymbol(_symbolController.text);
    if (fullSymbol == null) {
      setState(() => _errorText = '无效的股票代码');
      return;
    }

    final parsedShares = int.tryParse(_sharesController.text.trim());
    if (parsedShares == null || parsedShares <= 0) {
      setState(() => _errorText = '请输入大于 0 的持股数量');
      return;
    }

    final rawCost = _costController.text.trim();
    double? costPrice;
    if (rawCost.isNotEmpty) {
      final parsedCost = double.tryParse(rawCost);
      if (parsedCost == null || !parsedCost.isFinite || parsedCost <= 0) {
        setState(() => _errorText = '请输入有效的成本价（可留空）');
        return;
      }
      costPrice = parsedCost;
    }

    setState(() {
      _isRecognizing = true;
      _errorText = null;
    });

    StockQuote? quote;
    try {
      quote = await widget.quoteClient.fetchQuote(fullSymbol);
    } catch (_) {
      quote = null;
    }

    if (!mounted) {
      return;
    }
    if (quote == null) {
      setState(() {
        _isRecognizing = false;
        _errorText = '未识别到该股票，请检查编码';
      });
      return;
    }

    setState(() {
      _isRecognizing = false;
      _quote = quote;
      _shares = parsedShares;
      _costPrice = costPrice;
      _step = _DialogStep.confirm;
    });
  }

  void _handleBack() {
    if (_isSaving) {
      return;
    }
    setState(() {
      _step = _DialogStep.input;
      _errorText = null;
    });
  }

  Future<void> _handleConfirm() async {
    if (_isSaving) {
      return;
    }
    final quote = _quote;
    if (quote == null) {
      return;
    }

    setState(() {
      _isSaving = true;
      _errorText = null;
    });

    final existing = widget.existing;
    final holding = Holding(
      fullSymbol: quote.fullSymbol,
      code: quote.code,
      name: quote.name,
      shares: _shares,
      costPrice: _costPrice,
      createdAt: existing?.createdAt ?? DateTime.now(),
    );

    try {
      await widget.repository.upsertHolding(holding);
      // Editing into a different symbol replaces the old row.
      if (existing != null && existing.fullSymbol != holding.fullSymbol) {
        await widget.repository.deleteHolding(existing.fullSymbol);
      }
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _isSaving = false;
        _errorText = '保存失败，请重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = _step == _DialogStep.input
        ? (_isEditing ? '编辑持仓' : '添加持仓')
        : '确认持仓信息';

    return AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: SizedBox(
          width: double.maxFinite,
          child: _step == _DialogStep.input
              ? _buildInputContent(theme)
              : _buildConfirmContent(theme),
        ),
      ),
      actions: _step == _DialogStep.input
          ? <Widget>[
              TextButton(
                onPressed: _isRecognizing
                    ? null
                    : () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: _isRecognizing ? null : _handleRecognize,
                child: _isRecognizing
                    ? const _ButtonProgress(label: '识别中...')
                    : const Text('识别股票'),
              ),
            ]
          : <Widget>[
              TextButton(
                onPressed: _isSaving ? null : _handleBack,
                child: const Text('返回修改'),
              ),
              FilledButton(
                onPressed: _isSaving ? null : _handleConfirm,
                child: _isSaving
                    ? const _ButtonProgress(label: '保存中...')
                    : const Text('确认添加'),
              ),
            ],
    );
  }

  Widget _buildInputContent(ThemeData theme) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TextField(
          key: const ValueKey<String>('holding-symbol-field'),
          controller: _symbolController,
          enabled: !_isRecognizing,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
            labelText: '股票代码',
            hintText: '6 位代码或带前缀，如 518880 / sh518880',
            border: OutlineInputBorder(),
            prefixIcon: Icon(Icons.search),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey<String>('holding-shares-field'),
          controller: _sharesController,
          enabled: !_isRecognizing,
          keyboardType: TextInputType.number,
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.digitsOnly,
          ],
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
            labelText: '持股数量（股）',
            hintText: '如 800',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey<String>('holding-cost-field'),
          controller: _costController,
          enabled: !_isRecognizing,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          ],
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _handleRecognize(),
          decoration: const InputDecoration(
            labelText: '成本价（选填）',
            hintText: '如 7.55',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          '点击“识别股票”后将查询实时行情并进入确认页。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (_errorText != null) ...<Widget>[
          const SizedBox(height: 12),
          _ErrorBanner(message: _errorText!),
        ],
      ],
    );
  }

  Widget _buildConfirmContent(ThemeData theme) {
    final quote = _quote!;
    final changeColor = _changeColor(quote.changePercent);
    final changeText = _signedPercent(quote.changePercent);
    final estimatedValue = quote.currentPrice * _shares;
    final costText = _costPrice == null
        ? '未填写'
        : _costPrice!.toStringAsFixed(2);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _InfoRow(label: '名称', value: quote.name),
        _InfoRow(label: '市场代码', value: quote.fullSymbol),
        _InfoRow(label: '当前现价', value: quote.currentPrice.toStringAsFixed(2)),
        _InfoRow(label: '涨跌幅', value: changeText, valueColor: changeColor),
        _InfoRow(label: '持股数量', value: '$_shares 股'),
        _InfoRow(label: '成本价', value: costText),
        const Divider(height: 24),
        _InfoRow(
          label: '预估持仓市值',
          value: '¥${_moneyFormat.format(estimatedValue)}',
          emphasize: true,
        ),
        const SizedBox(height: 8),
        Text(
          '现价 × 持股数量，请确认信息无误后添加。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (_errorText != null) ...<Widget>[
          const SizedBox(height: 12),
          _ErrorBanner(message: _errorText!),
        ],
      ],
    );
  }

  static String _signedPercent(double value) {
    final sign = value > 0 ? '+' : '';
    return '$sign${value.toStringAsFixed(2)}%';
  }
}

class _ButtonProgress extends StatelessWidget {
  const _ButtonProgress({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: 8),
        Text(label),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(
            Icons.error_outline,
            size: 18,
            color: colorScheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: colorScheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
    this.valueColor,
    this.emphasize = false,
  });

  final String label;
  final String value;
  final Color? valueColor;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final valueStyle =
        (emphasize ? theme.textTheme.titleMedium : theme.textTheme.bodyMedium)
            ?.copyWith(
              fontWeight: emphasize ? FontWeight.w600 : FontWeight.w500,
              color: valueColor,
            );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(value, textAlign: TextAlign.right, style: valueStyle),
          ),
        ],
      ),
    );
  }
}
