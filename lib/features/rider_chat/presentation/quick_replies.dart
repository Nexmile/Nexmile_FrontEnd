import '../../../generated/l10n/app_localizations.dart';

/// The customer's one-tap replies, in the order they are offered.
const List<String> customerQuickReplies = <String>[
  'leave_at_door',
  'call_on_arrival',
  'coming_down',
  'wait_few_minutes',
];

/// A quick reply's words in this customer's language, for the customer's
/// own codes and for the delivery partner's. A message carries its code as
/// well as the sender's words, so a partner's "I've arrived" tapped in Hindi
/// reads in Tamil here. Null for a code this build does not know, which is
/// then shown in the sender's own words.
String? quickReplyText(AppLocalizations l10n, String? code) => switch (code) {
  'leave_at_door' => l10n.chatQrLeaveAtDoor,
  'call_on_arrival' => l10n.chatQrCallOnArrival,
  'coming_down' => l10n.chatQrComingDown,
  'wait_few_minutes' => l10n.chatQrWaitFewMinutes,
  'on_my_way' => l10n.chatQrOnMyWay,
  'at_restaurant' => l10n.chatQrAtRestaurant,
  'arrived' => l10n.chatQrArrived,
  'traffic' => l10n.chatQrTraffic,
  'cant_find' => l10n.chatQrCantFind,
  'come_to_gate' => l10n.chatQrComeToGate,
  _ => null,
};

/// A system line's words in this customer's language. Null for a code this
/// build does not know, which is then shown in the server's English.
String? systemLineText(AppLocalizations l10n, String? code) => switch (code) {
  'rider_changed' => l10n.chatSystemRiderChanged,
  _ => null,
};
