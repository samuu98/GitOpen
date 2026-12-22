import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/screenshot.dart';

class _Read implements GitReadOperations {
  bool exists = true;
  final List<String> checked = [];

  @override
  Future<bool> commitExists(RepoLocation repo, String ref) async {
    checked.add(ref);
    return exists;
  }

  @override
  Future<RepoStatus> getStatus(RepoLocation repo) async => const RepoStatus(
    isDetached: false,
    isBare: false,
    entries: [
      WorkingFileEntry(
        path: 'docs/edited.txt',
        indexState: WorkingFileState.unmodified,
        workingTreeState: WorkingFileState.modified,
      ),
    ],
  );

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _Write implements GitWriteOperations {
  @override
  dynamic noSuchMethod(Invocation i) =>
      fail('Unexpected write: ${i.memberName}');
}

class _Actions implements GitActionsController {
  @override
  dynamic noSuchMethod(Invocation i) =>
      fail('Unexpected action: ${i.memberName}');
}

void main() {
  setUpAll(loadAppFonts);

  for (final choice in ['Discard', 'Stash']) {
    testWidgets('a branch deleted while the dialog is open prevents $choice', (
      tester,
    ) async {
      final read = _Read();
      bool? result;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gitReadOperationsProvider.overrideWithValue(read),
            gitWriteOperationsProvider.overrideWithValue(_Write()),
            gitActionsControllerProvider.overrideWithValue(_Actions()),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () async {
                    result = await safeCheckout(
                      context: context,
                      ref: ref,
                      repo: const RepoLocation(
                        RepoId('repo'),
                        'unused',
                        'repo',
                      ),
                      targetRef: 'docs',
                    );
                  },
                  child: const Text('Switch branch'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Switch branch'));
      await tester.pumpAndSettle();
      read.exists = false;
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      expect(result, isFalse);
      expect(read.checked, ['refs/heads/docs', 'refs/heads/docs']);
    });
  }
}
