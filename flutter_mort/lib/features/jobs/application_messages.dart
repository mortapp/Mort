import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/models/message.dart';
import '../../data/repositories/providers.dart';

/// Opens the job conversation for [applicationId] when one already exists.
/// Falls back to the inbox if the thread list cannot be loaded or no match
/// is visible to the current account.
Future<void> openApplicationMessages(
  BuildContext context,
  WidgetRef ref,
  String applicationId,
) async {
  try {
    final threads = await ref.read(messagingRepositoryProvider).listThreads();
    MessageThread? match;
    for (final thread in threads) {
      if (thread.applicationId == applicationId) {
        match = thread;
        break;
      }
    }
    if (!context.mounted) return;
    if (match != null) {
      context.push('/messages/${match.id}');
      return;
    }
  } catch (_) {
    if (!context.mounted) return;
  }
  if (context.mounted) context.push('/messages');
}
