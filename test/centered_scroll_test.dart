import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/centered_scroll.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('a line shows under the title only while content is under it', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          appBar: ColumnAppBar(title: Text('Title'), maxWidth: 400, gutter: 20),
          body: CenteredScroll(maxWidth: 400, child: SizedBox(height: 2000)),
        ),
      ),
    );
    double opacity() {
      final shape = tester.widget<AppBar>(find.byType(AppBar)).shape!;
      return (shape as Border).bottom.color.a;
    }

    expect(opacity(), 0);
    await tester.drag(find.byType(CenteredScroll), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(opacity(), greaterThan(0));
    await tester.drag(find.byType(CenteredScroll), const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(opacity(), 0);
  });
}
