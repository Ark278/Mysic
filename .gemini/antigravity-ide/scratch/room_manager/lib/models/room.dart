class Room {
  final String code;
  final List<String> members;

  const Room({
    required this.code,
    this.members = const [],
  });

  Room copyWith({
    String? code,
    List<String>? members,
  }) {
    return Room(
      code: code ?? this.code,
      members: members ?? this.members,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Room &&
        other.code == code &&
        _listEquals(other.members, members);
  }

  @override
  int get hashCode => Object.hash(code, Object.hashAll(members));

  bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
