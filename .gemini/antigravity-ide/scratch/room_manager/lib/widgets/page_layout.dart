import 'package:flutter/material.dart';

import '../theme.dart';

/// A scrolling page with its main action always visible at the bottom, above
/// the keyboard when it is open.
class PageLayout extends StatelessWidget {
  const PageLayout({
    super.key,
    required this.children,
    this.action,
    this.maxWidth = kContentWidth,
  });

  final List<Widget> children;
  final Widget? action;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(
                      kPagePadding, 8, kPagePadding, 24),
                  children: children,
                ),
              ),
              if (action != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                      kPagePadding, 8, kPagePadding, 16),
                  child: action,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Centered title, explanation and optional action, for a page that has
/// nothing else to show.
class StatusMessage extends StatelessWidget {
  const StatusMessage({
    super.key,
    required this.title,
    required this.message,
    this.leading,
    this.action,
  });

  final String title;
  final String message;
  final Widget? leading;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (leading != null) ...[leading!, const SizedBox(height: 24)],
              Text(title,
                  textAlign: TextAlign.center, style: theme.textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              if (action != null) ...[const SizedBox(height: 24), action!],
            ],
          ),
        ),
      ),
    );
  }
}
