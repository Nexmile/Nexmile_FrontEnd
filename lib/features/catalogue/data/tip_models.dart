import 'package:flutter/foundation.dart';

import 'storefront_models.dart';

/// Where a tip stands, as the server says.
enum TipStatus {
  /// No tip on this order.
  none,

  /// Paid from the wallet. It reaches the delivery partner with their payout
  /// once the order is delivered.
  paid,

  /// The order was cancelled before delivery, so the tip went back to the
  /// customer's wallet.
  refunded;

  static TipStatus fromWire(Object? raw) => switch (raw) {
    'paid' => paid,
    'refunded' => refunded,
    _ => none,
  };
}

/// A tip for the delivery partner: `tip` on `GET /v1/orders/{id}` and on
/// `GET /v1/orders/{id}/track`.
///
/// The server decides everything here: whether a tip can be added right now
/// ([canTip]: an order on its way, or delivered within the server's window;
/// never a cancelled or a pickup order), the amounts offered and the limits.
/// No `tip` in the response means the server has tipping switched off, and
/// the app shows nothing, so it can go live without an app release.
@immutable
class OrderTip {
  const OrderTip({
    this.amount = 0,
    this.status = TipStatus.none,
    this.canTip = false,
    this.presets = defaultPresets,
    this.min = 10,
    this.max = 500,
  });

  /// Offered when the server sends no amounts of its own.
  static const List<int> defaultPresets = <int>[15, 20, 30];

  /// Rupees tipped; 0 with no tip.
  final double amount;
  final TipStatus status;

  /// Whether the customer may add a tip now. One tip per order, so false
  /// once one is paid.
  final bool canTip;

  /// Up to three amounts offered as one-tap choices, in rupees.
  final List<int> presets;

  /// Limits for an amount the customer types in, in rupees.
  final double min;
  final double max;

  bool get isPaid => status == TipStatus.paid && amount > 0;
  bool get isRefunded => status == TipStatus.refunded && amount > 0;

  /// Worth a card: a tip can be added, or one has been.
  bool get isVisible => canTip || isPaid || isRefunded;

  bool allows(int rupees) => rupees >= min && rupees <= max;

  static OrderTip? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final double min = asDouble(raw['min'], 10);
    final double max = asDouble(raw['max'], 500);
    final List<int> presets = <int>[
      for (final Object? p
          in raw['presets'] is List
              ? raw['presets'] as List<Object?>
              : const <Object?>[])
        if (asInt(p) > 0) asInt(p),
    ];
    return OrderTip(
      amount: asDouble(raw['amount']),
      status: TipStatus.fromWire(raw['status']),
      canTip: asBool(raw['can_tip']),
      presets:
          presets.isEmpty
              ? defaultPresets
              : presets.take(3).toList(growable: false),
      min: min,
      max: max < min ? min : max,
    );
  }
}

/// What `POST /v1/orders/{id}/tip` answers: the tip as it now stands, and
/// the wallet balance it was paid from.
@immutable
class TipReceipt {
  const TipReceipt({required this.tip, this.walletBalance});

  /// The tip as the server now has it. Null when the answer carries none.
  final OrderTip? tip;
  final double? walletBalance;

  /// Settled in this one call. Not assumed: the server may yet move tips to a
  /// payment step of their own, and an answer that does not say "paid" must
  /// never be thanked for.
  bool get isPaid => tip?.isPaid ?? false;
}
