import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';

/// The colour of an order's state in the support chat: the dot on the
/// "Which order?" cards and on the order card under a reply. Only the dot
/// is coloured. The words beside it stay plain text, and brand green is
/// never used for a state.
///
/// Picked from the raw `status`, never from the words: those are
/// `status_label`, already in the customer's language, and shown as sent.
/// Four colours, so the ramp reads at a glance: amber while it is still at
/// the restaurant, blue on the way, green delivered, grey for stopped and
/// for anything this build has not heard of. A status added on the server
/// later gets the grey dot and its own words.
///
/// Each dot is at least 3.5:1 against the card it sits on, in both themes,
/// enough for a graphic that the words beside it already explain.
Color statusDotColour(BuildContext context, String? status) {
  final bool dark = Theme.of(context).brightness == Brightness.dark;
  return switch (_group(status)) {
    _Group.kitchen => dark ? const Color(0xFFF2B36D) : const Color(0xFFB86A00),
    _Group.onTheWay => dark ? const Color(0xFF8DB8F2) : const Color(0xFF2F6FD0),
    _Group.delivered => dark ? AppColors.greenLight : const Color(0xFF2E8B12),
    _Group.other => dark ? const Color(0xFF8A9182) : const Color(0xFF7D8476),
  };
}

_Group _group(String? status) => switch (status) {
      'placed' ||
      'pending_payment' ||
      'accepted' ||
      'preparing' ||
      'ready_for_pickup' ||
      'rider_assigned' ||
      'reached_restaurant' =>
        _Group.kitchen,
      'picked_up' ||
      'out_for_delivery' ||
      'on_the_way' ||
      'reached_customer' =>
        _Group.onTheWay,
      'delivered' => _Group.delivered,
      // Cancelled, rejected, and whatever comes next.
      _ => _Group.other,
    };

enum _Group { kitchen, onTheWay, delivered, other }

/// An order's state as one line: a small coloured dot, then the server's
/// words in the given style. Wraps rather than cuts a long translation
/// short, and the dot stays beside its first line.
class StatusLine extends StatelessWidget {
  const StatusLine({
    super.key,
    required this.label,
    required this.status,
    this.style,
  });

  /// The server's `status_label`, or its words with the time, as given.
  final String label;

  /// The raw `status`, for the dot's colour only.
  final String? status;

  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final TextStyle effective = DefaultTextStyle.of(context).style.merge(style);
    final double lineHeight =
        (effective.fontSize ?? 14) * (effective.height ?? 1.3);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // Centred on the first line, however many lines follow.
        SizedBox(
          height: lineHeight,
          child: Center(
            child: Container(
              key: const ValueKey<String>('status-dot'),
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: statusDotColour(context, status),
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(child: Text(label, style: style)),
      ],
    );
  }
}
