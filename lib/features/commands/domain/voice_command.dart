
enum VoiceIntent {
  connectTelegram,
  disconnectTelegram,
  sendMessage,
  readMessages,
  readUnreadMessages,
  readLastMessage,
  readChat,
  listChats,
  searchContact,
  searchMessage,
  replyMessage,
  help,
  repeat,
  cancel,
  stop,
  changeLanguage,
  goHome,
  unknown,
}


/// Language-independent result returned by the command parser.
/// The app must validate this object before calling Telegram.
class VoiceCommand {
  const VoiceCommand({
    required this.intent,
    this.recipientName,
    this.messageText,
    this.chatId,
    this.replyToMessageId,
    this.sourceLanguage = 'und',
    this.confidence = 0,
  });

  final VoiceIntent intent;
  final String? recipientName;
  final String? messageText;
  final int? chatId;
  final int? replyToMessageId;
  final String sourceLanguage;
  final double confidence;
}
