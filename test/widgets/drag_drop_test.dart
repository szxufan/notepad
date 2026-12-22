/// 拖拽文件打开功能测试。
///
/// 通过 desktop_drop 方法通道注入原生侧事件（entered/updated/performOperation），
/// 验证 DropTarget 链路：悬停遮罩出现、松开后文件被打开并显示内容。
library widgets.drag_drop_test;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notepad/pages/home_page.dart';
import 'package:notepad/providers/cursor_provider.dart';
import 'package:notepad/providers/editor_provider.dart';
import 'package:notepad/providers/file_list_provider.dart';
import 'package:notepad/services/draft_service.dart';
import 'package:notepad/services/encoding_service.dart';
import 'package:notepad/services/file_service.dart';
import 'package:notepad/services/file_watch_service.dart';
import 'package:provider/provider.dart';
import 'package:re_editor/re_editor.dart';

void main() {
  late FileListProvider fileList;
  late EditorProvider editor;
  late CursorProvider cursor;
  late DraftService draftService;
  late FileWatchService fileWatchService;

  setUp(() {
    fileList = FileListProvider(fileService: FileService());
    fileList.loadFromDrafts(const []);
    editor = EditorProvider();
    cursor = CursorProvider();
    draftService = DraftService();
    fileWatchService =
        FileWatchService(encodingService: const EncodingService());
  });

  tearDown(() {
    fileWatchService.stop();
    draftService.stopAutoSave();
  });

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FileListProvider>.value(value: fileList),
          ChangeNotifierProvider<EditorProvider>.value(value: editor),
          ChangeNotifierProvider<CursorProvider>.value(value: cursor),
          Provider<DraftService>.value(value: draftService),
          Provider<FileWatchService>.value(value: fileWatchService),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
  }

  Future<void> disposeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// 以原生身份向 desktop_drop 通道发送事件。
  Future<void> sendNativeEvent(
    WidgetTester tester,
    String method,
    Object? arguments,
  ) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'desktop_drop',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      ),
      (_) {},
    );
    await tester.pump();
  }

  /// 按平台语义把逻辑坐标换算成事件坐标。
  ///
  /// desktop_drop 只在 Windows/Android 上除以 devicePixelRatio（原生发
  /// 物理像素），macOS/Linux 原生发逻辑坐标、Dart 侧不缩放。测试需按
  /// 宿主平台发对应坐标，否则跨平台必挂（默认逻辑窗口 800x600）。
  List<double> eventPoint(WidgetTester tester, double x, double y) {
    final scaleNeeded = Platform.isWindows || Platform.isAndroid;
    final dpr = tester.view.devicePixelRatio;
    return [
      scaleNeeded ? x * dpr : x,
      scaleNeeded ? y * dpr : y,
    ];
  }

  testWidgets('拖入文件：悬停遮罩出现，松开后文件被打开', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('drag_drop_test');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final file = File('${tempDir.path}${Platform.pathSeparator}拖入测试.txt');
    file.writeAsStringSync('拖拽打开的内容');

    await pumpApp(tester);

    // 逻辑 (400,300) 在 800x600 窗口中心区域
    await sendNativeEvent(tester, 'entered', eventPoint(tester, 400, 300));
    expect(find.text('松开以打开文件'), findsOneWidget,
        reason: '拖入窗口后应显示悬停遮罩');

    await sendNativeEvent(tester, 'updated', eventPoint(tester, 400, 320));

    await sendNativeEvent(tester, 'performOperation', [file.path]);
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('拖入测试.txt'), findsOneWidget, reason: '文件应出现在文件列表');
    expect(fileList.activeFile?.filePath, file.path);
    expect(editor.currentFileId, fileList.activeFile?.id,
        reason: '编辑器应切到新打开的文件');
    final controller = tester
        .widget<CodeEditor>(find.byType(CodeEditor))
        .controller as CodeLineEditingController;
    expect(controller.text, '拖拽打开的内容',
        reason: '编辑器应显示拖入文件的内容');
    expect(find.text('松开以打开文件'), findsNothing, reason: '松开后遮罩应消失');

    await disposeApp(tester);
  });

  testWidgets('拖到窗口外松开不打开文件', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('drag_drop_test');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final file = File('${tempDir.path}${Platform.pathSeparator}外部.txt');
    file.writeAsStringSync('不应打开');

    await pumpApp(tester);

    // 逻辑坐标 (3000, 3000) 超出 800x600 逻辑窗口
    await sendNativeEvent(tester, 'entered', [9000.0, 9000.0]);
    expect(find.text('松开以打开文件'), findsNothing);

    await sendNativeEvent(tester, 'performOperation', [file.path]);
    await tester.pump(const Duration(milliseconds: 100));

    expect(fileList.allFiles.where((f) => f.filePath == file.path), isEmpty,
        reason: '窗口外松开不应打开文件');

    await disposeApp(tester);
  });

  testWidgets('dpr=1.0（100% 缩放）时坐标不缩放，链路仍正常', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final tempDir = Directory.systemTemp.createTempSync('drag_drop_test');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final file = File('${tempDir.path}${Platform.pathSeparator}缩放.txt');
    file.writeAsStringSync('100% 缩放内容');

    await pumpApp(tester);

    await sendNativeEvent(tester, 'entered', [400.0, 300.0]);
    expect(find.text('松开以打开文件'), findsOneWidget);

    await sendNativeEvent(tester, 'performOperation', [file.path]);
    await tester.pump(const Duration(milliseconds: 100));

    expect(fileList.activeFile?.filePath, file.path);

    await disposeApp(tester);
  });

  testWidgets('拖入二进制文件：SnackBar 提示且不打开', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('drag_drop_test');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final file = File('${tempDir.path}${Platform.pathSeparator}photo.bin');
    file.writeAsBytesSync([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x06]);

    await pumpApp(tester);

    await sendNativeEvent(tester, 'entered', eventPoint(tester, 400, 300));
    await sendNativeEvent(tester, 'performOperation', [file.path]);
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      find.textContaining('${file.path}: 不是文本文件'),
      findsOneWidget,
      reason: '应弹出二进制文件提示',
    );
    expect(fileList.allFiles.where((f) => f.filePath == file.path), isEmpty,
        reason: '二进制文件不应被打开');

    await disposeApp(tester);
  });
}
