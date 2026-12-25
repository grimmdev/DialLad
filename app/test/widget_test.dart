import 'package:diallad_app/src/app.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('renders DialLad live login screen', (WidgetTester tester) async {
    await tester.pumpWidget(const DialLadApp());
    expect(find.text('DialLad'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
    expect(find.text('Demo'), findsNothing);
  });
}
