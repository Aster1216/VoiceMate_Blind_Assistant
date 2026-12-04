
abstract interface class TelegramClient {
  Future<bool> get isAuthorized;

  Future<void> authenticate();

  Future<List<TelegramContact>> searchContacts(String query);

  Future<List<TelegramChat>> getChats();

  Future<List<TelegramMessage>> getLatestMessages(
    int chatId, {
    int limit = 10,
  });

  Future<void> sendTextMessage({
    required int chatId,
    required String text,
  });
}

class TelegramContact {
  const TelegramContact({
    required this.userId,
    required this.displayName,
    this.username,
  });

  final int userId;
  final String displayName;
  final String? username;
}

class TelegramChat {
  const TelegramChat({
    required this.chatId,
    required this.title,
  });

  final int chatId;
  final String title;
}

class TelegramMessage {
  const TelegramMessage({
    required this.messageId,
    required this.chatId,
    required this.text,
  });

  final int messageId;
  final int chatId;
  final String text;
}
