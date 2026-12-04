
import 'package:flutter_test/flutter_test.dart';
import 'package:voicemate/features/commands/application/command_processor.dart';
import 'package:voicemate/features/commands/domain/voice_command.dart';

void main() {
  late CommandProcessor processor;

  setUp(() {
    processor = CommandProcessor();
  });

  group('Message confirmation safety', () {
    test('sending a message requires confirmation', () {
      final result = processor.process(
        'Send message to Abel: Hello',
      );

      expect(result.status, CommandStatus.confirmationRequired);
      expect(processor.hasPendingCommand, isTrue);
    });

    test('confirmed message is returned for processing', () {
      processor.process('Send message to Abel: Hello');

      final result = processor.confirmPendingCommand(
        confirmed: true,
      );

      expect(result.status, CommandStatus.ready);
      expect(result.command?.intent, VoiceIntent.sendMessage);
      expect(result.command?.recipientName, 'Abel');
      expect(result.command?.messageText, 'Hello');
      expect(processor.hasPendingCommand, isFalse);
    });

    test('rejected message is cancelled', () {
      processor.process('Send message to Abel: Hello');

      final result = processor.confirmPendingCommand(
        confirmed: false,
      );

      expect(result.status, CommandStatus.cancelled);
      expect(processor.hasPendingCommand, isFalse);
    });

    test('cancel clears a pending message', () {
      processor.process('Send message to Abel: Hello');

      final result = processor.cancelPendingCommand();

      expect(result.status, CommandStatus.cancelled);
      expect(processor.hasPendingCommand, isFalse);
    });

    test('cannot confirm when there is no pending command', () {
      final result = processor.confirmPendingCommand(
        confirmed: true,
      );

      expect(result.status, CommandStatus.invalid);
    });
  });

  test('unknown speech is not accepted as a command', () {
    final result = processor.process('random unrelated words');

    expect(result.status, CommandStatus.unknown);
    expect(processor.hasPendingCommand, isFalse);
  });
}
