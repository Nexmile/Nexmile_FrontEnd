import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import 'rider_chat_models.dart';

/// The chat between a customer and the delivery partner carrying their order.
abstract class RiderChatRepository {
  /// `GET /v1/orders/{id}/chat/messages`: everything after [afterId], oldest
  /// first, or the whole thread without it. Reading marks the partner's
  /// messages read.
  Future<ChatPage> messages(int orderId, {int? afterId});

  /// `POST /v1/orders/{id}/chat/messages`. [clientId] is sent again unchanged
  /// on a retry, so the server keeps one copy.
  Future<ChatMessage> send(
    int orderId, {
    required String body,
    required String clientId,
    String? quickReply,
  });
}

/// No chat: what an app built without the server gets. Never reached in
/// practice, since the Message button opens the chat only when the server
/// says the order has one; answering "not found" keeps it honest if it is.
class NoRiderChat implements RiderChatRepository {
  const NoRiderChat();

  static const ApiException _none = ApiException(
    kind: ApiErrorKind.server,
    statusCode: 404,
  );

  @override
  Future<ChatPage> messages(int orderId, {int? afterId}) async => throw _none;

  @override
  Future<ChatMessage> send(
    int orderId, {
    required String body,
    required String clientId,
    String? quickReply,
  }) async => throw _none;
}

class ApiRiderChatRepository implements RiderChatRepository {
  const ApiRiderChatRepository(this._client);

  final ApiClient _client;

  @override
  Future<ChatPage> messages(int orderId, {int? afterId}) async {
    final Map<String, dynamic> response = await _client.get(
      '/v1/orders/$orderId/chat/messages',
      query: <String, dynamic>{if (afterId != null) 'after_id': '$afterId'},
    );
    return ChatPage.fromResponse(response);
  }

  @override
  Future<ChatMessage> send(
    int orderId, {
    required String body,
    required String clientId,
    String? quickReply,
  }) async {
    final Map<String, dynamic> response = await _client.post(
      '/v1/orders/$orderId/chat/messages',
      body: <String, dynamic>{
        'body': body,
        'client_id': clientId,
        if (quickReply != null) 'quick_reply': quickReply,
      },
    );
    final ChatMessage? sent = ChatMessage.fromJson(response['data']);
    // A server that answers without the message still took it.
    return sent ??
        ChatMessage(
          clientId: clientId,
          sender: ChatSender.customer,
          body: body,
          quickReply: quickReply,
          createdAt: DateTime.now(),
        );
  }
}
