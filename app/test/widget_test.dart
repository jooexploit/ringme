import 'package:flutter_test/flutter_test.dart';
import 'package:ringme_app/main.dart';

void main() {
  testWidgets('app starts', (tester) async {
    await tester.pumpWidget(const RannaApp());
    expect(find.text('رنة 🌵'), findsOneWidget);
  });
}
