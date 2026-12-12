// Added by Polyglot Contributors (2026): explicit click-to-focus and IME isolation tests (Apache-2.0)

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_cef/webview_cef.dart';

const int _browserId = 11;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('webview_cef');
  final List<MethodCall> calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return call.method == 'create' ? <int>[_browserId, 1] : null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  List<bool> focusChanges() => calls
      .where((MethodCall c) => c.method == 'setClientFocus')
      .map((MethodCall c) => (c.arguments as List<dynamic>)[1] as bool)
      .toList();

  testWidgets(
    'WebView does not autofocus on mount, does not steal TextField focus on page autofocus, and only focuses on direct click',
    (WidgetTester tester) async {
      late final WebViewController controller;
      await tester.runAsync(() async {
        await WebviewManager().initialize();
        controller = WebviewManager().createWebView();
        await controller.initialize('https://example.com');
      });

      final textController = TextEditingController();
      final textFocus = FocusNode();
      addTearDown(() {
        textController.dispose();
        textFocus.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: textController,
                    focusNode: textFocus,
                    autofocus: true,
                  ),
                ),
                Expanded(child: controller.webviewWidget),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Mounting WebView alongside an active TextField must NOT steal focus.
      expect(textFocus.hasFocus, isTrue);
      expect(focusChanges(), isNot(contains(true)));

      // A webpage firing onFocusedNodeChangeMessage(true) while unfocused must
      // NOT steal Flutter focus or TextInput from the TextField.
      controller.onFocusedNodeChangeMessage?.call(true);
      await tester.pump();
      expect(textFocus.hasFocus, isTrue);
      expect(focusChanges(), isNot(contains(true)));

      // Typing into the TextField still works cleanly.
      await tester.enterText(find.byType(TextField), 'hello polyglot');
      expect(textController.text, 'hello polyglot');

      calls.clear();

      // Directly clicking inside the WebView viewport focuses CEF.
      await tester.tap(find.byType(WebView));
      await tester.pump();
      expect(textFocus.hasFocus, isFalse);
      expect(focusChanges(), contains(true));

      calls.clear();

      // Clicking back into the TextField immediately blurs CEF.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(textFocus.hasFocus, isTrue);
      expect(focusChanges(), contains(false));
    },
  );

  testWidgets('unmounting a focused WebView clears native client focus',
      (WidgetTester tester) async {
    late final WebViewController controller;
    await tester.runAsync(() async {
      await WebviewManager().initialize();
      controller = WebviewManager().createWebView();
      await controller.initialize('https://example.com');
    });

    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: controller.webviewWidget)),
    );
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.byType(WebView));
    await tester.pump();
    expect(focusChanges(), contains(true));

    calls.clear();

    // Unmount the WebView widget without closing the controller yet.
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
    await tester.pump();
    expect(focusChanges(), contains(false));
  });
}
