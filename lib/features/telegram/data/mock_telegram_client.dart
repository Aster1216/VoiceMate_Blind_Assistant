import '../domain/telegram_client.dart';

/// Development-only fake repository. Replace with a TDLib implementation
/// after the native TDLib proof-of-concept succeeds. It does NOT access Telegram.
class MockTelegramClient implements TelegramClient {
  @override
  Future<bool> get isAuthorized async => false;

  @override
  Future<void> authenticate() async {
    throw UnimplementedError('Connect the TDLib authentication flow first.');
  }

  @override
  Future<List<TelegramContact>> searchContacts(String query) async => const [];

  @override
  Future<List<TelegramChat>> getChats() async => const [];

  @override
  Future<List<TelegramMessage>> getLatestMessages(int chatId,
          {int limit = 10}) async =>
      const [];

  @override
  Future<void> sendTextMessage(
      {required int chatId, required String text}) async {
    throw UnimplementedError(
        'Real message sending is unavailable until TDLib is integrated.');
  }
}
