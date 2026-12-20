import 'package:flutter/foundation.dart';

import '../../catalogue/data/storefront_models.dart'
    show asBool, asDouble, asInt, asString, asMapList, asDate;

/// The customer's settings that follow them from phone to phone, as
/// `GET /v1/profile/preferences`.
@immutable
class AccountPreferences {
  const AccountPreferences({
    this.vegMode = false,
    this.promotions = true,
  });

  /// Opens the storefront and every menu on veg-only.
  final bool vegMode;

  /// Offers and new-restaurant notifications. Order updates are not a
  /// preference: they are always sent.
  final bool promotions;

  static AccountPreferences fromJson(Map<String, dynamic> json) =>
      AccountPreferences(
        vegMode: asBool(json['veg_mode']),
        promotions: asBool(json['promotional_notifications'], true),
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'veg_mode': vegMode,
        'promotional_notifications': promotions,
      };

  AccountPreferences copyWith({bool? vegMode, bool? promotions}) =>
      AccountPreferences(
        vegMode: vegMode ?? this.vegMode,
        promotions: promotions ?? this.promotions,
      );

  @override
  bool operator ==(Object other) =>
      other is AccountPreferences &&
      other.vegMode == vegMode &&
      other.promotions == promotions;

  @override
  int get hashCode => Object.hash(vegMode, promotions);
}

/// One question on the help screen.
@immutable
class Faq {
  const Faq({required this.question, required this.answer});

  final String question;
  final String answer;
}

/// How to reach Nexmile, and the documents the app links to, as
/// `GET /v1/app/config`. Every field is optional: the screens show what is
/// there and leave out what is not.
@immutable
class SupportInfo {
  const SupportInfo({
    this.phone,
    this.whatsapp,
    this.email,
    this.safetyPhone,
    this.hours,
    this.termsUrl,
    this.privacyUrl,
    this.faqs = const <Faq>[],
    this.chatEnabled,
    this.speechEnabled = false,
    this.idlePrompt,
  });

  /// Null until a real number is set; the call buttons hide rather than
  /// dial a number that rings nowhere.
  final String? phone;

  /// A number in international form without "+", for a wa.me link.
  final String? whatsapp;
  final String? email;

  /// Answered at all hours, for the safety page.
  final String? safetyPhone;

  /// When the support line is answered, worded by the server: "9 am – 11 pm".
  final String? hours;

  final String? termsUrl;
  final String? privacyUrl;
  final List<Faq> faqs;

  /// The support chat's deliberate off switch, `support.chat_enabled`.
  /// False hides every way into the chat. Not the same as the chat being
  /// unreachable, which still shows the bubble for the phone number. Null
  /// when the server did not say.
  final bool? chatEnabled;

  /// `support.speech_enabled`: the server's own speech service
  /// (`POST /v1/speech/transcribe` and `/speak`) is ready. Missing means
  /// false. Not acted on yet: the request and response shapes are still to
  /// come, so the chat keeps the phone's own recogniser and voice, as it
  /// does when this is false.
  final bool speechEnabled;

  /// `support.idle_prompt_seconds`: how long a support thread may sit silent
  /// before the chat asks whether it is settled. Counted from the last
  /// message either way, never from when the screen opened. Null (missing,
  /// zero or not a number) means the chat never asks: the server sets the
  /// time, so the app has none of its own.
  final Duration? idlePrompt;

  bool get hasContact => phone != null || whatsapp != null || email != null;

  /// The live shape nests the contacts under `support`
  /// (`{"support": {"phone", "email", "chat_enabled"}, "locales": […]}`);
  /// the flat `support_phone` style is still read, for an older server.
  static SupportInfo fromJson(Map<String, dynamic> json) {
    final Object? nested = json['support'];
    final Map<String, dynamic> support =
        nested is Map<String, dynamic> ? nested : const <String, dynamic>{};
    String? field(String key, String flat) =>
        _text(support[key]) ?? _text(json[flat]);
    final Object? chat = support['chat_enabled'];
    return SupportInfo(
        phone: field('phone', 'support_phone'),
        whatsapp: field('whatsapp', 'support_whatsapp'),
        email: field('email', 'support_email'),
        safetyPhone: field('safety_phone', 'safety_phone'),
        hours: field('hours', 'support_hours'),
        chatEnabled: chat is bool ? chat : null,
        speechEnabled: support['speech_enabled'] == true,
        idlePrompt: switch (asInt(support['idle_prompt_seconds'])) {
          final int seconds when seconds > 0 => Duration(seconds: seconds),
          _ => null,
        },
        termsUrl: _text(json['terms_url']),
        privacyUrl: _text(json['privacy_url']),
        faqs: <Faq>[
          for (final Map<String, dynamic> faq in asMapList(json['faqs']))
            if (_text(faq['question']) != null && _text(faq['answer']) != null)
              Faq(question: _text(faq['question'])!, answer: _text(faq['answer'])!),
        ],
      );
  }

  static String? _text(Object? raw) {
    final String text = asString(raw).trim();
    return text.isEmpty ? null : text;
  }
}

enum CouponKind { flat, percent }

/// A coupon the customer can use, as `GET /v1/coupons`.
@immutable
class Coupon {
  const Coupon({
    required this.id,
    required this.code,
    required this.title,
    required this.kind,
    required this.value,
    this.description,
    this.maxDiscount,
    this.minOrderValue,
    this.validUntil,
    this.restaurantName,
    this.terms = const <String>[],
  });

  final String id;
  final String code;
  final String title;
  final CouponKind kind;

  /// Rupees off for [CouponKind.flat], a percentage for [CouponKind.percent].
  final double value;
  final String? description;

  /// The most a percentage coupon takes off.
  final double? maxDiscount;
  final double? minOrderValue;
  final DateTime? validUntil;

  /// Null when it works at every restaurant.
  final String? restaurantName;
  final List<String> terms;

  static Coupon fromJson(Map<String, dynamic> json) {
    final Object? restaurant = json['restaurant'];
    return Coupon(
      id: asString(json['id']),
      code: asString(json['code']).trim(),
      title: asString(json['title']).trim(),
      kind: asString(json['discount_type']) == 'percent'
          ? CouponKind.percent
          : CouponKind.flat,
      value: asDouble(json['discount_value']),
      description: SupportInfo._text(json['description']),
      maxDiscount:
          json['max_discount'] == null ? null : asDouble(json['max_discount']),
      minOrderValue: json['min_order_value'] == null
          ? null
          : asDouble(json['min_order_value']),
      validUntil: asDate(json['valid_until']),
      restaurantName: restaurant is Map ? SupportInfo._text(restaurant['name']) : null,
      terms: <String>[
        if (json['terms'] is List)
          for (final Object? term in json['terms'] as List<Object?>)
            if (SupportInfo._text(term) != null) SupportInfo._text(term)!,
      ],
    );
  }
}
