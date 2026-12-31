
import '../domain/voice_command.dart';

class VoiceCommandParser {
  VoiceCommand parse(String input) {
    final text = input.trim();
    final normalized = _normalize(text);

    if (normalized.isEmpty) return _unknown();

    // -----------------------------------------------------------------------
    // OPEN CHAT — ENGLISH
    // -----------------------------------------------------------------------

    // Example: open chat with Aster
    final englishWith = RegExp(
      r"^open\s+(?:the\s+)?chat\s+with\s+(.+)$",
      caseSensitive: false,
    ).firstMatch(normalized);

    if (englishWith != null) {
      return _namedChat(englishWith.group(1)!, 'en', 0.95);
    }

    // Example: open Aster's chat
    final englishPossessive = RegExp(
      r"^open\s+(.+?)['’]s\s+(?:chat|conversation)$",
      caseSensitive: false,
    ).firstMatch(normalized);

    if (englishPossessive != null) {
      return _namedChat(englishPossessive.group(1)!, 'en', 0.95);
    }

    // Example: open Aster chat
    final englishSimple = RegExp(
      r"^open\s+(?:the\s+)?(.+?)\s+(?:chat|conversation)$",
      caseSensitive: false,
    ).firstMatch(normalized);

    if (englishSimple != null) {
      return _namedChat(englishSimple.group(1)!, 'en', 0.95);
    }

    // -----------------------------------------------------------------------
    // OPEN CHAT — AMHARIC
    // -----------------------------------------------------------------------

    // Examples:
    // የAsterን ቻት ክፈት
    // የAster ቻት ክፈት
    // የAsterን ውይይት ክፈት

    final amharicOpenChat = RegExp(
      r'^የ(.+?)(?:ን)?\s+(?:ቻት|ውይይት|መል[ዕእ]ክት)\s+ክፈት$',
    ).firstMatch(normalized);

    if (amharicOpenChat != null) {
      final name = amharicOpenChat.group(1)?.trim() ?? '';

      if (name.isNotEmpty) {
        return _namedChat(name, 'am', 0.90);
      }
    }

    // -----------------------------------------------------------------------
    // ENGLISH COMMANDS
    // -----------------------------------------------------------------------

    if (_matches(normalized, [
      'help',
      'help me',
      'what can you do',
    ])) {
      return _command(VoiceIntent.help, 'en', 0.98);
    }

    if (_matches(normalized, [
      'cancel',
      'cancel that',
    ])) {
      return _command(VoiceIntent.cancel, 'en', 0.98);
    }

    if (_matches(normalized, [
      'stop',
      'stop listening',
    ])) {
      return _command(VoiceIntent.stop, 'en', 0.98);
    }

    if (_matches(normalized, [
      'repeat',
      'repeat that',
      'say that again',
    ])) {
      return _command(VoiceIntent.repeat, 'en', 0.98);
    }

    // -----------------------------------------------------------------------
    // RETURN TO HOME PAGE — ENGLISH
    // -----------------------------------------------------------------------

    if (_matches(normalized, [
      'go home',
      'return',
      'return home',
      'return to home',
      'return to the home page',
      'return to home page',
      'go to home',
      'go to the home page',
      'back',
      'go back',
      'back to home',
      'back to the home page',
      'home',
      'home page',
      'open home',
      'open home page',
      'go back home',
    ])) {
      return _command(VoiceIntent.goHome, 'en', 0.95);
    }

    // -----------------------------------------------------------------------
    // UNREAD MESSAGES — ENGLISH
    // -----------------------------------------------------------------------

    if (_matches(normalized, [
      'read unread messages',
      'read my unread messages',
      'show unread messages',
      'open unread',
      'open unread page',
      'show unread',
      'unread page',
      'unread messages',
      'my unread messages',
    ])) {
      return _command(VoiceIntent.readUnreadMessages, 'en', 0.95);
    }

    if (_matches(normalized, [
      'read last message',
      'read my last message',
      'read the last message',
    ])) {
      return _command(VoiceIntent.readLastMessage, 'en', 0.95);
    }

    if (_matches(normalized, [
      'read messages',
      'read my messages',
      'show messages',
    ])) {
      return _command(VoiceIntent.readMessages, 'en', 0.95);
    }

    if (_matches(normalized, [
      'show chats',
      'list chats',
      'my chats',
      'show my chats',
    ])) {
      return _command(VoiceIntent.listChats, 'en', 0.95);
    }

    // -----------------------------------------------------------------------
    // AMHARIC COMMANDS
    // -----------------------------------------------------------------------

    if (_containsAny(normalized, [
      'እርዳኝ',
      'እገዛ',
    ])) {
      return _command(VoiceIntent.help, 'am', 0.95);
    }

    if (_containsAny(normalized, [
      'ሰርዝ',
      'ይቅር',
    ])) {
      return _command(VoiceIntent.cancel, 'am', 0.90);
    }

    if (_containsAny(normalized, [
      'አቁም',
      'ማዳመጥ አቁም',
    ])) {
      return _command(VoiceIntent.stop, 'am', 0.90);
    }

    if (_containsAny(normalized, [
      'ድገም',
      'እንደገና ተናገር',
    ])) {
      return _command(VoiceIntent.repeat, 'am', 0.90);
    }

    // -----------------------------------------------------------------------
    // RETURN TO HOME PAGE — AMHARIC
    // -----------------------------------------------------------------------

    if (_containsAny(normalized, [
      'ወደ ቤት ተመለስ',
      'ወደ መነሻ ገጽ ተመለስ',
      'ወደ መነሻ ገጽ ሂድ',
      'ወደ መነሻ ተመለስ',
      'ወደ ቤት ሂድ',
      'መነሻ ገጽ',
      'መነሻ',
      'ተመለስ',
    ])) {
      return _command(VoiceIntent.goHome, 'am', 0.95);
    }

    // -----------------------------------------------------------------------
    // UNREAD MESSAGES — AMHARIC
    // -----------------------------------------------------------------------

    if (_containsAny(normalized, [
      'ያልተነበቡ መልዕክቶችን ክፈት',
      'ያልተነበቡ መልእክቶችን ክፈት',
      'ያልተነበቡ መልዕክቶች',
      'ያልተነበቡ መልእክቶች',
      'ያልተነበቡ',
    ])) {
      return _command(VoiceIntent.readUnreadMessages, 'am', 0.90);
    }

    if (_containsAny(normalized, [
      'የመጨረሻውን መልዕክት',
      'የመጨረሻ መልዕክት',
    ])) {
      return _command(VoiceIntent.readLastMessage, 'am', 0.90);
    }

    if (_containsAny(normalized, [
      'መልዕክቶቼን አንብብ',
      'መልእክቶቼን አንብብ',
      'መልዕክቶችን አንብብ',
    ])) {
      return _command(VoiceIntent.readMessages, 'am', 0.90);
    }

    if (_containsAny(normalized, [
      'ውይይቶቼን አሳይ',
      'ቻቶቼን አሳይ',
    ])) {
      return _command(VoiceIntent.listChats, 'am', 0.90);
    }

    // -----------------------------------------------------------------------
    // ENGLISH SEND
    // Example: send message to Abel: I will call you
    // -----------------------------------------------------------------------

    final englishSend = RegExp(
      r'^(?:send|message)\s+(?:a\s+)?message\s+to\s+(.+?)\s*:\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(text);

    if (englishSend != null) {
      return VoiceCommand(
        intent: VoiceIntent.sendMessage,
        recipientName: englishSend.group(1)?.trim(),
        messageText: englishSend.group(2)?.trim(),
        sourceLanguage: 'en',
        confidence: 0.95,
      );
    }

    // -----------------------------------------------------------------------
    // AMHARIC SEND
    // Example: ለአቤል መልዕክት ላክ፡ ደህና ነህ?
    // -----------------------------------------------------------------------

    final amharicSend = RegExp(
      r'^ለ(.+?)\s+መል[ዕእ]ክት\s+ላክ\s*[፡:]\s*(.+)$',
    ).firstMatch(text);

    if (amharicSend != null) {
      return VoiceCommand(
        intent: VoiceIntent.sendMessage,
        recipientName: amharicSend.group(1)?.trim(),
        messageText: amharicSend.group(2)?.trim(),
        sourceLanguage: 'am',
        confidence: 0.90,
      );
    }

    return _unknown();
  }

  VoiceCommand _namedChat(
    String rawName,
    String language,
    double confidence,
  ) {
    final name = rawName.trim().replaceAll(
          RegExp(r"^['’]|['’]$"),
          '',
        );

    return VoiceCommand(
      intent: VoiceIntent.readChat,
      recipientName: name,
      sourceLanguage: language,
      confidence: confidence,
    );
  }

  String _normalize(String input) {
    return input
        .toLowerCase()
        .trim()
        .replaceAll(RegExp(r'[.!?።፧]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  bool _matches(String text, List<String> phrases) {
    return phrases.any((phrase) => text == phrase);
  }

  bool _containsAny(String text, List<String> phrases) {
    return phrases.any((phrase) => text.contains(phrase));
  }

  VoiceCommand _command(
    VoiceIntent intent,
    String language,
    double confidence,
  ) {
    return VoiceCommand(
      intent: intent,
      sourceLanguage: language,
      confidence: confidence,
    );
  }

  VoiceCommand _unknown() {
    return const VoiceCommand(
      intent: VoiceIntent.unknown,
      sourceLanguage: 'und',
      confidence: 0,
    );
  }
}
