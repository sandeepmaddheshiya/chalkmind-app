// Home screen fits phones, tablets, landscape and large panels without overflow.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:boardflow/app/app.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final size in const [Size(320, 640), Size(600, 960), Size(640, 400), Size(360, 740), Size(412, 915), Size(780, 360), Size(800, 1280), Size(1920, 1080)]) {
    testWidgets('home $size', (tester) async {
      SharedPreferences.setMockInitialValues({'onboarding.completed.v1': true});
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const ProviderScope(child: ChalkmindApp()));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
    });
  }
}
