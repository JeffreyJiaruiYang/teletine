import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/ui/companion.dart';

void main() {
  testWidgets('All five companions show a floating search symbol', (
    tester,
  ) async {
    const export = bool.fromEnvironment('SCREENSHOTS');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 320);
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    Widget buddy(int i, double size) => Friend(
      pose: 'search',
      size: size,
      style: FriendStyle(preset: i),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: key,
          child: ColoredBox(
            color: const Color(0xfffff8e9),
            child: Row(
              children: [
                SizedBox(
                  width: 320,
                  child: Center(child: buddy(bingbingIndex, 220)),
                ),
                for (int i = 0; i < 4; i++) buddy(i, 160),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    for (int frame = 0; frame < (export ? 48 : 4); frame++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (export) {
        await tester.runAsync(() async {
          final img =
              await (key.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await img.toByteData(format: ui.ImageByteFormat.png);
          await File('build/loupe-${frame.toString().padLeft(2, '0')}.png')
              .writeAsBytes(data!.buffer.asUint8List());
          img.dispose();
        });
      }
    }
    expect(find.byType(Friend), findsNWidgets(5));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Row(children: [for (int i = 0; i < 5; i++) buddy(i, 120)]),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });
}
