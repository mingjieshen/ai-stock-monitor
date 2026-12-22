import 'dart:async';

import 'package:ai_stock_monitor/features/splash/splash_gate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('poster shows while bootstrap runs, then fades into child',
      (tester) async {
    final completer = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: SplashGate(
          bootstrap: () => completer.future,
          child: const Text('主界面'),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('主界面'), findsNothing);

    completer.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(find.text('主界面'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('bootstrap errors do not block the main UI', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SplashGate(
          bootstrap: () async => throw Exception('boom'),
          child: const Text('主界面'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(find.text('主界面'), findsOneWidget);
  });
}
