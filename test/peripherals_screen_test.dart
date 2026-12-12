import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/screens/peripherals_screen.dart';

void main() {
  testWidgets(
    'peripheral page shows battery and sends the selected side only',
    (tester) async {
      const channel = MethodChannel('remote_control/redmi_buds');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final writes = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'permission') return true;
        if (call.method == 'setGesture') writes.add(call.arguments);
        return {
          'leftBattery': 88,
          'rightBattery': 91,
          'caseBattery': null,
          'firmware': '3.0.3.4',
          'gestures': [
            {
              'id': 'single',
              'left': 1,
              'right': 4,
              'actions': [8, 1, 4],
            },
          ],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(const MaterialApp(home: RedmiBudsScreen()));
      await tester.tap(find.text('Read earbud settings'));
      await tester.pumpAndSettle();
      expect(find.text('88%'), findsOneWidget);
      expect(find.text('91%'), findsOneWidget);
      expect(find.text('Unavailable'), findsOneWidget);
      expect(find.text('Play / pause'), findsOneWidget);
      await tester.tap(find.text('Right earbud'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Volume up'));
      await tester.tap(find.text('Volume up'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('None'));
      await tester.pumpAndSettle();
      expect(writes, [
        {'gesture': 'single', 'side': 'right', 'value': 8},
      ]);
    },
  );
}
