
import 'package:flutter_test/flutter_test.dart';
import 'package:voicemate/features/commands/data/voice_command_parser.dart';
import 'package:voicemate/features/commands/domain/voice_command.dart';
void main() {
  final parser = VoiceCommandParser();

  group('English command recognition', () {
    test('recognizes help', () {
      expect(parser.parse('help').intent, VoiceIntent.help);
    });

    test('recognizes unread messages', () {
      expect(
        parser.parse('Read my unread messages').intent,
        VoiceIntent.readUnreadMessages,
      );
    });

    test('recognizes latest message', () {
      expect(
        parser.parse('Read my last message').intent,
        VoiceIntent.readLastMessage,
      );
    });

    test('recognizes chat list', () {
      expect(
        parser.parse('Show my chats').intent,
        VoiceIntent.listChats,
      );
    });

    test('extracts recipient and message', () {
      final command = parser.parse(
        'Send message to Abel: I will call you',
      );

      expect(command.intent, VoiceIntent.sendMessage);
      expect(command.recipientName, 'Abel');
      expect(command.messageText, 'I will call you');
    });
  });

  group('Amharic command recognition', () {
    test('recognizes help', () {
      expect(parser.parse('እርዳኝ').intent, VoiceIntent.help);
    });

    test('recognizes unread messages', () {
      expect(
        parser.parse('ያልተነበቡ መልዕክቶቼን አንብብ').intent,
        VoiceIntent.readUnreadMessages,
      );
    });

    test('recognizes read messages', () {
      expect(
        parser.parse('መልዕክቶቼን አንብብ').intent,
        VoiceIntent.readMessages,
      );
    });

    test('extracts Amharic recipient and message', () {
      final command = parser.parse(
        'ለአቤል መልዕክት ላክ፡ ደህና ነህ?',
      );

      expect(command.intent, VoiceIntent.sendMessage);
      expect(command.recipientName, 'አቤል');
      expect(command.messageText, 'ደህና ነህ?');
    });
  });

  test('unknown command is not executed', () {
    expect(
      parser.parse('something completely unrelated').intent,
      VoiceIntent.unknown,
    );
  });
}
