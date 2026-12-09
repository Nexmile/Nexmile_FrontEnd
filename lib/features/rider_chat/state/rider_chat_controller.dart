import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_exception.dart';
import '../../auth/data/auth_failure.dart';
import '../../support/data/support_models.dart' show newClientId;
import '../data/rider_chat_models.dart';
import '../data/rider_chat_repository.dart';

/// One order's chat with its delivery partner, for as long as the chat
/// screen is open.
///
/// Reads the thread once, then asks for anything newer every [pollEvery]
/// while the screen is up; a push brings the customer back when it is not.
/// A message shows the moment it is sent and is confirmed when the server
/// answers; one that fails stays on screen to be tried again with the same
/// `client_id`, so the partner never gets it twice.
class RiderChatController extends ChangeNotifier {
  RiderChatController({
    required RiderChatRepository repository,
    required this.orderId,
    this.pollEvery = const Duration(seconds: 4),
  }) : _repository = repository;

  final RiderChatRepository _repository;
  final int orderId;
  final Duration pollEvery;

  List<ChatMessage> _messages = <ChatMessage>[];
  bool _loading = false;
  bool _polling = false;
  bool _canSend = true;
  int? _seenUpTo;
  AuthFailure? _failure;
  String? _riderName;
  String? _riderPhone;
  String? _restaurantName;
  Timer? _timer;
  bool _disposed = false;

  /// Oldest first.
  List<ChatMessage> get messages => List<ChatMessage>.unmodifiable(_messages);
  bool get isLoading => _loading;
  bool get canSend => _canSend;

  /// Set when the first read failed and there is nothing to show.
  AuthFailure? get failure => _failure;
  String? get riderName => _riderName;
  String? get riderPhone => _riderPhone;
  String? get restaurantName => _restaurantName;

  /// Whether the partner has read [message], one of the customer's own.
  bool isSeen(ChatMessage message) {
    final int? id = message.id;
    final int? seen = _seenUpTo;
    return message.isMine && id != null && seen != null && id <= seen;
  }

  int? get _lastId {
    int? last;
    for (final ChatMessage m in _messages) {
      final int? id = m.id;
      if (id != null && (last == null || id > last)) last = id;
    }
    return last;
  }

  Future<void> open() async {
    _loading = true;
    _failure = null;
    _notify();
    try {
      _take(await _repository.messages(orderId), replace: true);
    } on ApiException catch (error) {
      _failure = authFailureFrom(error, validationFailure: AuthFailure.unknown);
    } finally {
      _loading = false;
      _notify();
    }
    _timer?.cancel();
    _timer = Timer.periodic(pollEvery, (_) => _poll());
  }

  /// Reads anything new now rather than at the next poll: a push said there
  /// is something.
  Future<void> refreshNow() => _poll();

  Future<void> _poll() async {
    if (_polling || _disposed) return;
    _polling = true;
    try {
      _take(await _repository.messages(orderId, afterId: _lastId));
      if (_failure != null) _failure = null;
      _notify();
    } on ApiException {
      // A dropped poll is not worth a visible error; the next one retries.
    } finally {
      _polling = false;
    }
  }

  void _take(ChatPage page, {bool replace = false}) {
    if (replace) {
      // Keep anything still on its way: the first read can cross a send.
      _messages = <ChatMessage>[
        ...page.messages,
        for (final ChatMessage m in _messages)
          if (m.id == null &&
              !page.messages.any((ChatMessage s) => s.clientId == m.clientId))
            m,
      ];
    } else {
      for (final ChatMessage incoming in page.messages) {
        final int same = _messages.indexWhere(
          (ChatMessage m) =>
              m.clientId == incoming.clientId ||
              (m.id != null && m.id == incoming.id),
        );
        if (same >= 0) {
          _messages[same] = incoming;
        } else {
          _messages.add(incoming);
        }
      }
    }
    _canSend = page.canSend;
    _seenUpTo = page.seenUpTo ?? _seenUpTo;
    _riderName = page.riderName ?? _riderName;
    _riderPhone = page.riderPhone ?? _riderPhone;
    _restaurantName = page.restaurantName ?? _restaurantName;
  }

  /// Sends [body], typed or a quick reply's text with its [quickReply] code.
  /// The server's own words for a refusal, if it refused; null otherwise.
  Future<String?> send(String body, {String? quickReply}) async {
    final String text = body.trim();
    if (text.isEmpty || !_canSend) return null;
    final ChatMessage local = ChatMessage(
      clientId: newClientId(),
      sender: ChatSender.customer,
      body: text,
      quickReply: quickReply,
      createdAt: DateTime.now(),
      delivery: ChatDelivery.sending,
    );
    _messages.add(local);
    _notify();
    return _deliver(local);
  }

  /// Sends a message that did not get through, with the same `client_id`.
  Future<String?> retry(ChatMessage message) async {
    if (message.delivery != ChatDelivery.failed || !_canSend) return null;
    final ChatMessage again = message.copyWith(delivery: ChatDelivery.sending);
    _replace(again);
    _notify();
    return _deliver(again);
  }

  Future<String?> _deliver(ChatMessage message) async {
    try {
      final ChatMessage sent = await _repository.send(
        orderId,
        body: message.body,
        clientId: message.clientId,
        quickReply: message.quickReply,
      );
      _replace(sent.copyWith(delivery: ChatDelivery.sent));
      return null;
    } on ApiException catch (error) {
      _replace(message.copyWith(delivery: ChatDelivery.failed));
      // 409: the chat closed while the customer was typing.
      if (error.statusCode == 409) _canSend = false;
      return error.isValidation || error.statusCode == 409
          ? error.message
          : null;
    } finally {
      _notify();
    }
  }

  void _replace(ChatMessage message) {
    final int at = _messages.indexWhere(
      (ChatMessage m) => m.clientId == message.clientId,
    );
    if (at >= 0) _messages[at] = message;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
