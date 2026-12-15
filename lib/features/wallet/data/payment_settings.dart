import 'package:flutter/foundation.dart';

import '../../catalogue/data/storefront_models.dart';

/// `GET /v1/payment-methods`: the customer's saved cards and the method
/// checkout starts with.
///
/// No card is ever added from the app. By RBI rules only the issuer and the
/// card network may hold card data, so a card is saved inside the Razorpay
/// sheet, with the customer's consent, while paying. Nothing here sends a
/// card number, expiry or CVV anywhere.
@immutable
class PaymentSettings {
  const PaymentSettings({
    required this.savedCardsAvailable,
    required this.savedCardsReachable,
    required this.savedCards,
    required this.availableMethods,
    this.defaultMethod,
  });

  /// False on a cash-only deployment, which is every deployment until the
  /// Razorpay live keys are in. The saved-cards section is then not shown at
  /// all, since no card can be saved.
  final bool savedCardsAvailable;

  /// False when Razorpay could not be read just now. [savedCards] is then
  /// empty because nobody could ask, not because there are none, so the
  /// screen offers a retry rather than "no saved cards".
  final bool savedCardsReachable;

  final List<SavedCard> savedCards;

  /// Every method the server accepts as the default: `cod`, `upi`, `card`,
  /// `netbanking`, `wallet`.
  final List<String> availableMethods;

  /// `default_payment_method`, or null when the customer has none.
  final String? defaultMethod;

  /// The methods this build can actually pay with at checkout. Orders are
  /// paid in cash on delivery or from the wallet; card, UPI and netbanking
  /// are only used to add money to the wallet. Offering them as the default
  /// would promise something checkout cannot do.
  static const List<String> payableAtCheckout = <String>['wallet', 'cod'];

  /// The choices the settings screen offers, in [payableAtCheckout] order.
  List<String> get defaultChoices => <String>[
        for (final String method in payableAtCheckout)
          if (availableMethods.contains(method)) method,
      ];

  PaymentSettings copyWith({
    List<SavedCard>? savedCards,
    String? Function()? defaultMethod,
  }) =>
      PaymentSettings(
        savedCardsAvailable: savedCardsAvailable,
        savedCardsReachable: savedCardsReachable,
        savedCards: savedCards ?? this.savedCards,
        availableMethods: availableMethods,
        defaultMethod:
            defaultMethod == null ? this.defaultMethod : defaultMethod(),
      );

  static PaymentSettings fromJson(Map<String, dynamic> json) {
    final Object? cards = json['saved_cards'];
    final Object? methods = json['available_methods'];
    final String chosen = asString(json['default_payment_method']).trim();
    return PaymentSettings(
      // Missing means no: a section that cannot work stays hidden.
      savedCardsAvailable: asBool(json['saved_cards_available']),
      savedCardsReachable: asBool(json['saved_cards_reachable'], true),
      savedCards: <SavedCard>[
        if (cards is List)
          for (final Object? card in cards)
            if (card is Map<String, dynamic>) SavedCard.fromJson(card),
      ]..removeWhere((SavedCard card) => card.id.isEmpty),
      availableMethods: <String>[
        if (methods is List)
          for (final Object? method in methods)
            if (method is String && method.isNotEmpty) method,
      ],
      defaultMethod: chosen.isEmpty ? null : chosen,
    );
  }
}

/// A card Razorpay holds as a token. Only what identifies it to its owner
/// ever reaches the app.
@immutable
class SavedCard {
  const SavedCard({
    required this.id,
    required this.last4,
    this.network,
    this.issuer,
    this.expiryMonth,
    this.expiryYear,
  });

  /// Razorpay's token id (`token_...`), which is what removing it sends.
  final String id;
  final String last4;

  /// The network's name as the server writes it: "Visa", "RuPay".
  final String? network;

  /// The bank's name as the server writes it: "HDFC".
  final String? issuer;

  final int? expiryMonth;
  final int? expiryYear;

  /// "12/28", or null when the server did not say.
  String? get expiry {
    final int? month = expiryMonth;
    final int? year = expiryYear;
    if (month == null || year == null || month < 1 || month > 12) return null;
    return '${month.toString().padLeft(2, '0')}/'
        '${(year % 100).toString().padLeft(2, '0')}';
  }

  static SavedCard fromJson(Map<String, dynamic> json) {
    String? text(Object? raw) {
      final String value = asString(raw).trim();
      return value.isEmpty ? null : value;
    }

    int? number(Object? raw) {
      final int value = asInt(raw);
      return value > 0 ? value : null;
    }

    return SavedCard(
      id: asString(json['id']).trim(),
      last4: asString(json['last4']).trim(),
      network: text(json['network']),
      issuer: text(json['issuer']),
      expiryMonth: number(json['expiry_month']),
      expiryYear: number(json['expiry_year']),
    );
  }
}
