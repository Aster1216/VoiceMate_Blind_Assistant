import '../data/voice_command_parser.dart';
import '../domain/voice_command.dart';

enum CommandStatus {
  ready,
  confirmationRequired,
  cancelled,
  invalid,
  unknown,
}

class CommandProcessingResult {
  const CommandProcessingResult({
    required this.status,
    required this.message,
    this.command,
  });

  final CommandStatus status;
  final String message;
  final VoiceCommand? command;
}

class CommandProcessor {
  CommandProcessor({VoiceCommandParser? parser})
      : _parser = parser ?? VoiceCommandParser();

  final VoiceCommandParser _parser;

  VoiceCommand? _pendingCommand;

  bool get hasPendingCommand => _pendingCommand != null;

  /// Parses and validates recognized speech.
  CommandProcessingResult process(String recognizedText) {
    final command = _parser.parse(recognizedText);
    return processCommand(command);
  }

  /// Validates an already-parsed [VoiceCommand] (for example, from the AI
  /// fallback endpoint) using the exact same safety and confirmation rules.
  CommandProcessingResult processCommand(VoiceCommand command) {
    if (command.intent == VoiceIntent.unknown) {
      return const CommandProcessingResult(
        status: CommandStatus.unknown,
        message: 'Sorry, I did not understand that command.',
      );
    }

    if (command.intent == VoiceIntent.cancel) {
      return cancelPendingCommand();
    }

    if (command.intent == VoiceIntent.sendMessage) {
      final recipient = command.recipientName?.trim();
      final message = command.messageText?.trim();

      if (recipient == null ||
          recipient.isEmpty ||
          message == null ||
          message.isEmpty) {
        return const CommandProcessingResult(
          status: CommandStatus.invalid,
          message: 'Please provide both a recipient and a message.',
        );
      }

      _pendingCommand = command;

      return CommandProcessingResult(
        status: CommandStatus.confirmationRequired,
        command: command,
        message: 'You are about to send this message to $recipient: '
            '$message. Please confirm before sending.',
      );
    }

    return CommandProcessingResult(
      status: CommandStatus.ready,
      command: command,
      message: 'Command recognized successfully.',
    );
  }

  /// Confirms or rejects a pending message.
  ///
  /// This method does NOT send the message.
  /// It only returns the confirmed command for the next application layer.
  CommandProcessingResult confirmPendingCommand({
    required bool confirmed,
  }) {
    final command = _pendingCommand;

    if (command == null) {
      return const CommandProcessingResult(
        status: CommandStatus.invalid,
        message: 'There is no pending command to confirm.',
      );
    }

    _pendingCommand = null;

    if (!confirmed) {
      return const CommandProcessingResult(
        status: CommandStatus.cancelled,
        message: 'Message sending cancelled.',
      );
    }

    return CommandProcessingResult(
      status: CommandStatus.ready,
      command: command,
      message: 'Message confirmed. Ready for Telegram processing.',
    );
  }

  /// Cancels any pending command.
  CommandProcessingResult cancelPendingCommand() {
    _pendingCommand = null;

    return const CommandProcessingResult(
      status: CommandStatus.cancelled,
      message: 'Command cancelled.',
    );
  }
}
