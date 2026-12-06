import 'dart:async';

/// Send normalized clipboard text in ordered UTF-8-sized blocks instead of
/// one Request per Unicode scalar. Keep the interactive PTY's CR convention
/// and check the viewer lifetime/control before every write. No artificial
/// character or newline delays.
Future<int> sendTerminalClipboardText({
  required String text,
  required Future<void>? Function(String block) send,
  required bool Function() isSessionCurrent,
  int maximumBlockBytes = 4096,
}) async {
  if (maximumBlockBytes < 4) {
    throw ArgumentError.value(maximumBlockBytes, 'maximumBlockBytes',
        'Must accommodate a complete Unicode scalar.');
  }

  final normalized = text.replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n').replaceAll('\n', '\r');
  final buffer = StringBuffer();
  var bytes = 0;
  var sent = 0;

  Future<void> flush() async {
    if (bytes == 0) return;
    if (!isSessionCurrent()) {
      throw StateError('Terminal session closed or changed during paste.');
    }
    final result = send(buffer.toString());
    if (result != null) await result;
    buffer.clear();
    bytes = 0;
  }

  for (final rune in normalized.runes) {
    final size = rune <= 0x7f ? 1 : rune <= 0x7ff ? 2 :
        rune <= 0xffff ? 3 : 4;
    if (bytes + size > maximumBlockBytes) await flush();
    buffer.writeCharCode(rune);
    bytes += size;
    sent++;
  }
  await flush();
  return sent;
}
