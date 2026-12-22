import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muzix/main.dart';

void main() {
  testWidgets('Muzix app builds successfully', (WidgetTester tester) async {
    await tester.pumpWidget(const MuzixApp());
    expect(find.byType(MaterialApp), findsOneWidget);
  });
}
