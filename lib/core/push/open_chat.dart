import 'dart:async';

/// The order whose chat is on screen, if any, so a message for it does not
/// also drop down as a notification over the conversation it belongs to.
///
/// The server always pushes a chat message; leaving out the one for the
/// thread already being read is the app's job. That push instead nudges the
/// open chat to read the thread at once, rather than at its next poll.
///
/// Android only in effect: there the app draws its own notifications while
/// it is open. On iOS the system presents a foreground banner itself, and
/// cannot be told to skip one thread.
abstract final class OpenChat {
  static String? _orderId;
  static final StreamController<void> _nudges =
      StreamController<void>.broadcast();

  /// The order whose chat is on screen.
  static String? get orderId => _orderId;

  static void opened(String orderId) => _orderId = orderId;

  /// Forgets [orderId] unless another chat has opened since.
  static void closed(String orderId) {
    if (_orderId == orderId) _orderId = null;
  }

  /// A chat push arrived for the thread on screen.
  static Stream<void> get nudges => _nudges.stream;

  /// True when [data] is a chat push for the thread on screen, which then
  /// gets a nudge instead of a notification.
  static bool absorbs(Map<String, Object?> data) {
    final String type = '${data['type'] ?? ''}'.trim().toLowerCase();
    final String id = '${data['order_id'] ?? ''}'.trim();
    if (type != 'order.chat' || id.isEmpty || id != _orderId) return false;
    _nudges.add(null);
    return true;
  }
}
