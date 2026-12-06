import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:remvibe_terminal_flutter/src/terminal_clipboard_paste.dart';

void main() {
  test('ordinary Unicode paste is a single write', () async {
    final calls = <String>[];
    final count = await sendTerminalClipboardText(
      text: 'a😀é',
      send: (block) { calls.add(block); return null; },
      isSessionCurrent: () => true,
    );
    expect(calls, ['a😀é']);
    expect(count, 3);
  });

  test('normalizes CRLF and LF into exactly one terminal Enter', () async {
    final calls = <String>[];
    final count = await sendTerminalClipboardText(
      text: 'one\r\ntwo\nthree\rfour',
      send: (block) { calls.add(block); return null; },
      isSessionCurrent: () => true,
    );
    expect(calls, ['one\rtwo\rthree\rfour']);
    expect(count, calls.single.runes.length);
  });

  test('large paste has ordered blocks and never splits a Unicode scalar', () async {
    final text = List.filled(3000, 'a😀é').join();
    final calls = <String>[];
    final count = await sendTerminalClipboardText(
      text: text,
      send: (block) async { calls.add(block); },
      isSessionCurrent: () => true,
    );
    expect(calls.length, greaterThan(1));
    expect(calls.every((block) => utf8.encode(block).length <= 4096), isTrue);
    expect(calls.join(), text);
    expect(count, text.runes.length);
  });

  test('stops between blocks when the terminal session changes', () async {
    final calls = <String>[];
    await expectLater(
      sendTerminalClipboardText(
        text: 'abcdefghijkl',
        send: (block) async { calls.add(block); },
        isSessionCurrent: () => calls.isEmpty,
        maximumBlockBytes: 4,
      ),
      throwsStateError,
    );
    expect(calls, ['abcd']);
  });

  test('no write for empty text or invalid block capacity', () async {
    final calls = <String>[];
    expect(await sendTerminalClipboardText(
      text: '',
      send: (block) { calls.add(block); return null; },
      isSessionCurrent: () => true,
    ), 0);
    await expectLater(
      sendTerminalClipboardText(
        text: 'hello',
        send: (block) { calls.add(block); return null; },
        isSessionCurrent: () => true,
        maximumBlockBytes: 3,
      ),
      throwsArgumentError,
    );
    expect(calls, isEmpty);
  });
}
