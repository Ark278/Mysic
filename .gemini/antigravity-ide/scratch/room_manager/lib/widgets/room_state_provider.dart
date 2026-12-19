import 'package:flutter/material.dart';
import '../services/room_service.dart';

class RoomStateProvider extends InheritedNotifier<RoomService> {
  const RoomStateProvider({
    super.key,
    required RoomService service,
    required super.child,
  }) : super(notifier: service);

  /// Retrieves the [RoomService] instance and registers a dependency.
  /// Widgets calling this will rebuild automatically when the service calls [notifyListeners].
  static RoomService of(BuildContext context) {
    final provider = context.dependOnInheritedWidgetOfExactType<RoomStateProvider>();
    assert(provider != null, 'No RoomStateProvider found in context');
    return provider!.notifier!;
  }
}
