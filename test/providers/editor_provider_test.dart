import 'package:flutter_test/flutter_test.dart';
import 'package:notepad/providers/editor_provider.dart';
import 'package:re_editor/re_editor.dart';

/// 等待查找控制器的搜索结果落定（隔离 isolate 异步搜索）。
Future<CodeFindResult> waitForResult(CodeFindController findController) async {
  for (var i = 0; i < 200; i++) {
    final value = findController.value;
    final result = value?.result;
    if (result != null && !value!.searching && !result.dirty) {
      return result;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('查找结果未在限定时间内返回');
}

/// 创建注入用查找控制器（大小写敏感默认开启，与编辑器面板一致）。
CodeFindController createFindController(CodeLineEditingController controller) {
  return CodeFindController(
    controller,
    const CodeFindValue(
      option: CodeFindOption(
        pattern: '',
        caseSensitive: true,
        regex: false,
      ),
      replaceMode: false,
    ),
  );
}

void main() {
  late EditorProvider editor;

  setUp(() {
    editor = EditorProvider();
  });

  group('字体大小', () {
    test('默认字体大小应为 14.0', () {
      expect(editor.fontSize, 14.0);
    });

    test('increaseFontSize 应增大字体', () {
      editor.increaseFontSize();
      expect(editor.fontSize, 15.0);
    });

    test('decreaseFontSize 应减小字体', () {
      editor.decreaseFontSize();
      expect(editor.fontSize, 13.0);
    });

    test('字体大小不应超过最大值', () {
      for (var i = 0; i < 50; i++) {
        editor.increaseFontSize();
      }
      expect(editor.fontSize, EditorProvider.maxFontSize);
    });

    test('字体大小不应低于最小值', () {
      for (var i = 0; i < 50; i++) {
        editor.decreaseFontSize();
      }
      expect(editor.fontSize, EditorProvider.minFontSize);
    });

    test('adjustFontSize 应调节字体大小', () {
      editor.adjustFontSize(5);
      expect(editor.fontSize, 19.0);

      editor.adjustFontSize(-10);
      expect(editor.fontSize, 9.0);
    });
  });

  group('查找栏状态', () {
    test('showFind 应显示查找栏', () {
      editor.showFind();
      expect(editor.showFindReplace, true);
    });

    test('hideFindReplace 应隐藏查找栏并清空状态', () {
      editor.showFind();
      editor.setFindText('test');
      editor.hideFindReplace();

      expect(editor.showFindReplace, false);
      expect(editor.findText, '');
      expect(editor.replaceText, '');
    });

    test('toggleFindReplace 应切换显示状态', () {
      expect(editor.showFindReplace, false);
      editor.toggleFindReplace();
      expect(editor.showFindReplace, true);
      editor.toggleFindReplace();
      expect(editor.showFindReplace, false);
    });

    test('正则合法时 findError 应为空', () {
      editor.setUseRegex(true);
      editor.setFindText(r'\d+');
      expect(editor.findError, isNull);
    });

    test('非法正则应记录错误信息', () {
      editor.setUseRegex(true);
      editor.setFindText('[');
      expect(editor.findError, isNotNull);
    });

    test('字面模式下不检查正则合法性', () {
      editor.setFindText('[');
      expect(editor.findError, isNull);
    });

    test('setSelectedText 后 showFind 应预填查找文本', () {
      editor.setSelectedText('aaa');
      editor.showFind();

      expect(editor.showFindReplace, true);
      expect(editor.findText, 'aaa');
    });

    test('无选中文本时 showFind 不应改动查找文本', () {
      editor.setFindText('old');
      editor.setSelectedText('');
      editor.showFind();

      expect(editor.showFindReplace, true);
      expect(editor.findText, 'old');
    });

    test('选中文本应覆盖已有查找文本', () {
      editor.showFind();
      editor.setFindText('aaa');
      expect(editor.findText, 'aaa');

      editor.setSelectedText('bbb');
      editor.showFind();
      expect(editor.findText, 'bbb');
    });

    test('setSelectedText 不应触发通知', () {
      var notifications = 0;
      editor.addListener(() => notifications++);

      editor.setSelectedText('aaa');
      editor.setSelectedText('bbb');
      expect(notifications, 0);

      editor.showFind();
      expect(notifications, 1);
    });

    test('hideFindReplace 后 selectedText 应保留', () {
      editor.setSelectedText('aaa');
      editor.showFind();
      editor.hideFindReplace();

      expect(editor.findText, '');
      expect(editor.selectedText, 'aaa');
    });
  });

  group('编辑器会话注入', () {
    late CodeLineEditingController editingController;
    late CodeFindController findController;

    setUp(() {
      editingController = CodeLineEditingController.fromText('aaa bbb aaa');
      findController = createFindController(editingController);
      editor.attachEditor(
        fileId: 'test',
        findController: findController,
        flush: () {},
      );
    });

    tearDown(() {
      findController.dispose();
      editingController.dispose();
    });

    test('attachEditor 后应暴露查找控制器与文件 ID', () {
      expect(editor.findController, same(findController));
      expect(editor.currentFileId, 'test');
    });

    test('setFindText 应同步到查找控制器输入并触发搜索', () async {
      editor.setFindText('aaa');

      expect(findController.findInputController.text, 'aaa');
      final result = await waitForResult(findController);
      expect(result.matches.length, 2);
    });

    test('setReplaceText 应同步到查找控制器替换输入', () {
      editor.setReplaceText('xxx');
      expect(findController.replaceInputController.text, 'xxx');
    });

    test('setUseRegex 应同步正则开关到查找控制器', () {
      editor.setUseRegex(true);
      expect(findController.value!.option.regex, true);
      editor.setUseRegex(false);
      expect(findController.value!.option.regex, false);
    });

    test('hideFindReplace 后相同关键字预填应重新搜索', () async {
      editor.setFindText('aaa');
      expect((await waitForResult(findController)).matches.length, 2);

      editor.hideFindReplace();
      // 输入框文本必须已清空，否则相同关键字不会触发新的搜索
      expect(findController.findInputController.text, '');

      editor.setFindText('aaa');
      expect((await waitForResult(findController)).matches.length, 2);
    });

    test('restoreFindState 应恢复查找与替换输入', () {
      editor.showFind();
      editor.setFindText('aaa');
      editor.setReplaceText('xxx');

      final otherController =
          createFindController(CodeLineEditingController.fromText('aaa'));
      addTearDown(otherController.dispose);
      editor.restoreFindState(otherController);

      expect(otherController.findInputController.text, 'aaa');
      expect(otherController.replaceInputController.text, 'xxx');
    });

    test('hideFindReplace 应重置查找模式清除高亮', () {
      editor.setFindText('aaa');
      editor.hideFindReplace();

      expect(findController.value!.option.pattern, '');
    });

    test('findNext/findPrevious 应委托到查找控制器', () async {
      editor.setFindText('aaa');
      await waitForResult(findController);

      editor.findNext();
      expect(findController.value!.result!.index, 1);
      editor.findPrevious();
      expect(findController.value!.result!.index, 0);
    });

    test('flushEditBuffer 应调用注入的冲刷回调', () {
      var flushed = 0;
      editor.attachEditor(
        fileId: 'test',
        findController: findController,
        flush: () => flushed++,
      );

      editor.flushEditBuffer();
      expect(flushed, 1);
    });

    test('detachEditor 应清除会话引用', () {
      editor.detachEditor('test');

      expect(editor.findController, isNull);
      expect(editor.currentFileId, isNull);
      editor.flushEditBuffer(); // 不应抛异常
    });

    test('detachEditor 文件 ID 不匹配时应保留会话', () {
      editor.detachEditor('other-file');

      expect(editor.findController, same(findController));
      expect(editor.currentFileId, 'test');
    });

    test('replaceEditorContent 仅对活动文件生效并递增计数', () {
      var notifications = 0;
      editor.addListener(() => notifications++);

      editor.replaceEditorContent('other-file', 'x');
      expect(editor.reloadStamp, 0);
      expect(notifications, 0);

      editor.replaceEditorContent('test', 'new content');
      expect(editor.reloadStamp, 1);
      expect(notifications, 1);
    });

    test('查找默认大小写敏感（与旧版行为一致）', () async {
      editingController.text = 'aaa AAA aaa';
      editor.setFindText('aaa');
      final result = await waitForResult(findController);
      expect(result.matches.length, 2);
    });

    test('正则模式应通过查找控制器计算匹配', () async {
      editingController.text = 'abc 123 def 456';
      editor.setUseRegex(true);
      editor.setFindText(r'\d+');

      final result = await waitForResult(findController);
      expect(result.matches.length, 2);
    });
  });

  group('未注入会话时的降级', () {
    test('未注入时各查找方法不应抛异常', () {
      editor.setFindText('aaa');
      editor.setReplaceText('xxx');
      editor.setUseRegex(true);
      editor.findNext();
      editor.findPrevious();
      editor.replaceMatch();
      editor.replaceAllMatches();
      editor.flushEditBuffer();
      editor.hideFindReplace();
      editor.replaceEditorContent('test', 'x');
      expect(editor.reloadStamp, 0);
    });

    test('replaceEditorContent 未注入时不递增计数', () {
      editor.replaceEditorContent('test', 'x');
      expect(editor.reloadStamp, 0);
    });
  });
}
