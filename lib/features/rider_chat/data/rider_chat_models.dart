import 'package:flutter/foundation.dart';

import '../../catalogue/data/storefront_models.dart';

/// Who wrote a message in the chat between a customer and their delivery
/// partner.
enum ChatSender {
  customer,
  rider,

  /// The server's own lines, such as "Chat closes an hour after delivery".
  system;

  static ChatSender fromWire(Object? raw) => switch (raw) {
    'customer' => customer,
    'rider' => rider,
    _ => system,
  };
}

/// Where one of the customer's own messages stands.
enum ChatDelivery { sending, sent, failed }

/// One message in an order's chat.
@immutable
class ChatMessage {
  const ChatMessage({
    required this.clientId,
    required this.sender,
    required this.body,
    this.id,
    this.quickReply,
    this.systemCode,
    this.createdAt,
    this.delivery = ChatDelivery.sent,
  });

  /// The server's id, which only grows. Null until the server has it.
  final int? id;

  /// Made on the phone that wrote it and sent again unchanged on a retry, so
  /// the server keeps one copy however often it is sent.
  final String clientId;

  final ChatSender sender;

  /// The words as typed, or a quick reply in the sender's language.
  final String body;

  /// A quick reply's code (`leave_at_door`, `arrived` …), so each side can
  /// show it in its own language. Null for typed text.
  final String? quickReply;

  /// What a system line says, as a code (`rider_changed` …), so it reads in
  /// the customer's language. [body] is the server's English fallback.
  final String? systemCode;

  final DateTime? createdAt;
  final ChatDelivery delivery;

  bool get isMine => sender == ChatSender.customer;

  ChatMessage copyWith({
    int? id,
    ChatDelivery? delivery,
    DateTime? createdAt,
  }) => ChatMessage(
    id: id ?? this.id,
    clientId: clientId,
    sender: sender,
    body: body,
    quickReply: quickReply,
    systemCode: systemCode,
    createdAt: createdAt ?? this.createdAt,
    delivery: delivery ?? this.delivery,
  );

  static ChatMessage? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final int id = asInt(raw['id'], -1);
    final String body = asString(raw['body']).trim();
    if (id < 0 || body.isEmpty) return null;
    final String code = asString(raw['quick_reply']).trim();
    final String system = asString(raw['system_code']).trim();
    return ChatMessage(
      id: id,
      clientId: asString(raw['client_id'], 'server-$id'),
      sender: ChatSender.fromWire(raw['sender']),
      body: body,
      quickReply: code.isEmpty ? null : code,
      systemCode: system.isEmpty ? null : system,
      // With microseconds: 2026-12-08T13:39:00.000000Z.
      createdAt: asDate(raw['created_at']),
    );
  }
}

/// One read of `GET /v1/orders/{id}/chat/messages`: what is new, and what the
/// screen around it needs.
@immutable
class ChatPage {
  const ChatPage({
    required this.messages,
    this.canSend = true,
    this.seenUpTo,
    this.riderName,
    this.riderPhone,
    this.restaurantName,
  });

  /// Oldest first.
  final List<ChatMessage> messages;

  /// False once the chat has closed (an hour after delivery, or a cancelled
  /// order).
  final bool canSend;

  /// The newest of the customer's messages the partner has read.
  final int? seenUpTo;

  final String? riderName;
  final String? riderPhone;
  final String? restaurantName;

  static ChatPage fromResponse(Map<String, dynamic> response) {
    final Object? data = response['data'];
    final Object? rawMeta = response['meta'];
    final Map<String, dynamic> meta =
        rawMeta is Map<String, dynamic> ? rawMeta : const <String, dynamic>{};
    final Object? rawRider = meta['rider'];
    final Map<String, dynamic> rider =
        rawRider is Map<String, dynamic> ? rawRider : const <String, dynamic>{};
    String? text(Object? raw) {
      final String value = asString(raw).trim();
      return value.isEmpty ? null : value;
    }

    return ChatPage(
      messages: <ChatMessage>[
        for (final Object? raw in data is List ? data : const <Object?>[])
          if (ChatMessage.fromJson(raw) case final ChatMessage message) message,
      ],
      canSend: meta['can_send'] == null || asBool(meta['can_send']),
      seenUpTo:
          meta['read_up_to_id'] == null ? null : asInt(meta['read_up_to_id']),
      riderName: text(rider['name']),
      riderPhone: text(rider['phone']),
      restaurantName: text(meta['restaurant_name']),
    );
  }
}

/// `chat` on the tracking response: whether the order has a chat yet, and how
/// many of the partner's messages are unread. Null from a server without the
/// chat, and the Message button then opens the phone's own messages instead.
@immutable
class OrderChatInfo {
  const OrderChatInfo({
    this.enabled = false,
    this.canSend = false,
    this.unread = 0,
  });

  final bool enabled;
  final bool canSend;
  final int unread;

  static OrderChatInfo? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    return OrderChatInfo(
      enabled: asBool(raw['enabled']),
      canSend: asBool(raw['can_send']),
      unread: asInt(raw['unread']),
    );
  }
}
