import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/services/preferences_service.dart';
import '../data/support_models.dart';
import '../data/support_repository.dart';

/// Why the chat is showing a notice rather than carrying on as normal.
enum SupportProblem {
  /// 429: too many messages too fast. Never retried on its own.
  slowDown,

  /// 503: the support platform itself cannot be reached, so nothing sent
  /// now is saved anywhere. The phone number is offered at once. (An
  /// assistant that is merely down is the server's business: it still takes
  /// the message and hands it to a person.)
  unreachable,
}

/// A small note inside the chat about one thing that did not work. The chat
/// itself carries on: the customer can still type.
enum SupportNotice {
  /// 404 on picking an order: it is not on this customer's account.
  orderNotFound,

  /// 503 on picking an order, after one quiet retry: the order system could
  /// not be asked just now. Not the chat being down.
  orderLookupDown,
}

/// What came of picking an order from a `select_order` button.
enum OrderPick {
  /// Sent; the answer about it is on its way.
  sent,

  /// Not this customer's order (404). Shown as a [SupportNotice].
  notFound,

  /// The thread had already closed (409). The chat now shows it closed,
  /// with "Start a new chat".
  closed,

  /// The order system could not be reached (503), even on a second try.
  /// Shown as a [SupportNotice].
  unavailable,

  /// Anything else: offline, too fast, or a refusal with no better word.
  failed,
}

/// The support thread: what is on screen, what is still on its way, and the
/// one poll that runs while — and only while — a reply is being written.
class SupportController extends ChangeNotifier {
  SupportController({
    required PreferencesService preferences,
    SupportRepository? repository,
    this.isDemo = false,
  })  : _preferences = preferences,
        _repository = repository,
        _keptOpenAfter = preferences.supportKeptOpenAfter {
    _restore();
  }

  final PreferencesService _preferences;
  final SupportRepository? _repository;

  /// Answers come from [DemoSupportRepository], and the chat says so.
  final bool isDemo;

  /// How often to ask for the reply, and for how long. The answer cannot
  /// come faster; a dead job must not keep a phone polling all evening.
  static const Duration pollEvery = Duration(seconds: 2);
  static const int pollLimit = 15; // 15 × 2 s = 30 s

  /// The thread kept on the phone never grows past this.
  static const int keepMessages = 200;

  bool get isEnabled => _repository != null;

  SupportConversation? _thread;
  SupportConversation? get thread => _thread;
  List<SupportMessage> get messages =>
      _thread?.messages ?? const <SupportMessage>[];

  SupportEntry _entry = const SupportEntry();
  SupportEntry get entry => _entry;

  /// The support platform cannot be reached: the chat leads with a person
  /// and the phone number.
  bool get isUnavailable => !_entry.available;

  bool _loading = false;
  bool get isLoading => _loading;

  /// The last attempt to reach the server failed for want of a network:
  /// the thread on screen is the phone's copy, to read but not to add to.
  bool _offline = false;
  bool get isOffline => _offline;

  bool _busy = false;
  bool get isBusy => _busy;

  /// A reply is being written: the assistant shows as typing.
  bool _waiting = false;
  bool get isWaiting => _waiting;

  /// Waited the full 30 seconds and nothing came.
  bool _timedOut = false;
  bool get replyTimedOut => _timedOut;

  /// A person owns the thread (`status: handed_over`). Nothing answers
  /// automatically: no typing, no timeout, just a quiet note that the team
  /// will reply. The customer keeps writing; their messages reach the agent.
  bool get isHandedOver =>
      _thread?.status == ConversationStatus.handedOver;

  SupportProblem? _problem;
  SupportProblem? get problem => _problem;

  SupportNotice? _notice;
  SupportNotice? get notice => _notice;

  /// Put aside once read, or by the next thing that works.
  void dismissNotice() {
    if (_notice == null) return;
    _notice = null;
    notifyListeners();
  }

  /// How long to wait before asking once more after a 503 on picking an
  /// order. A test sets it to nothing.
  @visibleForTesting
  Duration orderRetryDelay = const Duration(seconds: 2);

  /// An order pick is on its way, so a second tap on a button does nothing.
  bool _picking = false;
  bool _disposed = false;

  String get draft => _preferences.supportDraft;

  Timer? _poller;
  int _polls = 0;

  // ---------------------------------------------------------------------------
  // The bubble

  Future<void> loadEntry() async {
    final SupportRepository? repository = _repository;
    if (repository == null) return;
    try {
      _entry = await repository.entry();
      notifyListeners();
    } on Object {
      // The bubble works without a count; a failed read is not worth a word.
    }
  }

  // ---------------------------------------------------------------------------
  // The thread

  /// Opens the customer's thread, starting one if none is open. [orderId] is
  /// what lets the assistant start out knowing which order this is about.
  Future<void> open({int? orderId, String? language}) async {
    final SupportRepository? repository = _repository;
    if (repository == null) return;
    _loading = true;
    _problem = null;
    _notice = null;
    // Opening reads it.
    _entry = SupportEntry(
      label: _entry.label,
      hasOpenThread: _entry.hasOpenThread,
      available: _entry.available,
    );
    notifyListeners();
    try {
      // Starting (or reopening) the thread marks it read on the server too:
      // one call clears the badge.
      final SupportConversation fresh =
          await repository.start(orderId: orderId, language: language);
      _adopt(fresh);
      _offline = false;
      _entry = SupportEntry(label: _entry.label, hasOpenThread: true);
      if (fresh.pendingReply && !fresh.isClosed) _startWaiting();
    } on ApiException catch (error) {
      _offline = error.kind == ApiErrorKind.network;
      if (error.statusCode == 503) _problem = SupportProblem.unreachable;
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  /// The chip tapped on each answer, by message id. Drawn as selected, with
  /// the answer's other chips switched off, so a customer can see their tap
  /// registered and cannot pick a second order by accident.
  final Map<String, String> _chosen = <String, String>{};

  String? chosenOn(String messageId) => _chosen[messageId];

  void choose(String messageId, String chip) {
    _chosen[messageId] = chip;
    notifyListeners();
  }

  /// Puts the answer's chips back, when what the tap started did not go
  /// through and the customer needs to try again.
  void unchoose(String messageId) {
    if (_chosen.remove(messageId) != null) notifyListeners();
  }

  /// The thread's language as the server has it now. Read fresh from every
  /// response rather than fixed when the chat opened: writing in Tamil script
  /// switches the thread to Tamil on the server.
  String? get language => _thread?.language;

  void _takeLanguage(String? language) {
    final SupportConversation? thread = _thread;
    if (language == null || thread == null || thread.language == language) {
      return;
    }
    _thread = thread.copyWith(language: language);
    _persist();
    notifyListeners();
  }

  /// Leaves a thread that is waiting for a person and goes back to the
  /// assistant. A handed-over thread is reused every time the chat opens, so
  /// without this a customer nobody answers has no way back.
  ///
  /// Closes it on the server first; if that fails because it is already
  /// closed, or at all, a fresh one is started anyway: the customer asked
  /// for a new chat, and the old one is out of their hands either way.
  Future<void> startOverFromHandover({int? orderId, String? language}) async {
    final SupportRepository? repository = _repository;
    final SupportConversation? thread = _thread;
    if (repository == null || thread == null || _busy) return;
    _busy = true;
    notifyListeners();
    try {
      await repository.close(thread.id);
    } on ApiException {
      // Already closed (409) or unreachable: start fresh regardless.
    } finally {
      _busy = false;
    }
    await startNew(orderId: orderId, language: language);
  }

  /// A new thread once the last one was closed.
  Future<void> startNew({int? orderId, String? language}) async {
    _stopWaiting();
    _thread = null;
    _notice = null;
    _timedOut = false;
    _noteLastMessage(live: true);
    await _persist();
    await open(orderId: orderId, language: language);
  }

  Future<void> saveDraft(String text) => _preferences.saveSupportDraft(text);

  /// Puts the message on screen at once, marked as sending, then sends it.
  Future<void> send(String text) async {
    final String content = text.trim();
    final SupportConversation? thread = _thread;
    if (content.isEmpty || thread == null || thread.isClosed) return;
    final String clientId = newClientId();
    final SupportMessage local = SupportMessage(
      id: clientId,
      clientId: clientId,
      sender: SupportSender.customer,
      content: content,
      createdAt: DateTime.now(),
      state: DeliveryState.sending,
    );
    _setMessages(<SupportMessage>[...messages, local]);
    await _preferences.saveSupportDraft('');
    await _deliver(local);
  }

  /// Sends a message that did not get through, with the same `client_id`
  /// so the server can tell a retry from a second question.
  Future<void> retry(SupportMessage message) async {
    if (message.state != DeliveryState.failed) return;
    _replace(message.clientId, message.copyWith(state: DeliveryState.sending));
    await _deliver(message.copyWith(state: DeliveryState.sending));
  }

  Future<void> _deliver(SupportMessage local) async {
    final SupportRepository repository = _repository!;
    final SupportConversation thread = _thread!;
    try {
      final SupportSent sent = await repository.send(
        thread.id,
        content: local.content,
        clientId: local.clientId!,
      );
      // Our `client_id` stays on the saved copy even if the server's echo
      // leaves it out: "Try again" must resend under the same one, so the
      // server can tell a retry from a second question.
      _replace(
        local.clientId,
        sent.message.copyWith(
          state: DeliveryState.sent,
          clientId: local.clientId,
        ),
      );
      _takeLanguage(sent.language);
      _offline = false;
      _notice = null;
      if (_problem == SupportProblem.slowDown) _problem = null;
      _awaitReplyIf(sent.pendingReply);
    } on ApiException catch (error) {
      _replace(local.clientId, local.copyWith(state: DeliveryState.failed));
      _offline = error.kind == ApiErrorKind.network;
      if (error.kind == ApiErrorKind.tooManyRequests) {
        _problem = SupportProblem.slowDown;
      } else if (error.statusCode == 503) {
        _problem = SupportProblem.unreachable;
      }
      notifyListeners();
    }
  }

  /// "Try again" after no answer came: asks again. The last unanswered
  /// question goes again with its own `client_id`; the server does not store
  /// it twice, but with nothing in flight and nothing answering it, it
  /// queues the answer again — which covers a worker that died mid-job and
  /// left no failure behind.
  Future<void> askAgain() async {
    final SupportRepository? repository = _repository;
    final SupportConversation? thread = _thread;
    if (repository == null || thread == null) return;
    final SupportMessage? question = _unanswered();
    if (question == null || question.clientId == null) {
      _startWaiting();
      return;
    }
    _timedOut = false;
    _waiting = true;
    notifyListeners();
    try {
      final SupportSent sent = await repository.send(
        thread.id,
        content: question.content,
        clientId: question.clientId!,
      );
      _offline = false;
      _awaitReplyIf(sent.pendingReply);
    } on ApiException catch (error) {
      // The question itself is saved; only the asking again failed.
      _waiting = false;
      _timedOut = true;
      _offline = error.kind == ApiErrorKind.network;
      if (error.kind == ApiErrorKind.tooManyRequests) {
        _problem = SupportProblem.slowDown;
      } else if (error.statusCode == 503) {
        _problem = SupportProblem.unreachable;
      }
      notifyListeners();
    }
  }

  /// The customer's last saved question, if nothing has answered it since.
  SupportMessage? _unanswered() {
    for (final SupportMessage message in messages.reversed) {
      if (!message.isMine) return null;
      if (message.state == DeliveryState.sent) return message;
    }
    return null;
  }

  /// The customer picked one of their live orders from a `select_order`
  /// button. The answer about it is waited for as after a message.
  ///
  /// A 503 here is the order system, not the chat: the thread still works,
  /// so it is asked once more after a moment, and then left as a small note
  /// while the customer carries on typing.
  Future<OrderPick> selectOrder(int orderId) async {
    final SupportRepository? repository = _repository;
    final SupportConversation? thread = _thread;
    if (repository == null || thread == null || thread.isClosed) {
      return OrderPick.failed;
    }
    if (_picking) return OrderPick.sent;
    _picking = true;
    _notice = null;
    try {
      for (int attempt = 0;; attempt++) {
        try {
          final SupportPoll poll =
              await repository.selectOrder(thread.id, orderId);
          _takeLanguage(poll.language);
          if (poll.messages.isNotEmpty) _merge(poll.messages);
          _offline = false;
          if (poll.pendingReply != false) _startWaiting();
          return OrderPick.sent;
        } on ApiException catch (error) {
          if (error.statusCode == 503 && attempt == 0) {
            await Future<void>.delayed(orderRetryDelay);
            if (_disposed) return OrderPick.failed;
            continue;
          }
          return _orderRefused(error, thread);
        }
      }
    } finally {
      _picking = false;
      if (!_disposed) notifyListeners();
    }
  }

  OrderPick _orderRefused(ApiException error, SupportConversation thread) {
    _offline = error.kind == ApiErrorKind.network;
    switch (error.statusCode) {
      case 404:
        _notice = SupportNotice.orderNotFound;
        return OrderPick.notFound;
      case 409:
        // Closed on the server since the button was drawn.
        _stopWaiting();
        if (_thread?.id == thread.id) {
          _thread = _thread?.copyWith(
            status: ConversationStatus.closed,
            pendingReply: false,
          );
          _persist();
        }
        return OrderPick.closed;
      case 503:
        _notice = SupportNotice.orderLookupDown;
        return OrderPick.unavailable;
    }
    if (error.kind == ApiErrorKind.tooManyRequests) {
      _problem = SupportProblem.slowDown;
    }
    return OrderPick.failed;
  }

  /// Asks for a person: a ticket, not a live chat. The words that come back
  /// are the server's promise and are shown exactly as written.
  Future<String?> handover() async {
    final SupportRepository? repository = _repository;
    final SupportConversation? thread = _thread;
    if (repository == null || thread == null || _busy) return null;
    _busy = true;
    notifyListeners();
    try {
      final SupportHandover result = await repository.handover(thread.id);
      _stopWaiting();
      _timedOut = false;
      try {
        // The thread as the server now has it, its note included.
        _adopt(await repository.conversation(thread.id));
      } on ApiException {
        _thread = _thread?.copyWith(status: result.status);
        _setMessages(<SupportMessage>[
          ...messages,
          SupportMessage(
            id: 'local-${DateTime.now().microsecondsSinceEpoch}',
            sender: SupportSender.system,
            content: result.systemMessage,
            createdAt: DateTime.now(),
          ),
        ]);
      }
      return result.systemMessage;
    } on ApiException {
      return null;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// The customer marks it solved. The composer gives way to "Start a new
  /// chat".
  Future<bool> close() async {
    final SupportRepository? repository = _repository;
    final SupportConversation? thread = _thread;
    if (repository == null || thread == null || _busy) return false;
    _busy = true;
    notifyListeners();
    try {
      await repository.close(thread.id);
      _stopWaiting();
      _thread = _thread?.copyWith(status: ConversationStatus.closed);
      await _persist();
      return true;
    } on ApiException {
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Thumbs on an answer. Shown at once; put back if the server refuses.
  Future<void> rate(SupportMessage message, String value) async {
    final SupportRepository? repository = _repository;
    if (repository == null || message.sender != SupportSender.ai) return;
    final String? before = message.feedback;
    _replaceById(message.id, message.copyWith(feedback: value));
    try {
      await repository.feedback(message.id, value);
    } on ApiException {
      _replaceById(
        message.id,
        SupportMessage(
          id: message.id,
          sender: message.sender,
          content: message.content,
          createdAt: message.createdAt,
          actions: message.actions,
          card: message.card,
          spoken: message.spoken,
          feedback: before,
        ),
      );
    }
  }

  /// Signed out or deleted: the conversation leaves with the customer.
  Future<void> clear() async {
    _stopWaiting();
    _thread = null;
    _keptOpenAfter = null;
    _noteLastMessage(live: true);
    _chosen.clear();
    _entry = const SupportEntry();
    _offline = false;
    _timedOut = false;
    _problem = null;
    _notice = null;
    await _preferences.clearSupport();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Waiting for the reply

  /// Waits for an automated reply only when one is coming: `pending_reply`
  /// true, or unsaid by an older server. False, or a person owning the
  /// thread, means nothing will arrive on its own, so there is nothing to
  /// wait for and nothing to call too long.
  void _awaitReplyIf(bool? pendingReply) {
    if (pendingReply == false || isHandedOver) {
      _stopWaiting();
      _timedOut = false;
      notifyListeners();
      return;
    }
    _startWaiting();
  }

  void _startWaiting() {
    if (isHandedOver) {
      _stopWaiting();
      _timedOut = false;
      notifyListeners();
      return;
    }
    _waiting = true;
    _timedOut = false;
    // A new question earns a fresh 30 seconds.
    _polls = 0;
    _poller ??= Timer.periodic(pollEvery, (_) => _poll());
    notifyListeners();
  }

  void _stopWaiting() {
    _poller?.cancel();
    _poller = null;
    _waiting = false;
  }

  bool _polling = false;

  Future<void> _poll() async {
    final SupportRepository? repository = _repository;
    final SupportConversation? thread = _thread;
    if (repository == null || thread == null) return _stopWaiting();
    if (_polling) return;
    _polling = true;
    _polls++;
    try {
      final SupportPoll poll =
          await repository.messagesAfter(thread.id, afterId: _lastServerId());
      final List<SupportMessage> arrived = poll.messages;
      _takeLanguage(poll.language);
      _offline = false;
      if (arrived.isNotEmpty) _merge(arrived);
      final bool replied = arrived.any((SupportMessage m) => !m.isMine);
      if (replied && poll.pendingReply != true) {
        _stopWaiting();
        notifyListeners();
        return;
      }
      if (replied) {
        // An answer came and another is still being written, to a second
        // question: keep the dots, with a fresh 30 seconds for it.
        _polls = 0;
      } else if (poll.pendingReply == false) {
        // Nothing is being written and nothing is coming: stop, quietly.
        // This is not a failure, so it is not called one.
        _stopWaiting();
        _timedOut = false;
        notifyListeners();
        return;
      }
    } on ApiException {
      // A missed poll is not a failed reply; the next one tries again.
    } finally {
      _polling = false;
    }
    if (_waiting && _polls >= pollLimit) {
      _stopWaiting();
      _timedOut = true;
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // "Did that sort it out?"
  //
  // Threads never close themselves: a customer whose order turned up just
  // stops writing, and the thread waits in the agents' queue looking like
  // someone still in need. After a silence the chat asks, in a row in the
  // thread, and "Yes" closes it.

  /// `support.idle_prompt_seconds` from the app config, handed over by the
  /// screen. Null: never ask. The app keeps no number of its own.
  Duration? _idleAfter;

  /// The last message, by [_messageKey]: the silence is counted from it,
  /// whoever wrote it.
  String? _silenceAfter;

  /// When that silence began, on this phone's clock: when the message
  /// arrived or was sent, or for one read with the thread, when it was
  /// written.
  DateTime? _silentSince;

  /// The silence after this message has run its full length.
  String? _settledDueAfter;

  /// The customer answered "I still need help" after this message, so this
  /// silence is not asked about again.
  String? _keptOpenAfter;

  Timer? _idleTimer;

  /// Sets how long a silence lasts before the chat asks whether the thread
  /// is settled. Never notifies on its own, so it is safe to call while
  /// the screen is being built.
  void askAfterSilence(Duration? after) {
    if (after == _idleAfter) return;
    _idleAfter = after;
    _settledDueAfter = null;
    _armIdle();
  }

  /// "Did that sort it out?" is showing. Asked once per silence and left in
  /// place if ignored, until either side next writes. Never on a thread a
  /// person owns: they were just promised a reply. Never while a question
  /// is unanswered either; that is the timeout's business.
  bool get asksIfSettled {
    final SupportConversation? thread = _thread;
    final String? last = _silenceAfter;
    if (_idleAfter == null || thread == null || last == null) return false;
    if (_settledDueAfter != last || _keptOpenAfter == last) return false;
    if (thread.status != ConversationStatus.open) return false;
    if (_waiting || _timedOut || _offline || isUnavailable) return false;
    final List<SupportMessage> all = messages;
    if (all.last.state != DeliveryState.sent) return false;
    // Something has been answered: there is something to have sorted out.
    return all.any((SupportMessage m) => m.isReply);
  }

  /// "I still need help": the row goes, and this silence is not asked about
  /// again, even after a restart. The next message starts a new one.
  Future<void> keepOpen() async {
    final String? last = _silenceAfter;
    if (last == null) return;
    _keptOpenAfter = last;
    notifyListeners();
    await _preferences.saveSupportKeptOpenAfter(last);
  }

  /// A customer's message keeps its `client_id` once the server has saved
  /// it, so being saved is not counted as a new message.
  static String _messageKey(SupportMessage message) =>
      message.clientId ?? message.id;

  /// Called after every change to the thread. A new last message, from
  /// either side, starts the silence again.
  void _noteLastMessage({required bool live}) {
    final List<SupportMessage> all = messages;
    final String? key = all.isEmpty ? null : _messageKey(all.last);
    if (key == _silenceAfter) return;
    _silenceAfter = key;
    _settledDueAfter = null;
    final DateTime now = DateTime.now();
    if (key == null) {
      _silentSince = null;
    } else if (live || all.last.createdAt.isAfter(now)) {
      _silentSince = now;
    } else {
      _silentSince = all.last.createdAt;
    }
    _armIdle();
  }

  void _armIdle() {
    _idleTimer?.cancel();
    _idleTimer = null;
    final Duration? after = _idleAfter;
    final String? key = _silenceAfter;
    final DateTime? since = _silentSince;
    if (after == null || key == null || since == null) return;
    final Duration left = since.add(after).difference(DateTime.now());
    _idleTimer = Timer(left.isNegative ? Duration.zero : left, () {
      _idleTimer = null;
      if (_disposed || _silenceAfter != key) return;
      _settledDueAfter = key;
      notifyListeners();
    });
  }

  // ---------------------------------------------------------------------------
  // Keeping the thread

  String? _lastServerId() {
    for (final SupportMessage message in messages.reversed) {
      if (message.state == DeliveryState.sent &&
          !message.id.startsWith('local-') &&
          message.id != message.clientId) {
        return message.id;
      }
    }
    return null;
  }

  /// The server's thread, keeping anything of the customer's it has not got
  /// yet (a message that failed to send stays where it was, with its retry).
  void _adopt(SupportConversation fresh) {
    final Set<String?> saved = fresh.messages
        .map((SupportMessage m) => m.clientId)
        .where((String? id) => id != null)
        .toSet();
    final List<SupportMessage> unsent = <SupportMessage>[
      if (_thread?.id == fresh.id)
        for (final SupportMessage m in messages)
          if (m.state != DeliveryState.sent && !saved.contains(m.clientId)) m,
    ];
    // The `client_id` each of ours was sent under, for a server copy that
    // leaves it out.
    final Map<String, String> sentAs = <String, String>{
      if (_thread?.id == fresh.id)
        for (final SupportMessage m in messages)
          if (m.clientId case final String clientId) m.id: clientId,
    };
    _thread = fresh.copyWith(messages: <SupportMessage>[
      for (final SupportMessage m in fresh.messages)
        m.clientId == null && sentAs[m.id] != null
            ? m.copyWith(clientId: sentAs[m.id])
            : m,
      ...unsent,
    ]);
    _noteLastMessage(live: false);
    _persist();
  }

  void _merge(List<SupportMessage> arrived) {
    final List<SupportMessage> next = List<SupportMessage>.of(messages);
    for (final SupportMessage message in arrived) {
      final int sameId = next.indexWhere((SupportMessage m) => m.id == message.id);
      final int sameClient = message.clientId == null
          ? -1
          : next.indexWhere((SupportMessage m) => m.clientId == message.clientId);
      if (sameId >= 0) {
        // The server's copy, keeping the `client_id` we sent it under.
        next[sameId] = message.copyWith(clientId: next[sameId].clientId);
      } else if (sameClient >= 0) {
        next[sameClient] = message;
      } else {
        next.add(message);
      }
    }
    _setMessages(next);
  }

  void _replace(String? clientId, SupportMessage message) {
    final int at =
        messages.indexWhere((SupportMessage m) => m.clientId == clientId);
    if (at < 0) return;
    final List<SupportMessage> next = List<SupportMessage>.of(messages);
    next[at] = message;
    _setMessages(next);
  }

  void _replaceById(String id, SupportMessage message) {
    final int at = messages.indexWhere((SupportMessage m) => m.id == id);
    if (at < 0) return;
    final List<SupportMessage> next = List<SupportMessage>.of(messages);
    next[at] = message;
    _setMessages(next);
  }

  void _setMessages(List<SupportMessage> next) {
    final SupportConversation? thread = _thread;
    if (thread == null) return;
    _thread = thread.copyWith(
      messages: next.length > keepMessages
          ? next.sublist(next.length - keepMessages)
          : next,
    );
    _noteLastMessage(live: true);
    _persist();
    notifyListeners();
  }

  void _restore() {
    final String? raw = _preferences.supportThreadJson;
    if (raw == null) return;
    try {
      final Object? json = jsonDecode(raw);
      if (json is Map<String, dynamic>) {
        _thread = SupportConversation.fromJson(json);
        _noteLastMessage(live: false);
      }
    } on FormatException {
      // A corrupt copy is no thread at all; the server has the real one.
    }
  }

  Future<void> _persist() async {
    final SupportConversation? thread = _thread;
    if (thread == null) {
      await _preferences.forgetSupportThread();
      return;
    }
    await _preferences.saveSupportThreadJson(jsonEncode(thread.toJson()));
  }

  @override
  void dispose() {
    _disposed = true;
    _stopWaiting();
    _idleTimer?.cancel();
    super.dispose();
  }
}
