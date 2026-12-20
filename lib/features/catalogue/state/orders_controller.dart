import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_exception.dart';
import '../../auth/data/auth_failure.dart';
import '../data/order_models.dart';
import '../data/storefront_repository.dart';

/// Order history, one order's detail, and live tracking.
///
/// Tracking polls `GET /v1/orders/{id}/track`, which the API documents as
/// small and cheap for exactly this. Polling stops the moment the order
/// finishes, so a delivered order does not keep a timer alive.
class OrdersController extends ChangeNotifier {
  OrdersController({required StorefrontRepository repository})
      : _repository = repository;

  static const Duration _pollInterval = Duration(seconds: 8);

  /// While a rider is being looked for and `/track` does not say how that
  /// is going, the order is read again every this many polls (about half a
  /// minute), so "no one has taken it" reaches the screen without reopening
  /// it.
  static const int _dispatchReadEvery = 4;

  final StorefrontRepository _repository;

  List<Order> _orders = <Order>[];
  bool _isLoading = false;
  bool _hasLoaded = false;

  Order? _current;
  OrderTracking? _tracking;
  Timer? _poll;

  /// A tip just paid, shown until the server's own copy catches up.
  OrderTip? _paidTip;
  bool _isTipping = false;

  List<Order> get orders => List<Order>.unmodifiable(_orders);

  bool get isLoading => _isLoading;

  bool get hasLoaded => _hasLoaded;

  Order? get current => _current;

  OrderTracking? get tracking => _tracking;

  /// Where finding a rider has got to: tracking's word when it sends one,
  /// the order's otherwise.
  DispatchStatus get dispatchStatus =>
      _tracking?.dispatchStatus ??
      _current?.dispatchStatus ??
      DispatchStatus.unknown;

  /// The server's sentence for [dispatchStatus], from the same source.
  String? get dispatchLabel => _tracking?.dispatchStatus != null
      ? _tracking!.dispatchLabel
      : _current?.dispatchLabel;

  /// The tip on the order on screen: tracking's copy while it polls, the
  /// order's once it stops, and one just paid until the server's copy says
  /// so too. Null when the server has tipping off.
  OrderTip? get tip {
    final OrderTip? server = _tracking?.tip ?? _current?.tip;
    final OrderTip? paid = _paidTip;
    final bool serverKnows =
        (server?.isPaid ?? false) || (server?.isRefunded ?? false);
    return paid != null && !serverKnows ? paid : server;
  }

  bool get isTipping => _isTipping;

  /// Orders still in flight, for the "track your order" banner.
  List<Order> get active =>
      _orders.where((Order o) => o.status.isActive).toList(growable: false);

  Future<AuthFailure?> load({bool activeOnly = false}) async {
    _isLoading = true;
    notifyListeners();
    try {
      _orders = newestFirst(
        await _repository.orders(activeOnly: activeOnly),
      );
      _hasLoaded = true;
      return null;
    } on ApiException catch (error) {
      return authFailureFrom(error, validationFailure: AuthFailure.unknown);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<AuthFailure?> open(int orderId) async {
    _isLoading = true;
    _current = null;
    _tracking = null;
    _paidTip = null;
    notifyListeners();
    try {
      _current = await _repository.order(orderId);
      // Seed the tracker immediately so the screen is not blank for a beat.
      await _refreshTracking(orderId);
      _startPolling(orderId);
      return null;
    } on ApiException catch (error) {
      return authFailureFrom(error, validationFailure: AuthFailure.unknown);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void _startPolling(int orderId) {
    _poll?.cancel();
    if (!(_current?.status.isActive ?? false)) return;
    _poll = Timer.periodic(_pollInterval, (Timer timer) async {
      await _refreshTracking(orderId);
      if (timer.tick % _dispatchReadEvery == 0 && _dispatchNeedsOrder) {
        try {
          _current = await _repository.order(orderId);
        } on ApiException {
          // The next read tries again.
        }
      }
      if (_tracking?.status.isFinished ?? false) {
        timer.cancel();
        // Re-read the full order so the timeline and totals settle.
        try {
          _current = await _repository.order(orderId);
        } on ApiException {
          // Keep what is on screen.
        }
      }
      notifyListeners();
    });
  }

  /// True while the only word on finding a rider is the order's, it says the
  /// search is still on, and no rider has been named.
  bool get _dispatchNeedsOrder {
    final OrderTracking? t = _tracking;
    if (t?.dispatchStatus != null) return false;
    if ((t?.riderName?.trim() ?? '').isNotEmpty) return false;
    return (_current?.status.isActive ?? false) &&
        (_current?.dispatchStatus.isNews ?? false);
  }

  Future<void> _refreshTracking(int orderId) async {
    try {
      _tracking = await _repository.track(orderId);
    } on ApiException {
      // A dropped poll is not worth a visible error; the next tick retries.
    }
  }

  /// Cancelling is only permitted while the order is `placed`; the button is
  /// hidden after that, so reaching a 422 here means the restaurant accepted
  /// in the gap between render and tap.
  Future<AuthFailure?> cancel(int orderId, {required String reason}) async {
    _isLoading = true;
    notifyListeners();
    try {
      _current = await _repository.cancel(orderId, reason: reason);
      _poll?.cancel();
      await load();
      return null;
    } on ApiException catch (error) {
      return authFailureFrom(
        error,
        validationFailure: AuthFailure.invalidIdentifier,
      );
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Pays [rupees] from the wallet as a tip on the order on screen.
  ///
  /// [clientId] belongs to the tap, not the attempt: a retry after a dropped
  /// connection sends the same one, so the server pays the tip once.
  Future<TipAttempt> addTip(int rupees, {required String clientId}) async {
    final Order? order = _current;
    if (order == null || _isTipping) {
      return const TipAttempt.failed(AuthFailure.unknown);
    }
    _isTipping = true;
    notifyListeners();
    try {
      final TipReceipt receipt = await _repository.tip(
        order.id,
        rupees: rupees,
        clientId: clientId,
      );
      if (receipt.isPaid) {
        _paidTip = receipt.tip;
        return TipAttempt.paid(receipt);
      }
      // Not a settled tip: a server that wants a payment step first, or an
      // answer this build cannot read. The tracker says what actually
      // happened, so the card shows that rather than a guess.
      await _refreshTracking(order.id);
      final OrderTip? now = _tracking?.tip;
      if (now != null && now.isPaid) {
        return TipAttempt.paid(TipReceipt(tip: now));
      }
      return const TipAttempt.failed(AuthFailure.unknown);
    } on ApiException catch (error) {
      // A refusal (already tipped, too late, not enough in the wallet) is
      // shown in the server's own words.
      final String? message = error.isValidation || error.statusCode == 409
          ? error.message
          : null;
      return TipAttempt.failed(
        authFailureFrom(error, validationFailure: AuthFailure.unknown),
        message,
      );
    } finally {
      _isTipping = false;
      notifyListeners();
    }
  }

  Uri invoiceUrl(int orderId) => _repository.invoiceUrl(orderId);

  /// Called when the tracking screen closes.
  void stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  void clear() {
    stopPolling();
    _orders = <Order>[];
    _current = null;
    _tracking = null;
    _paidTip = null;
    _hasLoaded = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }
}

/// How paying a tip went.
@immutable
class TipAttempt {
  const TipAttempt.paid(TipReceipt this.receipt)
      : failure = null,
        message = null;

  const TipAttempt.failed(AuthFailure this.failure, [this.message])
      : receipt = null;

  final TipReceipt? receipt;
  final AuthFailure? failure;

  /// The server's own words for a refusal, shown as they are.
  final String? message;

  bool get isPaid => receipt != null;
}

/// Orders with the most recent at the top, whatever order the server sent.
///
/// By when each was placed, and by id where the time is missing or equal:
/// ids only go up, so a higher id is a later order.
List<Order> newestFirst(List<Order> orders) {
  return <Order>[...orders]..sort((Order a, Order b) {
      final DateTime? at = a.placedAt;
      final DateTime? bt = b.placedAt;
      if (at != null && bt != null && at != bt) return bt.compareTo(at);
      return b.id.compareTo(a.id);
    });
}
