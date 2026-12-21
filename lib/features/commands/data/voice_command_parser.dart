
import '../domain/voice_command.dart';

class VoiceCommandParser {
  VoiceCommand parse(String input) {
    final text = input.trim();
    final normalized = _normalize(text);

    if (normalized.isEmpty) return _unknown();

    // English: open chat with Aster
    final englishWith = RegExp(
      r"^open\s+(?:the\s+)?chat\s+with\s+(.+)$",
      caseSensitive: false,
    ).firstMatch(normalized);

    if (englishWith != null) {
      return _namedChat(englishWith.group(1)!, 'en', 0.95);
    }

    // English: open Aster's chat / open Aster chat
    final englishPossessive = RegExp(
      r"^open\s+(.+?)['’]s\s+(?:chat|conversation)$",
      caseSensitive: false,
    ).firstMatch(normalized);

    if (englishPossessive != null) {
      return _namedChat(englishPossessive.group(1)!, 'en', 0.95);
    }

    final englishSimple = RegExp(
      r"^open\s+(?:the\s+)?(.+?)\s+(?:chat|conversation)$",
      caseSensitive: false,
    ).firstMatch(normalized);

    if (englishSimple != null) {
      return _namedChat(englishSimple.group(1)!, 'en', 0.95);
    }

    // Amharic:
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

    // English commands
    if (_matches(normalized, [
      'help',
      'help me',
      'what can you do',
    ])) {
      return _command(VoiceIntent.help, 'en', 0.98);
    }

    if (_matches(normalized, ['cancel', 'cancel that'])) {
      return _command(VoiceIntent.cancel, 'en', 0.98);
    }

    if (_matches(normalized, ['stop', 'stop listening'])) {
      return _command(VoiceIntent.stop, 'en', 0.98);
    }

    if (_matches(normalized, [
      'repeat',
      'repeat that',
      'say that again',
    ])) {
      return _command(VoiceIntent.repeat, 'en', 0.98);
    }

    if (_matches(normalized, [
      'read unread messages',
      'read my unread messages',
      'show unread messages',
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

    // Amharic commands
    if (_containsAny(normalized, ['እርዳኝ', 'እገዛ'])) {
      return _command(VoiceIntent.help, 'am', 0.95);
    }

    if (_containsAny(normalized, ['ሰርዝ', 'ይቅር'])) {
      return _command(VoiceIntent.cancel, 'am', 0.90);
    }

    if (_containsAny(normalized, ['አቁም', 'ማዳመጥ አቁም'])) {
      return _command(VoiceIntent.stop, 'am', 0.90);
    }

    if (_containsAny(normalized, ['ድገም', 'እንደገና ተናገር'])) {
      return _command(VoiceIntent.repeat, 'am', 0.90);
    }

    if (_containsAny(normalized, [
      'ያልተነበቡ',
      'ያልተነበቡ መልዕክቶች',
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

    // English send:
    // send message to Abel: I will call you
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

    // Amharic send:
    // ለአቤል መልዕክት ላክ፡ ደህና ነህ?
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
