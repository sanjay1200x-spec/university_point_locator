import '../utils/helpers.dart';

class Profile {
  final String id;
  final String name;
  final String? email;
  final String role;
  final bool isApproved;
  final DateTime createdAt;

  Profile({
    required this.id,
    required this.name,
    this.email,
    required this.role,
    required this.isApproved,
    required this.createdAt,
  });

  factory Profile.fromJson(Map<String, dynamic> json) {
    return Profile(
      id: json['id'] as String,
      name: json['name'] as String? ?? '',
      email: json['email'] as String?,
      role: json['role'] as String? ?? 'student',
      isApproved: json['is_approved'] as bool? ?? false,
      createdAt: Helpers.tryParseServerTimestamp(json['created_at']) ?? DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    // Full round trip: fromJson REQUIRES id, so a toJson without it made
    // Profile.fromJson(profile.toJson()) throw if the model is ever cached
    // or copied. Harmless as an update payload (same values as the row).
    return {
      'id': id,
      'name': name,
      'email': email,
      'role': role,
      'is_approved': isApproved,
      'created_at': createdAt.toIso8601String(),
    };
  }

  bool get isAdmin => role == 'admin';
  bool get isDriver => role == 'driver';
  bool get isStudent => role == 'student';

  @override
  String toString() => 'Profile(id: $id, name: $name, role: $role)';
}
