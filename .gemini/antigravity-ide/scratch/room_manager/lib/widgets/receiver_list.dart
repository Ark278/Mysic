import 'package:flutter/material.dart';

import '../models/room_user.dart';
import '../services/download_manager.dart';
import 'names.dart';

/// Who received a shared file, and how it went.
class ReceiverList extends StatelessWidget {
  const ReceiverList({
    super.key,
    required this.results,
    required this.users,
    required this.myId,
  });

  final List<TransferResult> results;
  final List<RoomUser> users;
  final String? myId;

  String _name(TransferResult r) {
    for (final u in users) {
      if (u.id == r.receiverUserId) return memberLabel(u, users, myId);
    }
    return 'Someone who left';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      children: [
        for (final r in results)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(_name(r),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    r.alreadyHas
                        ? 'Already had it'
                        : r.success
                            ? 'Received'
                            : r.error ?? 'Failed',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: r.success || r.alreadyHas
                          ? colors.onSurfaceVariant
                          : colors.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
