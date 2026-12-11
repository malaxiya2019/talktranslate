import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:talktranslate/widgets/call/call_actions_bar.dart';
import 'package:talktranslate/widgets/call/call_timer.dart';
import 'package:talktranslate/widgets/chat/translation_card.dart';
import 'package:talktranslate/widgets/overlay/subtitle_view.dart';

Widget _wrap(Widget child) => MaterialApp(
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  group('CallActionsBar', () {
    testWidgets('通话中显示全部操作，点击停止朗读触发 interrupt', (tester) async {
      final actions = <ActionType>[];
      await tester.pumpWidget(_wrap(
        CallActionsBar(
          onAction: actions.add,
        ),
      ));

      expect(find.text('最小化'), findsOneWidget);
      expect(find.text('静音'), findsOneWidget);
      expect(find.text('挂断'), findsOneWidget);
      expect(find.text('扬声器'), findsOneWidget);
      expect(find.text('停止朗读'), findsOneWidget);

      await tester.tap(find.text('停止朗读'));
      await tester.tap(find.text('挂断'));

      expect(actions, [ActionType.interrupt, ActionType.hangup]);
    });

    testWidgets('静音和扬声器状态反映在图标上', (tester) async {
      await tester.pumpWidget(_wrap(
        const CallActionsBar(muted: true, speakerOn: true),
      ));

      expect(find.byIcon(Icons.mic_off), findsOneWidget);
      expect(find.byIcon(Icons.volume_up), findsOneWidget);
    });

    testWidgets('响铃模式只显示接听和拒接', (tester) async {
      final actions = <ActionType>[];
      await tester.pumpWidget(_wrap(
        CallActionsBar(ringingMode: true, onAction: actions.add),
      ));

      expect(find.text('接听'), findsOneWidget);
      expect(find.text('拒接'), findsOneWidget);
      expect(find.text('静音'), findsNothing);
      expect(find.text('停止朗读'), findsNothing);

      await tester.tap(find.text('接听'));
      expect(actions, [ActionType.answer]);
    });
  });

  group('CallTimer', () {
    testWidgets('秒数格式化为 MM:SS', (tester) async {
      await tester.pumpWidget(_wrap(const CallTimer(elapsed: 0)));
      expect(find.text('00:00'), findsOneWidget);

      await tester.pumpWidget(_wrap(const CallTimer(elapsed: 125)));
      expect(find.text('02:05'), findsOneWidget);
    });
  });

  group('TranslationCard', () {
    testWidgets('空内容不占空间', (tester) async {
      await tester.pumpWidget(_wrap(
        const TranslationCard(original: '', translated: ''),
      ));
      expect(find.byType(Text), findsNothing);
    });

    testWidgets('同时显示原文与译文', (tester) async {
      await tester.pumpWidget(_wrap(
        const TranslationCard(
          original: '今天天气不错',
          translated: 'The weather is nice today',
        ),
      ));
      expect(find.text('今天天气不错'), findsOneWidget);
      expect(find.text('The weather is nice today'), findsOneWidget);
    });
  });

  group('SubtitleView', () {
    testWidgets('无字幕时显示占位文本', (tester) async {
      await tester.pumpWidget(_wrap(
        const SubtitleView(subtitle: '', translated: '', emptyText: '等待中'),
      ));
      expect(find.text('等待中'), findsOneWidget);
    });

    testWidgets('有字幕时显示原文与译文', (tester) async {
      await tester.pumpWidget(_wrap(
        const SubtitleView(subtitle: '你好', translated: 'Hello'),
      ));
      expect(find.text('你好'), findsOneWidget);
      expect(find.text('Hello'), findsOneWidget);
    });
  });
}
