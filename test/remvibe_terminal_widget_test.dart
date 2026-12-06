import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm2/xterm.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remvibe_terminal/remvibe_terminal.dart';
import 'package:remvibe_terminal_flutter/remvibe_terminal_flutter.dart';

final class _FakeHandler implements TerminalHandler {
  _FakeHandler(this.terminalId);

  @override
  final String terminalId;

  final Map<TerminalHandlerRegistration,
      ({TerminalStateCallback? state, TerminalStreamCallback? stream})>
      subscriptions = {};

  int unregisterCalls = 0;
  int detachCalls = 0;
  int inputCalls = 0;
  int interruptCalls = 0;
  int resizeCalls = 0;

  @override
  TerminalHandlerRegistration registerHandler({
    TerminalStateCallback? onTerminalState,
    TerminalStreamCallback? onTerminalStream,
    int afterSequence = 0,
  }) {
    final token = TerminalHandlerRegistration();
    subscriptions[token] =
        (state: onTerminalState, stream: onTerminalStream);
    return token;
  }

  @override
  Future<void> unregisterHandler(TerminalHandlerRegistration registration) async {
    unregisterCalls++;
    subscriptions.remove(registration);
  }

  void emitBytes(List<int> bytes, int sequence) {
    final event = TerminalStreamEvent.output(
      terminalId: terminalId,
      sequence: sequence,
      bytes: bytes,
    );
    for (final callback in subscriptions.values.toList()) {
      callback.stream?.call(this, event);
    }
  }

  void emitGap(int from, int to) {
    final event = TerminalStreamEvent.gap(
      terminalId: terminalId,
      fromSequence: from,
      toSequence: to,
    );
    for (final callback in subscriptions.values.toList()) {
      callback.stream?.call(this, event);
    }
  }

  void emitExit(int code) {
    final event = TerminalStateEvent(
      terminalId: terminalId,
      kind: TerminalStateEventKind.exited,
      timestampUtc: DateTime.utc(2026, 11, 21),
      commandState: TerminalCommandState.idle,
      controllerAttached: false,
      exitCode: code,
    );
    for (final callback in subscriptions.values.toList()) {
      callback.state?.call(this, event);
    }
  }

  @override
  Future<void> input(List<int> bytes) async {
    inputCalls++;
  }

  @override
  Future<void> resize({required int columns, required int rows}) async {
    resizeCalls++;
  }

  @override
  Future<void> interrupt() async {
    interruptCalls++;
  }

  @override
  Future<void> detach() async {
    detachCalls++;
  }
}

Widget _harness(Widget child) => MaterialApp(
  home: Scaffold(
    body: SizedBox(width: 900, height: 600, child: child),
  ),
);

void main() {
  testWidgets('right-click paste confirmation works in material_ui app',
      (tester) async {
    final handler = _FakeHandler('paste');
    final errors = <Object>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': 'echo hello'};
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(_harness(RemVibeTerminalWidget(
      handler: handler,
      autofocus: false,
      onError: errors.add,
    )));
    final terminal = find.byType(TerminalView);
    expect(terminal, findsOneWidget);
    final gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton,
    );
    await gesture.down(tester.getCenter(terminal));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(errors, isEmpty);
    expect(tester.takeException(), isNull);
    expect(find.text('Paste into terminal?'), findsOneWidget);
    expect(handler.inputCalls, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Paste into terminal?'), findsNothing);
    expect(handler.inputCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('two independent viewers on one PTY unregister separately',
      (tester) async {
    final handler = _FakeHandler('one');
    await tester.pumpWidget(_harness(Row(children: [
      Expanded(
        child: RemVibeTerminalWidget(
          key: const ValueKey('pane-a'),
          handler: handler,
          label: 'First pane',
          autofocus: false,
        ),
      ),
      Expanded(
        child: RemVibeTerminalWidget(
          key: const ValueKey('pane-b'),
          handler: handler,
          label: 'Second pane',
          readOnly: true,
          autofocus: false,
        ),
      ),
    ])));
    expect(handler.subscriptions, hasLength(2));
    expect(find.text('First pane'), findsOneWidget);
    expect(find.text('Second pane'), findsOneWidget);

    handler.emitBytes(utf8.encode('Shared output'), 1);
    await tester.pump();
    expect(tester.takeException(), isNull);

    final firstRegistration = handler.subscriptions.keys.first;
    // Keep the original Row -> Expanded -> widget element path unchanged.
    // Otherwise moving pane-a directly under SizedBox disposes *both*
    // original elements and creates a new pane-a, legitimately causing
    // two unregister calls instead of the one this test intends to verify.
    await tester.pumpWidget(_harness(Row(children: [
      Expanded(
        child: RemVibeTerminalWidget(
          key: const ValueKey('pane-a'),
          handler: handler,
          label: 'First pane',
          autofocus: false,
        ),
      ),
    ])));
    await tester.pump();
    expect(handler.subscriptions, hasLength(1));
    expect(handler.subscriptions.keys.single, same(firstRegistration));
    expect(handler.unregisterCalls, 1);
    expect(handler.detachCalls, 0);
    expect(find.text('First pane'), findsOneWidget);

    handler.emitBytes(utf8.encode('Still running'), 2);
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(handler.subscriptions, isEmpty);
    expect(handler.unregisterCalls, 2);
    expect(handler.detachCalls, 0);
  });

  testWidgets('read-only viewer disables interrupt without claiming control',
      (tester) async {
    final handler = _FakeHandler('read-only');
    await tester.pumpWidget(_harness(RemVibeTerminalWidget(
      handler: handler,
      label: 'Read-only',
      autofocus: false,
      readOnly: true,
    )));
    final button = tester.widget<IconButton>(find.byType(IconButton));
    expect(button.onPressed, isNull);
    expect(handler.inputCalls, 0);
    expect(handler.resizeCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(handler.detachCalls, 0);
  });

  testWidgets('reports missing frames and real exit once', (tester) async {
    final handler = _FakeHandler('gap');
    final exits = <int?>[];
    await tester.pumpWidget(_harness(RemVibeTerminalWidget(
      handler: handler,
      autofocus: false,
      onExit: exits.add,
    )));
    handler.emitGap(1, 4);
    handler.emitBytes(utf8.encode('after gap'), 5);
    await tester.pump();
    expect(
      find.text('Watching • incomplete output history (last gap 1–4)'),
      findsOneWidget,
    );

    handler.emitExit(7);
    handler.emitExit(7);
    await tester.pump();
    expect(exits, [7]);
    expect(find.textContaining('Exited: 7'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('gap-free ordered output has no incomplete-history warning',
      (tester) async {
    final handler = _FakeHandler('ordered');
    await tester.pumpWidget(_harness(RemVibeTerminalWidget(
      handler: handler,
      autofocus: false,
    )));

    handler.emitBytes(utf8.encode('first\r\n'), 1);
    handler.emitBytes(utf8.encode('second\r\n'), 2);
    await tester.pump();

    expect(find.text('Watching'), findsOneWidget);
    expect(find.textContaining('incomplete output history'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('implicit frame gap reports exact range and persists on exit',
      (tester) async {
    final handler = _FakeHandler('skipped');
    await tester.pumpWidget(_harness(RemVibeTerminalWidget(
      handler: handler,
      autofocus: false,
    )));

    handler.emitBytes(utf8.encode('first\r\n'), 1);
    handler.emitBytes(utf8.encode('third\r\n'), 3);
    handler.emitBytes(utf8.encode('fourth\r\n'), 4);
    await tester.pump();

    expect(
      find.text('Watching • incomplete output history (last gap 2–2)'),
      findsOneWidget,
    );
    handler.emitExit(7);
    await tester.pump();
    expect(
      find.text('Exited: 7 • incomplete output history (last gap 2–2)'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('split UTF-8 byte frames do not produce decoder errors',
      (tester) async {
    final handler = _FakeHandler('utf8');
    final errors = <Object>[];
    await tester.pumpWidget(_harness(RemVibeTerminalWidget(
      handler: handler,
      autofocus: false,
      onError: errors.add,
    )));
    final emoji = utf8.encode('😀');
    handler.emitBytes(emoji.sublist(0, 2), 1);
    handler.emitBytes(emoji.sublist(2), 2);
    await tester.pump();
    expect(errors, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('Linux PTY viewport accepts raw ANSI output without Windows mode',
      (tester) async {
    final handler = _FakeHandler('linux-bash');
    final errors = <Object>[];
    await tester.pumpWidget(_harness(RemVibeTerminalWidget(
      handler: handler,
      windowsPtyMode: false,
      label: 'Bash #1',
      autofocus: false,
      onError: errors.add,
    )));
    expect(find.text('Bash #1'), findsOneWidget);
    expect(handler.subscriptions, hasLength(1));

    handler.emitBytes(utf8.encode(
      '\x1b[32mRVTERM_REAL_LINUX_VIEWER\x1b[0m\r\n',
    ), 1);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(errors, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(handler.subscriptions, isEmpty);
    expect(handler.detachCalls, 0);
  });

}
