import 'package:flutter_test/flutter_test.dart';
import 'package:voicemate/app.dart';

void main() {
  testWidgets('VoiceMate displays the Amharic home screen', (tester) async {
    await tester.pumpWidget(const VoiceMateApp());

    expect(find.text('VoiceMate'), findsOneWidget);
    expect(find.text('ማዳመጥ ጀምር'), findsOneWidget);
  });
}
